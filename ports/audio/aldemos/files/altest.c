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
 * altest: OpenAL on the system's sound, as games use it.
 *
 *   altest info                      the devices, the one opened, its
 *                                    rate and the extensions
 *   altest play FREQUENCY SECONDS    a sine tone from a looping source
 *                                    placed in front of the listener, the
 *                                    source's sample offset followed
 *   altest move FREQUENCY SECONDS    the same tone moving from the
 *                                    listener's left to its right
 *   altest capture DEVICE SECONDS    records from DEVICE (/dev/audioin,
 *                                    /dev/audiomonitor...) at 16 kHz mono
 *                                    and tells its peak and frequency
 *
 * Every line starts with "altest: "; the status is 0 when it worked.
 */
#include <AL/al.h>
#include <AL/alc.h>
#include <AL/alext.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define TONE_RATE 44100
#define CAPTURE_RATE 16000

static void pause_milliseconds(long milliseconds)
{
	struct timespec pause;
	pause.tv_sec = milliseconds / 1000;
	pause.tv_nsec = (milliseconds % 1000) * 1000000L;
	nanosleep(&pause, NULL);
}

static void list_devices(const char *what, const ALCchar *names)
{
	while (names && *names) {
		printf("altest: %s %s\n", what, names);
		names += strlen(names) + 1;
	}
}

static ALCdevice *open_device(void)
{
	ALCdevice *device = alcOpenDevice(NULL);
	if (!device)
		printf("altest: no device\n");
	return device;
}

static int run_info(void)
{
	ALCdevice *device;
	ALCcontext *context;
	ALCint rate = 0;

	if (alcIsExtensionPresent(NULL, "ALC_ENUMERATE_ALL_EXT"))
		list_devices("output", alcGetString(NULL, ALC_ALL_DEVICES_SPECIFIER));
	list_devices("input", alcGetString(NULL, ALC_CAPTURE_DEVICE_SPECIFIER));
	device = open_device();
	if (!device)
		return 1;
	context = alcCreateContext(device, NULL);
	alcMakeContextCurrent(context);
	alcGetIntegerv(device, ALC_FREQUENCY, 1, &rate);
	printf("altest: opened \"%s\" at %d Hz\n", alcGetString(device, ALC_ALL_DEVICES_SPECIFIER), rate);
	printf("altest: renderer %s, version %s\n", alGetString(AL_RENDERER), alGetString(AL_VERSION));
	printf("altest: EFX %s\n", alcIsExtensionPresent(device, "ALC_EXT_EFX") ? "yes" : "no");
	alcMakeContextCurrent(NULL);
	alcDestroyContext(context);
	alcCloseDevice(device);
	return 0;
}

static int run_play(double frequency, double seconds, int moving)
{
	ALCdevice *device;
	ALCcontext *context;
	ALuint buffer, source;
	ALint offset = 0, state = 0, last_offset = -1, advances = 0;
	short *samples;
	int count, i, steps;
	double latency_seconds = 0;

	device = open_device();
	if (!device)
		return 1;
	context = alcCreateContext(device, NULL);
	if (!context || !alcMakeContextCurrent(context)) {
		printf("altest: no context\n");
		return 1;
	}

	/* One second of the tone, a whole number of cycles, looped. */
	count = TONE_RATE;
	samples = malloc(sizeof(short) * count);
	for (i = 0; i < count; i++)
		samples[i] = (short)(16000.0 * sin(2.0 * M_PI * floor(frequency) * i / TONE_RATE));
	alGenBuffers(1, &buffer);
	alBufferData(buffer, AL_FORMAT_MONO16, samples, count * (int)sizeof(short), TONE_RATE);
	free(samples);

	alGenSources(1, &source);
	alSourcei(source, AL_BUFFER, (ALint)buffer);
	alSourcei(source, AL_LOOPING, AL_TRUE);
	alSource3f(source, AL_POSITION, moving ? -4.0f : 0.0f, 0.0f, -1.0f);
	alListener3f(AL_POSITION, 0.0f, 0.0f, 0.0f);
	alSourcePlay(source);
	if (alGetError() != AL_NO_ERROR) {
		printf("altest: FAIL the source did not start\n");
		return 1;
	}

	steps = (int)(seconds * 20);
	for (i = 0; i < steps; i++) {
		pause_milliseconds(50);
		if (moving)
			alSource3f(source, AL_POSITION, -4.0f + 8.0f * (float)(i + 1) / (float)steps, 0.0f, -1.0f);
		alGetSourcei(source, AL_SAMPLE_OFFSET, &offset);
		if (offset != last_offset)
			advances++;
		last_offset = offset;
	}
	alGetSourcei(source, AL_SOURCE_STATE, &state);
	if (alIsExtensionPresent("AL_SOFT_source_latency")) {
		LPALGETSOURCEDVSOFT getSourcedv = (LPALGETSOURCEDVSOFT)alGetProcAddress("alGetSourcedvSOFT");
		ALdouble offset_latency[2] = {0, 0};
		if (getSourcedv) {
			getSourcedv(source, AL_SEC_OFFSET_LATENCY_SOFT, offset_latency);
			latency_seconds = offset_latency[1];
		}
	}
	printf("altest: played %.0f Hz for %.1f s, the offset advanced %d of %d times, %s, latency %.0f ms\n",
	       frequency, seconds, advances, steps, state == AL_PLAYING ? "playing" : "stopped",
	       latency_seconds * 1000.0);
	alSourceStop(source);
	alDeleteSources(1, &source);
	alDeleteBuffers(1, &buffer);
	alcMakeContextCurrent(NULL);
	alcDestroyContext(context);
	alcCloseDevice(device);
	return state == AL_PLAYING && advances >= steps / 2 ? 0 : 1;
}

static int run_capture(const char *name, double seconds)
{
	ALCdevice *device;
	short *samples;
	int wanted = (int)(seconds * CAPTURE_RATE), taken = 0, crossings = 0, peak = 0, i;

	device = alcCaptureOpenDevice(name, CAPTURE_RATE, AL_FORMAT_MONO16, CAPTURE_RATE);
	if (!device) {
		printf("altest: FAIL cannot open %s for capture\n", name);
		return 1;
	}
	samples = calloc((size_t)wanted, sizeof(short));
	alcCaptureStart(device);
	while (taken < wanted) {
		ALCint available = 0;
		alcGetIntegerv(device, ALC_CAPTURE_SAMPLES, 1, &available);
		if (available > wanted - taken)
			available = wanted - taken;
		if (available > 0) {
			alcCaptureSamples(device, samples + taken, available);
			taken += available;
		} else
			pause_milliseconds(10);
	}
	alcCaptureStop(device);
	alcCaptureCloseDevice(device);

	for (i = 0; i < taken; i++) {
		if (abs(samples[i]) > peak)
			peak = abs(samples[i]);
		if (i > 0 && samples[i - 1] < 0 && samples[i] >= 0)
			crossings++;
	}
	free(samples);
	printf("altest: captured %d frames from %s, peak %d%%, about %.0f Hz\n", taken, name, peak * 100 / 32768,
	       peak > 300 ? floor(crossings / seconds / 10.0 + 0.5) * 10.0 : 0.0);
	return 0;
}

int main(int argc, char **argv)
{
	const char *mode = argc > 1 ? argv[1] : "info";

	setvbuf(stdout, NULL, _IOLBF, 0);
	if (strcmp(mode, "info") == 0)
		return run_info();
	if ((strcmp(mode, "play") == 0 || strcmp(mode, "move") == 0) && argc > 3)
		return run_play(atof(argv[2]), atof(argv[3]), strcmp(mode, "move") == 0);
	if (strcmp(mode, "capture") == 0 && argc > 3)
		return run_capture(argv[2], atof(argv[3]));
	fprintf(stderr, "usage: altest info | play FREQUENCY SECONDS | move FREQUENCY SECONDS | capture DEVICE SECONDS\n");
	return 2;
}
