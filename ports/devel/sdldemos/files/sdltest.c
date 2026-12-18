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
 * sdltest: SDL 3 on the display server and the system's sound, as games
 * use it.
 *
 *   sdltest info              the drivers, the displays and their modes,
 *                             the audio devices, key names
 *   sdltest gl                an OpenGL 3.2 core context drawing a
 *                             triangle, read back; swap intervals timed;
 *                             a resize
 *   sdltest es                the same with an OpenGL ES 3.0 context
 *   sdltest render            SDL's 2D renderer (software, in the window's
 *                             own surface) filling, read back
 *   sdltest vulkan            a Vulkan instance with the window surface
 *                             extensions, a surface for a window
 *   sdltest input             a window telling every event, until Escape:
 *                               R  relative mouse mode on or off
 *                               H  the cursor hidden or shown
 *                               C  puts "sdltest clipboard" on the clipboard
 *                               V  prints the clipboard's text
 *                               F  full screen on its display, or back
 *                               I  an icon and a cursor picture
 *   sdltest gamepad           (root) virtual controllers made through
 *                             /dev/gamepadinjector seen as SDL gamepads:
 *                             an Xbox 360 pad's buttons, sticks,
 *                             triggers, rumble and player lights; a
 *                             DualSense's touch pad and motion sensors;
 *                             a HID pad mapped by the Linux database
 *   sdltest play HZ SECONDS   a tone through an audio stream
 *   sdltest capture DEVICE S  records a device: frames, peak, frequency
 *
 * Every line starts with "sdltest: "; checks say "ok" or "FAIL", and a
 * mode with checks ends with "sdltest: all N checks passed" (status 0)
 * or how many failed.
 */
#include <SDL3/SDL.h>
#include <SDL3/SDL_opengl.h>
#include <vulkan/vulkan.h>
#include <SDL3/SDL_vulkan.h>
#include <freepascalos/gamepads.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int checks_run;
static int checks_failed;

static void check(int condition, const char *what)
{
	checks_run++;
	if (!condition)
		checks_failed++;
	printf("sdltest: %s %s\n", condition ? "ok  " : "FAIL", what);
	if (!condition && *SDL_GetError())
		printf("sdltest:      SDL says: %s\n", SDL_GetError());
	fflush(stdout);
}

static int finish(void)
{
	if (checks_failed == 0)
		printf("sdltest: all %d checks passed\n", checks_run);
	else
		printf("sdltest: %d of %d checks failed\n", checks_failed, checks_run);
	SDL_Quit();
	return checks_failed == 0 ? 0 : 1;
}

/* --- info ------------------------------------------------------------ */

static int run_info(void)
{
	static const SDL_Scancode keys[] = {SDL_SCANCODE_A, SDL_SCANCODE_Q, SDL_SCANCODE_Y, SDL_SCANCODE_Z,
					    SDL_SCANCODE_SEMICOLON, SDL_SCANCODE_MINUS, SDL_SCANCODE_KP_5,
					    SDL_SCANCODE_RETURN};
	SDL_DisplayID *displays;
	SDL_AudioDeviceID *devices;
	int count = 0, i, j;

	check(SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO), "SDL_Init with video and audio");
	printf("sdltest: SDL %d.%d.%d, video driver %s, audio driver %s\n", SDL_VERSIONNUM_MAJOR(SDL_GetVersion()),
	       SDL_VERSIONNUM_MINOR(SDL_GetVersion()), SDL_VERSIONNUM_MICRO(SDL_GetVersion()),
	       SDL_GetCurrentVideoDriver() ? SDL_GetCurrentVideoDriver() : "(none)",
	       SDL_GetCurrentAudioDriver() ? SDL_GetCurrentAudioDriver() : "(none)");
	check(SDL_GetCurrentVideoDriver() && strcmp(SDL_GetCurrentVideoDriver(), "freepascalos") == 0,
	      "the video driver is the display server's");
	check(SDL_GetCurrentAudioDriver() && strcmp(SDL_GetCurrentAudioDriver(), "freepascalos") == 0,
	      "the audio driver is the system's sound");

	displays = SDL_GetDisplays(&count);
	check(count > 0, "a display");
	for (i = 0; i < count; i++) {
		SDL_Rect bounds, usable;
		const SDL_DisplayMode *mode = SDL_GetDesktopDisplayMode(displays[i]);
		SDL_DisplayMode **modes;
		int mode_count = 0;

		SDL_GetDisplayBounds(displays[i], &bounds);
		SDL_GetDisplayUsableBounds(displays[i], &usable);
		printf("sdltest: display %s: %dx%d at %d,%d, usable %dx%d at %d,%d, %.0f Hz, scale %.2f\n",
		       SDL_GetDisplayName(displays[i]), mode ? mode->w : 0, mode ? mode->h : 0, bounds.x, bounds.y,
		       usable.w, usable.h, usable.x, usable.y, mode ? mode->refresh_rate : 0.0f,
		       SDL_GetDisplayContentScale(displays[i]));
		modes = SDL_GetFullscreenDisplayModes(displays[i], &mode_count);
		printf("sdltest: %d modes:", mode_count);
		for (j = 0; j < mode_count; j++)
			printf(" %dx%d", modes[j]->w, modes[j]->h);
		printf("\n");
		check(mode_count > 0, "the display lists its modes");
		SDL_free(modes);
	}
	SDL_free(displays);

	devices = SDL_GetAudioPlaybackDevices(&count);
	for (i = 0; i < count; i++)
		printf("sdltest: output %s\n", SDL_GetAudioDeviceName(devices[i]));
	check(count > 0, "an audio output");
	SDL_free(devices);
	devices = SDL_GetAudioRecordingDevices(&count);
	for (i = 0; i < count; i++)
		printf("sdltest: input %s\n", SDL_GetAudioDeviceName(devices[i]));
	SDL_free(devices);

	for (i = 0; i < (int)(sizeof(keys) / sizeof(keys[0])); i++)
		printf("sdltest: scancode %s is key %s\n", SDL_GetScancodeName(keys[i]),
		       SDL_GetKeyName(SDL_GetKeyFromScancode(keys[i], SDL_KMOD_NONE, false)));
	return finish();
}

/* --- gl and es --------------------------------------------------------- */

static PFNGLCREATESHADERPROC CreateShader;
static PFNGLSHADERSOURCEPROC ShaderSource;
static PFNGLCOMPILESHADERPROC CompileShader;
static PFNGLCREATEPROGRAMPROC CreateProgram;
static PFNGLATTACHSHADERPROC AttachShader;
static PFNGLLINKPROGRAMPROC LinkProgram;
static PFNGLGETPROGRAMIVPROC GetProgramiv;
static PFNGLUSEPROGRAMPROC UseProgram;
static PFNGLBINDATTRIBLOCATIONPROC BindAttribLocation;
static PFNGLGENBUFFERSPROC GenBuffers;
static PFNGLBINDBUFFERPROC BindBuffer;
static PFNGLBUFFERDATAPROC BufferData;
static PFNGLGENVERTEXARRAYSPROC GenVertexArrays;
static PFNGLBINDVERTEXARRAYPROC BindVertexArray;
static PFNGLVERTEXATTRIBPOINTERPROC VertexAttribPointer;
static PFNGLENABLEVERTEXATTRIBARRAYPROC EnableVertexAttribArray;
static void (APIENTRY *ClearColor)(GLfloat, GLfloat, GLfloat, GLfloat);
static void (APIENTRY *Clear)(GLbitfield);
static void (APIENTRY *Viewport)(GLint, GLint, GLsizei, GLsizei);
static void (APIENTRY *DrawArrays)(GLenum, GLint, GLsizei);
static void (APIENTRY *ReadPixels)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void *);
static const GLubyte *(APIENTRY *GetString)(GLenum);
static void (APIENTRY *Finish)(void);

#define LOAD(name) ((name = (__typeof__(name))SDL_GL_GetProcAddress("gl" #name)) != NULL)

static int load_functions(void)
{
	return LOAD(CreateShader) && LOAD(ShaderSource) && LOAD(CompileShader) && LOAD(CreateProgram) &&
	       LOAD(AttachShader) && LOAD(LinkProgram) && LOAD(GetProgramiv) && LOAD(UseProgram) &&
	       LOAD(BindAttribLocation) && LOAD(GenBuffers) && LOAD(BindBuffer) && LOAD(BufferData) &&
	       LOAD(GenVertexArrays) && LOAD(BindVertexArray) && LOAD(VertexAttribPointer) &&
	       LOAD(EnableVertexAttribArray) && LOAD(ClearColor) && LOAD(Clear) && LOAD(Viewport) &&
	       LOAD(DrawArrays) && LOAD(ReadPixels) && LOAD(GetString) && LOAD(Finish);
}

static GLuint compile(GLenum kind, const char *source)
{
	GLuint shader = CreateShader(kind);
	ShaderSource(shader, 1, &source, NULL);
	CompileShader(shader);
	return shader;
}

static int near(int value, int expected)
{
	return abs(value - expected) <= 3;
}

static int pixel_is(int x, int y, int r, int g, int b)
{
	unsigned char rgba[4] = {0, 0, 0, 0};
	ReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
	if (!(near(rgba[0], r) && near(rgba[1], g) && near(rgba[2], b)))
		printf("sdltest:      pixel %d,%d is %d %d %d, expected %d %d %d\n", x, y, rgba[0], rgba[1], rgba[2],
		       r, g, b);
	return near(rgba[0], r) && near(rgba[1], g) && near(rgba[2], b);
}

static void draw(GLuint program, int width, int height)
{
	Viewport(0, 0, width, height);
	ClearColor(0.0f, 0.0f, 1.0f, 1.0f);
	Clear(GL_COLOR_BUFFER_BIT);
	UseProgram(program);
	DrawArrays(GL_TRIANGLES, 0, 3);
}

static double frame_time(SDL_Window *window, GLuint program, int interval, int count)
{
	int width, height, i;
	Uint64 start;

	SDL_GL_SetSwapInterval(interval);
	SDL_GetWindowSizeInPixels(window, &width, &height);
	draw(program, width, height);
	SDL_GL_SwapWindow(window);
	start = SDL_GetTicksNS();
	for (i = 0; i < count; i++) {
		SDL_Event event;
		draw(program, width, height);
		SDL_GL_SwapWindow(window);
		while (SDL_PollEvent(&event)) {
		}
	}
	return (double)(SDL_GetTicksNS() - start) / 1e6 / count;
}

static int run_gl(int es)
{
	static const float corners[] = {-0.8f, -0.8f, 0.8f, -0.8f, 0.0f, 0.8f};
	const char *vertex_source = es ? "#version 300 es\nin vec2 place;\n"
					 "void main() { gl_Position = vec4(place, 0.0, 1.0); }\n"
				       : "#version 150 core\nin vec2 place;\n"
					 "void main() { gl_Position = vec4(place, 0.0, 1.0); }\n";
	const char *fragment_source = es ? "#version 300 es\nprecision mediump float;\nout vec4 colour;\n"
					   "void main() { colour = vec4(1.0, 0.0, 0.0, 1.0); }\n"
					 : "#version 150 core\nout vec4 colour;\n"
					   "void main() { colour = vec4(1.0, 0.0, 0.0, 1.0); }\n";
	SDL_Window *window;
	SDL_GLContext context;
	GLuint program, buffer, array;
	GLint linked = 0;
	int major = 0, minor = 0, profile = 0, width, height, i;
	double slow, fast;

	check(SDL_Init(SDL_INIT_VIDEO), "SDL_Init with video");
	if (es) {
		SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
		SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
		SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
	} else {
		SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_CORE);
		SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
		SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 2);
		SDL_GL_SetAttribute(SDL_GL_CONTEXT_FLAGS, SDL_GL_CONTEXT_FORWARD_COMPATIBLE_FLAG);
	}
	window = SDL_CreateWindow(es ? "sdltest ES" : "sdltest GL", 320, 240, SDL_WINDOW_OPENGL | SDL_WINDOW_RESIZABLE);
	check(window != NULL, es ? "a window for OpenGL ES" : "a window for OpenGL");
	if (!window)
		return finish();
	context = SDL_GL_CreateContext(window);
	check(context != NULL, es ? "an OpenGL ES 3.0 context" : "an OpenGL 3.2 core context");
	if (!context)
		return finish();
	check(load_functions(), "the GL functions load through SDL_GL_GetProcAddress");
	printf("sdltest: GL_VERSION %s\n", (const char *)GetString(GL_VERSION));
	printf("sdltest: GL_RENDERER %s\n", (const char *)GetString(GL_RENDERER));
	SDL_GL_GetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, &major);
	SDL_GL_GetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, &minor);
	SDL_GL_GetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, &profile);
	printf("sdltest: context %d.%d profile 0x%x\n", major, minor, profile);
	check(es ? strstr((const char *)GetString(GL_VERSION), "OpenGL ES 3") != NULL
		 : atof((const char *)GetString(GL_VERSION)) >= 3.2,
	      "the context's version is at least the one asked");

	SDL_GetWindowSizeInPixels(window, &width, &height);
	check(width == 320 && height == 240, "the window is 320x240 pixels");

	program = CreateProgram();
	AttachShader(program, compile(GL_VERTEX_SHADER, vertex_source));
	AttachShader(program, compile(GL_FRAGMENT_SHADER, fragment_source));
	BindAttribLocation(program, 0, "place");
	LinkProgram(program);
	GetProgramiv(program, GL_LINK_STATUS, &linked);
	check(linked, "the shaders link");
	GenVertexArrays(1, &array);
	BindVertexArray(array);
	GenBuffers(1, &buffer);
	BindBuffer(GL_ARRAY_BUFFER, buffer);
	BufferData(GL_ARRAY_BUFFER, sizeof(corners), corners, GL_STATIC_DRAW);
	VertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, NULL);
	EnableVertexAttribArray(0);

	draw(program, width, height);
	Finish();
	check(pixel_is(width / 2, height / 2, 255, 0, 0), "the triangle's middle is red");
	check(pixel_is(2, height - 3, 0, 0, 255), "the corner is the clear colour");
	SDL_GL_SwapWindow(window);

	slow = frame_time(window, program, 1, 30);
	fast = frame_time(window, program, 0, 30);
	printf("sdltest: interval 1: %.1f ms a frame, interval 0: %.1f ms a frame\n", slow, fast);
	check(slow >= 15.0, "swap interval 1 waits for the next sixtieth of a second");
	check(fast < slow, "swap interval 0 does not wait");

	SDL_SetWindowSize(window, 400, 300);
	for (i = 0; i < 20; i++) {
		SDL_Event event;
		while (SDL_PollEvent(&event)) {
		}
		SDL_Delay(10);
	}
	SDL_GetWindowSizeInPixels(window, &width, &height);
	check(width == 400 && height == 300, "SDL_SetWindowSize gives the window that size");
	draw(program, width, height);
	Finish();
	check(pixel_is(width / 2, height / 2, 255, 0, 0), "drawn at the new size");
	SDL_GL_SwapWindow(window);

	SDL_GL_DestroyContext(context);
	SDL_DestroyWindow(window);
	return finish();
}

/* --- render ------------------------------------------------------------ */

static int run_render(void)
{
	SDL_Window *window;
	SDL_Renderer *renderer;
	SDL_Surface *read;
	SDL_FRect square = {40.0f, 30.0f, 100.0f, 80.0f};
	Uint8 r = 0, g = 0, b = 0, a = 0;

	check(SDL_Init(SDL_INIT_VIDEO), "SDL_Init with video");
	window = SDL_CreateWindow("sdltest render", 240, 180, 0);
	check(window != NULL, "a window");
	if (!window)
		return finish();
	renderer = SDL_CreateRenderer(window, "software");
	check(renderer != NULL, "SDL's software renderer");
	if (!renderer)
		return finish();
	SDL_SetRenderDrawColor(renderer, 0, 128, 0, 255);
	SDL_RenderClear(renderer);
	SDL_SetRenderDrawColor(renderer, 255, 200, 0, 255);
	SDL_RenderFillRect(renderer, &square);
	read = SDL_RenderReadPixels(renderer, NULL);
	check(read != NULL, "the frame read back");
	if (read) {
		SDL_ReadSurfacePixel(read, 50, 40, &r, &g, &b, &a);
		check(r == 255 && g == 200 && b == 0, "the square is yellow");
		SDL_ReadSurfacePixel(read, 5, 5, &r, &g, &b, &a);
		check(r == 0 && g == 128 && b == 0, "the rest is green");
		SDL_DestroySurface(read);
	}
	check(SDL_RenderPresent(renderer), "presented in the window's surface");
	printf("sdltest: rendered\n");
	fflush(stdout);
	SDL_Delay(1500);
	SDL_DestroyRenderer(renderer);
	SDL_DestroyWindow(window);
	return finish();
}

/* --- vulkan ------------------------------------------------------------ */

static int run_vulkan(void)
{
	SDL_Window *window;
	char const *const *extensions;
	Uint32 count = 0, i;
	PFN_vkGetInstanceProcAddr get_proc;
	PFN_vkCreateInstance create_instance;
	PFN_vkDestroyInstance destroy_instance;
	VkInstanceCreateInfo info;
	VkApplicationInfo application;
	VkInstance instance = VK_NULL_HANDLE;
	VkSurfaceKHR surface = VK_NULL_HANDLE;
	VkResult result;

	check(SDL_Init(SDL_INIT_VIDEO), "SDL_Init with video");
	check(SDL_Vulkan_LoadLibrary(NULL), "the Vulkan loader loads, with VK_FPOS_window_surface");
	window = SDL_CreateWindow("sdltest Vulkan", 320, 240, SDL_WINDOW_VULKAN);
	check(window != NULL, "a window for Vulkan");
	if (!window)
		return finish();
	extensions = SDL_Vulkan_GetInstanceExtensions(&count);
	for (i = 0; i < count; i++)
		printf("sdltest: instance extension %s\n", extensions[i]);
	check(count == 2, "SDL asks for the surface extensions");

	get_proc = (PFN_vkGetInstanceProcAddr)SDL_Vulkan_GetVkGetInstanceProcAddr();
	create_instance = get_proc ? (PFN_vkCreateInstance)get_proc(VK_NULL_HANDLE, "vkCreateInstance") : NULL;
	check(create_instance != NULL, "vkCreateInstance");
	if (!create_instance)
		return finish();
	memset(&application, 0, sizeof(application));
	application.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
	application.pApplicationName = "sdltest";
	application.apiVersion = VK_API_VERSION_1_1;
	memset(&info, 0, sizeof(info));
	info.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
	info.pApplicationInfo = &application;
	info.enabledExtensionCount = count;
	info.ppEnabledExtensionNames = extensions;
	result = create_instance(&info, NULL, &instance);
	printf("sdltest: vkCreateInstance %d\n", (int)result);
	check(result == VK_SUCCESS, "an instance with them");
	if (result != VK_SUCCESS)
		return finish();
	check(SDL_Vulkan_CreateSurface(window, instance, NULL, &surface) && surface != VK_NULL_HANDLE,
	      "SDL_Vulkan_CreateSurface: a surface for the window");
	if (surface != VK_NULL_HANDLE) {
		PFN_vkEnumeratePhysicalDevices enumerate =
			(PFN_vkEnumeratePhysicalDevices)get_proc(instance, "vkEnumeratePhysicalDevices");
		PFN_vkGetPhysicalDeviceProperties properties_of =
			(PFN_vkGetPhysicalDeviceProperties)get_proc(instance, "vkGetPhysicalDeviceProperties");
		PFN_vkGetPhysicalDeviceSurfaceSupportKHR support_of =
			(PFN_vkGetPhysicalDeviceSurfaceSupportKHR)get_proc(instance, "vkGetPhysicalDeviceSurfaceSupportKHR");
		PFN_vkGetPhysicalDeviceSurfaceCapabilitiesKHR capabilities_of =
			(PFN_vkGetPhysicalDeviceSurfaceCapabilitiesKHR)get_proc(
				instance, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR");
		VkPhysicalDevice devices[8];
		Uint32 device_count = 8, presenting = 0;

		check(enumerate && properties_of && support_of && capabilities_of, "the surface functions");
		if (enumerate && enumerate(instance, &device_count, devices) >= 0) {
			for (i = 0; i < device_count; i++) {
				VkPhysicalDeviceProperties properties;
				VkSurfaceCapabilitiesKHR capabilities;
				VkBool32 supported = VK_FALSE;

				properties_of(devices[i], &properties);
				support_of(devices[i], 0, surface, &supported);
				memset(&capabilities, 0, sizeof(capabilities));
				capabilities_of(devices[i], surface, &capabilities);
				printf("sdltest: device %s: presents %d, extent %ux%u, %u-%u images, presentation support %d\n",
				       properties.deviceName, (int)supported, capabilities.currentExtent.width,
				       capabilities.currentExtent.height, capabilities.minImageCount, capabilities.maxImageCount,
				       SDL_Vulkan_GetPresentationSupport(instance, devices[i], 0) ? 1 : 0);
				if (supported && capabilities.currentExtent.width == 320 && capabilities.currentExtent.height == 240)
					presenting++;
			}
		}
		check(device_count > 0, "the loader lists the drivers' devices");
		check(presenting > 0, "a device presents to the window's surface, at the window's size");
		SDL_Vulkan_DestroySurface(instance, surface, NULL);
	}
	destroy_instance = (PFN_vkDestroyInstance)get_proc(instance, "vkDestroyInstance");
	if (destroy_instance)
		destroy_instance(instance, NULL);
	SDL_DestroyWindow(window);
	return finish();
}

/* --- input ------------------------------------------------------------- */

static void report_place(SDL_Window *window)
{
	int x, y, w, h;
	SDL_GetWindowPosition(window, &x, &y);
	SDL_GetWindowSize(window, &w, &h);
	printf("sdltest: place %d %d %d %d\n", x, y, w, h);
}

static void fill(SDL_Window *window, Uint8 red, Uint8 green, Uint8 blue)
{
	SDL_Surface *surface = SDL_GetWindowSurface(window);
	if (surface) {
		SDL_FillSurfaceRect(surface, NULL, SDL_MapSurfaceRGB(surface, red, green, blue));
		SDL_UpdateWindowSurface(window);
	}
}

static SDL_Cursor *picture_cursor;

static void set_pictures(SDL_Window *window)
{
	SDL_Surface *icon = SDL_CreateSurface(32, 32, SDL_PIXELFORMAT_RGBA32);
	SDL_Surface *picture = SDL_CreateSurface(16, 16, SDL_PIXELFORMAT_RGBA32);
	SDL_FillSurfaceRect(icon, NULL, SDL_MapSurfaceRGBA(icon, 255, 128, 0, 255));
	SDL_FillSurfaceRect(picture, NULL, SDL_MapSurfaceRGBA(picture, 0, 200, 255, 255));
	SDL_SetWindowIcon(window, icon);
	picture_cursor = SDL_CreateColorCursor(picture, 8, 8);
	if (picture_cursor)
		SDL_SetCursor(picture_cursor);
	SDL_DestroySurface(icon);
	SDL_DestroySurface(picture);
	printf("sdltest: pictures %s\n", picture_cursor ? "set" : "refused");
}

static int run_input(void)
{
	SDL_Window *window;
	int running = 1;

	if (!SDL_Init(SDL_INIT_VIDEO)) {
		printf("sdltest: SDL_Init: %s\n", SDL_GetError());
		return 1;
	}
	window = SDL_CreateWindow("sdltest input", 400, 300, SDL_WINDOW_RESIZABLE);
	if (!window) {
		printf("sdltest: no window: %s\n", SDL_GetError());
		return 1;
	}
	SDL_StartTextInput(window);
	fill(window, 40, 60, 90);
	report_place(window);
	fflush(stdout);

	while (running) {
		SDL_Event event;
		if (!SDL_WaitEventTimeout(&event, 1000))
			continue;
		do {
			switch (event.type) {
			case SDL_EVENT_QUIT:
				running = 0;
				break;
			case SDL_EVENT_KEY_DOWN:
			case SDL_EVENT_KEY_UP:
				printf("sdltest: key %s scancode %d (%s) raw 0x%x mod 0x%x name %s%s\n",
				       event.type == SDL_EVENT_KEY_DOWN ? "down" : "up", event.key.scancode,
				       SDL_GetScancodeName(event.key.scancode), (unsigned)event.key.raw,
				       (unsigned)event.key.mod, SDL_GetKeyName(event.key.key),
				       event.key.repeat ? " repeat" : "");
				if (event.type != SDL_EVENT_KEY_DOWN || event.key.repeat)
					break;
				switch (event.key.scancode) {
				case SDL_SCANCODE_ESCAPE:
					printf("sdltest: closing\n");
					running = 0;
					break;
				case SDL_SCANCODE_R:
					SDL_SetWindowRelativeMouseMode(window, !SDL_GetWindowRelativeMouseMode(window));
					printf("sdltest: relative %d\n", SDL_GetWindowRelativeMouseMode(window) ? 1 : 0);
					break;
				case SDL_SCANCODE_H:
					if (SDL_CursorVisible())
						SDL_HideCursor();
					else
						SDL_ShowCursor();
					printf("sdltest: cursor %s\n", SDL_CursorVisible() ? "shown" : "hidden");
					break;
				case SDL_SCANCODE_C:
					printf("sdltest: clipboard %s\n",
					       SDL_SetClipboardText("sdltest clipboard") ? "set" : "refused");
					break;
				case SDL_SCANCODE_V:
				{
					char *text = SDL_GetClipboardText();
					printf("sdltest: clipboard \"%s\"\n", text ? text : "");
					SDL_free(text);
					break;
				}
				case SDL_SCANCODE_F:
				{
					const int full = (SDL_GetWindowFlags(window) & SDL_WINDOW_FULLSCREEN) != 0;
					SDL_SetWindowFullscreen(window, !full);
					break;
				}
				case SDL_SCANCODE_I:
					set_pictures(window);
					break;
				default:
					break;
				}
				break;
			case SDL_EVENT_TEXT_INPUT:
				printf("sdltest: text \"%s\"\n", event.text.text);
				break;
			case SDL_EVENT_MOUSE_MOTION:
				if (SDL_GetWindowRelativeMouseMode(window))
					printf("sdltest: relative motion %.0f %.0f\n", event.motion.xrel, event.motion.yrel);
				else
					printf("sdltest: motion %.0f %.0f\n", event.motion.x, event.motion.y);
				break;
			case SDL_EVENT_MOUSE_BUTTON_DOWN:
			case SDL_EVENT_MOUSE_BUTTON_UP:
				printf("sdltest: button %d %s at %.0f %.0f\n", event.button.button,
				       event.button.down ? "down" : "up", event.button.x, event.button.y);
				break;
			case SDL_EVENT_MOUSE_WHEEL:
				printf("sdltest: wheel %.0f %.0f\n", event.wheel.x, event.wheel.y);
				break;
			case SDL_EVENT_WINDOW_FOCUS_GAINED:
				printf("sdltest: focus 1\n");
				break;
			case SDL_EVENT_WINDOW_FOCUS_LOST:
				printf("sdltest: focus 0\n");
				break;
			case SDL_EVENT_WINDOW_MOUSE_ENTER:
				printf("sdltest: enter\n");
				break;
			case SDL_EVENT_WINDOW_MOUSE_LEAVE:
				printf("sdltest: leave\n");
				break;
			case SDL_EVENT_WINDOW_RESIZED:
				printf("sdltest: size %d %d\n", event.window.data1, event.window.data2);
				fill(window, 40, 60, 90);
				break;
			case SDL_EVENT_WINDOW_ENTER_FULLSCREEN:
			{
				int w, h;
				SDL_GetWindowSizeInPixels(window, &w, &h);
				printf("sdltest: full screen\n");
				break;
			}
			case SDL_EVENT_WINDOW_LEAVE_FULLSCREEN:
				printf("sdltest: windowed\n");
				break;
			case SDL_EVENT_WINDOW_CLOSE_REQUESTED:
				printf("sdltest: close requested\n");
				running = 0;
				break;
			case SDL_EVENT_DROP_FILE:
				printf("sdltest: drop %s\n", event.drop.data);
				break;
			default:
				break;
			}
			fflush(stdout);
		} while (running && SDL_PollEvent(&event));
	}

	if (picture_cursor)
		SDL_DestroyCursor(picture_cursor);
	SDL_DestroyWindow(window);
	SDL_Quit();
	printf("sdltest: ended 0\n");
	return 0;
}

/* --- audio ------------------------------------------------------------- */

static int run_play(double frequency, double seconds)
{
	SDL_AudioSpec spec = {SDL_AUDIO_F32, 1, 48000};
	SDL_AudioStream *stream;
	const int count = (int)(seconds * spec.freq);
	float *samples;
	int i;

	check(SDL_Init(SDL_INIT_AUDIO), "SDL_Init with audio");
	stream = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, NULL, NULL);
	check(stream != NULL, "a stream to the default output");
	if (!stream)
		return finish();
	samples = (float *)malloc(sizeof(float) * (size_t)count);
	for (i = 0; i < count; i++)
		samples[i] = 0.5f * (float)sin(2.0 * M_PI * frequency * i / spec.freq);
	SDL_PutAudioStreamData(stream, samples, (int)sizeof(float) * count);
	free(samples);
	SDL_ResumeAudioStreamDevice(stream);
	while (SDL_GetAudioStreamQueued(stream) > 0)
		SDL_Delay(20);
	SDL_Delay(100);
	printf("sdltest: played %.0f Hz for %.1f s\n", frequency, seconds);
	SDL_DestroyAudioStream(stream);
	return finish();
}

static int run_capture(const char *name, double seconds)
{
	SDL_AudioSpec spec = {SDL_AUDIO_S16, 1, 16000};
	SDL_AudioDeviceID *devices, chosen = 0;
	SDL_AudioStream *stream;
	const int wanted = (int)(seconds * spec.freq);
	short *samples;
	int count = 0, taken = 0, crossings = 0, peak = 0, i;

	check(SDL_Init(SDL_INIT_AUDIO), "SDL_Init with audio");
	devices = SDL_GetAudioRecordingDevices(&count);
	for (i = 0; i < count; i++)
		if (strcmp(SDL_GetAudioDeviceName(devices[i]), name) == 0)
			chosen = devices[i];
	SDL_free(devices);
	check(chosen != 0, "the device is listed");
	if (!chosen)
		return finish();
	stream = SDL_OpenAudioDeviceStream(chosen, &spec, NULL, NULL);
	check(stream != NULL, "a stream from it");
	if (!stream)
		return finish();
	SDL_ResumeAudioStreamDevice(stream);
	samples = (short *)calloc((size_t)wanted, sizeof(short));
	while (taken < wanted) {
		const int got = SDL_GetAudioStreamData(stream, samples + taken, (wanted - taken) * (int)sizeof(short));
		if (got > 0)
			taken += got / (int)sizeof(short);
		else
			SDL_Delay(10);
	}
	SDL_DestroyAudioStream(stream);
	for (i = 0; i < taken; i++) {
		if (abs(samples[i]) > peak)
			peak = abs(samples[i]);
		if (i > 0 && samples[i - 1] < 0 && samples[i] >= 0)
			crossings++;
	}
	free(samples);
	printf("sdltest: captured %d frames from %s, peak %d%%, about %.0f Hz\n", taken, name, peak * 100 / 32768,
	       peak > 300 ? floor(crossings / seconds / 10.0 + 0.5) * 10.0 : 0.0);
	return finish();
}

/* --- gamepad --------------------------------------------------------- */

static int injector = -1;

static int inject_connect(uint16_t protocol, uint16_t vendor, uint16_t product, uint16_t version,
			  const uint8_t *descriptor, uint32_t length)
{
	struct fpos_gamepad_injection injection;
	memset(&injection, 0, sizeof(injection));
	injection.operation = FPOS_GAMEPAD_INJECT_CONNECT;
	injection.protocol = protocol;
	injection.vendor = vendor;
	injection.product = product;
	injection.version = version;
	injection.data_length = length;
	if (length)
		memcpy(injection.data, descriptor, length);
	if (fpos_gamepads_control(injector, FPOS_CONTROL_GAMEPAD_INJECT, &injection, sizeof(injection),
				  FPOS_CONTROL_DATA_IN | FPOS_CONTROL_DATA_OUT) < 0)
		return -1;
	return injection.handle;
}

static void inject_report(int handle, const uint8_t *data, uint32_t length)
{
	struct fpos_gamepad_injection injection;
	memset(&injection, 0, sizeof(injection));
	injection.operation = FPOS_GAMEPAD_INJECT_REPORT;
	injection.handle = handle;
	injection.data_length = length;
	memcpy(injection.data, data, length);
	fpos_gamepads_control(injector, FPOS_CONTROL_GAMEPAD_INJECT, &injection, sizeof(injection),
			      FPOS_CONTROL_DATA_IN | FPOS_CONTROL_DATA_OUT);
}

static void inject_disconnect(int handle)
{
	struct fpos_gamepad_injection injection;
	memset(&injection, 0, sizeof(injection));
	injection.operation = FPOS_GAMEPAD_INJECT_DISCONNECT;
	injection.handle = handle;
	fpos_gamepads_control(injector, FPOS_CONTROL_GAMEPAD_INJECT, &injection, sizeof(injection),
			      FPOS_CONTROL_DATA_IN | FPOS_CONTROL_DATA_OUT);
}

/* Waits up to two seconds for the pad to be sent a message starting
   with prefix (the messages before it are passed over). */
static int await_output(int handle, const uint8_t *prefix, uint32_t length)
{
	Uint64 deadline = SDL_GetTicks() + 2000;
	struct fpos_gamepad_injection injection;
	while (SDL_GetTicks() < deadline) {
		memset(&injection, 0, sizeof(injection));
		injection.operation = FPOS_GAMEPAD_INJECT_READ_OUTPUT;
		injection.handle = handle;
		if (fpos_gamepads_control(injector, FPOS_CONTROL_GAMEPAD_INJECT, &injection, sizeof(injection),
					  FPOS_CONTROL_DATA_IN | FPOS_CONTROL_DATA_OUT) == 0 &&
		    injection.data_length > 0) {
			if (injection.data_length >= length && memcmp(injection.data, prefix, length) == 0)
				return 1;
			continue;
		}
		SDL_Delay(10);
	}
	return 0;
}

/* Pumps SDL's events for up to two seconds; the gamepad added, if one was. */
static SDL_JoystickID await_gamepad(void)
{
	Uint64 deadline = SDL_GetTicks() + 2000;
	SDL_Event event;
	while (SDL_GetTicks() < deadline) {
		while (SDL_PollEvent(&event)) {
			if (event.type == SDL_EVENT_GAMEPAD_ADDED)
				return event.gdevice.which;
		}
		SDL_Delay(10);
	}
	return 0;
}

/* Pumps events until condition holds, up to two seconds. */
#define AWAIT(condition) do { \
		Uint64 until_ = SDL_GetTicks() + 2000; \
		while (!(condition) && SDL_GetTicks() < until_) { SDL_PumpEvents(); SDL_UpdateGamepads(); SDL_Delay(10); } \
	} while (0)

static void print_gamepad(SDL_Gamepad *gamepad)
{
	const char *name = SDL_GetGamepadName(gamepad);
	char *mapping = SDL_GetGamepadMapping(gamepad);
	printf("sdltest: gamepad %s, mapping %s\n", name ? name : "(none)", mapping ? mapping : "(none)");
	SDL_free(mapping);
}

static int run_gamepad(void)
{
	static const uint8_t generic_descriptor[] = {
		0x05, 0x01, 0x09, 0x05, 0xA1, 0x01,
		0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x04,
		0x09, 0x32, 0x09, 0x35, 0x09, 0x30, 0x09, 0x31, 0x81, 0x02,
		0x15, 0x00, 0x25, 0x07, 0x35, 0x00, 0x46, 0x3B, 0x01, 0x65, 0x14,
		0x75, 0x04, 0x95, 0x01, 0x09, 0x39, 0x81, 0x42,
		0x65, 0x00, 0x75, 0x04, 0x95, 0x01, 0x81, 0x01,
		0x05, 0x09, 0x19, 0x01, 0x29, 0x0C, 0x15, 0x00, 0x25, 0x01,
		0x75, 0x01, 0x95, 0x0C, 0x81, 0x02,
		0x75, 0x04, 0x95, 0x01, 0x81, 0x01,
		0xC0 };
	uint8_t report[64];
	SDL_Gamepad *gamepad;
	SDL_JoystickID id;
	int handle;
	float finger_x = 0, finger_y = 0, pressure = 0;
	bool down = false;

	injector = open(FPOS_GAMEPAD_INJECTOR_PATH, O_RDWR | O_CLOEXEC);
	check(injector >= 0, "/dev/gamepadinjector opened (as root)");
	if (injector < 0)
		return finish();
	check(SDL_Init(SDL_INIT_GAMEPAD), "SDL_Init(SDL_INIT_GAMEPAD)");

	/* An Xbox 360 pad */
	handle = inject_connect(FPOS_GAMEPAD_PROTOCOL_XBOX360, 0x045E, 0x028E, 0x0114, NULL, 0);
	id = await_gamepad();
	check(id != 0, "an Xbox 360 pad arrives as a gamepad");
	gamepad = id ? SDL_OpenGamepad(id) : NULL;
	check(gamepad != NULL, "it opens");
	if (gamepad) {
		print_gamepad(gamepad);
		check(SDL_GetGamepadType(gamepad) == SDL_GAMEPAD_TYPE_XBOX360, "its type is Xbox 360");
		memset(report, 0, 20);
		report[1] = 0x14;
		report[3] = 0x10;                       /* A */
		report[5] = 0xFF;                       /* right trigger */
		report[6] = 0xFF; report[7] = 0x7F;     /* left stick right */
		inject_report(handle, report, 20);
		AWAIT(SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_SOUTH));
		check(SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_SOUTH), "A is the south button");
		AWAIT(SDL_GetGamepadAxis(gamepad, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) == 32767);
		check(SDL_GetGamepadAxis(gamepad, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) == 32767, "the right trigger pressed fully");
		check(SDL_GetGamepadAxis(gamepad, SDL_GAMEPAD_AXIS_LEFT_TRIGGER) == 0, "the left trigger at rest");
		check(SDL_GetGamepadAxis(gamepad, SDL_GAMEPAD_AXIS_LEFTX) == 32767, "the left stick to the right");
		report[3] = 0; report[2] = 0x01;        /* d-pad up */
		inject_report(handle, report, 20);
		AWAIT(SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_DPAD_UP));
		check(SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_DPAD_UP) &&
		      !SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_SOUTH), "the d-pad, A released");
		check(SDL_RumbleGamepad(gamepad, 0xFFFF, 0x8000, 1000), "SDL_RumbleGamepad");
		{
			static const uint8_t rumble[] = { 0x00, 0x08, 0x00, 0xFF, 0x80 };
			check(await_output(handle, rumble, sizeof(rumble)), "the rumble reaches the pad");
		}
		check(SDL_SetGamepadPlayerIndex(gamepad, 2), "SDL_SetGamepadPlayerIndex");
		{
			static const uint8_t lights[] = { 0x01, 0x03, 0x08 };
			check(await_output(handle, lights, sizeof(lights)), "the third player's light");
		}
		SDL_CloseGamepad(gamepad);
	}
	inject_disconnect(handle);

	/* A DualSense: the touch pad and the motion sensors */
	handle = inject_connect(FPOS_GAMEPAD_PROTOCOL_DUAL_SENSE, 0x054C, 0x0CE6, 0x0100, NULL, 0);
	id = await_gamepad();
	gamepad = id ? SDL_OpenGamepad(id) : NULL;
	check(gamepad != NULL, "a DualSense arrives and opens");
	if (gamepad) {
		check(SDL_GetGamepadType(gamepad) == SDL_GAMEPAD_TYPE_PS5, "its type is PS5");
		check(SDL_GetNumGamepadTouchpads(gamepad) == 1, "it has a touch pad");
		check(SDL_GamepadHasSensor(gamepad, SDL_SENSOR_GYRO) && SDL_GamepadHasSensor(gamepad, SDL_SENSOR_ACCEL),
		      "it has a gyroscope and an accelerometer");
		check(SDL_SetGamepadLED(gamepad, 0, 0x80, 0xFF), "SDL_SetGamepadLED");
		memset(report, 0, sizeof(report));
		report[0] = 0x01;
		report[1] = report[2] = report[3] = report[4] = 0x80;
		report[8] = 0x28;                       /* cross, d-pad released */
		report[33] = 0x01;                      /* finger 0 down (bit 7 clear) */
		report[34] = 0xC0; report[35] = 0xC3;   /* x 960 (0x3C0), y 540 (0x21C) */
		report[36] = 0x21;
		report[37] = 0x80;                      /* finger 1 up */
		inject_report(handle, report, 64);
		AWAIT(SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_SOUTH));
		check(SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_SOUTH), "cross is the south button");
		AWAIT((SDL_GetGamepadTouchpadFinger(gamepad, 0, 0, &down, &finger_x, &finger_y, &pressure), down));
		check(down && fabsf(finger_x - 0.5f) < 0.02f && fabsf(finger_y - 0.5f) < 0.02f,
		      "a finger in the middle of the touch pad");
		SDL_CloseGamepad(gamepad);
	}
	inject_disconnect(handle);

	/* A HID pad: Linux's entry in SDL's database maps it */
	handle = inject_connect(FPOS_GAMEPAD_PROTOCOL_HID, 0x0079, 0x0011, 0x0110, generic_descriptor,
				sizeof(generic_descriptor));
	id = await_gamepad();
	gamepad = id ? SDL_OpenGamepad(id) : NULL;
	check(gamepad != NULL, "a HID pad known to the database arrives as a gamepad");
	if (gamepad) {
		print_gamepad(gamepad);
		memset(report, 0x80, 4);
		report[4] = 0x08;
		report[5] = 0x04;                       /* button 3: a:b2 */
		report[6] = 0x00;
		inject_report(handle, report, 7);
		AWAIT(SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_SOUTH));
		check(SDL_GetGamepadButton(gamepad, SDL_GAMEPAD_BUTTON_SOUTH), "its button 3 is the south button");
		SDL_CloseGamepad(gamepad);
	}
	inject_disconnect(handle);
	close(injector);
	return finish();
}

int main(int argc, char **argv)
{
	const char *mode = argc > 1 ? argv[1] : "info";

	setvbuf(stdout, NULL, _IOLBF, 0);
	if (strcmp(mode, "info") == 0)
		return run_info();
	if (strcmp(mode, "gl") == 0)
		return run_gl(0);
	if (strcmp(mode, "es") == 0)
		return run_gl(1);
	if (strcmp(mode, "render") == 0)
		return run_render();
	if (strcmp(mode, "vulkan") == 0)
		return run_vulkan();
	if (strcmp(mode, "input") == 0)
		return run_input();
	if (strcmp(mode, "gamepad") == 0)
		return run_gamepad();
	if (strcmp(mode, "play") == 0 && argc > 3)
		return run_play(atof(argv[2]), atof(argv[3]));
	if (strcmp(mode, "capture") == 0 && argc > 3)
		return run_capture(argv[2], atof(argv[3]));
	fprintf(stderr, "usage: sdltest info | gl | es | render | vulkan | input | gamepad | play HZ SECONDS | "
			"capture DEVICE SECONDS\n");
	return 2;
}
