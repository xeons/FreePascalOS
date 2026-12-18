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

/* lwjgltest's shared parts: JNI's types, the checks, LWJGL's libraries. */
#ifndef LWJGLTEST_H
#define LWJGLTEST_H

#include <stdint.h>

/* JNI's types, as jni.h and jni_md.h give them on x86-64 and AArch64.
   Only the first four entries of a JNIEnv's function table are looked at
   by LWJGL's code tested here: reserved3 holds the OpenGL functions. */
typedef int32_t jint;
typedef int64_t jlong;
typedef float jfloat;
typedef void *jclass;
struct JNINativeInterface_ {
	void *reserved0;
	void *reserved1;
	void *reserved2;
	void *reserved3;
	void *functions[256];
};
typedef const struct JNINativeInterface_ *JNIEnv;

typedef uint8_t jboolean;

/* The folder of the LWJGL version's natives tested (-v VERSION). */
extern char lwjgl_directory[128];

void check(int passed, const char *what);
/* dlopen of one of LWJGL's libraries in lwjgl_directory, by its name. */
void *library(const char *name);
/* A JNI function of a loaded library, by its exported name. */
void *jni(void *handle, const char *name);

#define J(pointer) ((jlong)(uintptr_t)(pointer))
#define P(value) ((void *)(uintptr_t)(value))

/* GL calls through liblwjgl_opengl.so in the current context (64x64 at
   least), the functions found by get_function: a clear read back. */
void check_gl_clear(void *opengl, void *(*get_function)(const char *));

/* lwjgltest-343.c: LWJGL 3.4.3's bindings Minecraft 26.3 and later use. */
void test_sdl(void);
void test_shaderc(void);
void test_vma(void);

#endif
