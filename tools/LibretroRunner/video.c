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
 * Frames: each one the core shows is converted to XRGB8888 (the
 * picture alone, without the pitch's padding) and kept as the last
 * frame; its hash (FNV-1a over the pixels, with the size), the number
 * of distinct colours and whether anything is not black are what the
 * test compares. A duplicated frame (no data) keeps the last one.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "runner.h"

static enum retro_pixel_format pixel_format = RETRO_PIXEL_FORMAT_0RGB1555;
static uint32_t *frame;
static size_t frame_capacity;
static unsigned frame_width, frame_height;
static unsigned frames_shown;

void video_set_pixel_format(enum retro_pixel_format format)
{
	pixel_format = format;
}

enum retro_pixel_format video_pixel_format(void)
{
	return pixel_format;
}

static uint32_t expand_5_bits(uint32_t value)
{
	return (value << 3) | (value >> 2);
}

static uint32_t from_0rgb1555(uint16_t pixel)
{
	return expand_5_bits((pixel >> 10) & 0x1f) << 16 | expand_5_bits((pixel >> 5) & 0x1f) << 8 |
	       expand_5_bits(pixel & 0x1f);
}

static uint32_t from_rgb565(uint16_t pixel)
{
	uint32_t green = (pixel >> 5) & 0x3f;
	return expand_5_bits((pixel >> 11) & 0x1f) << 16 | ((green << 2) | (green >> 4)) << 8 |
	       expand_5_bits(pixel & 0x1f);
}

static bool make_room(unsigned width, unsigned height)
{
	size_t needed = (size_t)width * height;
	if (needed > frame_capacity) {
		uint32_t *larger = realloc(frame, needed * sizeof(uint32_t));
		if (!larger)
			return false;
		frame = larger;
		frame_capacity = needed;
	}
	frame_width = width;
	frame_height = height;
	return true;
}

void video_accept_frame(const uint32_t *pixels, unsigned width, unsigned height, bool bottom_up)
{
	if (!make_room(width, height))
		return;
	for (unsigned row = 0; row < height; row++) {
		const uint32_t *source = pixels + (size_t)(bottom_up ? height - 1 - row : row) * width;
		uint32_t *target = frame + (size_t)row * width;
		for (unsigned column = 0; column < width; column++)
			target[column] = source[column] & 0xffffff;
	}
	frames_shown++;
}

void video_refresh(const void *data, unsigned width, unsigned height, size_t pitch)
{
	if (!data)
		return;
	if (data == RETRO_HW_FRAME_BUFFER_VALID) {
		hardware_read_frame(width, height);
		return;
	}
	if (width == 0 || height == 0 || !make_room(width, height))
		return;
	for (unsigned row = 0; row < height; row++) {
		const uint8_t *line = (const uint8_t *)data + (size_t)row * pitch;
		uint32_t *target = frame + (size_t)row * width;
		for (unsigned column = 0; column < width; column++) {
			switch (pixel_format) {
			case RETRO_PIXEL_FORMAT_XRGB8888:
				target[column] = ((const uint32_t *)line)[column] & 0xffffff;
				break;
			case RETRO_PIXEL_FORMAT_RGB565:
				target[column] = from_rgb565(((const uint16_t *)line)[column]);
				break;
			default:
				target[column] = from_0rgb1555(((const uint16_t *)line)[column]);
				break;
			}
		}
	}
	frames_shown++;
}

uint64_t video_frame_hash(void)
{
	uint64_t hash = 0xcbf29ce484222325ULL;
	const uint32_t size[2] = {frame_width, frame_height};
	const uint8_t *bytes = (const uint8_t *)size;
	for (size_t index = 0; index < sizeof(size); index++)
		hash = (hash ^ bytes[index]) * 0x100000001b3ULL;
	bytes = (const uint8_t *)frame;
	for (size_t index = 0; index < (size_t)frame_width * frame_height * 4; index++)
		hash = (hash ^ bytes[index]) * 0x100000001b3ULL;
	return hash;
}

unsigned video_frame_width(void)
{
	return frame_width;
}

unsigned video_frame_height(void)
{
	return frame_height;
}

unsigned video_frames_shown(void)
{
	return frames_shown;
}

/* Distinct colours, counted up to 4096 (a small open hash table). */
unsigned video_frame_colors(void)
{
	enum { slots = 8192, limit = 4096 };
	static uint32_t table[slots];
	static bool used[slots];
	memset(used, 0, sizeof(used));
	unsigned count = 0;
	for (size_t index = 0; index < (size_t)frame_width * frame_height && count < limit; index++) {
		uint32_t color = frame[index];
		unsigned slot = (color * 2654435761u) % slots;
		while (used[slot] && table[slot] != color)
			slot = (slot + 1) % slots;
		if (!used[slot]) {
			used[slot] = true;
			table[slot] = color;
			count++;
		}
	}
	return count;
}

bool video_frame_has_content(void)
{
	for (size_t index = 0; index < (size_t)frame_width * frame_height; index++)
		if (frame[index] != 0)
			return true;
	return false;
}

bool video_save_ppm(const char *path)
{
	FILE *file = fopen(path, "wb");
	if (!file)
		return false;
	fprintf(file, "P6\n%u %u\n255\n", frame_width, frame_height);
	for (size_t index = 0; index < (size_t)frame_width * frame_height; index++) {
		uint8_t rgb[3] = {(uint8_t)(frame[index] >> 16), (uint8_t)(frame[index] >> 8), (uint8_t)frame[index]};
		fwrite(rgb, 1, 3, file);
	}
	return fclose(file) == 0;
}
