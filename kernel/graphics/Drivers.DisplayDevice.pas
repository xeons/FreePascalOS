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
  The display devices (/dev/display, /dev/display1, ...): the screens
  for a graphical program.

  A display driver describes each screen it has (TDisplayAdapter: the
  framebuffer, the mode it has, its EDID, what modes it can make and how
  to set one) and RegisterDisplay makes a device of it. The first one
  registered is /dev/display, the one the firmware showed the boot on
  and the text console draws on; the others are numbered from 1.

  Opening a device gives the screen to one program at a time. The
  console's is taken from the console, which goes on drawing into its
  copy of the screen only; closing it, as when the program ends however
  it ends, gives the screen back and the console draws itself again.

  Control requests tell the size, the pitch, the pixel format, the
  physical size, the DPI and the scale, list the modes and set one; the
  framebuffer is mapped into the program (CallMapHandle, offset 0) with
  writes combined.

  Modes: the list is the EDID's timings, the common sizes and the mode
  the display has, as far as the adapter can make them
  (Drivers.DisplayModes). A program may set any of them; closing the
  device gives back the mode the display had when it was opened. So the
  console, which draws at the boot mode's size, always finds the boot
  mode again (a kernel panic taking the screen back sets it too).

  The DPI follows the mode: the display's physical width (from its EDID)
  against the mode's width in pixels; else 96. The kernel option dpi=N
  gives the first display's DPI at its boot mode instead (other modes
  have it in proportion to their width). The scale is the DPI against
  96, to the nearest quarter, at least 100%.

  A driver may do more (DisplayCapability*): a display whose framebuffer
  is memory the device copies from (virtio-gpu) shows what was drawn only
  when the program names the rectangle (ControlDisplayFlush, passed to
  the adapter's Flush); one with a cursor of its own keeps a cursor image
  page the program maps (at DisplayCursorImageOffset) and is told the
  cursor's image, place and visibility (the adapter's UpdateCursor).
  Closing the display hides the cursor.

  A display outlives its driver (Drivers.DisplayHolds): while the driver
  stops it is held, what its opener mapped shows a page nobody sees,
  and the same node's next driver takes it back as it registers its
  display - same device, same opener, the mode set again. The opener
  finds out from ControlDisplayGetCapabilities, which answers
  ErrorNoDevice from the driver's stop until it maps the framebuffer
  again; mapping it fails until there is a driver.
}
unit Drivers.DisplayDevice;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Boot.Information;

type
  PDisplayAdapter = ^TDisplayAdapter;
  { Sets the adapter to Width x Height at 4 bytes a pixel; True if it
    took it, with Pitch the bytes from one line to the next. }
  TSetDisplayModeRoutine = function(Adapter: PDisplayAdapter; Width, Height: LongWord; out Pitch: QWord): Boolean;
  { Shows the rectangle (inside the mode) drawn in the framebuffer. }
  TFlushDisplayRoutine = function(Adapter: PDisplayAdapter; X, Y, Width, Height: LongWord): Boolean;

  { The device's cursor, as the program last set it. }
  TDisplayCursor = record
    { The hotspot's place, in pixels of the mode. }
    X: LongInt;
    Y: LongInt;
    HotspotX: LongWord;
    HotspotY: LongWord;
    Visible: Boolean;
  end;
  { Tells the device the cursor changed: its image (in the cursor image
    page) when ImageChanged, else its place or visibility. }
  TUpdateCursorRoutine = function(Adapter: PDisplayAdapter; const Cursor: TDisplayCursor;
    ImageChanged: Boolean): Boolean;

  TDisplayAdapter = record
    FramebufferPhysical: QWord;
    { The framebuffer memory there is (what limits the modes). }
    FramebufferBytes: QWord;
    { DisplayFormat*. }
    PixelFormat: LongWord;
    { The mode it has now. }
    Width: LongWord;
    Height: LongWord;
    Pitch: QWord;
    HasEdid: Boolean;
    Edid: array[0..EdidBlockSize - 1] of Byte;
    { The largest mode it can make. }
    MaximumWidth: LongWord;
    MaximumHeight: LongWord;
    { nil if the mode cannot be changed (only the one it has is listed). }
    SetMode: TSetDisplayModeRoutine;
    { DisplayCapability*. }
    Capabilities: LongWord;
    { With DisplayCapabilityNeedsFlush. }
    Flush: TFlushDisplayRoutine;
    { With DisplayCapabilityHardwareCursor: DisplayCursorImageBytes of
      memory, physically contiguous, and the routine. }
    CursorImagePhysical: QWord;
    UpdateCursor: TUpdateCursorRoutine;
    { A KMS device's output shown as this display (Graphics.DisplayEmulation):
      the card's minor and the connector's id (0: not one). }
    GraphicsMinor: LongInt;
    GraphicsConnectorId: LongWord;
    { The driver's own. }
    Context: Pointer;
    { Who drives it, for the log and the hardware report: "firmware",
      "bochs", "virtio-gpu", ... (nil: "firmware"). }
    DriverName: PChar;
  end;

{ Makes a display device of Adapter (copied). The first one registered
  is the console's. False if it could not be made. }
function RegisterDisplay(const Adapter: TDisplayAdapter): Boolean;
{ How many displays there are. }
function DisplayCount: LongInt;
{ The console's display (/dev/display) is held for the node now
  starting (the current ledger owner): its driver started again takes
  the console back rather than a display of its own. }
function ConsoleDisplayAwaitsDriver: Boolean;
{ The console's display is still the firmware's framebuffer, with no
  driver: a driver of the device holding it takes it over when it
  registers a display on the same memory (a module loaded after the
  console step). }
function FirmwareDisplayIsUntaken: Boolean;
{ What display Number (0: /dev/display) is like, for the hardware
  report; False if there is none. }
function DescribeDisplay(Number: LongInt; out Description: TAbiDisplayDescription): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.Layout,
  Io.Manager,
  Kernel.LedgerOwners,
  Io.ResourceLedger,
  Debug.Output,
  Debug.FramebufferConsole,
  Drivers.DisplayRecords,
  Drivers.DisplaySettings,
  Drivers.DisplayHolds;

const
  OwnerOnly = $180; { rw------- }

var
  DisplayDriver: PDriverObject;

function DisplayCount: LongInt;
begin
  Result := RegisteredDisplayCount;
end;

function ConsoleDisplayAwaitsDriver: Boolean;
begin
  Result := (RegisteredDisplayCount > 0) and DisplayIsDetached(Displays[0]) and
    (CurrentLedgerOwner <> LedgerOwnerKernel) and (Displays[0]^.OwnerNode = CurrentLedgerOwner);
end;

function FirmwareDisplayIsUntaken: Boolean;
begin
  Result := (RegisteredDisplayCount > 0) and not DisplayIsDetached(Displays[0]) and
    (Displays[0]^.Adapter.DriverName <> nil) and TextIsEqual(Displays[0]^.Adapter.DriverName, 'firmware');
end;

function FirmwareDisplayIsTakenBy(const Adapter: TDisplayAdapter): Boolean;
begin
  Result := (CurrentLedgerOwner <> LedgerOwnerKernel) and FirmwareDisplayIsUntaken and
    (Adapter.FramebufferPhysical = Displays[0]^.Adapter.FramebufferPhysical);
end;

function DisplayOfDevice(Device: PDeviceObject): PDisplay;
begin
  Result := PDisplay(Device^.Extension);
end;


{ The console takes the screen back (a program closed it, or a panic):
  it draws at the boot mode. }
procedure RestoreConsoleMode;
begin
  if (RegisteredDisplayCount > 0) and Displays[0]^.IsOpen then
    GiveBackOpenedMode(Displays[0]);
end;

{ --- Flushing and the cursor ------------------------------------------------ }

{ What a call needing the driver answers while there is none: nothing
  to do while it is held (the cursor kept for the next driver), no
  device once it is gone. }
function DetachedAnswer(Display: PDisplay): LongInt;
begin
  if Display^.State = DisplayHeld then
    Result := ErrorNone
  else
    Result := ErrorNoDevice;
end;

function UnpackWord(Value: QWord; Shift: LongWord): LongWord;
begin
  Result := LongWord((Value shr Shift) and $FFFF);
end;

{ The rectangle in the argument, cut to the mode. }
function FlushRectangle(Display: PDisplay; Argument: QWord): LongInt;
var
  Flushed: Boolean;
  X: LongWord;
  Y: LongWord;
  Width: LongWord;
  Height: LongWord;
begin
  if (Display^.Adapter.Capabilities and DisplayCapabilityNeedsFlush) = 0 then
    Exit(ErrorNone);
  X := UnpackWord(Argument, 0);
  Y := UnpackWord(Argument, 16);
  Width := UnpackWord(Argument, 32);
  Height := UnpackWord(Argument, 48);
  if (X >= Display^.Adapter.Width) or (Y >= Display^.Adapter.Height) or (Width = 0) or (Height = 0) then
    Exit(ErrorNone);
  if Width > Display^.Adapter.Width - X then
    Width := Display^.Adapter.Width - X;
  if Height > Display^.Adapter.Height - Y then
    Height := Display^.Adapter.Height - Y;
  { Without a driver there is nothing to show it on: held, the next
    driver is shown the whole screen when it comes; failing, it fails. }
  if not EnterDisplayDriver(Display) then
    Exit(DetachedAnswer(Display));
  Flushed := Display^.Adapter.Flush(@Display^.Adapter, X, Y, Width, Height);
  LeaveDisplayDriver(Display);
  if not Flushed then
    Exit(ErrorIo);
  Result := ErrorNone;
end;

function HasHardwareCursor(Display: PDisplay): Boolean;
begin
  Result := (Display^.Adapter.Capabilities and DisplayCapabilityHardwareCursor) <> 0;
end;

function TellCursor(Display: PDisplay; ImageChanged: Boolean): LongInt;
var
  Told: Boolean;
begin
  if not EnterDisplayDriver(Display) then
    Exit(DetachedAnswer(Display));
  Told := Display^.Adapter.UpdateCursor(@Display^.Adapter, Display^.Cursor, ImageChanged);
  LeaveDisplayDriver(Display);
  if not Told then
    Exit(ErrorIo);
  Result := ErrorNone;
end;

function SetCursorImage(Display: PDisplay; Argument: QWord): LongInt;
begin
  if not HasHardwareCursor(Display) then
    Exit(ErrorUnsupported);
  if (UnpackWord(Argument, 0) >= DisplayCursorSize) or (UnpackWord(Argument, 16) >= DisplayCursorSize) then
    Exit(ErrorInvalidArgument);
  Display^.Cursor.HotspotX := UnpackWord(Argument, 0);
  Display^.Cursor.HotspotY := UnpackWord(Argument, 16);
  Result := TellCursor(Display, True);
end;

function MoveCursor(Display: PDisplay; Argument: QWord): LongInt;
begin
  if not HasHardwareCursor(Display) then
    Exit(ErrorUnsupported);
  Display^.Cursor.X := LongInt(LongWord(Argument and $FFFFFFFF));
  Display^.Cursor.Y := LongInt(LongWord(Argument shr 32));
  Inc(Display^.CursorMoves);
  Result := ErrorNone;
  if Display^.Cursor.Visible then
    Result := TellCursor(Display, False);
end;

function ShowCursor(Display: PDisplay; Visible: Boolean): LongInt;
begin
  if not HasHardwareCursor(Display) then
    Exit(ErrorUnsupported);
  if Display^.Cursor.Visible = Visible then
    Exit(ErrorNone);
  Display^.Cursor.Visible := Visible;
  Result := TellCursor(Display, False);
end;

procedure HideCursor(Display: PDisplay);
begin
  if HasHardwareCursor(Display) then
    ShowCursor(Display, False);
end;

function ClampToWord(Value: LongInt): QWord;
begin
  if Value < 0 then
    Exit(0);
  if Value > $FFFF then
    Exit($FFFF);
  Result := QWord(Value);
end;

function CursorState(Display: PDisplay): Int64;
var
  State: QWord;
begin
  State := ClampToWord(Display^.Cursor.X) or (ClampToWord(Display^.Cursor.Y) shl 16);
  if Display^.Cursor.Visible then
    State := State or (QWord(1) shl 32);
  State := State or ((Display^.CursorMoves and $3FFFFFFF) shl 33);
  Result := Int64(State);
end;

{ --- The device ------------------------------------------------------------- }

function OpenDisplay(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Display: PDisplay;
begin
  Display := DisplayOfDevice(Device);
  Display^.OpenedWidth := Display^.Adapter.Width;
  Display^.OpenedHeight := Display^.Adapter.Height;
  Display^.IsOpen := True;
  Display^.CursorMoves := 0;
  if Display^.Number = 0 then
  begin
    { Between messages, so no line is half drawn over the program's screen. }
    DebugBeginMessage;
    SuspendConsoleDrawing;
    DebugEndMessage;
  end;
  Result := ErrorNone;
end;

function CloseDisplay(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Display: PDisplay;
begin
  Display := DisplayOfDevice(Device);
  HideCursor(Display);
  { The mode the next driver sets is the one it had before it was opened. }
  Display^.HeldWidth := Display^.OpenedWidth;
  Display^.HeldHeight := Display^.OpenedHeight;
  Display^.MappingLost := False;
  if Display^.Number = 0 then
  begin
    { Resuming sets the boot mode again (RestoreConsoleMode). }
    DebugBeginMessage;
    ResumeConsoleDrawing;
    DebugEndMessage;
  end
  else
    GiveBackOpenedMode(Display);
  Display^.IsOpen := False;
  Result := ErrorNone;
end;

function PackPair(Low, High: LongWord): Int64;
begin
  Result := Int64(QWord(Low) or (QWord(High) shl 32));
end;

function ControlDisplay(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Display: PDisplay;
  Index: QWord;
begin
  Display := DisplayOfDevice(Device);
  Result := ErrorNone;
  case Request.ControlCode of
    ControlDisplayGetSize:
      Request.Information := PackPair(Display^.Adapter.Width, Display^.Adapter.Height);
    ControlDisplayGetPitch:
      Request.Information := Int64(Display^.Adapter.Pitch);
    ControlDisplayGetFormat:
      Request.Information := Display^.Adapter.PixelFormat;
    ControlDisplayGetDpi:
      Request.Information := Display^.Dpi;
    ControlDisplayGetScale:
      Request.Information := Display^.ScalePercent;
    ControlDisplayGetPhysicalSize:
      Request.Information := PackPair(Display^.WidthMillimetres, Display^.HeightMillimetres);
    ControlDisplayGetModeCount:
      Request.Information := Display^.Modes.Count;
    ControlDisplayGetMode:
      begin
        Index := Request.ControlArgument;
        if Index >= QWord(Display^.Modes.Count) then
          Exit(ErrorInvalidArgument);
        Request.Information := PackPair(Display^.Modes.Modes[Index].Width, Display^.Modes.Modes[Index].Height);
      end;
    ControlDisplaySetMode:
      Result := SetMode(Display, LongWord(Request.ControlArgument and $FFFFFFFF),
        LongWord(Request.ControlArgument shr 32));
    ControlDisplayGetCapabilities:
      { How the opener learns its display's driver went (see above). }
      if DisplayIsDetached(Display) or Display^.MappingLost then
        Result := ErrorNoDevice
      else
        Request.Information := Display^.Adapter.Capabilities;
    ControlDisplayFlush:
      Result := FlushRectangle(Display, Request.ControlArgument);
    ControlDisplaySetCursorImage:
      Result := SetCursorImage(Display, Request.ControlArgument);
    ControlDisplayMoveCursor:
      Result := MoveCursor(Display, Request.ControlArgument);
    ControlDisplayShowCursor:
      Result := ShowCursor(Display, Request.ControlArgument <> 0);
    ControlDisplayGetCursorState:
      Request.Information := CursorState(Display);
    ControlDisplayGetGraphicsOutput:
      if DisplayIsDetached(Display) then
        Result := ErrorNoDevice
      else if Display^.Adapter.GraphicsConnectorId = 0 then
        Result := ErrorUnsupported
      else
        Request.Information := PackPair(LongWord(Display^.Adapter.GraphicsMinor),
          Display^.Adapter.GraphicsConnectorId);
  else
    Result := ErrorUnsupported;
  end;
end;

function MapDisplay(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Display: PDisplay;
  Size: QWord;
  Offset: QWord;
begin
  Display := DisplayOfDevice(Device);
  { Memory of a driver that went would be no one's (or the next one's). }
  if DisplayIsDetached(Display) then
    Exit(ErrorNoDevice);
  if Request.Offset >= DisplayCursorImageOffset then
  begin
    { The cursor's image page. }
    Offset := Request.Offset - DisplayCursorImageOffset;
    Size := RoundUpToPage(DisplayCursorImageBytes);
    if not HasHardwareCursor(Display) or (Offset >= Size) or (Request.Length > Size - Offset) then
      Exit(ErrorInvalidArgument);
    Request.MapPhysical := Display^.Adapter.CursorImagePhysical + Offset;
    Request.MapWriteCombining := False;
    Exit(ErrorNone);
  end;
  Size := RoundUpToPage(Display^.Adapter.Pitch * Display^.Adapter.Height);
  if (Request.Offset >= Size) or (Request.Length > Size - Request.Offset) then
    Exit(ErrorInvalidArgument);
  Request.MapPhysical := Display^.Adapter.FramebufferPhysical + Request.Offset;
  { Video memory has its writes combined; ordinary memory is cached. }
  Request.MapWriteCombining := (Display^.Adapter.Capabilities and DisplayCapabilityMemoryFramebuffer) = 0;
  if Request.Offset = 0 then
    Display^.MappingLost := False;
  Result := ErrorNone;
end;

{ --- Registering ------------------------------------------------------------ }

procedure CreateDisplayDriver;
var
  Dispatch: TDispatchTable;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenDisplay;
  Dispatch[IoFunctionClose] := @CloseDisplay;
  Dispatch[IoFunctionControl] := @ControlDisplay;
  Dispatch[IoFunctionMap] := @MapDisplay;
  DisplayDriver := CreateDriver('display', Dispatch);
end;

function DriverNameOf(const Adapter: TDisplayAdapter): PChar;
begin
  Result := Adapter.DriverName;
  if Result = nil then
    Result := 'firmware';
end;

function DescribeDisplay(Number: LongInt; out Description: TAbiDisplayDescription): Boolean;
var
  Display: PDisplay;
begin
  ZeroMemory(@Description, SizeOf(Description));
  Result := (Number >= 0) and (Number < RegisteredDisplayCount);
  if not Result then
    Exit;
  Display := Displays[Number];
  CopyText(@Description.DriverName[0], DriverNameOf(Display^.Adapter), DisplayDriverNameCapacity);
  Description.FramebufferPhysical := Display^.Adapter.FramebufferPhysical;
  Description.FramebufferBytes := Display^.Adapter.FramebufferBytes;
  Description.Width := Display^.Adapter.Width;
  Description.Height := Display^.Adapter.Height;
  Description.Pitch := Display^.Adapter.Pitch;
  Description.PixelFormat := Display^.Adapter.PixelFormat;
  Description.Capabilities := Display^.Adapter.Capabilities;
  Description.MaximumWidth := Display^.Adapter.MaximumWidth;
  Description.MaximumHeight := Display^.Adapter.MaximumHeight;
  Description.WidthMillimetres := Display^.WidthMillimetres;
  Description.HeightMillimetres := Display^.HeightMillimetres;
  Description.Dpi := Display^.Dpi;
  if Display^.Adapter.HasEdid then
  begin
    Description.HasEdid := 1;
    CopyMemory(@Description.Edid[0], @Display^.Adapter.Edid[0], HardwareEdidBytes);
  end;
end;

procedure LogDisplay(Display: PDisplay; Name: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('display');
  DebugWrite(Name);
  DebugWrite(' ');
  DebugWriteDecimal(Display^.Adapter.Width);
  DebugWrite('x');
  DebugWriteDecimal(Display^.Adapter.Height);
  if Display^.WidthMillimetres > 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Display^.WidthMillimetres);
    DebugWrite('x');
    DebugWriteDecimal(Display^.HeightMillimetres);
    DebugWrite(' mm');
  end;
  DebugWrite(', ');
  DebugWriteDecimal(Display^.Dpi);
  DebugWrite(' DPI, scale ');
  DebugWriteDecimal(Display^.ScalePercent);
  DebugWrite('%, ');
  DebugWriteDecimal(Display^.Modes.Count);
  DebugWrite(' modes, driver ');
  DebugWriteLine(DriverNameOf(Display^.Adapter));
  DebugEndMessage;
end;

function RegisterDisplay(const Adapter: TDisplayAdapter): Boolean;
var
  Device: PDeviceObject;
  Display: PDisplay;
  Name: array[0..15] of Char;
begin
  Result := False;
  if (Adapter.FramebufferPhysical = 0) or (Adapter.Width = 0) or
     ((Adapter.FramebufferPhysical and PageOffsetMask) <> 0) then
    Exit;
  { A driver started again on the node of a held display: it takes that
    one back. }
  Display := DetachedDisplayOfCurrentOwner;
  if Display <> nil then
  begin
    ReattachDisplay(Display, Adapter);
    Exit(True);
  end;
  { A driver whose display is the firmware's framebuffer, started after
    the console step (its module loaded later): it takes the firmware's
    display over rather than making a second one on the same memory, as
    Linux's aperture helpers remove the firmware's framebuffer device
    for the driver of the device that holds it. }
  if FirmwareDisplayIsTakenBy(Adapter) then
  begin
    ReattachDisplay(Displays[0], Adapter, ': taken over from the firmware by its driver');
    Exit(True);
  end;
  if RegisteredDisplayCount = MaximumDisplays then
    Exit;
  if DisplayDriver = nil then
    CreateDisplayDriver;
  DisplayDeviceName(RegisteredDisplayCount, Name);
  Device := CreateDevice(DisplayDriver, @Name[0], DeviceKindCharacter, OwnerOnly, SizeOf(TDisplay));
  if Device = nil then
    Exit;
  { The device is the display layer's for good; the node's ledger has
    the display while its driver drives it. }
  LedgerHandOver(DeviceLedgerDeviceFile, PtrUInt(Device), LedgerOwnerKernel);
  Device^.IsExclusive := True;
  Display := DisplayOfDevice(Device);
  Display^.Number := RegisteredDisplayCount;
  Display^.Adapter := Adapter;
  Display^.OwnerNode := CurrentLedgerOwner;
  NoteDisplayDriverModule(Display);
  Display^.State := DisplayAttached;
  ReadDpiOption(Display);
  ChoosePhysicalSize(Display);
  ChooseDpi(Display);
  ListModes(Display);
  LedgerTake(DeviceLedgerDisplay, PtrUInt(Display), 0, @Name[0]);
  Displays[RegisteredDisplayCount] := Display;
  Inc(RegisteredDisplayCount);
  if Display^.Number = 0 then
    SetConsoleModeRestorer(@RestoreConsoleMode);
  LogDisplay(Display, @Name[0]);
  Result := True;
end;

end.
