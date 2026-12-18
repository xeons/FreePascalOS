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
 * Game controllers: /dev/gamepads (shared/Abi.Gamepads.inc,
 * docs/architecture/game-controllers.md).
 *
 *   int fd = open(FPOS_GAMEPADS_PATH, O_RDWR | O_NONBLOCK | O_CLOEXEC);
 *   struct fpos_gamepad_event events[32];
 *   ssize_t bytes = read(fd, events, sizeof(events));  // EAGAIN: none
 *   for each FPOS_GAMEPAD_EVENT_CONNECTED: fpos_gamepads_describe(fd, slot, &d)
 *   fpos_gamepads_set_rumble(fd, slot, 0xFFFF, 0x8000, 0, 0);
 *
 * Every open has its own queue of events: any number of programs can
 * read the controllers at once. The descriptor is readable (poll) while
 * events wait. Buttons, hats, connections and battery changes are each
 * an event; an axis, a touch or a motion sensor that changes again
 * before it is read gives one event with its latest value.
 *
 * The functions return 0 on success and the kernel's negative error
 * code on failure (FPOS_ERROR_NOT_FOUND: no controller in the slot).
 * They need no C library (the header compiles freestanding).
 */
#ifndef _FREEPASCALOS_GAMEPADS_H
#define _FREEPASCALOS_GAMEPADS_H

#include <freepascalos/abi.h>
#include <freepascalos/syscall.h>

#ifdef __cplusplus
extern "C" {
#endif

#define FPOS_GAMEPADS_PATH "/dev/gamepads"
#define FPOS_GAMEPAD_INJECTOR_PATH "/dev/gamepadinjector"

/* Zeroes a record (no memset: the header needs no C library). */
static inline void fpos_gamepads_zero(void *record, unsigned long size) {
	unsigned char *bytes = (unsigned char *)record;
	unsigned long index;
	for (index = 0; index < size; index++)
		bytes[index] = 0;
}

static inline int fpos_gamepads_control(int fd, unsigned long request, void *record, unsigned long size,
		long direction) {
	long result = fpos_syscall6(FPOS_CALL_CONTROL_HANDLE_WITH_DATA, fd, (long)request, (long)record,
		(long)size, direction, 0);
	return result < 0 ? (int)result : 0;
}

/* Bit N set: slot N has a controller. */
static inline long fpos_gamepads_connected(int fd) {
	return fpos_syscall3(FPOS_CALL_CONTROL_HANDLE, fd, FPOS_CONTROL_GAMEPAD_LIST_CONNECTED, 0);
}

static inline int fpos_gamepads_describe(int fd, int slot, struct fpos_gamepad_description *description) {
	fpos_gamepads_zero(description, sizeof(*description));
	description->slot = (uint32_t)slot;
	return fpos_gamepads_control(fd, FPOS_CONTROL_GAMEPAD_DESCRIBE, description, sizeof(*description),
		FPOS_CONTROL_DATA_IN | FPOS_CONTROL_DATA_OUT);
}

static inline int fpos_gamepads_get_state(int fd, int slot, struct fpos_gamepad_state *state) {
	fpos_gamepads_zero(state, sizeof(*state));
	state->slot = (uint32_t)slot;
	return fpos_gamepads_control(fd, FPOS_CONTROL_GAMEPAD_GET_STATE, state, sizeof(*state),
		FPOS_CONTROL_DATA_IN | FPOS_CONTROL_DATA_OUT);
}

/* The motors' strengths, 0-65535; the trigger motors only with
   FPOS_GAMEPAD_FEATURE_TRIGGER_RUMBLE. They run until changed. */
static inline int fpos_gamepads_set_rumble(int fd, int slot, uint16_t low_frequency, uint16_t high_frequency,
		uint16_t left_trigger, uint16_t right_trigger) {
	struct fpos_gamepad_rumble rumble;
	fpos_gamepads_zero(&rumble, sizeof(rumble));
	rumble.slot = (uint32_t)slot;
	rumble.low_frequency = low_frequency;
	rumble.high_frequency = high_frequency;
	rumble.left_trigger = left_trigger;
	rumble.right_trigger = right_trigger;
	return fpos_gamepads_control(fd, FPOS_CONTROL_GAMEPAD_SET_RUMBLE, &rumble, sizeof(rumble),
		FPOS_CONTROL_DATA_IN);
}

/* The player number (from 0) the controller's lights show. */
static inline int fpos_gamepads_set_player(int fd, int slot, int player) {
	struct fpos_gamepad_lights lights;
	fpos_gamepads_zero(&lights, sizeof(lights));
	lights.slot = (uint32_t)slot;
	lights.flags = FPOS_GAMEPAD_LIGHTS_PLAYER;
	lights.player = player;
	return fpos_gamepads_control(fd, FPOS_CONTROL_GAMEPAD_SET_LIGHTS, &lights, sizeof(lights),
		FPOS_CONTROL_DATA_IN);
}

/* A light bar's colour (FPOS_GAMEPAD_FEATURE_LIGHT_COLOR). */
static inline int fpos_gamepads_set_color(int fd, int slot, uint8_t red, uint8_t green, uint8_t blue) {
	struct fpos_gamepad_lights lights;
	fpos_gamepads_zero(&lights, sizeof(lights));
	lights.slot = (uint32_t)slot;
	lights.flags = FPOS_GAMEPAD_LIGHTS_COLOR;
	lights.red = red;
	lights.green = green;
	lights.blue = blue;
	return fpos_gamepads_control(fd, FPOS_CONTROL_GAMEPAD_SET_LIGHTS, &lights, sizeof(lights),
		FPOS_CONTROL_DATA_IN);
}

/* The GUID SDL and GLFW key gamepad mappings on, as 16 bytes: Linux's
   layout (bus, vendor, product, version, little-endian words), so the
   community mapping databases' Linux entries fit controllers of the raw
   layout, which number their buttons and axes as Linux does. A
   controller of the standard layout gets 'f' as the driver signature
   (byte 14): its mapping is the standard one, never a database entry
   made for Linux's numbering of the same controller. */
static inline void fpos_gamepad_guid(const struct fpos_gamepad_description *description, uint8_t guid[16]) {
	fpos_gamepads_zero(guid, 16);
	guid[0] = (uint8_t)description->bus;
	guid[1] = (uint8_t)(description->bus >> 8);
	guid[4] = (uint8_t)description->vendor;
	guid[5] = (uint8_t)(description->vendor >> 8);
	guid[8] = (uint8_t)description->product;
	guid[9] = (uint8_t)(description->product >> 8);
	guid[12] = (uint8_t)description->version;
	guid[13] = (uint8_t)(description->version >> 8);
	if (description->layout == FPOS_GAMEPAD_LAYOUT_STANDARD)
		guid[14] = 'f';
}

/* The standard layout's mapping in SDL's mapping string form, without
   the GUID and name: "a:b0,b:b1,...". */
#define FPOS_GAMEPAD_STANDARD_MAPPING \
	"a:b0,b:b1,x:b2,y:b3,back:b4,guide:b5,start:b6,leftstick:b7,rightstick:b8," \
	"leftshoulder:b9,rightshoulder:b10,dpup:b11,dpdown:b12,dpleft:b13,dpright:b14," \
	"misc1:b15,paddle1:b16,paddle2:b17,paddle3:b18,paddle4:b19,touchpad:b20," \
	"leftx:a0,lefty:a1,rightx:a2,righty:a3,lefttrigger:a4,righttrigger:a5"

#ifdef __cplusplus
}
#endif

#endif /* _FREEPASCALOS_GAMEPADS_H */
