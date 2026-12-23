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

// LWJGL 3.2 on Java 8 as Minecraft 1.14 to 1.18 use it (scripts/
// test-game-libraries.py, GAME_TESTS=lwjgl322, runs it with LWJGL 3.2.2's
// jars from Maven Central): a GLFW window with an OpenGL 3.2 core
// context (Minecraft's), GL.createCapabilities through LWJGL's own
// function provider, a cleared frame read back, a key callback (a
// dyncall closure) called for a key, and OpenAL's default device
// opened. Each check prints "CHECK lwjgl3-NAME ok|FAILED ...".
//
//     java -Dos.name=Linux -Dorg.lwjgl.librarypath=DIR -cp JARS:. Lwjgl3Check [SECONDS]

import java.nio.ByteBuffer;

import org.lwjgl.BufferUtils;
import org.lwjgl.Version;
import org.lwjgl.glfw.GLFW;
import org.lwjgl.glfw.GLFWErrorCallback;
import org.lwjgl.glfw.GLFWKeyCallback;
import org.lwjgl.openal.AL;
import org.lwjgl.openal.AL10;
import org.lwjgl.openal.ALC;
import org.lwjgl.openal.ALC10;
import org.lwjgl.openal.ALCCapabilities;
import org.lwjgl.opengl.GL;
import org.lwjgl.opengl.GL11;

public class Lwjgl3Check {
    static volatile int keys;

    static void report(String name, boolean passed, String detail) {
        System.out.println("CHECK lwjgl3-" + name + (passed ? " ok " : " FAILED ") + detail);
        System.out.flush();
    }

    static void window(int seconds) {
        GLFWErrorCallback.createPrint(System.out).set();
        if ( !GLFW.glfwInit() ) {
            report("window", false, "glfwInit failed");
            return;
        }
        GLFW.glfwWindowHint(GLFW.GLFW_CONTEXT_VERSION_MAJOR, 3);
        GLFW.glfwWindowHint(GLFW.GLFW_CONTEXT_VERSION_MINOR, 2);
        GLFW.glfwWindowHint(GLFW.GLFW_OPENGL_PROFILE, GLFW.GLFW_OPENGL_CORE_PROFILE);
        GLFW.glfwWindowHint(GLFW.GLFW_OPENGL_FORWARD_COMPAT, GLFW.GLFW_TRUE);
        long window = GLFW.glfwCreateWindow(320, 240, "LWJGL 3.2 check", 0, 0);
        report("window", window != 0, "LWJGL " + Version.getVersion() + ", GLFW " + GLFW.glfwGetVersionString());
        if ( window == 0 )
            return;
        GLFW.glfwMakeContextCurrent(window);
        GL.createCapabilities();
        String version = GL11.glGetString(GL11.GL_VERSION);
        report("capabilities", version != null && GL.getCapabilities().OpenGL32,
            GL11.glGetString(GL11.GL_RENDERER) + ", OpenGL " + version);
        GLFWKeyCallback callback = GLFWKeyCallback.create((handle, key, scancode, action, mods) -> {
            if ( action == GLFW.GLFW_PRESS ) {
                keys++;
                System.out.println("lwjgl3: key " + key + " scancode " + scancode);
            }
        });
        GLFW.glfwSetKeyCallback(window, callback);
        GL11.glClearColor(0f, 0f, 1f, 1f);
        GL11.glClear(GL11.GL_COLOR_BUFFER_BIT);
        ByteBuffer pixel = BufferUtils.createByteBuffer(4);
        GL11.glReadPixels(10, 10, 1, 1, GL11.GL_RGBA, GL11.GL_UNSIGNED_BYTE, pixel);
        int colour = ((pixel.get(0) & 0xFF) << 16) | ((pixel.get(1) & 0xFF) << 8) | (pixel.get(2) & 0xFF);
        report("frame", colour == 0x0000FF, String.format("pixel %06x", colour));
        GLFW.glfwSwapBuffers(window);
        System.out.println("lwjgl3: ready");
        long end = System.currentTimeMillis() + seconds * 1000L;
        int frames = 0;
        while ( System.currentTimeMillis() < end && !GLFW.glfwWindowShouldClose(window) ) {
            GL11.glClear(GL11.GL_COLOR_BUFFER_BIT);
            GLFW.glfwSwapBuffers(window);
            GLFW.glfwPollEvents();
            frames++;
        }
        report("frames", frames > 10, frames + " frames, " + keys + " keys through the callback");
        GLFW.glfwDestroyWindow(window);
        callback.free();
        GLFW.glfwTerminate();
    }

    static void sound() {
        long device = ALC10.alcOpenDevice((ByteBuffer)null);
        if ( device == 0 ) {
            report("openal", false, "no device");
            return;
        }
        ALCCapabilities capabilities = ALC.createCapabilities(device);
        long context = ALC10.alcCreateContext(device, (int[])null);
        ALC10.alcMakeContextCurrent(context);
        AL.createCapabilities(capabilities);
        int source = AL10.alGenSources();
        report("openal", source != 0 && AL10.alGetError() == AL10.AL_NO_ERROR,
            ALC10.alcGetString(device, ALC10.ALC_DEVICE_SPECIFIER));
        AL10.alDeleteSources(source);
        ALC10.alcMakeContextCurrent(0);
        ALC10.alcDestroyContext(context);
        ALC10.alcCloseDevice(device);
    }

    public static void main(String[] arguments) {
        int seconds = arguments.length > 0 ? Integer.parseInt(arguments[0]) : 5;
        try {
            window(seconds);
        } catch (Throwable problem) {
            report("window", false, problem.toString());
            problem.printStackTrace(System.out);
        }
        try {
            sound();
        } catch (Throwable problem) {
            report("openal", false, problem.toString());
            problem.printStackTrace(System.out);
        }
        System.out.println("lwjgl3: done");
    }
}
