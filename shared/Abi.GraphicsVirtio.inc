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
  include/uapi/drm/virtgpu_drm.h:

  Copyright 2013 Red Hat
  All Rights Reserved.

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
  THE AUTHORS AND/OR ITS SUPPLIERS BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}

{
  The virtio GPU's own ioctls (Linux's virtgpu_drm.h): the driver range
  (DrmCommandBase + n) of a virtio_gpu node, what Mesa's virgl and venus
  drivers use. Included by the unit Abi.Graphics.
}
const
  DrmVirtgpuMap = $01;
  DrmVirtgpuExecbuffer = $02;
  DrmVirtgpuGetparam = $03;
  DrmVirtgpuResourceCreate = $04;
  DrmVirtgpuResourceInfo = $05;
  DrmVirtgpuTransferFromHost = $06;
  DrmVirtgpuTransferToHost = $07;
  DrmVirtgpuWait = $08;
  DrmVirtgpuGetCaps = $09;
  DrmVirtgpuResourceCreateBlob = $0A;
  DrmVirtgpuContextInit = $0B;

  VirtgpuExecbufFenceFdIn = $01;
  VirtgpuExecbufFenceFdOut = $02;
  VirtgpuExecbufRingIdx = $04;
  VirtgpuExecbufFlags = VirtgpuExecbufFenceFdIn or VirtgpuExecbufFenceFdOut or VirtgpuExecbufRingIdx;
  VirtgpuExecbufSyncobjReset = $01;
  VirtgpuExecbufSyncobjFlags = VirtgpuExecbufSyncobjReset;

  { The parameters of DrmIoctlVirtgpuGetparam. }
  VirtgpuParam3dFeatures = 1;
  VirtgpuParamCapsetQueryFix = 2;
  VirtgpuParamResourceBlob = 3;
  VirtgpuParamHostVisible = 4;
  VirtgpuParamCrossDevice = 5;
  VirtgpuParamContextInit = 6;
  VirtgpuParamSupportedCapsetIds = 7;
  VirtgpuParamExplicitDebugName = 8;
  VirtgpuParamBlobAlignment = 9;

  VirtgpuWaitNowait = 1;

  VirtgpuDrmCapsetVirgl = 1;
  VirtgpuDrmCapsetVirgl2 = 2;
  VirtgpuDrmCapsetGfxstreamVulkan = 3;
  VirtgpuDrmCapsetVenus = 4;
  VirtgpuDrmCapsetCrossDomain = 5;
  VirtgpuDrmCapsetDrm = 6;

  VirtgpuBlobMemGuest = $0001;
  VirtgpuBlobMemHost3d = $0002;
  VirtgpuBlobMemHost3dGuest = $0003;
  VirtgpuBlobFlagUseMappable = $0001;
  VirtgpuBlobFlagUseShareable = $0002;
  VirtgpuBlobFlagUseCrossDevice = $0004;

  VirtgpuContextParamCapsetId = $0001;
  VirtgpuContextParamNumRings = $0002;
  VirtgpuContextParamPollRingsMask = $0003;
  VirtgpuContextParamDebugName = $0004;

  VirtgpuEventFenceSignaled = LongWord($90000000);

  DrmIoctlVirtgpuMap = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuMap);
  DrmIoctlVirtgpuExecbuffer = DrmIoctlDirectionReadWrite or (64 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuExecbuffer);
  DrmIoctlVirtgpuGetparam = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuGetparam);
  DrmIoctlVirtgpuResourceCreate = DrmIoctlDirectionReadWrite or (56 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuResourceCreate);
  DrmIoctlVirtgpuResourceInfo = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuResourceInfo);
  DrmIoctlVirtgpuTransferFromHost = DrmIoctlDirectionReadWrite or (44 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuTransferFromHost);
  DrmIoctlVirtgpuTransferToHost = DrmIoctlDirectionReadWrite or (44 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuTransferToHost);
  DrmIoctlVirtgpuWait = DrmIoctlDirectionReadWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuWait);
  DrmIoctlVirtgpuGetCaps = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuGetCaps);
  DrmIoctlVirtgpuResourceCreateBlob = DrmIoctlDirectionReadWrite or (56 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuResourceCreateBlob);
  DrmIoctlVirtgpuContextInit = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmVirtgpuContextInit);

type
  TDrmVirtgpuMap = record
    { For mmap on the node's handle. }
    Offset: QWord;
    Handle: LongWord;
    Pad: LongWord;
  end;

  TDrmVirtgpuExecbufferSyncobj = record
    Handle: LongWord;
    Flags: LongWord;
    Point: QWord;
  end;

  TDrmVirtgpuExecbuffer = record
    Flags: LongWord;
    Size: LongWord;
    { The address of Size bytes of commands. }
    Command: QWord;
    BoHandles: QWord;
    NumBoHandles: LongWord;
    FenceFd: LongInt;
    RingIdx: LongWord;
    SyncobjStride: LongWord;
    NumInSyncobjs: LongWord;
    NumOutSyncobjs: LongWord;
    InSyncobjs: QWord;
    OutSyncobjs: QWord;
  end;

  TDrmVirtgpuGetparam = record
    Param: QWord;
    { The address of an int the value is written to. }
    Value: QWord;
  end;

  TDrmVirtgpuResourceCreate = record
    Target: LongWord;
    Format: LongWord;
    Bind: LongWord;
    Width: LongWord;
    Height: LongWord;
    Depth: LongWord;
    ArraySize: LongWord;
    LastLevel: LongWord;
    NrSamples: LongWord;
    Flags: LongWord;
    BoHandle: LongWord;
    ResHandle: LongWord;
    Size: LongWord;
    Stride: LongWord;
  end;

  TDrmVirtgpuResourceInfo = record
    BoHandle: LongWord;
    ResHandle: LongWord;
    Size: LongWord;
    BlobMem: LongWord;
  end;

  TDrmVirtgpu3dBox = record
    X: LongWord;
    Y: LongWord;
    Z: LongWord;
    W: LongWord;
    H: LongWord;
    D: LongWord;
  end;

  TDrmVirtgpu3dTransferToHost = record
    BoHandle: LongWord;
    Box: TDrmVirtgpu3dBox;
    Level: LongWord;
    Offset: LongWord;
    Stride: LongWord;
    LayerStride: LongWord;
  end;

  TDrmVirtgpu3dTransferFromHost = record
    BoHandle: LongWord;
    Box: TDrmVirtgpu3dBox;
    Level: LongWord;
    Offset: LongWord;
    Stride: LongWord;
    LayerStride: LongWord;
  end;

  TDrmVirtgpu3dWait = record
    Handle: LongWord;
    Flags: LongWord;
  end;

  TDrmVirtgpuGetCaps = record
    CapSetId: LongWord;
    CapSetVer: LongWord;
    Addr: QWord;
    Size: LongWord;
    Pad: LongWord;
  end;

  TDrmVirtgpuResourceCreateBlob = record
    BlobMem: LongWord;
    BlobFlags: LongWord;
    BoHandle: LongWord;
    ResHandle: LongWord;
    Size: QWord;
    Pad: LongWord;
    CmdSize: LongWord;
    Cmd: QWord;
    BlobId: QWord;
    BlobHints: LongWord;
    Pad2: LongWord;
  end;

  TDrmVirtgpuContextSetParam = record
    Param: QWord;
    Value: QWord;
  end;

  TDrmVirtgpuContextInit = record
    NumParams: LongWord;
    Pad: LongWord;
    CtxSetParams: QWord;
  end;
