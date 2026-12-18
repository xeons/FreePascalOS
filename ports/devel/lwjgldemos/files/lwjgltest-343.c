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
 * lwjgltest's checks of the natives LWJGL 3.4.3's bindings use for
 * Minecraft 26.3 and later: SDL 3 (called as LWJGL's generated SDL
 * classes call it, through liblwjgl.so's JNI.invoke* functions), shaderc
 * and SPIRV-Cross (pure Java bindings: LWJGL finds their functions in the
 * libraries and calls them), and liblwjgl_vma.so on the Vulkan loader.
 */

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <vulkan/vulkan.h>

#include "lwjgltest.h"

/* The settings LWJGL's generated org_lwjgl_util_vma_Vma.cpp compiles
   vk_mem_alloc.h with: the structures must match liblwjgl_vma.so's. */
#define VMA_STATIC_VULKAN_FUNCTIONS 0
#define VMA_DYNAMIC_VULKAN_FUNCTIONS 0
#define VMA_VULKAN_VERSION 1004000
#define VMA_DEDICATED_ALLOCATION 1
#define VMA_BIND_MEMORY2 1
#define VMA_GET_PHYSICAL_DEVICE_PROPERTIES2 1
#define VMA_MEMORY_BUDGET 1
#define VMA_BUFFER_DEVICE_ADDRESS 1
#define VMA_MEMORY_PRIORITY 1
#define VMA_KHR_MAINTENANCE4 1
#define VMA_KHR_MAINTENANCE5 1
#define VMA_EXTERNAL_MEMORY 1
#include "vk_mem_alloc.h"

/* LWJGL's DynamicLinkLoader, as Library.loadNative uses it. */
typedef jlong (*DlopenFunction)(JNIEnv *, jclass, jlong, jint);
typedef jlong (*DlsymFunction)(JNIEnv *, jclass, jlong, jlong);

static DlopenFunction loader_dlopen;
static DlsymFunction loader_dlsym;

/* liblwjgl.so's loader functions, and one of the bundled libraries of
   lwjgl_directory opened with them; 0 if it is not there. */
static jlong open_bundled(void *core, const char *name)
{
	char path[256];
	jlong handle;

	loader_dlopen = jni(core, "Java_org_lwjgl_system_linux_DynamicLinkLoader_ndlopen");
	loader_dlsym = jni(core, "Java_org_lwjgl_system_linux_DynamicLinkLoader_ndlsym");
	snprintf(path, sizeof path, "%s/%s", lwjgl_directory, name);
	handle = loader_dlopen(0, 0, J(path), RTLD_LAZY | RTLD_LOCAL);
	if (!handle)
		printf("lwjgltest: %s: %s\n", path, dlerror());
	return handle;
}

/* A function LWJGL's binding would find (apiGetFunctionAddress). */
static jlong function_of(jlong handle, const char *name)
{
	jlong address = loader_dlsym(0, 0, handle, J(name));
	if (!address)
		printf("lwjgltest: no %s\n", name);
	return address;
}

/* --- SDL 3 through JNI.invoke* --- */

#define SDL_INIT_VIDEO 0x20u
#define SDL_WINDOW_OPENGL 0x2u

static struct {
	jboolean (*invoke_z_i)(JNIEnv *, jclass, jint, jlong);
	jlong (*invoke_p)(JNIEnv *, jclass, jlong);
	jlong (*invoke_pp)(JNIEnv *, jclass, jlong, jlong);
	jlong (*invoke_pjp)(JNIEnv *, jclass, jlong, jint, jint, jlong, jlong);
	jboolean (*invoke_pz)(JNIEnv *, jclass, jlong, jlong);
	jboolean (*invoke_ppz)(JNIEnv *, jclass, jlong, jlong, jlong);
	void (*invoke_pv)(JNIEnv *, jclass, jlong, jlong);
	void (*invoke_v)(JNIEnv *, jclass, jlong);
	jlong get_proc_address;
} sdl;

/* SDL_GL_GetProcAddress, as LWJGL's GL.create(SDL_GL_GetProcAddress) uses it. */
static void *sdl_function(const char *name)
{
	return P(sdl.invoke_pp(0, 0, J(name), sdl.get_proc_address));
}

void test_sdl(void)
{
	void *core = library("liblwjgl.so");
	void *opengl = library("liblwjgl_opengl.so");
	jlong handle, window, context;
	const char *driver;

	check(core && opengl, "liblwjgl.so and liblwjgl_opengl.so load");
	if (!core || !opengl)
		return;
	handle = open_bundled(core, "libSDL3.so");
	check(handle != 0, "DynamicLinkLoader.dlopen: libSDL3.so through its LWJGL name");
	if (!handle)
		return;
	sdl.invoke_z_i = jni(core, "Java_org_lwjgl_system_JNI_invokeZ__IJ");
	sdl.invoke_p = jni(core, "Java_org_lwjgl_system_JNI_invokeP__J");
	sdl.invoke_pp = jni(core, "Java_org_lwjgl_system_JNI_invokePP__JJ");
	sdl.invoke_pjp = jni(core, "Java_org_lwjgl_system_JNI_invokePJP__JIIJJ");
	sdl.invoke_pz = jni(core, "Java_org_lwjgl_system_JNI_invokePZ__JJ");
	sdl.invoke_ppz = jni(core, "Java_org_lwjgl_system_JNI_invokePPZ__JJJ");
	sdl.invoke_pv = jni(core, "Java_org_lwjgl_system_JNI_invokePV__JJ");
	sdl.invoke_v = jni(core, "Java_org_lwjgl_system_JNI_invokeV__J");
	sdl.get_proc_address = function_of(handle, "SDL_GL_GetProcAddress");

	check(sdl.invoke_z_i(0, 0, (jint)SDL_INIT_VIDEO, function_of(handle, "SDL_Init")) != 0,
	      "SDLInit.SDL_Init(SDL_INIT_VIDEO)");
	driver = P(sdl.invoke_p(0, 0, function_of(handle, "SDL_GetCurrentVideoDriver")));
	printf("lwjgltest: SDL video driver %s\n", driver ? driver : "(none)");
	check(driver != NULL && strcmp(driver, "freepascalos") == 0, "SDL_GetCurrentVideoDriver: the display server's");

	window = sdl.invoke_pjp(0, 0, J("lwjgltest SDL"), 64, 64, SDL_WINDOW_OPENGL,
				function_of(handle, "SDL_CreateWindow"));
	check(window != 0, "SDLVideo.SDL_CreateWindow with SDL_WINDOW_OPENGL");
	if (!window)
		return;
	context = sdl.invoke_pp(0, 0, window, function_of(handle, "SDL_GL_CreateContext"));
	check(context != 0, "SDL_GL_CreateContext");
	if (context) {
		check(sdl.invoke_ppz(0, 0, window, context, function_of(handle, "SDL_GL_MakeCurrent")) != 0,
		      "SDL_GL_MakeCurrent");
		check_gl_clear(opengl, sdl_function);
		check(sdl.invoke_pz(0, 0, window, function_of(handle, "SDL_GL_SwapWindow")) != 0, "SDL_GL_SwapWindow");
		sdl.invoke_pz(0, 0, context, function_of(handle, "SDL_GL_DestroyContext"));
	}
	sdl.invoke_pv(0, 0, window, function_of(handle, "SDL_DestroyWindow"));
	sdl.invoke_v(0, 0, function_of(handle, "SDL_Quit"));
}

/* --- shaderc and SPIRV-Cross --- */

#define SHADERC_VERTEX_SHADER 0
#define SPVC_BACKEND_GLSL 1
#define SPVC_CAPTURE_MODE_TAKE_OWNERSHIP 1

void test_shaderc(void)
{
	static const char source[] = "#version 450\n"
				     "layout(location = 0) in vec2 place;\n"
				     "layout(location = 0) out vec2 texture_place;\n"
				     "void main() {\n"
				     "    texture_place = place * 0.5 + 0.5;\n"
				     "    gl_Position = vec4(place, 0.0, 1.0);\n"
				     "}\n";
	void *core = library("liblwjgl.so");
	jlong shaderc, spvc;
	void *compiler, *options, *result;
	const uint32_t *words;
	size_t length;
	int status;

	check(core != NULL, "liblwjgl.so loads");
	if (!core)
		return;
	shaderc = open_bundled(core, "libshaderc.so");
	spvc = open_bundled(core, "libspirv-cross.so");
	check(shaderc != 0 && spvc != 0, "libshaderc.so and libspirv-cross.so through their LWJGL names");
	if (!shaderc || !spvc)
		return;

	compiler = ((void *(*)(void))P(function_of(shaderc, "shaderc_compiler_initialize")))();
	options = ((void *(*)(void))P(function_of(shaderc, "shaderc_compile_options_initialize")))();
	check(compiler != NULL && options != NULL, "shaderc_compiler_initialize and shaderc_compile_options_initialize");
	result = ((void *(*)(void *, const char *, size_t, int, const char *, const char *, void *))P(
		function_of(shaderc, "shaderc_compile_into_spv")))(compiler, source, sizeof source - 1,
								    SHADERC_VERTEX_SHADER, "lwjgltest.vert", "main",
								    options);
	status = ((int (*)(void *))P(function_of(shaderc, "shaderc_result_get_compilation_status")))(result);
	length = ((size_t (*)(void *))P(function_of(shaderc, "shaderc_result_get_length")))(result);
	words = ((const uint32_t *(*)(void *))P(function_of(shaderc, "shaderc_result_get_bytes")))(result);
	if (status != 0)
		printf("lwjgltest: shaderc: %s\n",
		       ((const char *(*)(void *))P(function_of(shaderc, "shaderc_result_get_error_message")))(result));
	printf("lwjgltest: shaderc: status %d, %zu bytes of SPIR-V\n", status, length);
	check(status == 0 && length > 20 && length % 4 == 0 && words[0] == 0x07230203,
	      "shaderc_compile_into_spv: a vertex shader to SPIR-V (its magic number first)");

	if (status == 0 && length > 20) {
		void *context = NULL, *parsed = NULL, *cross = NULL;
		const char *glsl = NULL;
		int parse_status, compile_status;

		check(((int (*)(void **))P(function_of(spvc, "spvc_context_create")))(&context) == 0,
		      "spvc_context_create");
		parse_status = ((int (*)(void *, const uint32_t *, size_t, void **))P(
			function_of(spvc, "spvc_context_parse_spirv")))(context, words, length / 4, &parsed);
		check(parse_status == 0, "spvc_context_parse_spirv reads shaderc's SPIR-V");
		if (parse_status == 0 &&
		    ((int (*)(void *, int, void *, int, void **))P(function_of(spvc, "spvc_context_create_compiler")))(
			    context, SPVC_BACKEND_GLSL, parsed, SPVC_CAPTURE_MODE_TAKE_OWNERSHIP, &cross) == 0) {
			compile_status = ((int (*)(void *, const char **))P(function_of(spvc, "spvc_compiler_compile")))(
				cross, &glsl);
			check(compile_status == 0 && glsl != NULL && strstr(glsl, "void main()") != NULL &&
				      strstr(glsl, "gl_Position") != NULL,
			      "spvc_compiler_compile: GLSL again, with main and gl_Position");
			if (glsl)
				printf("lwjgltest: SPIRV-Cross wrote %zu characters of GLSL\n", strlen(glsl));
		} else
			check(0, "spvc_context_create_compiler for GLSL");
		((void (*)(void *))P(function_of(spvc, "spvc_context_destroy")))(context);
	}
	((void (*)(void *))P(function_of(shaderc, "shaderc_result_release")))(result);
	((void (*)(void *))P(function_of(shaderc, "shaderc_compile_options_release")))(options);
	((void (*)(void *))P(function_of(shaderc, "shaderc_compiler_release")))(compiler);
}

/* --- The Vulkan Memory Allocator --- */

static PFN_vkGetInstanceProcAddr get_instance_function;

/* VmaVulkanFunctions filled as LWJGL's VmaVulkanFunctions.set does, from
   the instance's and the device's functions (Vulkan 1.3: the KHR names
   are core functions). */
static void fill_vulkan_functions(VmaVulkanFunctions *functions, VkInstance instance, VkDevice device)
{
	PFN_vkGetDeviceProcAddr get_device_function =
		(PFN_vkGetDeviceProcAddr)get_instance_function(instance, "vkGetDeviceProcAddr");

#define INSTANCE_FUNCTION(member, name) functions->member = (__typeof__(functions->member))get_instance_function(instance, name)
#define DEVICE_FUNCTION(member, name) functions->member = (__typeof__(functions->member))get_device_function(device, name)
	memset(functions, 0, sizeof *functions);
	functions->vkGetInstanceProcAddr = get_instance_function;
	functions->vkGetDeviceProcAddr = get_device_function;
	INSTANCE_FUNCTION(vkGetPhysicalDeviceProperties, "vkGetPhysicalDeviceProperties");
	INSTANCE_FUNCTION(vkGetPhysicalDeviceMemoryProperties, "vkGetPhysicalDeviceMemoryProperties");
	INSTANCE_FUNCTION(vkGetPhysicalDeviceMemoryProperties2KHR, "vkGetPhysicalDeviceMemoryProperties2");
	DEVICE_FUNCTION(vkAllocateMemory, "vkAllocateMemory");
	DEVICE_FUNCTION(vkFreeMemory, "vkFreeMemory");
	DEVICE_FUNCTION(vkMapMemory, "vkMapMemory");
	DEVICE_FUNCTION(vkUnmapMemory, "vkUnmapMemory");
	DEVICE_FUNCTION(vkFlushMappedMemoryRanges, "vkFlushMappedMemoryRanges");
	DEVICE_FUNCTION(vkInvalidateMappedMemoryRanges, "vkInvalidateMappedMemoryRanges");
	DEVICE_FUNCTION(vkBindBufferMemory, "vkBindBufferMemory");
	DEVICE_FUNCTION(vkBindImageMemory, "vkBindImageMemory");
	DEVICE_FUNCTION(vkGetBufferMemoryRequirements, "vkGetBufferMemoryRequirements");
	DEVICE_FUNCTION(vkGetImageMemoryRequirements, "vkGetImageMemoryRequirements");
	DEVICE_FUNCTION(vkCreateBuffer, "vkCreateBuffer");
	DEVICE_FUNCTION(vkDestroyBuffer, "vkDestroyBuffer");
	DEVICE_FUNCTION(vkCreateImage, "vkCreateImage");
	DEVICE_FUNCTION(vkDestroyImage, "vkDestroyImage");
	DEVICE_FUNCTION(vkCmdCopyBuffer, "vkCmdCopyBuffer");
	DEVICE_FUNCTION(vkGetBufferMemoryRequirements2KHR, "vkGetBufferMemoryRequirements2");
	DEVICE_FUNCTION(vkGetImageMemoryRequirements2KHR, "vkGetImageMemoryRequirements2");
	DEVICE_FUNCTION(vkBindBufferMemory2KHR, "vkBindBufferMemory2");
	DEVICE_FUNCTION(vkBindImageMemory2KHR, "vkBindImageMemory2");
	DEVICE_FUNCTION(vkGetDeviceBufferMemoryRequirements, "vkGetDeviceBufferMemoryRequirements");
	DEVICE_FUNCTION(vkGetDeviceImageMemoryRequirements, "vkGetDeviceImageMemoryRequirements");
#undef INSTANCE_FUNCTION
#undef DEVICE_FUNCTION
}

/* An instance and a device of the loader's first physical device, with
   one queue; 0 when there is none. */
static int create_device(VkInstance *instance, VkPhysicalDevice *physical_device, VkDevice *device)
{
	VkApplicationInfo application = {VK_STRUCTURE_TYPE_APPLICATION_INFO, NULL, "lwjgltest", 1, NULL, 0,
					 VK_API_VERSION_1_3};
	VkInstanceCreateInfo instance_info = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, NULL, 0, &application,
					      0, NULL, 0, NULL};
	float priority = 1.0f;
	VkDeviceQueueCreateInfo queue = {VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, NULL, 0, 0, 1, &priority};
	VkDeviceCreateInfo device_info = {VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, NULL, 0, 1, &queue,
					  0, NULL, 0, NULL, NULL};
	VkPhysicalDeviceProperties properties;
	uint32_t count = 1;
	void *vulkan = dlopen("libvulkan.so.1", RTLD_NOW | RTLD_LOCAL);

	check(vulkan != NULL, "the Vulkan loader (libvulkan.so.1) loads");
	if (!vulkan)
		return 0;
	get_instance_function = (PFN_vkGetInstanceProcAddr)dlsym(vulkan, "vkGetInstanceProcAddr");
	check(((PFN_vkCreateInstance)get_instance_function(NULL, "vkCreateInstance"))(&instance_info, NULL,
										      instance) == VK_SUCCESS,
	      "vkCreateInstance (Vulkan 1.3)");
	if (((PFN_vkEnumeratePhysicalDevices)get_instance_function(*instance, "vkEnumeratePhysicalDevices"))(
		    *instance, &count, physical_device) < 0 ||
	    count == 0) {
		check(0, "a physical device");
		return 0;
	}
	((PFN_vkGetPhysicalDeviceProperties)get_instance_function(*instance, "vkGetPhysicalDeviceProperties"))(
		*physical_device, &properties);
	printf("lwjgltest: Vulkan device %s\n", properties.deviceName);
	check(((PFN_vkCreateDevice)get_instance_function(*instance, "vkCreateDevice"))(*physical_device, &device_info,
										     NULL, device) == VK_SUCCESS,
	      "vkCreateDevice");
	return 1;
}

void test_vma(void)
{
	void *vma = library("liblwjgl_vma.so");
	VkInstance instance = NULL;
	VkPhysicalDevice physical_device = NULL;
	VkDevice device = NULL;
	VmaVulkanFunctions functions;
	VmaAllocatorCreateInfo allocator_info;
	VmaAllocator allocator = NULL;
	VkBufferCreateInfo buffer_info = {VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, NULL, 0, 65536,
					  VK_BUFFER_USAGE_TRANSFER_SRC_BIT, VK_SHARING_MODE_EXCLUSIVE, 0, NULL};
	VmaAllocationCreateInfo allocation_info;
	VmaAllocationInfo allocated;
	VkBuffer buffer = VK_NULL_HANDLE;
	VmaAllocation allocation = NULL;
	jint result;

	check(vma != NULL, "liblwjgl_vma.so loads");
	if (!vma || !create_device(&instance, &physical_device, &device))
		return;

	/* What LibVma's static initializer does: VMA allocates with the
	   allocator MemoryUtil uses. */
	((void (*)(JNIEnv *, jclass, jlong, jlong, jlong, jlong, jlong, jlong))jni(
		vma, "Java_org_lwjgl_util_vma_LibVma_setupMalloc"))(0, 0, J(malloc), J(calloc), J(realloc), J(free),
								     J(aligned_alloc), J(free));

	fill_vulkan_functions(&functions, instance, device);
	memset(&allocator_info, 0, sizeof allocator_info);
	allocator_info.physicalDevice = physical_device;
	allocator_info.device = device;
	allocator_info.pVulkanFunctions = &functions;
	allocator_info.instance = instance;
	allocator_info.vulkanApiVersion = VK_API_VERSION_1_3;
	result = ((jint (*)(JNIEnv *, jclass, jlong, jlong))jni(vma, "Java_org_lwjgl_util_vma_Vma_nvmaCreateAllocator"))(
		0, 0, J(&allocator_info), J(&allocator));
	check(result == VK_SUCCESS && allocator != NULL, "Vma.vmaCreateAllocator");
	if (result != VK_SUCCESS)
		return;

	memset(&allocation_info, 0, sizeof allocation_info);
	allocation_info.usage = VMA_MEMORY_USAGE_AUTO;
	allocation_info.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
	memset(&allocated, 0, sizeof allocated);
	result = ((jint (*)(JNIEnv *, jclass, jlong, jlong, jlong, jlong, jlong, jlong))jni(
		vma, "Java_org_lwjgl_util_vma_Vma_nvmaCreateBuffer"))(0, 0, J(allocator), J(&buffer_info),
								     J(&allocation_info), J(&buffer), J(&allocation),
								     J(&allocated));
	check(result == VK_SUCCESS && buffer != VK_NULL_HANDLE && allocated.pMappedData != NULL &&
		      allocated.size >= 65536,
	      "Vma.vmaCreateBuffer: a 64 KiB host-visible buffer, mapped");
	if (result == VK_SUCCESS && allocated.pMappedData) {
		memset(allocated.pMappedData, 0x5a, 65536);
		check(((unsigned char *)allocated.pMappedData)[65535] == 0x5a, "the mapped buffer is written");
		((void (*)(JNIEnv *, jclass, jlong, jlong, jlong))jni(vma, "Java_org_lwjgl_util_vma_Vma_nvmaDestroyBuffer"))(
			0, 0, J(allocator), J(buffer), J(allocation));
	}
	((void (*)(JNIEnv *, jclass, jlong))jni(vma, "Java_org_lwjgl_util_vma_Vma_nvmaDestroyAllocator"))(0, 0,
													 J(allocator));
	((PFN_vkDestroyDevice)get_instance_function(instance, "vkDestroyDevice"))(device, NULL);
	((PFN_vkDestroyInstance)get_instance_function(instance, "vkDestroyInstance"))(instance, NULL);
}
