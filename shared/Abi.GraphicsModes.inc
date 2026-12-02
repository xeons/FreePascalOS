{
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
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.

  The names, numbers and record layouts are those of Linux's
  include/uapi/drm/drm_mode.h and drm_fourcc.h
  (SPDX-License-Identifier: MIT):

  Copyright (c) 2007 Dave Airlie <airlied@linux.ie>
  Copyright (c) 2007 Jakob Bornecrantz <wallbraker@gmail.com>
  Copyright (c) 2008 Red Hat Inc.
  Copyright (c) 2007-2008 Tungsten Graphics, Inc., Cedar Park, TX., USA
  Copyright (c) 2007-2008 Intel Corporation
  Copyright 2011 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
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
  OTHER DEALINGS IN THE SOFTWARE.
}

{
  Modesetting (KMS, docs/Graphics.md): the part of Linux's drm_mode.h
  (and of drm_fourcc.h: the pixel formats and modifiers) that libdrm and
  programs use, with Linux's numbers and layouts. The ioctl numbers are
  in Abi.Graphics.inc.

  Included by the unit Abi.Graphics.
}
const
  DrmDisplayModeLen = 32;
  DrmPropNameLen = 32;

  { The type of a mode. }
  DrmModeTypePreferred = 1 shl 3;
  DrmModeTypeUserdef = 1 shl 5;
  DrmModeTypeDriver = 1 shl 6;

  { The flags of a mode. }
  DrmModeFlagPhsync = 1 shl 0;
  DrmModeFlagNhsync = 1 shl 1;
  DrmModeFlagPvsync = 1 shl 2;
  DrmModeFlagNvsync = 1 shl 3;
  DrmModeFlagInterlace = 1 shl 4;
  DrmModeFlagDblscan = 1 shl 5;

  { The DPMS property. }
  DrmModeDpmsOn = 0;
  DrmModeDpmsStandby = 1;
  DrmModeDpmsSuspend = 2;
  DrmModeDpmsOff = 3;

  DrmModeLinkStatusGood = 0;
  DrmModeLinkStatusBad = 1;

  { The rotation property: one rotation, any reflections. }
  DrmModeRotate0 = 1 shl 0;
  DrmModeRotate90 = 1 shl 1;
  DrmModeRotate180 = 1 shl 2;
  DrmModeRotate270 = 1 shl 3;
  DrmModeReflectX = 1 shl 4;
  DrmModeReflectY = 1 shl 5;

  DrmModeEncoderNone = 0;
  DrmModeEncoderDac = 1;
  DrmModeEncoderTmds = 2;
  DrmModeEncoderLvds = 3;
  DrmModeEncoderVirtual = 5;
  DrmModeEncoderDsi = 6;
  DrmModeEncoderDpmst = 7;
  DrmModeEncoderDpi = 8;

  DrmModeConnectorUnknown = 0;
  DrmModeConnectorVga = 1;
  DrmModeConnectorDvii = 2;
  DrmModeConnectorDvid = 3;
  DrmModeConnectorDisplayPort = 10;
  DrmModeConnectorHdmia = 11;
  DrmModeConnectorHdmib = 12;
  DrmModeConnectorEdp = 14;
  DrmModeConnectorVirtual = 15;
  DrmModeConnectorDsi = 16;
  DrmModeConnectorDpi = 17;
  DrmModeConnectorWriteback = 18;
  DrmModeConnectorUsb = 20;

  { The flags of a property: its type and what may be done with it. }
  DrmModePropPending = 1 shl 0;
  DrmModePropRange = 1 shl 1;
  DrmModePropImmutable = 1 shl 2;
  DrmModePropEnum = 1 shl 3;
  DrmModePropBlob = 1 shl 4;
  DrmModePropBitmask = 1 shl 5;
  DrmModePropLegacyType = DrmModePropRange or DrmModePropEnum or DrmModePropBlob or DrmModePropBitmask;
  DrmModePropExtendedType = $0000FFC0;
  DrmModePropObject = 1 shl 6;
  DrmModePropSignedRange = 2 shl 6;
  DrmModePropAtomic = LongWord($80000000);

  { The types of mode objects. }
  DrmModeObjectCrtc = LongWord($CCCCCCCC);
  DrmModeObjectConnector = LongWord($C0C0C0C0);
  DrmModeObjectEncoder = LongWord($E0E0E0E0);
  DrmModeObjectMode = LongWord($DEDEDEDE);
  DrmModeObjectProperty = LongWord($B0B0B0B0);
  DrmModeObjectFb = LongWord($FBFBFBFB);
  DrmModeObjectBlob = LongWord($BBBBBBBB);
  DrmModeObjectPlane = LongWord($EEEEEEEE);
  DrmModeObjectAny = 0;

  { The flags of a framebuffer (DrmIoctlModeAddFramebuffer2). }
  DrmModeFbInterlaced = 1 shl 0;
  DrmModeFbModifiers = 1 shl 1;

  { DrmIoctlModeDirtyFramebuffer. }
  DrmModeFbDirtyAnnotateCopy = $01;
  DrmModeFbDirtyAnnotateFill = $02;
  DrmModeFbDirtyFlags = $03;
  DrmModeFbDirtyMaxClips = 256;

  { DrmIoctlModeCursor: what changes. }
  DrmModeCursorBo = $01;
  DrmModeCursorMove = $02;
  DrmModeCursorFlags = $03;

  { Page flips and atomic commits. }
  DrmModePageFlipEvent = $01;
  DrmModePageFlipAsync = $02;
  DrmModePageFlipTargetAbsolute = $4;
  DrmModePageFlipTargetRelative = $8;
  DrmModePageFlipTarget = DrmModePageFlipTargetAbsolute or DrmModePageFlipTargetRelative;
  DrmModePageFlipFlags = DrmModePageFlipEvent or DrmModePageFlipAsync or DrmModePageFlipTarget;
  DrmModeAtomicTestOnly = $0100;
  DrmModeAtomicNonblock = $0200;
  DrmModeAtomicAllowModeset = $0400;
  DrmModeAtomicFlags = DrmModePageFlipEvent or DrmModePageFlipAsync or DrmModeAtomicTestOnly or
    DrmModeAtomicNonblock or DrmModeAtomicAllowModeset;

  { The version of a format and modifier blob (IN_FORMATS). }
  FormatBlobCurrent = 1;

  { --- Pixel formats and modifiers (drm_fourcc.h) -------------------------- }

  { Four characters, the first in the low byte; little endian pixels. }
  DrmFormatRgb565 = $36314752;    { 'RG16' }
  DrmFormatXrgb8888 = $34325258;  { 'XR24': blue in the low byte, then green, red, unused }
  DrmFormatXbgr8888 = $34324258;  { 'XB24' }
  DrmFormatArgb8888 = $34325241;  { 'AR24' }
  DrmFormatAbgr8888 = $34324241;  { 'AB24' }
  DrmFormatBigEndian = LongWord($80000000);
  DrmFormatModLinear = QWord(0);
  DrmFormatModInvalid = QWord($00FFFFFFFFFFFFFF);

type
  TDrmModeModeinfo = record
    { Kilohertz. }
    Clock: LongWord;
    Hdisplay: Word;
    HsyncStart: Word;
    HsyncEnd: Word;
    Htotal: Word;
    Hskew: Word;
    Vdisplay: Word;
    VsyncStart: Word;
    VsyncEnd: Word;
    Vtotal: Word;
    Vscan: Word;
    Vrefresh: LongWord;
    Flags: LongWord;
    ModeType: LongWord;
    Name: array[0..DrmDisplayModeLen - 1] of Char;
  end;

  TDrmModeCardRes = record
    FbIdPtr: QWord;
    CrtcIdPtr: QWord;
    ConnectorIdPtr: QWord;
    EncoderIdPtr: QWord;
    CountFbs: LongWord;
    CountCrtcs: LongWord;
    CountConnectors: LongWord;
    CountEncoders: LongWord;
    MinWidth: LongWord;
    MaxWidth: LongWord;
    MinHeight: LongWord;
    MaxHeight: LongWord;
  end;

  TDrmModeCrtc = record
    SetConnectorsPtr: QWord;
    CountConnectors: LongWord;
    CrtcId: LongWord;
    FbId: LongWord;
    X: LongWord;
    Y: LongWord;
    GammaSize: LongWord;
    ModeValid: LongWord;
    Mode: TDrmModeModeinfo;
  end;

  TDrmModeSetPlane = record
    PlaneId: LongWord;
    CrtcId: LongWord;
    FbId: LongWord;
    Flags: LongWord;
    CrtcX: LongInt;
    CrtcY: LongInt;
    CrtcW: LongWord;
    CrtcH: LongWord;
    { 16.16 fixed point; height before width, as in Linux. }
    SrcX: LongWord;
    SrcY: LongWord;
    SrcH: LongWord;
    SrcW: LongWord;
  end;

  TDrmModeGetPlane = record
    PlaneId: LongWord;
    CrtcId: LongWord;
    FbId: LongWord;
    PossibleCrtcs: LongWord;
    GammaSize: LongWord;
    CountFormatTypes: LongWord;
    FormatTypePtr: QWord;
  end;

  TDrmModeGetPlaneRes = record
    PlaneIdPtr: QWord;
    CountPlanes: LongWord;
  end;

  TDrmModeGetEncoder = record
    EncoderId: LongWord;
    EncoderType: LongWord;
    CrtcId: LongWord;
    PossibleCrtcs: LongWord;
    PossibleClones: LongWord;
  end;

  TDrmModeGetConnector = record
    EncodersPtr: QWord;
    ModesPtr: QWord;
    PropsPtr: QWord;
    PropValuesPtr: QWord;
    CountModes: LongWord;
    CountProps: LongWord;
    CountEncoders: LongWord;
    EncoderId: LongWord;
    ConnectorId: LongWord;
    ConnectorType: LongWord;
    ConnectorTypeId: LongWord;
    Connection: LongWord;
    MmWidth: LongWord;
    MmHeight: LongWord;
    Subpixel: LongWord;
    Pad: LongWord;
  end;

  TDrmModePropertyEnum = record
    Value: QWord;
    Name: array[0..DrmPropNameLen - 1] of Char;
  end;

  TDrmModeGetProperty = record
    ValuesPtr: QWord;
    EnumBlobPtr: QWord;
    PropId: LongWord;
    Flags: LongWord;
    Name: array[0..DrmPropNameLen - 1] of Char;
    CountValues: LongWord;
    CountEnumBlobs: LongWord;
  end;

  TDrmModeConnectorSetProperty = record
    Value: QWord;
    PropId: LongWord;
    ConnectorId: LongWord;
  end;

  TDrmModeObjGetProperties = record
    PropsPtr: QWord;
    PropValuesPtr: QWord;
    CountProps: LongWord;
    ObjId: LongWord;
    ObjType: LongWord;
  end;

  TDrmModeObjSetProperty = record
    Value: QWord;
    PropId: LongWord;
    ObjId: LongWord;
    ObjType: LongWord;
  end;

  TDrmModeGetBlob = record
    BlobId: LongWord;
    Length: LongWord;
    Data: QWord;
  end;

  TDrmModeFbCmd = record
    FbId: LongWord;
    Width: LongWord;
    Height: LongWord;
    Pitch: LongWord;
    Bpp: LongWord;
    Depth: LongWord;
    Handle: LongWord;
  end;

  TDrmModeFbCmd2 = record
    FbId: LongWord;
    Width: LongWord;
    Height: LongWord;
    PixelFormat: LongWord;
    Flags: LongWord;
    Handles: array[0..3] of LongWord;
    Pitches: array[0..3] of LongWord;
    Offsets: array[0..3] of LongWord;
    Modifier: array[0..3] of QWord;
  end;

  TDrmModeFbDirtyCmd = record
    FbId: LongWord;
    Flags: LongWord;
    Color: LongWord;
    NumClips: LongWord;
    ClipsPtr: QWord;
  end;

  TDrmModeCursor = record
    Flags: LongWord;
    CrtcId: LongWord;
    X: LongInt;
    Y: LongInt;
    Width: LongWord;
    Height: LongWord;
    Handle: LongWord;
  end;

  TDrmModeCursor2 = record
    Flags: LongWord;
    CrtcId: LongWord;
    X: LongInt;
    Y: LongInt;
    Width: LongWord;
    Height: LongWord;
    Handle: LongWord;
    HotX: LongInt;
    HotY: LongInt;
  end;

  TDrmModeCrtcLut = record
    CrtcId: LongWord;
    GammaSize: LongWord;
    Red: QWord;
    Green: QWord;
    Blue: QWord;
  end;

  TDrmModeCrtcPageFlip = record
    CrtcId: LongWord;
    FbId: LongWord;
    Flags: LongWord;
    Reserved: LongWord;
    UserData: QWord;
  end;

  TDrmModeCreateDumb = record
    Height: LongWord;
    Width: LongWord;
    Bpp: LongWord;
    Flags: LongWord;
    Handle: LongWord;
    Pitch: LongWord;
    Size: QWord;
  end;

  TDrmModeMapDumb = record
    Handle: LongWord;
    Pad: LongWord;
    Offset: QWord;
  end;

  TDrmModeDestroyDumb = record
    Handle: LongWord;
  end;

  TDrmModeAtomic = record
    Flags: LongWord;
    CountObjs: LongWord;
    ObjsPtr: QWord;
    CountPropsPtr: QWord;
    PropsPtr: QWord;
    PropValuesPtr: QWord;
    Reserved: QWord;
    UserData: QWord;
  end;

  TDrmFormatModifierBlob = record
    Version: LongWord;
    Flags: LongWord;
    CountFormats: LongWord;
    FormatsOffset: LongWord;
    CountModifiers: LongWord;
    ModifiersOffset: LongWord;
  end;

  TDrmFormatModifier = record
    Formats: QWord;
    Offset: LongWord;
    Pad: LongWord;
    Modifier: QWord;
  end;

  TDrmModeCreateBlob = record
    Data: QWord;
    Length: LongWord;
    BlobId: LongWord;
  end;

  TDrmModeDestroyBlob = record
    BlobId: LongWord;
  end;

  { A damage rectangle (FB_DAMAGE_CLIPS, DrmIoctlModeDirtyFramebuffer):
    from (X1, Y1) to (X2, Y2), the second corner outside. }
  TDrmModeRect = record
    X1: LongInt;
    Y1: LongInt;
    X2: LongInt;
    Y2: LongInt;
  end;

  TDrmModeClosefb = record
    FbId: LongWord;
    Pad: LongWord;
  end;
