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
  A virtio GPU's modesetting (docs/Graphics.md, "virtio-gpu, the first
  driver"): each scanout is a CRTC with a primary plane and a cursor
  plane. Carrying out a commit compares what each scanout shows with
  the new state: a new framebuffer (or source rectangle) on the primary
  plane gets a host resource of the buffer's pages and is set on the
  scanout, then copied to the host and flushed - its damage clips only,
  when it keeps the framebuffer it had; a CRTC turned off or a primary
  plane emptied sets no resource on the scanout. The cursor plane is
  Drivers.VirtioGpuCursor's. Damage on a framebuffer that is shown
  (DIRTYFB, the display emulation's flushes) is copied and flushed the
  same way.

  There is no vblank interrupt: the KMS core's timer at the mode's rate
  stands in for it, so a flip completes at the next tick after the host
  has the picture.
}
unit Drivers.VirtioGpuKms;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.Graphics,
  Graphics.Types,
  Graphics.MemoryManager;

function GpuAtomicCheck(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
function GpuAtomicCommit(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
function GpuDirtyFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer; Clips: PDrmModeRect;
  ClipCount: LongWord): LongInt;
procedure GpuDestroyBuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject);

implementation

uses
  Abi.SystemCalls,
  Kernel.Mutex,
  Graphics.KmsState,
  Drivers.VirtioGpuState,
  Drivers.VirtioGpuQueues,
  Drivers.VirtioGpuResources,
  Drivers.VirtioGpuCursor;

const
  BytesPerPixel = 4;

function GpuAtomicCheck(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Gpu: PVirtioGpu;
  Index: LongInt;
  Plane: TKmsPlaneState;
  Framebuffer: PKmsFramebuffer;
begin
  Gpu := VirtioGpuOf(Device);
  for Index := 0 to Gpu^.ScanoutCount - 1 do
  begin
    Plane := Commit^.State.Planes[Gpu^.Scanouts[Index].PrimaryPlane];
    Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
    { The host copies lines of the resource's width: the pitch must be
      the width's, and the plane shows the framebuffer unscaled from its
      top left (a virtio scanout is the resource's rectangle). }
    if (Framebuffer <> nil) and ((Framebuffer^.Pitches[0] <> Framebuffer^.Width * BytesPerPixel) or
       (GpuFormatOf(Framebuffer^.PixelFormat) = 0) or (Plane.CrtcX <> 0) or (Plane.CrtcY <> 0)) then
      Exit(ErrorInvalidArgument);
    if Gpu^.Scanouts[Index].CursorPlane < 0 then
      Continue;
    Plane := Commit^.State.Planes[Gpu^.Scanouts[Index].CursorPlane];
    Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
    if (Framebuffer <> nil) and ((Framebuffer^.Width <> GpuCursorSize) or (Framebuffer^.Height <> GpuCursorSize) or
       (Framebuffer^.Pitches[0] <> GpuCursorSize * BytesPerPixel) or
       (Framebuffer^.PixelFormat <> DrmFormatArgb8888)) then
      Exit(ErrorInvalidArgument);
  end;
  Result := ErrorNone;
end;

{ Copies Count rectangles of the framebuffer's resource to the host and
  flushes them (all of it when Count is 0). The batch is empty. }
function SendDamage(Gpu: PVirtioGpu; Framebuffer: PKmsFramebuffer; Resource: PGpuResource; Clips: PDrmModeRect;
  Count: LongWord): Boolean;
var
  Index: LongWord;
  X1: LongInt;
  Y1: LongInt;
  X2: LongInt;
  Y2: LongInt;
  Sent: LongWord;
begin
  Result := True;
  Index := 0;
  Sent := 0;
  repeat
    if Count = 0 then
    begin
      X1 := 0;
      Y1 := 0;
      X2 := Framebuffer^.Width;
      Y2 := Framebuffer^.Height;
    end
    else
    begin
      X1 := Clips[Index].X1;
      Y1 := Clips[Index].Y1;
      X2 := Clips[Index].X2;
      Y2 := Clips[Index].Y2;
      if X1 < 0 then
        X1 := 0;
      if Y1 < 0 then
        Y1 := 0;
      if X2 > LongInt(Framebuffer^.Width) then
        X2 := Framebuffer^.Width;
      if Y2 > LongInt(Framebuffer^.Height) then
        Y2 := Framebuffer^.Height;
    end;
    Inc(Index);
    if (X2 <= X1) or (Y2 <= Y1) then
      Continue;
    CleanBufferRows(Gpu, Framebuffer^.Buffers[0], Framebuffer^.Pitches[0], Y1, Y2 - Y1);
    { Two commands a rectangle; the batch runs before it is full. }
    if Sent + 2 > GpuCommandSlots then
    begin
      Result := RunGpuCommands(@Gpu^.Gpu) and Result;
      Sent := 0;
    end;
    Result := BeginTransferToHost(@Gpu^.Gpu, Resource^.Id, Resource^.Width, X1, Y1, X2 - X1, Y2 - Y1) and
      BeginFlushResource(@Gpu^.Gpu, Resource^.Id, X1, Y1, X2 - X1, Y2 - Y1) and Result;
    Inc(Sent, 2);
  until Index >= Count;
  Result := RunGpuCommands(@Gpu^.Gpu) and Result;
end;

{ The resource a framebuffer is shown from (made when first shown). }
function FramebufferResource(Gpu: PVirtioGpu; Framebuffer: PKmsFramebuffer): PGpuResource;
begin
  Result := EnsureBufferResource(Gpu, Framebuffer^.Buffers[0], Framebuffer^.Width, Framebuffer^.Height,
    GpuFormatOf(Framebuffer^.PixelFormat));
end;

{ The damage clips of a plane's commit (nil, 0: all of it). }
procedure PlaneDamage(const Plane: TKmsPlaneState; out Clips: PDrmModeRect; out Count: LongWord);
var
  Blob: PKmsBlob;
begin
  Clips := nil;
  Count := 0;
  Blob := PKmsBlob(Plane.DamageBlobObject);
  if (Blob = nil) or (Blob^.Length = 0) then
    Exit;
  Clips := PDrmModeRect(Blob^.Data);
  Count := Blob^.Length div SizeOf(TDrmModeRect);
end;

function ShowScanout(Gpu: PVirtioGpu; Scanout: PGpuScanoutState; const Crtc: TKmsCrtcState;
  const Plane: TKmsPlaneState): Boolean;
var
  Framebuffer: PKmsFramebuffer;
  Resource: PGpuResource;
  X: LongWord;
  Y: LongWord;
  Width: LongWord;
  Height: LongWord;
  Clips: PDrmModeRect;
  Count: LongWord;
begin
  Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
  if not Crtc.Active or (Framebuffer = nil) or (Plane.Crtc <> Scanout^.Crtc) then
  begin
    Result := True;
    if Scanout^.ShownResource <> 0 then
      Result := BeginSetScanout(@Gpu^.Gpu, Scanout^.Index, 0, 0, 0, 0, 0) and RunGpuCommands(@Gpu^.Gpu);
    Scanout^.ShownResource := 0;
    Exit;
  end;
  Resource := FramebufferResource(Gpu, Framebuffer);
  if Resource = nil then
    Exit(False);
  X := Plane.SourceX shr 16;
  Y := Plane.SourceY shr 16;
  Width := Plane.SourceWidth shr 16;
  Height := Plane.SourceHeight shr 16;
  Result := True;
  if (Scanout^.ShownResource <> Resource^.Id) or (Scanout^.ShownX <> X) or (Scanout^.ShownY <> Y) or
     (Scanout^.ShownWidth <> Width) or (Scanout^.ShownHeight <> Height) then
  begin
    { A new picture: set, then all of it copied and flushed. }
    Result := BeginSetScanout(@Gpu^.Gpu, Scanout^.Index, Resource^.Id, X, Y, Width, Height) and
      RunGpuCommands(@Gpu^.Gpu);
    Scanout^.ShownResource := Resource^.Id;
    Scanout^.ShownX := X;
    Scanout^.ShownY := Y;
    Scanout^.ShownWidth := Width;
    Scanout^.ShownHeight := Height;
    Result := SendDamage(Gpu, Framebuffer, Resource, nil, 0) and Result;
    Exit;
  end;
  PlaneDamage(Plane, Clips, Count);
  if Plane.Changed then
    Result := SendDamage(Gpu, Framebuffer, Resource, Clips, Count);
end;

function GpuAtomicCommit(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Gpu: PVirtioGpu;
  Index: LongInt;
  Scanout: PGpuScanoutState;
  Crtc: TKmsCrtcState;
  Shown: Boolean;
begin
  Gpu := VirtioGpuOf(Device);
  Shown := True;
  AcquireMutex(Gpu^.Gpu.Lock);
  for Index := 0 to Gpu^.ScanoutCount - 1 do
  begin
    Scanout := @Gpu^.Scanouts[Index];
    if (Commit^.Crtcs and (LongWord(1) shl Scanout^.Crtc)) = 0 then
      Continue;
    Crtc := Commit^.State.Crtcs[Scanout^.Crtc];
    Shown := ShowScanout(Gpu, Scanout, Crtc, Commit^.State.Planes[Scanout^.PrimaryPlane]) and Shown;
    if Scanout^.CursorPlane >= 0 then
      Shown := UpdateGpuCursorPlane(Gpu, Scanout, Commit^.State.Planes[Scanout^.CursorPlane], Crtc.Active) and Shown;
  end;
  ReleaseMutex(Gpu^.Gpu.Lock);
  if Shown then
    Result := ErrorNone
  else
    Result := ErrorIo;
end;

function GpuDirtyFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer; Clips: PDrmModeRect;
  ClipCount: LongWord): LongInt;
var
  Gpu: PVirtioGpu;
  Resource: PGpuResource;
begin
  Gpu := VirtioGpuOf(Device);
  if Framebuffer = nil then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
  AcquireMutex(Gpu^.Gpu.Lock);
  { Only a framebuffer that has been shown has a resource to copy to. }
  Resource := PGpuResource(Framebuffer^.Buffers[0]^.DriverData);
  if (Resource <> nil) and (Resource^.Width = Framebuffer^.Width) and (Resource^.Height = Framebuffer^.Height) and
     not SendDamage(Gpu, Framebuffer, Resource, Clips, ClipCount) then
    Result := ErrorIo;
  ReleaseMutex(Gpu^.Gpu.Lock);
end;

procedure GpuDestroyBuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject);
var
  Gpu: PVirtioGpu;
begin
  Gpu := VirtioGpuOf(Device);
  AcquireMutex(Gpu^.Gpu.Lock);
  ReleaseBufferResource(Gpu, Buffer);
  ReleaseMutex(Gpu^.Gpu.Lock);
end;

end.
