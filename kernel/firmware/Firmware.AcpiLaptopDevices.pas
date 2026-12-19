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
  A laptop's ACPI devices:
    the lid switch      PNP0C0D: _LID, 0 closed, else open; Notify 80h
                        when it changes;
    the AC adapter      ACPI0003: _PSR, 1 online, 0 offline; Notify 80h;
    the backlight       a display output (a device with an _ADR under
                        the graphics adapter: the LCD, _ADR 400h or
                        110h on most machines) with _BCL (its levels:
                        the AC and battery defaults, then every level),
                        _BCM (set a level) and perhaps _BQC (the level
                        now), as ACPI's video extension (appendix B)
                        has them;
    the ChromeOS EC     FRMWC004 (Framework's) or GOOG0004, only noted.
  The power button (PNP0C0C, or the fixed one) is Io.AcpiEvents'.

  Plain Pascal over the interpreter (the host test
  tools/AcpiPowerTest runs it on a table of its own); the kernel's
  Power.Platform calls it under the interpreter's lock, on a thread
  with a large stack.
}
unit Firmware.AcpiLaptopDevices;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlNamespace,
  BacklightLevels;

const
  MaximumAcpiAdapters = 2;
  MaximumBacklightOutputs = 4;

type
  TAcpiLaptopDevices = record
    Lid: PAmlNode;
    AdapterCount: Integer;
    Adapters: array[0..MaximumAcpiAdapters - 1] of PAmlNode;
    BacklightCount: Integer;
    Backlights: array[0..MaximumBacklightOutputs - 1] of PAmlNode;
    { FRMWC004 or GOOG0004 is described. }
    HasChromeEc: Boolean;
  end;

procedure FindAcpiLaptopDevices(out Devices: TAcpiLaptopDevices);
{ _LID: True and Open if it answered. }
function ReadLidOpen(Node: PAmlNode; out Open: Boolean): Boolean;
{ _PSR: True and Online if it answered. }
function ReadAdapterOnline(Node: PAmlNode; out Online: Boolean): Boolean;
{ _BCL's levels; False when it has fewer than two. }
function ReadBacklightLevels(Node: PAmlNode; out Levels: TFirmwareLevels): Boolean;
{ _BQC, the firmware level now; False without one. }
function ReadBacklightLevel(Node: PAmlNode; out Level: LongWord): Boolean;
{ _BCM(Level). }
function WriteBacklightLevel(Node: PAmlNode; Level: LongWord): Boolean;
{ Node is a backlight output: a device with _BCL and _BCM. }
function IsBacklightOutput(Node: PAmlNode): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Firmware.AmlValues,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceWalk;

const
  LidId = 'PNP0C0D';
  AdapterId = 'ACPI0003';
  FrameworkEcId = 'FRMWC004';
  ChromeEcId = 'GOOG0004';
  MaximumListedLevels = 128;

function HasId(const Description: TAcpiDeviceDescription; Id: PChar): Boolean;
var
  Index: Integer;
begin
  Result := TextIsEqual(@Description.HardwareId[0], Id);
  for Index := 0 to Description.CompatibleIdCount - 1 do
    if TextIsEqual(@Description.CompatibleIds[Index][0], Id) then
      Result := True;
end;

procedure CollectDevice(var Description: TAcpiDeviceDescription; Context: Pointer);
var
  Devices: ^TAcpiLaptopDevices;
begin
  Devices := Context;
  if HasId(Description, LidId) and (Devices^.Lid = nil) then
    Devices^.Lid := Description.Node
  else if HasId(Description, AdapterId) and (Devices^.AdapterCount < MaximumAcpiAdapters) then
  begin
    Devices^.Adapters[Devices^.AdapterCount] := Description.Node;
    Inc(Devices^.AdapterCount);
  end
  else if HasId(Description, FrameworkEcId) or HasId(Description, ChromeEcId) then
    Devices^.HasChromeEc := True;
  ReleaseValue(Description.Properties);
end;

function IsBacklightOutput(Node: PAmlNode): Boolean;
begin
  Result := (Node <> nil) and (Node^.Kind = NodeDevice) and (FindChild(Node, SegmentOf('_BCL')) <> nil) and
    (FindChild(Node, SegmentOf('_BCM')) <> nil);
end;

procedure CollectBacklight(Node: PAmlNode; Context: Pointer);
var
  Devices: ^TAcpiLaptopDevices;
begin
  Devices := Context;
  if IsBacklightOutput(Node) and (Devices^.BacklightCount < MaximumBacklightOutputs) then
  begin
    Devices^.Backlights[Devices^.BacklightCount] := Node;
    Inc(Devices^.BacklightCount);
  end;
end;

procedure FindAcpiLaptopDevices(out Devices: TAcpiLaptopDevices);
begin
  ZeroMemory(@Devices, SizeOf(Devices));
  WalkAcpiDevices(@CollectDevice, @Devices);
  { Outputs have an _ADR, no _HID: every node is looked at. }
  VisitNodes(NamespaceRoot, @CollectBacklight, @Devices);
end;

function ReadLidOpen(Node: PAmlNode; out Open: Boolean): Boolean;
var
  Value: TAmlValue;
begin
  Open := True;
  Result := False;
  if (Node = nil) or not EvaluateChild(Node, '_LID', Value) then
    Exit;
  if Value.Kind = AmlInteger then
  begin
    Open := Value.Integer <> 0;
    Result := True;
  end;
  ReleaseValue(Value);
end;

function ReadAdapterOnline(Node: PAmlNode; out Online: Boolean): Boolean;
var
  Value: TAmlValue;
begin
  Online := False;
  Result := False;
  if (Node = nil) or not EvaluateChild(Node, '_PSR', Value) then
    Exit;
  if Value.Kind = AmlInteger then
  begin
    Online := Value.Integer <> 0;
    Result := True;
  end;
  ReleaseValue(Value);
end;

function ReadBacklightLevels(Node: PAmlNode; out Levels: TFirmwareLevels): Boolean;
var
  Value: TAmlValue;
  Elements: array[0..MaximumListedLevels - 1] of LongWord;
  Count: Integer;
  Index: LongWord;
  Element: PAmlValue;
begin
  Levels.Count := 0;
  Result := False;
  if (Node = nil) or not EvaluateChild(Node, '_BCL', Value) then
    Exit;
  Count := 0;
  if (Value.Kind = AmlPackage) and (Value.Package^.Count > 0) then
    for Index := 0 to Value.Package^.Count - 1 do
    begin
      if Count = MaximumListedLevels then
        Break;
      Element := @Value.Package^.Elements[Index];
      if Element^.Kind <> AmlInteger then
        Continue;
      Elements[Count] := LongWord(Element^.Integer and $FFFFFFFF);
      Inc(Count);
    end;
  ReleaseValue(Value);
  FirmwareLevelsFromList(Elements, Count, Levels);
  Result := Levels.Count >= 2;
end;

function ReadBacklightLevel(Node: PAmlNode; out Level: LongWord): Boolean;
var
  Value: TAmlValue;
begin
  Level := 0;
  Result := False;
  if (Node = nil) or (FindChild(Node, SegmentOf('_BQC')) = nil) or not EvaluateChild(Node, '_BQC', Value) then
    Exit;
  if Value.Kind = AmlInteger then
  begin
    Level := LongWord(Value.Integer and $FFFFFFFF);
    Result := True;
  end;
  ReleaseValue(Value);
end;

function WriteBacklightLevel(Node: PAmlNode; Level: LongWord): Boolean;
var
  Method: PAmlNode;
  Argument: TAmlValue;
  Ignored: TAmlValue;
begin
  Result := False;
  if Node = nil then
    Exit;
  Method := FindChild(Node, SegmentOf('_BCM'));
  if Method = nil then
    Exit;
  Argument := MakeInteger(Level);
  Result := EvaluateNode(Method, @Argument, 1, Ignored);
  if Result then
    ReleaseValue(Ignored);
end;

end.
