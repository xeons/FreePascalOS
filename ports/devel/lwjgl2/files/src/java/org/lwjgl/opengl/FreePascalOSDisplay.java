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

import java.awt.Canvas;
import java.nio.ByteBuffer;
import java.nio.FloatBuffer;
import java.nio.IntBuffer;
import java.util.ArrayList;
import java.util.List;

import org.lwjgl.BufferUtils;
import org.lwjgl.LWJGLException;
import org.lwjgl.LWJGLUtil;
import org.lwjgl.input.Cursor;

/**
 * Display, Keyboard and Mouse on FreePascalOS: one window of the display
 * server (FreePascalOSWindowing) with an OpenGL context of Mesa's EGL
 * (FreePascalOSPeerInfo, FreePascalOSContextImplementation).
 *
 * The window's client area is a surface of the display mode's size in
 * pixels; when the user resizes a resizable window it gets a surface of
 * the new size (Display.wasResized). Full screen sets the display's
 * mode (one of the server's list) and asks the server for a full screen
 * window. A grabbed mouse is the server's pointer lock: the pointer is
 * hidden and held and its motion comes as deltas. Keys are the server's
 * scan codes (set 1, 0x100 for E0 keys), which are LWJGL's key codes
 * (E0 keys with 0x80). Gamma ramps, Pbuffers and AWT canvases are not
 * available.
 */
final class FreePascalOSDisplay implements DisplayImplementation {
	private static final int BUTTON_COUNT = 8;
	private static final int KEY_COUNT = 256;
	/* LWJGL's wheel steps, as Windows' (120 a notch). */
	private static final int WHEEL_STEP = 120;

	private long display;
	private long window;
	private int window_number;
	private FreePascalOSPeerInfo peer_info;
	private DisplayMode initial_mode;
	private DisplayMode current_mode;
	private int screen_scale = 100;

	private final IntBuffer event = BufferUtils.createIntBuffer(FreePascalOSWindowing.EVENT_FIELDS);
	private final IntBuffer answer = BufferUtils.createIntBuffer(4);

	private int width;
	private int height;
	/* The window's place, logical units (EventMoved). */
	private int left_logical;
	private int top_logical;
	private boolean resizable;
	private boolean resized;
	private boolean close_requested;
	private boolean active;
	private boolean minimized;
	private boolean dirty = true;
	private boolean inside;
	private boolean fullscreen;
	private String title = "";

	/* Keyboard. */
	private boolean keyboard_created;
	private final byte[] key_down = new byte[KEY_COUNT];
	private final EventQueue keyboard_events = new EventQueue(org.lwjgl.input.Keyboard.EVENT_SIZE);
	private final ByteBuffer keyboard_event = ByteBuffer.allocate(org.lwjgl.input.Keyboard.EVENT_SIZE);

	/* Mouse. */
	private boolean mouse_created;
	private boolean grabbed;
	private boolean pointer_locked;
	private int mouse_x;
	private int mouse_y;
	private int accumulated_dx;
	private int accumulated_dy;
	private int accumulated_wheel;
	private final byte[] buttons = new byte[BUTTON_COUNT];
	private final EventQueue mouse_events = new EventQueue(org.lwjgl.input.Mouse.EVENT_SIZE);
	private final ByteBuffer mouse_event = ByteBuffer.allocate(org.lwjgl.input.Mouse.EVENT_SIZE);
	private int pointer_shape = FreePascalOSWindowing.POINTER_ARROW;
	private final List<Integer> pointer_pictures = new ArrayList<Integer>();

	public DisplayMode init() throws LWJGLException {
		if ( display == 0 ) {
			display = FreePascalOSWindowing.nConnect();
			if ( display == 0 )
				throw new LWJGLException("Could not connect to the display server");
		}
		FreePascalOSWindowing.nDescribeScreen(display, answer);
		screen_scale = answer.get(2) > 0 ? answer.get(2) : 100;
		initial_mode = new DisplayMode(answer.get(0), answer.get(1), 32, 60);
		current_mode = initial_mode;
		return initial_mode;
	}

	public PeerInfo createPeerInfo(PixelFormat pixel_format, ContextAttribs attribs) throws LWJGLException {
		peer_info = new FreePascalOSPeerInfo(display, pixel_format);
		return peer_info;
	}

	private int toLogical(int pixels) {
		return pixels * 100 / screen_scale;
	}

	private int toPixels(int logical) {
		return logical * screen_scale / 100;
	}

	public void createWindow(DrawableLWJGL drawable, DisplayMode mode, Canvas parent, int x, int y)
		throws LWJGLException {
		if ( parent != null )
			throw new LWJGLException("Displays in AWT canvases are not available on FreePascalOS");
		if ( drawable instanceof DrawableGLES )
			throw new LWJGLException("OpenGL ES displays are not available on FreePascalOS");
		fullscreen = Display.isFullscreen();
		resizable = Display.isResizable();
		width = mode.getWidth();
		height = mode.getHeight();
		left_logical = toLogical(x);
		top_logical = toLogical(y);
		int flags = 0;
		if ( !fullscreen && !Display.getPrivilegedBoolean("org.lwjgl.opengl.Window.undecorated") ) {
			flags |= FreePascalOSWindowing.WINDOW_FRAMED;
			flags |= resizable ? FreePascalOSWindowing.WINDOW_RESIZABLE : FreePascalOSWindowing.WINDOW_MINIMIZABLE;
		}
		window = FreePascalOSWindowing.nCreateWindow(display, left_logical, top_logical, width, height, title, flags);
		if ( window == 0 )
			throw new LWJGLException("The display server made no window");
		window_number = FreePascalOSWindowing.nWindowNumber(window);
		peer_info.setWindow(window);
		resized = false;
		close_requested = false;
		minimized = false;
		dirty = true;
		FreePascalOSWindowing.nShowWindow(window, true);
		if ( fullscreen )
			FreePascalOSWindowing.nManageWindow(window, FreePascalOSWindowing.MANAGE_FULL_SCREEN);
		FreePascalOSWindowing.nActivateWindow(window);
		FreePascalOSWindowing.nSetPointerShape(window, grabbed ? FreePascalOSWindowing.POINTER_HIDDEN : pointer_shape);
		if ( grabbed )
			setPointerLock(true);
	}

	public void destroyWindow() {
		if ( window == 0 )
			return;
		try {
			if ( peer_info != null )
				peer_info.setWindow(0);
		} catch (LWJGLException e) {
			LWJGLUtil.log("Could not destroy the window's surface: " + e);
		}
		FreePascalOSWindowing.nDestroyWindow(window);
		window = 0;
		window_number = 0;
		pointer_locked = false;
		active = false;
	}

	public void switchDisplayMode(DisplayMode mode) throws LWJGLException {
		if ( mode.getWidth() == current_mode.getWidth() && mode.getHeight() == current_mode.getHeight() )
			return;
		if ( !FreePascalOSWindowing.nSetMode(display, mode.getWidth(), mode.getHeight(), answer) )
			throw new LWJGLException("The display has no mode " + mode.getWidth() + " x " + mode.getHeight());
		current_mode = mode;
	}

	public void resetDisplayMode() {
		if ( initial_mode == null || current_mode == initial_mode )
			return;
		FreePascalOSWindowing.nSetMode(display, initial_mode.getWidth(), initial_mode.getHeight(), answer);
		current_mode = initial_mode;
	}

	public int getGammaRampLength() {
		return 0;
	}

	public void setGammaRamp(FloatBuffer gammaRamp) throws LWJGLException {
		throw new LWJGLException("Gamma ramps are not available on FreePascalOS");
	}

	public String getAdapter() {
		return "FreePascalOS";
	}

	public String getVersion() {
		return null;
	}

	public void setTitle(String title) {
		this.title = title == null ? "" : title;
		if ( window != 0 )
			FreePascalOSWindowing.nSetTitle(window, this.title);
	}

	public boolean isCloseRequested() {
		boolean requested = close_requested;
		close_requested = false;
		return requested;
	}

	public boolean isVisible() {
		return !minimized;
	}

	public boolean isActive() {
		return active;
	}

	public boolean isDirty() {
		boolean was_dirty = dirty;
		dirty = false;
		return was_dirty;
	}

	/* Events. */

	public void update() {
		if ( display == 0 )
			return;
		while ( FreePascalOSWindowing.nNextEvent(display, event) )
			handleEvent();
		if ( FreePascalOSWindowing.nIsBroken(display) )
			close_requested = true;
	}

	private void handleEvent() {
		int kind = event.get(FreePascalOSWindowing.FIELD_KIND);
		if ( kind == FreePascalOSWindowing.EVENT_SCALE_CHANGED && event.get(FreePascalOSWindowing.FIELD_WINDOW) == 0 ) {
			if ( event.get(FreePascalOSWindowing.FIELD_CODE) > 0 )
				screen_scale = event.get(FreePascalOSWindowing.FIELD_CODE);
			return;
		}
		if ( window == 0 || event.get(FreePascalOSWindowing.FIELD_WINDOW) != window_number )
			return;
		switch ( kind ) {
			case FreePascalOSWindowing.EVENT_KEY:
				keyChanged();
				break;
			case FreePascalOSWindowing.EVENT_POINTER_MOVE:
				pointerMoved();
				break;
			case FreePascalOSWindowing.EVENT_POINTER_BUTTON:
				buttonChanged();
				break;
			case FreePascalOSWindowing.EVENT_WHEEL:
				if ( event.get(FreePascalOSWindowing.FIELD_CODE) == FreePascalOSWindowing.WHEEL_VERTICAL ) {
					int steps = event.get(FreePascalOSWindowing.FIELD_VALUE) * WHEEL_STEP;
					accumulated_wheel += steps;
					putMouseEvent(-1, 0, grabbed ? 0 : mouse_x, grabbed ? 0 : mouse_y, steps);
				}
				break;
			case FreePascalOSWindowing.EVENT_POINTER_LEAVE:
				inside = false;
				break;
			case FreePascalOSWindowing.EVENT_RESIZED:
				surfaceResized(event.get(FreePascalOSWindowing.FIELD_SURFACE_WIDTH),
					event.get(FreePascalOSWindowing.FIELD_SURFACE_HEIGHT));
				break;
			case FreePascalOSWindowing.EVENT_ACTIVATED:
				activated(event.get(FreePascalOSWindowing.FIELD_VALUE) != 0);
				break;
			case FreePascalOSWindowing.EVENT_CLOSE_REQUESTED:
				close_requested = true;
				break;
			case FreePascalOSWindowing.EVENT_MOVED:
				left_logical = event.get(FreePascalOSWindowing.FIELD_LEFT);
				top_logical = event.get(FreePascalOSWindowing.FIELD_TOP);
				break;
			case FreePascalOSWindowing.EVENT_SCALE_CHANGED:
				if ( event.get(FreePascalOSWindowing.FIELD_CODE) > 0 )
					FreePascalOSWindowing.nSetWindowScale(window, event.get(FreePascalOSWindowing.FIELD_CODE));
				break;
			case FreePascalOSWindowing.EVENT_VISIBILITY_CHANGED:
				if ( event.get(FreePascalOSWindowing.FIELD_VALUE) != 0 )
					dirty = true;
				break;
			case FreePascalOSWindowing.EVENT_WINDOW_STATE:
				minimized = event.get(FreePascalOSWindowing.FIELD_VALUE) == FreePascalOSWindowing.WINDOW_STATE_MINIMIZED;
				dirty = true;
				break;
			case FreePascalOSWindowing.EVENT_POINTER_LOCK:
				pointer_locked = event.get(FreePascalOSWindowing.FIELD_VALUE) != 0;
				break;
			default:
				break;
		}
	}

	private void surfaceResized(int new_width, int new_height) {
		if ( new_width < 1 || new_height < 1 )
			return;
		if ( new_width == width && new_height == height )
			return;
		if ( FreePascalOSWindowing.nSetSurface(window, new_width, new_height) ) {
			width = new_width;
			height = new_height;
			resized = true;
			dirty = true;
		}
	}

	private void activated(boolean now_active) {
		active = now_active;
		if ( !now_active ) {
			// The lock ends with the keyboard, and so do the keys held.
			pointer_locked = false;
			releaseAllKeys();
		} else if ( grabbed ) {
			setPointerLock(true);
		}
		dirty = true;
	}

	/* Keyboard. */

	private static int lwjglKey(int code) {
		int key = code & 0x7F;
		if ( (code & FreePascalOSWindowing.KEY_CODE_EXTENDED) != 0 )
			key |= 0x80;
		return key;
	}

	private void keyChanged() {
		int key = lwjglKey(event.get(FreePascalOSWindowing.FIELD_CODE));
		boolean pressed = event.get(FreePascalOSWindowing.FIELD_VALUE) != 0;
		int character = event.get(FreePascalOSWindowing.FIELD_CHARACTER);
		boolean repeat = pressed && key_down[key] != 0;
		key_down[key] = (byte)(pressed ? 1 : 0);
		if ( !pressed || character < 32 || character == 127 || character > 0xFFFF )
			character = 0;
		putKeyboardEvent(key, pressed, character, repeat);
	}

	private void putKeyboardEvent(int key, boolean pressed, int character, boolean repeat) {
		if ( !keyboard_created )
			return;
		keyboard_event.clear();
		keyboard_event.putInt(key).put((byte)(pressed ? 1 : 0)).putInt(character).putLong(System.nanoTime())
			.put((byte)(repeat ? 1 : 0));
		keyboard_event.flip();
		keyboard_events.putEvent(keyboard_event);
	}

	private void releaseAllKeys() {
		for ( int key = 0; key < key_down.length; key++ ) {
			if ( key_down[key] != 0 ) {
				key_down[key] = 0;
				putKeyboardEvent(key, false, 0, false);
			}
		}
	}

	public void createKeyboard() throws LWJGLException {
		keyboard_created = true;
	}

	public void destroyKeyboard() {
		keyboard_created = false;
	}

	public void pollKeyboard(ByteBuffer keyDownBuffer) {
		int position = keyDownBuffer.position();
		keyDownBuffer.put(key_down);
		keyDownBuffer.position(position);
	}

	public void readKeyboard(ByteBuffer buffer) {
		keyboard_events.copyEvents(buffer);
	}

	/* Mouse: LWJGL's y goes up from the window's bottom. */

	private int flipY(int y) {
		return height - 1 - y;
	}

	private void putMouseEvent(int button, int state, int x, int y, int wheel) {
		if ( !mouse_created )
			return;
		mouse_event.clear();
		mouse_event.put((byte)button).put((byte)state).putInt(x).putInt(y).putInt(wheel).putLong(System.nanoTime());
		mouse_event.flip();
		mouse_events.putEvent(mouse_event);
	}

	private void pointerMoved() {
		if ( (event.get(FreePascalOSWindowing.FIELD_FLAGS) & FreePascalOSWindowing.POINTER_MOVE_LOCKED) != 0 ) {
			// Locked: the motion is in width and height.
			if ( grabbed ) {
				int dx = event.get(FreePascalOSWindowing.FIELD_WIDTH);
				int dy = -event.get(FreePascalOSWindowing.FIELD_HEIGHT);
				accumulated_dx += dx;
				accumulated_dy += dy;
				putMouseEvent(-1, 0, dx, dy, 0);
			}
			return;
		}
		inside = true;
		int x = event.get(FreePascalOSWindowing.FIELD_LEFT);
		int y = flipY(event.get(FreePascalOSWindowing.FIELD_TOP));
		int dx = x - mouse_x;
		int dy = y - mouse_y;
		mouse_x = x;
		mouse_y = y;
		if ( grabbed ) {
			// Not locked yet (the window is not active): the motion still counts.
			accumulated_dx += dx;
			accumulated_dy += dy;
			putMouseEvent(-1, 0, dx, dy, 0);
		} else {
			putMouseEvent(-1, 0, x, y, 0);
		}
	}

	private void buttonChanged() {
		// The server's buttons: 1 left, 2 right, 3 middle, then the side buttons; LWJGL's from 0.
		int button = event.get(FreePascalOSWindowing.FIELD_CODE) - 1;
		boolean pressed = event.get(FreePascalOSWindowing.FIELD_VALUE) != 0;
		if ( !grabbed ) {
			mouse_x = event.get(FreePascalOSWindowing.FIELD_LEFT);
			mouse_y = flipY(event.get(FreePascalOSWindowing.FIELD_TOP));
			inside = true;
		}
		if ( button < 0 || button >= BUTTON_COUNT )
			return;
		buttons[button] = (byte)(pressed ? 1 : 0);
		putMouseEvent(button, pressed ? 1 : 0, grabbed ? 0 : mouse_x, grabbed ? 0 : mouse_y, 0);
	}

	public boolean hasWheel() {
		return true;
	}

	public int getButtonCount() {
		return BUTTON_COUNT;
	}

	public void createMouse() throws LWJGLException {
		mouse_created = true;
		accumulated_dx = accumulated_dy = accumulated_wheel = 0;
	}

	public void destroyMouse() {
		mouse_created = false;
		if ( grabbed )
			grabMouse(false);
	}

	public void pollMouse(IntBuffer coord_buffer, ByteBuffer buttons_buffer) {
		if ( grabbed ) {
			coord_buffer.put(0, accumulated_dx);
			coord_buffer.put(1, accumulated_dy);
		} else {
			coord_buffer.put(0, mouse_x);
			coord_buffer.put(1, mouse_y);
		}
		coord_buffer.put(2, accumulated_wheel);
		accumulated_dx = accumulated_dy = accumulated_wheel = 0;
		for ( int index = 0; index < buttons.length; index++ )
			buttons_buffer.put(index, buttons[index]);
	}

	public void readMouse(ByteBuffer buffer) {
		mouse_events.copyEvents(buffer);
	}

	private void setPointerLock(boolean locked) {
		if ( window == 0 )
			return;
		FreePascalOSWindowing.nSetPointerLock(window, locked);
		FreePascalOSWindowing.nSetPointerShape(window, locked ? FreePascalOSWindowing.POINTER_HIDDEN : pointer_shape);
	}

	public void grabMouse(boolean grab) {
		if ( grab == grabbed )
			return;
		grabbed = grab;
		accumulated_dx = accumulated_dy = 0;
		setPointerLock(grab);
		if ( !grab )
			pointer_locked = false;
	}

	public int getNativeCursorCapabilities() {
		return Cursor.CURSOR_ONE_BIT_TRANSPARENCY | Cursor.CURSOR_8_BIT_ALPHA;
	}

	public void setCursorPosition(int x, int y) {
		if ( window == 0 || pointer_locked )
			return;
		mouse_x = x;
		mouse_y = y;
		FreePascalOSWindowing.nSetPointerPosition(display, left_logical + toLogical(x),
			top_logical + toLogical(flipY(y)));
	}

	public void setNativeCursor(Object handle) throws LWJGLException {
		pointer_shape = handle == null ? FreePascalOSWindowing.POINTER_ARROW : ((Integer)handle).intValue();
		if ( window != 0 && !grabbed )
			FreePascalOSWindowing.nSetPointerShape(window, pointer_shape);
	}

	public int getMinCursorSize() {
		return 1;
	}

	public int getMaxCursorSize() {
		return FreePascalOSWindowing.MAXIMUM_POINTER_PICTURE_SIDE;
	}

	public Object createCursor(int width, int height, int xHotspot, int yHotspot, int numImages, IntBuffer images,
		IntBuffer delays) throws LWJGLException {
		// The first picture: the server's pointers are not animated.
		IntBuffer pixels = BufferUtils.createIntBuffer(width * height);
		int start = images.position();
		for ( int index = 0; index < width * height; index++ )
			pixels.put(index, images.get(start + index));
		int shape = FreePascalOSWindowing.nCreatePointerPicture(display, xHotspot, yHotspot, width, height, pixels, 0);
		if ( shape == 0 )
			throw new LWJGLException("The display server took no pointer picture of " + width + " x " + height);
		pointer_pictures.add(Integer.valueOf(shape));
		return Integer.valueOf(shape);
	}

	public void destroyCursor(Object cursor_handle) {
		int shape = ((Integer)cursor_handle).intValue();
		if ( pointer_shape == shape ) {
			pointer_shape = FreePascalOSWindowing.POINTER_ARROW;
			if ( window != 0 && !grabbed )
				FreePascalOSWindowing.nSetPointerShape(window, pointer_shape);
		}
		pointer_pictures.remove(Integer.valueOf(shape));
		FreePascalOSWindowing.nDestroyPointerPicture(display, shape);
	}

	public boolean isInsideWindow() {
		return inside;
	}

	/* The window. */

	public void reshape(int x, int y, int new_width, int new_height) {
		if ( window == 0 || fullscreen )
			return;
		left_logical = toLogical(x);
		top_logical = toLogical(y);
		FreePascalOSWindowing.nMoveWindow(window, left_logical, top_logical);
		if ( new_width != width || new_height != height ) {
			if ( FreePascalOSWindowing.nSetSurface(window, new_width, new_height) ) {
				width = new_width;
				height = new_height;
			}
		}
	}

	public DisplayMode[] getAvailableDisplayModes() throws LWJGLException {
		List<DisplayMode> modes = new ArrayList<DisplayMode>();
		for ( int index = 0; index < 256 && FreePascalOSWindowing.nDescribeMode(display, index, answer); index++ )
			modes.add(new DisplayMode(answer.get(0), answer.get(1), 32, 60));
		if ( modes.isEmpty() )
			modes.add(initial_mode);
		return modes.toArray(new DisplayMode[modes.size()]);
	}

	public int getPbufferCapabilities() {
		return 0;
	}

	public boolean isBufferLost(PeerInfo handle) {
		return false;
	}

	public PeerInfo createPbuffer(int width, int height, PixelFormat pixel_format, ContextAttribs attribs,
		IntBuffer pixelFormatCaps, IntBuffer pBufferAttribs) throws LWJGLException {
		throw new LWJGLException("Pbuffers are not available on FreePascalOS");
	}

	public void setPbufferAttrib(PeerInfo handle, int attrib, int value) {
		throw new UnsupportedOperationException();
	}

	public void bindTexImageToPbuffer(PeerInfo handle, int buffer) {
		throw new UnsupportedOperationException();
	}

	public void releaseTexImageFromPbuffer(PeerInfo handle, int buffer) {
		throw new UnsupportedOperationException();
	}

	/* Icons: RGBA squares (LWJGL's) as the server's ARGB pictures; the largest is given. */
	public int setIcon(ByteBuffer[] icons) {
		if ( window == 0 || icons == null )
			return 0;
		ByteBuffer best = null;
		int best_side = 0;
		for ( ByteBuffer icon : icons ) {
			int side = (int)Math.sqrt(icon.remaining() / 4);
			if ( side * side * 4 == icon.remaining() && side > best_side && side <= 256 ) {
				best = icon;
				best_side = side;
			}
		}
		if ( best == null )
			return 0;
		IntBuffer pixels = BufferUtils.createIntBuffer(best_side * best_side);
		int start = best.position();
		for ( int index = 0; index < best_side * best_side; index++ ) {
			int red = best.get(start + index * 4) & 0xFF;
			int green = best.get(start + index * 4 + 1) & 0xFF;
			int blue = best.get(start + index * 4 + 2) & 0xFF;
			int alpha = best.get(start + index * 4 + 3) & 0xFF;
			pixels.put(index, (alpha << 24) | (red << 16) | (green << 8) | blue);
		}
		FreePascalOSWindowing.nSetIcon(window, best_side, best_side, pixels);
		return 1;
	}

	public void setResizable(boolean resizable) {
		// The frame's own flags are given when the window is made.
		this.resizable = resizable;
	}

	public boolean wasResized() {
		boolean was_resized = resized;
		resized = false;
		return was_resized;
	}

	public int getWidth() {
		return width;
	}

	public int getHeight() {
		return height;
	}

	public int getX() {
		return toPixels(left_logical);
	}

	public int getY() {
		return toPixels(top_logical);
	}

	public float getPixelScaleFactor() {
		return 1.0f;
	}
}
