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
  The AMD driver's first KMS (docs/architecture/amd-graphics.md, "Display: DC through
  DMCUB", "Taking over the GOP's framebuffer"): before DC is translated,
  the pipes the GOP lit are a KMS device as they are - a CRTC per lit
  pipe in the GOP's mode (its totals as the OTG has them, the refresh
  measured from the OTG's frame counter), a primary plane each that
  shows framebuffers in VRAM (dumb buffers are made there:
  BufferDeviceMemory), a connector of an unknown kind. A commit writes
  the HUBP's surface address (high, then low: the low write latches the
  flip at the next vertical blank) and its pitch; no mode can be
  changed, no plane scaled or moved, and a plane turned off shows the
  GOP's framebuffer again (which stays reserved), so the console comes
  back whenever a program lets go. Vblanks are the framework's timer at
  the measured rate until the IH delivers the OTG's interrupts.

  The KMS device is /dev/dri/cardN only: the firmware's display device
  (/dev/display) stays the console's and the display server's until
  the display emulation can replace it in place (next step).

  A GPU with no lit pipe - a laptop's discrete GPU, whose frames the
  integrated GPU shows, or a card with no monitor - gets no KMS device:
  that is said and is not a failure (the driver goes on without the
  display). The registers come from AmdGpu.DisplayRegisters, the same
  code for DCN 3.0.2, 3.2.0, 3.2.1 and 4.0.1.

  The surface programming follows Linux's
  drivers/gpu/drm/amd/display/dc/hubp/dcn20/dcn20_hubp.c
  (hubp2_program_surface_flip_and_addr), which carries this notice:

  Copyright 2012-17 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.Kms;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

type
  TAmdKmsStart = (
    { /dev/dri/cardN registered on the lit pipes. }
    AmdKmsStarted,
    { No pipe the firmware lit scans out of this GPU's VRAM: nothing to
      take over (a laptop's discrete GPU, a card without a monitor). }
    AmdKmsNoLitPipe,
    AmdKmsFailed);

{ Registers the GOP's pipes as a KMS device. The screen is untouched
  whatever it returns; everything is logged. }
function StartAmdKms(Gpu: PAmdGpu): TAmdKmsStart;

{ amdgpu_pci_remove's drm_dev_unplug and drm_atomic_helper_shutdown for
  the KMS device (Graphics.DeviceUnplug): the commit that turns every
  CRTC off shows the GOP's framebuffer again on each pipe (this
  driver's way to turn a pipe "off" without DC), so the console is
  back on the firmware's framebuffer. The display audio goes first. }
procedure StopAmdKms(Gpu: PAmdGpu);
{ The KMS record freed (drm_dev_put), or kept as the kernel's while a
  shared buffer still names it. }
procedure RemoveAmdKms(Gpu: PAmdGpu);

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.Pci,
  Io.Dma,
  Debug.Output,
  Drivers.GraphicsOptions,
  Drivers.Edid,
  Graphics.RangeAllocator,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.Types,
  Graphics.Devices,
  Graphics.DeviceUnplug,
  Kernel.LedgerOwners,
  AmdGpu.Discovery,
  AmdGpu.RegisterTypes,
  AmdGpu.Registers,
  AmdGpu.Log,
  AmdGpu.DisplayRegisters,
  AmdGpu.AudioPorts;

const
  BytesPerPixel = 4;
  { Linear surfaces: lines of whole 256-byte blocks. }
  PitchAlignment = 256;
  SurfaceAlignment = 64 * 1024;
  UnplugWaitMilliseconds = 5000;
  PciSubsystemVendorOffset = $2C;
  PciSubsystemOffset = $2E;
  RefreshSampleMilliseconds = 250;

  Formats: array[0..1] of LongWord = (DrmFormatXrgb8888, DrmFormatArgb8888);

type
  TAmdKmsPipe = record
    Pipe: LongInt;
    Crtc: LongInt;
    PrimaryPlane: LongInt;
    Mode: TDrmModeModeinfo;
    Connector: LongInt;
    { AmdGpu.Panel's sink on the pipe, -1 if none. }
    Sink: LongInt;
    { What the HUBP was given last. }
    ShownAddress: QWord;
    ShownPitchPixels: LongWord;
  end;

  PAmdKms = ^TAmdKms;
  TAmdKms = record
    Graphics: TGraphicsDevice;
    Gpu: PAmdGpu;
    Pipes: array[0..MaximumAmdDisplayPipes - 1] of TAmdKmsPipe;
    PipeCount: LongInt;
    { VRAM for buffers: the window above what the bring-up took. }
    VramLock: TMutex;
    Vram: TRangeAllocator;
  end;

var
  Operations: TGraphicsDriverOperations;

function KmsOf(Device: PGraphicsDevice): PAmdKms;
begin
  Result := PAmdKms(Device^.Context);
end;

{ --- The HUBP and the OTG -------------------------------------------------- }

function FrameCount(Gpu: PAmdGpu; Pipe: LongInt): LongWord;
begin
  Result := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, Gpu^.Dcn.Pipes[Pipe].OtgFrameCount), Gpu^.Dcn.FrameCount);
end;

{ Frames counted over a quarter of a second, rounded to whole hertz. }
function MeasureRefresh(Gpu: PAmdGpu; Pipe: LongInt): LongWord;
var
  First: LongWord;
  Last: LongWord;
  Started: QWord;
  Elapsed: QWord;
begin
  First := FrameCount(Gpu, Pipe);
  Started := UptimeMilliseconds;
  SleepMilliseconds(RefreshSampleMilliseconds);
  Last := FrameCount(Gpu, Pipe);
  Elapsed := UptimeMilliseconds - Started;
  Result := 60;
  if (Elapsed = 0) or (Last = First) then
    Exit;
  Result := (((Last - First) and $FFFFFF) * 1000 + Elapsed div 2) div Elapsed;
  if (Result < 23) or (Result > 500) then
    Result := 60;
end;

{ hubp2_program_surface_flip_and_addr: the pitch, flip on vsync (type
  0), the address's high half, then the low half, which latches it. }
procedure ShowSurface(Gpu: PAmdGpu; Pipe: LongInt; Address: QWord; PitchPixels: LongWord);
var
  Registers: ^TAmdDcnPipeRegisters;
begin
  Registers := @Gpu^.Dcn.Pipes[Pipe];
  WriteIpRegisterField(Gpu, AmdIpDcn, Registers^.SurfacePitch, Gpu^.Dcn.Pitch, PitchPixels - 1);
  WriteIpRegisterField(Gpu, AmdIpDcn, Registers^.FlipControl, Gpu^.Dcn.FlipType, 0);
  WriteIpRegister(Gpu, AmdIpDcn, Registers^.SurfaceAddressHigh, LongWord(Address shr 32) and $FFFF);
  WriteIpRegister(Gpu, AmdIpDcn, Registers^.SurfaceAddress, LongWord(Address));
end;

{ --- Device memory ------------------------------------------------------------ }

function AllocateVram(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject): LongInt;
var
  Kms: PAmdKms;
  Node: PRangeNode;
  Request: TRangeRequest;
  Placed: Boolean;
begin
  Kms := KmsOf(Device);
  Node := AllocateZeroedKernelMemory(SizeOf(TRangeNode));
  if Node = nil then
    Exit(ErrorOutOfMemory);
  SetRangeRequest(Request, Buffer^.Size, SurfaceAlignment);
  AcquireMutex(Kms^.VramLock);
  Placed := InsertRange(Kms^.Vram, Node, Request);
  ReleaseMutex(Kms^.VramLock);
  if not Placed then
  begin
    FreeKernelMemory(Node);
    Exit(ErrorOutOfMemory);
  end;
  Buffer^.DeviceMemory.Allocation := Node;
  Buffer^.DeviceMemory.Physical := Kms^.Gpu^.VramCpuPhysical + Node^.Start;
  Buffer^.DeviceMemory.Kernel := Kms^.Gpu^.VramWindow + Node^.Start;
  Buffer^.DeviceMemory.DeviceAddress := Kms^.Gpu^.VramMcBase + Node^.Start;
  Result := ErrorNone;
end;

procedure FreeVram(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject);
var
  Kms: PAmdKms;
  Node: PRangeNode;
begin
  Kms := KmsOf(Device);
  Node := PRangeNode(Buffer^.DeviceMemory.Allocation);
  if Node = nil then
    Exit;
  AcquireMutex(Kms^.VramLock);
  RemoveRange(Kms^.Vram, Node);
  ReleaseMutex(Kms^.VramLock);
  FreeKernelMemory(Node);
  Buffer^.DeviceMemory.Allocation := nil;
end;

{ --- Commits ------------------------------------------------------------------- }

function KmsAtomicCheck(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Kms: PAmdKms;
  Index: LongInt;
  Crtc: TKmsCrtcState;
  Plane: TKmsPlaneState;
  Framebuffer: PKmsFramebuffer;
begin
  Kms := KmsOf(Device);
  for Index := 0 to Kms^.PipeCount - 1 do
  begin
    Crtc := Commit^.State.Crtcs[Kms^.Pipes[Index].Crtc];
    { Without DC the timing cannot change: the GOP's mode only. }
    if Crtc.Active and not SameMode(Crtc.Mode, Kms^.Pipes[Index].Mode) then
      Exit(ErrorInvalidArgument);
    Plane := Commit^.State.Planes[Kms^.Pipes[Index].PrimaryPlane];
    Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
    if Framebuffer = nil then
      Continue;
    { A whole-screen surface in VRAM, linear, 32 bits a pixel, unscaled. }
    if ((Framebuffer^.Buffers[0]^.Flags and BufferDeviceMemory) = 0) or
       ((Framebuffer^.Pitches[0] mod PitchAlignment) <> 0) or (Framebuffer^.Offsets[0] <> 0) or
       (Framebuffer^.Modifier <> 0) or (Plane.CrtcX <> 0) or (Plane.CrtcY <> 0) or
       (Plane.CrtcWidth <> Kms^.Pipes[Index].Mode.HDisplay) or (Plane.CrtcHeight <> Kms^.Pipes[Index].Mode.VDisplay) or
       (Plane.SourceX <> 0) or (Plane.SourceY <> 0) or
       ((Plane.SourceWidth shr 16) <> Kms^.Pipes[Index].Mode.HDisplay) or
       ((Plane.SourceHeight shr 16) <> Kms^.Pipes[Index].Mode.VDisplay) then
      Exit(ErrorInvalidArgument);
  end;
  Result := ErrorNone;
end;

function KmsAtomicCommit(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Kms: PAmdKms;
  Index: LongInt;
  Pipe: ^TAmdKmsPipe;
  Plane: TKmsPlaneState;
  Framebuffer: PKmsFramebuffer;
  Address: QWord;
  PitchPixels: LongWord;
begin
  Kms := KmsOf(Device);
  for Index := 0 to Kms^.PipeCount - 1 do
  begin
    Pipe := @Kms^.Pipes[Index];
    Plane := Commit^.State.Planes[Pipe^.PrimaryPlane];
    Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
    if (Framebuffer <> nil) and Commit^.State.Crtcs[Pipe^.Crtc].Active then
    begin
      Address := Framebuffer^.Buffers[0]^.DeviceMemory.DeviceAddress;
      PitchPixels := Framebuffer^.Pitches[0] div BytesPerPixel;
    end
    else
    begin
      { Nothing to show: the GOP's framebuffer again. }
      Address := Kms^.Gpu^.Pipes[Pipe^.Pipe].SurfaceAddress;
      PitchPixels := Kms^.Gpu^.Pipes[Pipe^.Pipe].Pitch;
    end;
    if (Address = Pipe^.ShownAddress) and (PitchPixels = Pipe^.ShownPitchPixels) then
      Continue;
    ShowSurface(Kms^.Gpu, Pipe^.Pipe, Address, PitchPixels);
    Pipe^.ShownAddress := Address;
    Pipe^.ShownPitchPixels := PitchPixels;
  end;
  Result := ErrorNone;
end;

{ --- Setting up ---------------------------------------------------------------- }

{ The GOP's mode: its size and totals, sync placed inside the blanking,
  the clock from the totals and the measured refresh. }
function FirmwareMode(Gpu: PAmdGpu; Pipe: LongInt): TDrmModeModeinfo;
var
  State: ^TAmdPipeState;
  Refresh: LongWord;
  HorizontalBlank: LongWord;
  VerticalBlank: LongWord;
begin
  State := @Gpu^.Pipes[Pipe];
  Refresh := MeasureRefresh(Gpu, Pipe);
  Result := MakeKmsMode(State^.Width, State^.Height, Refresh, True);
  if (State^.HorizontalTotal <= State^.Width) or (State^.VerticalTotal <= State^.Height) then
    Exit;
  HorizontalBlank := State^.HorizontalTotal - State^.Width;
  VerticalBlank := State^.VerticalTotal - State^.Height;
  Result.HSyncStart := State^.Width + HorizontalBlank div 4;
  Result.HSyncEnd := Result.HSyncStart + HorizontalBlank div 4;
  Result.HTotal := State^.HorizontalTotal;
  Result.VSyncStart := State^.Height + 1;
  Result.VSyncEnd := Result.VSyncStart + VerticalBlank div 4;
  if Result.VSyncEnd <= Result.VSyncStart then
    Result.VSyncEnd := Result.VSyncStart + 1;
  Result.VTotal := State^.VerticalTotal;
  Result.Clock := LongWord((QWord(State^.HorizontalTotal) * State^.VerticalTotal * Refresh + 500) div 1000);
  Result.VRefresh := Refresh;
end;

{ The sink (AmdGpu.Panel) whose EDID's preferred mode is the pipe's
  size: the eDP panel first; -1 if none. }
function SinkOfPipe(Gpu: PAmdGpu; Pipe: LongInt): LongInt;
var
  Index: LongInt;
  Size: TEdidSize;
begin
  Result := -1;
  for Index := 0 to Gpu^.SinkCount - 1 do
    if Gpu^.Sinks[Index].HasEdid and ParseEdid(@Gpu^.Sinks[Index].Edid[0], Size) and
       (Size.PreferredWidth = Gpu^.Pipes[Pipe].Width) and (Size.PreferredHeight = Gpu^.Pipes[Pipe].Height) then
      if (Result < 0) or Gpu^.Sinks[Index].IsEdp then
        Result := Index;
end;

{ The EDID's first detailed timing, when it is the mode the timing
  generator runs (same size and totals): its exact clock and syncs. }
procedure TakeEdidTiming(const Sink: TAmdSink; var Mode: TDrmModeModeinfo);
var
  Timing: TEdidDetailedTiming;
  HorizontalTotal: LongWord;
  VerticalTotal: LongWord;
begin
  if not ReadEdidDetailedTiming(@Sink.Edid[0], 0, Timing) or Timing.Interlaced then
    Exit;
  HorizontalTotal := Timing.HorizontalActive + Timing.HorizontalBlank;
  VerticalTotal := Timing.VerticalActive + Timing.VerticalBlank;
  if (Timing.HorizontalActive <> Mode.HDisplay) or (Timing.VerticalActive <> Mode.VDisplay) or
     (HorizontalTotal <> Mode.HTotal) or (VerticalTotal <> Mode.VTotal) then
    Exit;
  Mode.Clock := Timing.ClockKilohertz;
  Mode.HSyncStart := Timing.HorizontalActive + Timing.HorizontalSyncOffset;
  Mode.HSyncEnd := Mode.HSyncStart + Timing.HorizontalSyncWidth;
  Mode.VSyncStart := Timing.VerticalActive + Timing.VerticalSyncOffset;
  Mode.VSyncEnd := Mode.VSyncStart + Timing.VerticalSyncWidth;
  Mode.VRefresh := LongWord((QWord(Timing.ClockKilohertz) * 1000 + QWord(HorizontalTotal) * VerticalTotal div 2) div
    (QWord(HorizontalTotal) * VerticalTotal));
end;

procedure DescribeDevice(Kms: PAmdKms);
var
  Graphics: PGraphicsDevice;
  Pci: PPciDevice;
begin
  Graphics := @Kms^.Graphics;
  Pci := Kms^.Gpu^.Pci;
  CopyText(@Graphics^.Name[0], 'amdgpu', GraphicsNameLength);
  Graphics^.DriverOptionName := GraphicsDriverAmd;
  CopyText(@Graphics^.Date[0], '20150101', GraphicsNameLength);
  CopyText(@Graphics^.Description[0], 'AMD GPU', GraphicsDescriptionLength);
  Graphics^.VersionMajor := 3;
  Graphics^.VersionMinor := 0;
  Graphics^.VersionPatchlevel := 0;
  Graphics^.Features := GraphicsFeatureModeset or GraphicsFeaturePrime or GraphicsFeatureSyncObjects or
    GraphicsFeatureTimelineSyncObjects or GraphicsFeatureAtomic;
  Graphics^.BusIdentity.Bus := DrmNodeBusPci;
  Graphics^.BusIdentity.PciDomain := Pci^.Segment;
  Graphics^.BusIdentity.PciBus := Pci^.Bus;
  Graphics^.BusIdentity.PciDevice := Pci^.Device;
  Graphics^.BusIdentity.PciFunction := Pci^.FunctionNumber;
  Graphics^.BusIdentity.PciRevision := Pci^.Revision;
  Graphics^.BusIdentity.VendorId := Pci^.VendorId;
  Graphics^.BusIdentity.DeviceId := Pci^.DeviceId;
  Graphics^.BusIdentity.SubvendorId := PciRead16(Pci, PciSubsystemVendorOffset);
  Graphics^.BusIdentity.SubdeviceId := PciRead16(Pci, PciSubsystemOffset);
  SetDefaultDmaAttributes(Graphics^.Dma);
  Graphics^.Operations := @Operations;
  Graphics^.Context := Kms;
end;

procedure AddPipe(Kms: PAmdKms; Pipe: LongInt);
var
  Graphics: PGraphicsDevice;
  Entry: ^TAmdKmsPipe;
  Encoder: LongInt;
  Connector: LongInt;
  Modes: array[0..0] of TDrmModeModeinfo;
  Sink: LongInt;
  Size: TEdidSize;
begin
  Graphics := @Kms^.Graphics;
  Entry := @Kms^.Pipes[Kms^.PipeCount];
  Entry^.Pipe := Pipe;
  Entry^.Crtc := AddKmsCrtc(Graphics);
  if Entry^.Crtc < 0 then
    Exit;
  Entry^.PrimaryPlane := AddKmsPlane(Graphics, KmsPlanePrimary, LongWord(1) shl Entry^.Crtc, Formats, False);
  Encoder := AddKmsEncoder(Graphics, DrmModeEncoderTmds, LongWord(1) shl Entry^.Crtc);
  Entry^.Mode := FirmwareMode(Kms^.Gpu, Pipe);
  Modes[0] := Entry^.Mode;
  Sink := SinkOfPipe(Kms^.Gpu, Pipe);
  if Sink < 0 then
  begin
    Connector := AddKmsConnector(Graphics, DrmModeConnectorUnknown, Encoder);
    SetKmsConnectorModes(Graphics, Connector, DrmConnectionConnected, Modes, 0, 0, nil, 0);
  end
  else
  begin
    { The panel or monitor the AUX engines found: its kind, its EDID
      (programs see the panel's name and size) and its exact timing. }
    if Kms^.Gpu^.Sinks[Sink].IsEdp then
      Connector := AddKmsConnector(Graphics, DrmModeConnectorEdp, Encoder)
    else
      Connector := AddKmsConnector(Graphics, DrmModeConnectorDisplayPort, Encoder);
    TakeEdidTiming(Kms^.Gpu^.Sinks[Sink], Entry^.Mode);
    Modes[0] := Entry^.Mode;
    ParseEdid(@Kms^.Gpu^.Sinks[Sink].Edid[0], Size);
    SetKmsConnectorModes(Graphics, Connector, DrmConnectionConnected, Modes, Size.WidthMillimetres,
      Size.HeightMillimetres, @Kms^.Gpu^.Sinks[Sink].Edid[0], Length(Kms^.Gpu^.Sinks[Sink].Edid));
  end;
  Entry^.Connector := Connector;
  Entry^.Sink := Sink;
  Entry^.ShownAddress := Kms^.Gpu^.Pipes[Pipe].SurfaceAddress;
  Entry^.ShownPitchPixels := Kms^.Gpu^.Pipes[Pipe].Pitch;
  Inc(Kms^.PipeCount);
  AmdLogBegin(Kms^.Gpu);
  DebugWrite('KMS: pipe ');
  DebugWriteDecimal(Pipe);
  DebugWrite(' is CRTC ');
  DebugWriteDecimal(Entry^.Crtc);
  DebugWrite(', ');
  DebugWriteDecimal(Entry^.Mode.HDisplay);
  DebugWrite('x');
  DebugWriteDecimal(Entry^.Mode.VDisplay);
  DebugWrite(' at ');
  DebugWriteDecimal(Entry^.Mode.VRefresh);
  DebugWriteLine(' Hz (the GOP''s mode)');
  AmdLogEnd;
end;

procedure SetOperations;
begin
  ZeroMemory(@Operations, SizeOf(Operations));
  Operations.AllocateDeviceMemory := @AllocateVram;
  Operations.FreeDeviceMemory := @FreeVram;
  Operations.AtomicCheck := @KmsAtomicCheck;
  Operations.AtomicCommit := @KmsAtomicCommit;
end;

{ Whether the firmware lit Pipe on a surface in this GPU's VRAM. }
function PipeIsTakeable(Gpu: PAmdGpu; Pipe: LongInt): Boolean;
begin
  Result := Gpu^.Pipes[Pipe].Enabled and (Gpu^.Pipes[Pipe].Width > 0) and (Gpu^.Pipes[Pipe].Height > 0) and
    (Gpu^.Pipes[Pipe].SurfaceAddress >= Gpu^.VramMcBase) and (Gpu^.Pipes[Pipe].SurfaceAddress <= Gpu^.VramMcTop);
end;

{ Where the console is in VRAM, if the GPU shows it (through BAR 0 or
  an integrated GPU's carve-out), must be where a lit pipe scans out:
  then the offsets the buffers' addresses are made of mean the same to
  the processor and to the display. False, logged, when they disagree. }
function ConsoleMatchesPipes(Gpu: PAmdGpu): Boolean;
var
  Pipe: LongInt;
  ConsoleOffset: QWord;
begin
  Result := True;
  if not AmdFirmwareFramebufferIsOurs(Gpu) then
    Exit;
  AmdVramOffsetOf(Gpu, Gpu^.FirmwareFramebufferPhysical, ConsoleOffset);
  for Pipe := 0 to Gpu^.PipeCount - 1 do
    if PipeIsTakeable(Gpu, Pipe) and (Gpu^.Pipes[Pipe].SurfaceAddress - Gpu^.VramMcBase = ConsoleOffset) then
      Exit;
  AmdLogBegin(Gpu);
  DebugWrite('KMS: the console is at VRAM offset 0x');
  DebugWriteHex(ConsoleOffset, 1);
  DebugWriteLine(', but no lit pipe scans out there: the processor''s view of VRAM is not the display''s; ' +
    'the display is left alone');
  AmdLogEnd;
  Result := False;
end;

procedure StartAudio(Kms: PAmdKms);
var
  Pipes: array[0..MaximumAmdDisplayPipes - 1] of TAmdAudioPipe;
  Index: LongInt;
begin
  for Index := 0 to Kms^.PipeCount - 1 do
  begin
    Pipes[Index].Pipe := Kms^.Pipes[Index].Pipe;
    Pipes[Index].Connector := Kms^.Pipes[Index].Connector;
    Pipes[Index].Sink := Kms^.Pipes[Index].Sink;
    Pipes[Index].Mode := Kms^.Pipes[Index].Mode;
  end;
  StartAmdDisplayAudio(Kms^.Gpu, @Kms^.Graphics, Pipes[0..Kms^.PipeCount - 1]);
end;

function StartAmdKms(Gpu: PAmdGpu): TAmdKmsStart;
var
  Kms: PAmdKms;
  Pipe: LongInt;
  Start: QWord;
  Takeable: LongInt;
begin
  Result := AmdKmsFailed;
  Takeable := 0;
  if Gpu^.HasDcn then
    for Pipe := 0 to Gpu^.PipeCount - 1 do
      if PipeIsTakeable(Gpu, Pipe) then
        Inc(Takeable);
  if Takeable = 0 then
  begin
    if not Gpu^.HasDcn then
      AmdLog(Gpu, 'KMS: no display block the driver knows; no KMS device')
    else
      AmdLog(Gpu, 'KMS: no pipe the firmware lit scans out of this GPU''s VRAM (no monitor on it, or a laptop''s ' +
        'integrated GPU shows the frames); no KMS device, the display is left alone');
    Exit(AmdKmsNoLitPipe);
  end;
  if not ConsoleMatchesPipes(Gpu) then
    Exit;
  if Gpu^.VramWindow = nil then
  begin
    AmdLog(Gpu, 'KMS: no VRAM window (the PSP stage maps it); leaving the display alone');
    Exit;
  end;
  SetOperations;
  Kms := AllocateZeroedKernelMemory(SizeOf(TAmdKms));
  if Kms = nil then
    Exit;
  Kms^.Gpu := Gpu;
  InitializeMutex(Kms^.VramLock);
  { Buffers go above what the bring-up took, inside the window. }
  Start := (Gpu^.VramNextFree + SurfaceAlignment - 1) and not QWord(SurfaceAlignment - 1);
  if Start >= Gpu^.VramWindowBytes then
  begin
    AmdLog(Gpu, 'KMS: no VRAM left in the window for framebuffers');
    FreeKernelMemory(Kms);
    Exit;
  end;
  InitializeRangeAllocator(Kms^.Vram, Start, Gpu^.VramWindowBytes - Start);
  Gpu^.VramNextFree := Gpu^.VramWindowBytes;
  DescribeDevice(Kms);
  PrepareGraphicsDevice(@Kms^.Graphics);
  Kms^.Graphics.Kms.ScanoutInDeviceMemory := True;
  Kms^.Graphics.Kms.DumbPitchAlignment := PitchAlignment;
  Kms^.Graphics.Kms.MaximumWidth := 16384;
  Kms^.Graphics.Kms.MaximumHeight := 16384;
  { Programs map dumb buffers in the window; the unplug points those
    mappings at a stand-in page. }
  Kms^.Graphics.ApertureBase := Gpu^.VramCpuPhysical;
  Kms^.Graphics.ApertureBytes := Gpu^.VramWindowBytes;
  for Pipe := 0 to Gpu^.PipeCount - 1 do
    if PipeIsTakeable(Gpu, Pipe) then
      AddPipe(Kms, Pipe);
  if Kms^.PipeCount = 0 then
  begin
    AmdLog(Gpu, 'KMS: no CRTC could be added for the lit pipes; no KMS device');
    FreeKernelMemory(Kms);
    Exit;
  end;
  if RegisterGraphicsDevice(@Kms^.Graphics) <> ErrorNone then
  begin
    AmdLog(Gpu, 'KMS: the graphics device could not be registered');
    Exit;
  end;
  Gpu^.Kms := Kms;
  { The ports for the GPU's HDMI/DP audio function (its composite,
    Drivers.HdAudio.HdmiCodec): monitors' ELDs, the azalia endpoints. }
  StartAudio(Kms);
  AmdLogBegin(Gpu);
  DebugWrite('KMS: /dev/dri/card');
  DebugWriteDecimal(Kms^.Graphics.Minor);
  DebugWrite(' with ');
  DebugWriteDecimal(Kms^.PipeCount);
  DebugWrite(' CRTC(s) on the GOP''s pipes, ');
  DebugWriteDecimal((Gpu^.VramWindowBytes - Start) shr 20);
  DebugWriteLine(' MiB of VRAM for framebuffers; the firmware''s display stays the console''s');
  AmdLogEnd;
  Result := AmdKmsStarted;
end;

procedure StopAmdKms(Gpu: PAmdGpu);
var
  Kms: PAmdKms;
begin
  StopAmdDisplayAudio(Gpu);
  Kms := PAmdKms(Gpu^.Kms);
  if Kms = nil then
    Exit;
  if not UnplugGraphicsDevice(@Kms^.Graphics, UnplugWaitMilliseconds) then
    AmdLog(Gpu, 'KMS: calls through the device did not end in time; unplugged anyway');
end;

procedure RemoveAmdKms(Gpu: PAmdGpu);
var
  Kms: PAmdKms;
  Node: PRangeNode;
begin
  Kms := PAmdKms(Gpu^.Kms);
  Gpu^.Kms := nil;
  if Kms = nil then
    Exit;
  if GraphicsDeviceIsIdle(@Kms^.Graphics) then
    FreeKernelMemory(Kms)
  else
  begin
    { Its buffers' VRAM ranges go with it, as the kernel's. }
    Node := Kms^.Vram.First;
    while Node <> nil do
    begin
      SetKernelMemoryOwner(Node, LedgerOwnerKernel);
      Node := Node^.Next;
    end;
    SetKernelMemoryOwner(Kms, LedgerOwnerKernel);
    AmdLog(Gpu, 'KMS: a shared buffer outlives the device: its record is kept as the kernel''s');
  end;
end;

end.
