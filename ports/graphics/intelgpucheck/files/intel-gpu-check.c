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
 *
 * intel-gpu-check
 *
 * Checks an Intel GPU step by step, each step needing the ones before
 * (docs/Architecture.md, "Intel graphics on real hardware"):
 *
 *   1. the i915 render node: driver, PCI id, the GT's EUs, timestamp
 *      frequency, frequencies and RC6 residency, the engines;
 *   2. a buffer: created, mapped, written and read back;
 *   3. MI_STORE_DATA_IMM through execbuffer on every engine (softpinned
 *      buffers in the default context's PPGTT);
 *   4. a blit: XY_COLOR_BLT on the copy engine;
 *   5. OpenGL ES through EGL: a clear read back, and which renderer
 *      (iris on this GPU, llvmpipe means Mesa fell back to software);
 *   6. Vulkan through ANV (libvulkan_intel.so): an image cleared on the
 *      GPU and copied to a buffer read back.
 *
 * Each step prints PASS, FAIL or SKIP with what it saw; the last lines are
 * the summary to send back. Exit status 1 if anything failed.
 *
 *     intel-gpu-check [-v]
 */
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <xf86drm.h>
#include <i915_drm.h>
#include <freepascalos/drm/fpos_drm.h>

/* The system's i915 GETPARAM values (shared/Abi.GraphicsSystem.inc), for a
   C library installed before they came. */
#ifndef DRM_FPOS_I915_PARAM_ACTUAL_FREQUENCY
#define DRM_FPOS_I915_PARAM_ACTUAL_FREQUENCY 0x46500000
#define DRM_FPOS_I915_PARAM_MINIMUM_FREQUENCY 0x46500002
#define DRM_FPOS_I915_PARAM_MAXIMUM_FREQUENCY 0x46500003
#define DRM_FPOS_I915_PARAM_RP0_FREQUENCY 0x46500004
#define DRM_FPOS_I915_PARAM_RPN_FREQUENCY 0x46500005
#define DRM_FPOS_I915_PARAM_RC6_RESIDENCY_MS 0x46500007
#endif

#include <EGL/egl.h>
#include <GLES2/gl2.h>

#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>

static int passed;
static int failed;
static int skipped;
static int verbose;
static char summary[4096];

static void report(const char *result, const char *step, const char *format, ...)
{
	char detail[512];
	va_list arguments;

	va_start(arguments, format);
	vsnprintf(detail, sizeof(detail), format, arguments);
	va_end(arguments);
	printf("intel-gpu-check: %-4s %s: %s\n", result, step, detail);
	snprintf(summary + strlen(summary), sizeof(summary) - strlen(summary), "%s %s; ", result, step);
	if (strcmp(result, "PASS") == 0)
		passed++;
	else if (strcmp(result, "FAIL") == 0)
		failed++;
	else
		skipped++;
}

/* --- 1. The node ------------------------------------------------------------ */

static int get_param(int fd, int param, int *value)
{
	struct drm_i915_getparam request = { .param = param, .value = value };

	return drmIoctl(fd, DRM_IOCTL_I915_GETPARAM, &request);
}

static int open_intel_node(void)
{
	char path[64];

	for (int minor = 128; minor < 136; minor++) {
		snprintf(path, sizeof(path), "/dev/dri/renderD%d", minor);
		int fd = open(path, O_RDWR | O_CLOEXEC);
		if (fd < 0)
			continue;
		drmVersionPtr version = drmGetVersion(fd);
		if (version != NULL && strcmp(version->name, "i915") == 0) {
			drmFreeVersion(version);
			return fd;
		}
		if (version != NULL)
			drmFreeVersion(version);
		close(fd);
	}
	return -1;
}

static const char *engine_class_name(int class_)
{
	switch (class_) {
	case I915_ENGINE_CLASS_RENDER: return "render";
	case I915_ENGINE_CLASS_COPY: return "copy";
	case I915_ENGINE_CLASS_VIDEO: return "video";
	case I915_ENGINE_CLASS_VIDEO_ENHANCE: return "video-enhance";
	default: return "other";
	}
}

static int engine_count[4];

static int check_node(int fd)
{
	int chipset = 0, revision = 0, eus = 0, timestamp = 0, softpin = 0;
	int actual = 0, minimum = 0, maximum = 0, rp0 = 0, rpn = 0, rc6 = 0;
	char engines[256] = "";

	if (get_param(fd, I915_PARAM_CHIPSET_ID, &chipset) != 0) {
		report("FAIL", "node", "GETPARAM CHIPSET_ID failed (errno %d)", errno);
		return -1;
	}
	get_param(fd, I915_PARAM_REVISION, &revision);
	get_param(fd, I915_PARAM_EU_TOTAL, &eus);
	get_param(fd, I915_PARAM_CS_TIMESTAMP_FREQUENCY, &timestamp);
	get_param(fd, I915_PARAM_HAS_EXEC_SOFTPIN, &softpin);
	get_param(fd, DRM_FPOS_I915_PARAM_ACTUAL_FREQUENCY, &actual);
	get_param(fd, DRM_FPOS_I915_PARAM_MINIMUM_FREQUENCY, &minimum);
	get_param(fd, DRM_FPOS_I915_PARAM_MAXIMUM_FREQUENCY, &maximum);
	get_param(fd, DRM_FPOS_I915_PARAM_RP0_FREQUENCY, &rp0);
	get_param(fd, DRM_FPOS_I915_PARAM_RPN_FREQUENCY, &rpn);
	get_param(fd, DRM_FPOS_I915_PARAM_RC6_RESIDENCY_MS, &rc6);

	struct drm_i915_query_item item = { .query_id = DRM_I915_QUERY_ENGINE_INFO };
	struct drm_i915_query query = { .num_items = 1, .items_ptr = (uintptr_t)&item };
	if (drmIoctl(fd, DRM_IOCTL_I915_QUERY, &query) == 0 && item.length > 0) {
		struct drm_i915_query_engine_info *info = calloc(1, item.length);
		item.data_ptr = (uintptr_t)info;
		if (info != NULL && drmIoctl(fd, DRM_IOCTL_I915_QUERY, &query) == 0) {
			for (unsigned i = 0; i < info->num_engines; i++) {
				int class_ = info->engines[i].engine.engine_class;
				if (class_ >= 0 && class_ < 4)
					engine_count[class_]++;
				snprintf(engines + strlen(engines), sizeof(engines) - strlen(engines), "%s%s%d",
				         i ? " " : "", engine_class_name(class_), info->engines[i].engine.engine_instance);
			}
		}
		free(info);
	}
	report(softpin && engine_count[0] > 0 ? "PASS" : "FAIL", "node",
	       "PCI 8086:%04x rev %d, %d EUs, timestamps %d Hz, GT %d MHz (range %d-%d, RP0 %d, RPn %d), RC6 %d ms, "
	       "engines [%s]", chipset, revision, eus, timestamp, actual, minimum, maximum, rp0, rpn, rc6, engines);
	return softpin && engine_count[0] > 0 ? 0 : -1;
}

/* --- 2. A buffer -------------------------------------------------------------- */

struct buffer {
	uint32_t handle;
	uint32_t *map;
	uint64_t size;
	uint64_t address;
};

static int create_buffer(int fd, uint64_t size, uint64_t address, struct buffer *buffer)
{
	struct drm_i915_gem_create create = { .size = size };
	struct drm_i915_gem_mmap_offset offset = { 0 };

	memset(buffer, 0, sizeof(*buffer));
	if (drmIoctl(fd, DRM_IOCTL_I915_GEM_CREATE, &create) != 0)
		return -1;
	buffer->handle = create.handle;
	buffer->size = create.size;
	buffer->address = address;
	offset.handle = create.handle;
	offset.flags = I915_MMAP_OFFSET_WB;
	if (drmIoctl(fd, DRM_IOCTL_I915_GEM_MMAP_OFFSET, &offset) != 0)
		return -1;
	buffer->map = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, offset.offset);
	if (buffer->map == MAP_FAILED) {
		buffer->map = NULL;
		return -1;
	}
	return 0;
}

static void destroy_buffer(int fd, struct buffer *buffer)
{
	struct drm_gem_close close_ = { .handle = buffer->handle };

	if (buffer->map != NULL)
		munmap(buffer->map, buffer->size);
	if (buffer->handle != 0)
		drmIoctl(fd, DRM_IOCTL_GEM_CLOSE, &close_);
	memset(buffer, 0, sizeof(*buffer));
}

static int check_buffer(int fd)
{
	struct buffer buffer;
	int good = 1;

	if (create_buffer(fd, 65536, 0, &buffer) != 0) {
		report("FAIL", "buffer", "GEM_CREATE/MMAP_OFFSET/mmap failed (errno %d)", errno);
		destroy_buffer(fd, &buffer);
		return -1;
	}
	for (unsigned i = 0; i < buffer.size / 4; i++)
		buffer.map[i] = 0x12340000u + i;
	for (unsigned i = 0; i < buffer.size / 4; i++)
		if (buffer.map[i] != 0x12340000u + i)
			good = 0;
	report(good ? "PASS" : "FAIL", "buffer", "64 KiB created, mapped write-back, written and read back");
	destroy_buffer(fd, &buffer);
	return good ? 0 : -1;
}

/* --- 3 and 4. Execbuffer ------------------------------------------------------ */

#define MI_STORE_DATA_IMM ((0x20u << 23) | 2)
#define MI_BATCH_BUFFER_END (0x0Au << 23)
#define XY_COLOR_BLT ((2u << 29) | (0x50u << 22) | (3u << 20) | (7 - 2))
#define BLT_DEPTH_32_COLOR_COPY ((3u << 24) | (0xF0u << 16))
#define TARGET_ADDRESS 0x200000ull
#define BATCH_ADDRESS 0x100000ull

static int run_batch(int fd, uint64_t ring, struct buffer *target, struct buffer *batch)
{
	struct drm_i915_gem_exec_object2 objects[2];
	struct drm_i915_gem_execbuffer2 execbuffer;
	struct drm_i915_gem_wait wait = { 0 };

	memset(objects, 0, sizeof(objects));
	objects[0].handle = target->handle;
	objects[0].offset = target->address;
	objects[0].flags = EXEC_OBJECT_PINNED | EXEC_OBJECT_WRITE | EXEC_OBJECT_SUPPORTS_48B_ADDRESS;
	objects[1].handle = batch->handle;
	objects[1].offset = batch->address;
	objects[1].flags = EXEC_OBJECT_PINNED | EXEC_OBJECT_SUPPORTS_48B_ADDRESS;
	memset(&execbuffer, 0, sizeof(execbuffer));
	execbuffer.buffers_ptr = (uintptr_t)objects;
	execbuffer.buffer_count = 2;
	execbuffer.flags = ring | I915_EXEC_NO_RELOC;
	if (drmIoctl(fd, DRM_IOCTL_I915_GEM_EXECBUFFER2, &execbuffer) != 0)
		return -errno;
	wait.bo_handle = target->handle;
	wait.timeout_ns = 2000000000ll;
	if (drmIoctl(fd, DRM_IOCTL_I915_GEM_WAIT, &wait) != 0)
		return -errno;
	return 0;
}

static int check_store_dword(int fd, const char *name, uint64_t ring)
{
	struct buffer target, batch;
	char step[64];
	int status;
	uint32_t value = 0x5EED0000u | (uint32_t)ring;

	snprintf(step, sizeof(step), "store-dword on %s", name);
	if (create_buffer(fd, 4096, TARGET_ADDRESS, &target) != 0 ||
	    create_buffer(fd, 4096, BATCH_ADDRESS, &batch) != 0) {
		report("FAIL", step, "no buffers (errno %d)", errno);
		destroy_buffer(fd, &target);
		return -1;
	}
	target.map[16] = 0;
	batch.map[0] = MI_STORE_DATA_IMM;
	batch.map[1] = (uint32_t)(TARGET_ADDRESS + 64);
	batch.map[2] = (uint32_t)((TARGET_ADDRESS + 64) >> 32);
	batch.map[3] = value;
	batch.map[4] = MI_BATCH_BUFFER_END;
	batch.map[5] = 0;
	status = run_batch(fd, ring, &target, &batch);
	if (status != 0)
		report("FAIL", step, "execbuffer or wait failed (%d)", status);
	else if (target.map[16] != value)
		report("FAIL", step, "read 0x%08x, expected 0x%08x", target.map[16], value);
	else
		report("PASS", step, "the value arrived through the PPGTT");
	destroy_buffer(fd, &target);
	destroy_buffer(fd, &batch);
	return status == 0 ? 0 : -1;
}

static int check_blit(int fd)
{
	struct buffer target, batch;
	int status, good = 1;

	if (create_buffer(fd, 4096, TARGET_ADDRESS, &target) != 0 ||
	    create_buffer(fd, 4096, BATCH_ADDRESS, &batch) != 0) {
		report("FAIL", "blit", "no buffers");
		destroy_buffer(fd, &target);
		return -1;
	}
	memset(target.map, 0, 4096);
	batch.map[0] = XY_COLOR_BLT;
	batch.map[1] = BLT_DEPTH_32_COLOR_COPY | 4096;
	batch.map[2] = 0;
	batch.map[3] = (1u << 16) | 1024;
	batch.map[4] = (uint32_t)TARGET_ADDRESS;
	batch.map[5] = (uint32_t)(TARGET_ADDRESS >> 32);
	batch.map[6] = 0xC0FFEE42u;
	batch.map[7] = MI_BATCH_BUFFER_END;
	status = run_batch(fd, I915_EXEC_BLT, &target, &batch);
	for (int i = 0; i < 1024 && status == 0; i++)
		if (target.map[i] != 0xC0FFEE42u)
			good = 0;
	if (status != 0)
		report("FAIL", "blit", "execbuffer or wait failed (%d)", status);
	else
		report(good ? "PASS" : "FAIL", "blit", good ? "XY_COLOR_BLT filled a page on the copy engine" :
		       "the page was not filled (first dword 0x%08x)", target.map[0]);
	destroy_buffer(fd, &target);
	destroy_buffer(fd, &batch);
	return status == 0 && good ? 0 : -1;
}

/* --- 5. OpenGL ES through EGL ------------------------------------------------- */

static int check_gl(void)
{
	EGLDisplay display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
	EGLint major, minor, count;
	EGLConfig config;
	const EGLint config_attributes[] = { EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
	                                     EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE };
	const EGLint surface_attributes[] = { EGL_WIDTH, 64, EGL_HEIGHT, 64, EGL_NONE };
	const EGLint context_attributes[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
	unsigned char pixel[4] = { 0 };

	if (display == EGL_NO_DISPLAY || !eglInitialize(display, &major, &minor)) {
		report("FAIL", "OpenGL ES", "eglInitialize failed (0x%x)", eglGetError());
		return -1;
	}
	if (!eglChooseConfig(display, config_attributes, &config, 1, &count) || count == 0) {
		report("FAIL", "OpenGL ES", "no pbuffer config");
		eglTerminate(display);
		return -1;
	}
	EGLSurface surface = eglCreatePbufferSurface(display, config, surface_attributes);
	eglBindAPI(EGL_OPENGL_ES_API);
	EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
	if (surface == EGL_NO_SURFACE || context == EGL_NO_CONTEXT || !eglMakeCurrent(display, surface, surface, context)) {
		report("FAIL", "OpenGL ES", "no context or surface (0x%x)", eglGetError());
		eglTerminate(display);
		return -1;
	}
	const char *renderer = (const char *)glGetString(GL_RENDERER);
	glClearColor(0.25f, 0.5f, 0.75f, 1.0f);
	glClear(GL_COLOR_BUFFER_BIT);
	glReadPixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
	int good = abs(pixel[0] - 64) <= 1 && abs(pixel[1] - 128) <= 1 && abs(pixel[2] - 191) <= 1;
	int hardware = renderer != NULL && strstr(renderer, "Intel") != NULL;
	if (!good)
		report("FAIL", "OpenGL ES", "clear read back %d %d %d, expected 64 128 191 (renderer %s)", pixel[0], pixel[1],
		       pixel[2], renderer ? renderer : "?");
	else if (!hardware)
		report("FAIL", "OpenGL ES", "the clear worked but on %s, not iris (Mesa fell back to software)",
		       renderer ? renderer : "?");
	else
		report("PASS", "OpenGL ES", "EGL %d.%d, %s, %s: a clear read back", major, minor, renderer,
		       (const char *)glGetString(GL_VERSION));
	eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
	eglDestroyContext(display, context);
	eglDestroySurface(display, surface);
	eglTerminate(display);
	return good && hardware ? 0 : -1;
}

/* --- 6. Vulkan through ANV ------------------------------------------------------ */

#define VULKAN_FUNCTIONS(F) \
	F(vkCreateInstance) F(vkEnumeratePhysicalDevices) F(vkGetPhysicalDeviceProperties) \
	F(vkGetPhysicalDeviceQueueFamilyProperties) F(vkGetPhysicalDeviceMemoryProperties) F(vkCreateDevice) \
	F(vkGetDeviceQueue) F(vkCreateImage) F(vkGetImageMemoryRequirements) F(vkAllocateMemory) \
	F(vkBindImageMemory) F(vkCreateBuffer) F(vkGetBufferMemoryRequirements) F(vkBindBufferMemory) \
	F(vkCreateCommandPool) F(vkAllocateCommandBuffers) F(vkBeginCommandBuffer) F(vkCmdPipelineBarrier) \
	F(vkCmdClearColorImage) F(vkCmdCopyImageToBuffer) F(vkEndCommandBuffer) F(vkQueueSubmit) \
	F(vkQueueWaitIdle) F(vkMapMemory) F(vkDestroyDevice) F(vkDestroyInstance)

#define DECLARE(name) static PFN_##name p##name;
VULKAN_FUNCTIONS(DECLARE)

static int find_memory(VkPhysicalDeviceMemoryProperties *properties, uint32_t bits, VkMemoryPropertyFlags wanted)
{
	for (uint32_t i = 0; i < properties->memoryTypeCount; i++)
		if ((bits & (1u << i)) && (properties->memoryTypes[i].propertyFlags & wanted) == wanted)
			return (int)i;
	return -1;
}

static int check_vulkan(void)
{
	void *driver = dlopen("libvulkan_intel.so", RTLD_NOW | RTLD_LOCAL);
	PFN_vkGetInstanceProcAddr get_instance_proc;
	VkInstance instance;
	VkPhysicalDevice physical[4];
	uint32_t physical_count = 4;
	VkPhysicalDeviceProperties properties;

	if (driver == NULL) {
		report("FAIL", "Vulkan", "cannot open libvulkan_intel.so: %s", dlerror());
		return -1;
	}
	get_instance_proc = (PFN_vkGetInstanceProcAddr)dlsym(driver, "vk_icdGetInstanceProcAddr");
	if (get_instance_proc == NULL) {
		report("FAIL", "Vulkan", "no vk_icdGetInstanceProcAddr in ANV");
		return -1;
	}
	pvkCreateInstance = (PFN_vkCreateInstance)get_instance_proc(NULL, "vkCreateInstance");
	VkApplicationInfo application = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_3,
	                                  .pApplicationName = "intel-gpu-check" };
	VkInstanceCreateInfo instance_info = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
	                                       .pApplicationInfo = &application };
	if (pvkCreateInstance(&instance_info, NULL, &instance) != VK_SUCCESS) {
		report("FAIL", "Vulkan", "vkCreateInstance failed");
		return -1;
	}
#define LOAD(name) p##name = (PFN_##name)get_instance_proc(instance, #name);
	VULKAN_FUNCTIONS(LOAD)
	if (pvkEnumeratePhysicalDevices(instance, &physical_count, physical) < 0 || physical_count == 0) {
		report("FAIL", "Vulkan", "ANV found no device (it needs the i915 render node)");
		pvkDestroyInstance(instance, NULL);
		return -1;
	}
	pvkGetPhysicalDeviceProperties(physical[0], &properties);
	float priority = 1.0f;
	VkDeviceQueueCreateInfo queue_info = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = 0,
	                                       .queueCount = 1, .pQueuePriorities = &priority };
	VkDeviceCreateInfo device_info = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1,
	                                   .pQueueCreateInfos = &queue_info };
	VkDevice device;
	if (pvkCreateDevice(physical[0], &device_info, NULL, &device) != VK_SUCCESS) {
		report("FAIL", "Vulkan", "vkCreateDevice failed on %s", properties.deviceName);
		pvkDestroyInstance(instance, NULL);
		return -1;
	}
	VkQueue queue;
	pvkGetDeviceQueue(device, 0, 0, &queue);
	VkPhysicalDeviceMemoryProperties memory;
	pvkGetPhysicalDeviceMemoryProperties(physical[0], &memory);

	VkImageCreateInfo image_info = { .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .imageType = VK_IMAGE_TYPE_2D,
	                                 .format = VK_FORMAT_R8G8B8A8_UNORM, .extent = { 64, 64, 1 }, .mipLevels = 1,
	                                 .arrayLayers = 1, .samples = VK_SAMPLE_COUNT_1_BIT,
	                                 .tiling = VK_IMAGE_TILING_OPTIMAL,
	                                 .usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT };
	VkImage image;
	VkMemoryRequirements requirements;
	VkDeviceMemory image_memory, buffer_memory;
	pvkCreateImage(device, &image_info, NULL, &image);
	pvkGetImageMemoryRequirements(device, image, &requirements);
	VkMemoryAllocateInfo allocate = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
	                                  .allocationSize = requirements.size,
	                                  .memoryTypeIndex = (uint32_t)find_memory(&memory, requirements.memoryTypeBits,
	                                                                           VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
	pvkAllocateMemory(device, &allocate, NULL, &image_memory);
	pvkBindImageMemory(device, image, image_memory, 0);

	VkBufferCreateInfo buffer_info = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = 64 * 64 * 4,
	                                   .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT };
	VkBuffer buffer;
	pvkCreateBuffer(device, &buffer_info, NULL, &buffer);
	pvkGetBufferMemoryRequirements(device, buffer, &requirements);
	allocate.allocationSize = requirements.size;
	allocate.memoryTypeIndex = (uint32_t)find_memory(&memory, requirements.memoryTypeBits,
	                                                 VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
	                                                 VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
	pvkAllocateMemory(device, &allocate, NULL, &buffer_memory);
	pvkBindBufferMemory(device, buffer, buffer_memory, 0);

	VkCommandPoolCreateInfo pool_info = { .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = 0 };
	VkCommandPool pool;
	pvkCreateCommandPool(device, &pool_info, NULL, &pool);
	VkCommandBufferAllocateInfo command_info = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
	                                             .commandPool = pool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
	                                             .commandBufferCount = 1 };
	VkCommandBuffer commands;
	pvkAllocateCommandBuffers(device, &command_info, &commands);
	VkCommandBufferBeginInfo begin = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
	pvkBeginCommandBuffer(commands, &begin);
	VkImageSubresourceRange range = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
	VkImageMemoryBarrier barrier = { .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
	                                 .dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
	                                 .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
	                                 .newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
	                                 .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
	                                 .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .image = image,
	                                 .subresourceRange = range };
	pvkCmdPipelineBarrier(commands, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0,
	                      NULL, 1, &barrier);
	VkClearColorValue color = { .float32 = { 0.25f, 0.5f, 0.75f, 1.0f } };
	pvkCmdClearColorImage(commands, image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &color, 1, &range);
	barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
	barrier.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
	barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
	barrier.newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
	pvkCmdPipelineBarrier(commands, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0,
	                      NULL, 1, &barrier);
	VkBufferImageCopy copy = { .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, .imageExtent = { 64, 64, 1 } };
	pvkCmdCopyImageToBuffer(commands, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, buffer, 1, &copy);
	pvkEndCommandBuffer(commands);
	VkSubmitInfo submit = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1,
	                        .pCommandBuffers = &commands };
	VkResult result = pvkQueueSubmit(queue, 1, &submit, VK_NULL_HANDLE);
	if (result == VK_SUCCESS)
		result = pvkQueueWaitIdle(queue);
	unsigned char *pixels = NULL;
	int good = 0;
	if (result == VK_SUCCESS && pvkMapMemory(device, buffer_memory, 0, VK_WHOLE_SIZE, 0, (void **)&pixels) == VK_SUCCESS) {
		unsigned char *pixel = pixels + (32 * 64 + 32) * 4;
		good = abs(pixel[0] - 64) <= 1 && abs(pixel[1] - 128) <= 1 && abs(pixel[2] - 191) <= 1;
		report(good ? "PASS" : "FAIL", "Vulkan", "%s (Vulkan %u.%u.%u): a clear copied back reads %d %d %d",
		       properties.deviceName, VK_API_VERSION_MAJOR(properties.apiVersion),
		       VK_API_VERSION_MINOR(properties.apiVersion), VK_API_VERSION_PATCH(properties.apiVersion), pixel[0],
		       pixel[1], pixel[2]);
	} else {
		report("FAIL", "Vulkan", "the submission failed (%d) on %s", result, properties.deviceName);
	}
	pvkDestroyDevice(device, NULL);
	pvkDestroyInstance(instance, NULL);
	return good ? 0 : -1;
}

int main(int argc, char **argv)
{
	int fd;

	verbose = argc > 1 && strcmp(argv[1], "-v") == 0;
	printf("intel-gpu-check: checking the Intel GPU (send the lines below back)\n");
	fd = open_intel_node();
	if (fd < 0) {
		report("FAIL", "node", "no i915 render node (/dev/dri/renderD128..): the driver did not start its GT, "
		       "see the boot log's [intel] lines");
		goto done;
	}
	if (check_node(fd) != 0 || check_buffer(fd) != 0) {
		report("SKIP", "the rest", "the steps before failed");
		goto done;
	}
	check_store_dword(fd, "render", I915_EXEC_RENDER);
	if (engine_count[I915_ENGINE_CLASS_COPY])
		check_store_dword(fd, "copy", I915_EXEC_BLT);
	if (engine_count[I915_ENGINE_CLASS_VIDEO])
		check_store_dword(fd, "video", I915_EXEC_BSD);
	if (engine_count[I915_ENGINE_CLASS_VIDEO_ENHANCE])
		check_store_dword(fd, "video-enhance", I915_EXEC_VEBOX);
	if (engine_count[I915_ENGINE_CLASS_COPY])
		check_blit(fd);
	close(fd);
	check_gl();
	check_vulkan();
done:
	printf("intel-gpu-check: summary: %d passed, %d failed, %d skipped: %s\n", passed, failed, skipped, summary);
	printf("intel-gpu-check: %s\n", failed ? "FAIL" : "PASS");
	return failed ? 1 : 0;
}
