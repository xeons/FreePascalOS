# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""The C headers generated from Pascal declarations, and for each the one
place where its C names differ from the naming rule (names.py)."""

GPL_NOTICE = '''\
FreePascalOS
Copyright (C) 2026 Brandon Scott

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.'''

# For headers independent programs compile against (the system's
# interfaces, as the Pascal units they come from carry it).
LINKING_EXCEPTION_NOTICE = GPL_NOTICE + '''

As an additional permission under section 7 of the GNU General Public
License, version 3, this file is covered by the FreePascalOS Platform
Linking Exception, version 1.0: independent applications targeting
FreePascalOS may link with it under terms of their choice. See the
LICENSE.exception file for the exact terms.'''


class Interface:
    """A header made from one Pascal file (with the files it includes): an
    include file is translated whole, a unit up to its implementation.

    renamed    Pascal name -> C name, for constants, types and routines
               whose C name is not the rule's.
    members    'Record.Field' or 'Routine.Parameter' -> (C name or None,
               C type or None): a member's C name, and a C pointer type
               for a pointer-sized field (an address the Pascal side keeps
               as a QWord) or a parameter.
    skipped    Pascal name -> why it is not in the header. Nothing else is
               left out: a declaration that cannot be translated is an
               error until it is skipped here.
    uses       the interfaces whose declarations this one refers to (as
               the Pascal unit includes their files first): their headers
               are included, their constants and records known."""

    def __init__(self, name, source, header, summary, constant_prefix, type_prefix, routine_prefix='',
                 stripped_prefixes=(), renamed=None, members=None, skipped=None, notice=GPL_NOTICE, uses=()):
        self.name = name
        self.uses = tuple(uses)
        self.source = source
        self.header = header
        self.summary = summary
        self.constant_prefix = constant_prefix
        self.type_prefix = type_prefix
        self.routine_prefix = routine_prefix
        self.stripped_prefixes = stripped_prefixes
        self.renamed = renamed or {}
        self.members = members or {}
        self.skipped = skipped or {}
        self.notice = notice

    @property
    def guard(self):
        return '_' + ''.join(character if character.isalnum() else '_' for character in self.header).upper()


SYSTEM_CALLS = Interface(
    name='system-calls',
    source='shared/Abi.SystemCalls.inc',
    header='freepascalos/abi.h',
    summary='''\
The FreePascalOS system call interface for C: the call numbers, flags,
error codes and record layouts of shared/Abi.SystemCalls.inc (with
Abi.Networking.inc and Abi.EventDescriptors.inc). The calls themselves
are in <freepascalos/syscall.h>, which includes this header.

Names follow the Pascal ones: CallGetTime is FPOS_CALL_GET_TIME,
TAbiFileInformation is struct fpos_file_information and its field
SizeInBytes is size_in_bytes (an Abi prefix is dropped).''',
    constant_prefix='FPOS_',
    type_prefix='fpos_',
    stripped_prefixes=('Abi',),
    renamed={
        # IPv4 and IPv6 written with two capitals.
        'AddressFamilyIPv4': 'FPOS_ADDRESS_FAMILY_IPV4',
        'AddressFamilyIPv6': 'FPOS_ADDRESS_FAMILY_IPV6',
        # The names the C library has used since before these headers
        # were generated.
        'ChangeFieldMode': 'FPOS_CHANGE_MODE',
        'ChangeFieldOwner': 'FPOS_CHANGE_OWNER',
        'ChangeFieldGroup': 'FPOS_CHANGE_GROUP',
        'ChangeFieldModificationTime': 'FPOS_CHANGE_MODIFICATION_TIME',
        'ChangeFieldAccessTime': 'FPOS_CHANGE_ACCESS_TIME',
        'ChangeFieldTimesAreNow': 'FPOS_CHANGE_TIMES_ARE_NOW',
        'ChangeFieldNanoseconds': 'FPOS_CHANGE_NANOSECONDS',
        'ChangeFieldAccessTimeIsNow': 'FPOS_CHANGE_ACCESS_TIME_IS_NOW',
        'ChangeFieldModificationTimeIsNow': 'FPOS_CHANGE_MODIFICATION_TIME_IS_NOW',
        'PosixClockCpuScheduled': 'FPOS_CLOCK_CPU_SCHEDULED',
        'PosixClockCpuPerThread': 'FPOS_CLOCK_CPU_PER_THREAD',
        'SignalDispositionDefault': 'FPOS_SIGNAL_DEFAULT',
        'SignalDispositionIgnore': 'FPOS_SIGNAL_IGNORE',
        'SignalDispositionHandle': 'FPOS_SIGNAL_HANDLE',
    },
    members={
        # Strings and lists C passes as they are (const where the kernel
        # only reads).
        'TAbiProcessCreation.Path': (None, 'const char *'),
        'TAbiProcessCreation.Arguments': (None, 'char *const *'),
        'TAbiProcessCreation.Environment': (None, 'char *const *'),
        'TAbiProcessCreation.WorkingDirectory': (None, 'const char *'),
        'TAbiProcessCreation.Identity': (None, 'void *'),
        'TAbiProcessCreation.PassedHandles': (None, 'const int64_t *'),
        'TAbiExecution.Path': (None, 'const char *'),
        'TAbiExecution.Arguments': (None, 'char *const *'),
        'TAbiExecution.Environment': (None, 'char *const *'),
        'TAbiExecution.CloseOnExec': (None, 'const int32_t *'),
        # Addresses the Pascal side keeps as QWords.
        'TAbiLocalMessage.BufferAddress': ('buffer', 'const void *'),
        'TAbiLocalMessage.HandlesAddress': ('handles', 'int64_t *'),
        'TAbiLocalMessage.NameAddress': ('name', 'struct fpos_local_socket_name *'),
    },
    notice=LINKING_EXCEPTION_NOTICE,
)

# The example of a library's C interface (make c-header-example-test):
# its names keep the Example prefix, so the C ones need no prefix of
# their own.
EXAMPLE = Interface(
    name='example',
    source='tools/CHeaderTest/ExampleInterface.pas',
    header='example.h',
    summary='''\
The C interface of tools/CHeaderTest/ExampleLibrary, an example of a
Pascal library's flat cdecl interface translated to C.''',
    constant_prefix='',
    type_prefix='',
    routine_prefix='',
)

MIT_PERMISSION = """Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice (including the next
paragraph) shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR
OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE."""


def derived_notice(source, copyrights):
    """The notice of a header whose names and layouts are a Linux uapi
    header's (MIT)."""
    return (LINKING_EXCEPTION_NOTICE + '\n\nThe names, numbers and record layouts are those of Linux\'s\n' + source +
            ' (SPDX-License-Identifier: MIT):\n\n' + copyrights + '\n\n' + MIT_PERMISSION)


# The graphics devices (docs/Graphics.md). The Pascal names are Linux's
# words (DrmIoctlModeAtomic, TDrmModeAtomic.CountProps), so the C names are
# Linux's own (DRM_IOCTL_MODE_ATOMIC, struct drm_mode_atomic, count_props):
# no prefix is added, and where Linux runs words together or keeps small
# letters, the C name is given here.
GRAPHICS = Interface(
    name='graphics',
    source='shared/Abi.Graphics.inc',
    header='freepascalos/drm/drm.h',
    summary="""\
The graphics devices' core interface for C: the ioctl numbers,
capabilities, buffer and sync object records and events of Linux's
drm.h, with Linux's names, numbers and layouts, from
shared/Abi.Graphics.inc (docs/Graphics.md).""",
    constant_prefix='',
    type_prefix='',
    renamed={
        'DrmClientCapStereo3d': 'DRM_CLIENT_CAP_STEREO_3D',
        # Linux's enumeration drm_vblank_seq_type.
        'DrmVblankAbsolute': '_DRM_VBLANK_ABSOLUTE',
        'DrmVblankRelative': '_DRM_VBLANK_RELATIVE',
        'DrmVblankHighCrtcMask': '_DRM_VBLANK_HIGH_CRTC_MASK',
        'DrmVblankHighCrtcShift': '_DRM_VBLANK_HIGH_CRTC_SHIFT',
        'DrmVblankEvent': '_DRM_VBLANK_EVENT',
        'DrmVblankFlip': '_DRM_VBLANK_FLIP',
        'DrmVblankNextOnMiss': '_DRM_VBLANK_NEXTONMISS',
        'DrmVblankSecondary': '_DRM_VBLANK_SECONDARY',
        'DrmVblankSignal': '_DRM_VBLANK_SIGNAL',
        'DrmIoctlModeGetResources': 'DRM_IOCTL_MODE_GETRESOURCES',
        'DrmIoctlModeGetCrtc': 'DRM_IOCTL_MODE_GETCRTC',
        'DrmIoctlModeSetCrtc': 'DRM_IOCTL_MODE_SETCRTC',
        'DrmIoctlModeGetGamma': 'DRM_IOCTL_MODE_GETGAMMA',
        'DrmIoctlModeSetGamma': 'DRM_IOCTL_MODE_SETGAMMA',
        'DrmIoctlModeGetEncoder': 'DRM_IOCTL_MODE_GETENCODER',
        'DrmIoctlModeGetConnector': 'DRM_IOCTL_MODE_GETCONNECTOR',
        'DrmIoctlModeGetProperty': 'DRM_IOCTL_MODE_GETPROPERTY',
        'DrmIoctlModeSetProperty': 'DRM_IOCTL_MODE_SETPROPERTY',
        'DrmIoctlModeGetPropertyBlob': 'DRM_IOCTL_MODE_GETPROPBLOB',
        'DrmIoctlModeGetFramebuffer': 'DRM_IOCTL_MODE_GETFB',
        'DrmIoctlModeAddFramebuffer': 'DRM_IOCTL_MODE_ADDFB',
        'DrmIoctlModeRemoveFramebuffer': 'DRM_IOCTL_MODE_RMFB',
        'DrmIoctlModeDirtyFramebuffer': 'DRM_IOCTL_MODE_DIRTYFB',
        'DrmIoctlModeGetPlaneResources': 'DRM_IOCTL_MODE_GETPLANERESOURCES',
        'DrmIoctlModeGetPlane': 'DRM_IOCTL_MODE_GETPLANE',
        'DrmIoctlModeSetPlane': 'DRM_IOCTL_MODE_SETPLANE',
        'DrmIoctlModeAddFramebuffer2': 'DRM_IOCTL_MODE_ADDFB2',
        'DrmIoctlModeObjectGetProperties': 'DRM_IOCTL_MODE_OBJ_GETPROPERTIES',
        'DrmIoctlModeObjectSetProperty': 'DRM_IOCTL_MODE_OBJ_SETPROPERTY',
        'DrmIoctlModeCreatePropertyBlob': 'DRM_IOCTL_MODE_CREATEPROPBLOB',
        'DrmIoctlModeDestroyPropertyBlob': 'DRM_IOCTL_MODE_DESTROYPROPBLOB',
        'DrmIoctlModeGetFramebuffer2': 'DRM_IOCTL_MODE_GETFB2',
        'DrmIoctlModeCloseFramebuffer': 'DRM_IOCTL_MODE_CLOSEFB',
    },
    members={
        'TDrmVersion.Name': (None, 'char *'),
        'TDrmVersion.Date': (None, 'char *'),
        'TDrmVersion.Desc': (None, 'char *'),
        'TDrmUnique.Unique': (None, 'char *'),
        'TDrmSetVersion.DrmDiMajor': ('drm_di_major', None),
        'TDrmSetVersion.DrmDiMinor': ('drm_di_minor', None),
        'TDrmSetVersion.DrmDdMajor': ('drm_dd_major', None),
        'TDrmSetVersion.DrmDdMinor': ('drm_dd_minor', None),
        'TDrmWaitVblankRequest.SequenceType': ('type', None),
        'TDrmWaitVblankReply.SequenceType': ('type', None),
        'TDrmEvent.EventType': ('type', None),
    },
    notice=derived_notice('include/uapi/drm/drm.h', """\
Copyright 1999 Precision Insight, Inc., Cedar Park, Texas.
Copyright 2000 VA Linux Systems, Inc., Sunnyvale, California.
All rights reserved."""),
)

GRAPHICS_MODES = Interface(
    name='graphics-modes',
    source='shared/Abi.GraphicsModes.inc',
    header='freepascalos/drm/drm_mode.h',
    summary="""\
Modesetting for C: the constants and records of Linux's drm_mode.h (and
the pixel formats and modifiers of drm_fourcc.h) with Linux's names,
numbers and layouts, from shared/Abi.GraphicsModes.inc
(docs/Graphics.md).""",
    constant_prefix='',
    type_prefix='',
    renamed={
        'DrmModeConnectorUnknown': 'DRM_MODE_CONNECTOR_Unknown',
        'DrmModeConnectorDisplayPort': 'DRM_MODE_CONNECTOR_DisplayPort',
        'DrmModeConnectorEdp': 'DRM_MODE_CONNECTOR_eDP',
        'DrmModeRotate0': 'DRM_MODE_ROTATE_0',
        'DrmModeRotate90': 'DRM_MODE_ROTATE_90',
        'DrmModeRotate180': 'DRM_MODE_ROTATE_180',
        'DrmModeRotate270': 'DRM_MODE_ROTATE_270',
    },
    members={
        'TDrmModeModeinfo.ModeType': ('type', None),
    },
    notice=derived_notice('include/uapi/drm/drm_mode.h and drm_fourcc.h', """\
Copyright (c) 2007 Dave Airlie <airlied@linux.ie>
Copyright (c) 2007 Jakob Bornecrantz <wallbraker@gmail.com>
Copyright (c) 2008 Red Hat Inc.
Copyright (c) 2007-2008 Tungsten Graphics, Inc., Cedar Park, TX., USA
Copyright (c) 2007-2008 Intel Corporation
Copyright 2011 Intel Corporation"""),
)

GRAPHICS_VIRTIO = Interface(
    name='graphics-virtio',
    source='shared/Abi.GraphicsVirtio.inc',
    header='freepascalos/drm/virtgpu_drm.h',
    summary="""\
The virtio GPU's own ioctls for C (Linux's virtgpu_drm.h), with Linux's
names, numbers and layouts, from shared/Abi.GraphicsVirtio.inc
(docs/Graphics.md).""",
    constant_prefix='',
    type_prefix='',
    uses=(GRAPHICS,),
    renamed={
        'VirtgpuParam3dFeatures': 'VIRTGPU_PARAM_3D_FEATURES',
        'VirtgpuParamSupportedCapsetIds': 'VIRTGPU_PARAM_SUPPORTED_CAPSET_IDs',
        'VirtgpuBlobMemHost3d': 'VIRTGPU_BLOB_MEM_HOST3D',
        'VirtgpuBlobMemHost3dGuest': 'VIRTGPU_BLOB_MEM_HOST3D_GUEST',
        'TDrmVirtgpu3dBox': 'drm_virtgpu_3d_box',
        'TDrmVirtgpu3dTransferToHost': 'drm_virtgpu_3d_transfer_to_host',
        'TDrmVirtgpu3dTransferFromHost': 'drm_virtgpu_3d_transfer_from_host',
        'TDrmVirtgpu3dWait': 'drm_virtgpu_3d_wait',
    },
    notice=derived_notice('include/uapi/drm/virtgpu_drm.h', """\
Copyright 2013 Red Hat
All Rights Reserved."""),
)

GRAPHICS_INTEL = Interface(
    name='graphics-intel',
    source='shared/Abi.GraphicsIntel.inc',
    header='freepascalos/drm/i915_drm.h',
    summary="""\
The i915 driver's own ioctls for C (the subset of Linux's i915_drm.h that
Mesa's iris and ANV use on Gen12), with Linux's names, numbers and
layouts, from shared/Abi.GraphicsIntel.inc (docs/Graphics.md).""",
    constant_prefix='',
    type_prefix='',
    uses=(GRAPHICS,),
    renamed={
        'ExecObjectSupports48bAddress': 'EXEC_OBJECT_SUPPORTS_48B_ADDRESS',
        'I915Bit6SwizzleNone': 'I915_BIT_6_SWIZZLE_NONE',
    },
    members={
        'TDrmI915GemExecbuffer2.Dr1': ('DR1', None),
        'TDrmI915GemExecbuffer2.Dr4': ('DR4', None),
    },
    notice=derived_notice('include/uapi/drm/i915_drm.h', """\
Copyright 2003 Tungsten Graphics, Inc., Cedar Park, Texas.
All Rights Reserved."""),
)

GRAPHICS_SYSTEM = Interface(
    name='graphics-system',
    source='shared/Abi.GraphicsSystem.inc',
    header='freepascalos/drm/fpos_drm.h',
    summary="""\
What FreePascalOS's graphics devices have beyond Linux's interface, for
C: DRM_IOCTL_FPOS_GET_NODE (which node and device a handle is) and the
values Linux keeps out of its kernel headers, from
shared/Abi.GraphicsSystem.inc (docs/Graphics.md).""",
    constant_prefix='',
    type_prefix='',
    notice=LINKING_EXCEPTION_NOTICE,
)

INTERFACES = {interface.name: interface
              for interface in (SYSTEM_CALLS, EXAMPLE, GRAPHICS, GRAPHICS_MODES, GRAPHICS_VIRTIO, GRAPHICS_INTEL,
                                GRAPHICS_SYSTEM)}
