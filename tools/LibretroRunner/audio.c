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
 * Sound: the core's stereo 16-bit samples are counted, hashed (FNV-1a)
 * and their loudest sample kept; nothing is played.
 */

#include <stdlib.h>

#include "runner.h"

static uint64_t sound_hash = 0xcbf29ce484222325ULL;
static uint64_t sound_frames;
static unsigned sound_peak;

static void take(int16_t sample)
{
	uint16_t bits = (uint16_t)sample;
	sound_hash = (sound_hash ^ (bits & 0xff)) * 0x100000001b3ULL;
	sound_hash = (sound_hash ^ (bits >> 8)) * 0x100000001b3ULL;
	unsigned magnitude = (unsigned)abs((int)sample);
	if (magnitude > sound_peak)
		sound_peak = magnitude;
}

void audio_sample(int16_t left, int16_t right)
{
	take(left);
	take(right);
	sound_frames++;
}

size_t audio_sample_batch(const int16_t *data, size_t frames)
{
	for (size_t index = 0; index < frames * 2; index++)
		take(data[index]);
	sound_frames += frames;
	return frames;
}

uint64_t audio_hash(void)
{
	return sound_hash;
}

uint64_t audio_frames(void)
{
	return sound_frames;
}

unsigned audio_peak(void)
{
	return sound_peak;
}
