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
 * lwjgltest: LWJGL's native libraries (/usr/local/lib/lwjgl/VERSION)
 * called as LWJGL's Java side calls them, without a Java VM: each JNI
 * function is found by its name and given what the VM would give.
 *
 *   lwjgltest [-v VERSION] MODE   VERSION 3.4.1 (the default) or 3.4.3
 *
 *   lwjgltest core   liblwjgl.so: the dynamic linker, libffi calls into
 *                    GLFW and the C library, closures called back from C
 *                    (GLFW's error callback, qsort's comparator, many at
 *                    once), memory; liblwjgl_stb.so: a PNG written and
 *                    read back; liblwjgl_tinyfd.so: its version
 *   lwjgltest gl     liblwjgl_opengl.so: GL calls through LWJGL's
 *                    per-thread function table in a GLFW window's
 *                    OpenGL 3.2 core context, a clear read back
 *   lwjgltest sdl    (3.4.3) SDL 3 through LWJGL's JNI.invoke* calls: the
 *                    video driver, a window with an OpenGL context, GL
 *                    calls through liblwjgl_opengl.so's table
 *   lwjgltest shaderc  (3.4.3) libshaderc.so compiles GLSL to SPIR-V,
 *                    libspirv-cross.so turns it back into GLSL
 *   lwjgltest vma    (3.4.3) liblwjgl_vma.so: an allocator on the Vulkan
 *                    loader's first device, a mapped buffer written
 *
 * Prints "lwjgltest: all N checks passed" when every check passed.
 */

#include <dlfcn.h>
#include <ffi.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <GLFW/glfw3.h>

#include "lwjgltest.h"

#define CLOSURE_COUNT 2000

static int checks;
static int failures;
char lwjgl_directory[128] = "/usr/local/lib/lwjgl/3.4.1";

void check(int passed, const char *what)
{
	checks++;
	if (!passed)
		failures++;
	printf("lwjgltest: %s %s\n", passed ? "ok  " : "FAIL", what);
}

void *library(const char *name)
{
	char path[256];
	void *handle;

	snprintf(path, sizeof path, "%s/%s", lwjgl_directory, name);
	handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	if (!handle)
		printf("lwjgltest: %s: %s\n", path, dlerror());
	return handle;
}

void *jni(void *handle, const char *name)
{
	void *address = dlsym(handle, name);
	if (!address) {
		printf("lwjgltest: no %s\n", name);
		exit(2);
	}
	return address;
}

/* --- liblwjgl.so: the JNI functions used --- */

typedef jlong (*NoArgumentsLong)(JNIEnv *, jclass);
typedef jlong (*DlopenFunction)(JNIEnv *, jclass, jlong, jint);
typedef jlong (*DlsymFunction)(JNIEnv *, jclass, jlong, jlong);
typedef jint (*DlcloseFunction)(JNIEnv *, jclass, jlong);
typedef jint (*LibraryPathFunction)(JNIEnv *, jclass, jlong, jlong, jint);
typedef jint (*PrepCifFunction)(JNIEnv *, jclass, jlong, jint, jint, jlong, jlong);
typedef void (*CallFunction)(JNIEnv *, jclass, jlong, jlong, jlong, jlong);
typedef jlong (*ClosureAllocFunction)(JNIEnv *, jclass, jlong, jlong);
typedef void (*ClosureFreeFunction)(JNIEnv *, jclass, jlong);
typedef jint (*PrepClosureFunction)(JNIEnv *, jclass, jlong, jlong, jlong, jlong, jlong);
typedef jint (*AbiFunction)(JNIEnv *, jclass);
typedef jlong (*MallocFunction)(JNIEnv *, jclass, jlong);
typedef jlong (*AlignedAllocFunction)(JNIEnv *, jclass, jlong, jlong);
typedef void (*FreeFunction)(JNIEnv *, jclass, jlong);

static struct {
	DlopenFunction dlopen;
	DlsymFunction dlsym;
	DlcloseFunction dlclose;
	LibraryPathFunction library_path;
	PrepCifFunction prep_cif;
	CallFunction call;
	ClosureAllocFunction closure_alloc;
	ClosureFreeFunction closure_free;
	PrepClosureFunction prep_closure;
	NoArgumentsLong closure_size;
	AbiFunction default_abi;
	ffi_type *type_void, *type_sint32, *type_pointer;
} lwjgl;

static void find_core_functions(void *core)
{
	lwjgl.dlopen = jni(core, "Java_org_lwjgl_system_linux_DynamicLinkLoader_ndlopen");
	lwjgl.dlsym = jni(core, "Java_org_lwjgl_system_linux_DynamicLinkLoader_ndlsym");
	lwjgl.dlclose = jni(core, "Java_org_lwjgl_system_linux_DynamicLinkLoader_ndlclose");
	lwjgl.library_path = jni(core, "Java_org_lwjgl_system_SharedLibraryUtil_getLibraryPath");
	lwjgl.prep_cif = jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1prep_1cif");
	lwjgl.call = jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1call");
	lwjgl.closure_alloc = jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1closure_1alloc");
	lwjgl.closure_free = jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1closure_1free");
	lwjgl.prep_closure = jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1prep_1closure_1loc");
	lwjgl.closure_size = jni(core, "Java_org_lwjgl_system_libffi_LibFFI_ffi_1get_1closure_1size");
	lwjgl.default_abi = jni(core, "Java_org_lwjgl_system_libffi_LibFFI_ffi_1get_1default_1abi");
	lwjgl.type_void = P(((NoArgumentsLong)jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1type_1void"))(0, 0));
	lwjgl.type_sint32 = P(((NoArgumentsLong)jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1type_1sint32"))(0, 0));
	lwjgl.type_pointer = P(((NoArgumentsLong)jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1type_1pointer"))(0, 0));
}

static int prepare(ffi_cif *cif, ffi_type *result, unsigned count, ffi_type **arguments)
{
	return lwjgl.prep_cif(0, 0, J(cif), lwjgl.default_abi(0, 0), (jint)count, J(result), J(arguments)) == FFI_OK;
}

/* --- Closures' handlers, as LWJGL's upcall handler would be --- */

static int reported_error;
static char reported_description[128];

/* GLFW's error callback: void (int code, const char *description). */
static void error_handler(ffi_cif *cif, void *result, void **arguments, void *user_data)
{
	(void)cif;
	(void)result;
	(void)user_data;
	reported_error = *(int *)arguments[0];
	snprintf(reported_description, sizeof reported_description, "%s", *(const char **)arguments[1]);
}

/* qsort's comparator: int (const void *, const void *), descending. */
static void compare_handler(ffi_cif *cif, void *result, void **arguments, void *user_data)
{
	const int *left = *(const int **)arguments[0];
	const int *right = *(const int **)arguments[1];
	(void)cif;
	(void)user_data;
	*(ffi_arg *)result = (ffi_arg)(*right > *left ? 1 : *right < *left ? -1 : 0);
}

/* int (int): its argument times the closure's own number. */
static void multiply_handler(ffi_cif *cif, void *result, void **arguments, void *user_data)
{
	(void)cif;
	*(ffi_arg *)result = (ffi_arg)(*(int *)arguments[0] * (int)(intptr_t)user_data);
}

static void test_core(void)
{
	void *core = library("liblwjgl.so");
	void *stb = library("liblwjgl_stb.so");
	void *tinyfd = library("liblwjgl_tinyfd.so");
	char path[512];
	jlong glfw, libc, function;
	ffi_cif no_arguments, two_arguments, four_arguments, one_argument, closure_cif, compare_cif, multiply_cif;
	ffi_type *argument_types[4];
	ffi_type *closure_types[2], *compare_types[2], *multiply_types[1];
	void *code;
	jlong closure;
	ffi_arg result;
	void *values[4];

	check(core && stb && tinyfd, "liblwjgl.so, liblwjgl_stb.so and liblwjgl_tinyfd.so load");
	if (!core || !stb || !tinyfd)
		return;
	find_core_functions(core);
	printf("lwjgltest: libffi %s\n",
	       (const char *)P(((NoArgumentsLong)jni(core, "Java_org_lwjgl_system_libffi_LibFFI_nffi_1get_1version"))(0, 0)));

	/* The dynamic linker as LWJGL's Library.loadNative uses it. */
	snprintf(path, sizeof path, "%s/libglfw.so", lwjgl_directory);
	glfw = lwjgl.dlopen(0, 0, J(path), RTLD_LAZY | RTLD_LOCAL);
	check(glfw != 0, "DynamicLinkLoader.dlopen: libglfw.so through its LWJGL name");
	if (!glfw)
		return;
	memset(path, 0, sizeof path);
	check(lwjgl.library_path(0, 0, glfw, J(path), (jint)sizeof path) > 0 && strstr(path, "libglfw") != NULL,
	      "SharedLibraryUtil.getLibraryPath names the file loaded");
	printf("lwjgltest: libglfw.so is %s\n", path);
	libc = lwjgl.dlopen(0, 0, J("libc.so"), RTLD_LAZY | RTLD_LOCAL);
	check(libc != 0, "DynamicLinkLoader.dlopen: the C library");

	/* A call with libffi: const char *glfwGetVersionString(void). */
	function = lwjgl.dlsym(0, 0, glfw, J("glfwGetVersionString"));
	check(function != 0, "DynamicLinkLoader.dlsym finds glfwGetVersionString");
	check(prepare(&no_arguments, lwjgl.type_pointer, 0, NULL), "ffi_prep_cif: const char *(void)");
	result = 0;
	lwjgl.call(0, 0, J(&no_arguments), function, J(&result), 0);
	check(result != 0 && strstr((const char *)P(result), "FreePascalOS") != NULL,
	      "ffi_call: glfwGetVersionString names the FreePascalOS platform");
	if (result)
		printf("lwjgltest: GLFW %s\n", (const char *)P(result));

	/* A closure GLFW calls back: the error callback, as LWJGL's
	   GLFWErrorCallback is made. */
	closure_types[0] = lwjgl.type_sint32;
	closure_types[1] = lwjgl.type_pointer;
	check(prepare(&closure_cif, lwjgl.type_void, 2, closure_types), "ffi_prep_cif: void (int, const char *)");
	code = NULL;
	closure = lwjgl.closure_alloc(0, 0, ((NoArgumentsLong)lwjgl.closure_size)(0, 0), J(&code));
	check(closure != 0 && code != NULL, "ffi_closure_alloc");
	check(code != P(closure), "the closure's code is not its writable memory (static trampolines)");
	check(lwjgl.prep_closure(0, 0, closure, J(&closure_cif), J(error_handler), 0, J(code)) == FFI_OK,
	      "ffi_prep_closure_loc");
	argument_types[0] = lwjgl.type_pointer;
	prepare(&one_argument, lwjgl.type_pointer, 1, argument_types);
	values[0] = &code;
	lwjgl.call(0, 0, J(&one_argument), lwjgl.dlsym(0, 0, glfw, J("glfwSetErrorCallback")), J(&result), J(values));
	{
		int hint = 0x7fff0001, value = 0;
		argument_types[0] = lwjgl.type_sint32;
		argument_types[1] = lwjgl.type_sint32;
		prepare(&two_arguments, lwjgl.type_void, 2, argument_types);
		values[0] = &hint;
		values[1] = &value;
		lwjgl.call(0, 0, J(&two_arguments), lwjgl.dlsym(0, 0, glfw, J("glfwInitHint")), J(&result), J(values));
	}
	check(reported_error == GLFW_INVALID_ENUM, "GLFW calls the closure back with GLFW_INVALID_ENUM");
	printf("lwjgltest: error callback: 0x%x %s\n", reported_error, reported_description);
	values[0] = &(void *){NULL};
	lwjgl.call(0, 0, J(&one_argument), lwjgl.dlsym(0, 0, glfw, J("glfwSetErrorCallback")), J(&result), J(values));
	lwjgl.closure_free(0, 0, closure);

	/* qsort with a closure comparator. */
	{
		int numbers[8] = {5, 3, 9, 1, 7, 2, 8, 4};
		void *base = numbers, *comparator = NULL;
		size_t count = 8, size = sizeof(int);
		jlong compare;
		int sorted = 1, index;

		compare_types[0] = lwjgl.type_pointer;
		compare_types[1] = lwjgl.type_pointer;
		prepare(&compare_cif, lwjgl.type_sint32, 2, compare_types);
		compare = lwjgl.closure_alloc(0, 0, ((NoArgumentsLong)lwjgl.closure_size)(0, 0), J(&comparator));
		lwjgl.prep_closure(0, 0, compare, J(&compare_cif), J(compare_handler), 0, J(comparator));
		argument_types[0] = lwjgl.type_pointer;
		argument_types[1] = lwjgl.type_pointer;
		argument_types[2] = lwjgl.type_pointer;
		argument_types[3] = lwjgl.type_pointer;
		prepare(&four_arguments, lwjgl.type_void, 4, argument_types);
		values[0] = &base;
		values[1] = &count;
		values[2] = &size;
		values[3] = &comparator;
		lwjgl.call(0, 0, J(&four_arguments), lwjgl.dlsym(0, 0, libc, J("qsort")), J(&result), J(values));
		for (index = 0; index < 8; index++)
			if (numbers[index] != 9 - index - (index >= 3))
				sorted = 0;
		check(sorted, "qsort, called with libffi, sorts with a closure comparator");
		lwjgl.closure_free(0, 0, compare);
	}

	/* Many closures at once: several pages of trampolines. */
	{
		static jlong closures[CLOSURE_COUNT];
		static void *codes[CLOSURE_COUNT];
		int index, right = 0;

		multiply_types[0] = lwjgl.type_sint32;
		prepare(&multiply_cif, lwjgl.type_sint32, 1, multiply_types);
		for (index = 0; index < CLOSURE_COUNT; index++) {
			closures[index] = lwjgl.closure_alloc(0, 0, ((NoArgumentsLong)lwjgl.closure_size)(0, 0), J(&codes[index]));
			if (!closures[index] ||
			    lwjgl.prep_closure(0, 0, closures[index], J(&multiply_cif), J(multiply_handler),
					       (jlong)(index + 1), J(codes[index])) != FFI_OK)
				break;
		}
		check(index == CLOSURE_COUNT, "2000 closures made");
		for (index = 0; index < CLOSURE_COUNT && closures[index]; index++)
			if (((int (*)(int))codes[index])(3) == 3 * (index + 1))
				right++;
		check(right == CLOSURE_COUNT, "each of them calls its own handler with its own data");
		for (index = 0; index < CLOSURE_COUNT && closures[index]; index++)
			lwjgl.closure_free(0, 0, closures[index]);
	}
	lwjgl.dlclose(0, 0, glfw);
	lwjgl.dlclose(0, 0, libc);

	/* Memory as -Dorg.lwjgl.system.allocator=system allocates it. */
	{
		MallocFunction allocate = jni(core, "Java_org_lwjgl_system_libc_LibCStdlib_nmalloc");
		AlignedAllocFunction aligned = jni(core, "Java_org_lwjgl_system_libc_LibCStdlib_naligned_1alloc");
		FreeFunction release = jni(core, "Java_org_lwjgl_system_libc_LibCStdlib_nfree");
		jlong first = allocate(0, 0, 1 << 20), second = aligned(0, 0, 4096, 8192);

		check(first != 0 && second != 0 && (second & 4095) == 0, "LibCStdlib.malloc and aligned_alloc");
		if (first)
			memset(P(first), 0x5a, 1 << 20);
		release(0, 0, first);
		release(0, 0, second);
	}

	/* stb: a picture written as PNG and loaded again. */
	{
		typedef jint (*WritePng)(JNIEnv *, jclass, jlong, jint, jint, jint, jlong, jint);
		typedef jlong (*LoadImage)(JNIEnv *, jclass, jlong, jlong, jlong, jlong, jint);
		typedef void (*FreeImage)(JNIEnv *, jclass, jlong);
		typedef void (*SetupMalloc)(JNIEnv *, jclass, jlong, jlong, jlong, jlong, jlong, jlong);
		SetupMalloc setup_malloc = jni(stb, "Java_org_lwjgl_stb_LibSTB_setupMalloc");
		WritePng write_png = jni(stb, "Java_org_lwjgl_stb_STBImageWrite_nstbi_1write_1png");
		LoadImage load = jni(stb, "Java_org_lwjgl_stb_STBImage_nstbi_1load__JJJJI");
		FreeImage free_image = jni(stb, "Java_org_lwjgl_stb_STBImage_nstbi_1image_1free");
		unsigned char picture[16 * 16 * 4];
		const char *file = "/tmp/lwjgltest.png";
		int width = 0, height = 0, channels = 0, index;
		jlong loaded;

		/* What LibSTB's static initializer does: stb allocates with
		   the allocator MemoryUtil uses. */
		setup_malloc(0, 0, J(malloc), J(calloc), J(realloc), J(free), J(aligned_alloc), J(free));
		for (index = 0; index < 16 * 16; index++) {
			picture[index * 4] = (unsigned char)(index * 16);
			picture[index * 4 + 1] = (unsigned char)index;
			picture[index * 4 + 2] = (unsigned char)(255 - index);
			picture[index * 4 + 3] = 255;
		}
		check(write_png(0, 0, J(file), 16, 16, 4, J(picture), 16 * 4) != 0, "STBImageWrite.stbi_write_png");
		loaded = load(0, 0, J(file), J(&width), J(&height), J(&channels), 4);
		check(loaded != 0 && width == 16 && height == 16 && channels == 4 &&
			      memcmp(P(loaded), picture, sizeof picture) == 0,
		      "STBImage.stbi_load reads the same 16x16 picture back");
		if (loaded)
			free_image(0, 0, loaded);
		unlink(file);
	}

	/* tinyfiledialogs: its version, a global it keeps. */
	{
		typedef jlong (*GlobalChar)(JNIEnv *, jclass, jlong);
		GlobalChar global = jni(tinyfd, "Java_org_lwjgl_util_tinyfd_TinyFileDialogs_ntinyfd_1getGlobalChar");
		jlong version = global(0, 0, J("tinyfd_version"));
		check(version != 0 && *(const char *)P(version) != 0, "tinyfd_getGlobalChar(tinyfd_version)");
		if (version)
			printf("lwjgltest: tinyfiledialogs %s\n", (const char *)P(version));
	}
}

/* --- liblwjgl_opengl.so --- */

/* The indexes of GLCapabilities' function table the generated code uses
   (org_lwjgl_opengl_GL11C.c). */
enum {
	GL_FUNCTION_CLEAR = 12,
	GL_FUNCTION_CLEAR_COLOR = 14,
	GL_FUNCTION_GET_INTEGER = 96,
	GL_FUNCTION_GET_STRING = 111,
	GL_FUNCTION_READ_PIXELS = 233,
	GL_FUNCTION_COUNT = 256
};

/* GL calls through liblwjgl_opengl.so, in the current context: what
   GL.createCapabilities and ThreadLocalUtil set up, the thread's JNIEnv
   carrying the context's functions in reserved3 (from get_function). */
void check_gl_clear(void *opengl, void *(*get_function)(const char *))
{
	struct JNINativeInterface_ interface;
	JNIEnv environment = &interface;
	void *functions[GL_FUNCTION_COUNT];
	unsigned char pixel[4] = {0, 0, 0, 0};
	jint major = 0;
	jlong version;

	memset(&interface, 0, sizeof interface);
	memset(functions, 0, sizeof functions);
	functions[GL_FUNCTION_CLEAR] = get_function("glClear");
	functions[GL_FUNCTION_CLEAR_COLOR] = get_function("glClearColor");
	functions[GL_FUNCTION_GET_INTEGER] = get_function("glGetIntegerv");
	functions[GL_FUNCTION_GET_STRING] = get_function("glGetString");
	functions[GL_FUNCTION_READ_PIXELS] = get_function("glReadPixels");
	interface.reserved3 = functions;

	version = ((jlong (*)(JNIEnv *, jclass, jint))jni(opengl, "Java_org_lwjgl_opengl_GL11C_nglGetString"))(
		&environment, 0, 0x1F02 /* GL_VERSION */);
	check(version != 0, "GL11C.glGetString(GL_VERSION)");
	if (version)
		printf("lwjgltest: OpenGL %s\n", (const char *)P(version));
	((void (*)(JNIEnv *, jclass, jint, jlong))jni(opengl, "Java_org_lwjgl_opengl_GL11C_nglGetIntegerv__IJ"))(
		&environment, 0, 0x821B /* GL_MAJOR_VERSION */, J(&major));
	check(major >= 3, "GL11C.glGetIntegerv(GL_MAJOR_VERSION) is 3 or more");
	((void (*)(JNIEnv *, jclass, jfloat, jfloat, jfloat, jfloat))jni(opengl, "Java_org_lwjgl_opengl_GL11C_glClearColor"))(
		&environment, 0, 0.25f, 0.5f, 0.75f, 1.0f);
	((void (*)(JNIEnv *, jclass, jint))jni(opengl, "Java_org_lwjgl_opengl_GL11C_glClear"))(
		&environment, 0, 0x4000 /* GL_COLOR_BUFFER_BIT */);
	((void (*)(JNIEnv *, jclass, jint, jint, jint, jint, jint, jint, jlong))jni(
		opengl, "Java_org_lwjgl_opengl_GL11C_nglReadPixels__IIIIIIJ"))(
		&environment, 0, 32, 32, 1, 1, 0x1908 /* GL_RGBA */, 0x1401 /* GL_UNSIGNED_BYTE */, J(pixel));
	printf("lwjgltest: cleared pixel %u %u %u\n", pixel[0], pixel[1], pixel[2]);
	check(abs(pixel[0] - 64) <= 1 && abs(pixel[1] - 128) <= 1 && abs(pixel[2] - 191) <= 1,
	      "GL11C.glClearColor, glClear and glReadPixels: the colour cleared is read back");
}

static void *glfw_function(const char *name)
{
	return (void *)glfwGetProcAddress(name);
}

static void test_gl(void)
{
	void *opengl = library("liblwjgl_opengl.so");
	GLFWwindow *window;

	check(opengl != NULL, "liblwjgl_opengl.so loads");
	if (!opengl)
		return;
	if (!glfwInit()) {
		check(0, "glfwInit");
		return;
	}
	glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR, 3);
	glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 2);
	glfwWindowHint(GLFW_OPENGL_PROFILE, GLFW_OPENGL_CORE_PROFILE);
	glfwWindowHint(GLFW_OPENGL_FORWARD_COMPAT, GLFW_TRUE);
	window = glfwCreateWindow(64, 64, "lwjgltest", NULL, NULL);
	check(window != NULL, "an OpenGL 3.2 core window");
	if (!window) {
		glfwTerminate();
		return;
	}
	glfwMakeContextCurrent(window);
	check_gl_clear(opengl, glfw_function);
	glfwSwapBuffers(window);
	glfwDestroyWindow(window);
	glfwTerminate();
}

int main(int argc, char **argv)
{
	const char *mode;
	int first = 1;

	setvbuf(stdout, NULL, _IOLBF, 0);
	if (argc > 2 && strcmp(argv[1], "-v") == 0) {
		snprintf(lwjgl_directory, sizeof lwjgl_directory, "/usr/local/lib/lwjgl/%s", argv[2]);
		first = 3;
	}
	mode = argc > first ? argv[first] : "core";
	if (strcmp(mode, "core") == 0)
		test_core();
	else if (strcmp(mode, "gl") == 0)
		test_gl();
	else if (strcmp(mode, "sdl") == 0)
		test_sdl();
	else if (strcmp(mode, "shaderc") == 0)
		test_shaderc();
	else if (strcmp(mode, "vma") == 0)
		test_vma();
	else {
		fprintf(stderr, "usage: lwjgltest [-v VERSION] core|gl|sdl|shaderc|vma\n");
		return 2;
	}
	if (failures) {
		printf("lwjgltest: %d of %d checks failed\n", failures, checks);
		return 1;
	}
	printf("lwjgltest: all %d checks passed\n", checks);
	return 0;
}
