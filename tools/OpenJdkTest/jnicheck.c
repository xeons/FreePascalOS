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
 * The native half of JdkCheck's jni check (libjnicheck.so): calls from
 * Java, a direct buffer's memory, and calls back into Java (as LWJGL's
 * natives do).
 */

#include <jni.h>

JNIEXPORT jint JNICALL Java_JdkCheck_add(JNIEnv *env, jclass type, jint a, jint b) {
	(void)env;
	(void)type;
	return a + b;
}

JNIEXPORT jlong JNICALL Java_JdkCheck_sumDirectBuffer(JNIEnv *env, jclass type, jobject buffer) {
	(void)type;
	signed char *bytes = (*env)->GetDirectBufferAddress(env, buffer);
	jlong length = (*env)->GetDirectBufferCapacity(env, buffer);
	if (!bytes || length < 0)
		return -1;
	jlong sum = 0;
	for (jlong i = 0; i < length; i++)
		sum += bytes[i];
	return sum;
}

JNIEXPORT jint JNICALL Java_JdkCheck_callBack(JNIEnv *env, jclass type, jobject runnable) {
	(void)type;
	jclass runnable_class = (*env)->GetObjectClass(env, runnable);
	jmethodID run = (*env)->GetMethodID(env, runnable_class, "run", "()V");
	if (!run)
		return -1;
	jint calls = 0;
	for (int i = 0; i < 3; i++) {
		(*env)->CallVoidMethod(env, runnable, run);
		if ((*env)->ExceptionCheck(env))
			return -2;
		calls++;
	}
	return calls;
}
