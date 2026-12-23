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

import java.nio.ByteBuffer;

import org.lwjgl.LWJGLException;

/**
 * The drawable of the display's window: the EGL display of the
 * connection, the config of the pixel format and the window's surface
 * (in the handle, src/native/freepascalos).
 */
final class FreePascalOSPeerInfo extends PeerInfo {
	FreePascalOSPeerInfo(long display, PixelFormat pixel_format) throws LWJGLException {
		super(createHandle());
		int samples = pixel_format.getSamples();
		nChooseConfig(getHandle(), display, pixel_format.getAlphaBits(), pixel_format.getDepthBits(),
			pixel_format.getStencilBits(), samples > 1 ? samples : 0);
	}

	private static ByteBuffer createHandle() {
		return ByteBuffer.allocateDirect(nPeerSize());
	}

	/** Draws into the window from now on (0: none). */
	void setWindow(long window) throws LWJGLException {
		nSetWindow(getHandle(), window);
	}

	protected void doLockAndInitHandle() throws LWJGLException {
	}

	protected void doUnlock() throws LWJGLException {
	}

	public void destroy() {
		try {
			nSetWindow(getHandle(), 0);
		} catch (LWJGLException e) {
			org.lwjgl.LWJGLUtil.log("Could not destroy the window's surface: " + e);
		}
	}

	private static native int nPeerSize();
	private static native void nChooseConfig(ByteBuffer handle, long display, int alpha, int depth, int stencil,
		int samples) throws LWJGLException;
	private static native void nSetWindow(ByteBuffer handle, long window) throws LWJGLException;
}
