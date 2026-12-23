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
import java.nio.IntBuffer;

import org.lwjgl.LWJGLException;

/**
 * OpenGL contexts on FreePascalOS: Mesa's EGL contexts (desktop OpenGL)
 * for a FreePascalOSPeerInfo's config and surface.
 */
final class FreePascalOSContextImplementation implements ContextImplementation {

	public ByteBuffer create(PeerInfo peer_info, IntBuffer attribs, ByteBuffer shared_context_handle)
		throws LWJGLException {
		ByteBuffer handle = ByteBuffer.allocateDirect(nContextSize());
		ByteBuffer peer_handle = peer_info.lockAndGetHandle();
		try {
			nCreate(peer_handle, handle, attribs, attribs == null ? 0 : attribs.position(), shared_context_handle);
			return handle;
		} finally {
			peer_info.unlock();
		}
	}

	private static PeerInfo currentPeerInfo() {
		ContextGL current_context = ContextGL.getCurrentContext();
		if ( current_context == null )
			throw new IllegalStateException("No context is current");
		return current_context.getPeerInfo();
	}

	public void swapBuffers() throws LWJGLException {
		PeerInfo peer_info = currentPeerInfo();
		ByteBuffer peer_handle = peer_info.lockAndGetHandle();
		try {
			nSwapBuffers(peer_handle);
		} finally {
			peer_info.unlock();
		}
	}

	public void releaseDrawable(ByteBuffer context_handle) throws LWJGLException {
	}

	public void releaseCurrentContext() throws LWJGLException {
		PeerInfo peer_info = currentPeerInfo();
		ByteBuffer peer_handle = peer_info.lockAndGetHandle();
		try {
			nReleaseCurrent(peer_handle);
		} finally {
			peer_info.unlock();
		}
	}

	public void update(ByteBuffer context_handle) {
	}

	public void makeCurrent(PeerInfo peer_info, ByteBuffer handle) throws LWJGLException {
		ByteBuffer peer_handle = peer_info.lockAndGetHandle();
		try {
			nMakeCurrent(peer_handle, handle);
		} finally {
			peer_info.unlock();
		}
	}

	public boolean isCurrent(ByteBuffer handle) throws LWJGLException {
		return nIsCurrent(handle);
	}

	public void setSwapInterval(int value) {
		ContextGL current_context = ContextGL.getCurrentContext();
		if ( current_context == null )
			return;
		PeerInfo peer_info = current_context.getPeerInfo();
		try {
			ByteBuffer peer_handle = peer_info.lockAndGetHandle();
			try {
				nSetSwapInterval(peer_handle, value);
			} finally {
				peer_info.unlock();
			}
		} catch (LWJGLException e) {
			org.lwjgl.LWJGLUtil.log("Could not set the swap interval: " + e);
		}
	}

	public void destroy(PeerInfo peer_info, ByteBuffer handle) throws LWJGLException {
		ByteBuffer peer_handle = peer_info.lockAndGetHandle();
		try {
			nDestroy(peer_handle, handle);
		} finally {
			peer_info.unlock();
		}
	}

	private static native int nContextSize();
	private static native void nCreate(ByteBuffer peer_handle, ByteBuffer context_handle, IntBuffer attribs,
		int attribs_position, ByteBuffer shared_context_handle) throws LWJGLException;
	private static native void nSwapBuffers(ByteBuffer peer_handle) throws LWJGLException;
	private static native void nReleaseCurrent(ByteBuffer peer_handle) throws LWJGLException;
	private static native void nMakeCurrent(ByteBuffer peer_handle, ByteBuffer context_handle) throws LWJGLException;
	private static native boolean nIsCurrent(ByteBuffer context_handle);
	private static native void nSetSwapInterval(ByteBuffer peer_handle, int value);
	private static native void nDestroy(ByteBuffer peer_handle, ByteBuffer context_handle) throws LWJGLException;
}
