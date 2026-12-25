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
  The Bochs display adapter (QEMU's standard VGA, secondary-vga and
  bochs-display, PCI 1234:1111): a native driver that sets its modes.

  Each such device is a display of its own. Its framebuffer is BAR 0
  (its size is the video memory); BAR 2 holds its registers: the EDID
  at the start, and from 0x500 the "DISPI" mode registers (resolution,
  depth, virtual size, offsets, enable), one 16-bit word each. The
  registers are reached through BAR 2 rather than the old I/O ports
  (0x1CE, 0x1CF) because bochs-display has no ports and two devices
  cannot share them.

  The device the firmware's framebuffer lies in is the console's display
  and keeps the mode the firmware set. Any other has no picture until a
  driver gives it one: it is set to the mode its EDID prefers (else
  1024x768). A mode is set with the display off: the depth (32 bits),
  the size, a virtual size of the same width (so the pitch is 4 bytes a
  pixel), no offsets, then on with the linear framebuffer (the memory is
  cleared). Reading the X and Y resolution with the "capabilities" bit
  set in the enable register gives the largest mode.

  Suspend to RAM: waking resets the devices (the standard VGA to text
  mode), and the firmware does not set the mode again, so the mode
  registers are read before suspending and written back after (the mode
  a program set is kept), with the memory kept; a VGA device's attribute
  controller is told to show the picture again; the console draws its
  screen again from its copy.

  Stopping (Linux's bochs_pci_remove: drm_dev_unplug, then
  drm_atomic_helper_shutdown, whose CRTC disable is bochs_hw_blank):
  the display layer has already held the display (Drivers.DisplayHolds),
  so nothing calls in; the picture is blanked through the VGA attribute
  controller, the mode registers left as they are. The removal unmaps
  the registers and frees the device's slot and power handler. Started
  again on a node whose display was the console's, the driver takes the
  console's display back in the mode the device has; any other display
  is taken back in the mode it had (the display layer sets it again).
}
unit Drivers.BochsDisplay;

{$mode objfpc}

interface

uses
  Boot.Information;

{ The driver of Bochs display devices (1234:1111: QEMU's -vga std and
  bochs-display). Started in the console step (Drivers.Displays), the
  device the firmware's framebuffer is in becomes the first display (the
  console's) in the firmware's mode; every other is a display of its
  own, set to a mode. }
procedure RegisterBochsDisplayDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.DeviceMapping,
  Io.Pci,
  Io.PowerManagement,
  Debug.Output,
  Debug.FramebufferConsole,
  Drivers.Edid,
  Drivers.GraphicsOptions,
  Drivers.DisplayDevice,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Drivers.FirmwareConsole;

const
  BochsVendor = $1234;
  BochsDevice = $1111;
  FramebufferBar = 0;
  RegisterBar = 2;
  RegisterBytes = $1000;
  { Where the registers are in BAR 2. }
  EdidOffset = $000;
  VgaPortsOffset = $400;
  DispiOffset = $500;
  { DISPI registers. }
  DispiXResolution = 1;
  DispiYResolution = 2;
  DispiDepth = 3;
  DispiEnable = 4;
  DispiBank = 5;
  DispiVirtualWidth = 6;
  DispiVirtualHeight = 7;
  DispiXOffset = 8;
  DispiYOffset = 9;
  FirstSavedRegister = DispiXResolution;
  LastSavedRegister = DispiYOffset;
  EnableDisplay = $01;
  EnableCapabilities = $02;
  EnableLinearFramebuffer = $40;
  { Keep the framebuffer's contents when enabling. }
  EnableKeepMemory = $80;
  Depth = 32;
  BytesPerPixel = 4;
  { The VGA registers in BAR 2 are the ports from 0x3C0. }
  InputStatusPort = $03DA;
  AttributePort = $03C0;
  { VGA_MIS_W and VGA_MIS_COLOR: the colour bit, so the status register
    is read at VGA_IS1_RC (0x3DA). }
  MiscellaneousOutputPort = $03C2;
  MiscellaneousColour = $01;
  FirstVgaPort = $03C0;
  AttributePaletteSource = $20;
  VgaClass = $03;
  VgaCompatibleSubclass = $00;
  FallbackWidth = 1024;
  FallbackHeight = 768;
  MaximumBochsDisplays = 8;

type
  PBochsDisplay = ^TBochsDisplay;
  TBochsDisplay = record
    Pci: PPciDevice;
    Registers: PByte;
    HasVgaRegisters: Boolean;
    Saved: array[FirstSavedRegister..LastSavedRegister] of Word;
    InUse: Boolean;
    { It shows the console (the firmware's framebuffer is in it). }
    IsConsole: Boolean;
  end;

var
  BochsDisplays: array[0..MaximumBochsDisplays - 1] of TBochsDisplay;

{ --- Registers ---------------------------------------------------------------- }

function ReadDispi(Display: PBochsDisplay; Register: Word): Word;
begin
  Result := PWord(Display^.Registers + DispiOffset + Register * 2)^;
end;

procedure WriteDispi(Display: PBochsDisplay; Register, Value: Word);
begin
  PWord(Display^.Registers + DispiOffset + Register * 2)^ := Value;
end;

function ReadVgaPort(Display: PBochsDisplay; Port: Word): Byte;
begin
  Result := PByte(Display^.Registers + VgaPortsOffset + (Port - FirstVgaPort))^;
end;

procedure WriteVgaPort(Display: PBochsDisplay; Port: Word; Value: Byte);
begin
  PByte(Display^.Registers + VgaPortsOffset + (Port - FirstVgaPort))^ := Value;
end;

{ The VGA attribute controller blanks the screen until its palette
  address source bit is set (reading the status register first selects
  its index register). }
procedure UnblankVga(Display: PBochsDisplay);
begin
  if not Display^.HasVgaRegisters then
    Exit;
  ReadVgaPort(Display, InputStatusPort);
  WriteVgaPort(Display, AttributePort, AttributePaletteSource);
end;

{ bochs_hw_blank(bochs, true): the attribute controller's palette
  address source bit cleared (index 0). }
procedure BlankVga(Display: PBochsDisplay);
begin
  if not Display^.HasVgaRegisters then
    Exit;
  WriteVgaPort(Display, MiscellaneousOutputPort, MiscellaneousColour);
  ReadVgaPort(Display, InputStatusPort);
  WriteVgaPort(Display, AttributePort, 0);
end;

procedure ReadLargestMode(Display: PBochsDisplay; out Width, Height: LongWord);
var
  Enable: Word;
begin
  { With the capabilities bit set the resolution registers read as the
    largest ones; the display stays on meanwhile. }
  Enable := ReadDispi(Display, DispiEnable);
  WriteDispi(Display, DispiEnable, Enable or EnableCapabilities);
  Width := ReadDispi(Display, DispiXResolution);
  Height := ReadDispi(Display, DispiYResolution);
  WriteDispi(Display, DispiEnable, Enable);
end;

function SetBochsMode(Adapter: PDisplayAdapter; Width, Height: LongWord; out Pitch: QWord): Boolean;
var
  Display: PBochsDisplay;
begin
  Display := PBochsDisplay(Adapter^.Context);
  Pitch := QWord(Width) * BytesPerPixel;
  WriteDispi(Display, DispiEnable, 0);
  WriteDispi(Display, DispiDepth, Depth);
  WriteDispi(Display, DispiXResolution, Word(Width));
  WriteDispi(Display, DispiYResolution, Word(Height));
  WriteDispi(Display, DispiBank, 0);
  WriteDispi(Display, DispiVirtualWidth, Word(Width));
  WriteDispi(Display, DispiVirtualHeight, Word(Height));
  WriteDispi(Display, DispiXOffset, 0);
  WriteDispi(Display, DispiYOffset, 0);
  WriteDispi(Display, DispiEnable, EnableDisplay or EnableLinearFramebuffer);
  UnblankVga(Display);
  Result := (ReadDispi(Display, DispiXResolution) = Width) and (ReadDispi(Display, DispiYResolution) = Height);
end;

{ --- Suspend to RAM ------------------------------------------------------------ }

procedure SaveMode(Context: Pointer);
var
  Display: PBochsDisplay;
  Register: Word;
begin
  Display := PBochsDisplay(Context);
  for Register := FirstSavedRegister to LastSavedRegister do
    Display^.Saved[Register] := ReadDispi(Display, Register);
end;

procedure RestoreMode(Context: Pointer);
var
  Display: PBochsDisplay;
  Register: Word;
begin
  Display := PBochsDisplay(Context);
  if (Display^.Saved[DispiEnable] and EnableDisplay) = 0 then
    Exit;
  WriteDispi(Display, DispiEnable, 0);
  for Register := FirstSavedRegister to LastSavedRegister do
    if Register <> DispiEnable then
      WriteDispi(Display, Register, Display^.Saved[Register]);
  WriteDispi(Display, DispiEnable, Display^.Saved[DispiEnable] or EnableKeepMemory);
  UnblankVga(Display);
  if Display^.IsConsole then
  begin
    DebugBeginMessage;
    ConsoleRedraw;
    DebugEndMessage;
  end;
end;

{ --- Finding and registering ---------------------------------------------------- }

function IsTaken(Device: PPciDevice): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumBochsDisplays - 1 do
    if BochsDisplays[Index].InUse and (BochsDisplays[Index].Pci = Device) then
      Exit(True);
  Result := False;
end;

function FreeSlot: PBochsDisplay;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumBochsDisplays - 1 do
    if not BochsDisplays[Index].InUse then
      Exit(@BochsDisplays[Index]);
  Result := nil;
end;

{ Sets up the record for Device and fills what the adapter has from the
  device; nil if its BARs are not usable. }
function TakeDevice(Device: PPciDevice; out Adapter: TDisplayAdapter): PBochsDisplay;
var
  Framebuffer: TPciBar;
  Registers: TPciBar;
  Index: LongInt;
  Size: TEdidSize;
  Slot: PBochsDisplay;
begin
  Result := nil;
  ZeroMemory(@Adapter, SizeOf(Adapter));
  Slot := FreeSlot;
  if (Slot = nil) or not PciReadBar(Device, FramebufferBar, Framebuffer) or
     Framebuffer.IsIoPort or (Framebuffer.PhysicalAddress = 0) or not PciReadBar(Device, RegisterBar, Registers) or
     Registers.IsIoPort or (Registers.PhysicalAddress = 0) or (Registers.SizeInBytes < RegisterBytes) then
    Exit;
  PciEnableDevice(Device, False);
  Result := Slot;
  ZeroMemory(Result, SizeOf(Result^));
  Result^.Registers := PByte(MapDeviceMemory(Registers.PhysicalAddress, RegisterBytes));
  if Result^.Registers = nil then
    Exit(nil);
  Result^.Pci := Device;
  Result^.HasVgaRegisters := (Device^.ClassCode = VgaClass) and (Device^.Subclass = VgaCompatibleSubclass);
  Result^.InUse := True;
  Adapter.FramebufferPhysical := Framebuffer.PhysicalAddress;
  Adapter.FramebufferBytes := Framebuffer.SizeInBytes;
  Adapter.PixelFormat := DisplayFormatBlueGreenRed;
  Adapter.SetMode := @SetBochsMode;
  Adapter.Context := Result;
  Adapter.DriverName := GraphicsDriverBochs;
  ReadLargestMode(Result, Adapter.MaximumWidth, Adapter.MaximumHeight);
  { A byte at a time, as device registers are read. }
  for Index := 0 to EdidBlockSize - 1 do
    Adapter.Edid[Index] := PByte(Result^.Registers + EdidOffset + Index)^;
  Adapter.HasEdid := ParseEdid(@Adapter.Edid[0], Size);
  RegisterPowerHandler('Bochs display', PowerStageDevices, @SaveMode, @RestoreMode, Result);
end;

procedure ReleaseDevice(Display: PBochsDisplay);
begin
  UnregisterPowerHandlersWith(Display);
  if Display^.Registers <> nil then
    UnmapDeviceMemory(Display^.Registers, RegisterBytes);
  ZeroMemory(Display, SizeOf(Display^));
end;

function HoldsFramebuffer(Device: PPciDevice; Physical: QWord): Boolean;
var
  Bar: TPciBar;
begin
  Result := PciReadBar(Device, FramebufferBar, Bar) and not Bar.IsIoPort and (Physical >= Bar.PhysicalAddress) and
    (Physical < Bar.PhysicalAddress + Bar.SizeInBytes);
end;

{ Again is a start after a stop: the console's display is held and the
  device has the mode it had then (a program may have set one), blanked. }
function TakeConsole(Node: PDeviceNode; Device: PPciDevice; const Framebuffer: TFramebufferInformation;
  Again: Boolean): Boolean;
var
  Adapter: TDisplayAdapter;
  Display: PBochsDisplay;
begin
  Result := False;
  Display := TakeDevice(Device, Adapter);
  if Display = nil then
    Exit;
  Display^.IsConsole := True;
  { The firmware's mode, where it put it. }
  Adapter.FramebufferBytes := Adapter.FramebufferBytes - (Framebuffer.PhysicalBase - Adapter.FramebufferPhysical);
  Adapter.FramebufferPhysical := Framebuffer.PhysicalBase;
  Adapter.Width := Framebuffer.Width;
  Adapter.Height := Framebuffer.Height;
  Adapter.Pitch := QWord(Framebuffer.PixelsPerScanLine) * BytesPerPixel;
  if Again then
  begin
    { The mode the device has now (the display layer sets the held one
      again if it differs), shown again. }
    Adapter.Width := ReadDispi(Display, DispiXResolution);
    Adapter.Height := ReadDispi(Display, DispiYResolution);
    Adapter.Pitch := QWord(ReadDispi(Display, DispiVirtualWidth)) * BytesPerPixel;
    UnblankVga(Display);
  end;
  if Framebuffer.PixelFormat = PixelFormatRedGreenBlue then
    Adapter.PixelFormat := DisplayFormatRedGreenBlue;
  if not Adapter.HasEdid and (Framebuffer.HasEdid <> 0) then
  begin
    CopyMemory(@Adapter.Edid[0], @Framebuffer.Edid[0], EdidBlockSize);
    Adapter.HasEdid := True;
  end;
  Result := RegisterDisplay(Adapter);
  if Result then
    Node^.DriverContext := Display
  else
    ReleaseDevice(Display);
end;

{ The mode a display without a picture starts in: what its EDID prefers. }
procedure ChooseFirstMode(const Adapter: TDisplayAdapter; out Width, Height: LongWord);
var
  Size: TEdidSize;
begin
  Width := FallbackWidth;
  Height := FallbackHeight;
  if Adapter.HasEdid and ParseEdid(@Adapter.Edid[0], Size) and (Size.PreferredWidth > 0) and
     (Size.PreferredHeight > 0) and (QWord(Size.PreferredWidth) * Size.PreferredHeight * BytesPerPixel <=
     Adapter.FramebufferBytes) and (Size.PreferredWidth <= Adapter.MaximumWidth) and
     (Size.PreferredHeight <= Adapter.MaximumHeight) then
  begin
    Width := Size.PreferredWidth;
    Height := Size.PreferredHeight;
  end;
end;

function TakeOtherDisplay(Node: PDeviceNode; Device: PPciDevice): Boolean;
var
  Adapter: TDisplayAdapter;
  Display: PBochsDisplay;
  Width: LongWord;
  Height: LongWord;
  Pitch: QWord;
begin
  Result := False;
  Display := TakeDevice(Device, Adapter);
  if Display = nil then
    Exit;
  ChooseFirstMode(Adapter, Width, Height);
  if not SetBochsMode(@Adapter, Width, Height, Pitch) then
  begin
    ReleaseDevice(Display);
    Exit;
  end;
  Adapter.Width := Width;
  Adapter.Height := Height;
  Adapter.Pitch := Pitch;
  if not RegisterDisplay(Adapter) then
  begin
    ReleaseDevice(Display);
    Exit;
  end;
  Node^.DriverContext := Display;
  Result := True;
end;

var
  BochsMatches: array[0..1] of TDeviceMatch;
  BochsDescription: TDriverDescription;

function StartBochsDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPciDevice;
  Framebuffer: TFramebufferInformation;
  Again: Boolean;
begin
  Device := PciOfNode(Node);
  if IsTaken(Device) then
    Exit(DeviceStartFailed);
  if not GraphicsDriverMayStart(GraphicsDriverBochs, Device) then
  begin
    SetNodeReason(Node, 'left alone by the graphics options');
    Exit(DeviceStartDeclined);
  end;
  Framebuffer := FirmwareFramebuffer;
  Again := ConsoleDisplayAwaitsDriver;
  { In the console step, or later when its module loads and the console
    is still the firmware's framebuffer, or started again. }
  if (ConsoleTakeoverIsOpen or Again or FirmwareDisplayIsUntaken) and (Framebuffer.PhysicalBase <> 0) and
     (Framebuffer.Width <> 0) and
     HoldsFramebuffer(Device, Framebuffer.PhysicalBase) then
  begin
    if not TakeConsole(Node, Device, Framebuffer, Again) then
      Exit(DeviceStartFailed);
    if not Again then
      MarkConsoleTaken;
    Exit(DeviceStartOk);
  end;
  if TakeOtherDisplay(Node, Device) then
    Exit(DeviceStartOk);
  SetNodeReason(Node, 'unusable BARs, or no mode could be set');
  Result := DeviceStartFailed;
end;

{ bochs_pci_remove's drm_atomic_helper_shutdown: the CRTC disabled,
  which blanks the picture (the display layer held the display first,
  so no call is in the driver). }
function StopBochsDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Display: PBochsDisplay;
begin
  Display := PBochsDisplay(Node^.DriverContext);
  if Display <> nil then
    BlankVga(Display);
  Result := True;
end;

procedure RemoveBochsDevice(Node: PDeviceNode);
var
  Display: PBochsDisplay;
begin
  Display := PBochsDisplay(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Display <> nil then
    ReleaseDevice(Display);
end;

procedure RegisterBochsDisplayDriver;
begin
  BochsMatches[0] := PciDeviceMatch(BochsVendor, BochsDevice, nil);
  BochsMatches[1] := EndOfMatches;
  RegisterPciDriver(BochsDescription, 'bochs', @BochsMatches[0], DeviceServiceDisplays, @StartBochsDevice);
  BochsDescription.StopDevice := @StopBochsDevice;
  BochsDescription.RemoveDevice := @RemoveBochsDevice;
  BochsDescription.Flags := DriverFlagFirmwareConsole;
end;

end.
