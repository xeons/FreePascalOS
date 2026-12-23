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
}

{
  A virtio GPU as the graphics framework sees it (docs/Graphics.md,
  "virtio-gpu, the first driver"): the framework's device record, the
  virtio queues, the host resources made for buffer objects, and what
  each scanout shows - its framebuffer's resource and its cursor - so a
  commit sends only what changed.
}
unit Drivers.VirtioGpuState;

{$mode objfpc}

interface

uses
  Kernel.Timers,
  Kernel.DeferredCalls,
  Graphics.Types,
  Drivers.VirtioGpuQueues;

const
  MaximumGpuScanouts = 8;

type
  { A host resource made for a buffer object (its DriverData). }
  PGpuResource = ^TGpuResource;
  TGpuResource = record
    Id: LongWord;
    Width: LongWord;
    Height: LongWord;
    Format: LongWord;
    Buffer: PGraphicsBufferObject;
    { Where the IOMMU translates: the buffer's pages as one run of
      device addresses (kept while the resource lives). }
    MappedAddress: QWord;
    MappedBytes: QWord;
    { Every resource of the device (made again after waking). }
    Next: PGpuResource;
  end;

  PGpuScanoutState = ^TGpuScanoutState;
  TGpuScanoutState = record
    Index: LongWord;
    Crtc: LongInt;
    PrimaryPlane: LongInt;
    CursorPlane: LongInt;
    { What the scanout shows: the resource (0: nothing) and the source
      rectangle. }
    ShownResource: LongWord;
    ShownX: LongWord;
    ShownY: LongWord;
    ShownWidth: LongWord;
    ShownHeight: LongWord;
    { The cursor: the framebuffer it was given, whether it shows, its
      hotspot's place and the hotspot. }
    CursorFramebuffer: Pointer;
    CursorResource: LongWord;
    CursorShown: Boolean;
    CursorX: LongInt;
    CursorY: LongInt;
    HotspotX: LongInt;
    HotspotY: LongInt;
    { The place last written to the log, and the timer that writes where
      the cursor came to rest. }
    LoggedX: LongInt;
    LoggedY: LongInt;
    RestTimer: TTimer;
    RestCall: TDeferredCall;
  end;

  PVirtioGpu = ^TVirtioGpu;
  TVirtioGpu = record
    Graphics: TGraphicsDevice;
    Gpu: TGpuDevice;
    Scanouts: array[0..MaximumGpuScanouts - 1] of TGpuScanoutState;
    ScanoutCount: LongInt;
    Resources: PGpuResource;
  end;

{ The virtio GPU a framework device is. }
function VirtioGpuOf(Device: PGraphicsDevice): PVirtioGpu;

implementation

function VirtioGpuOf(Device: PGraphicsDevice): PVirtioGpu;
begin
  Result := PVirtioGpu(Device^.Context);
end;

end.
