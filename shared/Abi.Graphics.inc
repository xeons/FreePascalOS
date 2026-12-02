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
  include/uapi/drm/drm.h (SPDX-License-Identifier: MIT):

  Copyright 1999 Precision Insight, Inc., Cedar Park, Texas.
  Copyright 2000 VA Linux Systems, Inc., Sunnyvale, California.
  All rights reserved.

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
  VA LINUX SYSTEMS AND/OR ITS SUPPLIERS BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}

{
  The graphics devices' core interface (docs/Graphics.md): the part of
  Linux's drm.h that libdrm and Mesa use - the ioctl numbers (the mode
  ioctls' too), capabilities, buffer and sync object records and events -
  with Linux's numbers and layouts, so their own copies of Linux's
  headers work unchanged. The records of the mode ioctls are in
  Abi.GraphicsModes.inc.

  An ioctl number is Linux's encoding: the direction in bits 30-31 (1
  the program writes the record, 2 it reads it, 3 both), the record's
  size in bits 16-29, the type ('d') in bits 8-15 and the number in bits
  0-7. A program's ioctl reaches the kernel as CallControlHandleWithData
  (or CallControlHandle without a record) with this number as the code.

  Included by the unit Abi.Graphics.
}
const
  { --- Ioctl numbers ------------------------------------------------------ }

  DrmIoctlBase = 100; { 'd' }
  { Bits of an ioctl number: the direction, the size, the type. }
  DrmIoctlDirectionNone = 0;
  DrmIoctlDirectionWrite = LongWord(1) shl 30;
  DrmIoctlDirectionRead = LongWord(2) shl 30;
  DrmIoctlDirectionReadWrite = LongWord(3) shl 30;
  DrmIoctlSizeShift = 16;
  DrmIoctlSizeMask = $3FFF;
  DrmIoctlType = DrmIoctlBase shl 8;
  { The driver's own ioctls are DrmCommandBase + n, below DrmCommandEnd. }
  DrmCommandBase = $40;
  DrmCommandEnd = $A0;

  DrmIoctlVersion = DrmIoctlDirectionReadWrite or (64 shl DrmIoctlSizeShift) or DrmIoctlType or $00;
  DrmIoctlGetUnique = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $01;
  DrmIoctlGetMagic = DrmIoctlDirectionRead or (4 shl DrmIoctlSizeShift) or DrmIoctlType or $02;
  DrmIoctlSetVersion = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $07;
  DrmIoctlGemClose = DrmIoctlDirectionWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or $09;
  DrmIoctlGemFlink = DrmIoctlDirectionReadWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or $0A;
  DrmIoctlGemOpen = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $0B;
  DrmIoctlGetCap = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $0C;
  DrmIoctlSetClientCap = DrmIoctlDirectionWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $0D;
  DrmIoctlAuthMagic = DrmIoctlDirectionWrite or (4 shl DrmIoctlSizeShift) or DrmIoctlType or $11;
  DrmIoctlSetMaster = DrmIoctlDirectionNone or DrmIoctlType or $1E;
  DrmIoctlDropMaster = DrmIoctlDirectionNone or DrmIoctlType or $1F;
  DrmIoctlPrimeHandleToFd = DrmIoctlDirectionReadWrite or (12 shl DrmIoctlSizeShift) or DrmIoctlType or $2D;
  DrmIoctlPrimeFdToHandle = DrmIoctlDirectionReadWrite or (12 shl DrmIoctlSizeShift) or DrmIoctlType or $2E;
  DrmIoctlWaitVblank = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $3A;
  DrmIoctlCrtcGetSequence = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $3B;
  DrmIoctlCrtcQueueSequence = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $3C;

  DrmIoctlModeGetResources = DrmIoctlDirectionReadWrite or (64 shl DrmIoctlSizeShift) or DrmIoctlType or $A0;
  DrmIoctlModeGetCrtc = DrmIoctlDirectionReadWrite or (104 shl DrmIoctlSizeShift) or DrmIoctlType or $A1;
  DrmIoctlModeSetCrtc = DrmIoctlDirectionReadWrite or (104 shl DrmIoctlSizeShift) or DrmIoctlType or $A2;
  DrmIoctlModeCursor = DrmIoctlDirectionReadWrite or (28 shl DrmIoctlSizeShift) or DrmIoctlType or $A3;
  DrmIoctlModeGetGamma = DrmIoctlDirectionReadWrite or (32 shl DrmIoctlSizeShift) or DrmIoctlType or $A4;
  DrmIoctlModeSetGamma = DrmIoctlDirectionReadWrite or (32 shl DrmIoctlSizeShift) or DrmIoctlType or $A5;
  DrmIoctlModeGetEncoder = DrmIoctlDirectionReadWrite or (20 shl DrmIoctlSizeShift) or DrmIoctlType or $A6;
  DrmIoctlModeGetConnector = DrmIoctlDirectionReadWrite or (80 shl DrmIoctlSizeShift) or DrmIoctlType or $A7;
  DrmIoctlModeGetProperty = DrmIoctlDirectionReadWrite or (64 shl DrmIoctlSizeShift) or DrmIoctlType or $AA;
  DrmIoctlModeSetProperty = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $AB;
  DrmIoctlModeGetPropertyBlob = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $AC;
  DrmIoctlModeGetFramebuffer = DrmIoctlDirectionReadWrite or (28 shl DrmIoctlSizeShift) or DrmIoctlType or $AD;
  DrmIoctlModeAddFramebuffer = DrmIoctlDirectionReadWrite or (28 shl DrmIoctlSizeShift) or DrmIoctlType or $AE;
  { The record is the framebuffer's id alone (a LongWord). }
  DrmIoctlModeRemoveFramebuffer = DrmIoctlDirectionReadWrite or (4 shl DrmIoctlSizeShift) or DrmIoctlType or $AF;
  DrmIoctlModePageFlip = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $B0;
  DrmIoctlModeDirtyFramebuffer = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $B1;
  DrmIoctlModeCreateDumb = DrmIoctlDirectionReadWrite or (32 shl DrmIoctlSizeShift) or DrmIoctlType or $B2;
  DrmIoctlModeMapDumb = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $B3;
  DrmIoctlModeDestroyDumb = DrmIoctlDirectionReadWrite or (4 shl DrmIoctlSizeShift) or DrmIoctlType or $B4;
  DrmIoctlModeGetPlaneResources = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $B5;
  DrmIoctlModeGetPlane = DrmIoctlDirectionReadWrite or (32 shl DrmIoctlSizeShift) or DrmIoctlType or $B6;
  DrmIoctlModeSetPlane = DrmIoctlDirectionReadWrite or (48 shl DrmIoctlSizeShift) or DrmIoctlType or $B7;
  DrmIoctlModeAddFramebuffer2 = DrmIoctlDirectionReadWrite or (104 shl DrmIoctlSizeShift) or DrmIoctlType or $B8;
  DrmIoctlModeObjectGetProperties = DrmIoctlDirectionReadWrite or (32 shl DrmIoctlSizeShift) or DrmIoctlType or $B9;
  DrmIoctlModeObjectSetProperty = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $BA;
  DrmIoctlModeCursor2 = DrmIoctlDirectionReadWrite or (36 shl DrmIoctlSizeShift) or DrmIoctlType or $BB;
  DrmIoctlModeAtomic = DrmIoctlDirectionReadWrite or (56 shl DrmIoctlSizeShift) or DrmIoctlType or $BC;
  DrmIoctlModeCreatePropertyBlob = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $BD;
  DrmIoctlModeDestroyPropertyBlob = DrmIoctlDirectionReadWrite or (4 shl DrmIoctlSizeShift) or DrmIoctlType or $BE;
  DrmIoctlSyncobjCreate = DrmIoctlDirectionReadWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or $BF;
  DrmIoctlSyncobjDestroy = DrmIoctlDirectionReadWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or $C0;
  DrmIoctlSyncobjHandleToFd = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $C1;
  DrmIoctlSyncobjFdToHandle = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $C2;
  DrmIoctlSyncobjWait = DrmIoctlDirectionReadWrite or (40 shl DrmIoctlSizeShift) or DrmIoctlType or $C3;
  DrmIoctlSyncobjReset = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $C4;
  DrmIoctlSyncobjSignal = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or $C5;
  DrmIoctlSyncobjTimelineWait = DrmIoctlDirectionReadWrite or (48 shl DrmIoctlSizeShift) or DrmIoctlType or $CA;
  DrmIoctlSyncobjQuery = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $CB;
  DrmIoctlSyncobjTransfer = DrmIoctlDirectionReadWrite or (32 shl DrmIoctlSizeShift) or DrmIoctlType or $CC;
  DrmIoctlSyncobjTimelineSignal = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or $CD;
  DrmIoctlModeGetFramebuffer2 = DrmIoctlDirectionReadWrite or (104 shl DrmIoctlSizeShift) or DrmIoctlType or $CE;
  DrmIoctlModeCloseFramebuffer = DrmIoctlDirectionReadWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or $D0;

  { --- Capabilities (DrmIoctlGetCap) ---------------------------------------- }

  DrmCapDumbBuffer = $1;
  DrmCapVblankHighCrtc = $2;
  DrmCapDumbPreferredDepth = $3;
  DrmCapDumbPreferShadow = $4;
  DrmCapPrime = $5;
  DrmPrimeCapImport = $1;
  DrmPrimeCapExport = $2;
  DrmCapTimestampMonotonic = $6;
  DrmCapAsyncPageFlip = $7;
  DrmCapCursorWidth = $8;
  DrmCapCursorHeight = $9;
  DrmCapAddfb2Modifiers = $10;
  DrmCapPageFlipTarget = $11;
  DrmCapCrtcInVblankEvent = $12;
  DrmCapSyncobj = $13;
  DrmCapSyncobjTimeline = $14;
  DrmCapAtomicAsyncPageFlip = $15;

  { --- Client capabilities (DrmIoctlSetClientCap) ---------------------------- }

  DrmClientCapStereo3d = 1;
  DrmClientCapUniversalPlanes = 2;
  DrmClientCapAtomic = 3;
  DrmClientCapAspectRatio = 4;
  DrmClientCapWritebackConnectors = 5;
  DrmClientCapCursorPlaneHotspot = 6;

  { --- Buffers shared as handles ---------------------------------------- }

  { The flags of DrmIoctlPrimeHandleToFd: the C library's O_CLOEXEC and
    O_RDWR (Linux's values; the handle is the descriptor). }
  DrmCloexec = $80000;
  DrmRdwr = $2;

  { --- Sync objects --------------------------------------------------------- }

  DrmSyncobjCreateSignaled = 1;
  DrmSyncobjFdToHandleFlagsImportSyncFile = 1;
  DrmSyncobjFdToHandleFlagsTimeline = 2;
  DrmSyncobjHandleToFdFlagsExportSyncFile = 1;
  DrmSyncobjHandleToFdFlagsTimeline = 2;
  DrmSyncobjWaitFlagsWaitAll = 1;
  DrmSyncobjWaitFlagsWaitForSubmit = 2;
  DrmSyncobjWaitFlagsWaitAvailable = 4;
  DrmSyncobjWaitFlagsWaitDeadline = 8;
  DrmSyncobjQueryFlagsLastSubmitted = 1;

  { --- Vblank --------------------------------------------------------------- }

  { The type of a vblank wait: absolute or relative, with flags. }
  DrmVblankAbsolute = $0;
  DrmVblankRelative = $1;
  DrmVblankHighCrtcMask = $3E;
  DrmVblankHighCrtcShift = 1;
  DrmVblankEvent = $4000000;
  DrmVblankFlip = $8000000;
  DrmVblankNextOnMiss = $10000000;
  DrmVblankSecondary = $20000000;
  DrmVblankSignal = $40000000;
  DrmCrtcSequenceRelative = 1;
  DrmCrtcSequenceNextOnMiss = 2;

  { --- Events (read from a node's handle) ----------------------------------- }

  DrmEventVblank = $01;
  DrmEventFlipComplete = $02;
  DrmEventCrtcSequence = $03;

type
  TDrmVersion = record
    VersionMajor: LongInt;
    VersionMinor: LongInt;
    VersionPatchlevel: LongInt;
    { Each string's buffer and its length in, the string's length out
      (copied as far as the buffer goes, not terminated). }
    NameLen: QWord;
    Name: QWord;
    DateLen: QWord;
    Date: QWord;
    DescLen: QWord;
    Desc: QWord;
  end;

  TDrmUnique = record
    UniqueLen: QWord;
    Unique: QWord;
  end;

  TDrmAuth = record
    Magic: LongWord;
  end;

  TDrmSetVersion = record
    DrmDiMajor: LongInt;
    DrmDiMinor: LongInt;
    DrmDdMajor: LongInt;
    DrmDdMinor: LongInt;
  end;

  TDrmGemClose = record
    Handle: LongWord;
    Pad: LongWord;
  end;

  TDrmGemFlink = record
    Handle: LongWord;
    Name: LongWord;
  end;

  TDrmGemOpen = record
    Name: LongWord;
    Handle: LongWord;
    Size: QWord;
  end;

  TDrmGetCap = record
    Capability: QWord;
    Value: QWord;
  end;

  TDrmSetClientCap = record
    Capability: QWord;
    Value: QWord;
  end;

  TDrmPrimeHandle = record
    Handle: LongWord;
    { DrmCloexec, DrmRdwr. }
    Flags: LongWord;
    { The shared buffer's handle. }
    Fd: LongInt;
  end;

  TDrmSyncobjCreate = record
    Handle: LongWord;
    Flags: LongWord;
  end;

  TDrmSyncobjDestroy = record
    Handle: LongWord;
    Pad: LongWord;
  end;

  TDrmSyncobjHandle = record
    Handle: LongWord;
    Flags: LongWord;
    Fd: LongInt;
    Pad: LongWord;
    Point: QWord;
  end;

  TDrmSyncobjTransfer = record
    SrcHandle: LongWord;
    DstHandle: LongWord;
    SrcPoint: QWord;
    DstPoint: QWord;
    Flags: LongWord;
    Pad: LongWord;
  end;

  TDrmSyncobjWait = record
    { The address of CountHandles LongWord handles. }
    Handles: QWord;
    { Absolute, CLOCK_MONOTONIC. }
    TimeoutNsec: Int64;
    CountHandles: LongWord;
    Flags: LongWord;
    FirstSignaled: LongWord;
    Pad: LongWord;
    DeadlineNsec: QWord;
  end;

  TDrmSyncobjTimelineWait = record
    Handles: QWord;
    { The address of CountHandles QWord points. }
    Points: QWord;
    TimeoutNsec: Int64;
    CountHandles: LongWord;
    Flags: LongWord;
    FirstSignaled: LongWord;
    Pad: LongWord;
    DeadlineNsec: QWord;
  end;

  TDrmSyncobjArray = record
    Handles: QWord;
    CountHandles: LongWord;
    Pad: LongWord;
  end;

  TDrmSyncobjTimelineArray = record
    Handles: QWord;
    Points: QWord;
    CountHandles: LongWord;
    Flags: LongWord;
  end;

  { DrmIoctlWaitVblank's record is a union of these two (24 bytes). }
  TDrmWaitVblankRequest = record
    { DrmVblank*. }
    SequenceType: LongWord;
    Sequence: LongWord;
    Signal: QWord;
  end;

  TDrmWaitVblankReply = record
    SequenceType: LongWord;
    Sequence: LongWord;
    TvalSec: Int64;
    TvalUsec: Int64;
  end;

  TDrmCrtcGetSequence = record
    CrtcId: LongWord;
    Active: LongWord;
    Sequence: QWord;
    SequenceNs: Int64;
  end;

  TDrmCrtcQueueSequence = record
    CrtcId: LongWord;
    Flags: LongWord;
    Sequence: QWord;
    UserData: QWord;
  end;

  { Every event read from a node starts with this. }
  TDrmEvent = record
    EventType: LongWord;
    Length: LongWord;
  end;

  { DrmEventVblank and DrmEventFlipComplete. }
  TDrmEventVblank = record
    Base: TDrmEvent;
    UserData: QWord;
    TvSec: LongWord;
    TvUsec: LongWord;
    Sequence: LongWord;
    CrtcId: LongWord;
  end;

  TDrmEventCrtcSequence = record
    Base: TDrmEvent;
    UserData: QWord;
    TimeNs: Int64;
    Sequence: QWord;
  end;
