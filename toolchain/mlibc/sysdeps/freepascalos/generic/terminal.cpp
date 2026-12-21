// FreePascalOS
// Copyright (C) 2026 Brandon Scott
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Terminals: termios and the common ioctls over the console's modes
// (echo, line editing, Ctrl-C, Enter as a carriage return), its read
// limits, its size and its foreground group. The kernel's terminal has
// four switches; ECHO, ICANON, ISIG and ICRNL map onto them, VMIN and
// VTIME onto the read limits (without ICANON), and the rest of a struct
// termios is kept here, so a program gets back what it set (as the
// Pascal runtime's termio unit does).

#include "kernel.hpp"
#include "descriptors.hpp"
#include "pseudoterminals.hpp"
#include "device-control.hpp"

#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <sys/ioctl.h>
#include <abi-bits/ioctls.h>
#include <termios.h>
#include <mlibc/all-sysdeps.hpp>

namespace fpos {

namespace {

struct termios saved_settings;
bool have_saved_settings = false;

void default_settings(struct termios *attr) {
	memset(attr, 0, sizeof(*attr));
	attr->c_iflag = ICRNL | IXON;
	attr->c_oflag = OPOST | ONLCR;
	attr->c_cflag = CS8 | CREAD | B38400;
	attr->c_lflag = ISIG | ICANON | ECHO | ECHOE | ECHOK | IEXTEN;
	attr->c_cc[VINTR] = 3;
	attr->c_cc[VQUIT] = 28;
	attr->c_cc[VERASE] = 127;
	attr->c_cc[VKILL] = 21;
	attr->c_cc[VEOF] = 4;
	attr->c_cc[VTIME] = 0;
	attr->c_cc[VMIN] = 1;
	attr->c_cc[VSTART] = 17;
	attr->c_cc[VSTOP] = 19;
	attr->c_cc[VSUSP] = 26;
}

int ensure_terminal(int fd) {
	long kind = call(FPOS_CALL_GET_HANDLE_KIND, fd);
	if (int e = error_of(kind))
		return e;
	return kind == FPOS_HANDLE_KIND_CONSOLE ? 0 : ENOTTY;
}

constexpr unsigned long milliseconds_per_tenth = 100;

long mode_of(const struct termios *attr) {
	long mode = 0;
	if (attr->c_lflag & ECHO)
		mode |= FPOS_CONSOLE_MODE_ECHO;
	if (attr->c_lflag & ICANON)
		mode |= FPOS_CONSOLE_MODE_LINE_EDITING;
	if (attr->c_lflag & ISIG)
		mode |= FPOS_CONSOLE_MODE_INTERRUPT_KEY;
	// Without ICRNL (raw mode, curses' nonl) Enter reads as the carriage
	// return it is, so a program tells it from Ctrl-J.
	if (!(attr->c_iflag & ICRNL))
		mode |= FPOS_CONSOLE_MODE_KEEP_RETURN;
	return mode;
}

int window_size(int fd, struct winsize *size) {
	long result = call(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_GET_CONSOLE_SIZE, 0);
	if (int e = error_of(result))
		return e == EOPNOTSUPP ? ENOTTY : e;
	memset(size, 0, sizeof(*size));
	size->ws_row = (unsigned short)((result >> 16) & 0xFFFF);
	size->ws_col = (unsigned short)(result & 0xFFFF);
	return 0;
}

} // namespace

} // namespace fpos

namespace mlibc {

int Sysdeps<Tcgetattr>::operator()(int fd, struct termios *attr) {
	if (int e = fpos::ensure_terminal(fd))
		return e;
	long mode = fpos::call(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_GET_CONSOLE_MODE, 0);
	if (int e = fpos::error_of(mode))
		return e;
	if (fpos::have_saved_settings)
		*attr = fpos::saved_settings;
	else
		fpos::default_settings(attr);
	attr->c_lflag &= ~(tcflag_t)(ECHO | ICANON | ISIG);
	if (mode & FPOS_CONSOLE_MODE_ECHO)
		attr->c_lflag |= ECHO;
	if (mode & FPOS_CONSOLE_MODE_LINE_EDITING)
		attr->c_lflag |= ICANON;
	if (mode & FPOS_CONSOLE_MODE_INTERRUPT_KEY)
		attr->c_lflag |= ISIG;
	if (mode & FPOS_CONSOLE_MODE_KEEP_RETURN)
		attr->c_iflag &= ~(tcflag_t)ICRNL;
	else
		attr->c_iflag |= ICRNL;
	if (!(mode & FPOS_CONSOLE_MODE_LINE_EDITING)) {
		long limits = fpos::call(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_GET_CONSOLE_READ_LIMITS, 0);
		if (!fpos::error_of(limits)) {
			unsigned long minimum = (unsigned long)limits & FPOS_CONSOLE_READ_MINIMUM_MASK;
			unsigned long timeout = (unsigned long)limits >> FPOS_CONSOLE_READ_TIMEOUT_SHIFT;
			timeout = (timeout + fpos::milliseconds_per_tenth - 1) / fpos::milliseconds_per_tenth;
			attr->c_cc[VMIN] = (cc_t)(minimum > 255 ? 255 : minimum);
			attr->c_cc[VTIME] = (cc_t)(timeout > 255 ? 255 : timeout);
		}
	}
	return 0;
}

int Sysdeps<Tcsetattr>::operator()(int fd, int optional_action, const struct termios *attr) {
	if (int e = fpos::ensure_terminal(fd))
		return e;
	if (optional_action != TCSANOW && optional_action != TCSADRAIN && optional_action != TCSAFLUSH)
		return EINVAL;
	if (optional_action == TCSAFLUSH)
		fpos::call(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_FLUSH_CONSOLE_INPUT, 0);
	long mode = fpos::mode_of(attr);
	if (int e = fpos::call_checked(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_SET_CONSOLE_MODE, mode))
		return e;
	// Setting the mode put the default read limits back; a program
	// reading characters gets its own after it.
	if (!(mode & FPOS_CONSOLE_MODE_LINE_EDITING)) {
		unsigned long timeout = (unsigned long)attr->c_cc[VTIME] * fpos::milliseconds_per_tenth;
		long limits = (long)(attr->c_cc[VMIN] & FPOS_CONSOLE_READ_MINIMUM_MASK) |
			(long)(timeout << FPOS_CONSOLE_READ_TIMEOUT_SHIFT);
		if (int e = fpos::call_checked(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_SET_CONSOLE_READ_LIMITS, limits))
			return e;
	}
	fpos::saved_settings = *attr;
	fpos::have_saved_settings = true;
	return 0;
}

int Sysdeps<Tcflush>::operator()(int fd, int queue) {
	if (int e = fpos::ensure_terminal(fd))
		return e;
	// Output is never held back; typed input is thrown away.
	if (queue == TCIFLUSH || queue == TCIOFLUSH)
		fpos::call(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_FLUSH_CONSOLE_INPUT, 0);
	return 0;
}

int Sysdeps<Tcdrain>::operator()(int fd) {
	return fpos::ensure_terminal(fd);
}

int Sysdeps<Tcflow>::operator()(int fd, int action) {
	(void)action;
	return fpos::ensure_terminal(fd);
}

int Sysdeps<Tcsendbreak>::operator()(int fd, int duration) {
	(void)duration;
	return fpos::ensure_terminal(fd);
}

int Sysdeps<Tcgetwinsize>::operator()(int fd, struct winsize *winsz) {
	return fpos::window_size(fd, winsz);
}

int Sysdeps<Tcsetwinsize>::operator()(int fd, const struct winsize *winsz) {
	long size = ((long)winsz->ws_row << 16) | winsz->ws_col;
	return fpos::call_checked(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_SET_CONSOLE_SIZE, size);
}

int Sysdeps<Ioctl>::operator()(int fd, unsigned long request, void *arg, int *result) {
	*result = 0;
	switch (request) {
		case TCGETS:
			return Sysdeps<Tcgetattr>::operator()(fd, static_cast<struct termios *>(arg));
		case TCSETS:
		case TCSETSW:
			return Sysdeps<Tcsetattr>::operator()(fd, TCSANOW, static_cast<const struct termios *>(arg));
		case TCSETSF:
			return Sysdeps<Tcsetattr>::operator()(fd, TCSAFLUSH, static_cast<const struct termios *>(arg));
		case TCFLSH:
			return Sysdeps<Tcflush>::operator()(fd, (int)reinterpret_cast<uintptr_t>(arg));
		case TIOCGWINSZ:
			return fpos::window_size(fd, static_cast<struct winsize *>(arg));
		case TIOCSWINSZ:
			return Sysdeps<Tcsetwinsize>::operator()(fd, static_cast<const struct winsize *>(arg));
		case TIOCGPGRP: {
			long group = fpos::call(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_GET_FOREGROUND_GROUP, 0);
			if (int e = fpos::error_of(group))
				return e == EOPNOTSUPP ? ENOTTY : e;
			*static_cast<pid_t *>(arg) = (pid_t)group;
			return 0;
		}
		case TIOCSPGRP: {
			long group = *static_cast<const pid_t *>(arg);
			long r = fpos::call(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_SET_FOREGROUND_GROUP, group);
			int e = fpos::error_of(r);
			return e == EOPNOTSUPP ? ENOTTY : e;
		}
		case FIONBIO: {
			int on = *static_cast<const int *>(arg);
			if (on)
				fpos::change_descriptor_flags(fd, fpos::descriptor_non_blocking, 0);
			else
				fpos::change_descriptor_flags(fd, 0, fpos::descriptor_non_blocking);
			if (fpos::call(FPOS_CALL_GET_HANDLE_KIND, fd) == FPOS_HANDLE_KIND_SOCKET)
				fpos::call(FPOS_CALL_SET_SOCKET_OPTION, fd, FPOS_SOCKET_OPTION_NON_BLOCKING, on ? 1 : 0);
			return 0;
		}
		case FIONREAD: {
			if (fpos::call(FPOS_CALL_GET_HANDLE_KIND, fd) == FPOS_HANDLE_KIND_SOCKET) {
				long bytes = fpos::call(FPOS_CALL_GET_SOCKET_OPTION, fd, FPOS_SOCKET_OPTION_READABLE_BYTES);
				if (int e = fpos::error_of(bytes))
					return e;
				*static_cast<int *>(arg) = (int)bytes;
				return 0;
			}
			// The read end of a pipe says what is buffered in it.
			long buffered = fpos::call(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_GET_READABLE_BYTES, 0);
			if (buffered >= 0) {
				*static_cast<int *>(arg) = (int)buffered;
				return 0;
			}
			*static_cast<int *>(arg) = 0;
			return 0;
		}
		case TIOCGPTN: {
			unsigned int number;
			if (int e = fpos::terminal_number_of(fd, &number))
				return e;
			*static_cast<unsigned int *>(arg) = number;
			return 0;
		}
		case TIOCSPTLCK: {
			unsigned int number;
			return fpos::terminal_number_of(fd, &number);
		}
		case TIOCSCTTY:
		case TIOCNOTTY:
			return fpos::ensure_terminal(fd);
		default:
			if (fpos::is_interface_request(request))
				return fpos::interface_request(fd, request, arg);
			// Anything else is the device's (device-control.cpp).
			return fpos::control_device(fd, request, arg, result);
	}
}

} // namespace mlibc
