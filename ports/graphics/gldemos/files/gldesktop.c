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
 * gldesktop: desktop OpenGL linked the usual way, against libGL.so.1
 * (built as gldesktop-libgl) or libOpenGL.so.0 (gldesktop-libopengl),
 * with the context from EGL's surfaceless platform. It calls GL
 * functions by their names, as programs and libretro cores do: the
 * fixed-function pipeline (glBegin/glEnd, matrices), vertex arrays,
 * a framebuffer object with a texture, and a GLSL program; reads the
 * pixels back and checks them. Ends with "gldesktop: all N checks
 * passed" (status 0) or the number failed.
 */
#define GL_GLEXT_PROTOTYPES 1
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/gl.h>
#include <GL/glext.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SURFACE_SIDE 64

static int checks_run;
static int checks_failed;

static void check(int condition, const char *what)
{
	checks_run++;
	if (!condition)
		checks_failed++;
	printf("gldesktop: %s %s\n", condition ? "ok  " : "FAIL", what);
}

static int near(int value, int expected)
{
	return abs(value - expected) <= 2;
}

static int pixel_is(int x, int y, int r, int g, int b)
{
	unsigned char rgba[4] = {0, 0, 0, 0};
	glReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
	if (!(near(rgba[0], r) && near(rgba[1], g) && near(rgba[2], b)))
		printf("gldesktop:      pixel %d,%d is %d %d %d, expected %d %d %d\n",
		       x, y, rgba[0], rgba[1], rgba[2], r, g, b);
	return near(rgba[0], r) && near(rgba[1], g) && near(rgba[2], b);
}

static EGLDisplay open_display(void)
{
	PFNEGLGETPLATFORMDISPLAYEXTPROC get_platform_display =
		(PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
	if (get_platform_display == NULL)
		return EGL_NO_DISPLAY;
	return get_platform_display(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
}

static EGLContext make_context(EGLDisplay display, EGLSurface *surface)
{
	const EGLint config_attributes[] = {
		EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
		EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
		EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
		EGL_NONE,
	};
	const EGLint surface_attributes[] = {EGL_WIDTH, SURFACE_SIDE, EGL_HEIGHT, SURFACE_SIDE, EGL_NONE};
	EGLConfig config = NULL;
	EGLint count = 0;
	EGLContext context;

	if (!eglBindAPI(EGL_OPENGL_API))
		return EGL_NO_CONTEXT;
	if (!eglChooseConfig(display, config_attributes, &config, 1, &count) || count == 0)
		return EGL_NO_CONTEXT;
	*surface = eglCreatePbufferSurface(display, config, surface_attributes);
	context = eglCreateContext(display, config, EGL_NO_CONTEXT, NULL);
	if (context == EGL_NO_CONTEXT || !eglMakeCurrent(display, *surface, *surface, context))
		return EGL_NO_CONTEXT;
	return context;
}

/* glBegin/glEnd with an orthographic projection: a green quad over the
   left half of a blue background. */
static void test_fixed_function(void)
{
	glViewport(0, 0, SURFACE_SIDE, SURFACE_SIDE);
	glClearColor(0.0f, 0.0f, 1.0f, 1.0f);
	glClear(GL_COLOR_BUFFER_BIT);
	glMatrixMode(GL_PROJECTION);
	glLoadIdentity();
	glOrtho(0.0, SURFACE_SIDE, 0.0, SURFACE_SIDE, -1.0, 1.0);
	glMatrixMode(GL_MODELVIEW);
	glLoadIdentity();
	glColor3f(0.0f, 1.0f, 0.0f);
	glBegin(GL_QUADS);
	glVertex2f(0.0f, 0.0f);
	glVertex2f(SURFACE_SIDE / 2, 0.0f);
	glVertex2f(SURFACE_SIDE / 2, SURFACE_SIDE);
	glVertex2f(0.0f, SURFACE_SIDE);
	glEnd();
	glFinish();
	check(glGetError() == GL_NO_ERROR, "glBegin/glEnd draw without an error");
	check(pixel_is(8, 32, 0, 255, 0), "the quad is green");
	check(pixel_is(56, 32, 0, 0, 255), "the background is blue");
}

/* Client-side vertex arrays and glDrawArrays: a red triangle strip over
   the top half. */
static void test_vertex_arrays(void)
{
	static const GLfloat corners[] = {
		0.0f, SURFACE_SIDE / 2, SURFACE_SIDE, SURFACE_SIDE / 2,
		0.0f, SURFACE_SIDE, SURFACE_SIDE, SURFACE_SIDE,
	};
	glColor3f(1.0f, 0.0f, 0.0f);
	glEnableClientState(GL_VERTEX_ARRAY);
	glVertexPointer(2, GL_FLOAT, 0, corners);
	glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
	glDisableClientState(GL_VERTEX_ARRAY);
	glFinish();
	check(pixel_is(56, 56, 255, 0, 0), "glDrawArrays drew the red strip");
	check(pixel_is(56, 8, 0, 0, 255), "below it is still blue");
}

/* A framebuffer object with a texture, cleared and drawn with a GLSL
   program, then read back; the frame the libretro cores draw into. */
static void test_framebuffer_and_shaders(void)
{
	static const char *vertex_source =
		"#version 120\n"
		"attribute vec2 position;\n"
		"void main() { gl_Position = vec4(position, 0.0, 1.0); }\n";
	static const char *fragment_source =
		"#version 120\n"
		"uniform vec4 color;\n"
		"void main() { gl_FragColor = color; }\n";
	static const GLfloat triangle[] = {-1.0f, -1.0f, 3.0f, -1.0f, -1.0f, 3.0f};
	GLuint texture, framebuffer, vertex_shader, fragment_shader, program;
	GLint compiled = 0, linked = 0;
	GLint position;

	glGenTextures(1, &texture);
	glBindTexture(GL_TEXTURE_2D, texture);
	glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 32, 32, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
	glGenFramebuffers(1, &framebuffer);
	glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
	glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
	check(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE,
	      "a framebuffer object on a texture is complete");
	glViewport(0, 0, 32, 32);

	vertex_shader = glCreateShader(GL_VERTEX_SHADER);
	glShaderSource(vertex_shader, 1, &vertex_source, NULL);
	glCompileShader(vertex_shader);
	glGetShaderiv(vertex_shader, GL_COMPILE_STATUS, &compiled);
	check(compiled, "a GLSL 1.20 vertex shader compiles");
	fragment_shader = glCreateShader(GL_FRAGMENT_SHADER);
	glShaderSource(fragment_shader, 1, &fragment_source, NULL);
	glCompileShader(fragment_shader);
	glGetShaderiv(fragment_shader, GL_COMPILE_STATUS, &compiled);
	check(compiled, "a GLSL 1.20 fragment shader compiles");
	program = glCreateProgram();
	glAttachShader(program, vertex_shader);
	glAttachShader(program, fragment_shader);
	glLinkProgram(program);
	glGetProgramiv(program, GL_LINK_STATUS, &linked);
	check(linked, "the program links");

	glUseProgram(program);
	glUniform4f(glGetUniformLocation(program, "color"), 1.0f, 1.0f, 0.0f, 1.0f);
	position = glGetAttribLocation(program, "position");
	glEnableVertexAttribArray(position);
	glVertexAttribPointer(position, 2, GL_FLOAT, GL_FALSE, 0, triangle);
	glDrawArrays(GL_TRIANGLES, 0, 3);
	glDisableVertexAttribArray(position);
	glFinish();
	check(pixel_is(16, 16, 255, 255, 0), "the shader drew yellow into the texture");

	glUseProgram(0);
	glBindFramebuffer(GL_FRAMEBUFFER, 0);
	glDeleteFramebuffers(1, &framebuffer);
	glDeleteTextures(1, &texture);
	glDeleteProgram(program);
	glDeleteShader(vertex_shader);
	glDeleteShader(fragment_shader);
	check(glGetError() == GL_NO_ERROR, "no GL error at the end");
}

int main(void)
{
	EGLDisplay display = open_display();
	EGLSurface surface = EGL_NO_SURFACE;
	EGLContext context;
	const char *version;

	check(display != EGL_NO_DISPLAY && eglInitialize(display, NULL, NULL), "a surfaceless EGL display");
	if (display == EGL_NO_DISPLAY)
		return 1;
	context = make_context(display, &surface);
	check(context != EGL_NO_CONTEXT, "a desktop OpenGL context on a pbuffer made current");
	if (context == EGL_NO_CONTEXT)
		return 1;
	version = (const char *)glGetString(GL_VERSION);
	check(version != NULL, "glGetString, called by name, answers");
	printf("gldesktop:      GL_VERSION %s, GL_RENDERER %s\n", version ? version : "(none)",
	       (const char *)glGetString(GL_RENDERER));

	test_fixed_function();
	test_vertex_arrays();
	test_framebuffer_and_shaders();

	eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
	eglDestroyContext(display, context);
	eglDestroySurface(display, surface);
	eglTerminate(display);
	if (checks_failed == 0) {
		printf("gldesktop: all %d checks passed\n", checks_run);
		return 0;
	}
	printf("gldesktop: %d of %d checks failed\n", checks_failed, checks_run);
	return 1;
}
