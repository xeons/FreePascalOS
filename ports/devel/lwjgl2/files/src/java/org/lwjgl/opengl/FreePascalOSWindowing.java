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
package org.lwjgl.opengl;

import java.nio.IntBuffer;

/**
 * The display server's calls LWJGL 2's FreePascalOS platform makes
 * (src/native/freepascalos: windowing.h). Positions and sizes of windows
 * are the server's: places in logical units (1/96 inch), surfaces in
 * pixels.
 */
final class FreePascalOSWindowing {
	/* Window flags (windowing.h). */
	static final int WINDOW_FRAMED = 0x01;
	static final int WINDOW_RESIZABLE = 0x02;
	static final int WINDOW_MINIMIZABLE = 0x400;

	/* Requests to manage a window. */
	static final int MANAGE_RESTORE = 3;
	static final int MANAGE_FULL_SCREEN = 12;
	static final int MANAGE_LEAVE_FULL_SCREEN = 13;

	/* Events. */
	static final int EVENT_KEY = 103;
	static final int EVENT_POINTER_MOVE = 104;
	static final int EVENT_POINTER_BUTTON = 105;
	static final int EVENT_WHEEL = 106;
	static final int EVENT_POINTER_LEAVE = 107;
	static final int EVENT_RESIZED = 108;
	static final int EVENT_ACTIVATED = 109;
	static final int EVENT_CLOSE_REQUESTED = 110;
	static final int EVENT_MOVED = 111;
	static final int EVENT_SCALE_CHANGED = 112;
	static final int EVENT_VISIBILITY_CHANGED = 115;
	static final int EVENT_POINTER_LOCK = 144;
	static final int EVENT_WINDOW_STATE = 155;

	static final int WINDOW_STATE_MINIMIZED = 1;
	static final int WHEEL_VERTICAL = 0;
	static final int POINTER_MOVE_LOCKED = 0x01;
	static final int KEY_CODE_EXTENDED = 0x100;

	static final int POINTER_ARROW = 0;
	static final int POINTER_HIDDEN = 11;
	static final int MAXIMUM_POINTER_PICTURE_SIDE = 128;

	/* An event's fields in nNextEvent's buffer. */
	static final int FIELD_KIND = 0;
	static final int FIELD_WINDOW = 1;
	static final int FIELD_LEFT = 2;
	static final int FIELD_TOP = 3;
	static final int FIELD_WIDTH = 4;
	static final int FIELD_HEIGHT = 5;
	static final int FIELD_SURFACE_WIDTH = 6;
	static final int FIELD_SURFACE_HEIGHT = 7;
	static final int FIELD_CODE = 8;
	static final int FIELD_VALUE = 9;
	static final int FIELD_CHARACTER = 10;
	static final int FIELD_MODIFIERS = 11;
	static final int FIELD_FLAGS = 12;
	static final int EVENT_FIELDS = 13;

	private FreePascalOSWindowing() {
	}

	/** The connection (a pointer), or 0 when there is no display server. */
	static native long nConnect();
	static native void nDisconnect(long display);
	/** The first display: width, height, scale (percent), dpi. */
	static native void nDescribeScreen(long display, IntBuffer result);
	static native boolean nIsBroken(long display);

	static native long nCreateWindow(long display, int left, int top, int width, int height, String title, int flags);
	static native void nDestroyWindow(long window);
	static native int nWindowNumber(long window);
	static native int nWindowScale(long window);
	static native void nSetWindowScale(long window, int scale);
	static native void nShowWindow(long window, boolean visible);
	static native void nSetTitle(long window, String title);
	static native boolean nSetSurface(long window, int width, int height);
	static native void nMoveWindow(long window, int left, int top);
	static native void nManageWindow(long window, int code);
	static native void nActivateWindow(long window);
	static native void nSetIcon(long window, int width, int height, IntBuffer pixels);

	static native void nSetPointerLock(long window, boolean locked);
	static native void nSetPointerShape(long window, int shape);
	static native void nSetPointerPosition(long display, int left, int top);
	static native int nCreatePointerPicture(long display, int hotspotX, int hotspotY, int width, int height,
		IntBuffer pixels, int position);
	static native void nDestroyPointerPicture(long display, int shape);

	static native boolean nNextEvent(long display, IntBuffer result);
	static native void nWait(long display, int timeout);
	/** The first display's mode numbered index: width, height, current. */
	static native boolean nDescribeMode(long display, int index, IntBuffer result);
	static native boolean nSetMode(long display, int width, int height, IntBuffer result);
}
