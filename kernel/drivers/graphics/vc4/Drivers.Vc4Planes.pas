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
  The Raspberry Pi 5's planes as the HVS reads them, kept apart from the
  hardware so the host test (tools/Vc4Test) compares every word with
  Linux 7.3.7's own functions:

    THvsArea                drm_mm (drm_mm.c) with DRM_MM_INSERT_BEST:
                            the HVS's list memory, line buffer (LBM) and
                            prefetch buffer (UPM) are three of them
    InitializeVc4Hvs        __vc4_hvs_alloc's allocators for generation
                            6, and the filter kernel's room
    ResetPlaneState         vc4_plane_reset
    DuplicatePlaneState     vc4_plane_duplicate_state
    DestroyPlaneState       vc4_plane_destroy_state
    CheckPlane              vc4_plane_atomic_check: vc6_plane_mode_set
                            (with drm_atomic_helper_check_plane_state's
                            clipping and scaling), vc4_plane_allocate_lbm,
                            vc6_plane_allocate_upm, vc6_plane_free_upm
    AllocateCrtcList        vc4_hvs_atomic_check's list allocation
    FlushCrtcList           vc4_hvs_atomic_flush for generation 6: the
                            planes' words in zpos order, the end word,
                            background fill, and the list installed
                            when the channel was already running

  The display list memory is reached as Drivers.Vc4Program's routines
  reach it: byte offsets from the list memory's start. Linear RGB
  framebuffers only (the KMS core makes no planar ones); the YUV and
  SAND paths of vc6_plane_mode_set are left out.
}
unit Drivers.Vc4Planes;

{$mode objfpc}
{$Q-}
{$R-}

interface

uses
  Drivers.Vc4Program;

const
  { -EINVAL, -ENOSPC, -ERANGE, as Linux's functions return them. }
  Vc4ErrorInvalid = -22;
  Vc4ErrorNoSpace = -28;
  Vc4ErrorRange = -34;
  { Nodes an area holds besides its head (planes and lists of two
    CRTCs, old and new states together). }
  HvsAreaNodes = 63;
  { The most words one plane's list has: CTL0, POS0, CTL2, POS1, POS2,
    POS3, three pointer words, the LBM word, scaling words and the four
    kernel words, and the end word. }
  Vc4PlaneListWords = 32;
  { VC4_NUM_UPM_HANDLES. }
  Vc4UpmHandles = 32;
  { __vc4_hvs_alloc's sizes for generation 6: the line buffer in words,
    the prefetch buffer in bytes (1024 of HVS_UBM_WORD_SIZE). }
  HvsLbmWords = 1024;
  HvsUpmBytes = 1024 * 256;
  { The list memory's size a test uses (vc4_hvs's kunit value; the
    driver reads SCALER6_CXM_SIZE). }
  HvsTestListWords = 4096;
  { drm_blend.h. }
  BlendPremultiplied = 0;
  BlendCoverage = 1;
  BlendPixelNone = 2;
  AlphaOpaque = $FFFF;
  { VC4_HVS_CHANNEL_DISABLED. }
  HvsChannelDisabled = LongWord(-1);

type
  TVc4Scaling = (Vc4ScalingNone, Vc4ScalingTpz, Vc4ScalingPpf);

  THvsAreaNode = record
    Start: QWord;
    Size: QWord;
    { The hole after it (to the next node's start; 0: none), and when
      the hole was last put in the size tree (drm_mm's order among holes
      of one size). }
    HoleSize: QWord;
    HoleStamp: QWord;
    { The address order (node 0 the head, which ends where the area
      starts). }
    Next: LongInt;
    Previous: LongInt;
    Used: Boolean;
  end;

  THvsArea = record
    Nodes: array[0..HvsAreaNodes] of THvsAreaNode;
    Stamp: QWord;
  end;

  TVc4UpmReference = record
    References: LongInt;
    Size: QWord;
    { The area node (0: none). }
    Node: LongInt;
  end;

  TVc4Hvs = record
    SteppingD: Boolean;
    ListArea: THvsArea;
    LbmArea: THvsArea;
    UpmArea: THvsArea;
    { The handles 1-32 (ida: the lowest free one is given). }
    UpmUsed: array[1..Vc4UpmHandles] of Boolean;
    Upm: array[1..Vc4UpmHandles] of TVc4UpmReference;
    { The filter kernel's words in the list memory. }
    KernelNode: LongInt;
    KernelStart: LongWord;
  end;
  PVc4Hvs = ^TVc4Hvs;

  { What a plane is set to (drm_plane_state's values). }
  TVc4PlaneSetting = record
    { False: no framebuffer (the plane is off). }
    Enabled: Boolean;
    { DRM_FORMAT_*; the framebuffer's size, pitch, offset and the
      address its memory has for the HVS. }
    Format: LongWord;
    FramebufferWidth: LongWord;
    FramebufferHeight: LongWord;
    Pitch: LongWord;
    Offset: LongWord;
    Address: QWord;
    { 16.16 fixed point. }
    SourceX: LongWord;
    SourceY: LongWord;
    SourceWidth: LongWord;
    SourceHeight: LongWord;
    CrtcX: LongInt;
    CrtcY: LongInt;
    CrtcWidth: LongWord;
    CrtcHeight: LongWord;
    Rotation: LongWord;
    Alpha: Word;
    BlendMode: Word;
  end;

  { The CRTC a plane is on: its state's enable, the mode's size (its
    crtc_ values for drm_mode_get_hv_timing equal these for the modes
    the driver takes) and refresh (drm_mode_vrefresh). }
  TVc4PlaneCrtc = record
    Enabled: Boolean;
    Width: LongWord;
    Height: LongWord;
    Refresh: LongWord;
  end;

  { vc4_plane_state. }
  TVc4PlaneState = record
    Setting: TVc4PlaneSetting;
    Words: array[0..Vc4PlaneListWords - 1] of LongWord;
    Count: LongWord;
    Position0Offset: LongWord;
    Position2Offset: LongWord;
    Pointer0Offset: LongWord;
    LbmOffset: LongWord;
    CrtcX: LongInt;
    CrtcY: LongInt;
    CrtcWidth: LongInt;
    CrtcHeight: LongInt;
    SourceX: LongWord;
    SourceY: LongWord;
    SourceWidth: array[0..1] of LongWord;
    SourceHeight: array[0..1] of LongWord;
    XScaling: array[0..1] of TVc4Scaling;
    YScaling: array[0..1] of TVc4Scaling;
    Unity: Boolean;
    { drm_plane_state.visible (drm_atomic_helper_check_plane_state). }
    Visible: Boolean;
    { The LBM node (0: none) and its start. }
    LbmNode: LongInt;
    LbmStart: LongWord;
    LbmSize: LongWord;
    { The UPM handle (0: none). }
    UpmHandle: LongWord;
    UpmBufferLines: LongWord;
    NeedsBackgroundFill: Boolean;
    ListInitialized: Boolean;
    HvsLoad: QWord;
    MemoryBusLoad: QWord;
    { Why CheckPlane refused (nil: it did not). }
    Refusal: PChar;
  end;
  PVc4PlaneState = ^TVc4PlaneState;

procedure InitializeHvsArea(out Area: THvsArea; Start, Size: QWord);
{ drm_mm_insert_node_generic(mm, node, Size, Alignment, 0,
  DRM_MM_INSERT_BEST): 0 or Vc4ErrorNoSpace. }
function InsertHvsArea(var Area: THvsArea; Size, Alignment: QWord; out Node: LongInt): LongInt;
procedure RemoveHvsArea(var Area: THvsArea; Node: LongInt);
function HvsAreaStart(const Area: THvsArea; Node: LongInt): QWord;

{ The allocators with the list memory's size in words; the kernel's
  room taken first, as vc4_hvs_bind's upload takes it. }
function InitializeVc4Hvs(out Hvs: TVc4Hvs; SteppingD: Boolean; ListWords: LongWord): Boolean;
{ HVS_PIXEL_FORMAT_*, its HVS 5 pixel order, bytes per pixel and alpha
  of a format (False: not one the planes take). }
function FindVc4Format(Format: LongWord; out Entry: TVc4Format): Boolean;
{ drm_mode_vrefresh. }
function ModeRefresh(ClockKilohertz, Htotal, Vtotal, Flags, Vscan: LongWord): LongWord;

procedure ResetPlaneState(out State: TVc4PlaneState);
procedure DuplicatePlaneState(var Hvs: TVc4Hvs; const Old: TVc4PlaneState; out State: TVc4PlaneState);
procedure DestroyPlaneState(var Hvs: TVc4Hvs; var State: TVc4PlaneState);
{ The new state's setting checked: 0, or a negative error with
  State.Refusal saying why. OldEnabled: the plane's old state had a
  framebuffer. }
function CheckPlane(var Hvs: TVc4Hvs; var State: TVc4PlaneState; OldEnabled: Boolean;
  const Crtc: TVc4PlaneCrtc): LongInt;
{ vc4_hvs_atomic_check's list: the planes' words and the end word. }
function AllocateCrtcList(var Hvs: TVc4Hvs; Words: LongWord; out Node: LongInt): LongInt;
{ vc4_hvs_atomic_flush: Planes in normalized zpos order, the list at
  word ListStart; Install when the CRTC is and was active. The words
  written (Linux warns when they differ from the allocation). }
function FlushCrtcList(const HvsAccess, ListAccess: TRegisterAccess; SteppingD: Boolean; Channel: LongWord;
  ListStart: LongWord; const Planes: array of PVc4PlaneState; Install: Boolean): LongWord;

implementation

uses
  Runtime.Memory,
  Abi.Graphics,
  Drivers.Vc4Registers;

const
  { SCALER_CTL0_END (SCALER6_CTL0_END has its value). }
  ListEndWord = LongWord(1) shl 31;
  ListContextWord = LongWord($C0C0C0C0);
  PhaseBits = 6;
  { DRM_MODE_ROTATE_MASK and DRM_MODE_REFLECT_MASK. }
  RotateMask = DrmModeRotate0 or DrmModeRotate90 or DrmModeRotate180 or DrmModeRotate270;
  ReflectMask = DrmModeReflectX or DrmModeReflectY;

{ An arithmetic shift right (C's >> on a signed int; the kernel has no
  SarLongint). }
function ShiftRightSigned(Value: LongInt; Count: LongWord): LongInt;
begin
  if Value >= 0 then
    Result := LongInt(LongWord(Value) shr Count)
  else
    Result := not LongInt(LongWord(not Value) shr Count);
end;

function SetField(Value: QWord; Mask: LongWord): LongWord;
var
  Shift: LongWord;
begin
  Shift := 0;
  while (Shift < 31) and (((Mask shr Shift) and 1) = 0) do
    Inc(Shift);
  Result := LongWord((Value shl Shift) and Mask);
end;

{ --- drm_mm ------------------------------------------------------------- }

function NodeEnd(const Area: THvsArea; Node: LongInt): QWord;
begin
  Result := Area.Nodes[Node].Start + Area.Nodes[Node].Size;
end;

procedure AddHole(var Area: THvsArea; Node: LongInt);
begin
  Area.Nodes[Node].HoleSize := Area.Nodes[Area.Nodes[Node].Next].Start - NodeEnd(Area, Node);
  Inc(Area.Stamp);
  Area.Nodes[Node].HoleStamp := Area.Stamp;
end;

procedure RemoveHole(var Area: THvsArea; Node: LongInt);
begin
  Area.Nodes[Node].HoleSize := 0;
  Area.Nodes[Node].HoleStamp := 0;
end;

procedure InitializeHvsArea(out Area: THvsArea; Start, Size: QWord);
begin
  ZeroMemory(@Area, SizeOf(Area));
  { drm_mm_init: the head ends where the area starts. }
  Area.Nodes[0].Start := Start + Size;
  Area.Nodes[0].Size := QWord(0) - Size;
  Area.Nodes[0].Next := 0;
  Area.Nodes[0].Previous := 0;
  Area.Nodes[0].Used := True;
  AddHole(Area, 0);
end;

{ The hole after From in the size tree's order from the best (the
  smallest that holds Size, the latest put of one size): rb_prev, to the
  next larger or the earlier of one size. From -1: the first. }
function NextHole(const Area: THvsArea; From: LongInt; Size: QWord): LongInt;
var
  Index: LongInt;
  Better: Boolean;
  Hole: QWord;
begin
  Result := -1;
  for Index := 0 to HvsAreaNodes do
  begin
    if not Area.Nodes[Index].Used then
      Continue;
    Hole := Area.Nodes[Index].HoleSize;
    if (Hole = 0) or (Hole < Size) then
      Continue;
    if From >= 0 then
      if (Hole < Area.Nodes[From].HoleSize) or
        ((Hole = Area.Nodes[From].HoleSize) and (Area.Nodes[Index].HoleStamp >= Area.Nodes[From].HoleStamp)) then
        Continue;
    if Result < 0 then
      Better := True
    else
      Better := (Hole < Area.Nodes[Result].HoleSize) or
        ((Hole = Area.Nodes[Result].HoleSize) and (Area.Nodes[Index].HoleStamp > Area.Nodes[Result].HoleStamp));
    if Better then
      Result := Index;
  end;
end;

function InsertHvsArea(var Area: THvsArea; Size, Alignment: QWord; out Node: LongInt): LongInt;
var
  Hole: LongInt;
  Index: LongInt;
  Largest: QWord;
  HoleStart: QWord;
  HoleEnd: QWord;
  Start: QWord;
  Remainder: QWord;
begin
  Node := 0;
  Result := Vc4ErrorNoSpace;
  if Size = 0 then
    Exit;
  Largest := 0;
  for Index := 0 to HvsAreaNodes do
    if Area.Nodes[Index].Used and (Area.Nodes[Index].HoleSize > Largest) then
      Largest := Area.Nodes[Index].HoleSize;
  if Largest < Size then
    Exit;
  if Alignment <= 1 then
    Alignment := 0;
  Hole := NextHole(Area, -1, Size);
  while Hole >= 0 do
  begin
    HoleStart := NodeEnd(Area, Hole);
    HoleEnd := HoleStart + Area.Nodes[Hole].HoleSize;
    Start := HoleStart;
    if (HoleEnd > Start) and (HoleEnd - Start >= Size) then
    begin
      if Alignment <> 0 then
      begin
        if (Alignment and (Alignment - 1)) = 0 then
          Remainder := Start and (Alignment - 1)
        else
          Remainder := Start mod Alignment;
        if Remainder <> 0 then
        begin
          Start := Start - Remainder + Alignment;
          if (Start < HoleStart) or (HoleEnd - Start < Size) or (HoleEnd <= Start) then
          begin
            Hole := NextHole(Area, Hole, Size);
            Continue;
          end;
        end;
      end;
      Index := 1;
      while (Index <= HvsAreaNodes) and Area.Nodes[Index].Used do
        Inc(Index);
      if Index > HvsAreaNodes then
        Exit;
      Area.Nodes[Index].Start := Start;
      Area.Nodes[Index].Size := Size;
      Area.Nodes[Index].HoleSize := 0;
      Area.Nodes[Index].HoleStamp := 0;
      Area.Nodes[Index].Used := True;
      Area.Nodes[Index].Previous := Hole;
      Area.Nodes[Index].Next := Area.Nodes[Hole].Next;
      Area.Nodes[Area.Nodes[Hole].Next].Previous := Index;
      Area.Nodes[Hole].Next := Index;
      RemoveHole(Area, Hole);
      if Start > HoleStart then
        AddHole(Area, Hole);
      if Start + Size < HoleEnd then
        AddHole(Area, Index);
      Node := Index;
      Result := 0;
      Exit;
    end;
    Hole := NextHole(Area, Hole, Size);
  end;
end;

procedure RemoveHvsArea(var Area: THvsArea; Node: LongInt);
var
  Previous: LongInt;
begin
  if (Node <= 0) or (Node > HvsAreaNodes) or not Area.Nodes[Node].Used then
    Exit;
  Previous := Area.Nodes[Node].Previous;
  RemoveHole(Area, Node);
  Area.Nodes[Previous].Next := Area.Nodes[Node].Next;
  Area.Nodes[Area.Nodes[Node].Next].Previous := Previous;
  Area.Nodes[Node].Used := False;
  Area.Nodes[Node].Start := 0;
  Area.Nodes[Node].Size := 0;
  RemoveHole(Area, Previous);
  AddHole(Area, Previous);
end;

function HvsAreaStart(const Area: THvsArea; Node: LongInt): QWord;
begin
  if (Node <= 0) or (Node > HvsAreaNodes) then
    Result := 0
  else
    Result := Area.Nodes[Node].Start;
end;

function InitializeVc4Hvs(out Hvs: TVc4Hvs; SteppingD: Boolean; ListWords: LongWord): Boolean;
begin
  ZeroMemory(@Hvs, SizeOf(Hvs));
  Hvs.SteppingD := SteppingD;
  InitializeHvsArea(Hvs.ListArea, HvsBootloaderDisplayListEnd, ListWords);
  InitializeHvsArea(Hvs.LbmArea, 0, HvsLbmWords);
  InitializeHvsArea(Hvs.UpmArea, 0, HvsUpmBytes);
  Result := InsertHvsArea(Hvs.ListArea, HvsKernelWords, 0, Hvs.KernelNode) = 0;
  Hvs.KernelStart := LongWord(HvsAreaStart(Hvs.ListArea, Hvs.KernelNode));
end;

{ --- Formats and modes ---------------------------------------------------- }

function FindVc4Format(Format: LongWord; out Entry: TVc4Format): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to HvsFormatCount - 1 do
    if HvsFormats[Index].Drm = Format then
    begin
      Entry := HvsFormats[Index];
      Exit(True);
    end;
  ZeroMemory(@Entry, SizeOf(Entry));
  Result := False;
end;

function ModeRefresh(ClockKilohertz, Htotal, Vtotal, Flags, Vscan: LongWord): LongWord;
var
  Numerator: QWord;
  Denominator: QWord;
begin
  Result := 0;
  if (Htotal = 0) or (Vtotal = 0) then
    Exit;
  Numerator := 1;
  Denominator := 1;
  if (Flags and DrmModeFlagInterlace) <> 0 then
    Numerator := Numerator * 2;
  if (Flags and DrmModeFlagDblscan) <> 0 then
    Denominator := Denominator * 2;
  if Vscan > 1 then
    Denominator := Denominator * Vscan;
  Numerator := Numerator * ClockKilohertz;
  Denominator := Denominator * QWord(LongWord(Htotal * Vtotal));
  if (Numerator > High(LongWord)) or (Denominator > High(LongWord)) then
    Exit;
  Result := LongWord((Numerator * 1000 + Denominator div 2) div Denominator);
end;

{ --- Plane states ----------------------------------------------------------- }

procedure ResetPlaneState(out State: TVc4PlaneState);
begin
  ZeroMemory(@State, SizeOf(State));
  State.Setting.Alpha := AlphaOpaque;
  State.Setting.BlendMode := BlendPremultiplied;
  State.Setting.Rotation := DrmModeRotate0;
end;

procedure DuplicatePlaneState(var Hvs: TVc4Hvs; const Old: TVc4PlaneState; out State: TVc4PlaneState);
begin
  State := Old;
  State.LbmNode := 0;
  State.LbmStart := 0;
  State.LbmSize := 0;
  if State.UpmHandle <> 0 then
    Inc(Hvs.Upm[State.UpmHandle].References);
  State.ListInitialized := False;
  State.Refusal := nil;
end;

procedure ReleaseUpmHandle(var Hvs: TVc4Hvs; Handle: LongWord);
begin
  RemoveHvsArea(Hvs.UpmArea, Hvs.Upm[Handle].Node);
  Hvs.Upm[Handle].Node := 0;
  Hvs.Upm[Handle].Size := 0;
  Hvs.UpmUsed[Handle] := False;
end;

{ refcount_dec_and_test. }
function DropUpmReference(var Hvs: TVc4Hvs; Handle: LongWord): Boolean;
begin
  Dec(Hvs.Upm[Handle].References);
  Result := Hvs.Upm[Handle].References = 0;
end;

procedure DestroyPlaneState(var Hvs: TVc4Hvs; var State: TVc4PlaneState);
begin
  if State.LbmNode <> 0 then
    RemoveHvsArea(Hvs.LbmArea, State.LbmNode);
  State.LbmNode := 0;
  if State.UpmHandle <> 0 then
    if DropUpmReference(Hvs, State.UpmHandle) then
      ReleaseUpmHandle(Hvs, State.UpmHandle);
  State.UpmHandle := 0;
end;

{ --- drm_rect and drm_atomic_helper_check_plane_state ------------------------- }

type
  TRectangle = record
    X1, Y1, X2, Y2: LongInt;
  end;

function RectangleWidth(const R: TRectangle): LongInt;
begin
  Result := R.X2 - R.X1;
end;

function RectangleHeight(const R: TRectangle): LongInt;
begin
  Result := R.Y2 - R.Y1;
end;

{ The C int shift: wraps as the compiler does it. }
function ShiftedLeft16(Value: LongInt): LongInt;
begin
  Result := LongInt(LongWord(Value) shl 16);
end;

function ClipScaled(Source, Destination: LongInt; var Clip: LongInt): LongWord;
var
  Product: QWord;
begin
  Result := 0;
  if Destination = 0 then
    Exit;
  if Destination < Clip then
    Clip := Destination;
  Product := QWord(LongWord(Source)) * QWord(LongWord(Destination - Clip));
  if Source < ShiftedLeft16(Destination) then
    Result := LongWord((Product + QWord(LongWord(Destination)) - 1) div QWord(LongWord(Destination)))
  else
    Result := LongWord(Product div QWord(LongWord(Destination)));
end;

function ClipRectanglesScaled(var Source, Destination: TRectangle; const Clip: TRectangle): Boolean;
var
  Difference: LongInt;
  NewSize: LongWord;
begin
  Difference := Clip.X1 - Destination.X1;
  if Difference > 0 then
  begin
    NewSize := ClipScaled(RectangleWidth(Source), RectangleWidth(Destination), Difference);
    Source.X1 := Source.X2 - LongInt(NewSize);
    Destination.X1 := Destination.X1 + Difference;
  end;
  Difference := Clip.Y1 - Destination.Y1;
  if Difference > 0 then
  begin
    NewSize := ClipScaled(RectangleHeight(Source), RectangleHeight(Destination), Difference);
    Source.Y1 := Source.Y2 - LongInt(NewSize);
    Destination.Y1 := Destination.Y1 + Difference;
  end;
  Difference := Destination.X2 - Clip.X2;
  if Difference > 0 then
  begin
    NewSize := ClipScaled(RectangleWidth(Source), RectangleWidth(Destination), Difference);
    Source.X2 := Source.X1 + LongInt(NewSize);
    Destination.X2 := Destination.X2 - Difference;
  end;
  Difference := Destination.Y2 - Clip.Y2;
  if Difference > 0 then
  begin
    NewSize := ClipScaled(RectangleHeight(Source), RectangleHeight(Destination), Difference);
    Source.Y2 := Source.Y1 + LongInt(NewSize);
    Destination.Y2 := Destination.Y2 - Difference;
  end;
  Result := (RectangleWidth(Destination) > 0) and (RectangleHeight(Destination) > 0);
end;

function CalculateScale(Source, Destination: LongInt): LongInt;
begin
  if (Source < 0) or (Destination < 0) then
    Exit(Vc4ErrorInvalid);
  if Destination = 0 then
    Exit(0);
  if Source > ShiftedLeft16(Destination) then
    Result := (Source + Destination - 1) div Destination
  else
    Result := Source div Destination;
end;

{ drm_rect_calc_hscale and _vscale with the limits 1 and INT_MAX. }
function CheckScale(Source, Destination: LongInt): LongInt;
begin
  Result := CalculateScale(Source, Destination);
  if (Result < 0) or (Destination = 0) then
    Exit;
  if Result < 1 then
    Result := Vc4ErrorRange;
end;

procedure ReflectRectangle(var R: TRectangle; Width, Height: LongInt; Rotation: LongWord);
var
  Saved: TRectangle;
begin
  if (Rotation and (DrmModeReflectX or DrmModeReflectY)) = 0 then
    Exit;
  Saved := R;
  if (Rotation and DrmModeReflectX) <> 0 then
  begin
    R.X1 := Width - Saved.X2;
    R.X2 := Width - Saved.X1;
  end;
  if (Rotation and DrmModeReflectY) <> 0 then
  begin
    R.Y1 := Height - Saved.Y2;
    R.Y2 := Height - Saved.Y1;
  end;
end;

{ drm_rect_rotate. }
procedure RotateRectangle(var R: TRectangle; Width, Height: LongInt; Rotation: LongWord);
var
  Saved: TRectangle;
begin
  ReflectRectangle(R, Width, Height, Rotation);
  Saved := R;
  case Rotation and RotateMask of
    DrmModeRotate90:
      begin
        R.X1 := Saved.Y1;
        R.X2 := Saved.Y2;
        R.Y1 := Width - Saved.X2;
        R.Y2 := Width - Saved.X1;
      end;
    DrmModeRotate180:
      begin
        R.X1 := Width - Saved.X2;
        R.X2 := Width - Saved.X1;
        R.Y1 := Height - Saved.Y2;
        R.Y2 := Height - Saved.Y1;
      end;
    DrmModeRotate270:
      begin
        R.X1 := Height - Saved.Y2;
        R.X2 := Height - Saved.Y1;
        R.Y1 := Saved.X1;
        R.Y2 := Saved.X2;
      end;
  end;
end;

{ drm_rect_rotate_inv. }
procedure RotateRectangleBack(var R: TRectangle; Width, Height: LongInt; Rotation: LongWord);
var
  Saved: TRectangle;
begin
  Saved := R;
  case Rotation and RotateMask of
    DrmModeRotate90:
      begin
        R.X1 := Width - Saved.Y2;
        R.X2 := Width - Saved.Y1;
        R.Y1 := Saved.X1;
        R.Y2 := Saved.X2;
      end;
    DrmModeRotate180:
      begin
        R.X1 := Width - Saved.X2;
        R.X2 := Width - Saved.X1;
        R.Y1 := Height - Saved.Y2;
        R.Y2 := Height - Saved.Y1;
      end;
    DrmModeRotate270:
      begin
        R.X1 := Saved.Y1;
        R.X2 := Saved.Y2;
        R.Y1 := Height - Saved.X2;
        R.Y2 := Height - Saved.X1;
      end;
  end;
  ReflectRectangle(R, Width, Height, Rotation);
end;

{ drm_rotation_simplify(rotation, ROTATE_0 | REFLECT_X | REFLECT_Y). }
function SimplifyRotation(Rotation: LongWord): LongWord;
const
  Supported = DrmModeRotate0 or DrmModeReflectX or DrmModeReflectY;
var
  Lowest: LongWord;
  Bits: LongWord;
begin
  Result := Rotation;
  if (Rotation and not Supported) = 0 then
    Exit;
  Result := Result xor (DrmModeReflectX or DrmModeReflectY);
  Bits := Result and RotateMask;
  { ffs: the lowest set bit counted from 1, 0 for none. }
  Lowest := 0;
  if Bits <> 0 then
  begin
    Lowest := 1;
    while (Bits and 1) = 0 do
    begin
      Bits := Bits shr 1;
      Inc(Lowest);
    end;
  end;
  Result := (Result and ReflectMask) or (LongWord(1) shl ((Lowest + 1) mod 4));
end;

{ --- vc6_plane_mode_set ----------------------------------------------------- }

function ScalingMode(Source, Destination: LongWord): TVc4Scaling;
begin
  if Destination = Source shr 16 then
    Result := Vc4ScalingNone
  else if 3 * Destination >= 2 * (Source shr 16) then
    Result := Vc4ScalingPpf
  else
    Result := Vc4ScalingTpz;
end;

function ScaleField(const State: TVc4PlaneState; Channel: LongInt): LongWord;
begin
  case Ord(State.XScaling[Channel]) shl 2 or Ord(State.YScaling[Channel]) of
    Ord(Vc4ScalingPpf) shl 2 or Ord(Vc4ScalingPpf): Result := ScaleHorizontalPpfVerticalPpf;
    Ord(Vc4ScalingTpz) shl 2 or Ord(Vc4ScalingPpf): Result := ScaleHorizontalTpzVerticalPpf;
    Ord(Vc4ScalingPpf) shl 2 or Ord(Vc4ScalingTpz): Result := ScaleHorizontalPpfVerticalTpz;
    Ord(Vc4ScalingTpz) shl 2 or Ord(Vc4ScalingTpz): Result := ScaleHorizontalTpzVerticalTpz;
    Ord(Vc4ScalingPpf) shl 2 or Ord(Vc4ScalingNone): Result := ScaleHorizontalPpfVerticalNone;
    Ord(Vc4ScalingNone) shl 2 or Ord(Vc4ScalingPpf): Result := ScaleHorizontalNoneVerticalPpf;
    Ord(Vc4ScalingNone) shl 2 or Ord(Vc4ScalingTpz): Result := ScaleHorizontalNoneVerticalTpz;
    Ord(Vc4ScalingTpz) shl 2 or Ord(Vc4ScalingNone): Result := ScaleHorizontalTpzVerticalNone;
  else
    Result := 0;
  end;
end;

procedure WriteWord(var State: TVc4PlaneState; Value: LongWord);
begin
  if State.Count < Vc4PlaneListWords then
    State.Words[State.Count] := Value;
  Inc(State.Count);
end;

{ vc4_dlist_counter_increment: a word left for later. }
procedure SkipWord(var State: TVc4PlaneState);
begin
  Inc(State.Count);
end;

{ vc4_plane_setup_clipping_and_scaling for one-plane formats (no
  margins: the CRTC has none). }
function SetUpClippingAndScaling(var State: TVc4PlaneState; const Crtc: TVc4PlaneCrtc): LongInt;
var
  Source: TRectangle;
  Destination: TRectangle;
  Clip: TRectangle;
  Horizontal: LongInt;
  Vertical: LongInt;
  Setting: TVc4PlaneSetting;
begin
  Setting := State.Setting;
  Source.X1 := LongInt(Setting.SourceX);
  Source.Y1 := LongInt(Setting.SourceY);
  Source.X2 := LongInt(Setting.SourceX + Setting.SourceWidth);
  Source.Y2 := LongInt(Setting.SourceY + Setting.SourceHeight);
  Destination.X1 := Setting.CrtcX;
  Destination.Y1 := Setting.CrtcY;
  Destination.X2 := Setting.CrtcX + LongInt(Setting.CrtcWidth);
  Destination.Y2 := Setting.CrtcY + LongInt(Setting.CrtcHeight);
  RotateRectangle(Source, ShiftedLeft16(Setting.FramebufferWidth), ShiftedLeft16(Setting.FramebufferHeight),
    Setting.Rotation);
  Horizontal := CheckScale(RectangleWidth(Source), RectangleWidth(Destination));
  Vertical := CheckScale(RectangleHeight(Source), RectangleHeight(Destination));
  if (Horizontal < 0) or (Vertical < 0) then
  begin
    State.Refusal := 'the scaling is out of range';
    Exit(Vc4ErrorRange);
  end;
  ZeroMemory(@Clip, SizeOf(Clip));
  if Crtc.Enabled then
  begin
    Clip.X2 := LongInt(Crtc.Width);
    Clip.Y2 := LongInt(Crtc.Height);
  end;
  State.Visible := ClipRectanglesScaled(Source, Destination, Clip);
  RotateRectangleBack(Source, ShiftedLeft16(Setting.FramebufferWidth), ShiftedLeft16(Setting.FramebufferHeight),
    Setting.Rotation);

  State.SourceX := LongWord(Source.X1);
  State.SourceY := LongWord(Source.Y1);
  State.SourceWidth[0] := LongWord(Source.X2) - State.SourceX;
  State.SourceHeight[0] := LongWord(Source.Y2) - State.SourceY;
  State.CrtcX := Destination.X1;
  State.CrtcY := Destination.Y1;
  State.CrtcWidth := Destination.X2 - Destination.X1;
  State.CrtcHeight := Destination.Y2 - Destination.Y1;
  State.XScaling[0] := ScalingMode(State.SourceWidth[0], LongWord(State.CrtcWidth));
  State.YScaling[0] := ScalingMode(State.SourceHeight[0], LongWord(State.CrtcHeight));
  State.Unity := (State.XScaling[0] = Vc4ScalingNone) and (State.YScaling[0] = Vc4ScalingNone);
  State.XScaling[1] := Vc4ScalingNone;
  State.YScaling[1] := Vc4ScalingNone;
  Result := 0;
end;

procedure WriteTpz(var State: TVc4PlaneState; Source, Destination: LongWord);
var
  Scale: LongWord;
  Reciprocal: LongWord;
begin
  Scale := Source div Destination;
  Reciprocal := High(LongWord) div Scale;
  WriteWord(State, SetField(Scale, TpzScaleMask) or SetField(0, TpzInitialPhaseMask));
  WriteWord(State, SetField(Reciprocal, TpzRecipMask));
end;

procedure WritePpf(var State: TVc4PlaneState; Source, Destination, Position: LongWord; Channel: LongInt);
var
  Scale: LongWord;
  Offset: LongInt;
  Offset2: LongInt;
  Phase: LongInt;
begin
  Scale := Source div Destination;
  if Channel <> 0 then
  begin
    Offset := LongInt(((Position and $1FFFF) shr (16 - PhaseBits)) shr 1);
    Offset := Offset - ((1 shl PhaseBits) shr 2);
  end
  else
  begin
    Offset := LongInt((Position and $FFFF) shr (16 - PhaseBits));
    Offset := Offset - ((1 shl PhaseBits) shr 1);
    Scale := Scale and not LongWord(1);
  end;
  Offset2 := LongInt(Source - Destination * Scale);
  Offset2 := ShiftRightSigned(Offset2, 16 - PhaseBits);
  Phase := Offset + ShiftRightSigned(Offset2, 1);
  if Phase >= 1 shl PhaseBits then
    Phase := (1 shl PhaseBits) - 1;
  Phase := Phase and LongInt(PpfInitialPhaseMask);
  WriteWord(State, PpfAutomaticGainControl or SetField(Scale, PpfScaleMask) or
    SetField(LongWord(Phase), PpfInitialPhaseMask));
end;

procedure WriteScalingParameters(var State: TVc4PlaneState; Channel: LongInt);
begin
  if State.XScaling[Channel] = Vc4ScalingPpf then
    WritePpf(State, State.SourceWidth[Channel], LongWord(State.CrtcWidth), State.SourceX, Channel);
  if State.YScaling[Channel] = Vc4ScalingPpf then
  begin
    WritePpf(State, State.SourceHeight[Channel], LongWord(State.CrtcHeight), State.SourceY, Channel);
    WriteWord(State, ListContextWord);
  end;
  if State.XScaling[Channel] = Vc4ScalingTpz then
    WriteTpz(State, State.SourceWidth[Channel], LongWord(State.CrtcWidth));
  if State.YScaling[Channel] = Vc4ScalingTpz then
  begin
    WriteTpz(State, State.SourceHeight[Channel], LongWord(State.CrtcHeight));
    WriteWord(State, ListContextWord);
  end;
end;

{ vc4_lbm_channel_size for RGB (the plane's drm_plane_state width; the
  loop counting scaled channels looks at the one channel twice, as
  Linux's does). }
function LbmChannelSize(const State: TVc4PlaneState; const Format: TVc4Format; Channel: LongInt): LongWord;
var
  Width: LongWord;
  PerComponent: LongWord;
  Components: LongWord;
  Words: LongWord;
  Lines: LongWord;
  Scaled: LongWord;
  Index: LongInt;
begin
  Result := 0;
  Width := State.Setting.SourceWidth shr 16;
  if State.Setting.CrtcWidth < Width then
    Width := State.Setting.CrtcWidth;
  Width := ((Width - 1) or 3) + 1;
  case State.YScaling[Channel] of
    Vc4ScalingPpf: PerComponent := 4;
    Vc4ScalingTpz: PerComponent := 2;
  else
    Exit;
  end;
  if Format.HasAlpha then
    Components := 4
  else
    Components := 3;
  if (State.Setting.Alpha <> AlphaOpaque) and Format.HasAlpha then
    Dec(Components);
  Words := Width * PerComponent * Components;
  Lines := (Words + 127) div 128;
  Scaled := 0;
  for Index := 0 to 1 do
    if State.YScaling[Channel] <> Vc4ScalingNone then
      Inc(Scaled);
  if Scaled = 1 then
    Lines := Lines div 2;
  Result := Lines;
end;

function LbmSize(const State: TVc4PlaneState; const Format: TVc4Format): LongWord;
begin
  if (State.YScaling[0] = Vc4ScalingNone) and (State.YScaling[1] = Vc4ScalingNone) then
    Result := 0
  else
    Result := LbmChannelSize(State, Format, 0);
end;

function UpmSize(const State: TVc4PlaneState): QWord;
var
  WordsPerLine: LongWord;
begin
  WordsPerLine := (State.Setting.Pitch + 62) div 32;
  Result := QWord(WordsPerLine * 32) * QWord(LongWord(2) shl State.UpmBufferLines);
  Result := (Result + HvsUpmWordBytes - 1) and not QWord(HvsUpmWordBytes - 1);
end;

procedure CalculateLoad(var State: TVc4PlaneState; const Format: TVc4Format; const Crtc: TVc4PlaneCrtc);
var
  Shift: LongWord;
  Factor: LongWord;
begin
  if (State.XScaling[0] <> Vc4ScalingNone) or (State.XScaling[1] <> Vc4ScalingNone) or
    (State.YScaling[0] <> Vc4ScalingNone) or (State.YScaling[1] <> Vc4ScalingNone) then
    Shift := 1
  else
    Shift := 2;
  State.MemoryBusLoad := 0;
  State.HvsLoad := 0;
  Factor := ((State.SourceHeight[0] shr 16) + LongWord(State.CrtcHeight) - 1) div LongWord(State.CrtcHeight);
  State.MemoryBusLoad := State.MemoryBusLoad + LongWord((State.SourceWidth[0] shr 16) *
    (State.SourceHeight[0] shr 16) * Factor * Format.BytesPerPixel);
  State.HvsLoad := State.HvsLoad + QWord(Int64(LongInt(State.CrtcHeight * State.CrtcWidth)));
  State.HvsLoad := State.HvsLoad * Crtc.Refresh;
  State.HvsLoad := State.HvsLoad shr Shift;
  State.MemoryBusLoad := State.MemoryBusLoad * Crtc.Refresh;
end;

function AlphaBlendMode(SteppingD: Boolean; const Format: TVc4Format; BlendMode: Word): LongWord;
begin
  if SteppingD then
  begin
    if BlendMode = BlendPremultiplied then
      Result := ListControl2AlphaPremultiplied
    else
      Result := 0;
    Exit;
  end;
  if not Format.HasAlpha then
    Exit(SetField(ListAlphaModeFixed, ListControl2AlphaModeMask));
  case BlendMode of
    BlendPixelNone: Result := SetField(ListAlphaModeFixed, ListControl2AlphaModeMask);
    BlendCoverage: Result := SetField(ListAlphaModePipeline, ListControl2AlphaModeMask);
  else
    Result := SetField(ListAlphaModePipeline, ListControl2AlphaModeMask) or ListControl2AlphaPremultiplied;
  end;
end;

function AlphaMaskMode(SteppingD: Boolean; const Format: TVc4Format; BlendMode: Word): LongWord;
begin
  if SteppingD and (not Format.HasAlpha or (BlendMode = BlendPixelNone)) then
    Result := SetField(ListAlphaMaskFixedD, ListControlAlphaMaskMask)
  else
    Result := SetField(ListAlphaMaskNone, ListControlAlphaMaskMask);
end;

function BuildPlaneList(var Hvs: TVc4Hvs; var State: TVc4PlaneState; const Crtc: TVc4PlaneCrtc;
  out Format: TVc4Format): LongInt;
var
  Setting: TVc4PlaneSetting;
  Scale0: LongWord;
  Scale1: LongWord;
  Rotation: LongWord;
  SourceX: LongWord;
  SourceY: LongWord;
  Width: LongWord;
  Height: LongWord;
  Offset: QWord;
  Address: QWord;
  MixAlpha: Boolean;
  CoversScreen: Boolean;
  Kernel: LongWord;
begin
  Result := 0;
  if not FindVc4Format(State.Setting.Format, Format) then
  begin
    State.Refusal := 'the framebuffer''s format is not one the HVS reads';
    Exit(Vc4ErrorInvalid);
  end;
  if State.ListInitialized then
    Exit;
  Result := SetUpClippingAndScaling(State, Crtc);
  if Result <> 0 then
    Exit;
  Setting := State.Setting;
  if (State.SourceWidth[0] = 0) or (State.SourceHeight[0] = 0) or (State.CrtcWidth = 0) or
    (State.CrtcHeight = 0) then
  begin
    State.ListInitialized := True;
    Exit;
  end;
  Width := State.SourceWidth[0] shr 16;
  Height := State.SourceHeight[0] shr 16;
  Scale0 := ScaleField(State, 0);
  Scale1 := Scale0;
  Rotation := SimplifyRotation(Setting.Rotation);
  SourceY := State.SourceY shr 16;
  if (Rotation and DrmModeReflectY) <> 0 then
    SourceY := SourceY + Height - 1;
  SourceX := State.SourceX shr 16;
  Offset := QWord(LongWord(SourceY * Setting.Pitch)) + QWord(LongWord(SourceX * Format.BytesPerPixel));

  if ((State.SourceX and $FFFF) <> 0) and (State.SourceX < Setting.FramebufferWidth shl 16) then
    Inc(Width);
  if (((State.SourceX + State.SourceWidth[0]) and $FFFF) <> 0) and
    (State.SourceX + State.SourceWidth[0] < Setting.FramebufferWidth shl 16) then
    Inc(Width);
  if ((State.SourceY and $FFFF) <> 0) and (State.SourceY < Setting.FramebufferHeight shl 16) then
    Inc(Height);
  if (((State.SourceY + State.SourceHeight[0]) and $FFFF) <> 0) and
    (State.SourceY + State.SourceHeight[0] < Setting.FramebufferHeight shl 16) then
    Inc(Height);

  MixAlpha := (Setting.Alpha <> AlphaOpaque) and Format.HasAlpha;
  State.Count := 0;
  { Control word 0. }
  WriteWord(State, ListControlValid or SetField(ListAddressModeLinear, ListControlAddressModeMask) or
    AlphaMaskMode(Hvs.SteppingD, Format, Setting.BlendMode) or
    LongWord(Ord(State.Unity)) * ListControlUnity or SetField(Format.Order, ListControlOrderMask) or
    SetField(Scale1, ListControlScale1Mask) or SetField(Scale0, ListControlScale0Mask) or
    SetField(Format.Hvs, ListControlFormatMask));
  { Position word 0. }
  State.Position0Offset := State.Count;
  WriteWord(State, SetField(LongWord(State.CrtcY), ListPosition0StartYMask) or
    LongWord(Ord((Rotation and DrmModeReflectX) <> 0)) * ListPosition0HorizontalFlip or
    SetField(LongWord(State.CrtcX), ListPosition0StartXMask));
  { Control word 2: alpha and the converter (RGB: none). }
  WriteWord(State, AlphaBlendMode(Hvs.SteppingD, Format, Setting.BlendMode) or
    LongWord(Ord(MixAlpha)) * ListControl2AlphaMix or SetField(Setting.Alpha shr 4, ListControl2AlphaMask));
  { Position word 1: the scaled size. }
  if not State.Unity then
    WriteWord(State, SetField(LongWord(State.CrtcHeight - 1), ListPosition1LinesMask) or
      SetField(LongWord(State.CrtcWidth - 1), ListPosition1WidthMask));
  { Position word 2: the source's size. }
  State.Position2Offset := State.Count;
  WriteWord(State, SetField(Height - 1, ListPosition2LinesMask) or SetField(Width - 1, ListPosition2WidthMask));
  { Position word 3: context. }
  WriteWord(State, ListContextWord);
  { The pointer words. }
  Address := Setting.Address + Setting.Offset + Offset;
  State.Pointer0Offset := State.Count;
  WriteWord(State, LongWord(Ord((Rotation and DrmModeReflectY) <> 0)) * ListPointer0VerticalFlip or
    SetField(LongWord(Address shr 32) and $FF, ListPointer0UpperAddressMask));
  WriteWord(State, LongWord(Address));
  WriteWord(State, SetField(Setting.Pitch, ListPointer2PitchMask));

  State.LbmOffset := 0;
  if not State.Unity then
  begin
    if (State.YScaling[0] <> Vc4ScalingNone) or (State.YScaling[1] <> Vc4ScalingNone) then
    begin
      State.LbmOffset := State.Count;
      SkipWord(State);
    end;
    if (State.XScaling[0] <> Vc4ScalingNone) or (State.XScaling[1] <> Vc4ScalingNone) or
      (State.YScaling[0] <> Vc4ScalingNone) or (State.YScaling[1] <> Vc4ScalingNone) then
      WriteScalingParameters(State, 0);
    if (State.XScaling[0] = Vc4ScalingPpf) or (State.YScaling[0] = Vc4ScalingPpf) or
      (State.XScaling[1] = Vc4ScalingPpf) or (State.YScaling[1] = Vc4ScalingPpf) then
    begin
      Kernel := SetField(Hvs.KernelStart, PpfKernelOffsetMask);
      WriteWord(State, Kernel);
      WriteWord(State, Kernel);
      WriteWord(State, Kernel);
      WriteWord(State, Kernel);
    end;
  end;
  WriteWord(State, ListControlEnd);
  State.Words[0] := State.Words[0] or SetField(State.Count, ListControlNextMask);

  CoversScreen := (State.CrtcX = 0) and (State.CrtcY = 0) and (LongWord(State.CrtcWidth) = Crtc.Width) and
    (LongWord(State.CrtcHeight) = Crtc.Height);
  State.NeedsBackgroundFill := Format.HasAlpha or not CoversScreen or (Setting.Alpha <> AlphaOpaque);
  State.ListInitialized := True;
  CalculateLoad(State, Format, Crtc);
  if State.Count > Vc4PlaneListWords then
  begin
    State.Refusal := 'the plane''s list is longer than its room';
    Result := Vc4ErrorInvalid;
  end;
end;

function AllocateLbm(var Hvs: TVc4Hvs; var State: TVc4PlaneState; const Format: TVc4Format): LongInt;
var
  Size: LongWord;
begin
  Result := 0;
  Size := LbmSize(State, Format);
  if Size = 0 then
    Exit;
  if State.LbmOffset = 0 then
  begin
    State.Refusal := 'the plane scales but its list has no LBM word';
    Exit(Vc4ErrorInvalid);
  end;
  if State.LbmNode = 0 then
  begin
    Result := InsertHvsArea(Hvs.LbmArea, Size, 1, State.LbmNode);
    if Result <> 0 then
    begin
      State.LbmNode := 0;
      State.Refusal := 'the HVS''s line buffer has no room for the plane';
      Exit;
    end;
    State.LbmStart := LongWord(HvsAreaStart(Hvs.LbmArea, State.LbmNode));
    State.LbmSize := Size;
  end;
  State.Words[State.LbmOffset] := State.LbmStart;
end;

function AllocateUpm(var Hvs: TVc4Hvs; var State: TVc4PlaneState): LongInt;
var
  Size: QWord;
  Handle: LongWord;
  Index: LongWord;
begin
  Result := 0;
  State.UpmBufferLines := ListUpmBufferSize2Lines;
  Size := UpmSize(State);
  if Size = 0 then
  begin
    State.Refusal := 'the plane has no prefetch size';
    Exit(Vc4ErrorInvalid);
  end;
  Handle := State.UpmHandle;
  if (Handle = 0) or (Hvs.Upm[Handle].Size <> Size) then
  begin
    if Handle <> 0 then
      if DropUpmReference(Hvs, Handle) then
      begin
        ReleaseUpmHandle(Hvs, Handle);
        State.UpmHandle := 0;
      end;
    Handle := 0;
    for Index := 1 to Vc4UpmHandles do
      if not Hvs.UpmUsed[Index] then
      begin
        Handle := Index;
        Break;
      end;
    if Handle = 0 then
    begin
      State.Refusal := 'the HVS has no free prefetch handle';
      Exit(Vc4ErrorNoSpace);
    end;
    Hvs.UpmUsed[Handle] := True;
    State.UpmHandle := Handle;
    Hvs.Upm[Handle].References := 1;
    Hvs.Upm[Handle].Size := Size;
    Result := InsertHvsArea(Hvs.UpmArea, Size, HvsUpmWordBytes, Hvs.Upm[Handle].Node);
    if Result <> 0 then
    begin
      Hvs.Upm[Handle].References := 0;
      Hvs.Upm[Handle].Node := 0;
      Hvs.UpmUsed[Handle] := False;
      State.UpmHandle := 0;
      State.Refusal := 'the HVS''s prefetch buffer has no room for the plane';
      Exit;
    end;
  end;
  State.Words[State.Pointer0Offset] := State.Words[State.Pointer0Offset] or
    SetField(HvsAreaStart(Hvs.UpmArea, Hvs.Upm[Handle].Node) div HvsUpmWordBytes, ListPointer0UpmBaseMask) or
    SetField(State.UpmHandle - 1, ListPointer0UpmHandleMask) or
    SetField(State.UpmBufferLines, ListPointer0UpmBufferSizeMask);
end;

procedure FreeUpm(var Hvs: TVc4Hvs; var State: TVc4PlaneState);
begin
  if State.UpmHandle = 0 then
    Exit;
  if DropUpmReference(Hvs, State.UpmHandle) then
    ReleaseUpmHandle(Hvs, State.UpmHandle);
  State.UpmHandle := 0;
end;

function CheckPlane(var Hvs: TVc4Hvs; var State: TVc4PlaneState; OldEnabled: Boolean;
  const Crtc: TVc4PlaneCrtc): LongInt;
var
  Format: TVc4Format;
begin
  Result := 0;
  State.Count := 0;
  State.Refusal := nil;
  if not State.Setting.Enabled then
  begin
    if OldEnabled then
      FreeUpm(Hvs, State);
    Exit;
  end;
  Result := BuildPlaneList(Hvs, State, Crtc, Format);
  if Result <> 0 then
    Exit;
  if (State.SourceWidth[0] = 0) or (State.SourceHeight[0] = 0) or (State.CrtcWidth = 0) or
    (State.CrtcHeight = 0) then
    Exit;
  Result := AllocateLbm(Hvs, State, Format);
  if Result <> 0 then
    Exit;
  Result := AllocateUpm(Hvs, State);
end;

{ --- The CRTC's list ---------------------------------------------------------- }

function AllocateCrtcList(var Hvs: TVc4Hvs; Words: LongWord; out Node: LongInt): LongInt;
begin
  Result := InsertHvsArea(Hvs.ListArea, Words, 0, Node);
end;

function FlushCrtcList(const HvsAccess, ListAccess: TRegisterAccess; SteppingD: Boolean; Channel: LongWord;
  ListStart: LongWord; const Planes: array of PVc4PlaneState; Install: Boolean): LongWord;
var
  Index: LongInt;
  Word: LongWord;
  Next: LongWord;
  BackgroundFill: Boolean;
  Control1: LongWord;
  Register: LongWord;
begin
  BackgroundFill := True;
  Next := ListStart;
  for Index := 0 to High(Planes) do
  begin
    if Next = ListStart then
      BackgroundFill := Planes[Index]^.NeedsBackgroundFill;
    if Planes[Index]^.Count > 0 then
      for Word := 0 to Planes[Index]^.Count - 1 do
      begin
        ListAccess.Write(ListAccess.Context, Next * 4, Planes[Index]^.Words[Word]);
        Inc(Next);
      end;
  end;
  ListAccess.Write(ListAccess.Context, Next * 4, ListEndWord);
  Inc(Next);
  Result := Next - ListStart;
  Register := HvsChannelRegister(SteppingD, Channel, HvsChannelControl1);
  Control1 := HvsAccess.Read(HvsAccess.Context, Register);
  if BackgroundFill then
    HvsAccess.Write(HvsAccess.Context, Register, Control1 or HvsControl1BackgroundEnable)
  else
    HvsAccess.Write(HvsAccess.Context, Register, Control1 and not HvsControl1BackgroundEnable);
  if Install then
    HvsAccess.Write(HvsAccess.Context, HvsChannelRegister(SteppingD, Channel, HvsListPointers(SteppingD)),
      SetField(ListStart, HvsListPointersHeadMask));
end;

end.
