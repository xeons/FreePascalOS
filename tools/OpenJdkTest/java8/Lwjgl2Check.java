// FreePascalOS
// Copyright (C) 2026 Brandon Scott
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// LWJGL 2 on Java 8 as Minecraft 1.12 and older use it (scripts/
// test-game-libraries.py, GAME_TESTS=lwjgl2, runs it in the graphical session): a Display of
// 320 x 240 with an OpenGL context, a red frame with a green triangle
// read back with glReadPixels, then for SECONDS seconds the keyboard's
// and mouse's events printed a line each ("lwjgl2: key ...", "lwjgl2:
// button ..."), and an OpenAL tone of 440 Hz played for 3 s for 3 s. Each check prints
// "CHECK lwjgl2-NAME ok|FAILED ...".
//
//     java -Dorg.lwjgl.librarypath=DIR -cp lwjgl.jar:. Lwjgl2Check [SECONDS]

import java.nio.ByteBuffer;
import java.nio.ByteOrder;

import org.lwjgl.BufferUtils;
import org.lwjgl.LWJGLUtil;
import org.lwjgl.Sys;
import org.lwjgl.input.Keyboard;
import org.lwjgl.input.Mouse;
import org.lwjgl.openal.AL;
import org.lwjgl.openal.AL10;
import org.lwjgl.opengl.Display;
import org.lwjgl.opengl.DisplayMode;
import org.lwjgl.opengl.GL11;

public class Lwjgl2Check {
    static final int WIDTH = 320;
    static final int HEIGHT = 240;

    static void report(String name, boolean passed, String detail) {
        System.out.println("CHECK lwjgl2-" + name + (passed ? " ok " : " FAILED ") + detail);
        System.out.flush();
    }

    static void drawFrame() {
        GL11.glViewport(0, 0, Display.getWidth(), Display.getHeight());
        GL11.glClearColor(1f, 0f, 0f, 1f);
        GL11.glClear(GL11.GL_COLOR_BUFFER_BIT);
        GL11.glMatrixMode(GL11.GL_PROJECTION);
        GL11.glLoadIdentity();
        GL11.glOrtho(0, 1, 0, 1, -1, 1);
        GL11.glMatrixMode(GL11.GL_MODELVIEW);
        GL11.glLoadIdentity();
        GL11.glColor3f(0f, 1f, 0f);
        GL11.glBegin(GL11.GL_TRIANGLES);
        GL11.glVertex2f(0.25f, 0.25f);
        GL11.glVertex2f(0.75f, 0.25f);
        GL11.glVertex2f(0.5f, 0.75f);
        GL11.glEnd();
    }

    static int pixelAt(int x, int y) {
        ByteBuffer pixel = BufferUtils.createByteBuffer(4);
        GL11.glReadPixels(x, y, 1, 1, GL11.GL_RGBA, GL11.GL_UNSIGNED_BYTE, pixel);
        return ((pixel.get(0) & 0xFF) << 16) | ((pixel.get(1) & 0xFF) << 8) | (pixel.get(2) & 0xFF);
    }

    static void display(int seconds) throws Exception {
        Display.setDisplayMode(new DisplayMode(WIDTH, HEIGHT));
        Display.setTitle("LWJGL 2 check");
        Display.create();
        String renderer = GL11.glGetString(GL11.GL_RENDERER);
        String version = GL11.glGetString(GL11.GL_VERSION);
        report("display", Display.isCreated() && version != null,
            "platform " + LWJGLUtil.getPlatformName() + ", LWJGL " + Sys.getVersion() + ", " + renderer + ", OpenGL "
            + version + ", " + Display.getWidth() + " x " + Display.getHeight());
        drawFrame();
        int corner = pixelAt(2, 2);
        int middle = pixelAt(WIDTH / 2, HEIGHT / 2 - 20);
        report("frame", corner == 0xFF0000 && middle == 0x00FF00,
            String.format("corner %06x, triangle %06x", corner, middle));
        Display.update();
        Keyboard.create();
        Mouse.create();
        System.out.println("lwjgl2: ready at " + Display.getX() + " " + Display.getY());
        long end = System.currentTimeMillis() + seconds * 1000L;
        int frames = 0;
        while ( System.currentTimeMillis() < end && !Display.isCloseRequested() ) {
            drawFrame();
            Display.update();
            frames++;
            while ( Keyboard.next() ) {
                System.out.println("lwjgl2: key " + Keyboard.getEventKey() + " " + Keyboard.getKeyName(Keyboard.getEventKey())
                    + (Keyboard.getEventKeyState() ? " down" : " up") + " char " + (int)Keyboard.getEventCharacter());
            }
            while ( Mouse.next() ) {
                if ( Mouse.getEventButton() >= 0 )
                    System.out.println("lwjgl2: button " + Mouse.getEventButton() + (Mouse.getEventButtonState() ? " down" : " up")
                        + " at " + Mouse.getEventX() + " " + Mouse.getEventY());
                else if ( Mouse.getEventDWheel() != 0 )
                    System.out.println("lwjgl2: wheel " + Mouse.getEventDWheel());
            }
            Display.sync(60);
        }
        report("frames", frames > 10, frames + " frames in " + seconds + " s, active " + Display.isActive());
        Display.destroy();
    }

    static void sound() throws Exception {
        AL.create();
        int buffer = AL10.alGenBuffers();
        int source = AL10.alGenSources();
        int rate = 22050;
        ByteBuffer samples = ByteBuffer.allocateDirect(rate * 2 * 3).order(ByteOrder.nativeOrder());
        for ( int index = 0; index < rate * 3; index++ )
            samples.putShort((short)(Math.sin(2 * Math.PI * 440 * index / rate) * 12000));
        samples.flip();
        AL10.alBufferData(buffer, AL10.AL_FORMAT_MONO16, samples, rate);
        AL10.alSourcei(source, AL10.AL_BUFFER, buffer);
        AL10.alSourcePlay(source);
        System.out.println("lwjgl2: playing");
        Thread.sleep(300);
        int state = AL10.alGetSourcei(source, AL10.AL_SOURCE_STATE);
        int error = AL10.alGetError();
        String device = org.lwjgl.openal.ALC10.alcGetString(AL.getDevice(), org.lwjgl.openal.ALC10.ALC_DEVICE_SPECIFIER);
        Thread.sleep(2900);
        report("openal", state == AL10.AL_PLAYING && error == AL10.AL_NO_ERROR,
            "device " + device + ", state 0x" + Integer.toHexString(state) + ", error " + error);
        AL10.alDeleteSources(source);
        AL10.alDeleteBuffers(buffer);
        AL.destroy();
    }

    public static void main(String[] arguments) {
        int seconds = arguments.length > 0 ? Integer.parseInt(arguments[0]) : 5;
        try {
            display(seconds);
        } catch (Throwable problem) {
            report("display", false, problem.toString());
            problem.printStackTrace(System.out);
        }
        try {
            sound();
        } catch (Throwable problem) {
            report("openal", false, problem.toString());
            problem.printStackTrace(System.out);
        }
        System.out.println("lwjgl2: done");
    }
}
