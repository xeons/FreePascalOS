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
 */

/*
 * The scripted joypad of port 0: "FRAME:BUTTONS:COUNT,..." holds
 * BUTTONS (names joined by +: a b x y l r l2 r2 l3 r3 start select up
 * down left right) down for COUNT frames from frame FRAME, e.g.
 * "60:start:4,120:a+right:30". Other ports and devices read nothing.
 */

#include <stdlib.h>
#include <string.h>

#include "runner.h"

#define PRESSES_MAXIMUM 256

struct press {
	unsigned first_frame;
	unsigned frame_count;
	uint16_t buttons;
};

static struct press presses[PRESSES_MAXIMUM];
static unsigned press_count;
static uint16_t buttons_down;

static const struct {
	const char *name;
	unsigned id;
} button_names[] = {
	{"b", RETRO_DEVICE_ID_JOYPAD_B},         {"y", RETRO_DEVICE_ID_JOYPAD_Y},
	{"select", RETRO_DEVICE_ID_JOYPAD_SELECT}, {"start", RETRO_DEVICE_ID_JOYPAD_START},
	{"up", RETRO_DEVICE_ID_JOYPAD_UP},       {"down", RETRO_DEVICE_ID_JOYPAD_DOWN},
	{"left", RETRO_DEVICE_ID_JOYPAD_LEFT},   {"right", RETRO_DEVICE_ID_JOYPAD_RIGHT},
	{"a", RETRO_DEVICE_ID_JOYPAD_A},         {"x", RETRO_DEVICE_ID_JOYPAD_X},
	{"l", RETRO_DEVICE_ID_JOYPAD_L},         {"r", RETRO_DEVICE_ID_JOYPAD_R},
	{"l2", RETRO_DEVICE_ID_JOYPAD_L2},       {"r2", RETRO_DEVICE_ID_JOYPAD_R2},
	{"l3", RETRO_DEVICE_ID_JOYPAD_L3},       {"r3", RETRO_DEVICE_ID_JOYPAD_R3},
};

static bool parse_buttons(const char *text, size_t length, uint16_t *buttons)
{
	*buttons = 0;
	while (length > 0) {
		const char *plus = memchr(text, '+', length);
		size_t name_length = plus ? (size_t)(plus - text) : length;
		bool found = false;
		for (size_t index = 0; index < sizeof(button_names) / sizeof(button_names[0]); index++) {
			if (strlen(button_names[index].name) == name_length &&
			    strncmp(button_names[index].name, text, name_length) == 0) {
				*buttons |= (uint16_t)(1u << button_names[index].id);
				found = true;
			}
		}
		if (!found)
			return false;
		if (!plus)
			break;
		length -= name_length + 1;
		text = plus + 1;
	}
	return true;
}

bool input_parse_script(const char *script)
{
	const char *item = script;
	while (*item) {
		if (press_count == PRESSES_MAXIMUM)
			return false;
		char *end;
		struct press *press = &presses[press_count];
		press->first_frame = (unsigned)strtoul(item, &end, 10);
		if (end == item || *end != ':')
			return false;
		const char *buttons = end + 1;
		const char *colon = strchr(buttons, ':');
		if (!colon || !parse_buttons(buttons, (size_t)(colon - buttons), &press->buttons))
			return false;
		press->frame_count = (unsigned)strtoul(colon + 1, &end, 10);
		if (end == colon + 1 || (*end != ',' && *end != '\0'))
			return false;
		press_count++;
		item = *end == ',' ? end + 1 : end;
	}
	return true;
}

void input_set_frame(unsigned frame)
{
	buttons_down = 0;
	for (unsigned index = 0; index < press_count; index++)
		if (frame >= presses[index].first_frame && frame < presses[index].first_frame + presses[index].frame_count)
			buttons_down |= presses[index].buttons;
}

void input_poll(void)
{
}

int16_t input_state(unsigned port, unsigned device, unsigned index, unsigned id)
{
	(void)index;
	if (port != 0 || (device & RETRO_DEVICE_MASK) != RETRO_DEVICE_JOYPAD)
		return 0;
	if (id == RETRO_DEVICE_ID_JOYPAD_MASK)
		return (int16_t)buttons_down;
	return id < 16 && (buttons_down & (1u << id)) ? 1 : 0;
}
