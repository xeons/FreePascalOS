/* A libretro core for testing RetroArch: it takes any file as its
 * content, draws a picture that moves every frame (colour bars, a
 * square crossing them, a bar per held button), plays a 440 Hz tone,
 * and logs what reaches it - the content, its frames, the controller's
 * buttons and sticks, the keys - through RetroArch's log, where a test
 * reads it. The south button (RetroArch's B) holds the strong rumble
 * motor on while pressed.
 *
 * Copyright (C) 2026 FreePascalOS contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or (at
 * your option) any later version.
 *
 * This program is distributed in the hope that it will be useful, but
 * WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
 * General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

#include <math.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <libretro.h>

#define WIDTH 320
#define HEIGHT 240
#define SAMPLE_RATE 48000
#define FRAMES_PER_SECOND 60
#define SAMPLES_PER_FRAME (SAMPLE_RATE / FRAMES_PER_SECOND)
#define TONE_HERTZ 440.0
#define BUTTONS 16

static retro_environment_t environment;
static retro_video_refresh_t video_refresh;
static retro_audio_sample_batch_t audio_batch;
static retro_input_poll_t input_poll;
static retro_input_state_t input_state;
static retro_log_printf_t log_printf;
static struct retro_rumble_interface rumble;
static bool rumble_available;

static uint32_t frame_buffer[WIDTH * HEIGHT];
static int16_t audio_buffer[SAMPLES_PER_FRAME * 2];
static uint64_t frame_count;
static double tone_phase;
static uint32_t content_checksum;
static size_t content_size;
static int16_t held_buttons;
static int16_t last_axes[4];
static bool rumbling;

static const char *const button_names[BUTTONS] = {
   "b", "y", "select", "start", "up", "down", "left", "right",
   "a", "x", "l", "r", "l2", "r2", "l3", "r3"
};

static void log_line(enum retro_log_level level, const char *format, ...)
{
   char text[256];
   va_list arguments;
   va_start(arguments, format);
   vsnprintf(text, sizeof(text), format, arguments);
   va_end(arguments);
   if (log_printf)
      log_printf(level, "[testcore] %s\n", text);
   else
      fprintf(stderr, "[testcore] %s\n", text);
}

static void keyboard_event(bool down, unsigned keycode, uint32_t character,
      uint16_t modifiers)
{
   log_line(RETRO_LOG_INFO, "key %s code %u character %u modifiers %u",
         down ? "down" : "up", keycode, (unsigned)character, (unsigned)modifiers);
}

RETRO_API void retro_set_environment(retro_environment_t callback)
{
   struct retro_log_callback logging;
   bool no_content = false;
   environment = callback;
   if (environment(RETRO_ENVIRONMENT_GET_LOG_INTERFACE, &logging))
      log_printf = logging.log;
   environment(RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME, &no_content);
}

RETRO_API void retro_set_video_refresh(retro_video_refresh_t callback) { video_refresh = callback; }
RETRO_API void retro_set_audio_sample(retro_audio_sample_t callback) { (void)callback; }
RETRO_API void retro_set_audio_sample_batch(retro_audio_sample_batch_t callback) { audio_batch = callback; }
RETRO_API void retro_set_input_poll(retro_input_poll_t callback) { input_poll = callback; }
RETRO_API void retro_set_input_state(retro_input_state_t callback) { input_state = callback; }

RETRO_API void retro_init(void)
{
   frame_count = 0;
   tone_phase  = 0.0;
}

RETRO_API void retro_deinit(void)
{
}

RETRO_API unsigned retro_api_version(void)
{
   return RETRO_API_VERSION;
}

RETRO_API void retro_get_system_info(struct retro_system_info *info)
{
   memset(info, 0, sizeof(*info));
   info->library_name     = "FreePascalOS Test Core";
   info->library_version  = "1.0";
   info->valid_extensions = "fptest|txt|bin";
   info->need_fullpath    = false;
   info->block_extract    = true;
}

RETRO_API void retro_get_system_av_info(struct retro_system_av_info *info)
{
   memset(info, 0, sizeof(*info));
   info->timing.fps            = FRAMES_PER_SECOND;
   info->timing.sample_rate    = SAMPLE_RATE;
   info->geometry.base_width   = WIDTH;
   info->geometry.base_height  = HEIGHT;
   info->geometry.max_width    = WIDTH;
   info->geometry.max_height   = HEIGHT;
   info->geometry.aspect_ratio = 4.0f / 3.0f;
}

RETRO_API void retro_set_controller_port_device(unsigned port, unsigned device)
{
   (void)port;
   (void)device;
}

RETRO_API void retro_reset(void)
{
   frame_count = 0;
}

static void fill_rectangle(int left, int top, int width, int height, uint32_t colour)
{
   int x, y;
   for (y = top; y < top + height && y < HEIGHT; y++)
      for (x = left; x < left + width && x < WIDTH; x++)
         if (x >= 0 && y >= 0)
            frame_buffer[y * WIDTH + x] = colour;
}

static void draw_frame(void)
{
   static const uint32_t bars[8] = {
      0xFFFFFF, 0xFFFF00, 0x00FFFF, 0x00FF00, 0xFF00FF, 0xFF0000, 0x0000FF, 0x000000
   };
   const int square = (int)(frame_count * 2 % (WIDTH + 32)) - 32;
   int bar, button;

   for (bar = 0; bar < 8; bar++)
      fill_rectangle(bar * (WIDTH / 8), 0, WIDTH / 8, HEIGHT * 2 / 3, bars[bar]);
   fill_rectangle(0, HEIGHT * 2 / 3, WIDTH, HEIGHT / 3, 0x202040);
   fill_rectangle(square, HEIGHT / 3 - 16, 32, 32, 0x808080);
   /* A bar per held button along the bottom */
   for (button = 0; button < BUTTONS; button++)
      if (held_buttons & (1 << button))
         fill_rectangle(button * (WIDTH / BUTTONS) + 2, HEIGHT - 30,
               WIDTH / BUTTONS - 4, 24, 0xFFC000);
}

static void play_tone(void)
{
   const double step = 2.0 * 3.14159265358979323846 * TONE_HERTZ / SAMPLE_RATE;
   int sample;
   for (sample = 0; sample < SAMPLES_PER_FRAME; sample++)
   {
      const int16_t value = (int16_t)(sin(tone_phase) * 8000.0);
      audio_buffer[sample * 2]     = value;
      audio_buffer[sample * 2 + 1] = value;
      tone_phase += step;
      if (tone_phase > 2.0 * 3.14159265358979323846)
         tone_phase -= 2.0 * 3.14159265358979323846;
   }
   audio_batch(audio_buffer, SAMPLES_PER_FRAME);
}

static void read_input(void)
{
   int16_t buttons = 0;
   unsigned button, axis;

   input_poll();
   for (button = 0; button < BUTTONS; button++)
      if (input_state(0, RETRO_DEVICE_JOYPAD, 0, button))
         buttons |= (int16_t)(1 << button);
   for (button = 0; button < BUTTONS; button++)
   {
      const bool now    = (buttons & (1 << button)) != 0;
      const bool before = (held_buttons & (1 << button)) != 0;
      if (now != before)
         log_line(RETRO_LOG_INFO, "joypad 0 button %s %s", button_names[button],
               now ? "pressed" : "released");
   }
   held_buttons = buttons;

   for (axis = 0; axis < 4; axis++)
   {
      const int16_t value = input_state(0, RETRO_DEVICE_ANALOG, axis / 2, axis % 2);
      /* Logged when it crosses half way */
      if ((value > 16384) != (last_axes[axis] > 16384)
            || (value < -16384) != (last_axes[axis] < -16384))
         log_line(RETRO_LOG_INFO, "joypad 0 %s stick %s %d", axis / 2 ? "right" : "left",
               axis % 2 ? "y" : "x", value);
      last_axes[axis] = value;
   }

   /* The south button (B) rumbles */
   if (rumble_available && ((buttons & 1) != 0) != rumbling)
   {
      rumbling = (buttons & 1) != 0;
      rumble.set_rumble_state(0, RETRO_RUMBLE_STRONG, rumbling ? 0xFFFF : 0);
      log_line(RETRO_LOG_INFO, "rumble %s", rumbling ? "on" : "off");
   }
}

RETRO_API void retro_run(void)
{
   read_input();
   draw_frame();
   video_refresh(frame_buffer, WIDTH, HEIGHT, WIDTH * sizeof(uint32_t));
   play_tone();
   frame_count++;
   if (frame_count == 1 || frame_count % 60 == 0)
      log_line(RETRO_LOG_INFO, "frame %llu", (unsigned long long)frame_count);
}

RETRO_API bool retro_load_game(const struct retro_game_info *game)
{
   enum retro_pixel_format format = RETRO_PIXEL_FORMAT_XRGB8888;
   struct retro_keyboard_callback keyboard = { keyboard_event };
   size_t index;

   if (!environment(RETRO_ENVIRONMENT_SET_PIXEL_FORMAT, &format))
   {
      log_line(RETRO_LOG_ERROR, "XRGB8888 is not supported");
      return false;
   }
   environment(RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK, &keyboard);
   rumble_available = environment(RETRO_ENVIRONMENT_GET_RUMBLE_INTERFACE, &rumble)
      && rumble.set_rumble_state;

   content_size     = 0;
   content_checksum = 0;
   if (game && game->data)
   {
      const uint8_t *bytes = (const uint8_t*)game->data;
      content_size = game->size;
      for (index = 0; index < game->size; index++)
         content_checksum = content_checksum * 31 + bytes[index];
   }
   log_line(RETRO_LOG_INFO, "content loaded: %s, %lu bytes, checksum %08x, rumble %s",
         game && game->path ? game->path : "(none)", (unsigned long)content_size,
         (unsigned)content_checksum, rumble_available ? "yes" : "no");
   return true;
}

RETRO_API bool retro_load_game_special(unsigned type,
      const struct retro_game_info *info, size_t count)
{
   (void)type;
   (void)info;
   (void)count;
   return false;
}

RETRO_API void retro_unload_game(void)
{
   if (rumbling && rumble_available)
      rumble.set_rumble_state(0, RETRO_RUMBLE_STRONG, 0);
   rumbling = false;
   log_line(RETRO_LOG_INFO, "content unloaded after %llu frames",
         (unsigned long long)frame_count);
}

RETRO_API unsigned retro_get_region(void)
{
   return RETRO_REGION_NTSC;
}

RETRO_API size_t retro_serialize_size(void)
{
   return sizeof(frame_count);
}

RETRO_API bool retro_serialize(void *data, size_t size)
{
   if (size < sizeof(frame_count))
      return false;
   memcpy(data, &frame_count, sizeof(frame_count));
   return true;
}

RETRO_API bool retro_unserialize(const void *data, size_t size)
{
   if (size < sizeof(frame_count))
      return false;
   memcpy(&frame_count, data, sizeof(frame_count));
   return true;
}

RETRO_API void *retro_get_memory_data(unsigned id)
{
   (void)id;
   return NULL;
}

RETRO_API size_t retro_get_memory_size(unsigned id)
{
   (void)id;
   return 0;
}

RETRO_API void retro_cheat_reset(void)
{
}

RETRO_API void retro_cheat_set(unsigned index, bool enabled, const char *code)
{
   (void)index;
   (void)enabled;
   (void)code;
}
