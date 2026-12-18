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
 * libretro-run: a libretro frontend without a screen, for tests. It
 * loads a core, runs content for a number of frames with scripted
 * input, and reports what the core showed and played: a hash of the
 * last frame, how many colours it has, a hash and the peak of the
 * sound. The modules:
 *
 *   main.c         arguments, loading the core and the content, the run
 *   environment.c  the environment callback: folders, options, formats
 *   options.c      core options (every version of the interface)
 *   video.c        frames: conversion to XRGB8888, hash, PPM file
 *   hardware.c     OpenGL and OpenGL ES rendering through EGL (Mesa's
 *                  surfaceless platform) into a framebuffer object
 *   audio.c        sound: sample count, hash, peak
 *   input.c        the scripted joypad
 */

#ifndef LIBRETRO_RUNNER_H
#define LIBRETRO_RUNNER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "libretro.h"

/* The core's entry points, from dlsym. */
struct core_functions {
	void (*init)(void);
	void (*deinit)(void);
	unsigned (*api_version)(void);
	void (*get_system_info)(struct retro_system_info *info);
	void (*get_system_av_info)(struct retro_system_av_info *info);
	void (*set_environment)(retro_environment_t);
	void (*set_video_refresh)(retro_video_refresh_t);
	void (*set_audio_sample)(retro_audio_sample_t);
	void (*set_audio_sample_batch)(retro_audio_sample_batch_t);
	void (*set_input_poll)(retro_input_poll_t);
	void (*set_input_state)(retro_input_state_t);
	void (*set_controller_port_device)(unsigned port, unsigned device);
	void (*reset)(void);
	void (*run)(void);
	size_t (*serialize_size)(void);
	bool (*serialize)(void *data, size_t size);
	bool (*unserialize)(const void *data, size_t size);
	bool (*load_game)(const struct retro_game_info *game);
	void (*unload_game)(void);
};

extern struct core_functions core;

/* Settings from the command line. */
struct runner_settings {
	const char *core_path;
	const char *content_path;
	const char *system_directory;
	const char *save_directory;
	const char *frame_file;      /* the last frame as a PPM, or NULL */
	unsigned frames;
	bool verbose;
};

extern struct runner_settings settings;

/* crash.c */
void crash_reports_install(void);

void report(const char *format, ...) __attribute__((format(printf, 1, 2)));
void fail(const char *format, ...) __attribute__((format(printf, 1, 2), noreturn));

/* environment.c */
bool environment_callback(unsigned command, void *data);
extern bool core_supports_no_game;
extern retro_frame_time_callback_t frame_time_callback;
extern retro_usec_t frame_time_reference;
extern struct retro_audio_callback audio_callback;
extern bool audio_callback_set;
extern struct retro_keyboard_callback keyboard_callback;

/* options.c */
bool option_set_from_argument(const char *key_and_value);
void options_set_variables(const struct retro_variable *variables);
void options_set_definitions(const struct retro_core_option_definition *definitions);
void options_set_v2(const struct retro_core_options_v2 *options);
bool option_get(struct retro_variable *variable);
bool options_changed(void);
void options_report(void);

/* video.c */
void video_set_pixel_format(enum retro_pixel_format format);
enum retro_pixel_format video_pixel_format(void);
void video_refresh(const void *data, unsigned width, unsigned height, size_t pitch);
void video_accept_frame(const uint32_t *pixels, unsigned width, unsigned height, bool bottom_up);
uint64_t video_frame_hash(void);
unsigned video_frame_width(void);
unsigned video_frame_height(void);
unsigned video_frame_colors(void);
unsigned video_frames_shown(void);
bool video_frame_has_content(void);
bool video_save_ppm(const char *path);

/* hardware.c */
bool hardware_request(struct retro_hw_render_callback *callback);
bool hardware_requested(void);
bool hardware_start(unsigned max_width, unsigned max_height);
void hardware_context_lost(void);
void hardware_stop(void);
void hardware_read_frame(unsigned width, unsigned height);
const char *hardware_description(void);

/* audio.c */
void audio_sample(int16_t left, int16_t right);
size_t audio_sample_batch(const int16_t *data, size_t frames);
uint64_t audio_hash(void);
uint64_t audio_frames(void);
unsigned audio_peak(void);

/* input.c */
bool input_parse_script(const char *script);
void input_set_frame(unsigned frame);
void input_poll(void);
int16_t input_state(unsigned port, unsigned device, unsigned index, unsigned id);

#endif
