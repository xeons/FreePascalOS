/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This file is part of the lwjgl2 port and is distributed under LWJGL's
 * own licence (BSD-3-Clause), as the library it is built into:
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are
 * met:
 *
 * * Redistributions of source code must retain the above copyright
 *   notice, this list of conditions and the following disclaimer.
 *
 * * Redistributions in binary form must reproduce the above copyright
 *   notice, this list of conditions and the following disclaimer in the
 *   documentation and/or other materials provided with the distribution.
 *
 * * Neither the name of the copyright holder nor the names of its
 *   contributors may be used to endorse or promote products derived from
 *   this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
 * A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
 * HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
 * SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
 * LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

/*
 * The display server for LWJGL 2's FreePascalOS platform
 * (org.lwjgl.opengl.FreePascalOSWindowing): the connection, windows,
 * the pointer and the display's modes, over <freepascalos/windowing.h>.
 * Events go to Java as their fields (EVENT_FIELDS ints), which
 * FreePascalOSDisplay turns into LWJGL's.
 */

#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include <freepascalos/windowing.h>
#include "common_tools.h"

/* The fields of an event, in the order FreePascalOSWindowing reads them. */
enum {
	FIELD_KIND, FIELD_WINDOW, FIELD_LEFT, FIELD_TOP, FIELD_WIDTH, FIELD_HEIGHT, FIELD_SURFACE_WIDTH,
	FIELD_SURFACE_HEIGHT, FIELD_CODE, FIELD_VALUE, FIELD_CHARACTER, FIELD_MODIFIERS, FIELD_FLAGS, EVENT_FIELDS
};

static struct fpos_display *display_of(jlong pointer) {
	return (struct fpos_display *)(intptr_t)pointer;
}

static struct fpos_window *window_of(jlong pointer) {
	return (struct fpos_window *)(intptr_t)pointer;
}

/* A Java string as a title the server takes (cut at a character). */
static void title_from(JNIEnv *env, jstring title, char *text) {
	const char *chars;
	size_t length;
	text[0] = 0;
	if (title == NULL)
		return;
	chars = (*env)->GetStringUTFChars(env, title, NULL);
	if (chars == NULL)
		return;
	length = strlen(chars);
	if (length > FPOS_WINDOW_TITLE_CAPACITY - 1) {
		length = FPOS_WINDOW_TITLE_CAPACITY - 1;
		while (length > 0 && ((unsigned char)chars[length] & 0xC0) == 0x80)
			length--;
	}
	memcpy(text, chars, length);
	text[length] = 0;
	(*env)->ReleaseStringUTFChars(env, title, chars);
}

JNIEXPORT jlong JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nConnect(JNIEnv *env, jclass clazz) {
	struct fpos_display *display = calloc(1, sizeof(*display));
	if (display == NULL)
		return 0;
	if (fpos_display_connect(display) != 0) {
		free(display);
		return 0;
	}
	return (jlong)(intptr_t)display;
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nDisconnect(JNIEnv *env, jclass clazz,
									      jlong display) {
	if (display == 0)
		return;
	fpos_display_disconnect(display_of(display));
	free(display_of(display));
}

/* The first display: width, height, scale (percent), dpi. */
JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nDescribeScreen(JNIEnv *env, jclass clazz,
										  jlong display, jobject result) {
	jint *values = (*env)->GetDirectBufferAddress(env, result);
	struct fpos_display *connection = display_of(display);
	values[0] = connection->screen_width;
	values[1] = connection->screen_height;
	values[2] = (jint)(connection->scale ? connection->scale : 100);
	values[3] = (jint)connection->dpi;
}

JNIEXPORT jboolean JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nIsBroken(JNIEnv *env, jclass clazz,
										jlong display) {
	return display_of(display)->broken != 0;
}

JNIEXPORT jlong JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nCreateWindow(JNIEnv *env, jclass clazz,
										 jlong display, jint left, jint top,
										 jint width, jint height,
										 jstring title, jint flags) {
	char text[FPOS_WINDOW_TITLE_CAPACITY];
	struct fpos_window *window = calloc(1, sizeof(*window));
	if (window == NULL)
		return 0;
	title_from(env, title, text);
	if (fpos_window_create(display_of(display), left, top, width, height, text, (uint32_t)flags, window) < 0) {
		free(window);
		return 0;
	}
	return (jlong)(intptr_t)window;
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nDestroyWindow(JNIEnv *env, jclass clazz,
										 jlong window) {
	if (window == 0)
		return;
	fpos_window_destroy(window_of(window));
	free(window_of(window));
}

JNIEXPORT jint JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nWindowNumber(JNIEnv *env, jclass clazz,
										jlong window) {
	return (jint)window_of(window)->number;
}

JNIEXPORT jint JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nWindowScale(JNIEnv *env, jclass clazz,
									       jlong window) {
	return (jint)(window_of(window)->scale ? window_of(window)->scale : 100);
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nSetWindowScale(JNIEnv *env, jclass clazz,
										  jlong window, jint scale) {
	window_of(window)->scale = (uint32_t)scale;
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nShowWindow(JNIEnv *env, jclass clazz,
									      jlong window, jboolean visible) {
	fpos_window_show(window_of(window), visible ? 1 : 0);
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nSetTitle(JNIEnv *env, jclass clazz,
									    jlong window, jstring title) {
	char text[FPOS_WINDOW_TITLE_CAPACITY];
	title_from(env, title, text);
	fpos_window_set_title(window_of(window), text);
}

JNIEXPORT jboolean JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nSetSurface(JNIEnv *env, jclass clazz,
										  jlong window, jint width,
										  jint height) {
	struct fpos_window *native = window_of(window);
	if (width < 1)
		width = 1;
	if (height < 1)
		height = 1;
	if (width == native->width && height == native->height)
		return JNI_TRUE;
	return fpos_window_set_surface(native, width, height) >= 0;
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nMoveWindow(JNIEnv *env, jclass clazz,
									      jlong window, jint left, jint top) {
	fpos_window_move(window_of(window), left, top);
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nManageWindow(JNIEnv *env, jclass clazz,
										jlong window, jint code) {
	fpos_window_manage(window_of(window), (uint32_t)code);
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nActivateWindow(JNIEnv *env, jclass clazz,
										  jlong window) {
	fpos_window_activate(window_of(window));
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nSetPointerLock(JNIEnv *env, jclass clazz,
										  jlong window, jboolean locked) {
	fpos_window_set_pointer_lock(window_of(window), locked ? 1 : 0);
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nSetPointerShape(JNIEnv *env, jclass clazz,
										   jlong window, jint shape) {
	fpos_window_set_pointer_shape(window_of(window), (uint32_t)shape);
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nSetPointerPosition(JNIEnv *env, jclass clazz,
										      jlong display, jint left,
										      jint top) {
	fpos_display_set_pointer_position(display_of(display), left, top);
}

/* A picture of width x height ARGB ints (top line first) as a pointer
   shape: its number, or 0. */
JNIEXPORT jint JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nCreatePointerPicture(
	JNIEnv *env, jclass clazz, jlong display, jint hotspot_x, jint hotspot_y, jint width, jint height,
	jobject pixels, jint position) {
	const uint32_t *picture = (const uint32_t *)(*env)->GetDirectBufferAddress(env, pixels);
	if (picture == NULL)
		return 0;
	return (jint)fpos_display_create_pointer_picture(display_of(display), hotspot_x, hotspot_y, width, height,
							 picture + position);
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nDestroyPointerPicture(JNIEnv *env,
											 jclass clazz,
											 jlong display,
											 jint shape) {
	fpos_display_destroy_pointer_picture(display_of(display), (uint32_t)shape);
}

/* One icon picture of width x height ARGB ints. */
JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nSetIcon(JNIEnv *env, jclass clazz,
									   jlong window, jint width, jint height,
									   jobject pixels) {
	const uint32_t *picture = (const uint32_t *)(*env)->GetDirectBufferAddress(env, pixels);
	const uint32_t *pictures[1];
	int32_t widths[1];
	int32_t heights[1];
	if (picture == NULL)
		return;
	pictures[0] = picture;
	widths[0] = width;
	heights[0] = height;
	fpos_window_set_icon_pictures(window_of(window), 1, pictures, widths, heights);
}

/* The next event without waiting: its fields in result, JNI_TRUE; or
   JNI_FALSE when there is none. Handles events carry are let go. */
JNIEXPORT jboolean JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nNextEvent(JNIEnv *env, jclass clazz,
										 jlong display, jobject result) {
	struct fpos_window_message message;
	jint *fields = (*env)->GetDirectBufferAddress(env, result);
	if (!fpos_display_next_event(display_of(display), &message))
		return JNI_FALSE;
	fields[FIELD_KIND] = (jint)message.kind;
	fields[FIELD_WINDOW] = (jint)message.window;
	fields[FIELD_LEFT] = message.left;
	fields[FIELD_TOP] = message.top;
	fields[FIELD_WIDTH] = message.width;
	fields[FIELD_HEIGHT] = message.height;
	fields[FIELD_SURFACE_WIDTH] = message.surface_width;
	fields[FIELD_SURFACE_HEIGHT] = message.surface_height;
	fields[FIELD_CODE] = (jint)message.code;
	fields[FIELD_VALUE] = message.value;
	fields[FIELD_CHARACTER] = (jint)message.character;
	fields[FIELD_MODIFIERS] = (jint)message.modifiers;
	fields[FIELD_FLAGS] = (jint)message.flags;
	fpos_message_release(&message);
	return JNI_TRUE;
}

/* Waits up to timeout milliseconds for something from the server. */
JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nWait(JNIEnv *env, jclass clazz, jlong display,
									jint timeout) {
	fpos_display_wait(display_of(display), timeout);
}

/* The first display's mode numbered index: width, height, current
   (1 or 0) in result; JNI_FALSE past the last. */
JNIEXPORT jboolean JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nDescribeMode(JNIEnv *env, jclass clazz,
										    jlong display, jint index,
										    jobject result) {
	jint *values = (*env)->GetDirectBufferAddress(env, result);
	int32_t width, height;
	int current = 0;
	if (!fpos_display_describe_mode(display_of(display), 0, (uint32_t)index, &width, &height, &current))
		return JNI_FALSE;
	values[0] = width;
	values[1] = height;
	values[2] = current;
	return JNI_TRUE;
}

/* Gives the first display a mode of its list; the display's size after
   it in result. */
JNIEXPORT jboolean JNICALL Java_org_lwjgl_opengl_FreePascalOSWindowing_nSetMode(JNIEnv *env, jclass clazz,
									       jlong display, jint width,
									       jint height, jobject result) {
	jint *values = (*env)->GetDirectBufferAddress(env, result);
	struct fpos_screen_description description;
	if (!fpos_display_set_mode(display_of(display), 0, width, height, &description))
		return JNI_FALSE;
	values[0] = description.width;
	values[1] = description.height;
	return JNI_TRUE;
}
