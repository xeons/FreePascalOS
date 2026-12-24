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
  A KMS device's outputs as display devices (docs/Graphics.md, "Display
  emulation"; Linux's fbdev emulation): what the text console, display,
  displaybench and Sys.Display programs use.

  Each output (a connector with a CRTC and its primary plane) gets a
  physically contiguous buffer object big enough for the largest mode
  offered, shown through kernel commits: the display device's SetMode
  is a modeset, its Flush the driver's dirty framebuffer, its cursor the
  CRTC's cursor plane (a new framebuffer of the cursor buffer whenever
  the image changes, so the driver sees it changed). While a program is
  the device's master the emulation commits nothing; when the master
  lets go, its configuration is committed again (RestoreDisplayEmulation),
  so the console comes back after a display server ends.

  ControlDisplayGetGraphicsOutput on such a display device says which
  card and connector it is (the display server drives it through KMS
  then).
}
unit Graphics.DisplayEmulation;

{$mode objfpc}

interface

uses
  Graphics.Types;

{ Makes a display device of each connected output of Device (the first
  connector if none says it is connected); returns how many. }
function StartDisplayEmulation(Device: PGraphicsDevice): LongInt;
{ Commits the emulation's configuration again (the master let go). The
  device's Lock is held. }
procedure RestoreDisplayEmulation(Device: PGraphicsDevice);
{ A driver's hotplug: Connector's status changed (published under the
  device's Lock, which the caller does not hold now). A monitor that
  came gets an output (or its old one lit again, at the size the display
  device knows); one that went has its CRTC turned off, the output kept
  dark (the display device layer cannot drop a display). }
procedure ChangeEmulatedConnector(Device: PGraphicsDevice; Connector: LongInt);
{ The device's driver stops (Graphics.DeviceUnplug; drm_client_dev_unregister
  for Linux's fbdev emulation): its outputs' framebuffers go (the
  screen keeps them until the shutdown commit) and their buffers with
  them. The display devices were held first (Drivers.DisplayHolds), so
  nothing calls in; the next driver's emulation registers them again.
  The device's Lock is not held. }
procedure StopDisplayEmulation(Device: PGraphicsDevice);

implementation

uses
  Boot.Information,
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Memory.Layout,
  Kernel.Mutex,
  Memory.KernelHeap,
  Debug.Output,
  Drivers.DisplayDevice,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.KmsProperties,
  Graphics.KmsAtomic,
  Graphics.BufferObjects;

const
  BytesPerPixel = 4;
  CursorSize = 64;

type
  TFramebufferBudget = record
    Width: LongWord;
    Height: LongWord;
  end;

const
  { Tried in turn for the buffer: the largest mode it can hold. }
  Budgets: array[0..2] of TFramebufferBudget = (
    (Width: 2560; Height: 1600),
    (Width: 1920; Height: 1200),
    (Width: 1280; Height: 1024));

type
  PEmulatedOutput = ^TEmulatedOutput;
  TEmulatedOutput = record
    Device: PGraphicsDevice;
    Connector: LongInt;
    Crtc: LongInt;
    PrimaryPlane: LongInt;
    CursorPlane: LongInt;
    Buffer: PGraphicsBufferObject;
    Framebuffer: PKmsFramebuffer;
    Width: LongWord;
    Height: LongWord;
    CursorBuffer: PGraphicsBufferObject;
    CursorFramebuffer: PKmsFramebuffer;
    Cursor: TDisplayCursor;
    { Its monitor went: its CRTC is off. }
    Dark: Boolean;
  end;

  PEmulation = ^TEmulation;
  TEmulation = record
    Outputs: array[0..MaximumKmsConnectors - 1] of TEmulatedOutput;
    Count: LongInt;
  end;

{ --- Framebuffers ----------------------------------------------------------------- }

{ The bytes of a line of Width pixels, as the driver wants lines aligned
  (its DumbPitchAlignment). }
function OutputPitch(Device: PGraphicsDevice; Width: LongWord): QWord;
var
  Alignment: QWord;
begin
  Result := QWord(Width) * BytesPerPixel;
  Alignment := Device^.Kms.DumbPitchAlignment;
  if Alignment > 1 then
    Result := (Result + Alignment - 1) div Alignment * Alignment;
end;

{ The emulation's buffers: kernel memory the console draws in, in the
  device's own memory when its scanout needs it (a discrete GPU's VRAM),
  else contiguous system memory. }
function ScanoutBufferFlags(Device: PGraphicsDevice): LongWord;
begin
  if Device^.Kms.ScanoutInDeviceMemory then
    Result := BufferDeviceMemory or BufferKernel
  else
    Result := BufferContiguous or BufferKernel;
end;

{ Where the processor finds a buffer of ScanoutBufferFlags, physically. }
function BufferPhysicalAddress(Buffer: PGraphicsBufferObject): QWord;
begin
  if (Buffer^.Flags and BufferDeviceMemory) <> 0 then
    Result := Buffer^.DeviceMemory.Physical
  else
    Result := Buffer^.ContiguousMemory.Physical;
end;

{ A kernel framebuffer of Width x Height on Buffer (its lines as
  OutputPitch says), with one reference and an id. }
function MakeFramebuffer(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject; Width, Height,
  PixelFormat: LongWord): PKmsFramebuffer;
begin
  Result := AllocateZeroedKernelMemory(SizeOf(TKmsFramebuffer));
  if Result = nil then
    Exit;
  Result^.Width := Width;
  Result^.Height := Height;
  Result^.PixelFormat := PixelFormat;
  ReferenceBufferObject(Buffer);
  Result^.Buffers[0] := Buffer;
  Result^.Pitches[0] := LongWord(OutputPitch(Device, Width));
  Result^.Modifier := DrmFormatModLinear;
  if RegisterKmsFramebuffer(Device, Result) <> ErrorNone then
  begin
    DereferenceBufferObject(Buffer);
    FreeKernelMemory(Result);
    Result := nil;
  end;
end;

procedure DropFramebuffer(Device: PGraphicsDevice; var Framebuffer: PKmsFramebuffer);
begin
  if Framebuffer <> nil then
    RemoveKmsFramebuffer(Device, Framebuffer);
  Framebuffer := nil;
end;

function SetRole(Device: PGraphicsDevice; Commit: PKmsCommit; Item: PKmsObject; Role: TKmsPropertyRole;
  Value: QWord): LongInt;
begin
  Result := SetPropertyValue(Device, nil, Commit^.State, Item, Device^.Kms.Properties[Role], Value);
end;

procedure DescribeCursor(Output: PEmulatedOutput; Commit: PKmsCommit); forward;

{ The connector's own mode of the output's size (the preferred one if
  several are), so a driver showing what the firmware set keeps its
  timings; made-up timings when the connector has none of that size. }
function OutputMode(Output: PEmulatedOutput): TDrmModeModeinfo;
var
  Connector: PKmsConnector;
  Index: LongInt;
  Found: Boolean;
begin
  Connector := @Output^.Device^.Kms.Connectors[Output^.Connector];
  Found := False;
  for Index := 0 to Connector^.ModeCount - 1 do
    if (Connector^.Modes[Index].Hdisplay = Output^.Width) and (Connector^.Modes[Index].Vdisplay = Output^.Height) and
       (not Found or ((Connector^.Modes[Index].ModeType and DrmModeTypePreferred) <> 0)) then
    begin
      Result := Connector^.Modes[Index];
      if Found then
        Break;
      Found := True;
    end;
  if not Found then
    Result := MakeKmsMode(Output^.Width, Output^.Height, 60, True);
end;

{ The output's mode, primary plane and cursor in a commit. }
function DescribeOutput(Output: PEmulatedOutput; Commit: PKmsCommit): LongInt;
var
  Device: PGraphicsDevice;
  Mode: TDrmModeModeinfo;
  Blob: PKmsBlob;
  Crtc: PKmsObject;
  Plane: PKmsObject;
begin
  Device := Output^.Device;
  Crtc := @Device^.Kms.Crtcs[Output^.Crtc].Header;
  Mode := OutputMode(Output);
  Blob := CreateKmsBlob(Device, @Mode, SizeOf(Mode), nil);
  if Blob = nil then
    Exit(ErrorOutOfMemory);
  Result := SetRole(Device, Commit, Crtc, KmsRoleModeId, Blob^.Header.Id);
  DereferenceKmsBlob(Device, Blob);
  if Result <> ErrorNone then
    Exit;
  SetRole(Device, Commit, Crtc, KmsRoleActive, 1);
  SetRole(Device, Commit, @Device^.Kms.Connectors[Output^.Connector].Header, KmsRoleConnectorCrtcId, Crtc^.Id);
  Plane := @Device^.Kms.Planes[Output^.PrimaryPlane].Header;
  SetRole(Device, Commit, Plane, KmsRoleFbId, Output^.Framebuffer^.Header.Id);
  SetRole(Device, Commit, Plane, KmsRoleCrtcId, Crtc^.Id);
  SetRole(Device, Commit, Plane, KmsRoleSrcX, 0);
  SetRole(Device, Commit, Plane, KmsRoleSrcY, 0);
  SetRole(Device, Commit, Plane, KmsRoleSrcW, QWord(Output^.Width) shl 16);
  SetRole(Device, Commit, Plane, KmsRoleSrcH, QWord(Output^.Height) shl 16);
  SetRole(Device, Commit, Plane, KmsRoleCrtcX, 0);
  SetRole(Device, Commit, Plane, KmsRoleCrtcY, 0);
  SetRole(Device, Commit, Plane, KmsRoleCrtcW, Output^.Width);
  Result := SetRole(Device, Commit, Plane, KmsRoleCrtcH, Output^.Height);
  if Result = ErrorNone then
    DescribeCursor(Output, Commit);
end;

{ The output's cursor plane in a commit. }
procedure DescribeCursor(Output: PEmulatedOutput; Commit: PKmsCommit);
var
  Device: PGraphicsDevice;
  Crtc: PKmsObject;
  Plane: PKmsObject;
begin
  Device := Output^.Device;
  Crtc := @Device^.Kms.Crtcs[Output^.Crtc].Header;
  if (Output^.CursorPlane < 0) or (Output^.CursorFramebuffer = nil) then
    Exit;
  Plane := @Device^.Kms.Planes[Output^.CursorPlane].Header;
  if not Output^.Cursor.Visible then
  begin
    SetRole(Device, Commit, Plane, KmsRoleFbId, 0);
    SetRole(Device, Commit, Plane, KmsRoleCrtcId, 0);
    Exit;
  end;
  SetRole(Device, Commit, Plane, KmsRoleFbId, Output^.CursorFramebuffer^.Header.Id);
  SetRole(Device, Commit, Plane, KmsRoleCrtcId, Crtc^.Id);
  SetRole(Device, Commit, Plane, KmsRoleSrcX, 0);
  SetRole(Device, Commit, Plane, KmsRoleSrcY, 0);
  SetRole(Device, Commit, Plane, KmsRoleSrcW, QWord(CursorSize) shl 16);
  SetRole(Device, Commit, Plane, KmsRoleSrcH, QWord(CursorSize) shl 16);
  SetRole(Device, Commit, Plane, KmsRoleCrtcW, CursorSize);
  SetRole(Device, Commit, Plane, KmsRoleCrtcH, CursorSize);
  SetRole(Device, Commit, Plane, KmsRoleCrtcX, QWord(Int64(Output^.Cursor.X - LongInt(Output^.Cursor.HotspotX))));
  SetRole(Device, Commit, Plane, KmsRoleCrtcY, QWord(Int64(Output^.Cursor.Y - LongInt(Output^.Cursor.HotspotY))));
  SetRole(Device, Commit, Plane, KmsRoleHotspotX, Output^.Cursor.HotspotX);
  SetRole(Device, Commit, Plane, KmsRoleHotspotY, Output^.Cursor.HotspotY);
end;

{ Commits the output as it should be (the device's Lock held; Flags:
  KmsCommitImmediate for the cursor alone); False if a program is
  master or the commit failed. }
function CommitOutputWith(Output: PEmulatedOutput; Flags: LongWord): Boolean;
var
  Device: PGraphicsDevice;
  Commit: PKmsCommit;
begin
  Device := Output^.Device;
  if Device^.Master <> nil then
    Exit(False);
  Commit := BeginKmsCommit(Device, nil);
  if Commit = nil then
    Exit(False);
  if (Flags and KmsCommitImmediate) <> 0 then
    DescribeCursor(Output, Commit)
  else if DescribeOutput(Output, Commit) <> ErrorNone then
  begin
    AbandonKmsCommit(Device, Commit);
    Exit(False);
  end;
  Result := CommitKms(Device, Commit, DrmModeAtomicAllowModeset or Flags, 0) = ErrorNone;
end;

function CommitOutput(Output: PEmulatedOutput): Boolean;
begin
  Result := CommitOutputWith(Output, 0);
end;

{ --- The display device's routines ------------------------------------------------------ }

function SetEmulatedMode(Adapter: PDisplayAdapter; Width, Height: LongWord; out Pitch: QWord): Boolean;
var
  Output: PEmulatedOutput;
  Device: PGraphicsDevice;
  Framebuffer: PKmsFramebuffer;
  OldFramebuffer: PKmsFramebuffer;
  OldWidth: LongWord;
  OldHeight: LongWord;
begin
  Output := PEmulatedOutput(Adapter^.Context);
  Device := Output^.Device;
  Pitch := OutputPitch(Device, Width);
  if Pitch * Height > Output^.Buffer^.Size then
    Exit(False);
  AcquireMutex(Device^.Lock);
  Framebuffer := MakeFramebuffer(Device, Output^.Buffer, Width, Height, DrmFormatXrgb8888);
  Result := Framebuffer <> nil;
  if Result then
  begin
    ZeroMemory(BufferKernelAddress(Output^.Buffer, 0), Pitch * Height);
    OldFramebuffer := Output^.Framebuffer;
    OldWidth := Output^.Width;
    OldHeight := Output^.Height;
    Output^.Framebuffer := Framebuffer;
    Output^.Width := Width;
    Output^.Height := Height;
    Result := CommitOutput(Output);
    if Result then
      DropFramebuffer(Device, OldFramebuffer)
    else
    begin
      Output^.Framebuffer := OldFramebuffer;
      Output^.Width := OldWidth;
      Output^.Height := OldHeight;
      DropFramebuffer(Device, Framebuffer);
    end;
  end;
  ReleaseMutex(Device^.Lock);
end;

function FlushEmulated(Adapter: PDisplayAdapter; X, Y, Width, Height: LongWord): Boolean;
var
  Output: PEmulatedOutput;
  Device: PGraphicsDevice;
  Clip: TDrmModeRect;
begin
  Output := PEmulatedOutput(Adapter^.Context);
  Device := Output^.Device;
  if not Assigned(Device^.Operations^.DirtyFramebuffer) then
    Exit(True);
  Clip.X1 := X;
  Clip.Y1 := Y;
  Clip.X2 := X + Width;
  Clip.Y2 := Y + Height;
  AcquireMutex(Device^.Lock);
  Result := True;
  if Device^.Master = nil then
    Result := Device^.Operations^.DirtyFramebuffer(Device, Output^.Framebuffer, @Clip, 1) = ErrorNone;
  ReleaseMutex(Device^.Lock);
end;

function UpdateEmulatedCursor(Adapter: PDisplayAdapter; const Cursor: TDisplayCursor;
  ImageChanged: Boolean): Boolean;
var
  Output: PEmulatedOutput;
  Device: PGraphicsDevice;
  Framebuffer: PKmsFramebuffer;
begin
  Output := PEmulatedOutput(Adapter^.Context);
  Device := Output^.Device;
  AcquireMutex(Device^.Lock);
  Output^.Cursor := Cursor;
  Result := True;
  if ImageChanged or (Output^.CursorFramebuffer = nil) then
  begin
    { A new framebuffer of the same buffer: the driver sees a new image. }
    Framebuffer := MakeFramebuffer(Device, Output^.CursorBuffer, CursorSize, CursorSize, DrmFormatArgb8888);
    if Framebuffer <> nil then
    begin
      DropFramebuffer(Device, Output^.CursorFramebuffer);
      Output^.CursorFramebuffer := Framebuffer;
    end;
  end;
  if Device^.Master = nil then
    Result := CommitOutputWith(Output, KmsCommitImmediate);
  ReleaseMutex(Device^.Lock);
end;

{ --- Starting --------------------------------------------------------------------- }

function PlaneOfKind(Device: PGraphicsDevice; Kind: TKmsPlaneKind; Crtc: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    if (Device^.Kms.Description.Planes[Index].Kind = Kind) and
       ((Device^.Kms.Description.Planes[Index].PossibleCrtcs and (LongWord(1) shl Crtc)) <> 0) then
      Exit(Index);
  Result := -1;
end;

{ The output's buffer: the largest budget that can be had, at least its
  mode. }
function AllocateOutputBuffer(Output: PEmulatedOutput; out MaximumWidth, MaximumHeight: LongWord): Boolean;
var
  Index: LongInt;
  Wanted: TFramebufferBudget;
begin
  for Index := Low(Budgets) to High(Budgets) + 1 do
  begin
    if Index <= High(Budgets) then
      Wanted := Budgets[Index]
    else
    begin
      Wanted.Width := Output^.Width;
      Wanted.Height := Output^.Height;
    end;
    if (Wanted.Width < Output^.Width) or (Wanted.Height < Output^.Height) then
      Continue;
    if CreateBufferObject(Output^.Device, OutputPitch(Output^.Device, Wanted.Width) * Wanted.Height,
       ScanoutBufferFlags(Output^.Device), Output^.Buffer) = ErrorNone then
    begin
      MaximumWidth := Wanted.Width;
      MaximumHeight := Wanted.Height;
      Exit(True);
    end;
  end;
  Result := False;
end;

procedure LogOutput(Output: PEmulatedOutput);
begin
  DebugBeginMessage;
  DebugWriteTag('graphics');
  DebugWrite(@Output^.Device^.Name[0]);
  DebugWrite(': connector ');
  DebugWriteDecimal(Output^.Connector);
  DebugWrite(' shown as a display device, ');
  DebugWriteDecimal(Output^.Width);
  DebugWrite('x');
  DebugWriteDecimal(Output^.Height);
  DebugWriteLine('');
  DebugEndMessage;
end;

function StartOutput(Device: PGraphicsDevice; Emulation: PEmulation; Connector: LongInt): Boolean;
var
  Output: PEmulatedOutput;
  Adapter: TDisplayAdapter;
  Mode: TDrmModeModeinfo;
  Index: LongInt;
  Crtc: LongInt;
begin
  Result := False;
  Output := @Emulation^.Outputs[Emulation^.Count];
  ZeroMemory(Output, SizeOf(TEmulatedOutput));
  Output^.Device := Device;
  Output^.Connector := Connector;
  { The first CRTC the connector can have that no other output took. }
  Output^.Crtc := -1;
  for Crtc := 0 to Device^.Kms.Description.CrtcCount - 1 do
    if (Device^.Kms.Description.Connectors[Connector].PossibleCrtcs and (LongWord(1) shl Crtc)) <> 0 then
    begin
      Output^.Crtc := Crtc;
      for Index := 0 to Emulation^.Count - 1 do
        if Emulation^.Outputs[Index].Crtc = Crtc then
          Output^.Crtc := -1;
      if Output^.Crtc >= 0 then
        Break;
    end;
  if Output^.Crtc < 0 then
    Exit;
  Output^.PrimaryPlane := PlaneOfKind(Device, KmsPlanePrimary, Output^.Crtc);
  Output^.CursorPlane := PlaneOfKind(Device, KmsPlaneCursor, Output^.Crtc);
  if Output^.PrimaryPlane < 0 then
    Exit;
  { The preferred mode, else the first; 1024x768 without any. }
  Output^.Width := 1024;
  Output^.Height := 768;
  for Index := Device^.Kms.Connectors[Connector].ModeCount - 1 downto 0 do
  begin
    Mode := Device^.Kms.Connectors[Connector].Modes[Index];
    if (Index = 0) or ((Mode.ModeType and DrmModeTypePreferred) <> 0) then
    begin
      Output^.Width := Mode.Hdisplay;
      Output^.Height := Mode.Vdisplay;
      if (Mode.ModeType and DrmModeTypePreferred) <> 0 then
        Break;
    end;
  end;
  ZeroMemory(@Adapter, SizeOf(Adapter));
  if not AllocateOutputBuffer(Output, Adapter.MaximumWidth, Adapter.MaximumHeight) then
    Exit;
  if Output^.CursorPlane >= 0 then
    CreateBufferObject(Device, CursorSize * CursorSize * BytesPerPixel, ScanoutBufferFlags(Device),
      Output^.CursorBuffer);
  AcquireMutex(Device^.Lock);
  Output^.Framebuffer := MakeFramebuffer(Device, Output^.Buffer, Output^.Width, Output^.Height, DrmFormatXrgb8888);
  Result := (Output^.Framebuffer <> nil) and CommitOutput(Output);
  ReleaseMutex(Device^.Lock);
  if not Result then
    Exit;
  Adapter.FramebufferPhysical := BufferPhysicalAddress(Output^.Buffer);
  Adapter.FramebufferBytes := Output^.Buffer^.Size;
  Adapter.PixelFormat := DisplayFormatBlueGreenRed;
  Adapter.Width := Output^.Width;
  Adapter.Height := Output^.Height;
  Adapter.Pitch := OutputPitch(Device, Output^.Width);
  if Device^.Kms.Connectors[Connector].EdidBytes >= EdidBlockSize then
  begin
    CopyMemory(@Adapter.Edid[0], @Device^.Kms.Connectors[Connector].Edid[0], EdidBlockSize);
    Adapter.HasEdid := True;
  end;
  Adapter.SetMode := @SetEmulatedMode;
  { Device memory (VRAM through a BAR) is mapped write-combined, system
    memory cached. }
  if (Output^.Buffer^.Flags and BufferDeviceMemory) = 0 then
    Adapter.Capabilities := DisplayCapabilityMemoryFramebuffer;
  if Assigned(Device^.Operations^.DirtyFramebuffer) then
  begin
    Adapter.Flush := @FlushEmulated;
    Adapter.Capabilities := Adapter.Capabilities or DisplayCapabilityNeedsFlush;
  end;
  if Output^.CursorBuffer <> nil then
  begin
    Adapter.CursorImagePhysical := BufferPhysicalAddress(Output^.CursorBuffer);
    Adapter.UpdateCursor := @UpdateEmulatedCursor;
    Adapter.Capabilities := Adapter.Capabilities or DisplayCapabilityHardwareCursor;
  end;
  Adapter.GraphicsMinor := Device^.Minor;
  Adapter.DriverName := Device^.DriverOptionName;
  Adapter.GraphicsConnectorId := Device^.Kms.Connectors[Connector].Header.Id;
  Adapter.Context := Output;
  Inc(Emulation^.Count);
  LogOutput(Output);
  RegisterDisplay(Adapter);
end;

function StartDisplayEmulation(Device: PGraphicsDevice): LongInt;
var
  Emulation: PEmulation;
  Connector: LongInt;
begin
  Result := 0;
  if (Device^.Features and GraphicsFeatureModeset) = 0 then
    Exit;
  Emulation := AllocateZeroedKernelMemory(SizeOf(TEmulation));
  if Emulation = nil then
    Exit;
  Device^.Kms.Emulation := Emulation;
  for Connector := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    if Device^.Kms.Connectors[Connector].Status = DrmConnectionConnected then
      StartOutput(Device, Emulation, Connector);
  if (Emulation^.Count = 0) and (Device^.Kms.Description.ConnectorCount > 0) then
    StartOutput(Device, Emulation, 0);
  Result := Emulation^.Count;
end;

procedure RestoreDisplayEmulation(Device: PGraphicsDevice);
var
  Emulation: PEmulation;
  Index: LongInt;
begin
  Emulation := PEmulation(Device^.Kms.Emulation);
  if Emulation = nil then
    Exit;
  for Index := 0 to Emulation^.Count - 1 do
    if not Emulation^.Outputs[Index].Dark then
      CommitOutput(@Emulation^.Outputs[Index]);
end;

{ The output's CRTC and planes off. }
function DarkenOutput(Output: PEmulatedOutput): Boolean;
var
  Device: PGraphicsDevice;
  Commit: PKmsCommit;
  Crtc: PKmsObject;
  Plane: PKmsObject;
begin
  Device := Output^.Device;
  if Device^.Master <> nil then
    Exit(False);
  Commit := BeginKmsCommit(Device, nil);
  if Commit = nil then
    Exit(False);
  Crtc := @Device^.Kms.Crtcs[Output^.Crtc].Header;
  SetRole(Device, Commit, Crtc, KmsRoleActive, 0);
  SetRole(Device, Commit, Crtc, KmsRoleModeId, 0);
  SetRole(Device, Commit, @Device^.Kms.Connectors[Output^.Connector].Header, KmsRoleConnectorCrtcId, 0);
  Plane := @Device^.Kms.Planes[Output^.PrimaryPlane].Header;
  SetRole(Device, Commit, Plane, KmsRoleFbId, 0);
  SetRole(Device, Commit, Plane, KmsRoleCrtcId, 0);
  if Output^.CursorPlane >= 0 then
  begin
    Plane := @Device^.Kms.Planes[Output^.CursorPlane].Header;
    SetRole(Device, Commit, Plane, KmsRoleFbId, 0);
    SetRole(Device, Commit, Plane, KmsRoleCrtcId, 0);
  end;
  Result := CommitKms(Device, Commit, DrmModeAtomicAllowModeset, 0) = ErrorNone;
end;

procedure ChangeEmulatedConnector(Device: PGraphicsDevice; Connector: LongInt);
var
  Emulation: PEmulation;
  Output: PEmulatedOutput;
  Index: LongInt;
  Connected: Boolean;
begin
  Emulation := PEmulation(Device^.Kms.Emulation);
  if (Emulation = nil) or (Connector < 0) then
    Exit;
  Output := nil;
  for Index := 0 to Emulation^.Count - 1 do
    if Emulation^.Outputs[Index].Connector = Connector then
      Output := @Emulation^.Outputs[Index];
  Connected := Device^.Kms.Connectors[Connector].Status = DrmConnectionConnected;
  if Output = nil then
  begin
    if Connected and (Emulation^.Count <= High(Emulation^.Outputs)) then
      StartOutput(Device, Emulation, Connector);
    Exit;
  end;
  AcquireMutex(Device^.Lock);
  if Connected and Output^.Dark then
    Output^.Dark := not CommitOutput(Output)
  else if not Connected and not Output^.Dark then
    Output^.Dark := DarkenOutput(Output);
  ReleaseMutex(Device^.Lock);
end;

procedure StopDisplayEmulation(Device: PGraphicsDevice);
var
  Emulation: PEmulation;
  Output: PEmulatedOutput;
  Index: LongInt;
begin
  Emulation := PEmulation(Device^.Kms.Emulation);
  if Emulation = nil then
    Exit;
  AcquireMutex(Device^.Lock);
  Device^.Kms.Emulation := nil;
  for Index := 0 to Emulation^.Count - 1 do
  begin
    Output := @Emulation^.Outputs[Index];
    DropFramebuffer(Device, Output^.Framebuffer);
    DropFramebuffer(Device, Output^.CursorFramebuffer);
  end;
  ReleaseMutex(Device^.Lock);
  { The creation references; the framebuffers hold theirs until they go. }
  for Index := 0 to Emulation^.Count - 1 do
  begin
    Output := @Emulation^.Outputs[Index];
    if Output^.Buffer <> nil then
      DereferenceBufferObject(Output^.Buffer);
    if Output^.CursorBuffer <> nil then
      DereferenceBufferObject(Output^.CursorBuffer);
  end;
  FreeKernelMemory(Emulation);
end;

end.
