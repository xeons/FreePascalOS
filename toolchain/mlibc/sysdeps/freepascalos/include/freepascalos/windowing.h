/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 * As an additional permission under section 7 of the GNU General Public
 * License, version 3, this file is covered by the FreePascalOS Platform
 * Linking Exception, version 1.0: independent applications targeting
 * FreePascalOS may link with it under terms of their choice. See the
 * LICENSE.exception file for the exact terms.
 */

/*
 * The display server's protocol for C: the part of
 * userland/lib/windowing/Windowing.Protocol.pas a C program needs to
 * show windows and hear their input, and the calls that do it (header
 * only, over <freepascalos/syscall.h>). Mesa's EGL platform and Vulkan
 * window system integration for FreePascalOS are built on it, and so
 * can any C program.
 *
 * A program connects once (fpos_display_connect: the port "display",
 * RequestHello, EventWelcome with the first display's size, DPI and
 * scale). A window's client area is a section (shared memory) of
 * width x height pixels, 32 bits each ($AARRGGBB in a little endian
 * word: blue, green, red, alpha in memory), a line after another
 * (stride width * 4). The program draws into it and names what it
 * changed (fpos_window_damage); the server composes it. When the user
 * resizes the window the program hears EventResized and gives the
 * window a surface of the new size (fpos_window_set_surface); when the
 * window's scale changes, EventScaleChanged.
 *
 * Every message is one struct fpos_window_message, both ways; the fields
 * each kind uses are documented in Windowing.Protocol.pas. Keep this file
 * in step with it.
 */
#ifndef _FREEPASCALOS_WINDOWING_H
#define _FREEPASCALOS_WINDOWING_H

#include <stdint.h>
#include <string.h>
#include <freepascalos/syscall.h>

#ifdef __cplusplus
extern "C" {
#endif

#define FPOS_WINDOWING_PORT_NAME "display"
#define FPOS_WINDOWING_PROTOCOL_VERSION 1
#define FPOS_WINDOW_TITLE_CAPACITY 96

/* Requests: program to server. */
#define FPOS_REQUEST_HELLO 1
#define FPOS_REQUEST_CREATE_WINDOW 2
#define FPOS_REQUEST_DESTROY_WINDOW 3
#define FPOS_REQUEST_SHOW_WINDOW 4
#define FPOS_REQUEST_MOVE_WINDOW 5
#define FPOS_REQUEST_SET_TITLE 6
#define FPOS_REQUEST_SET_SURFACE 7
#define FPOS_REQUEST_DAMAGE 8
#define FPOS_REQUEST_ACTIVATE 9
#define FPOS_REQUEST_SET_CAPTURE 10
#define FPOS_REQUEST_DESCRIBE_DISPLAY 13
#define FPOS_REQUEST_SET_DISPLAY_MODE 14
#define FPOS_REQUEST_DESCRIBE_DISPLAY_MODE 15
#define FPOS_REQUEST_SET_POINTER_SHAPE 17
#define FPOS_REQUEST_DESCRIBE_WORK_AREA 22
#define FPOS_REQUEST_MANAGE_WINDOW 23
#define FPOS_REQUEST_OFFER_DATA 29
#define FPOS_REQUEST_PROVIDE_DATA 30
#define FPOS_REQUEST_ASK_DATA 31
#define FPOS_REQUEST_ANSWER_DRAG 35
#define FPOS_REQUEST_FINISH_DROP 36
#define FPOS_REQUEST_SET_WINDOW_ICON_PICTURES 44
#define FPOS_REQUEST_ANSWER_PING 46
#define FPOS_REQUEST_SET_POINTER_LOCK 47
#define FPOS_REQUEST_FLASH_WINDOW 51
#define FPOS_REQUEST_SET_WINDOW_FLAGS 59
#define FPOS_REQUEST_SET_SIZE_LIMITS 60
#define FPOS_REQUEST_DESCRIBE_POINTER 62
#define FPOS_REQUEST_SET_WINDOW_OPACITY 63
#define FPOS_REQUEST_SET_POINTER_POSITION 65
#define FPOS_REQUEST_CREATE_POINTER_PICTURE 66
#define FPOS_REQUEST_DESTROY_POINTER_PICTURE 67
#define FPOS_REQUEST_SET_SURFACE_SCALING 72

/* Events: server to program. */
#define FPOS_EVENT_WELCOME 101
#define FPOS_EVENT_WINDOW_CREATED 102
#define FPOS_EVENT_KEY 103
#define FPOS_EVENT_POINTER_MOVE 104
#define FPOS_EVENT_POINTER_BUTTON 105
#define FPOS_EVENT_WHEEL 106
#define FPOS_EVENT_POINTER_LEAVE 107
#define FPOS_EVENT_RESIZED 108
#define FPOS_EVENT_ACTIVATED 109
#define FPOS_EVENT_CLOSE_REQUESTED 110
#define FPOS_EVENT_MOVED 111
#define FPOS_EVENT_SCALE_CHANGED 112
#define FPOS_EVENT_DISPLAY_DESCRIBED 113
#define FPOS_EVENT_DISPLAY_MODE 114
#define FPOS_EVENT_VISIBILITY_CHANGED 115
#define FPOS_EVENT_WORK_AREA 120
#define FPOS_EVENT_DATA_RENDER 126
#define FPOS_EVENT_DATA_DELIVERED 127
#define FPOS_EVENT_CLIPBOARD_LOST 130
#define FPOS_EVENT_DRAG_ENTER 131
#define FPOS_EVENT_DRAG_OVER 132
#define FPOS_EVENT_DRAG_LEAVE 133
#define FPOS_EVENT_DROP 134
#define FPOS_EVENT_PING 143
#define FPOS_EVENT_POINTER_LOCK 144
#define FPOS_EVENT_WINDOW_STATE 155
#define FPOS_EVENT_POINTER_DESCRIBED 157
#define FPOS_EVENT_POINTER_PICTURE_CREATED 158
/* The answer to a damage request naming a surface of a pair (see
   FPOS_SURFACE_BUFFER_PAIR): code is the request's number. */
#define FPOS_EVENT_SURFACE_RELEASED 162

/* The value of a create-window or set-surface request whose section holds
   two surfaces one after the other: the first is shown, and a damage
   request's value names the one to show from then on, whole (its code a
   number the program counts up, answered by FPOS_EVENT_SURFACE_RELEASED,
   after which the server no longer reads the other). The calls below use
   one surface, which the program should draw into only whole frames. */
#define FPOS_SURFACE_BUFFER_PAIR 2

/* fpos_window_set_surface_scaling's filter: each pixel the picture's pixel
   under its centre, or mixed from the four nearest (bilinear). */
#define FPOS_SURFACE_SCALING_NEAREST 0
#define FPOS_SURFACE_SCALING_SMOOTH 1

/* RequestHello's flags. */
#define FPOS_HELLO_ANSWERS_PINGS 0x01

/* Window flags (RequestCreateWindow; RequestSetWindowFlags changes those
   of FPOS_CHANGEABLE_WINDOW_FLAGS). */
#define FPOS_WINDOW_FRAMED 0x01
#define FPOS_WINDOW_RESIZABLE 0x02
#define FPOS_WINDOW_TOPMOST 0x04
#define FPOS_WINDOW_NO_ACTIVATE 0x08
#define FPOS_WINDOW_DESKTOP 0x10
#define FPOS_WINDOW_POPUP_SHAPE 0x20
#define FPOS_WINDOW_NO_TASKBAR 0x40
#define FPOS_WINDOW_NO_MINIMIZE_BUTTON 0x80
#define FPOS_WINDOW_NO_MAXIMIZE_BUTTON 0x100
#define FPOS_WINDOW_NO_CLOSE_BUTTON 0x200
#define FPOS_WINDOW_MINIMIZABLE 0x400
#define FPOS_WINDOW_SURFACE_ALPHA 0x800
#define FPOS_CHANGEABLE_WINDOW_FLAGS                                                                           \
	(FPOS_WINDOW_TOPMOST | FPOS_WINDOW_NO_ACTIVATE | FPOS_WINDOW_NO_TASKBAR | FPOS_WINDOW_NO_MINIMIZE_BUTTON | \
	 FPOS_WINDOW_NO_MAXIMIZE_BUTTON | FPOS_WINDOW_NO_CLOSE_BUTTON | FPOS_WINDOW_MINIMIZABLE)

/* RequestManageWindow's codes. */
#define FPOS_MANAGE_ACTIVATE 1
#define FPOS_MANAGE_MINIMIZE 2
#define FPOS_MANAGE_RESTORE 3
#define FPOS_MANAGE_MAXIMIZE 4
#define FPOS_MANAGE_CLOSE 5
#define FPOS_MANAGE_PLACE 8
#define FPOS_MANAGE_FULL_SCREEN 12
#define FPOS_MANAGE_LEAVE_FULL_SCREEN 13

/* EventWindowState's value and flags. */
#define FPOS_WINDOW_STATE_NORMAL 0
#define FPOS_WINDOW_STATE_MINIMIZED 1
#define FPOS_WINDOW_STATE_MAXIMIZED 2
#define FPOS_WINDOW_STATE_SNAPPED 0x01

/* EventWheel's code. */
#define FPOS_WHEEL_VERTICAL 0
#define FPOS_WHEEL_HORIZONTAL 1

/* EventPointerMove's flags: the pointer is locked to the window, and
   width, height are the motion. */
#define FPOS_POINTER_MOVE_LOCKED 0x01

/* Pointer shapes (RequestSetPointerShape); pictures a program gives
   (RequestCreatePointerPicture) are numbered from
   FPOS_POINTER_CUSTOM_FIRST. */
#define FPOS_POINTER_ARROW 0
#define FPOS_POINTER_RESIZE_HORIZONTAL 1
#define FPOS_POINTER_RESIZE_VERTICAL 2
#define FPOS_POINTER_RESIZE_DIAGONAL_DOWN 3
#define FPOS_POINTER_RESIZE_DIAGONAL_UP 4
#define FPOS_POINTER_TEXT_BEAM 5
#define FPOS_POINTER_BUSY 6
#define FPOS_POINTER_HAND 7
#define FPOS_POINTER_MOVE 8
#define FPOS_POINTER_NOT_ALLOWED 9
#define FPOS_POINTER_CROSSHAIR 10
#define FPOS_POINTER_HIDDEN 11
#define FPOS_POINTER_CUSTOM_FIRST 64
#define FPOS_MAXIMUM_POINTER_PICTURE_SIDE 128

/* Displays (EventDisplayDescribed, EventDisplayMode, EventWorkArea). */
#define FPOS_WINDOWING_DISPLAY_EXISTS 0x01
#define FPOS_WINDOWING_DISPLAY_MODE_CURRENT 0x01

/* The clipboard and drags: where data is offered and its formats. */
#define FPOS_DATA_SOURCE_CLIPBOARD 0
#define FPOS_DATA_SOURCE_DRAG 1
#define FPOS_DATA_SOURCE_PRIMARY 2
#define FPOS_DATA_FORMAT_TEXT 1
#define FPOS_DATA_FORMAT_PNG 2
#define FPOS_DATA_FORMAT_BGRA 3
#define FPOS_DATA_FORMAT_FILE_LIST 4
#define FPOS_DATA_AVAILABLE 0x01
#define FPOS_MAXIMUM_DATA_BYTES (64 * 1024 * 1024)
#define FPOS_DROP_EFFECT_COPY 0x01
#define FPOS_DROP_EFFECT_MOVE 0x02
#define FPOS_DROP_EFFECT_LINK 0x04

/* Window icons given as pictures (RequestSetWindowIconPictures). */
#define FPOS_MAXIMUM_ICON_PICTURES 8
#define FPOS_MAXIMUM_ICON_SIDE 256
#define FPOS_MAXIMUM_ICON_PICTURE_BYTES (1024 * 1024)

/* EventKey's code: scan code set 1, extended keys with this bit. */
#define FPOS_KEY_CODE_EXTENDED 0x100
#define FPOS_KEY_ESCAPE 0x01

struct fpos_window_message {
	uint32_t kind;
	uint32_t window;
	int32_t left;
	int32_t top;
	int32_t width;
	int32_t height;
	int32_t surface_width;
	int32_t surface_height;
	uint32_t code;
	int32_t value;
	uint32_t character;
	uint32_t modifiers;
	uint32_t flags;
	uint32_t reserved;
	char text[FPOS_WINDOW_TITLE_CAPACITY];
};

/* Events read while waiting for a reply, kept for fpos_display_next_event. */
#define FPOS_DISPLAY_KEPT_EVENTS 64

struct fpos_display;

/* Called with EventDataRender as soon as it arrives, whatever the program
   is waiting for: the server asks for a format the program offered and
   holds the asker until it comes (fpos_display_provide_data). */
typedef void fpos_data_render_handler(struct fpos_display *display, const struct fpos_window_message *request,
				      void *context);

struct fpos_display {
	int64_t channel;
	int broken;
	/* The first display, from EventWelcome (and EventScaleChanged for
	   window 0): pixels, dots per inch, scale in percent. */
	int32_t screen_width;
	int32_t screen_height;
	uint32_t dpi;
	uint32_t scale;
	unsigned kept_first;
	unsigned kept_count;
	struct fpos_window_message kept[FPOS_DISPLAY_KEPT_EVENTS];
	/* Without a handler a request to render is answered with no bytes,
	   so the program asking is not held up. */
	fpos_data_render_handler *data_render;
	void *data_render_context;
};

struct fpos_window {
	struct fpos_display *display;
	uint32_t number;
	/* The surface: a section of width x height pixels mapped at pixels. */
	int64_t section;
	uint32_t *pixels;
	int32_t width;
	int32_t height;
	/* The window's scale in percent (EventScaleChanged). */
	uint32_t scale;
};

/* A length in logical units (1/96 inch) in pixels at a scale, rounded. */
static inline int32_t fpos_logical_to_pixels(int32_t value, uint32_t scale)
{
	if (value >= 0)
		return (value * (int32_t)scale + 50) / 100;
	return -((-value * (int32_t)scale + 50) / 100);
}

static inline struct fpos_window_message fpos_window_message_new(uint32_t kind, uint32_t window)
{
	struct fpos_window_message message;
	memset(&message, 0, sizeof(message));
	message.kind = kind;
	message.window = window;
	return message;
}

static inline void fpos_window_message_set_text(struct fpos_window_message *message, const char *text)
{
	size_t length = text ? strlen(text) : 0;
	if (length > FPOS_WINDOW_TITLE_CAPACITY - 1)
		length = FPOS_WINDOW_TITLE_CAPACITY - 1;
	memcpy(message->text, text, length);
	message->text[length] = 0;
}

/* Sends a request, with a handle when handle >= 0 (it stays ours). 0 or
   a negative error. */
static inline int fpos_display_send(struct fpos_display *display, const struct fpos_window_message *message,
				    int64_t handle)
{
	struct fpos_message kernel_message;
	long result;
	kernel_message.data = (uint64_t)(uintptr_t)message;
	kernel_message.length = sizeof(*message);
	kernel_message.handles = handle >= 0 ? (uint64_t)(uintptr_t)&handle : 0;
	kernel_message.handle_count = handle >= 0 ? 1 : 0;
	result = fpos_syscall2(FPOS_CALL_SEND_MESSAGE, display->channel, (long)&kernel_message);
	if (result < 0 && result != -FPOS_ERROR_WOULD_BLOCK)
		display->broken = 1;
	return result < 0 ? (int)result : 0;
}

/* Whether events of a kind come with a handle the program keeps (a
   section holding data). */
static inline int fpos_event_keeps_handle(uint32_t kind)
{
	return kind == FPOS_EVENT_DATA_DELIVERED;
}

/* The handle that came with a message (a section), now the caller's to
   close; -1 if none came. Taken once: the message no longer holds it. */
static inline int64_t fpos_message_take_handle(struct fpos_window_message *message)
{
	int64_t handle = (int64_t)message->reserved - 1;
	message->reserved = 0;
	return handle;
}

/* Closes the handle a message still holds, if any. */
static inline void fpos_message_release(struct fpos_window_message *message)
{
	int64_t handle = fpos_message_take_handle(message);
	if (handle >= 0)
		fpos_syscall1(FPOS_CALL_CLOSE, handle);
}

/* Sends RequestProvideData: length bytes of a format (a section made for
   them), for the clipboard or the drag going on; data NULL: the program
   has none to give after all (the format is dropped). 0, or a negative
   error. */
static inline int fpos_display_provide_data(struct fpos_display *display, uint32_t source, uint32_t format,
					    const void *data, uint32_t length);

/* One message from the channel without waiting: 1, or 0 if none is
   there (or the connection broke: display->broken). EventPing is
   answered and EventDataRender handed to display->data_render here; a
   handle that comes with an event the program keeps is held in the
   message (fpos_message_take_handle), any other is closed. */
static inline int fpos_display_receive(struct fpos_display *display, struct fpos_window_message *message)
{
	for (;;) {
		struct fpos_message kernel_message;
		int64_t handle = -1;
		long result;
		kernel_message.data = (uint64_t)(uintptr_t)message;
		kernel_message.length = sizeof(*message);
		kernel_message.handles = (uint64_t)(uintptr_t)&handle;
		kernel_message.handle_count = 1;
		result = fpos_syscall2(FPOS_CALL_RECEIVE_MESSAGE, display->channel, (long)&kernel_message);
		if (result == -FPOS_ERROR_WOULD_BLOCK)
			return 0;
		if (result < 0) {
			display->broken = 1;
			return 0;
		}
		if (kernel_message.handle_count == 0)
			handle = -1;
		if (kernel_message.length != sizeof(*message)) {
			if (handle >= 0)
				fpos_syscall1(FPOS_CALL_CLOSE, handle);
			continue;
		}
		message->reserved = 0;
		if (handle >= 0) {
			if (fpos_event_keeps_handle(message->kind) && handle < (int64_t)UINT32_MAX)
				message->reserved = (uint32_t)(handle + 1);
			else
				fpos_syscall1(FPOS_CALL_CLOSE, handle);
		}
		if (message->kind == FPOS_EVENT_PING) {
			struct fpos_window_message answer = fpos_window_message_new(FPOS_REQUEST_ANSWER_PING, 0);
			answer.value = message->value;
			fpos_display_send(display, &answer, -1);
			continue;
		}
		if (message->kind == FPOS_EVENT_DATA_RENDER) {
			if (display->data_render)
				display->data_render(display, message, display->data_render_context);
			else
				fpos_display_provide_data(display, (uint32_t)message->value, message->code, 0, 0);
			continue;
		}
		return 1;
	}
}

/* Waits up to timeout milliseconds (FPOS_INFINITE_WAIT: for ever) for
   something on the channel. 1 if there is something to read. */
static inline int fpos_display_wait(struct fpos_display *display, int64_t timeout)
{
	int64_t handle = display->channel;
	if (display->kept_count > 0)
		return 1;
	return fpos_syscall4(FPOS_CALL_WAIT_FOR_HANDLES, (long)&handle, 1, (long)timeout, 0) >= 0;
}

static inline void fpos_display_keep(struct fpos_display *display, const struct fpos_window_message *message)
{
	if (display->kept_count == FPOS_DISPLAY_KEPT_EVENTS) {
		fpos_message_release(&display->kept[display->kept_first]);
		display->kept_first = (display->kept_first + 1) % FPOS_DISPLAY_KEPT_EVENTS;
		display->kept_count--;
	}
	display->kept[(display->kept_first + display->kept_count) % FPOS_DISPLAY_KEPT_EVENTS] = *message;
	display->kept_count++;
}

/* The next event, kept or on the channel, without waiting: 1, or 0. */
static inline int fpos_display_next_event(struct fpos_display *display, struct fpos_window_message *message)
{
	if (display->kept_count > 0) {
		*message = display->kept[display->kept_first];
		display->kept_first = (display->kept_first + 1) % FPOS_DISPLAY_KEPT_EVENTS;
		display->kept_count--;
		return 1;
	}
	return fpos_display_receive(display, message);
}

/* The next message of a kind (a reply), waiting up to timeout
   milliseconds; what else comes meanwhile is kept. 1, or 0. */
static inline int fpos_display_wait_for(struct fpos_display *display, uint32_t kind, int64_t timeout,
					struct fpos_window_message *message)
{
	for (;;) {
		int64_t handle = display->channel;
		while (fpos_display_receive(display, message)) {
			if (message->kind == kind)
				return 1;
			fpos_display_keep(display, message);
		}
		if (display->broken)
			return 0;
		if (fpos_syscall4(FPOS_CALL_WAIT_FOR_HANDLES, (long)&handle, 1, (long)timeout, 0) < 0)
			return 0;
	}
}

/* Connects to the display server (waiting up to about five seconds for
   it to start). 0, or a negative error (-FPOS_ERROR_NOT_FOUND: there is
   no display server). */
static inline int fpos_display_connect(struct fpos_display *display)
{
	struct fpos_window_message message;
	int attempt;
	memset(display, 0, sizeof(*display));
	display->channel = -1;
	for (attempt = 0; attempt < 50; attempt++) {
		long channel = fpos_syscall1(FPOS_CALL_CONNECT_PORT, (long)FPOS_WINDOWING_PORT_NAME);
		if (channel >= 0) {
			display->channel = channel;
			break;
		}
		if (attempt == 49)
			return (int)channel;
		fpos_syscall1(FPOS_CALL_SLEEP, 100);
	}
	message = fpos_window_message_new(FPOS_REQUEST_HELLO, 0);
	message.value = FPOS_WINDOWING_PROTOCOL_VERSION;
	message.flags = FPOS_HELLO_ANSWERS_PINGS;
	fpos_display_send(display, &message, -1);
	if (!fpos_display_wait_for(display, FPOS_EVENT_WELCOME, 5000, &message)) {
		fpos_syscall1(FPOS_CALL_CLOSE, display->channel);
		display->channel = -1;
		return -FPOS_ERROR_TIMED_OUT;
	}
	display->screen_width = message.width;
	display->screen_height = message.height;
	display->dpi = (uint32_t)message.value;
	display->scale = message.code;
	return 0;
}

static inline void fpos_display_disconnect(struct fpos_display *display)
{
	if (display->channel >= 0)
		fpos_syscall1(FPOS_CALL_CLOSE, display->channel);
	display->channel = -1;
}

/* A new surface section of width x height pixels, mapped. 0, or a
   negative error. */
static inline int fpos_surface_create(int32_t width, int32_t height, int64_t *section, uint32_t **pixels)
{
	uint64_t length;
	long handle, address;
	if (width < 1)
		width = 1;
	if (height < 1)
		height = 1;
	length = ((uint64_t)width * (uint64_t)height * 4 + 4095) & ~(uint64_t)4095;
	handle = fpos_syscall1(FPOS_CALL_CREATE_SECTION, (long)length);
	if (handle < 0)
		return (int)handle;
	address = fpos_syscall3(FPOS_CALL_MAP_HANDLE, handle, 0, (long)length);
	if (address < 0) {
		fpos_syscall1(FPOS_CALL_CLOSE, handle);
		return (int)address;
	}
	*section = handle;
	*pixels = (uint32_t *)(uintptr_t)address;
	return 0;
}

static inline void fpos_surface_destroy(int64_t section, uint32_t *pixels)
{
	if (pixels)
		fpos_syscall1(FPOS_CALL_FREE_MEMORY, (long)pixels);
	if (section >= 0)
		fpos_syscall1(FPOS_CALL_CLOSE, section);
}

/* A window with a client area of width x height pixels at (left, top)
   in logical units, titled, with FPOS_WINDOW_* flags; hidden until
   fpos_window_show. 0, or a negative error. */
static inline int fpos_window_create(struct fpos_display *display, int32_t left, int32_t top, int32_t width,
				     int32_t height, const char *title, uint32_t flags, struct fpos_window *window)
{
	struct fpos_window_message message;
	int error;
	memset(window, 0, sizeof(*window));
	window->display = display;
	window->section = -1;
	error = fpos_surface_create(width, height, &window->section, &window->pixels);
	if (error < 0)
		return error;
	window->width = width;
	window->height = height;
	window->scale = display->scale;
	message = fpos_window_message_new(FPOS_REQUEST_CREATE_WINDOW, 0);
	message.left = left;
	message.top = top;
	message.surface_width = width;
	message.surface_height = height;
	message.flags = flags;
	fpos_window_message_set_text(&message, title);
	fpos_display_send(display, &message, window->section);
	if (!fpos_display_wait_for(display, FPOS_EVENT_WINDOW_CREATED, 5000, &message)) {
		fpos_surface_destroy(window->section, window->pixels);
		window->section = -1;
		window->pixels = 0;
		return -FPOS_ERROR_TIMED_OUT;
	}
	window->number = message.window;
	return 0;
}

static inline void fpos_window_show(struct fpos_window *window, int visible)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_SHOW_WINDOW, window->number);
	message.value = visible ? 1 : 0;
	fpos_display_send(window->display, &message, -1);
}

static inline void fpos_window_set_title(struct fpos_window *window, const char *title)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_SET_TITLE, window->number);
	fpos_window_message_set_text(&message, title);
	fpos_display_send(window->display, &message, -1);
}

/* Gives the window a new surface of width x height pixels (after
   EventResized or EventScaleChanged); the old one is unmapped. 0, or a
   negative error (the old surface then stays). */
static inline int fpos_window_set_surface(struct fpos_window *window, int32_t width, int32_t height)
{
	struct fpos_window_message message;
	int64_t section = -1;
	uint32_t *pixels = 0;
	int error = fpos_surface_create(width, height, &section, &pixels);
	if (error < 0)
		return error;
	message = fpos_window_message_new(FPOS_REQUEST_SET_SURFACE, window->number);
	message.surface_width = width;
	message.surface_height = height;
	fpos_display_send(window->display, &message, section);
	fpos_surface_destroy(window->section, window->pixels);
	window->section = section;
	window->pixels = pixels;
	window->width = width;
	window->height = height;
	return 0;
}

/* Tells the server what changed, in surface pixels. */
static inline void fpos_window_damage(struct fpos_window *window, int32_t left, int32_t top, int32_t width,
				      int32_t height)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_DAMAGE, window->number);
	message.left = left;
	message.top = top;
	message.width = width;
	message.height = height;
	fpos_display_send(window->display, &message, -1);
}

/* Shows the picture of picture_width x picture_height pixels at the top
   left of the surface stretched (or shrunk) over (left, top, width,
   height) of the client area, in surface pixels, the rest of the client
   area filled with background (0xRRGGBB); the picture's alpha is not
   used. It holds for later surfaces too. A program with a small picture
   (an emulator's frame) hands it over as it is and the server scales it
   once as it composes. A picture_width or picture_height of 0 shows the
   surface as it is again. Damage the picture's pixels as usual. */
static inline void fpos_window_set_surface_scaling(struct fpos_window *window, int32_t picture_width,
						   int32_t picture_height, int32_t left, int32_t top, int32_t width,
						   int32_t height, uint32_t filter, uint32_t background)
{
	struct fpos_window_message message =
		fpos_window_message_new(FPOS_REQUEST_SET_SURFACE_SCALING, window->number);
	message.surface_width = picture_width;
	message.surface_height = picture_height;
	message.left = left;
	message.top = top;
	message.width = width;
	message.height = height;
	message.code = filter;
	message.value = (int32_t)(background & 0xFFFFFF);
	fpos_display_send(window->display, &message, -1);
}

static inline void fpos_window_destroy(struct fpos_window *window)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_DESTROY_WINDOW, window->number);
	if (window->number)
		fpos_display_send(window->display, &message, -1);
	fpos_surface_destroy(window->section, window->pixels);
	window->section = -1;
	window->pixels = 0;
	window->number = 0;
}

/* --- Sections of data -------------------------------------------------------- */

/* A new section of at least length bytes (whole pages), mapped. 0, or a
   negative error. */
static inline int fpos_section_create(uint64_t length, int64_t *section, void **address)
{
	long handle, mapped;
	length = (length + 4095) & ~(uint64_t)4095;
	if (length == 0)
		length = 4096;
	handle = fpos_syscall1(FPOS_CALL_CREATE_SECTION, (long)length);
	if (handle < 0)
		return (int)handle;
	mapped = fpos_syscall4(FPOS_CALL_MAP_HANDLE, handle, 0, (long)length, 0);
	if (mapped < 0) {
		fpos_syscall1(FPOS_CALL_CLOSE, handle);
		return (int)mapped;
	}
	*section = handle;
	*address = (void *)(uintptr_t)mapped;
	return 0;
}

/* Maps length bytes of a section that came with a message; 0 on failure. */
static inline void *fpos_section_map(int64_t section, uint64_t length)
{
	long mapped;
	length = (length + 4095) & ~(uint64_t)4095;
	if (length == 0)
		return 0;
	mapped = fpos_syscall4(FPOS_CALL_MAP_HANDLE, section, 0, (long)length, 0);
	return mapped < 0 ? 0 : (void *)(uintptr_t)mapped;
}

static inline void fpos_section_destroy(int64_t section, void *address)
{
	if (address)
		fpos_syscall1(FPOS_CALL_FREE_MEMORY, (long)address);
	if (section >= 0)
		fpos_syscall1(FPOS_CALL_CLOSE, section);
}

/* --- More of a window -------------------------------------------------------- */

static inline void fpos_window_send(struct fpos_window *window, uint32_t kind, int32_t value)
{
	struct fpos_window_message message = fpos_window_message_new(kind, window->number);
	message.value = value;
	fpos_display_send(window->display, &message, -1);
}

/* Moves the client area's top left to (left, top), logical units of the
   desktop. */
static inline void fpos_window_move(struct fpos_window *window, int32_t left, int32_t top)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_MOVE_WINDOW, window->number);
	message.left = left;
	message.top = top;
	fpos_display_send(window->display, &message, -1);
}

/* Brings the window to the front and gives it the keyboard. */
static inline void fpos_window_activate(struct fpos_window *window)
{
	fpos_window_send(window, FPOS_REQUEST_ACTIVATE, 0);
}

/* FPOS_MANAGE_*: minimizes, restores, maximizes the window, makes it
   cover its display (FPOS_MANAGE_FULL_SCREEN) and back. */
static inline void fpos_window_manage(struct fpos_window *window, uint32_t code)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_MANAGE_WINDOW, window->number);
	message.code = code;
	fpos_display_send(window->display, &message, -1);
}

/* The flags of FPOS_CHANGEABLE_WINDOW_FLAGS the window has from now on. */
static inline void fpos_window_set_flags(struct fpos_window *window, uint32_t flags)
{
	fpos_window_send(window, FPOS_REQUEST_SET_WINDOW_FLAGS, (int32_t)(flags & FPOS_CHANGEABLE_WINDOW_FLAGS));
}

/* The sizes its borders may be dragged to, logical units (0: the theme's
   smallest; no limit for the largest). */
static inline void fpos_window_set_size_limits(struct fpos_window *window, int32_t smallest_width,
					       int32_t smallest_height, int32_t largest_width, int32_t largest_height)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_SET_SIZE_LIMITS, window->number);
	message.left = smallest_width;
	message.top = smallest_height;
	message.width = largest_width;
	message.height = largest_height;
	fpos_display_send(window->display, &message, -1);
}

/* 0 (invisible) to 255 (opaque). */
static inline void fpos_window_set_opacity(struct fpos_window *window, uint32_t opacity)
{
	fpos_window_send(window, FPOS_REQUEST_SET_WINDOW_OPACITY, (int32_t)(opacity > 255 ? 255 : opacity));
}

/* Asks for the user's attention (its taskbar button flashes) until it is
   activated; 0 stops. */
static inline void fpos_window_flash(struct fpos_window *window, int flashing)
{
	fpos_window_send(window, FPOS_REQUEST_FLASH_WINDOW, flashing ? 1 : 0);
}

/* The pointer's shape over the whole client area (FPOS_POINTER_*, or one
   made with fpos_display_create_pointer_picture). */
static inline void fpos_window_set_pointer_shape(struct fpos_window *window, uint32_t shape)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_SET_POINTER_SHAPE, window->number);
	message.code = shape;
	message.value = 0;
	fpos_display_send(window->display, &message, -1);
}

/* Asks for the pointer to be locked to the (active) window: hidden, kept
   where it is, every motion sent as EventPointerMove with
   FPOS_POINTER_MOVE_LOCKED. Answered by EventPointerLock; 0 lets it go. */
static inline void fpos_window_set_pointer_lock(struct fpos_window *window, int locked)
{
	fpos_window_send(window, FPOS_REQUEST_SET_POINTER_LOCK, locked ? 1 : 0);
}

/* Every pointer event goes to the window until released. */
static inline void fpos_window_set_capture(struct fpos_window *window, int captured)
{
	fpos_window_send(window, FPOS_REQUEST_SET_CAPTURE, captured ? 1 : 0);
}

/* The window's icon as pictures of a few sizes: count of them (at most
   FPOS_MAXIMUM_ICON_PICTURES, 0 for none), each widths[i] x heights[i]
   (1 to FPOS_MAXIMUM_ICON_SIDE) pixels of blue, green, red, alpha
   (straight), lines from the top. 0, or a negative error. */
static inline int fpos_window_set_icon_pictures(struct fpos_window *window, unsigned count,
						const uint32_t *const *pictures, const int32_t *widths,
						const int32_t *heights)
{
	struct fpos_window_message message;
	uint64_t length = 0;
	int64_t section = -1;
	void *address = 0;
	unsigned char *place;
	unsigned index;
	int error;
	if (count > FPOS_MAXIMUM_ICON_PICTURES)
		return -FPOS_ERROR_INVALID_ARGUMENT;
	for (index = 0; index < count; index++) {
		if (widths[index] < 1 || heights[index] < 1 || widths[index] > FPOS_MAXIMUM_ICON_SIDE ||
		    heights[index] > FPOS_MAXIMUM_ICON_SIDE)
			return -FPOS_ERROR_INVALID_ARGUMENT;
		length += 8 + (uint64_t)widths[index] * (uint64_t)heights[index] * 4;
	}
	if (length > FPOS_MAXIMUM_ICON_PICTURE_BYTES)
		return -FPOS_ERROR_INVALID_ARGUMENT;
	message = fpos_window_message_new(FPOS_REQUEST_SET_WINDOW_ICON_PICTURES, window->number);
	message.code = count;
	message.width = (int32_t)length;
	if (count == 0) {
		fpos_display_send(window->display, &message, -1);
		return 0;
	}
	error = fpos_section_create(length, &section, &address);
	if (error < 0)
		return error;
	place = (unsigned char *)address;
	for (index = 0; index < count; index++) {
		uint32_t width = (uint32_t)widths[index], height = (uint32_t)heights[index];
		memcpy(place, &width, 4);
		memcpy(place + 4, &height, 4);
		memcpy(place + 8, pictures[index], (size_t)width * height * 4);
		place += 8 + (size_t)width * height * 4;
	}
	fpos_display_send(window->display, &message, section);
	fpos_section_destroy(section, address);
	return 0;
}

/* --- The pointer -------------------------------------------------------------- */

/* A pointer shape of a picture of width x height pixels (1 to
   FPOS_MAXIMUM_POINTER_PICTURE_SIDE; blue, green, red, alpha, straight)
   with its hotspot; the shape's number (FPOS_POINTER_CUSTOM_FIRST or
   more), or 0 if refused. */
static inline uint32_t fpos_display_create_pointer_picture(struct fpos_display *display, int32_t hotspot_x,
							     int32_t hotspot_y, int32_t width, int32_t height,
							     const uint32_t *pixels)
{
	struct fpos_window_message message;
	uint64_t length;
	int64_t section = -1;
	void *address = 0;
	uint32_t side;
	if (width < 1 || height < 1 || width > FPOS_MAXIMUM_POINTER_PICTURE_SIDE ||
	    height > FPOS_MAXIMUM_POINTER_PICTURE_SIDE)
		return 0;
	length = 8 + (uint64_t)width * (uint64_t)height * 4;
	if (fpos_section_create(length, &section, &address) < 0)
		return 0;
	side = (uint32_t)width;
	memcpy(address, &side, 4);
	side = (uint32_t)height;
	memcpy((unsigned char *)address + 4, &side, 4);
	memcpy((unsigned char *)address + 8, pixels, (size_t)width * height * 4);
	message = fpos_window_message_new(FPOS_REQUEST_CREATE_POINTER_PICTURE, 0);
	message.left = hotspot_x;
	message.top = hotspot_y;
	message.width = (int32_t)length;
	fpos_display_send(display, &message, section);
	fpos_section_destroy(section, address);
	if (!fpos_display_wait_for(display, FPOS_EVENT_POINTER_PICTURE_CREATED, 5000, &message))
		return 0;
	return message.code;
}

static inline void fpos_display_destroy_pointer_picture(struct fpos_display *display, uint32_t shape)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_DESTROY_POINTER_PICTURE, 0);
	message.code = shape;
	fpos_display_send(display, &message, -1);
}

/* Puts the pointer at (left, top), logical units of the desktop (refused
   while the pointer is locked). */
static inline void fpos_display_set_pointer_position(struct fpos_display *display, int32_t left, int32_t top)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_SET_POINTER_POSITION, 0);
	message.left = left;
	message.top = top;
	fpos_display_send(display, &message, -1);
}

/* Where the pointer is on the desktop (logical units) and the buttons
   held (bit N for button N). 1, or 0 without an answer. */
static inline int fpos_display_describe_pointer(struct fpos_display *display, int32_t *left, int32_t *top,
						uint32_t *buttons)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_DESCRIBE_POINTER, 0);
	fpos_display_send(display, &message, -1);
	if (!fpos_display_wait_for(display, FPOS_EVENT_POINTER_DESCRIBED, 5000, &message))
		return 0;
	*left = message.left;
	*top = message.top;
	*buttons = message.code;
	return 1;
}

/* --- Displays ----------------------------------------------------------------- */

struct fpos_screen_description {
	/* Pixels, dots per inch, scale in percent. */
	int32_t width;
	int32_t height;
	uint32_t dpi;
	uint32_t scale;
	/* Its place and size on the desktop, logical units. */
	int32_t left;
	int32_t top;
	int32_t logical_width;
	int32_t logical_height;
};

static inline int fpos_display_read_description(const struct fpos_window_message *message,
						struct fpos_screen_description *description)
{
	memset(description, 0, sizeof(*description));
	if ((message->flags & FPOS_WINDOWING_DISPLAY_EXISTS) == 0)
		return 0;
	description->width = message->width;
	description->height = message->height;
	description->dpi = (uint32_t)message->value;
	description->scale = message->code;
	description->left = message->left;
	description->top = message->top;
	description->logical_width = message->surface_width;
	description->logical_height = message->surface_height;
	return 1;
}

/* Display number (0 the first): 1 and its description, or 0 if there is
   no such display. */
static inline int fpos_display_describe(struct fpos_display *display, uint32_t number,
					struct fpos_screen_description *description)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_DESCRIBE_DISPLAY, 0);
	message.code = number;
	fpos_display_send(display, &message, -1);
	if (!fpos_display_wait_for(display, FPOS_EVENT_DISPLAY_DESCRIBED, 5000, &message)) {
		memset(description, 0, sizeof(*description));
		return 0;
	}
	return fpos_display_read_description(&message, description);
}

/* A display's mode numbered index (smallest first): 1 with its size and
   whether the display has it now, 0 past the last. */
static inline int fpos_display_describe_mode(struct fpos_display *display, uint32_t number, uint32_t index,
					     int32_t *width, int32_t *height, int *current)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_DESCRIBE_DISPLAY_MODE, 0);
	message.code = number;
	message.value = (int32_t)index;
	fpos_display_send(display, &message, -1);
	if (!fpos_display_wait_for(display, FPOS_EVENT_DISPLAY_MODE, 5000, &message))
		return 0;
	if (message.width <= 0 || message.height <= 0)
		return 0;
	*width = message.width;
	*height = message.height;
	*current = (message.flags & FPOS_WINDOWING_DISPLAY_MODE_CURRENT) != 0;
	return 1;
}

/* Sets a mode of the display's list (until the server ends); 1 and the
   display as it is then, 0 without an answer. */
static inline int fpos_display_set_mode(struct fpos_display *display, uint32_t number, int32_t width, int32_t height,
					struct fpos_screen_description *description)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_SET_DISPLAY_MODE, 0);
	message.code = number;
	message.width = width;
	message.height = height;
	fpos_display_send(display, &message, -1);
	if (!fpos_display_wait_for(display, FPOS_EVENT_DISPLAY_DESCRIBED, 5000, &message)) {
		memset(description, 0, sizeof(*description));
		return 0;
	}
	return fpos_display_read_description(&message, description);
}

/* The part of a display windows are maximized into (what the shell's
   taskbar leaves), logical units of the desktop. 1, or 0. */
static inline int fpos_display_describe_work_area(struct fpos_display *display, uint32_t number, int32_t *left,
						  int32_t *top, int32_t *width, int32_t *height)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_DESCRIBE_WORK_AREA, 0);
	message.code = number;
	fpos_display_send(display, &message, -1);
	if (!fpos_display_wait_for(display, FPOS_EVENT_WORK_AREA, 5000, &message))
		return 0;
	if ((message.flags & FPOS_WINDOWING_DISPLAY_EXISTS) == 0)
		return 0;
	*left = message.left;
	*top = message.top;
	*width = message.width;
	*height = message.height;
	return 1;
}

/* --- The clipboard and drags --------------------------------------------------- */

/* Offers data in the formats of the mask (bit N - 1 for format N; 0
   empties the clipboard) under the program's own number for the offer;
   the program then owns the clipboard (or the drag's data). */
static inline void fpos_display_offer_data(struct fpos_display *display, uint32_t source, uint32_t formats,
					   uint32_t offer)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_OFFER_DATA, 0);
	message.value = (int32_t)source;
	message.flags = formats;
	message.code = offer;
	fpos_display_send(display, &message, -1);
}

static inline int fpos_display_provide_data(struct fpos_display *display, uint32_t source, uint32_t format,
					    const void *data, uint32_t length)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_PROVIDE_DATA, 0);
	int64_t section = -1;
	void *address = 0;
	int error;
	message.value = (int32_t)source;
	message.code = format;
	if (!data || length > FPOS_MAXIMUM_DATA_BYTES)
		return fpos_display_send(display, &message, -1);
	message.flags = FPOS_DATA_AVAILABLE;
	message.width = (int32_t)length;
	if (length == 0)
		return fpos_display_send(display, &message, -1);
	error = fpos_section_create(length, &section, &address);
	if (error < 0) {
		message.flags = 0;
		message.width = 0;
		fpos_display_send(display, &message, -1);
		return error;
	}
	memcpy(address, data, length);
	error = fpos_display_send(display, &message, section);
	fpos_section_destroy(section, address);
	return error;
}

/* Asks for a format of the clipboard or the drag; 1 with its bytes in a
   new section (*section, mapped at *data, *length bytes: the caller
   frees it with fpos_section_destroy), 0 if there is no such data. */
static inline int fpos_display_ask_data(struct fpos_display *display, uint32_t source, uint32_t format,
					int64_t timeout, int64_t *section, void **data, uint32_t *length)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_ASK_DATA, 0);
	*section = -1;
	*data = 0;
	*length = 0;
	message.value = (int32_t)source;
	message.code = format;
	fpos_display_send(display, &message, -1);
	for (;;) {
		if (!fpos_display_wait_for(display, FPOS_EVENT_DATA_DELIVERED, timeout, &message))
			return 0;
		if ((uint32_t)message.value == source && message.code == format)
			break;
		fpos_message_release(&message);
	}
	*section = fpos_message_take_handle(&message);
	if ((message.flags & FPOS_DATA_AVAILABLE) == 0) {
		fpos_section_destroy(*section, 0);
		*section = -1;
		return 0;
	}
	*length = message.width > 0 ? (uint32_t)message.width : 0;
	if (*length > 0 && *section >= 0) {
		*data = fpos_section_map(*section, *length);
		if (!*data) {
			fpos_section_destroy(*section, 0);
			*section = -1;
			*length = 0;
			return 0;
		}
	}
	return 1;
}

/* The answer to EventDragEnter and EventDragOver: what a drop would do
   (one FPOS_DROP_EFFECT_* of those allowed, 0 none). */
static inline void fpos_window_answer_drag(struct fpos_window *window, int32_t drag, uint32_t effect)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_ANSWER_DRAG, window->number);
	message.value = drag;
	message.code = effect;
	fpos_display_send(window->display, &message, -1);
}

/* After EventDrop: what the drop did (0: refused). */
static inline void fpos_window_finish_drop(struct fpos_window *window, int32_t drag, uint32_t effect)
{
	struct fpos_window_message message = fpos_window_message_new(FPOS_REQUEST_FINISH_DROP, window->number);
	message.value = drag;
	message.code = effect;
	fpos_display_send(window->display, &message, -1);
}

#ifdef __cplusplus
}
#endif

#endif /* _FREEPASCALOS_WINDOWING_H */
