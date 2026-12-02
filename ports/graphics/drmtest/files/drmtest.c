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
 * drmtest - checks libdrm on the system's graphics devices, as Mesa and
 * Linux KMS programs use it (docs/Graphics.md, "User mode")
 *
 * drmtest
 *
 * Device discovery (drmGetDevices2: the card's and render node's paths,
 * its PCI ids), the node's type and names from a descriptor, the
 * version and capabilities, a dumb buffer mapped through libdrm's
 * mmap, shared as a handle and imported again (drmPrimeHandleToFD,
 * drmPrimeFDToHandle), sync objects (create, signal, wait, timeline
 * query), and the KMS resources, connector and planes through
 * xf86drmMode, with an atomic commit tested.
 *
 * Each check prints a line; the last says how many passed; the exit
 * status is 1 if any failed. Without a graphics device it says so and
 * exits with 0.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include <xf86drm.h>
#include <xf86drmMode.h>

static int checks;
static int failures;

static void check(const char *name, int passed)
{
    checks++;
    if (passed) {
        printf("drmtest: pass: %s\n", name);
    } else {
        printf("drmtest: FAIL: %s\n", name);
        failures++;
    }
}

static int test_devices(char *card_path, size_t room)
{
    drmDevicePtr devices[8];
    int count = drmGetDevices2(0, devices, 8);

    check("drmGetDevices2 finds a device", count > 0);
    if (count <= 0)
        return 0;
    check("its card node", (devices[0]->available_nodes & (1 << DRM_NODE_PRIMARY)) != 0);
    check("on the PCI bus with ids", devices[0]->bustype == DRM_BUS_PCI && devices[0]->deviceinfo.pci->vendor_id != 0);
    printf("drmtest: device %s, PCI %04x:%04x at %04x:%02x:%02x.%u\n", devices[0]->nodes[DRM_NODE_PRIMARY],
           devices[0]->deviceinfo.pci->vendor_id, devices[0]->deviceinfo.pci->device_id,
           devices[0]->businfo.pci->domain, devices[0]->businfo.pci->bus, devices[0]->businfo.pci->dev,
           devices[0]->businfo.pci->func);
    snprintf(card_path, room, "%s", devices[0]->nodes[DRM_NODE_PRIMARY]);
    drmFreeDevices(devices, count);
    return 1;
}

static void test_descriptor(int fd)
{
    drmVersionPtr version = drmGetVersion(fd);
    drmDevicePtr device = NULL;
    char *name;
    uint64_t value = 0;

    check("drmGetVersion", version != NULL && version->name_len > 0);
    if (version) {
        printf("drmtest: driver %s %d.%d.%d (%s)\n", version->name, version->version_major, version->version_minor,
               version->version_patchlevel, version->desc);
        drmFreeVersion(version);
    }
    check("drmGetNodeTypeFromFd: a primary node", drmGetNodeTypeFromFd(fd) == DRM_NODE_PRIMARY);
    name = drmGetDeviceNameFromFd2(fd);
    check("drmGetDeviceNameFromFd2", name != NULL && strncmp(name, "/dev/dri/card", 13) == 0);
    free(name);
    name = drmGetPrimaryDeviceNameFromFd(fd);
    check("drmGetPrimaryDeviceNameFromFd", name != NULL && strncmp(name, "/dev/dri/card", 13) == 0);
    free(name);
    check("drmGetDevice2", drmGetDevice2(fd, 0, &device) == 0 && device != NULL && device->bustype == DRM_BUS_PCI);
    if (device)
        drmFreeDevice(&device);
    check("drmGetCap: dumb buffers", drmGetCap(fd, DRM_CAP_DUMB_BUFFER, &value) == 0 && value == 1);
    check("drmGetCap: PRIME", drmGetCap(fd, DRM_CAP_PRIME, &value) == 0 &&
          value == (DRM_PRIME_CAP_IMPORT | DRM_PRIME_CAP_EXPORT));
    check("drmGetCap: sync objects", drmGetCap(fd, DRM_CAP_SYNCOBJ, &value) == 0 && value == 1);
}

static void test_buffers(int fd)
{
    struct drm_mode_create_dumb create;
    struct drm_mode_map_dumb map;
    uint32_t *pixels;
    uint32_t imported = 0;
    int shared = -1;

    memset(&create, 0, sizeof(create));
    create.width = 128;
    create.height = 64;
    create.bpp = 32;
    check("a dumb buffer (DRM_IOCTL_MODE_CREATE_DUMB)", drmIoctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &create) == 0);
    memset(&map, 0, sizeof(map));
    map.handle = create.handle;
    check("its offset (DRM_IOCTL_MODE_MAP_DUMB)", drmIoctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &map) == 0);
    pixels = drmMap(fd, map.offset, create.size, (drmAddressPtr)&pixels) == 0 ? pixels : NULL;
    check("mapped with drmMap", pixels != NULL);
    if (pixels) {
        pixels[0] = 0x11223344;
        pixels[create.size / 4 - 1] = 0x55667788;
    }
    check("shared as a handle (drmPrimeHandleToFD)",
          drmPrimeHandleToFD(fd, create.handle, DRM_CLOEXEC | DRM_RDWR, &shared) == 0 && shared >= 0);
    check("imported again: the same buffer (drmPrimeFDToHandle)",
          drmPrimeFDToHandle(fd, shared, &imported) == 0 && imported == create.handle);
    if (shared >= 0) {
        uint32_t *through = mmap(NULL, create.size, PROT_READ | PROT_WRITE, MAP_SHARED, shared, 0);
        check("the shared handle mapped with mmap: the same pixels", through != MAP_FAILED && pixels &&
              through[0] == 0x11223344 && through[create.size / 4 - 1] == 0x55667788);
        if (through != MAP_FAILED)
            munmap(through, create.size);
        close(shared);
    }
    if (pixels)
        drmUnmap(pixels, create.size);
    check("closed (drmCloseBufferHandle)", drmCloseBufferHandle(fd, create.handle) == 0);
}

static void test_sync_objects(int fd)
{
    uint32_t handle = 0;
    uint64_t point = 9;
    uint32_t first = 0;

    check("drmSyncobjCreate", drmSyncobjCreate(fd, 0, &handle) == 0);
    check("drmSyncobjWait without a fence fails", drmSyncobjWait(fd, &handle, 1, 0, 0, &first) != 0);
    check("drmSyncobjSignal and drmSyncobjWait", drmSyncobjSignal(fd, &handle, 1) == 0 &&
          drmSyncobjWait(fd, &handle, 1, 0, 0, &first) == 0);
    check("drmSyncobjTimelineSignal and drmSyncobjQuery", drmSyncobjTimelineSignal(fd, &handle, &point, 1) == 0 &&
          (point = 0, drmSyncobjQuery(fd, &handle, &point, 1) == 0) && point == 9);
    check("drmSyncobjDestroy", drmSyncobjDestroy(fd, handle) == 0);
}

static uint32_t property_id(int fd, uint32_t object, uint32_t type, const char *name)
{
    drmModeObjectPropertiesPtr properties = drmModeObjectGetProperties(fd, object, type);
    uint32_t id = 0;
    uint32_t index;

    if (!properties)
        return 0;
    for (index = 0; index < properties->count_props && id == 0; index++) {
        drmModePropertyPtr property = drmModeGetProperty(fd, properties->props[index]);
        if (property && strcmp(property->name, name) == 0)
            id = property->prop_id;
        drmModeFreeProperty(property);
    }
    drmModeFreeObjectProperties(properties);
    return id;
}

static void test_kms(int fd)
{
    drmModeResPtr resources;
    drmModeConnectorPtr connector = NULL;
    drmModePlaneResPtr planes;
    drmModeAtomicReqPtr request;
    uint32_t blob = 0;
    uint32_t crtc;

    check("DRM_CLIENT_CAP_ATOMIC", drmSetClientCap(fd, DRM_CLIENT_CAP_ATOMIC, 1) == 0);
    resources = drmModeGetResources(fd);
    check("drmModeGetResources", resources != NULL && resources->count_crtcs > 0 && resources->count_connectors > 0);
    if (!resources)
        return;
    connector = drmModeGetConnector(fd, resources->connectors[0]);
    check("drmModeGetConnector: connected, with modes", connector != NULL &&
          connector->connection == DRM_MODE_CONNECTED && connector->count_modes > 0);
    planes = drmModeGetPlaneResources(fd);
    check("drmModeGetPlaneResources: a primary and a cursor plane", planes != NULL && planes->count_planes >= 2);
    drmModeFreePlaneResources(planes);
    crtc = resources->crtcs[0];
    if (connector && connector->count_modes > 0) {
        check("drmModeCreatePropertyBlob", drmModeCreatePropertyBlob(fd, &connector->modes[0],
              sizeof(connector->modes[0]), &blob) == 0);
        request = drmModeAtomicAlloc();
        drmModeAtomicAddProperty(request, crtc, property_id(fd, crtc, DRM_MODE_OBJECT_CRTC, "MODE_ID"), blob);
        drmModeAtomicAddProperty(request, crtc, property_id(fd, crtc, DRM_MODE_OBJECT_CRTC, "ACTIVE"), 1);
        drmModeAtomicAddProperty(request, connector->connector_id,
                                 property_id(fd, connector->connector_id, DRM_MODE_OBJECT_CONNECTOR, "CRTC_ID"), crtc);
        /* A CRTC on without its primary plane is fine here: tested only. */
        check("drmModeAtomicCommit (test only)", drmModeAtomicCommit(fd, request,
              DRM_MODE_ATOMIC_TEST_ONLY | DRM_MODE_ATOMIC_ALLOW_MODESET, NULL) == 0);
        drmModeAtomicFree(request);
        drmModeDestroyPropertyBlob(fd, blob);
    }
    drmModeFreeConnector(connector);
    drmModeFreeResources(resources);
}

int main(void)
{
    char card_path[64];
    int fd;

    if (!test_devices(card_path, sizeof(card_path))) {
        printf("drmtest: no graphics device: %d checks passed\n", checks - failures);
        return failures > 0;
    }
    fd = open(card_path, O_RDWR | O_CLOEXEC);
    check("the card opened", fd >= 0);
    if (fd < 0)
        return 1;
    test_descriptor(fd);
    test_buffers(fd);
    test_sync_objects(fd);
    test_kms(fd);
    close(fd);
    if (failures > 0) {
        printf("drmtest: %d of %d checks failed\n", failures, checks);
        return 1;
    }
    printf("drmtest: all %d checks passed\n", checks);
    return 0;
}
