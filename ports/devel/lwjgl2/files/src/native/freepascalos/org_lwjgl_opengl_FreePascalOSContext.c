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
 * OpenGL for LWJGL 2's FreePascalOS platform: Mesa's EGL on display
 * server windows (the native window is the struct fpos_window), loaded
 * with dlopen as LWJGL loads its OpenGL library (GLContext's
 * nLoadOpenGLLibrary: extgl_Open). GL functions come from libGL.so.1
 * (every function Mesa has) or eglGetProcAddress.
 *
 * A peer (FreePascalOSPeerInfo's handle) holds the EGL display and the
 * chosen config, and the window's surface once there is a window; a
 * context handle holds the EGL context. LWJGL's ContextAttribs give the
 * WGL/GLX ARB attributes, turned into EGL's here.
 */

#include <jni.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include <freepascalos/windowing.h>
#include "common_tools.h"
#include "extgl.h"

/* EGL's types and the names used, as <EGL/egl.h> has them. */
typedef void *EGLDisplay;
typedef void *EGLConfig;
typedef void *EGLSurface;
typedef void *EGLContext;
typedef int32_t EGLint;
typedef unsigned int EGLBoolean;
typedef unsigned int EGLenum;

#define EGL_FALSE 0
#define EGL_NONE 0x3038
#define EGL_ALPHA_SIZE 0x3021
#define EGL_BLUE_SIZE 0x3022
#define EGL_GREEN_SIZE 0x3023
#define EGL_RED_SIZE 0x3024
#define EGL_DEPTH_SIZE 0x3025
#define EGL_STENCIL_SIZE 0x3026
#define EGL_SAMPLES 0x3031
#define EGL_SAMPLE_BUFFERS 0x3032
#define EGL_SURFACE_TYPE 0x3033
#define EGL_WINDOW_BIT 0x0004
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_OPENGL_BIT 0x0008
#define EGL_OPENGL_API 0x30A2
#define EGL_CONTEXT_MAJOR_VERSION 0x3098
#define EGL_CONTEXT_MINOR_VERSION 0x30FB
#define EGL_CONTEXT_OPENGL_PROFILE_MASK 0x30FD
#define EGL_CONTEXT_FLAGS_KHR 0x30FC
#define EGL_NO_CONTEXT ((EGLContext)0)
#define EGL_NO_SURFACE ((EGLSurface)0)

/* The WGL/GLX ARB attributes ContextAttribs.getAttribList gives. */
#define ARB_CONTEXT_MAJOR_VERSION 0x2091
#define ARB_CONTEXT_MINOR_VERSION 0x2092
#define ARB_CONTEXT_FLAGS 0x2094
#define ARB_CONTEXT_PROFILE_MASK 0x9126

static void *egl_library;
static void *gl_library;

static EGLDisplay (*egl_get_display)(void *native);
static EGLBoolean (*egl_initialize)(EGLDisplay, EGLint *, EGLint *);
static EGLBoolean (*egl_choose_config)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *);
static EGLBoolean (*egl_bind_api)(EGLenum);
static EGLSurface (*egl_create_window_surface)(EGLDisplay, EGLConfig, void *, const EGLint *);
static EGLContext (*egl_create_context)(EGLDisplay, EGLConfig, EGLContext, const EGLint *);
static EGLBoolean (*egl_make_current)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);
static EGLBoolean (*egl_swap_buffers)(EGLDisplay, EGLSurface);
static EGLBoolean (*egl_swap_interval)(EGLDisplay, EGLint);
static EGLBoolean (*egl_destroy_surface)(EGLDisplay, EGLSurface);
static EGLBoolean (*egl_destroy_context)(EGLDisplay, EGLContext);
static EGLContext (*egl_get_current_context)(void);
static EGLint (*egl_get_error)(void);
static void *(*egl_get_proc_address)(const char *);

struct egl_peer_handle {
	EGLDisplay display;
	EGLConfig config;
	EGLSurface surface;
	struct fpos_window *window;
};

struct egl_context_handle {
	EGLContext context;
};

static int load_egl(JNIEnv *env) {
	if (egl_library != NULL)
		return 1;
	egl_library = dlopen("libEGL.so.1", RTLD_LAZY | RTLD_GLOBAL);
	if (egl_library == NULL) {
		throwException(env, "Could not load libEGL.so.1 (Mesa)");
		return 0;
	}
#define LOAD(variable, name)                                         \
	*(void **)(&variable) = dlsym(egl_library, name);             \
	if (variable == NULL) {                                        \
		throwFormattedException(env, "libEGL.so.1 has no %s", name); \
		dlclose(egl_library);                                      \
		egl_library = NULL;                                        \
		return 0;                                                  \
	}
	LOAD(egl_get_display, "eglGetDisplay");
	LOAD(egl_initialize, "eglInitialize");
	LOAD(egl_choose_config, "eglChooseConfig");
	LOAD(egl_bind_api, "eglBindAPI");
	LOAD(egl_create_window_surface, "eglCreateWindowSurface");
	LOAD(egl_create_context, "eglCreateContext");
	LOAD(egl_make_current, "eglMakeCurrent");
	LOAD(egl_swap_buffers, "eglSwapBuffers");
	LOAD(egl_swap_interval, "eglSwapInterval");
	LOAD(egl_destroy_surface, "eglDestroySurface");
	LOAD(egl_destroy_context, "eglDestroyContext");
	LOAD(egl_get_current_context, "eglGetCurrentContext");
	LOAD(egl_get_error, "eglGetError");
	LOAD(egl_get_proc_address, "eglGetProcAddress");
#undef LOAD
	return 1;
}

/* GLContext.nLoadOpenGLLibrary. */
bool extgl_Open(JNIEnv *env) {
	if (!load_egl(env))
		return false;
	if (gl_library == NULL)
		gl_library = dlopen("libGL.so.1", RTLD_LAZY | RTLD_GLOBAL);
	return true;
}

void extgl_Close(void) {
	/* Kept loaded: contexts of Mesa's may still be alive in other
	   threads, and loading it again costs more than keeping it. */
}

void *extgl_GetProcAddress(const char *name) {
	void *function = NULL;
	if (gl_library != NULL)
		function = dlsym(gl_library, name);
	if (function == NULL && egl_get_proc_address != NULL)
		function = egl_get_proc_address(name);
	return function;
}

/* NV_present_video and NV_video_capture are GLX's and WGL's. */
jint extgl_EnumerateVideoDevicesNV(JNIEnv *env, jobject peer_info, jobject devices, jint devices_position) {
	return 0;
}

jboolean extgl_BindVideoDeviceNV(JNIEnv *env, jobject peer_info, jint video_slot, jlong video_device,
				 jobject attrib_list, jint attrib_list_position) {
	return JNI_FALSE;
}

jboolean extgl_QueryContextNV(JNIEnv *env, jobject peer_info, jobject context_handle, jint attrib, jobject value,
			      jint value_position) {
	return JNI_FALSE;
}

jboolean extgl_BindVideoCaptureDeviceNV(JNIEnv *env, jobject peer_info, jint video_slot, jlong device) {
	return JNI_FALSE;
}

jint extgl_EnumerateVideoCaptureDevicesNV(JNIEnv *env, jobject peer_info, jobject devices, jint devices_position) {
	return 0;
}

jboolean extgl_LockVideoCaptureDeviceNV(JNIEnv *env, jobject peer_info, jlong device) {
	return JNI_FALSE;
}

jboolean extgl_QueryVideoCaptureDeviceNV(JNIEnv *env, jobject peer_info, jlong device, jint attribute, jobject value,
					 jint value_position) {
	return JNI_FALSE;
}

jboolean extgl_ReleaseVideoCaptureDeviceNV(JNIEnv *env, jobject peer_info, jlong device) {
	return JNI_FALSE;
}

static struct egl_peer_handle *peer_of(JNIEnv *env, jobject handle) {
	return (struct egl_peer_handle *)(*env)->GetDirectBufferAddress(env, handle);
}

JNIEXPORT jint JNICALL Java_org_lwjgl_opengl_FreePascalOSPeerInfo_nPeerSize(JNIEnv *env, jclass clazz) {
	return (jint)sizeof(struct egl_peer_handle);
}

JNIEXPORT jint JNICALL Java_org_lwjgl_opengl_FreePascalOSContextImplementation_nContextSize(JNIEnv *env,
											 jclass clazz) {
	return (jint)sizeof(struct egl_context_handle);
}

/* The EGL display of the connection and a config for the pixel format
   (bits of alpha, depth, stencil; samples). */
JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSPeerInfo_nChooseConfig(JNIEnv *env, jclass clazz,
									       jobject handle, jlong display,
									       jint alpha, jint depth,
									       jint stencil, jint samples) {
	struct egl_peer_handle *peer = peer_of(env, handle);
	EGLint attributes[24];
	EGLint count = 0;
	int place = 0;
	if (!extgl_Open(env))
		return;
	memset(peer, 0, sizeof(*peer));
	peer->display = egl_get_display((void *)(intptr_t)display);
	if (peer->display == NULL || !egl_initialize(peer->display, NULL, NULL)) {
		throwFormattedException(env, "eglInitialize failed (0x%x)", egl_get_error());
		return;
	}
	attributes[place++] = EGL_SURFACE_TYPE;
	attributes[place++] = EGL_WINDOW_BIT;
	attributes[place++] = EGL_RENDERABLE_TYPE;
	attributes[place++] = EGL_OPENGL_BIT;
	attributes[place++] = EGL_RED_SIZE;
	attributes[place++] = 8;
	attributes[place++] = EGL_GREEN_SIZE;
	attributes[place++] = 8;
	attributes[place++] = EGL_BLUE_SIZE;
	attributes[place++] = 8;
	attributes[place++] = EGL_ALPHA_SIZE;
	attributes[place++] = alpha;
	attributes[place++] = EGL_DEPTH_SIZE;
	attributes[place++] = depth;
	attributes[place++] = EGL_STENCIL_SIZE;
	attributes[place++] = stencil;
	if (samples > 0) {
		attributes[place++] = EGL_SAMPLE_BUFFERS;
		attributes[place++] = 1;
		attributes[place++] = EGL_SAMPLES;
		attributes[place++] = samples;
	}
	attributes[place] = EGL_NONE;
	if (!egl_choose_config(peer->display, attributes, &peer->config, 1, &count) || count == 0) {
		throwFormattedException(env, "No EGL config for the pixel format (alpha %d, depth %d, stencil %d, "
					     "samples %d)", alpha, depth, stencil, samples);
		return;
	}
}

/* The window the peer draws into from now on (0: none). */
JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSPeerInfo_nSetWindow(JNIEnv *env, jclass clazz,
									    jobject handle, jlong window) {
	struct egl_peer_handle *peer = peer_of(env, handle);
	if (peer->surface != EGL_NO_SURFACE) {
		if (egl_get_current_context() != EGL_NO_CONTEXT)
			egl_make_current(peer->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
		egl_destroy_surface(peer->display, peer->surface);
		peer->surface = EGL_NO_SURFACE;
	}
	peer->window = (struct fpos_window *)(intptr_t)window;
	if (peer->window == NULL)
		return;
	peer->surface = egl_create_window_surface(peer->display, peer->config, peer->window, NULL);
	if (peer->surface == EGL_NO_SURFACE)
		throwFormattedException(env, "eglCreateWindowSurface failed (0x%x)", egl_get_error());
}

/* A context for the peer's config, sharing with shared (or none);
   attributes: LWJGL's ARB list ending in 0. */
JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSContextImplementation_nCreate(
	JNIEnv *env, jclass clazz, jobject peer_handle, jobject context_handle, jobject attributes,
	jint attributes_position, jobject shared_handle) {
	struct egl_peer_handle *peer = peer_of(env, peer_handle);
	struct egl_context_handle *context = (*env)->GetDirectBufferAddress(env, context_handle);
	EGLContext shared = EGL_NO_CONTEXT;
	EGLint egl_attributes[16];
	int place = 0;
	if (shared_handle != NULL)
		shared = ((struct egl_context_handle *)(*env)->GetDirectBufferAddress(env, shared_handle))->context;
	if (attributes != NULL) {
		const jint *list = (const jint *)(*env)->GetDirectBufferAddress(env, attributes) + attributes_position;
		while (list[0] != 0 && place < 12) {
			EGLint name = 0;
			switch (list[0]) {
			case ARB_CONTEXT_MAJOR_VERSION:
				name = EGL_CONTEXT_MAJOR_VERSION;
				break;
			case ARB_CONTEXT_MINOR_VERSION:
				name = EGL_CONTEXT_MINOR_VERSION;
				break;
			case ARB_CONTEXT_FLAGS:
				/* Debug (1) and forward compatible (2) are EGL_KHR_create_context's bits too. */
				name = EGL_CONTEXT_FLAGS_KHR;
				break;
			case ARB_CONTEXT_PROFILE_MASK:
				/* Core (1) and compatibility (2) are EGL's bits too. */
				name = EGL_CONTEXT_OPENGL_PROFILE_MASK;
				break;
			default:
				break;
			}
			if (name != 0) {
				egl_attributes[place++] = name;
				egl_attributes[place++] = list[1];
			}
			list += 2;
		}
	}
	egl_attributes[place] = EGL_NONE;
	if (!egl_bind_api(EGL_OPENGL_API)) {
		throwException(env, "EGL has no desktop OpenGL");
		return;
	}
	context->context = egl_create_context(peer->display, peer->config, shared, egl_attributes);
	if (context->context == EGL_NO_CONTEXT)
		throwFormattedException(env, "eglCreateContext failed (0x%x)", egl_get_error());
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSContextImplementation_nMakeCurrent(
	JNIEnv *env, jclass clazz, jobject peer_handle, jobject context_handle) {
	struct egl_peer_handle *peer = peer_of(env, peer_handle);
	struct egl_context_handle *context = (*env)->GetDirectBufferAddress(env, context_handle);
	if (!egl_make_current(peer->display, peer->surface, peer->surface, context->context))
		throwFormattedException(env, "eglMakeCurrent failed (0x%x)", egl_get_error());
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSContextImplementation_nReleaseCurrent(
	JNIEnv *env, jclass clazz, jobject peer_handle) {
	struct egl_peer_handle *peer = peer_of(env, peer_handle);
	egl_make_current(peer->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
}

JNIEXPORT jboolean JNICALL Java_org_lwjgl_opengl_FreePascalOSContextImplementation_nIsCurrent(
	JNIEnv *env, jclass clazz, jobject context_handle) {
	struct egl_context_handle *context = (*env)->GetDirectBufferAddress(env, context_handle);
	return egl_get_current_context != NULL && egl_get_current_context() == context->context;
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSContextImplementation_nSwapBuffers(
	JNIEnv *env, jclass clazz, jobject peer_handle) {
	struct egl_peer_handle *peer = peer_of(env, peer_handle);
	if (peer->surface != EGL_NO_SURFACE && !egl_swap_buffers(peer->display, peer->surface))
		throwFormattedException(env, "eglSwapBuffers failed (0x%x)", egl_get_error());
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSContextImplementation_nSetSwapInterval(
	JNIEnv *env, jclass clazz, jobject peer_handle, jint interval) {
	struct egl_peer_handle *peer = peer_of(env, peer_handle);
	egl_swap_interval(peer->display, interval);
}

JNIEXPORT void JNICALL Java_org_lwjgl_opengl_FreePascalOSContextImplementation_nDestroy(
	JNIEnv *env, jclass clazz, jobject peer_handle, jobject context_handle) {
	struct egl_peer_handle *peer = peer_of(env, peer_handle);
	struct egl_context_handle *context = (*env)->GetDirectBufferAddress(env, context_handle);
	if (egl_get_current_context() == context->context)
		egl_make_current(peer->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
	egl_destroy_context(peer->display, context->context);
	context->context = EGL_NO_CONTEXT;
}

/* Sys: the JNI version FreePascalOSSysImplementation wants. */
JNIEXPORT jint JNICALL Java_org_lwjgl_DefaultSysImplementation_getJNIVersion(JNIEnv *env, jobject ignored) {
	return 19;
}
