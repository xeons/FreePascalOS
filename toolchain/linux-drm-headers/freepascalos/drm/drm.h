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
 * Stands in for the generated <freepascalos/drm/drm.h> when the layout
 * programs of the graphics interfaces are compiled over the build
 * machine's Linux headers (make c-abi-layout-test): Linux's own drm.h,
 * plus the few names the Pascal declarations give to what Linux spells
 * as macros of <asm/ioctl.h> (the parts of an ioctl number) or leaves
 * to the C library (DRM_CLOEXEC is O_CLOEXEC, from <fcntl.h>). Every
 * other name must be Linux's, with Linux's value and layout.
 */
#ifndef FPOS_LINUX_DRM_H
#define FPOS_LINUX_DRM_H

#include <fcntl.h>
#include <drm/drm.h>

#define DRM_IOCTL_DIRECTION_NONE (_IOC_NONE << _IOC_DIRSHIFT)
#define DRM_IOCTL_DIRECTION_WRITE (_IOC_WRITE << _IOC_DIRSHIFT)
#define DRM_IOCTL_DIRECTION_READ (_IOC_READ << _IOC_DIRSHIFT)
#define DRM_IOCTL_DIRECTION_READ_WRITE ((_IOC_READ | _IOC_WRITE) << _IOC_DIRSHIFT)
#define DRM_IOCTL_SIZE_SHIFT _IOC_SIZESHIFT
#define DRM_IOCTL_SIZE_MASK _IOC_SIZEMASK
#define DRM_IOCTL_TYPE (DRM_IOCTL_BASE << _IOC_TYPESHIFT)

#endif
