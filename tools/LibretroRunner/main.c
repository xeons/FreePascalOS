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
 * libretro-run CORE [CONTENT] [options]
 *
 *   -n FRAMES      frames to run (300)
 *   -i SCRIPT      joypad input: FRAME:BUTTON[+BUTTON...]:COUNT,... (input.c)
 *   -o KEY=VALUE   a core option (repeatable)
 *   -s FOLDER      the system folder (firmware); -S FOLDER the save folder
 *   -f FILE        the last frame as a PPM picture
 *   --info         load the core, print what it is, and stop (no content)
 *   --state-check  after the run, save a state, run, load it, run again:
 *                  both runs must show the same frame
 *   -v             the core's log messages too
 *
 * Prints "libretro-run: KEY: VALUE" lines and, last, "libretro-run:
 * result: ok" (exit 0) or "libretro-run: result: failed: WHY" (exit 1).
 */

#include <dlfcn.h>
#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#include "runner.h"

struct core_functions core;
struct runner_settings settings = {
	.system_directory = "/tmp/libretro-run/system",
	.save_directory = "/tmp/libretro-run/saves",
	.frames = 300,
};

void report(const char *format, ...)
{
	va_list arguments;
	va_start(arguments, format);
	fputs("libretro-run: ", stdout);
	vprintf(format, arguments);
	fputc('\n', stdout);
	fflush(stdout);
	va_end(arguments);
}

void fail(const char *format, ...)
{
	va_list arguments;
	va_start(arguments, format);
	fputs("libretro-run: result: failed: ", stdout);
	vprintf(format, arguments);
	fputc('\n', stdout);
	fflush(stdout);
	va_end(arguments);
	exit(1);
}

static void *core_symbol(void *library, const char *name)
{
	void *address = dlsym(library, name);
	if (!address)
		fail("the core has no %s", name);
	return address;
}

static void load_core(const char *path)
{
	void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	if (!library)
		fail("cannot load %s: %s", path, dlerror());
	core.init = core_symbol(library, "retro_init");
	core.deinit = core_symbol(library, "retro_deinit");
	core.api_version = core_symbol(library, "retro_api_version");
	core.get_system_info = core_symbol(library, "retro_get_system_info");
	core.get_system_av_info = core_symbol(library, "retro_get_system_av_info");
	core.set_environment = core_symbol(library, "retro_set_environment");
	core.set_video_refresh = core_symbol(library, "retro_set_video_refresh");
	core.set_audio_sample = core_symbol(library, "retro_set_audio_sample");
	core.set_audio_sample_batch = core_symbol(library, "retro_set_audio_sample_batch");
	core.set_input_poll = core_symbol(library, "retro_set_input_poll");
	core.set_input_state = core_symbol(library, "retro_set_input_state");
	core.set_controller_port_device = core_symbol(library, "retro_set_controller_port_device");
	core.reset = core_symbol(library, "retro_reset");
	core.run = core_symbol(library, "retro_run");
	core.serialize_size = core_symbol(library, "retro_serialize_size");
	core.serialize = core_symbol(library, "retro_serialize");
	core.unserialize = core_symbol(library, "retro_unserialize");
	core.load_game = core_symbol(library, "retro_load_game");
	core.unload_game = core_symbol(library, "retro_unload_game");
}

static void make_folder(const char *path)
{
	char partial[1024];
	size_t length = strlen(path);
	if (length >= sizeof(partial))
		fail("folder name too long: %s", path);
	for (size_t index = 1; index <= length; index++) {
		if (path[index] == '/' || path[index] == '\0') {
			memcpy(partial, path, index);
			partial[index] = '\0';
			if (mkdir(partial, 0755) != 0 && errno != EEXIST)
				fail("cannot make %s: %s", partial, strerror(errno));
		}
	}
}

static void *read_whole_file(const char *path, size_t *size)
{
	FILE *file = fopen(path, "rb");
	if (!file)
		fail("cannot open %s: %s", path, strerror(errno));
	fseek(file, 0, SEEK_END);
	long length = ftell(file);
	fseek(file, 0, SEEK_SET);
	void *data = malloc(length > 0 ? (size_t)length : 1);
	if (!data || fread(data, 1, (size_t)length, file) != (size_t)length)
		fail("cannot read %s", path);
	fclose(file);
	*size = (size_t)length;
	return data;
}

static double seconds_now(void)
{
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (double)now.tv_sec + (double)now.tv_nsec / 1e9;
}

static unsigned frame_number;

static void run_frame(retro_usec_t frame_time)
{
	input_set_frame(frame_number);
	if (frame_time_callback)
		frame_time_callback(frame_time ? frame_time : frame_time_reference);
	core.run();
	if (audio_callback_set && audio_callback.callback)
		audio_callback.callback();
	frame_number++;
}

static void run_frames(unsigned count, retro_usec_t frame_time)
{
	for (unsigned index = 0; index < count; index++)
		run_frame(frame_time);
}

/* Saving a state, running, loading it and running again must show the
   same frame: the core's state is complete and its emulation
   deterministic. */
static void check_states(retro_usec_t frame_time)
{
	size_t size = core.serialize_size();
	if (size == 0) {
		report("state: unsupported");
		return;
	}
	void *state = malloc(size);
	if (!state || !core.serialize(state, size)) {
		report("state: failed: the core did not save its state");
		free(state);
		return;
	}
	unsigned start = frame_number;
	run_frames(60, frame_time);
	uint64_t first = video_frame_hash();
	if (!core.unserialize(state, size)) {
		report("state: failed: the core did not load its state");
		free(state);
		return;
	}
	frame_number = start;
	run_frames(60, frame_time);
	uint64_t second = video_frame_hash();
	if (first == second)
		report("state: ok (%zu bytes)", size);
	else
		report("state: different (%016llx then %016llx)", (unsigned long long)first,
		       (unsigned long long)second);
	free(state);
}

static void usage(void)
{
	fputs("usage: libretro-run CORE [CONTENT] [-n FRAMES] [-i SCRIPT] [-o KEY=VALUE]...\n"
	      "                    [-s SYSTEM] [-S SAVES] [-f FRAME.ppm] [--info] [--state-check] [-v]\n",
	      stderr);
	exit(2);
}

int main(int argc, char **argv)
{
	bool information_only = false;
	bool state_check = false;
	for (int index = 1; index < argc; index++) {
		const char *argument = argv[index];
		bool has_value = index + 1 < argc;
		if (strcmp(argument, "-n") == 0 && has_value)
			settings.frames = (unsigned)strtoul(argv[++index], NULL, 10);
		else if (strcmp(argument, "-i") == 0 && has_value) {
			if (!input_parse_script(argv[++index]))
				fail("cannot read the input script %s", argv[index]);
		} else if (strcmp(argument, "-o") == 0 && has_value) {
			if (!option_set_from_argument(argv[++index]))
				fail("an option is KEY=VALUE, not %s", argv[index]);
		} else if (strcmp(argument, "-s") == 0 && has_value)
			settings.system_directory = argv[++index];
		else if (strcmp(argument, "-S") == 0 && has_value)
			settings.save_directory = argv[++index];
		else if (strcmp(argument, "-f") == 0 && has_value)
			settings.frame_file = argv[++index];
		else if (strcmp(argument, "--info") == 0)
			information_only = true;
		else if (strcmp(argument, "--state-check") == 0)
			state_check = true;
		else if (strcmp(argument, "-v") == 0)
			settings.verbose = true;
		else if (argument[0] == '-')
			usage();
		else if (!settings.core_path)
			settings.core_path = argument;
		else if (!settings.content_path)
			settings.content_path = argument;
		else
			usage();
	}
	if (!settings.core_path)
		usage();
	crash_reports_install();
	make_folder(settings.system_directory);
	make_folder(settings.save_directory);

	double started = seconds_now();
	load_core(settings.core_path);
	if (core.api_version() != RETRO_API_VERSION)
		fail("the core is for libretro API %u, not %u", core.api_version(), RETRO_API_VERSION);
	core.set_environment(environment_callback);
	struct retro_system_info system = {0};
	core.get_system_info(&system);
	report("core: %s %s", system.library_name ? system.library_name : "?",
	       system.library_version ? system.library_version : "?");
	report("extensions: %s", system.valid_extensions ? system.valid_extensions : "");
	/* The callbacks after retro_init, as RetroArch sets them: some cores
	   (Mesen) make what they keep them in there. */
	core.init();
	core.set_video_refresh(video_refresh);
	core.set_audio_sample(audio_sample);
	core.set_audio_sample_batch(audio_sample_batch);
	core.set_input_poll(input_poll);
	core.set_input_state(input_state);
	if (information_only) {
		core.deinit();
		report("result: ok");
		return 0;
	}

	struct retro_game_info game = {0};
	const struct retro_game_info *game_to_load = NULL;
	if (settings.content_path) {
		game.path = settings.content_path;
		if (!system.need_fullpath)
			game.data = read_whole_file(settings.content_path, &game.size);
		game_to_load = &game;
	} else if (!core_supports_no_game)
		fail("the core needs content");
	if (!core.load_game(game_to_load))
		fail("the core did not load %s", settings.content_path ? settings.content_path : "(no content)");
	core.set_controller_port_device(0, RETRO_DEVICE_JOYPAD);

	struct retro_system_av_info av = {0};
	core.get_system_av_info(&av);
	report("video: %ux%u (at most %ux%u), %.3f frames a second", av.geometry.base_width,
	       av.geometry.base_height, av.geometry.max_width, av.geometry.max_height, av.timing.fps);
	report("audio: %.0f samples a second", av.timing.sample_rate);
	if (hardware_requested()) {
		if (!hardware_start(av.geometry.max_width, av.geometry.max_height))
			fail("no %s context for the core", hardware_description());
		report("rendering: %s", hardware_description());
	}
	retro_usec_t frame_time = av.timing.fps > 0 ? (retro_usec_t)(1000000.0 / av.timing.fps) : 16667;
	if (!frame_time_reference)
		frame_time_reference = frame_time;

	double loaded = seconds_now();
	run_frames(settings.frames, frame_time);
	double ran = seconds_now();
	report("frames: %u in %.2f seconds (%.1f a second; loading %.2f seconds)", settings.frames,
	       ran - loaded, (ran - loaded) > 0 ? settings.frames / (ran - loaded) : 0.0, loaded - started);
	report("frame: %ux%u hash %016llx colors %u shown %u %s", video_frame_width(), video_frame_height(),
	       (unsigned long long)video_frame_hash(), video_frame_colors(), video_frames_shown(),
	       video_frame_has_content() ? "picture" : "black");
	report("sound: %llu frames hash %016llx peak %u", (unsigned long long)audio_frames(),
	       (unsigned long long)audio_hash(), audio_peak());
	if (settings.frame_file && !video_save_ppm(settings.frame_file))
		report("cannot write %s", settings.frame_file);
	bool shown = video_frames_shown() > 0;
	if (state_check)
		check_states(frame_time);

	hardware_context_lost();
	core.unload_game();
	core.deinit();
	hardware_stop();
	if (!shown)
		fail("the core showed no frame");
	report("result: ok");
	return 0;
}
