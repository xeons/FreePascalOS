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
  What the firmware's ACPI tables say about an Intel Bluetooth
  controller on USB, read the way Linux's btintel does (observed
  behaviour), with the system's AML interpreter:

  - the controller's ACPI node is its USB port's: under the xHCI
    controller's node, the root hub (_ADR 0), then the port (_ADR the
    port number), then for a device behind hubs each hub port's child
    by its number (usb_acpi_find_companion);
  - PPAG: a package of the revision and the Bluetooth package (domain
    12h, mode);
  - BRDS: the revision, then packages by domain; the Bluetooth one
    carries the SAR limits;
  - _PRR and _DSM (GUID AA10F4E0-81AC-4233-ABF6-3B2AC50E28D9): the
    controller's reset method (WDISABLE2 with a delay of 160 ms, or
    VSEC), and _PRR's power resource's _RST to reset it.

  The caller runs on a thread with a large stack (AML recurses); each
  routine takes the interpreter's lock itself.
}
unit IntelBluetooth.Platform;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.UsbCore;

type
  TIntelBrds = record
    Revision: QWord;
    Count: Integer;
    Values: array[0..15] of QWord;
  end;

{ The controller's ACPI node (an opaque pointer), nil if the tables have
  none. }
function FindBluetoothAcpiNode(Usb: PUsbDevice): Pointer;
{ PPAG's Bluetooth package: its domain and mode. False if there is no
  PPAG or it is not the expected shape. }
function ReadIntelPpag(Node: Pointer; out Domain, Mode: QWord): Boolean;
{ BRDS's revision and the Bluetooth package's values. }
function ReadIntelBrds(Node: Pointer; out Brds: TIntelBrds): Boolean;
{ True if the node has _PRR. }
function HasResetResource(Node: Pointer): Boolean;
{ _DSM function 0's mask has bit 0 and every bit of Functions
  (acpi_check_dsm). }
function CheckIntelDsm(Node: Pointer; Functions: QWord): Boolean;
{ _DSM function Func with an integer argument. }
function CallIntelDsmInteger(Node: Pointer; Func: Integer; Argument: QWord): Boolean;
{ _DSM function Func with a buffer argument. }
function CallIntelDsmBuffer(Node: Pointer; Func: Integer; Data: PByte; Length: LongWord): Boolean;
{ _PRR's power resource's _RST (btintel_acpi_reset_method). }
function RunResetResource(Node: Pointer): Boolean;

implementation

uses
  Runtime.Memory,
  Io.Pci,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceWalk,
  Io.AcpiNamespace,
  Io.AcpiPciDevices;

const
  IntelDsmGuid: array[0..15] of Byte = ($E0, $F4, $10, $AA, $AC, $81, $33, $42, $AB, $F6, $3B, $2A, $C5, $0E,
    $28, $D9);
  BluetoothDomain = $12;
  MaximumHubDepth = 8;

function ChildByAddress(Parent: PAmlNode; Address: QWord): PAmlNode;
var
  Child: PAmlNode;
begin
  Result := nil;
  if Parent = nil then
    Exit;
  Child := Parent^.FirstChild;
  while Child <> nil do
  begin
    if (Child^.Kind = NodeDevice) and (FindChild(Child, SegmentOf('_ADR')) <> nil) and
       (ChildInteger(Child, '_ADR', High(QWord)) = Address) then
      Exit(Child);
    Child := Child^.NextSibling;
  end;
end;

function PortNodeOf(Usb: PUsbDevice; Depth: Integer): PAmlNode;
var
  Pci: PPciDevice;
  Hub: PAmlNode;
begin
  Result := nil;
  if (Usb = nil) or (Depth > MaximumHubDepth) then
    Exit;
  if Usb^.Parent = nil then
  begin
    { A root port: the root hub is the controller's only child with
      _ADR 0, its ports are its children by number. }
    Pci := UsbControllerPci(Usb);
    if Pci = nil then
      Exit;
    Hub := ChildByAddress(FindPciDeviceNode(Pci^.Segment, Pci^.Bus, Pci^.Device, Pci^.FunctionNumber), 0);
    Result := ChildByAddress(Hub, Usb^.PortNumber);
  end
  else
    Result := ChildByAddress(PortNodeOf(Usb^.Parent, Depth + 1), Usb^.ParentPort);
end;

function FindBluetoothAcpiNode(Usb: PUsbDevice): Pointer;
begin
  Result := nil;
  if not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Result := PortNodeOf(Usb, 0);
  UnlockAmlInterpreter;
end;

function IntegerElement(Package: PAmlPackage; Index: LongWord; out Number: QWord): Boolean;
begin
  Number := 0;
  Result := (Package <> nil) and (Index < Package^.Count) and (Package^.Elements[Index].Kind = AmlInteger) and
    ValueToInteger(Package^.Elements[Index], False, Number);
end;

function EvaluateOwn(Node: PAmlNode; Name: PChar; out Value: TAmlValue): Boolean;
var
  Method: PAmlNode;
begin
  Value.Kind := AmlNone;
  Method := FindChild(Node, SegmentOf(Name));
  Result := (Method <> nil) and EvaluateNode(Method, nil, 0, Value);
end;

function ReadIntelPpag(Node: Pointer; out Domain, Mode: QWord): Boolean;
var
  Value: TAmlValue;
  Inner: TAmlValue;
begin
  Result := False;
  Domain := 0;
  Mode := 0;
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  if EvaluateOwn(PAmlNode(Node), 'PPAG', Value) then
  begin
    { A package of exactly two: the revision and the Bluetooth package. }
    if (Value.Kind = AmlPackage) and (Value.Package <> nil) and (Value.Package^.Count = 2) then
    begin
      Inner := Value.Package^.Elements[1];
      if (Inner.Kind = AmlPackage) and IntegerElement(Inner.Package, 0, Domain) and
         IntegerElement(Inner.Package, 1, Mode) then
        Result := True;
    end;
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

function ReadIntelBrds(Node: Pointer; out Brds: TIntelBrds): Boolean;
var
  Value: TAmlValue;
  Outer, Inner: PAmlPackage;
  Index, Element: Integer;
  Number: QWord;
begin
  Result := False;
  ZeroMemory(@Brds, SizeOf(Brds));
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  if EvaluateOwn(PAmlNode(Node), 'BRDS', Value) then
  begin
    if (Value.Kind = AmlPackage) and (Value.Package <> nil) and (Value.Package^.Count >= 2) then
    begin
      Outer := Value.Package;
      for Index := 1 to Outer^.Count - 1 do
      begin
        if Outer^.Elements[Index].Kind <> AmlPackage then
          Continue;
        Inner := Outer^.Elements[Index].Package;
        if not IntegerElement(Inner, 0, Number) or (Number <> BluetoothDomain) then
          Continue;
        IntegerElement(Outer, 0, Brds.Revision);
        Brds.Count := Inner^.Count;
        if Brds.Count > Length(Brds.Values) then
          Brds.Count := Length(Brds.Values);
        for Element := 0 to LongWord(Brds.Count) - 1 do
          IntegerElement(Inner, Element, Brds.Values[Element]);
        Result := True;
        Break;
      end;
    end;
    ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

function HasResetResource(Node: Pointer): Boolean;
begin
  Result := False;
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  Result := FindChild(PAmlNode(Node), SegmentOf('_PRR')) <> nil;
  UnlockAmlInterpreter;
end;

{ _DSM(GUID, 0, Func, Argument); the result released. Locked by the
  caller. }
function CallDsm(Node: PAmlNode; Func: Integer; const Argument: TAmlValue; out Value: TAmlValue): Boolean;
var
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Index: Integer;
begin
  Value.Kind := AmlNone;
  Method := FindChild(Node, SegmentOf('_DSM'));
  if Method = nil then
    Exit(False);
  Arguments[0] := MakeBufferFrom(@IntelDsmGuid[0], SizeOf(IntelDsmGuid));
  Arguments[1] := MakeInteger(0);
  Arguments[2] := MakeInteger(QWord(Func));
  Arguments[3] := Argument;
  Result := EvaluateNode(Method, @Arguments[0], 4, Value);
  for Index := 0 to 2 do
    ReleaseValue(Arguments[Index]);
end;

function CheckIntelDsm(Node: Pointer; Functions: QWord): Boolean;
var
  Empty, Value: TAmlValue;
  Mask: QWord;
  Data: PByte;
  Index, Count: Integer;
begin
  Result := False;
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  Empty := MakePackage(0);
  if CallDsm(PAmlNode(Node), 0, Empty, Value) then
  begin
    Mask := 0;
    if Value.Kind = AmlInteger then
      Mask := Value.Integer
    else if Value.Kind = AmlBuffer then
    begin
      Data := ValueData(Value);
      Count := ValueLength(Value);
      if Count > 8 then
        Count := 8;
      for Index := Count - 1 downto 0 do
        Mask := (Mask shl 8) or Data[Index];
    end;
    Result := ((Mask and 1) <> 0) and ((Mask and Functions) = Functions);
    ReleaseValue(Value);
  end;
  ReleaseValue(Empty);
  UnlockAmlInterpreter;
end;

function CallIntelDsmInteger(Node: Pointer; Func: Integer; Argument: QWord): Boolean;
var
  Given, Value: TAmlValue;
begin
  Result := False;
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  Given := MakeInteger(Argument);
  Result := CallDsm(PAmlNode(Node), Func, Given, Value);
  if Result then
    ReleaseValue(Value);
  ReleaseValue(Given);
  UnlockAmlInterpreter;
end;

function CallIntelDsmBuffer(Node: Pointer; Func: Integer; Data: PByte; Length: LongWord): Boolean;
var
  Given, Value: TAmlValue;
begin
  Result := False;
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  Given := MakeBufferFrom(Data, Length);
  Result := CallDsm(PAmlNode(Node), Func, Given, Value);
  if Result then
    ReleaseValue(Value);
  ReleaseValue(Given);
  UnlockAmlInterpreter;
end;

function ResolveNode(const Value: TAmlValue): PAmlNode;
begin
  case Value.Kind of
    AmlNodeReference:
      Result := PAmlNode(Value.Node);
    AmlNamePath:
      Result := LookupNameString(PAmlNode(Value.Node), Value.Bytes^.Data, Value.Bytes^.Length);
    AmlString:
      Result := LookupText(NamespaceRoot, PChar(Value.Bytes^.Data));
  else
    Result := nil;
  end;
end;

function RunResetResource(Node: Pointer): Boolean;
var
  List, Ignored: TAmlValue;
  Resource: PAmlNode;
begin
  Result := False;
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  if EvaluateOwn(PAmlNode(Node), '_PRR', List) then
  begin
    { One element: the reference to the power resource. }
    if (List.Kind = AmlPackage) and (List.Package <> nil) and (List.Package^.Count = 1) then
    begin
      Resource := ResolveNode(List.Package^.Elements[0]);
      if (Resource <> nil) and EvaluateOwn(Resource, '_RST', Ignored) then
      begin
        ReleaseValue(Ignored);
        Result := True;
      end;
    end;
    ReleaseValue(List);
  end;
  UnlockAmlInterpreter;
end;

end.
