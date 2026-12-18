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
 * glfwtest: GLFW on the display server, as games use it.
 *
 *   glfwtest info       the platform, the displays and their modes, key names
 *   glfwtest triangle   an OpenGL 3.2 core context drawing a triangle, read
 *                       back; swap intervals 1 and 0 timed
 *   glfwtest es         the same with an OpenGL ES 3 context
 *   glfwtest input      a window telling every event on standard output,
 *                       until Escape or its close button:
 *                         D  disabled cursor (pointer lock) on or off
 *                         H  hidden cursor on or off
 *                         C  puts "glfwtest clipboard" on the clipboard
 *                         V  prints the clipboard's text
 *                         F  full screen on the primary display, or back
 *                         I  an icon picture and a cursor picture
 *
 * Every line starts with "glfwtest: "; checks say "ok" or "FAIL", and a
 * mode with checks ends with "glfwtest: all N checks passed" (status 0)
 * or how many failed.
 */
#include <GLFW/glfw3.h>
#include <GL/glcorearb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define GLFW_PLATFORM_FPOS_ID 0x00060006

static int checks_run;
static int checks_failed;

static void check(int condition, const char *what)
{
	checks_run++;
	if (!condition)
		checks_failed++;
	printf("glfwtest: %s %s\n", condition ? "ok  " : "FAIL", what);
	fflush(stdout);
}

static int finish(void)
{
	if (checks_failed == 0)
		printf("glfwtest: all %d checks passed\n", checks_run);
	else
		printf("glfwtest: %d of %d checks failed\n", checks_failed, checks_run);
	return checks_failed == 0 ? 0 : 1;
}

static void report_error(int code, const char *description)
{
	printf("glfwtest: error 0x%x %s\n", code, description);
	fflush(stdout);
}

/* --- info ------------------------------------------------------------ */

static int run_info(void)
{
	static const int keys[] = {GLFW_KEY_A, GLFW_KEY_Q, GLFW_KEY_Y, GLFW_KEY_Z, GLFW_KEY_SEMICOLON,
				   GLFW_KEY_MINUS, GLFW_KEY_KP_5, GLFW_KEY_ENTER};
	GLFWmonitor **monitors;
	int count, i;

	check(glfwGetPlatform() == GLFW_PLATFORM_FPOS_ID, "the platform is FreePascalOS");
	printf("glfwtest: version %s\n", glfwGetVersionString());

	monitors = glfwGetMonitors(&count);
	check(count >= 1, "at least one monitor");
	for (i = 0; i < count; i++) {
		const GLFWvidmode *mode = glfwGetVideoMode(monitors[i]);
		const GLFWvidmode *modes;
		int modeCount, x, y, wx, wy, ww, wh, mmWidth, mmHeight;
		float xscale, yscale;

		glfwGetMonitorPos(monitors[i], &x, &y);
		glfwGetMonitorWorkarea(monitors[i], &wx, &wy, &ww, &wh);
		glfwGetMonitorContentScale(monitors[i], &xscale, &yscale);
		glfwGetMonitorPhysicalSize(monitors[i], &mmWidth, &mmHeight);
		modes = glfwGetVideoModes(monitors[i], &modeCount);
		printf("glfwtest: monitor %d \"%s\" at %d,%d mode %dx%d@%d, %d modes, work area %d,%d %dx%d, scale %.2f, %dx%d mm\n",
		       i, glfwGetMonitorName(monitors[i]), x, y, mode->width, mode->height, mode->refreshRate,
		       modeCount, wx, wy, ww, wh, xscale, mmWidth, mmHeight);
		check(mode->width > 0 && mode->height > 0, "the monitor has a mode");
		check(modes != NULL && modeCount >= 1, "the monitor lists its modes");
		check(ww > 0 && wh > 0 && wh <= mode->height, "the work area fits the monitor");
	}

	for (i = 0; i < (int)(sizeof(keys) / sizeof(keys[0])); i++) {
		const char *name = glfwGetKeyName(keys[i], 0);
		printf("glfwtest: key %d scancode %d name %s\n", keys[i], glfwGetKeyScancode(keys[i]),
		       name ? name : "(none)");
	}
	check(glfwGetKeyScancode(GLFW_KEY_A) == 0x1E, "A is scan code 0x1E");
	check(glfwGetKeyScancode(GLFW_KEY_RIGHT) == 0x14D, "Right is E0 4D");
	return finish();
}

/* --- triangle -------------------------------------------------------- */

static PFNGLCREATESHADERPROC CreateShader;
static PFNGLSHADERSOURCEPROC ShaderSource;
static PFNGLCOMPILESHADERPROC CompileShader;
static PFNGLGETSHADERIVPROC GetShaderiv;
static PFNGLGETSHADERINFOLOGPROC GetShaderInfoLog;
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
static PFNGLCLEARCOLORPROC ClearColor;
static PFNGLCLEARPROC Clear;
static PFNGLVIEWPORTPROC Viewport;
static void (APIENTRYP DrawArrays)(GLenum mode, GLint first, GLsizei count);
static PFNGLREADPIXELSPROC ReadPixels;
static PFNGLGETSTRINGPROC GetString;
static PFNGLGETINTEGERVPROC GetIntegerv;
static PFNGLFINISHPROC Finish;

#define LOAD(name) ((name = (__typeof__(name))glfwGetProcAddress("gl" #name)) != NULL)

static int load_functions(void)
{
	return LOAD(CreateShader) && LOAD(ShaderSource) && LOAD(CompileShader) && LOAD(GetShaderiv) &&
	       LOAD(GetShaderInfoLog) && LOAD(CreateProgram) && LOAD(AttachShader) && LOAD(LinkProgram) &&
	       LOAD(GetProgramiv) && LOAD(UseProgram) && LOAD(BindAttribLocation) && LOAD(GenBuffers) &&
	       LOAD(BindBuffer) && LOAD(BufferData) && LOAD(GenVertexArrays) && LOAD(BindVertexArray) &&
	       LOAD(VertexAttribPointer) && LOAD(EnableVertexAttribArray) && LOAD(ClearColor) && LOAD(Clear) &&
	       LOAD(Viewport) && LOAD(DrawArrays) && LOAD(ReadPixels) && LOAD(GetString) && LOAD(GetIntegerv) &&
	       LOAD(Finish);
}

static GLuint compile(GLenum kind, const char *source)
{
	GLuint shader = CreateShader(kind);
	GLint compiled = 0;
	ShaderSource(shader, 1, &source, NULL);
	CompileShader(shader);
	GetShaderiv(shader, GL_COMPILE_STATUS, &compiled);
	if (!compiled) {
		char log[512];
		GetShaderInfoLog(shader, sizeof(log), NULL, log);
		printf("glfwtest: shader: %s\n", log);
	}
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
		printf("glfwtest:      pixel %d,%d is %d %d %d, expected %d %d %d\n", x, y, rgba[0], rgba[1],
		       rgba[2], r, g, b);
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

/* Milliseconds a frame takes over count frames at a swap interval. */
static double frame_time(GLFWwindow *window, GLuint program, int interval, int count)
{
	int width, height, i;
	double start;

	glfwSwapInterval(interval);
	glfwGetFramebufferSize(window, &width, &height);
	draw(program, width, height);
	glfwSwapBuffers(window);
	start = glfwGetTime();
	for (i = 0; i < count; i++) {
		draw(program, width, height);
		glfwSwapBuffers(window);
		glfwPollEvents();
	}
	return (glfwGetTime() - start) * 1000.0 / count;
}

static int run_triangle(int es)
{
	static const float corners[] = {-0.8f, -0.8f, 0.8f, -0.8f, 0.0f, 0.8f};
	const char *vertex_source = es ? "#version 300 es\n"
					 "in vec2 place;\n"
					 "void main() { gl_Position = vec4(place, 0.0, 1.0); }\n"
				       : "#version 150 core\n"
					 "in vec2 place;\n"
					 "void main() { gl_Position = vec4(place, 0.0, 1.0); }\n";
	const char *fragment_source = es ? "#version 300 es\n"
					   "precision mediump float;\n"
					   "out vec4 colour;\n"
					   "void main() { colour = vec4(1.0, 0.0, 0.0, 1.0); }\n"
					 : "#version 150 core\n"
					   "out vec4 colour;\n"
					   "void main() { colour = vec4(1.0, 0.0, 0.0, 1.0); }\n";
	GLFWwindow *window;
	GLuint program, buffer, array;
	GLint linked = 0, major = 0, minor = 0;
	int width, height, frames;
	double slow, fast;
	float xscale, yscale;

	if (es) {
		glfwWindowHint(GLFW_CLIENT_API, GLFW_OPENGL_ES_API);
		glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR, 3);
		glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 0);
	} else {
		glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR, 3);
		glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 2);
		glfwWindowHint(GLFW_OPENGL_PROFILE, GLFW_OPENGL_CORE_PROFILE);
		glfwWindowHint(GLFW_OPENGL_FORWARD_COMPAT, GLFW_TRUE);
	}
	window = glfwCreateWindow(320, 240, es ? "glfwtest ES" : "glfwtest triangle", NULL, NULL);
	check(window != NULL, es ? "a window with an OpenGL ES 3.0 context" : "a window with an OpenGL 3.2 core context");
	if (!window)
		return finish();
	glfwMakeContextCurrent(window);
	check(load_functions(), "the GL functions load through glfwGetProcAddress");
	printf("glfwtest: GL_VERSION %s\n", (const char *)GetString(GL_VERSION));
	printf("glfwtest: GL_RENDERER %s\n", (const char *)GetString(GL_RENDERER));
	major = glfwGetWindowAttrib(window, GLFW_CONTEXT_VERSION_MAJOR);
	minor = glfwGetWindowAttrib(window, GLFW_CONTEXT_VERSION_MINOR);
	printf("glfwtest: context %d.%d\n", major, minor);
	check(es ? major >= 3 : (major > 3 || (major == 3 && minor >= 2)), "the context's version is at least the one asked");
	if (!es)
		check(glfwGetWindowAttrib(window, GLFW_OPENGL_PROFILE) == GLFW_OPENGL_CORE_PROFILE, "a core profile");

	glfwGetFramebufferSize(window, &width, &height);
	glfwGetWindowContentScale(window, &xscale, &yscale);
	printf("glfwtest: framebuffer %dx%d, scale %.2f\n", width, height, xscale);
	check(width > 0 && height > 0, "the framebuffer has a size");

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
	glfwSwapBuffers(window);

	/* Paced at 60 frames a second with interval 1; not with 0. */
	frames = 30;
	slow = frame_time(window, program, 1, frames);
	fast = frame_time(window, program, 0, frames);
	printf("glfwtest: interval 1: %.1f ms a frame, interval 0: %.1f ms a frame\n", slow, fast);
	check(slow >= 15.0, "swap interval 1 waits for the next sixtieth of a second");
	check(fast < slow, "swap interval 0 does not wait");

	glfwSetWindowSize(window, 400, 300);
	glfwPollEvents();
	glfwGetFramebufferSize(window, &width, &height);
	check(width == 400 && height == 300, "glfwSetWindowSize gives the framebuffer that size");
	draw(program, width, height);
	Finish();
	check(pixel_is(width / 2, height / 2, 255, 0, 0), "drawn at the new size");
	glfwSwapBuffers(window);

	glfwDestroyWindow(window);
	return finish();
}

/* --- input ----------------------------------------------------------- */

static GLFWcursor *picture_cursor;

static void report_place(GLFWwindow *window)
{
	int x, y, width, height;
	glfwGetWindowPos(window, &x, &y);
	glfwGetWindowSize(window, &width, &height);
	printf("glfwtest: place %d %d %d %d\n", x, y, width, height);
	fflush(stdout);
}

static void toggle_full_screen(GLFWwindow *window)
{
	static int windowed_x, windowed_y, windowed_width, windowed_height;

	if (glfwGetWindowMonitor(window)) {
		glfwSetWindowMonitor(window, NULL, windowed_x, windowed_y, windowed_width, windowed_height, 0);
		printf("glfwtest: windowed\n");
	} else {
		GLFWmonitor *monitor = glfwGetPrimaryMonitor();
		const GLFWvidmode *mode = glfwGetVideoMode(monitor);
		glfwGetWindowPos(window, &windowed_x, &windowed_y);
		glfwGetWindowSize(window, &windowed_width, &windowed_height);
		glfwSetWindowMonitor(window, monitor, 0, 0, mode->width, mode->height, mode->refreshRate);
		printf("glfwtest: full screen %dx%d\n", mode->width, mode->height);
	}
	fflush(stdout);
}

static void set_pictures(GLFWwindow *window)
{
	static unsigned char icon_pixels[32 * 32 * 4];
	static unsigned char cursor_pixels[16 * 16 * 4];
	GLFWimage icon = {32, 32, icon_pixels};
	GLFWimage cursor = {16, 16, cursor_pixels};
	int i;

	for (i = 0; i < 32 * 32; i++) {
		icon_pixels[i * 4 + 0] = 0;
		icon_pixels[i * 4 + 1] = 160;
		icon_pixels[i * 4 + 2] = 0;
		icon_pixels[i * 4 + 3] = 255;
	}
	for (i = 0; i < 16 * 16; i++) {
		cursor_pixels[i * 4 + 0] = 255;
		cursor_pixels[i * 4 + 1] = 255;
		cursor_pixels[i * 4 + 2] = 0;
		cursor_pixels[i * 4 + 3] = 255;
	}
	glfwSetWindowIcon(window, 1, &icon);
	if (picture_cursor)
		glfwDestroyCursor(picture_cursor);
	picture_cursor = glfwCreateCursor(&cursor, 8, 8);
	glfwSetCursor(window, picture_cursor);
	printf("glfwtest: pictures %s\n", picture_cursor ? "set" : "refused");
	fflush(stdout);
}

static void on_key(GLFWwindow *window, int key, int scancode, int action, int mods)
{
	static const char *actions[] = {"release", "press", "repeat"};
	const char *name = glfwGetKeyName(key, scancode);

	printf("glfwtest: key %d scancode 0x%x %s mods 0x%x name %s\n", key, scancode, actions[action], mods,
	       name ? name : "-");
	fflush(stdout);
	if (action != GLFW_PRESS)
		return;
	switch (key) {
	case GLFW_KEY_ESCAPE:
		glfwSetWindowShouldClose(window, GLFW_TRUE);
		break;
	case GLFW_KEY_D:
		glfwSetInputMode(window, GLFW_CURSOR,
				 glfwGetInputMode(window, GLFW_CURSOR) == GLFW_CURSOR_DISABLED ? GLFW_CURSOR_NORMAL
											: GLFW_CURSOR_DISABLED);
		if (glfwRawMouseMotionSupported())
			glfwSetInputMode(window, GLFW_RAW_MOUSE_MOTION, GLFW_TRUE);
		printf("glfwtest: cursor %s\n",
		       glfwGetInputMode(window, GLFW_CURSOR) == GLFW_CURSOR_DISABLED ? "disabled" : "normal");
		break;
	case GLFW_KEY_H:
		glfwSetInputMode(window, GLFW_CURSOR,
				 glfwGetInputMode(window, GLFW_CURSOR) == GLFW_CURSOR_HIDDEN ? GLFW_CURSOR_NORMAL
											: GLFW_CURSOR_HIDDEN);
		printf("glfwtest: cursor %s\n",
		       glfwGetInputMode(window, GLFW_CURSOR) == GLFW_CURSOR_HIDDEN ? "hidden" : "normal");
		break;
	case GLFW_KEY_C:
		glfwSetClipboardString(window, "glfwtest clipboard");
		printf("glfwtest: clipboard set\n");
		break;
	case GLFW_KEY_V: {
		const char *text = glfwGetClipboardString(window);
		printf("glfwtest: clipboard \"%s\"\n", text ? text : "(none)");
		break;
	}
	case GLFW_KEY_F:
		toggle_full_screen(window);
		break;
	case GLFW_KEY_I:
		set_pictures(window);
		break;
	}
	fflush(stdout);
}

static void on_character(GLFWwindow *window, unsigned int codepoint)
{
	printf("glfwtest: char U+%04X\n", codepoint);
	fflush(stdout);
}

static void on_button(GLFWwindow *window, int button, int action, int mods)
{
	double x, y;
	glfwGetCursorPos(window, &x, &y);
	printf("glfwtest: button %d %s mods 0x%x at %.0f %.0f\n", button, action == GLFW_PRESS ? "press" : "release",
	       mods, x, y);
	fflush(stdout);
}

static void on_cursor(GLFWwindow *window, double x, double y)
{
	printf("glfwtest: cursor %.0f %.0f\n", x, y);
	fflush(stdout);
}

static void on_scroll(GLFWwindow *window, double x, double y)
{
	printf("glfwtest: scroll %.0f %.0f\n", x, y);
	fflush(stdout);
}

static void on_enter(GLFWwindow *window, int entered)
{
	printf("glfwtest: %s\n", entered ? "enter" : "leave");
	fflush(stdout);
}

static void on_focus(GLFWwindow *window, int focused)
{
	printf("glfwtest: focus %d\n", focused);
	fflush(stdout);
}

static void on_size(GLFWwindow *window, int width, int height)
{
	printf("glfwtest: size %d %d\n", width, height);
	fflush(stdout);
}

static void on_framebuffer(GLFWwindow *window, int width, int height)
{
	printf("glfwtest: framebuffer %d %d\n", width, height);
	fflush(stdout);
}

static void on_iconify(GLFWwindow *window, int iconified)
{
	printf("glfwtest: iconified %d\n", iconified);
	fflush(stdout);
}

static void on_maximize(GLFWwindow *window, int maximized)
{
	printf("glfwtest: maximized %d\n", maximized);
	fflush(stdout);
}

static void on_position(GLFWwindow *window, int x, int y)
{
	printf("glfwtest: position %d %d\n", x, y);
	fflush(stdout);
}

static void on_drop(GLFWwindow *window, int count, const char **paths)
{
	int i;
	for (i = 0; i < count; i++)
		printf("glfwtest: drop %s\n", paths[i]);
	fflush(stdout);
}

static int run_input(void)
{
	GLFWwindow *window;
	GLFWcursor *hand;

	glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR, 2);
	glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 1);
	window = glfwCreateWindow(480, 320, "glfwtest input", NULL, NULL);
	if (!window) {
		printf("glfwtest: FAIL no window\n");
		return 1;
	}
	glfwMakeContextCurrent(window);
	ClearColor = (PFNGLCLEARCOLORPROC)glfwGetProcAddress("glClearColor");
	Clear = (PFNGLCLEARPROC)glfwGetProcAddress("glClear");
	Viewport = (PFNGLVIEWPORTPROC)glfwGetProcAddress("glViewport");
	glfwSetKeyCallback(window, on_key);
	glfwSetCharCallback(window, on_character);
	glfwSetMouseButtonCallback(window, on_button);
	glfwSetCursorPosCallback(window, on_cursor);
	glfwSetScrollCallback(window, on_scroll);
	glfwSetCursorEnterCallback(window, on_enter);
	glfwSetWindowFocusCallback(window, on_focus);
	glfwSetWindowSizeCallback(window, on_size);
	glfwSetFramebufferSizeCallback(window, on_framebuffer);
	glfwSetWindowIconifyCallback(window, on_iconify);
	glfwSetWindowMaximizeCallback(window, on_maximize);
	glfwSetWindowPosCallback(window, on_position);
	glfwSetDropCallback(window, on_drop);
	hand = glfwCreateStandardCursor(GLFW_POINTING_HAND_CURSOR);
	glfwSetCursor(window, hand);
	glfwSwapInterval(1);
	printf("glfwtest: shown\n");
	report_place(window);

	while (!glfwWindowShouldClose(window)) {
		int width, height;
		glfwWaitEventsTimeout(0.1);
		glfwGetFramebufferSize(window, &width, &height);
		Viewport(0, 0, width, height);
		ClearColor(0.1f, 0.5f, glfwGetInputMode(window, GLFW_CURSOR) == GLFW_CURSOR_DISABLED ? 0.1f : 0.8f, 1.0f);
		Clear(GL_COLOR_BUFFER_BIT);
		glfwSwapBuffers(window);
	}
	printf("glfwtest: closing\n");
	glfwDestroyCursor(hand);
	glfwDestroyWindow(window);
	return 0;
}

int main(int argc, char **argv)
{
	const char *mode = argc > 1 ? argv[1] : "info";
	int status;

	glfwSetErrorCallback(report_error);
	if (!glfwInit()) {
		printf("glfwtest: FAIL glfwInit\n");
		return 1;
	}
	if (strcmp(mode, "info") == 0)
		status = run_info();
	else if (strcmp(mode, "triangle") == 0)
		status = run_triangle(0);
	else if (strcmp(mode, "es") == 0)
		status = run_triangle(1);
	else if (strcmp(mode, "input") == 0)
		status = run_input();
	else {
		fprintf(stderr, "usage: glfwtest info|triangle|es|input\n");
		status = 2;
	}
	glfwTerminate();
	if (strcmp(mode, "input") == 0)
		printf("glfwtest: ended %d\n", status);
	return status;
}
