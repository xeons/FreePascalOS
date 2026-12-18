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
 * The environment callback: what the core asks of the frontend. The
 * answers are those of a frontend without a screen, sound device or
 * network: folders, pixel formats, options with their defaults (or the
 * command line's), logging to standard output, OpenGL through EGL
 * (hardware.c), and "no" to what a test has no use for.
 */

#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include "runner.h"

bool core_supports_no_game;
retro_frame_time_callback_t frame_time_callback;
retro_usec_t frame_time_reference;
struct retro_audio_callback audio_callback;
bool audio_callback_set;
struct retro_keyboard_callback keyboard_callback;

static const char *const log_level_names[] = {"debug", "info", "warning", "error"};

static void RETRO_CALLCONV core_log(enum retro_log_level level, const char *format, ...)
{
	if (!settings.verbose && level < RETRO_LOG_WARN)
		return;
	char message[2048];
	va_list arguments;
	va_start(arguments, format);
	vsnprintf(message, sizeof(message), format, arguments);
	va_end(arguments);
	size_t length = strlen(message);
	while (length > 0 && (message[length - 1] == '\n' || message[length - 1] == '\r'))
		message[--length] = '\0';
	printf("core %s: %s\n", level <= RETRO_LOG_ERROR ? log_level_names[level] : "log", message);
	fflush(stdout);
}

static retro_time_t RETRO_CALLCONV performance_counter(void)
{
	return 0;
}

static retro_perf_tick_t RETRO_CALLCONV performance_ticks(void)
{
	return 0;
}

static uint64_t RETRO_CALLCONV cpu_features(void)
{
	return 0;
}

static void RETRO_CALLCONV performance_counter_noop(struct retro_perf_counter *counter)
{
	(void)counter;
}

static void RETRO_CALLCONV performance_log(void)
{
}

static struct retro_game_info_ext game_information;

static bool describe_game(const struct retro_game_info_ext **answer)
{
	static char folder[1024], name[256], extension[32];
	if (!settings.content_path)
		return false;
	const char *slash = strrchr(settings.content_path, '/');
	const char *base = slash ? slash + 1 : settings.content_path;
	snprintf(folder, sizeof(folder), "%.*s", slash ? (int)(slash - settings.content_path) : 1,
		 slash ? settings.content_path : ".");
	snprintf(name, sizeof(name), "%s", base);
	char *dot = strrchr(name, '.');
	extension[0] = '\0';
	if (dot) {
		snprintf(extension, sizeof(extension), "%s", dot + 1);
		*dot = '\0';
	}
	game_information.full_path = settings.content_path;
	game_information.dir = folder;
	game_information.name = name;
	game_information.ext = extension;
	game_information.file_in_archive = false;
	game_information.persistent_data = false;
	*answer = &game_information;
	return true;
}

bool environment_callback(unsigned command, void *data)
{
	switch (command & ~RETRO_ENVIRONMENT_EXPERIMENTAL) {
	case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
		*(const char **)data = settings.system_directory;
		return true;
	case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
		*(const char **)data = settings.save_directory;
		return true;
	case RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY:
		*(const char **)data = settings.system_directory;
		return true;
	case RETRO_ENVIRONMENT_GET_LIBRETRO_PATH:
		*(const char **)data = settings.core_path;
		return true;
	case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
		enum retro_pixel_format format = *(const enum retro_pixel_format *)data;
		if (format > RETRO_PIXEL_FORMAT_RGB565)
			return false;
		video_set_pixel_format(format);
		return true;
	}
	case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
		((struct retro_log_callback *)data)->log = core_log;
		return true;
	case RETRO_ENVIRONMENT_GET_PERF_INTERFACE: {
		struct retro_perf_callback *callback = data;
		callback->get_time_usec = performance_counter;
		callback->get_cpu_features = cpu_features;
		callback->get_perf_counter = performance_ticks;
		callback->perf_register = performance_counter_noop;
		callback->perf_start = performance_counter_noop;
		callback->perf_stop = performance_counter_noop;
		callback->perf_log = performance_log;
		return true;
	}
	case RETRO_ENVIRONMENT_SET_VARIABLES:
		options_set_variables(data);
		return true;
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
		options_set_definitions(data);
		return true;
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
		options_set_definitions(((const struct retro_core_options_intl *)data)->us);
		return true;
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
		options_set_v2(data);
		return true;
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
		options_set_v2(((const struct retro_core_options_v2_intl *)data)->us);
		return true;
	case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
		*(unsigned *)data = 2;
		return true;
	case RETRO_ENVIRONMENT_GET_VARIABLE:
		return option_get(data);
	case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
		*(bool *)data = options_changed();
		return true;
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
	case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK:
		return true;
	case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
		core_supports_no_game = *(const bool *)data;
		return true;
	case RETRO_ENVIRONMENT_GET_CAN_DUPE:
		*(bool *)data = true;
		return true;
	case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
		return true;
	case RETRO_ENVIRONMENT_GET_LANGUAGE:
		*(unsigned *)data = RETRO_LANGUAGE_ENGLISH;
		return true;
	case RETRO_ENVIRONMENT_GET_USERNAME:
		*(const char **)data = "player";
		return true;
	case RETRO_ENVIRONMENT_SET_HW_RENDER:
		return hardware_request(data);
	case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER:
		*(unsigned *)data = RETRO_HW_CONTEXT_OPENGL;
		return true;
	case RETRO_ENVIRONMENT_SET_HW_SHARED_CONTEXT:
		return true;
	case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK: {
		const struct retro_frame_time_callback *callback = data;
		frame_time_callback = callback->callback;
		frame_time_reference = callback->reference;
		return true;
	}
	case RETRO_ENVIRONMENT_SET_AUDIO_CALLBACK:
		audio_callback = *(const struct retro_audio_callback *)data;
		audio_callback_set = true;
		if (audio_callback.set_state)
			audio_callback.set_state(true);
		return true;
	case RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK:
		keyboard_callback = *(const struct retro_keyboard_callback *)data;
		return true;
	case RETRO_ENVIRONMENT_SET_GEOMETRY:
	case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
	case RETRO_ENVIRONMENT_SET_ROTATION:
	case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
	case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
	case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
	case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO:
	case RETRO_ENVIRONMENT_SET_MEMORY_MAPS:
	case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS:
	case RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS:
	case RETRO_ENVIRONMENT_SET_CONTENT_INFO_OVERRIDE:
	case RETRO_ENVIRONMENT_SET_MINIMUM_AUDIO_LATENCY:
	case RETRO_ENVIRONMENT_SET_FASTFORWARDING_OVERRIDE:
	case RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE:
	case RETRO_ENVIRONMENT_SET_DISK_CONTROL_EXT_INTERFACE:
	case RETRO_ENVIRONMENT_SET_AUDIO_BUFFER_STATUS_CALLBACK:
		return true;
	case RETRO_ENVIRONMENT_SET_MESSAGE:
		printf("core message: %s\n", ((const struct retro_message *)data)->msg);
		return true;
	case RETRO_ENVIRONMENT_SET_MESSAGE_EXT:
		printf("core message: %s\n", ((const struct retro_message_ext *)data)->msg);
		return true;
	case RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION:
		*(unsigned *)data = 1;
		return true;
	case RETRO_ENVIRONMENT_GET_DISK_CONTROL_INTERFACE_VERSION:
		*(unsigned *)data = 1;
		return true;
	case RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS:
		*(unsigned *)data = 1;
		return true;
	case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE:
		*(int *)data = 3;
		return true;
	case RETRO_ENVIRONMENT_GET_FASTFORWARDING:
		*(bool *)data = false;
		return true;
	case RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE:
		*(float *)data = 60.0f;
		return true;
	case RETRO_ENVIRONMENT_GET_THROTTLE_STATE: {
		struct retro_throttle_state *state = data;
		state->mode = RETRO_THROTTLE_UNBLOCKED;
		state->rate = 0.0f;
		return true;
	}
	case RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT:
		*(int *)data = RETRO_SAVESTATE_CONTEXT_NORMAL;
		return true;
	case RETRO_ENVIRONMENT_GET_GAME_INFO_EXT:
		return describe_game(data);
	case RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES:
		*(uint64_t *)data = (1 << RETRO_DEVICE_JOYPAD) | (1 << RETRO_DEVICE_ANALOG);
		return true;
	case RETRO_ENVIRONMENT_SHUTDOWN:
		report("the core asked to shut down");
		return true;
	default:
		if (settings.verbose)
			report("environment call %u not handled", command);
		return false;
	}
}
