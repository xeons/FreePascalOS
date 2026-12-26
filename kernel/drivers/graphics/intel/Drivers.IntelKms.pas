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
  The Intel driver's KMS (docs/architecture/intel-graphics.md, "Display"): the framework's
  objects made of the pipes the firmware lit, and its atomic check and
  commit, damage, vblank and latch operations.

  The display is taken over, not set: each lit pipe is a CRTC whose one
  mode is the firmware's (read back), with a primary plane over the
  whole of it and, when the firmware gave the cursor a DDB share, a
  cursor plane; its port is the connector (eDP, DP or HDMI, from the VBT
  and the DDI mode). A commit may change the planes' framebuffers, the
  source offset, the format and the cursor, and turn a CRTC off and on
  (its plane off: the pipe and the panel keep running). Any other mode,
  scaling or placement is refused with EINVAL and logged, until full
  modesetting is written (intel.modeset).
}
unit Drivers.IntelKms;

{$mode objfpc}

interface

uses
  Graphics.Types,
  Drivers.IntelGpuState;

{ Adds a CRTC, planes, an encoder and a connector for each pipe that can
  be taken over; returns how many. }
function AddIntelKmsObjects(Gpu: PIntelGpu): LongInt;
{ The driver operations of KMS. }
function IntelAtomicCheck(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
function IntelAtomicCommit(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
function IntelDirtyFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer; Clips: PDrmModeRect;
  ClipCount: LongWord): LongInt;
function IntelEnableVblank(Device: PGraphicsDevice; Crtc: LongInt): Boolean;
procedure IntelDisableVblank(Device: PGraphicsDevice; Crtc: LongInt);
function IntelCommitLatched(Device: PGraphicsDevice; Crtc: LongInt): Boolean;
{ The interrupts' deferred call: a pipe's events. }
procedure HandleIntelPipeEvents(Gpu: PIntelGpu; Pipe: LongInt; Events: LongWord);

implementation

uses
  Drivers.IntelTypecDisplay,
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Debug.Output,
  Graphics.KmsState,
  Graphics.KmsObjects,
  Graphics.KmsVblank,
  Boot.Information,
  Drivers.Edid,
  Drivers.IntelVbt,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelDisplayReadout,
  Drivers.IntelInterrupts,
  Drivers.IntelPlanes,
  Drivers.IntelModeset,
  Drivers.IntelGen9State,
  Drivers.IntelGen9Modeset,
  Drivers.IntelGen9Outputs,
  Drivers.IntelCacheFlush;

const
  PrimaryFormats: array[0..3] of LongWord = (DrmFormatXrgb8888, DrmFormatArgb8888, DrmFormatXbgr8888,
    DrmFormatAbgr8888);
  CursorFormats: array[0..0] of LongWord = (DrmFormatArgb8888);
  LinearStrideUnit = 64;
  CursorPitch = IntelCursorSize * 4;

{ --- Objects ----------------------------------------------------------------- }

function ConnectorTypeOf(Gpu: PIntelGpu; const Readout: TIntelPipeReadout): LongWord;
var
  Child: PIntelVbtChild;
begin
  Child := FindVbtChildOfPort(Gpu^.Vbt, Readout.Port);
  if (Readout.DdiMode = DdiModeHdmi) or (Readout.DdiMode = DdiModeDvi) then
    Result := DrmModeConnectorHdmia
  else if ((Child <> nil) and Child^.IsEdp) or ((Child = nil) and (Readout.Port = 0)) then
    Result := DrmModeConnectorEdp
  else
    Result := DrmModeConnectorDisplayPort;
end;

{ The pipe the firmware's console is on: the one scanning the address
  the boot information gave (the aperture's offset is the GGTT address);
  else the first lit. }
function ConsolePipe(Gpu: PIntelGpu; ApertureBase: QWord): LongInt;
var
  Pipe: LongInt;
begin
  Result := -1;
  for Pipe := 0 to MaximumIntelPipes - 1 do
    if Gpu^.Pipes[Pipe].Readout.Lit then
    begin
      if Result < 0 then
        Result := Pipe;
      if (ApertureBase <> 0) and (Gpu^.FirmwareFramebufferPhysical >= ApertureBase) and
         (Gpu^.FirmwareFramebufferPhysical - ApertureBase = Gpu^.Pipes[Pipe].Readout.PlaneSurface) then
        Exit(Pipe);
    end;
end;

procedure LogRefusedPipe(Pipe: LongInt; Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('pipe ');
  DebugWrite(PipeLetter(Pipe));
  DebugWrite(' left to the firmware: ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

function AddPipe(Gpu: PIntelGpu; Pipe: LongInt; WithEdid: Boolean): Boolean;
var
  Graphics: PGraphicsDevice;
  IntelPipe: ^TIntelPipe;
  Encoder: LongInt;
  Modes: array[0..0] of TDrmModeModeinfo;
  Size: TEdidSize;
  WidthMillimetres: LongWord;
  HeightMillimetres: LongWord;
begin
  Graphics := @Gpu^.Graphics;
  IntelPipe := @Gpu^.Pipes[Pipe];
  IntelPipe^.Crtc := AddKmsCrtc(Graphics);
  if IntelPipe^.Crtc < 0 then
    Exit(False);
  IntelPipe^.PrimaryPlane := AddKmsPlane(Graphics, KmsPlanePrimary, LongWord(1) shl IntelPipe^.Crtc, PrimaryFormats,
    False);
  IntelPipe^.CursorPlane := -1;
  if Gpu^.CursorAllowed and CursorIsUsable(IntelPipe^.Readout) then
    IntelPipe^.CursorPlane := AddKmsPlane(Graphics, KmsPlaneCursor, LongWord(1) shl IntelPipe^.Crtc, CursorFormats,
      False);
  Encoder := AddKmsEncoder(Graphics, DrmModeEncoderTmds, LongWord(1) shl IntelPipe^.Crtc);
  IntelPipe^.Connector := AddKmsConnector(Graphics, ConnectorTypeOf(Gpu, IntelPipe^.Readout), Encoder);
  if IntelPipe^.Connector < 0 then
    Exit(False);
  Modes[0] := IntelPipe^.Readout.Mode;
  Modes[0].ModeType := Modes[0].ModeType or DrmModeTypePreferred;
  WidthMillimetres := 0;
  HeightMillimetres := 0;
  if WithEdid and ParseEdid(@Gpu^.FirmwareEdid[0], Size) then
  begin
    WidthMillimetres := Size.WidthMillimetres;
    HeightMillimetres := Size.HeightMillimetres;
    SetKmsConnectorModes(Graphics, IntelPipe^.Connector, DrmConnectionConnected, Modes, WidthMillimetres,
      HeightMillimetres, @Gpu^.FirmwareEdid[0], EdidBlockSize);
  end
  else
  begin
    if Gpu^.Vbt.PanelTimings.Valid and (ConnectorTypeOf(Gpu, IntelPipe^.Readout) = DrmModeConnectorEdp) then
    begin
      WidthMillimetres := Gpu^.Vbt.PanelTimings.WidthMillimetres;
      HeightMillimetres := Gpu^.Vbt.PanelTimings.HeightMillimetres;
    end;
    SetKmsConnectorModes(Graphics, IntelPipe^.Connector, DrmConnectionConnected, Modes, WidthMillimetres,
      HeightMillimetres, nil, 0);
  end;
  { The KMS state starts as the firmware left it: the mode on, no
    framebuffer of the framework's (the emulation commits its own). }
  Result := True;
end;

{ Gen9 LP with intel.modeset=on: a CRTC per pipe, a connector per
  output. An output the firmware lit stays on its pipe (its encoder can
  have only that CRTC); the others can have any pipe the firmware left
  dark. }
function AddGen9KmsObjects(Gpu: PIntelGpu): LongInt;
const
  ConnectorTypes: array[TGen9OutputKind] of LongWord = (DrmModeConnectorDisplayPort, DrmModeConnectorEdp,
    DrmModeConnectorDisplayPort, DrmModeConnectorHdmia);
var
  Graphics: PGraphicsDevice;
  Pipe: LongInt;
  Index: LongInt;
  DarkCrtcs: LongWord;
  Possible: LongWord;
  Output: ^TIntelGen9Output;
begin
  Result := 0;
  Graphics := @Gpu^.Graphics;
  DarkCrtcs := 0;
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    Gpu^.Pipes[Pipe].Crtc := -1;
    Gpu^.Pipes[Pipe].PrimaryPlane := -1;
    Gpu^.Pipes[Pipe].CursorPlane := -1;
    Gpu^.Pipes[Pipe].Connector := -1;
    if Pipe >= Gpu^.Facts.PipeCount then
      Continue;
    Gpu^.Pipes[Pipe].Crtc := AddKmsCrtc(Graphics);
    if Gpu^.Pipes[Pipe].Crtc < 0 then
      Exit;
    Gpu^.Pipes[Pipe].PrimaryPlane := AddKmsPlane(Graphics, KmsPlanePrimary, LongWord(1) shl Gpu^.Pipes[Pipe].Crtc,
      PrimaryFormats, False);
    { A dark pipe's cursor gets its DDB share and watermarks when it is
      lit; a lit one's only if the firmware gave it them. }
    if Gpu^.CursorAllowed and ((Gpu^.Gen9.PipeOutput[Pipe] < 0) or CursorIsUsable(Gpu^.Pipes[Pipe].Readout)) then
      Gpu^.Pipes[Pipe].CursorPlane := AddKmsPlane(Graphics, KmsPlaneCursor, LongWord(1) shl Gpu^.Pipes[Pipe].Crtc,
        CursorFormats, False);
    if Gpu^.Gen9.PipeOutput[Pipe] < 0 then
      DarkCrtcs := DarkCrtcs or (LongWord(1) shl Gpu^.Pipes[Pipe].Crtc)
    else
      Gpu^.Pipes[Pipe].PlaneOn := True;
    Inc(Result);
  end;
  for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
  begin
    Output := @Gpu^.Gen9.Outputs[Index];
    if Output^.Pipe >= 0 then
      Possible := LongWord(1) shl Gpu^.Pipes[Output^.Pipe].Crtc
    else
      Possible := DarkCrtcs;
    if Possible = 0 then
      Continue;
    Output^.Encoder := AddKmsEncoder(Graphics, DrmModeEncoderTmds, Possible);
    Output^.Connector := AddKmsConnector(Graphics, ConnectorTypes[Output^.Kind], Output^.Encoder);
    if Output^.Connector < 0 then
      Continue;
    PublishGen9Output(Gpu, Index);
    if Output^.Pipe >= 0 then
      Gpu^.Pipes[Output^.Pipe].Connector := Output^.Connector;
  end;
end;

{ The output on Crtc in a commit's state (-1: none). }
function Gen9OutputOfCrtc(Gpu: PIntelGpu; Commit: PKmsCommit; Crtc: LongInt): LongInt;
var
  Index: LongInt;
  Connector: LongInt;
begin
  for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
  begin
    Connector := Gpu^.Gen9.Outputs[Index].Connector;
    if (Connector >= 0) and (Commit^.State.Connectors[Connector].Crtc = Crtc) then
      Exit(Index);
  end;
  Result := -1;
end;

function AddIntelKmsObjects(Gpu: PIntelGpu): LongInt;
var
  Pipe: LongInt;
  Console: LongInt;
  Reason: PChar;
begin
  if Gpu^.Gen9.Enabled then
    Exit(AddGen9KmsObjects(Gpu));
  Result := 0;
  Console := ConsolePipe(Gpu, Gpu^.ApertureBase);
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    Gpu^.Pipes[Pipe].Crtc := -1;
    Gpu^.Pipes[Pipe].PrimaryPlane := -1;
    Gpu^.Pipes[Pipe].CursorPlane := -1;
    Gpu^.Pipes[Pipe].Connector := -1;
    if not Gpu^.Pipes[Pipe].Readout.Lit then
      Continue;
    Reason := TakeOverRefusal(Gpu^.Pipes[Pipe].Readout);
    if Reason <> nil then
    begin
      LogRefusedPipe(Pipe, Reason);
      Continue;
    end;
    if AddPipe(Gpu, Pipe, Gpu^.HasFirmwareEdid and (Pipe = Console)) then
    begin
      Gpu^.Pipes[Pipe].PlaneOn := True;
      Inc(Result);
    end;
  end;
end;

{ --- Checks -------------------------------------------------------------------- }

function PipeOfCrtc(Gpu: PIntelGpu; Crtc: LongInt): LongInt;
var
  Pipe: LongInt;
begin
  for Pipe := 0 to MaximumIntelPipes - 1 do
    if Gpu^.Pipes[Pipe].Crtc = Crtc then
      Exit(Pipe);
  Result := -1;
end;

function SameTimings(const First, Second: TDrmModeModeinfo): Boolean;
begin
  Result := (First.Hdisplay = Second.Hdisplay) and (First.Vdisplay = Second.Vdisplay) and
    (First.Htotal = Second.Htotal) and (First.Vtotal = Second.Vtotal) and
    (First.HsyncStart = Second.HsyncStart) and (First.HsyncEnd = Second.HsyncEnd) and
    (First.VsyncStart = Second.VsyncStart) and (First.VsyncEnd = Second.VsyncEnd);
end;

procedure LogRefusal(Pipe: LongInt; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('pipe ');
  DebugWrite(PipeLetter(Pipe));
  DebugWrite(': commit refused: ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ The primary plane must cover the CRTC's mode (CrtcMode: the commit's,
  which may be a new one). }
function CheckPrimary(Gpu: PIntelGpu; Pipe: LongInt; const CrtcMode: TDrmModeModeinfo;
  const Plane: TKmsPlaneState): PChar;
var
  Framebuffer: PKmsFramebuffer;
  Mode: ^TDrmModeModeinfo;
begin
  Result := nil;
  Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
  if Framebuffer = nil then
    Exit;
  Mode := @CrtcMode;
  if Mode^.Hdisplay = 0 then
    Mode := @Gpu^.Pipes[Pipe].Readout.Mode;
  if (Plane.CrtcX <> 0) or (Plane.CrtcY <> 0) or (Plane.CrtcWidth <> Mode^.Hdisplay) or
     (Plane.CrtcHeight <> Mode^.Vdisplay) then
    Exit('the primary plane must cover the whole screen');
  if ((Plane.SourceWidth shr 16) <> Mode^.Hdisplay) or ((Plane.SourceHeight shr 16) <> Mode^.Vdisplay) or
     ((Plane.SourceX and $FFFF) <> 0) or ((Plane.SourceY and $FFFF) <> 0) then
    Exit('the primary plane cannot scale or show fractions of pixels');
  if not PrimaryFormatSupported(Framebuffer^.PixelFormat) then
    Exit('the primary plane does not show that format');
  if Framebuffer^.Modifier <> DrmFormatModLinear then
    Exit('the primary plane shows linear framebuffers only (for now)');
  if ((Framebuffer^.Pitches[0] mod LinearStrideUnit) <> 0) or (Framebuffer^.Offsets[0] <> 0) then
    Exit('a framebuffer''s lines must be 64-byte multiples and start at the buffer''s start');
end;

function CheckCursor(const Plane: TKmsPlaneState): PChar;
var
  Framebuffer: PKmsFramebuffer;
begin
  Result := nil;
  Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
  if Framebuffer = nil then
    Exit;
  if (Framebuffer^.Width <> IntelCursorSize) or (Framebuffer^.Height <> IntelCursorSize) or
     (Framebuffer^.PixelFormat <> DrmFormatArgb8888) or (Framebuffer^.Pitches[0] <> CursorPitch) or
     (Framebuffer^.Modifier <> DrmFormatModLinear) or (Framebuffer^.Offsets[0] <> 0) then
    Exit('the cursor is a linear 64x64 ARGB framebuffer');
  if (Plane.CrtcWidth <> IntelCursorSize) or (Plane.CrtcHeight <> IntelCursorSize) then
    Exit('the cursor cannot scale');
end;

function IntelAtomicCheck(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Gpu: PIntelGpu;
  Pipe: LongInt;
  IntelPipe: ^TIntelPipe;
  Crtc: ^TKmsCrtcState;
  Reason: PChar;
begin
  Gpu := IntelGpuOf(Device);
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    IntelPipe := @Gpu^.Pipes[Pipe];
    if IntelPipe^.Crtc < 0 then
      Continue;
    Crtc := @Commit^.State.Crtcs[IntelPipe^.Crtc];
    Reason := nil;
    if Gpu^.Gen9.Enabled then
      Reason := CheckGen9Crtc(Gpu, Pipe, Crtc^.Active, Gen9OutputOfCrtc(Gpu, Commit, IntelPipe^.Crtc), Crtc^.Mode)
    else if Crtc^.Active and not SameTimings(Crtc^.Mode, IntelPipe^.Readout.Mode) then
      Reason := CheckIntelModeChange(Gpu, Pipe, Crtc^.Mode);
    if Reason = nil then
      Reason := CheckPrimary(Gpu, Pipe, Crtc^.Mode, Commit^.State.Planes[IntelPipe^.PrimaryPlane]);
    if (Reason = nil) and (IntelPipe^.CursorPlane >= 0) then
      Reason := CheckCursor(Commit^.State.Planes[IntelPipe^.CursorPlane]);
    if Reason <> nil then
    begin
      LogRefusal(Pipe, Reason);
      Exit(ErrorInvalidArgument);
    end;
  end;
  if not Gpu^.Gen9.Enabled then
  begin
    Reason := IntelTypecCommitRefusal(Gpu, Commit);
    if Reason <> nil then
    begin
      DebugBeginMessage;
      DebugWriteTag('intel');
      DebugWrite('commit refused: ');
      DebugWriteLine(Reason);
      DebugEndMessage;
      Exit(ErrorInvalidArgument);
    end;
  end;
  Result := ErrorNone;
end;

{ --- Commits -------------------------------------------------------------------- }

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

function CommitPrimary(Gpu: PIntelGpu; Pipe: LongInt; Active: Boolean; const Plane: TKmsPlaneState): Boolean;
var
  IntelPipe: ^TIntelPipe;
  Framebuffer: PKmsFramebuffer;
  Clips: PDrmModeRect;
  Count: LongWord;
begin
  Result := True;
  IntelPipe := @Gpu^.Pipes[Pipe];
  Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
  if not Active or (Framebuffer = nil) then
  begin
    if IntelPipe^.PlaneOn then
      HidePrimaryPlane(Gpu, Pipe);
    IntelPipe^.ShownFramebuffer := nil;
    Exit;
  end;
  if (Framebuffer = IntelPipe^.ShownFramebuffer) and IntelPipe^.PlaneOn and
     (Plane.SourceX shr 16 = IntelPipe^.ShownSourceX) and (Plane.SourceY shr 16 = IntelPipe^.ShownSourceY) then
  begin
    { The same picture with new damage. }
    PlaneDamage(Plane, Clips, Count);
    if Count = 0 then
      FlushFramebufferClips(Framebuffer, nil, 0)
    else
      FlushFramebufferClips(Framebuffer, Clips, Count);
    Exit;
  end;
  FlushFramebufferClips(Framebuffer, nil, 0);
  Result := ShowPrimaryPlane(Gpu, Pipe, Framebuffer, Plane.SourceX shr 16, Plane.SourceY shr 16);
  if Result then
  begin
    IntelPipe^.ShownFramebuffer := Framebuffer;
    IntelPipe^.ShownSourceX := Plane.SourceX shr 16;
    IntelPipe^.ShownSourceY := Plane.SourceY shr 16;
  end;
end;

function CommitCursor(Gpu: PIntelGpu; Pipe: LongInt; Active: Boolean; const Plane: TKmsPlaneState): Boolean;
var
  Framebuffer: PKmsFramebuffer;
begin
  Result := True;
  Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
  if not Active or (Framebuffer = nil) then
  begin
    if Gpu^.Pipes[Pipe].CursorOn then
      HideCursorPlane(Gpu, Pipe);
    Exit;
  end;
  FlushFramebufferClips(Framebuffer, nil, 0);
  Result := ShowCursorPlane(Gpu, Pipe, Framebuffer, Plane.CrtcX, Plane.CrtcY);
end;

function IntelAtomicCommit(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Gpu: PIntelGpu;
  Pipe: LongInt;
  IntelPipe: ^TIntelPipe;
  Active: Boolean;
  Shown: Boolean;
begin
  Gpu := IntelGpuOf(Device);
  Shown := True;
  { The stop's shutdown commit (Drivers.IntelGpuStop): the pipes stay
    lit (the next driver takes the firmware's display over again) and
    show the firmware's framebuffer, the console's. }
  if Gpu^.ShowFirmwarePlanes then
  begin
    for Pipe := 0 to MaximumIntelPipes - 1 do
    begin
      IntelPipe := @Gpu^.Pipes[Pipe];
      if IntelPipe^.Crtc < 0 then
        Continue;
      if IntelPipe^.CursorOn then
        HideCursorPlane(Gpu, Pipe);
      ShowFirmwarePlane(Gpu, Pipe);
      IntelPipe^.ShownFramebuffer := nil;
    end;
    Exit(ErrorNone);
  end;
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    IntelPipe := @Gpu^.Pipes[Pipe];
    if (IntelPipe^.Crtc < 0) or ((Commit^.Crtcs and (LongWord(1) shl IntelPipe^.Crtc)) = 0) then
      Continue;
    Active := Commit^.State.Crtcs[IntelPipe^.Crtc].Active;
    { Gen9 LP: the pipe lit, changed or darkened as the CRTC says. }
    if Gpu^.Gen9.Enabled and not ApplyGen9Crtc(Gpu, Pipe, Active,
       Gen9OutputOfCrtc(Gpu, Commit, IntelPipe^.Crtc), Commit^.State.Crtcs[IntelPipe^.Crtc].Mode) then
      Shown := False;
    if Gpu^.Gen9.Enabled then
      Active := Active and IntelPipe^.Readout.Lit;
    { A new mode (checked: intel.modeset=on, the trained link fits). }
    if not Gpu^.Gen9.Enabled and Active and Commit^.State.Crtcs[IntelPipe^.Crtc].Changed and
       not SameTimings(Commit^.State.Crtcs[IntelPipe^.Crtc].Mode, IntelPipe^.Readout.Mode) and
       not ApplyIntelModeChange(Gpu, Pipe, Commit^.State.Crtcs[IntelPipe^.Crtc].Mode) then
      Shown := False;
    if Commit^.State.Planes[IntelPipe^.PrimaryPlane].Changed or
       Commit^.State.Crtcs[IntelPipe^.Crtc].Changed then
      Shown := CommitPrimary(Gpu, Pipe, Active, Commit^.State.Planes[IntelPipe^.PrimaryPlane]) and Shown;
    if (IntelPipe^.CursorPlane >= 0) and (Commit^.State.Planes[IntelPipe^.CursorPlane].Changed or
       Commit^.State.Crtcs[IntelPipe^.Crtc].Changed) then
      Shown := CommitCursor(Gpu, Pipe, Active, Commit^.State.Planes[IntelPipe^.CursorPlane]) and Shown;
  end;
  if Shown then
    Result := ErrorNone
  else
    Result := ErrorOutOfMemory;
end;

function IntelDirtyFramebuffer(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer; Clips: PDrmModeRect;
  ClipCount: LongWord): LongInt;
begin
  if Framebuffer = nil then
    Exit(ErrorInvalidArgument);
  if (Clips = nil) or (ClipCount = 0) then
    FlushFramebufferClips(Framebuffer, nil, 0)
  else
    FlushFramebufferClips(Framebuffer, Clips, ClipCount);
  Result := ErrorNone;
end;

{ --- Vblanks ---------------------------------------------------------------------- }

function IntelEnableVblank(Device: PGraphicsDevice; Crtc: LongInt): Boolean;
var
  Gpu: PIntelGpu;
  Pipe: LongInt;
begin
  Gpu := IntelGpuOf(Device);
  Pipe := PipeOfCrtc(Gpu, Crtc);
  Result := (Pipe >= 0) and Gpu^.InterruptsConnected;
  if Result then
    UnmaskIntelPipeVblank(Gpu, Pipe);
end;

procedure IntelDisableVblank(Device: PGraphicsDevice; Crtc: LongInt);
var
  Gpu: PIntelGpu;
  Pipe: LongInt;
begin
  Gpu := IntelGpuOf(Device);
  Pipe := PipeOfCrtc(Gpu, Crtc);
  if Pipe >= 0 then
    MaskIntelPipeVblank(Gpu, Pipe);
end;

function IntelCommitLatched(Device: PGraphicsDevice; Crtc: LongInt): Boolean;
var
  Gpu: PIntelGpu;
  Pipe: LongInt;
begin
  Gpu := IntelGpuOf(Device);
  Pipe := PipeOfCrtc(Gpu, Crtc);
  Result := (Pipe < 0) or PipeCommitLatched(Gpu, Pipe);
end;

procedure HandleIntelPipeEvents(Gpu: PIntelGpu; Pipe: LongInt; Events: LongWord);
begin
  if ((Events and PipeInterruptVblank) <> 0) and (Gpu^.Pipes[Pipe].Crtc >= 0) then
    HandleVblank(@Gpu^.Graphics, Gpu^.Pipes[Pipe].Crtc);
end;

end.
