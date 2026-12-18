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
 * LWJGL's Java side on the system's JDK, as games use it: liblwjgl.so
 * loaded from org.lwjgl.librarypath, native memory (MemoryUtil, the
 * MemoryStack), a C function found with dlsym and called (through FFM
 * on Java 25 with LWJGL 3.4.3), and a Java method called back from C
 * (a libffi closure). Run with -Dos.name=Linux as the launcher does.
 * Prints "CHECK lwjgl ok ..." or "CHECK lwjgl FAILED ...".
 */

import java.lang.invoke.MethodHandles;
import java.nio.ByteBuffer;
import java.nio.IntBuffer;

import org.lwjgl.Version;
import org.lwjgl.system.Callback;
import org.lwjgl.system.CallbackI;
import org.lwjgl.system.JNI;
import org.lwjgl.system.Library;
import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.MemoryUtil;
import org.lwjgl.system.Platform;
import org.lwjgl.system.SharedLibrary;

import static org.lwjgl.system.APIUtil.apiClosureRet;
import static org.lwjgl.system.APIUtil.apiCreateCIF;
import static org.lwjgl.system.libffi.LibFFI.ffi_type_sint32;

public class LwjglCheck {
    /* int (*)(int): doubles its argument in Java. */
    @FunctionalInterface
    public interface Doubler extends CallbackI {
        Callback.Descriptor DESCRIPTOR = new Callback.Descriptor(Doubler.class, MethodHandles.lookup(),
                apiCreateCIF(ffi_type_sint32, ffi_type_sint32));

        @Override
        default Callback.Descriptor getDescriptor() {
            return DESCRIPTOR;
        }

        @Override
        default void callback(long ret, long args) {
            int value = MemoryUtil.memGetInt(MemoryUtil.memGetAddress(args));
            apiClosureRet(ret, invoke(value));
        }

        int invoke(int value);
    }

    public static void main(String[] arguments) {
        try {
            String report = run();
            System.out.println("CHECK lwjgl ok " + report);
        } catch (Throwable failure) {
            System.out.println("CHECK lwjgl FAILED " + failure);
            failure.printStackTrace(System.out);
        }
    }

    static String run() {
        String version = Version.getVersion();
        if (Platform.get() != Platform.LINUX) {
            throw new IllegalStateException("platform " + Platform.get());
        }

        // Native memory: the C library's allocator and the thread's stack.
        ByteBuffer block = MemoryUtil.memAlloc(4096);
        MemoryUtil.memSet(block, 0x5A);
        long sum = 0;
        for (int i = 0; i < block.capacity(); i++) {
            sum += block.get(i);
        }
        MemoryUtil.memFree(block);
        if (sum != 0x5AL * 4096) {
            throw new IllegalStateException("memSet sum " + sum);
        }
        int stackTotal;
        try (MemoryStack stack = MemoryStack.stackPush()) {
            IntBuffer numbers = stack.mallocInt(16);
            for (int i = 0; i < 16; i++) {
                numbers.put(i, i * i);
            }
            stackTotal = 0;
            for (int i = 0; i < 16; i++) {
                stackTotal += numbers.get(i);
            }
        }
        if (stackTotal != 1240) {
            throw new IllegalStateException("stack total " + stackTotal);
        }

        // A C function by dlsym, called with a pointer.
        long length;
        try (SharedLibrary libc = Library.loadNative(LwjglCheck.class, "org.lwjgl", "libc.so")) {
            long strlen = libc.getFunctionAddress("strlen");
            if (strlen == 0) {
                throw new IllegalStateException("no strlen in " + libc.getPath());
            }
            ByteBuffer text = MemoryUtil.memUTF8("seventeen letters");
            length = JNI.invokePP(MemoryUtil.memAddress(text), strlen);
            MemoryUtil.memFree(text);
        }
        if (length != 17) {
            throw new IllegalStateException("strlen " + length);
        }

        // C calling Java: a closure called through its address.
        Doubler doubler = value -> value * 2;
        long closure = doubler.address();
        int doubled = JNI.invokeI(21, closure);
        Callback.free(closure);
        if (doubled != 42) {
            throw new IllegalStateException("closure returned " + doubled);
        }
        return "LWJGL " + version + ", memory " + sum + ", stack " + stackTotal + ", strlen " + length
                + ", closure " + doubled;
    }
}
