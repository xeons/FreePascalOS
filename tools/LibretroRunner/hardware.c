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
 * Hardware rendering for cores that draw with OpenGL or OpenGL ES
 * (SET_HW_RENDER): a context on EGL's surfaceless platform (Mesa,
 * llvmpipe: no window, no display server) and a framebuffer object of
 * the core's largest size that the core draws into. A frame the core
 * shows (RETRO_HW_FRAME_BUFFER_VALID) is read back with glReadPixels.
 * libEGL is opened at run time, so the runner works without Mesa for
 * the cores that draw in software. Vulkan is not offered.
 */

#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

#include "runner.h"

typedef void *egl_display;
typedef void *egl_config;
typedef void *egl_context;
typedef void *egl_surface;
typedef int32_t egl_int;
typedef void (*any_function)(void);

enum {
	EGL_NONE = 0x3038,
	EGL_SURFACE_TYPE = 0x3033,
	EGL_PBUFFER_BIT = 0x0001,
	EGL_RENDERABLE_TYPE = 0x3040,
	EGL_OPENGL_ES2_BIT = 0x0004,
	EGL_OPENGL_BIT = 0x0008,
	EGL_OPENGL_ES3_BIT = 0x0040,
	EGL_RED_SIZE = 0x3024,
	EGL_GREEN_SIZE = 0x3023,
	EGL_BLUE_SIZE = 0x3022,
	EGL_ALPHA_SIZE = 0x3021,
	EGL_DEPTH_SIZE = 0x3025,
	EGL_STENCIL_SIZE = 0x3026,
	EGL_WIDTH = 0x3057,
	EGL_HEIGHT = 0x3056,
	EGL_OPENGL_ES_API = 0x30A0,
	EGL_OPENGL_API = 0x30A2,
	EGL_CONTEXT_MAJOR_VERSION = 0x3098,
	EGL_CONTEXT_MINOR_VERSION = 0x30FB,
	EGL_CONTEXT_OPENGL_PROFILE_MASK = 0x30FD,
	EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT = 0x0001,
	EGL_PLATFORM_SURFACELESS_MESA = 0x31DD,
};

enum {
	GL_TEXTURE_2D = 0x0DE1,
	GL_RGBA = 0x1908,
	GL_UNSIGNED_BYTE = 0x1401,
	GL_TEXTURE_MIN_FILTER = 0x2801,
	GL_NEAREST = 0x2600,
	GL_PACK_ALIGNMENT = 0x0D05,
	GL_FRAMEBUFFER = 0x8D40,
	GL_RENDERBUFFER = 0x8D41,
	GL_COLOR_ATTACHMENT0 = 0x8CE0,
	GL_DEPTH_ATTACHMENT = 0x8D00,
	GL_DEPTH_STENCIL_ATTACHMENT = 0x821A,
	GL_DEPTH_COMPONENT16 = 0x81A5,
	GL_DEPTH24_STENCIL8 = 0x88F0,
	GL_FRAMEBUFFER_COMPLETE = 0x8CD5,
	GL_VERSION = 0x1F02,
	GL_RENDERER = 0x1F01,
	GL_PIXEL_PACK_BUFFER = 0x88EB,
	GL_READ_FRAMEBUFFER = 0x8CA8,
};

static struct {
	any_function (*get_proc_address)(const char *name);
	egl_display (*get_platform_display)(unsigned platform, void *native, const intptr_t *attributes);
	unsigned (*initialize)(egl_display display, egl_int *major, egl_int *minor);
	unsigned (*bind_api)(unsigned api);
	unsigned (*choose_config)(egl_display display, const egl_int *attributes, egl_config *configs,
				  egl_int size, egl_int *count);
	egl_context (*create_context)(egl_display display, egl_config config, egl_context share,
				      const egl_int *attributes);
	egl_surface (*create_pbuffer_surface)(egl_display display, egl_config config, const egl_int *attributes);
	unsigned (*make_current)(egl_display display, egl_surface draw, egl_surface read, egl_context context);
	unsigned (*destroy_context)(egl_display display, egl_context context);
	unsigned (*terminate)(egl_display display);
} egl;

static struct {
	void (*gen_framebuffers)(int count, unsigned *names);
	void (*bind_framebuffer)(unsigned target, unsigned name);
	void (*gen_textures)(int count, unsigned *names);
	void (*bind_texture)(unsigned target, unsigned name);
	void (*tex_image_2d)(unsigned target, int level, int internal_format, int width, int height, int border,
			     unsigned format, unsigned type, const void *pixels);
	void (*tex_parameteri)(unsigned target, unsigned name, int value);
	void (*framebuffer_texture_2d)(unsigned target, unsigned attachment, unsigned texture_target,
				       unsigned texture, int level);
	void (*gen_renderbuffers)(int count, unsigned *names);
	void (*bind_renderbuffer)(unsigned target, unsigned name);
	void (*renderbuffer_storage)(unsigned target, unsigned format, int width, int height);
	void (*framebuffer_renderbuffer)(unsigned target, unsigned attachment, unsigned renderbuffer_target,
					 unsigned renderbuffer);
	unsigned (*check_framebuffer_status)(unsigned target);
	void (*read_pixels)(int x, int y, int width, int height, unsigned format, unsigned type, void *pixels);
	void (*pixel_storei)(unsigned name, int value);
	void (*bind_buffer)(unsigned target, unsigned buffer);
	const char *(*get_string)(unsigned name);
} gl;

static struct retro_hw_render_callback request;
static bool requested;
static egl_display display;
static egl_context context;
static unsigned framebuffer, color_texture, depth_buffer;
static unsigned framebuffer_width, framebuffer_height;
static uint8_t *read_back;
static uint32_t *converted;

static uintptr_t RETRO_CALLCONV current_framebuffer(void)
{
	return framebuffer;
}

static retro_proc_address_t RETRO_CALLCONV proc_address(const char *name)
{
	return (retro_proc_address_t)egl.get_proc_address(name);
}

bool hardware_request(struct retro_hw_render_callback *callback)
{
	switch (callback->context_type) {
	case RETRO_HW_CONTEXT_OPENGL:
	case RETRO_HW_CONTEXT_OPENGL_CORE:
	case RETRO_HW_CONTEXT_OPENGLES2:
	case RETRO_HW_CONTEXT_OPENGLES3:
	case RETRO_HW_CONTEXT_OPENGLES_VERSION:
		break;
	default:
		return false;
	}
	callback->get_current_framebuffer = current_framebuffer;
	callback->get_proc_address = proc_address;
	request = *callback;
	requested = true;
	return true;
}

bool hardware_requested(void)
{
	return requested;
}

const char *hardware_description(void)
{
	switch (request.context_type) {
	case RETRO_HW_CONTEXT_OPENGL:
		return "OpenGL (compatibility profile)";
	case RETRO_HW_CONTEXT_OPENGL_CORE:
		return "OpenGL (core profile)";
	case RETRO_HW_CONTEXT_OPENGLES2:
		return "OpenGL ES 2";
	case RETRO_HW_CONTEXT_OPENGLES3:
		return "OpenGL ES 3";
	default:
		return "OpenGL ES";
	}
}

static bool open_egl(void)
{
	void *library = dlopen("libEGL.so.1", RTLD_NOW | RTLD_GLOBAL);
	if (!library)
		library = dlopen("libEGL.so", RTLD_NOW | RTLD_GLOBAL);
	if (!library) {
		report("no libEGL: %s", dlerror());
		return false;
	}
	egl.get_proc_address = (any_function(*)(const char *))dlsym(library, "eglGetProcAddress");
	if (!egl.get_proc_address)
		return false;
#define EGL_FUNCTION(field, name) (*(void **)&egl.field = (void *)egl.get_proc_address(name))
	EGL_FUNCTION(get_platform_display, "eglGetPlatformDisplay");
	EGL_FUNCTION(initialize, "eglInitialize");
	EGL_FUNCTION(bind_api, "eglBindAPI");
	EGL_FUNCTION(choose_config, "eglChooseConfig");
	EGL_FUNCTION(create_context, "eglCreateContext");
	EGL_FUNCTION(create_pbuffer_surface, "eglCreatePbufferSurface");
	EGL_FUNCTION(make_current, "eglMakeCurrent");
	EGL_FUNCTION(destroy_context, "eglDestroyContext");
	EGL_FUNCTION(terminate, "eglTerminate");
#undef EGL_FUNCTION
	return egl.get_platform_display && egl.initialize && egl.bind_api && egl.choose_config &&
	       egl.create_context && egl.make_current;
}

static bool load_gl(void)
{
#define GL_FUNCTION(field, name) (*(void **)&gl.field = (void *)egl.get_proc_address(name))
	GL_FUNCTION(gen_framebuffers, "glGenFramebuffers");
	GL_FUNCTION(bind_framebuffer, "glBindFramebuffer");
	GL_FUNCTION(gen_textures, "glGenTextures");
	GL_FUNCTION(bind_texture, "glBindTexture");
	GL_FUNCTION(tex_image_2d, "glTexImage2D");
	GL_FUNCTION(tex_parameteri, "glTexParameteri");
	GL_FUNCTION(framebuffer_texture_2d, "glFramebufferTexture2D");
	GL_FUNCTION(gen_renderbuffers, "glGenRenderbuffers");
	GL_FUNCTION(bind_renderbuffer, "glBindRenderbuffer");
	GL_FUNCTION(renderbuffer_storage, "glRenderbufferStorage");
	GL_FUNCTION(framebuffer_renderbuffer, "glFramebufferRenderbuffer");
	GL_FUNCTION(check_framebuffer_status, "glCheckFramebufferStatus");
	GL_FUNCTION(read_pixels, "glReadPixels");
	GL_FUNCTION(pixel_storei, "glPixelStorei");
	GL_FUNCTION(bind_buffer, "glBindBuffer");
	GL_FUNCTION(get_string, "glGetString");
#undef GL_FUNCTION
	return gl.gen_framebuffers && gl.bind_framebuffer && gl.gen_textures && gl.tex_image_2d &&
	       gl.framebuffer_texture_2d && gl.check_framebuffer_status && gl.read_pixels && gl.get_string;
}

static bool make_context(void)
{
	bool desktop = request.context_type == RETRO_HW_CONTEXT_OPENGL ||
		       request.context_type == RETRO_HW_CONTEXT_OPENGL_CORE;
	unsigned major = request.version_major, minor = request.version_minor;
	if (request.context_type == RETRO_HW_CONTEXT_OPENGLES2)
		major = 2, minor = 0;
	else if (request.context_type == RETRO_HW_CONTEXT_OPENGLES3)
		major = 3, minor = 0;
	unsigned renderable = desktop ? EGL_OPENGL_BIT : major >= 3 ? EGL_OPENGL_ES3_BIT : EGL_OPENGL_ES2_BIT;
	display = egl.get_platform_display(EGL_PLATFORM_SURFACELESS_MESA, NULL, NULL);
	egl_int egl_major, egl_minor;
	if (!display || !egl.initialize(display, &egl_major, &egl_minor))
		return false;
	if (!egl.bind_api(desktop ? EGL_OPENGL_API : EGL_OPENGL_ES_API))
		return false;
	const egl_int config_attributes[] = {
		EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, (egl_int)renderable,
		EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
		EGL_DEPTH_SIZE, 24, EGL_STENCIL_SIZE, 8, EGL_NONE,
	};
	egl_config config;
	egl_int count = 0;
	if (!egl.choose_config(display, config_attributes, &config, 1, &count) || count < 1)
		return false;
	egl_int context_attributes[16];
	unsigned length = 0;
	if (!desktop || request.context_type == RETRO_HW_CONTEXT_OPENGL_CORE) {
		if (major) {
			context_attributes[length++] = EGL_CONTEXT_MAJOR_VERSION;
			context_attributes[length++] = (egl_int)major;
			context_attributes[length++] = EGL_CONTEXT_MINOR_VERSION;
			context_attributes[length++] = (egl_int)minor;
		}
		if (desktop) {
			context_attributes[length++] = EGL_CONTEXT_OPENGL_PROFILE_MASK;
			context_attributes[length++] = EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT;
		}
	}
	context_attributes[length] = EGL_NONE;
	context = egl.create_context(display, config, NULL, context_attributes);
	if (!context)
		return false;
	egl_surface surface = NULL;
	if (!egl.make_current(display, NULL, NULL, context)) {
		const egl_int pbuffer_attributes[] = {EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE};
		surface = egl.create_pbuffer_surface ? egl.create_pbuffer_surface(display, config, pbuffer_attributes)
						     : NULL;
		if (!surface || !egl.make_current(display, surface, surface, context))
			return false;
	}
	return true;
}

static bool make_framebuffer(unsigned width, unsigned height)
{
	framebuffer_width = width;
	framebuffer_height = height;
	gl.gen_framebuffers(1, &framebuffer);
	gl.bind_framebuffer(GL_FRAMEBUFFER, framebuffer);
	gl.gen_textures(1, &color_texture);
	gl.bind_texture(GL_TEXTURE_2D, color_texture);
	gl.tex_parameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
	gl.tex_image_2d(GL_TEXTURE_2D, 0, GL_RGBA, (int)width, (int)height, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
	gl.framebuffer_texture_2d(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, color_texture, 0);
	if (request.depth) {
		gl.gen_renderbuffers(1, &depth_buffer);
		gl.bind_renderbuffer(GL_RENDERBUFFER, depth_buffer);
		gl.renderbuffer_storage(GL_RENDERBUFFER, request.stencil ? GL_DEPTH24_STENCIL8 : GL_DEPTH_COMPONENT16,
					(int)width, (int)height);
		gl.framebuffer_renderbuffer(GL_FRAMEBUFFER,
					    request.stencil ? GL_DEPTH_STENCIL_ATTACHMENT : GL_DEPTH_ATTACHMENT,
					    GL_RENDERBUFFER, depth_buffer);
	}
	gl.bind_texture(GL_TEXTURE_2D, 0);
	if (gl.check_framebuffer_status(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
		return false;
	read_back = malloc((size_t)width * height * 4);
	converted = malloc((size_t)width * height * 4);
	return read_back && converted;
}

bool hardware_start(unsigned max_width, unsigned max_height)
{
	if (!open_egl() || !make_context() || !load_gl())
		return false;
	report("renderer: %s, %s", gl.get_string(GL_RENDERER), gl.get_string(GL_VERSION));
	if (!make_framebuffer(max_width ? max_width : 640, max_height ? max_height : 480))
		return false;
	if (request.context_reset)
		request.context_reset();
	return true;
}

/* The core told its context is going (before its game is unloaded, as
   RetroArch does), while the context is still current. */
void hardware_context_lost(void)
{
	if (!requested || !context || !request.context_destroy)
		return;
	request.context_destroy();
	request.context_destroy = NULL;
}

void hardware_stop(void)
{
	if (!requested || !context)
		return;
	hardware_context_lost();
	egl.make_current(display, NULL, NULL, NULL);
	egl.destroy_context(display, context);
	egl.terminate(display);
	context = NULL;
}

/* A core drawing with its origin at the bottom left (as OpenGL does) has
   its picture turned upright. */
void hardware_read_frame(unsigned width, unsigned height)
{
	if (!context || width == 0 || height == 0)
		return;
	if (width > framebuffer_width)
		width = framebuffer_width;
	if (height > framebuffer_height)
		height = framebuffer_height;
	/* The core's state is its own: a pixel buffer it left bound would
	   take the pixels read (RetroArch unbinds it too). */
	gl.bind_framebuffer(GL_READ_FRAMEBUFFER, framebuffer);
	if (gl.bind_buffer)
		gl.bind_buffer(GL_PIXEL_PACK_BUFFER, 0);
	if (gl.pixel_storei)
		gl.pixel_storei(GL_PACK_ALIGNMENT, 1);
	gl.read_pixels(0, 0, (int)width, (int)height, GL_RGBA, GL_UNSIGNED_BYTE, read_back);
	for (size_t index = 0; index < (size_t)width * height; index++) {
		const uint8_t *pixel = read_back + index * 4;
		converted[index] = (uint32_t)pixel[0] << 16 | (uint32_t)pixel[1] << 8 | pixel[2];
	}
	video_accept_frame(converted, width, height, request.bottom_left_origin);
}
