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
  Walking the ACPI namespace for devices that have a hardware id, and
  describing each from its objects.

  The walk goes down from the root through scopes and devices. A device
  whose _STA says it is neither present nor working is skipped with
  everything below it. Each device with a _HID is described: _CID (an id
  or a package of them), _UID, _STA, _CRS (decoded by
  Firmware.AcpiResourceList), _CCA and _DMA (each from the device or the
  nearest device above that has one, as ACPI has children inherit
  them), _DSD (as it is, for Firmware.AcpiProperties), _SEG, _ADR, _CLS,
  _DEP (each supplier with its own _HID and _CIDs, for Linux's rules of
  which to honour), the power resources of _PR0 and the GPE of _PRW.

  Thermal zones and processor objects have no _HID; they are described
  with Linux's pseudo ids, LNXTHERM and LNXCPU, as Linux makes ACPI
  devices of them (drivers/acpi/scan.c, acpi_set_pnp_ids).

  An object is looked for among the device's own children only (a bare
  name would otherwise be searched for upwards and find the parent's).

  Plain Pascal over the interpreter, so the host test
  (tools/AcpiDeviceTest) runs it on a table of its own; the kernel's
  Io.AcpiDevices turns the descriptions into platform devices.
}
unit Firmware.AcpiDeviceWalk;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AcpiResourceList;

const
  AcpiIdLength = 16;
  AcpiMaximumCompatibleIds = 4;
  AcpiPathLength = 64;
  AcpiMaximumDependencies = 8;
  AcpiMaximumPowerResources = 4;
  { _CLS absent. }
  AcpiNoClass = $FFFFFFFF;
  AcpiNoWakeGpe = $FFFFFFFF;
  AcpiThermalZoneId = 'LNXTHERM';
  AcpiProcessorObjectId = 'LNXCPU';

  { _STA bits. }
  AcpiStatusPresent = 1;
  AcpiStatusFunctioning = 8;

type
  TAcpiIdText = array[0..AcpiIdLength - 1] of Char;

  { A _DEP entry: the supplier and its own ids (_HID first). }
  TAcpiDependency = record
    Node: PAmlNode;
    Path: array[0..AcpiPathLength - 1] of Char;
    IdCount: Integer;
    Ids: array[0..AcpiMaximumCompatibleIds] of TAcpiIdText;
  end;

  TAcpiDeviceDescription = record
    Node: PAmlNode;
    { "\_SB_.GDV0.SDC3" }
    Path: array[0..AcpiPathLength - 1] of Char;
    HardwareId: TAcpiIdText;
    CompatibleIdCount: Integer;
    CompatibleIds: array[0..AcpiMaximumCompatibleIds - 1] of TAcpiIdText;
    UniqueId: QWord;
    Status: LongWord;
    Resources: TAcpiResourceList;
    { _CCA found (on the device or above), and what it said. }
    HasCoherency: Boolean;
    Coherent: Boolean;
    { _DMA found, and its memory ranges: Start the processor's address,
      BusStart the device's. }
    HasDma: Boolean;
    DmaRanges: TAcpiResourceList;
    { What _DSD returned (AmlNone if nothing). The visitor keeps it (and
      releases it in the end) or releases it. }
    Properties: TAmlValue;
    { PCI root bridges: _SEG (0 without one). }
    Segment: Word;
    { _ADR, when it has one. }
    HasAddress: Boolean;
    Address: QWord;
    { _CLS as $CCSSPP (class, subclass, programming interface), or
      AcpiNoClass. }
    ClassCode: LongWord;
    DependencyCount: Integer;
    Dependencies: array[0..AcpiMaximumDependencies - 1] of TAcpiDependency;
    { _PR0's power resources (D0), by path. }
    PowerResourceCount: Integer;
    PowerResources: array[0..AcpiMaximumPowerResources - 1] of array[0..AcpiPathLength - 1] of Char;
    { _PRW's GPE (a plain GPE number; one in another GPE block's device
      is not followed), AcpiNoWakeGpe without _PRW. }
    WakeGpe: LongWord;
  end;

  TAcpiDeviceVisitor = procedure(var Description: TAcpiDeviceDescription; Context: Pointer);

{ Calls Visit for every present device with a _HID, parents first. }
procedure WalkAcpiDevices(Visit: TAcpiDeviceVisitor; Context: Pointer);
{ Evaluates the child Name of Node (not searching upwards). }
function EvaluateChild(Node: PAmlNode; Name: PChar; out Value: TAmlValue): Boolean;
{ The integer the child Name of Node evaluates to, or Default. }
function ChildInteger(Node: PAmlNode; Name: PChar; Default: QWord): QWord;
{ Node's path, "\_SB_.PCI0.BAT0". }
procedure BuildPath(Node: PAmlNode; var Path: array of Char);
{ The node a package element names (a reference, a name path or a
  path in a string), nil if none. }
function ReferencedNode(constref Element: TAmlValue): PAmlNode;

implementation

uses
  Runtime.Memory,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceIds;

const
  { The walk stops this deep (namespaces nest a handful of levels). }
  MaximumDepth = 24;

{ Evaluates the child Name of Node (not searching upwards). }
function EvaluateChild(Node: PAmlNode; Name: PChar; out Value: TAmlValue): Boolean;
var
  Child: PAmlNode;
begin
  ZeroMemory(@Value, SizeOf(Value));
  Child := FindChild(Node, SegmentOf(Name));
  if Child = nil then
    Exit(False);
  Result := EvaluateNode(Child, nil, 0, Value);
end;

function TextLengthOf(Text: PChar): Integer;
begin
  Result := 0;
  while Text[Result] <> #0 do
    Inc(Result);
end;

function ChildInteger(Node: PAmlNode; Name: PChar; Default: QWord): QWord;
var
  Value: TAmlValue;
begin
  Result := Default;
  if not EvaluateChild(Node, Name, Value) then
    Exit;
  if Value.Kind = AmlInteger then
    Result := Value.Integer;
  ReleaseValue(Value);
end;

{ _UID: an integer, or a string of decimal digits as that number (Linux
  compares _UID as text, so "1" and 1 are the same there too); 0 for
  anything else. }
function ChildUniqueId(Node: PAmlNode): QWord;
const
  MaximumDigits = 19;
var
  Value: TAmlValue;
  Text: PChar;
  Length: LongWord;
  Index: LongWord;
begin
  Result := 0;
  if not EvaluateChild(Node, '_UID', Value) then
    Exit;
  if Value.Kind = AmlInteger then
    Result := Value.Integer
  else if Value.Kind = AmlString then
  begin
    Text := PChar(ValueData(Value));
    Length := ValueLength(Value);
    while (Length > 0) and (Text[Length - 1] = #0) do
      Dec(Length);
    if (Length > 0) and (Length <= MaximumDigits) then
      for Index := 0 to Length - 1 do
      begin
        if (Text[Index] < '0') or (Text[Index] > '9') then
        begin
          Result := 0;
          Break;
        end;
        Result := Result * 10 + QWord(Ord(Text[Index]) - Ord('0'));
      end;
  end;
  ReleaseValue(Value);
end;

{ An id value (EISA integer or string) as text; False if it is neither. }
function IdText(constref Value: TAmlValue; var Text: TAcpiIdText): Boolean;
var
  Length: LongWord;
begin
  Result := True;
  case Value.Kind of
    AmlInteger:
      EisaIdText(LongWord(Value.Integer), @Text[0]);
    AmlString:
      begin
        Length := ValueLength(Value);
        if Length > AcpiIdLength - 1 then
          Length := AcpiIdLength - 1;
        CopyMemory(@Text[0], ValueData(Value), Length);
        Text[Length] := #0;
      end;
  else
    Result := False;
  end;
end;

procedure ReadCompatibleIds(Node: PAmlNode; var Device: TAcpiDeviceDescription);
var
  Value: TAmlValue;
  Index: LongWord;
begin
  if not EvaluateChild(Node, '_CID', Value) then
    Exit;
  if Value.Kind = AmlPackage then
  begin
    for Index := 1 to Value.Package^.Count do
      if (Device.CompatibleIdCount < AcpiMaximumCompatibleIds) and
         IdText(Value.Package^.Elements[Index - 1], Device.CompatibleIds[Device.CompatibleIdCount]) then
        Inc(Device.CompatibleIdCount);
  end
  else if IdText(Value, Device.CompatibleIds[0]) then
    Device.CompatibleIdCount := 1;
  ReleaseValue(Value);
end;

function ReadResources(Node: PAmlNode; Name: PChar; out List: TAcpiResourceList): Boolean;
var
  Value: TAmlValue;
begin
  ZeroMemory(@List, SizeOf(List));
  Result := False;
  if not EvaluateChild(Node, Name, Value) then
    Exit;
  if Value.Kind = AmlBuffer then
  begin
    ParseResourceTemplate(ValueData(Value), ValueLength(Value), List);
    Result := True;
  end;
  ReleaseValue(Value);
end;

{ _CCA of the device or the nearest device above that has one. }
procedure ReadCoherency(Node: PAmlNode; var Device: TAcpiDeviceDescription);
var
  Value: TAmlValue;
begin
  while Node <> nil do
  begin
    if EvaluateChild(Node, '_CCA', Value) then
    begin
      if Value.Kind = AmlInteger then
      begin
        Device.Coherent := Value.Integer <> 0;
        Device.HasCoherency := True;
      end;
      ReleaseValue(Value);
      if Device.HasCoherency then
        Exit;
    end;
    Node := Node^.Parent;
  end;
end;

{ _DMA of the device or the nearest device above that has one. }
procedure ReadDmaRanges(Node: PAmlNode; var Device: TAcpiDeviceDescription);
begin
  while Node <> nil do
  begin
    if ReadResources(Node, '_DMA', Device.DmaRanges) then
    begin
      Device.HasDma := True;
      Exit;
    end;
    Node := Node^.Parent;
  end;
end;

procedure BuildPath(Node: PAmlNode; var Path: array of Char);
var
  Segments: array[0..MaximumDepth - 1] of PAmlNode;
  Count: Integer;
  Length: Integer;
  Index: Integer;
  Character: Integer;
begin
  Count := 0;
  while (Node <> nil) and (Node^.Parent <> nil) and (Count < MaximumDepth) do
  begin
    Segments[Count] := Node;
    Inc(Count);
    Node := Node^.Parent;
  end;
  Path[0] := '\';
  Length := 1;
  Index := Count;
  while Index > 0 do
  begin
    Dec(Index);
    if (Index < Count - 1) and (Length < High(Path)) then
    begin
      Path[Length] := '.';
      Inc(Length);
    end;
    for Character := 0 to 3 do
      if Length < High(Path) then
      begin
        Path[Length] := Segments[Index]^.Name[Character];
        Inc(Length);
      end;
  end;
  Path[Length] := #0;
end;

function ReferencedNode(constref Element: TAmlValue): PAmlNode;
begin
  Result := nil;
  case Element.Kind of
    AmlNodeReference: Result := PAmlNode(Element.Node);
    AmlNamePath:
      if Element.Bytes <> nil then
        Result := LookupNameString(PAmlNode(Element.Node), Element.Bytes^.Data, Element.Bytes^.Length);
    AmlString:
      if Element.Bytes <> nil then
        Result := LookupText(PAmlNode(Element.Node), PChar(Element.Bytes^.Data));
  end;
end;

{ A supplier's _HID and _CIDs. }
procedure ReadSupplierIds(var Dependency: TAcpiDependency);
var
  Value: TAmlValue;
  Index: LongWord;
begin
  if EvaluateChild(Dependency.Node, '_HID', Value) then
  begin
    if IdText(Value, Dependency.Ids[0]) then
      Dependency.IdCount := 1;
    ReleaseValue(Value);
  end;
  if not EvaluateChild(Dependency.Node, '_CID', Value) then
    Exit;
  if Value.Kind = AmlPackage then
  begin
    for Index := 1 to Value.Package^.Count do
      if (Dependency.IdCount <= AcpiMaximumCompatibleIds) and
         IdText(Value.Package^.Elements[Index - 1], Dependency.Ids[Dependency.IdCount]) then
        Inc(Dependency.IdCount);
  end
  else if (Dependency.IdCount <= AcpiMaximumCompatibleIds) and IdText(Value, Dependency.Ids[Dependency.IdCount]) then
    Inc(Dependency.IdCount);
  ReleaseValue(Value);
end;

procedure ReadDependencies(Node: PAmlNode; var Device: TAcpiDeviceDescription);
var
  Value: TAmlValue;
  Index: LongWord;
  Target: PAmlNode;
begin
  if not EvaluateChild(Node, '_DEP', Value) then
    Exit;
  if (Value.Kind = AmlPackage) and (Value.Package <> nil) then
    for Index := 1 to Value.Package^.Count do
    begin
      if Device.DependencyCount >= AcpiMaximumDependencies then
        Break;
      Target := ReferencedNode(Value.Package^.Elements[Index - 1]);
      if Target = nil then
        Continue;
      Device.Dependencies[Device.DependencyCount].Node := Target;
      BuildPath(Target, Device.Dependencies[Device.DependencyCount].Path);
      ReadSupplierIds(Device.Dependencies[Device.DependencyCount]);
      Inc(Device.DependencyCount);
    end;
  ReleaseValue(Value);
end;

procedure ReadPowerResources(Node: PAmlNode; var Device: TAcpiDeviceDescription);
var
  Value: TAmlValue;
  Index: LongWord;
  Target: PAmlNode;
begin
  if not EvaluateChild(Node, '_PR0', Value) then
    Exit;
  if (Value.Kind = AmlPackage) and (Value.Package <> nil) then
    for Index := 1 to Value.Package^.Count do
    begin
      if Device.PowerResourceCount >= AcpiMaximumPowerResources then
        Break;
      Target := ReferencedNode(Value.Package^.Elements[Index - 1]);
      if Target = nil then
        Continue;
      BuildPath(Target, Device.PowerResources[Device.PowerResourceCount]);
      Inc(Device.PowerResourceCount);
    end;
  ReleaseValue(Value);
end;

{ _CLS: a package of the class, subclass and programming interface. }
procedure ReadClass(Node: PAmlNode; var Device: TAcpiDeviceDescription);
var
  Value: TAmlValue;
begin
  Device.ClassCode := AcpiNoClass;
  if not EvaluateChild(Node, '_CLS', Value) then
    Exit;
  if (Value.Kind = AmlPackage) and (Value.Package <> nil) and (Value.Package^.Count >= 3) and
     (Value.Package^.Elements[0].Kind = AmlInteger) and (Value.Package^.Elements[1].Kind = AmlInteger) and
     (Value.Package^.Elements[2].Kind = AmlInteger) then
    Device.ClassCode := ((LongWord(Value.Package^.Elements[0].Integer) and $FF) shl 16) or
      ((LongWord(Value.Package^.Elements[1].Integer) and $FF) shl 8) or
      (LongWord(Value.Package^.Elements[2].Integer) and $FF);
  ReleaseValue(Value);
end;

{ _PRW: the GPE first (an integer; a package naming a GPE block device
  is left out). }
procedure ReadWake(Node: PAmlNode; var Device: TAcpiDeviceDescription);
var
  Value: TAmlValue;
begin
  Device.WakeGpe := AcpiNoWakeGpe;
  if not EvaluateChild(Node, '_PRW', Value) then
    Exit;
  if (Value.Kind = AmlPackage) and (Value.Package <> nil) and (Value.Package^.Count >= 1) and
     (Value.Package^.Elements[0].Kind = AmlInteger) then
    Device.WakeGpe := LongWord(Value.Package^.Elements[0].Integer);
  ReleaseValue(Value);
end;

procedure DescribeObjects(Node: PAmlNode; var Device: TAcpiDeviceDescription);
var
  Value: TAmlValue;
begin
  BuildPath(Node, Device.Path);
  ReadCompatibleIds(Node, Device);
  Device.UniqueId := ChildUniqueId(Node);
  ReadResources(Node, '_CRS', Device.Resources);
  ReadCoherency(Node, Device);
  ReadDmaRanges(Node, Device);
  if EvaluateChild(Node, '_DSD', Value) then
  begin
    if Value.Kind = AmlPackage then
      Device.Properties := Value
    else
      ReleaseValue(Value);
  end;
  Device.Segment := Word(ChildInteger(Node, '_SEG', 0));
  if FindChild(Node, SegmentOf('_ADR')) <> nil then
  begin
    Device.HasAddress := True;
    Device.Address := ChildInteger(Node, '_ADR', 0);
  end;
  ReadClass(Node, Device);
  ReadDependencies(Node, Device);
  ReadPowerResources(Node, Device);
  ReadWake(Node, Device);
end;

{ A thermal zone or processor object, with its pseudo id. }
procedure DescribePseudoDevice(Node: PAmlNode; Id: PChar; Status: LongWord; Visit: TAcpiDeviceVisitor;
  Context: Pointer);
var
  Device: TAcpiDeviceDescription;
begin
  ZeroMemory(@Device, SizeOf(Device));
  CopyMemory(@Device.HardwareId[0], Id, TextLengthOf(Id) + 1);
  Device.Node := Node;
  Device.Status := Status;
  DescribeObjects(Node, Device);
  Visit(Device, Context);
end;

procedure DescribeDevice(Node: PAmlNode; Status: LongWord; Visit: TAcpiDeviceVisitor; Context: Pointer);
var
  Device: TAcpiDeviceDescription;
  Value: TAmlValue;
  Found: Boolean;
begin
  if not EvaluateChild(Node, '_HID', Value) then
    Exit;
  ZeroMemory(@Device, SizeOf(Device));
  Found := IdText(Value, Device.HardwareId);
  ReleaseValue(Value);
  if not Found then
    Exit;
  Device.Node := Node;
  Device.Status := Status;
  DescribeObjects(Node, Device);
  Visit(Device, Context);
end;

procedure WalkScope(Scope: PAmlNode; Depth: Integer; Visit: TAcpiDeviceVisitor; Context: Pointer);
var
  Child: PAmlNode;
  Status: LongWord;
begin
  if Depth >= MaximumDepth then
    Exit;
  Child := Scope^.FirstChild;
  while Child <> nil do
  begin
    case Child^.Kind of
      NodeDevice:
        begin
          Status := LongWord(ChildInteger(Child, '_STA', $F));
          if (Status and (AcpiStatusPresent or AcpiStatusFunctioning)) <> 0 then
          begin
            DescribeDevice(Child, Status, Visit, Context);
            WalkScope(Child, Depth + 1, Visit, Context);
          end;
        end;
      NodeScope:
        WalkScope(Child, Depth + 1, Visit, Context);
      NodeThermalZone:
        DescribePseudoDevice(Child, AcpiThermalZoneId, AcpiStatusPresent or AcpiStatusFunctioning, Visit, Context);
      NodeProcessor:
        begin
          Status := LongWord(ChildInteger(Child, '_STA', $F));
          if (Status and (AcpiStatusPresent or AcpiStatusFunctioning)) <> 0 then
            DescribePseudoDevice(Child, AcpiProcessorObjectId, Status, Visit, Context);
        end;
    end;
    Child := Child^.NextSibling;
  end;
end;

procedure WalkAcpiDevices(Visit: TAcpiDeviceVisitor; Context: Pointer);
begin
  if NamespaceRoot <> nil then
    WalkScope(NamespaceRoot, 0, Visit, Context);
end;

end.
