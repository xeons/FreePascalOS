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

// sendfile and copy_file_range: bytes from one descriptor to another,
// through a buffer here (the kernel's read and write calls carry them;
// no device here offers to copy without the processor). Linux's
// semantics: an offset pointer reads there and moves it, leaving the
// file position; without one the position moves. A short write (a
// socket without room) gives back the bytes read past it - the
// position moves back over them - and ends the copy.

#include <errno.h>
#include <stdlib.h>
#include <sys/sendfile.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {

constexpr size_t copy_buffer_bytes = 64 * 1024;

// Copies up to Size bytes from In (at *InOffset, or its position) to
// Out (at *OutOffset, or its position).
ssize_t copy_between(int in, off_t *in_offset, int out, off_t *out_offset, size_t size) {
	char *buffer = static_cast<char *>(malloc(copy_buffer_bytes));
	if (!buffer) {
		errno = ENOMEM;
		return -1;
	}
	size_t total = 0;
	int error = 0;
	while (total < size) {
		size_t wanted = size - total < copy_buffer_bytes ? size - total : copy_buffer_bytes;
		ssize_t got = in_offset ? pread(in, buffer, wanted, *in_offset) : read(in, buffer, wanted);
		if (got < 0) {
			if (errno == EINTR && total == 0)
				continue;
			error = errno;
			break;
		}
		if (got == 0)
			break;
		ssize_t put_total = 0;
		while (put_total < got) {
			ssize_t put = out_offset ? pwrite(out, buffer + put_total, got - put_total, *out_offset + put_total)
				: write(out, buffer + put_total, got - put_total);
			if (put < 0) {
				if (errno == EINTR)
					continue;
				error = errno;
				break;
			}
			put_total += put;
		}
		if (in_offset)
			*in_offset += put_total;
		else if (put_total < got)
			lseek(in, put_total - got, SEEK_CUR);
		if (out_offset)
			*out_offset += put_total;
		total += put_total;
		if (put_total < got)
			break;
	}
	free(buffer);
	if (total == 0 && error) {
		errno = error;
		return -1;
	}
	return (ssize_t)total;
}

} // namespace

extern "C" ssize_t sendfile(int out_fd, int in_fd, off_t *offset, size_t count) {
	if (offset && *offset < 0) {
		errno = EINVAL;
		return -1;
	}
	return copy_between(in_fd, offset, out_fd, nullptr, count);
}

// The large file interface's name (off_t is 64 bits wide already).
extern "C" [[gnu::alias("sendfile")]] ssize_t sendfile64(int out_fd, int in_fd, off_t *offset, size_t count);

extern "C" ssize_t copy_file_range(int fd_in, off_t *off_in, int fd_out, off_t *off_out, size_t size,
		unsigned int flags) {
	if (flags != 0 || (off_in && *off_in < 0) || (off_out && *off_out < 0)) {
		errno = EINVAL;
		return -1;
	}
	struct stat in_status, out_status;
	if (fstat(fd_in, &in_status) != 0 || fstat(fd_out, &out_status) != 0)
		return -1;
	if (S_ISDIR(in_status.st_mode) || S_ISDIR(out_status.st_mode)) {
		errno = EISDIR;
		return -1;
	}
	if (!S_ISREG(in_status.st_mode) || !S_ISREG(out_status.st_mode)) {
		errno = EINVAL;
		return -1;
	}
	return copy_between(fd_in, off_in, fd_out, off_out, size);
}
