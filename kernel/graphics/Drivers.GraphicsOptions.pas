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
  Which native graphics drivers may start: the kernel options for trying
  new display drivers on real machines without being locked out of the
  screen.

    gpu=safe                  no native graphics driver at all: the
                              screen is the framebuffer the firmware's
                              graphics output left (the "safe graphics"
                              boot menu choice)
    gpu.disable=NAME[,NAME]   these drivers do not start
    gpu.only=NAME[,NAME]      only these drivers start

  The names are the drivers' (GraphicsDriver*): "bochs" (QEMU's standard
  VGA and bochs-display), "virtio-gpu", "vc4" (the Raspberry Pi 5's
  display), and those to come, "amdgpu" and
  "intel". gpu=safe wins over the others, gpu.disable over gpu.only.

  A native driver asks GraphicsDriverMayStart once it has found a device
  it would drive, before it touches the device: False means it leaves
  the device alone (as it was, with the firmware's picture if it had
  one), and the log says why. A driver about to do something that may
  hang the machine (loading firmware into the card, the first mode set)
  can first call FlushBootLogFile (Io.BootLogFile), so the log on the
  disk has everything up to that point.
}
unit Drivers.GraphicsOptions;

{$mode objfpc}

interface

uses
  Io.Pci;

const
  GraphicsDriverBochs = 'bochs';
  GraphicsDriverVirtioGpu = 'virtio-gpu';
  GraphicsDriverAmd = 'amdgpu';
  GraphicsDriverIntel = 'intel';
  GraphicsDriverVc4 = 'vc4';

{ Whether driver DriverName may take Device (nil: a device of no bus);
  logs the refusal. }
function GraphicsDriverMayStart(DriverName: PChar; Device: PPciDevice): Boolean;

{ Whether gpu=safe was given: the firmware's framebuffer only. }
function SafeGraphicsIsSet: Boolean;

{ One line saying which options are in effect, if any. }
procedure WriteGraphicsOptionsSummary;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Options,
  Debug.Output;

const
  OptionGraphics = 'gpu';
  OptionDisable = 'gpu.disable';
  OptionOnly = 'gpu.only';
  SafeValue = 'safe';
  ListCapacity = 128;

  { Devices a refusal was logged for, so that a driver asking again
    about the same device (as the console's first, then with the
    others) is not logged twice. }
  RememberedRefusals = 16;

type
  TOptionList = array[0..ListCapacity - 1] of Char;

var
  RefusedDevices: array[0..RememberedRefusals - 1] of PPciDevice;
  RefusedDeviceCount: LongInt;

{ Whether Device's refusal is logged already; remembers it if not. }
function RefusalWasLogged(Device: PPciDevice): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if Device = nil then
    Exit;
  for Index := 0 to RefusedDeviceCount - 1 do
    if RefusedDevices[Index] = Device then
      Exit(True);
  if RefusedDeviceCount < RememberedRefusals then
  begin
    RefusedDevices[RefusedDeviceCount] := Device;
    Inc(RefusedDeviceCount);
  end;
end;

function SafeGraphicsIsSet: Boolean;
var
  Value: array[0..15] of Char;
begin
  Result := GetKernelOptionValue(OptionGraphics, @Value[0], SizeOf(Value)) and TextIsEqual(@Value[0], SafeValue);
end;

{ Whether the comma separated List names Name. }
function ListNames(List: PChar; Name: PChar): Boolean;
var
  Start: PChar;
  NameLength: PtrUInt;
  ItemLength: PtrUInt;
begin
  Result := False;
  NameLength := TextLength(Name);
  Start := List;
  while Start^ <> #0 do
  begin
    ItemLength := 0;
    while (Start[ItemLength] <> #0) and (Start[ItemLength] <> ',') do
      Inc(ItemLength);
    if (ItemLength = NameLength) and MemoryIsEqual(Start, Name, NameLength) then
      Exit(True);
    Inc(Start, ItemLength);
    if Start^ = ',' then
      Inc(Start);
  end;
end;

function OptionNames(Option: PChar; Name: PChar; out Present: Boolean): Boolean;
var
  List: TOptionList;
begin
  Present := GetKernelOptionValue(Option, @List[0], SizeOf(List));
  Result := Present and ListNames(@List[0], Name);
end;

procedure WriteDeviceAddress(Device: PPciDevice);
var
  Number: TNumberText;
begin
  DebugWrite(FormatUnsigned(Device^.Bus, 16, 2, Number));
  DebugWrite(':');
  DebugWrite(FormatUnsigned(Device^.Device, 16, 2, Number));
  DebugWrite('.');
  DebugWrite(FormatDecimal(Device^.FunctionNumber, Number));
end;

procedure SayRefused(DriverName: PChar; Device: PPciDevice; Reason: PChar);
begin
  if RefusalWasLogged(Device) then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('graphics');
  DebugWrite(DriverName);
  if Device <> nil then
  begin
    DebugWrite(' on ');
    WriteDeviceAddress(Device);
  end;
  DebugWrite(' not started: ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

function GraphicsDriverMayStart(DriverName: PChar; Device: PPciDevice): Boolean;
var
  Present: Boolean;
begin
  Result := False;
  if SafeGraphicsIsSet then
  begin
    SayRefused(DriverName, Device, 'gpu=safe (the firmware''s framebuffer only)');
    Exit;
  end;
  if OptionNames(OptionDisable, DriverName, Present) then
  begin
    SayRefused(DriverName, Device, 'gpu.disable names it');
    Exit;
  end;
  if not OptionNames(OptionOnly, DriverName, Present) and Present then
  begin
    SayRefused(DriverName, Device, 'gpu.only does not name it');
    Exit;
  end;
  Result := True;
end;

procedure WriteGraphicsOptionsSummary;
var
  Disabled: TOptionList;
  Only: TOptionList;
  HasDisabled: Boolean;
  HasOnly: Boolean;
begin
  HasDisabled := GetKernelOptionValue(OptionDisable, @Disabled[0], SizeOf(Disabled));
  HasOnly := GetKernelOptionValue(OptionOnly, @Only[0], SizeOf(Only));
  if not SafeGraphicsIsSet and not HasDisabled and not HasOnly then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('graphics');
  if SafeGraphicsIsSet then
    DebugWrite('safe graphics: no native driver, the firmware''s framebuffer only')
  else
  begin
    DebugWrite('native drivers');
    if HasOnly then
    begin
      DebugWrite(': only ');
      DebugWrite(@Only[0]);
    end;
    if HasDisabled and HasOnly then
      DebugWrite(', not ')
    else if HasDisabled then
      DebugWrite(': all but ');
    if HasDisabled then
      DebugWrite(@Disabled[0]);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
