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
  Descriptions from firmware on the host: ACPI's _DSD data nodes and
  graph (Firmware.AcpiDataNodes, after Linux 7.3.7's drivers/acpi/
  property.c) over a namespace of its own, and the sound machine tables
  (Drivers.SoundMachines, after sound/soc/soc-acpi.c and the AMD and
  Intel match tables) over sets of ACPI devices.

    make firmware-description-test
}
program FirmwareDescriptionTest;

{$mode objfpc}{$H+}
{$pointermath on}

uses
  SysUtils,
  Firmware.AmlHost,
  Firmware.AmlValues,
  Firmware.AcpiDataNodes,
  Drivers.SoundMachines;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('FAILED: ', What);
    Inc(Failures);
  end;
end;

function HostAllocate(ByteCount: PtrUInt): Pointer;
begin
  Result := AllocMem(ByteCount);
end;

procedure HostFree(Block: Pointer);
begin
  FreeMem(Block);
end;

{ --- values ------------------------------------------------------------------------- }

const
  DataNodesUuid: array[0..15] of Byte = (
    $E6, $E3, $B8, $DB, $86, $58, $A6, $4B, $87, $95, $13, $19, $F5, $2A, $96, $6B);
  PropertiesUuid: array[0..15] of Byte = (
    $14, $D8, $FF, $DA, $BA, $6E, $8C, $4D, $8A, $91, $BC, $9B, $BF, $4A, $A3, $01);

function Str(const Value: string): TAmlValue;
begin
  Result := MakeStringFromText(PChar(Value));
end;

function Int(Value: QWord): TAmlValue;
begin
  Result := MakeInteger(Value);
end;

function Pack(const Elements: array of TAmlValue): TAmlValue;
var
  Index: LongInt;
begin
  Result := MakePackage(Length(Elements));
  for Index := 0 to High(Elements) do
    Result.Package^.Elements[Index] := Elements[Index];
end;

function Uuid(const Bytes: array of Byte): TAmlValue;
begin
  Result := MakeBufferFrom(@Bytes[0], 16);
end;

function Pair(const Name: string; const Value: TAmlValue): TAmlValue;
begin
  Result := Pack([Str(Name), Value]);
end;

{ A _DSD-like package: properties, then links (either may be empty). }
function Dsd(const Properties, Links: array of TAmlValue): TAmlValue;
begin
  if (Length(Properties) > 0) and (Length(Links) > 0) then
    Result := Pack([Uuid(PropertiesUuid), Pack(Properties), Uuid(DataNodesUuid), Pack(Links)])
  else if Length(Links) > 0 then
    Result := Pack([Uuid(DataNodesUuid), Pack(Links)])
  else
    Result := Pack([Uuid(PropertiesUuid), Pack(Properties)]);
end;

{ --- a namespace of its own --------------------------------------------------------- }

type
  PNamedObject = ^TNamedObject;
  TNamedObject = record
    Path: string;
    Parent: PNamedObject;
    IsDevice: Boolean;
    Value: TAmlValue;
  end;

var
  Objects: array[0..31] of TNamedObject;
  ObjectCount: LongInt = 0;
  Evaluations: LongInt = 0;

function AddObject(const Path: string; Parent: PNamedObject; IsDevice: Boolean; const Value: TAmlValue): PNamedObject;
begin
  Result := @Objects[ObjectCount];
  Inc(ObjectCount);
  Result^.Path := Path;
  Result^.Parent := Parent;
  Result^.IsDevice := IsDevice;
  Result^.Value := Value;
end;

function FindObject(const Path: string): PNamedObject;
var
  Index: LongInt;
begin
  for Index := 0 to ObjectCount - 1 do
    if Objects[Index].Path = Path then
      Exit(@Objects[Index]);
  Result := nil;
end;

{ acpi_get_handle: absolute, or relative to Scope (with ^ for parents). }
function ResolvePath(Context: Pointer; Scope: Pointer; Path: PChar): Pointer;
var
  Name: string;
  Base: PNamedObject;
begin
  Name := Path;
  if (Name <> '') and (Name[1] = '\') then
    Exit(FindObject(Name));
  Base := PNamedObject(Scope);
  while (Name <> '') and (Name[1] = '^') and (Base <> nil) do
  begin
    Base := Base^.Parent;
    Delete(Name, 1, 1);
  end;
  if Base = nil then
    Exit(nil);
  Result := FindObject(Base^.Path + '.' + Name);
end;

function EvaluateObject(Context: Pointer; Handle: Pointer; out Value: TAmlValue): Boolean;
begin
  Inc(Evaluations);
  Value := ShareValue(PNamedObject(Handle)^.Value);
  Result := Value.Kind <> AmlNone;
end;

function ObjectParent(Context: Pointer; Handle: Pointer): Pointer;
begin
  Result := PNamedObject(Handle)^.Parent;
end;

function ObjectIsDevice(Context: Pointer; Handle: Pointer): Boolean;
begin
  Result := (Handle <> nil) and PNamedObject(Handle)^.IsDevice;
end;

var
  Access: TAcpiNamespaceAccess;
  Root, Bus, Receiver, Camera, Lone: PNamedObject;

procedure BuildNamespace;
begin
  Root := AddObject('\', nil, False, Default(TAmlValue));
  Bus := AddObject('\_SB_', Root, False, Default(TAmlValue));
  { The receiver: its graph in named packages (string links). }
  Receiver := AddObject('\_SB_.CIO2', Bus, True, Default(TAmlValue));
  Camera := AddObject('\_SB_.CAM0', Bus, True, Default(TAmlValue));
  AddObject('\_SB_.CIO2._DSD', Receiver, False,
    Dsd([Pair('vendor', Int(1))], [Pair('port0', Str('PRT0')), Pair('missing', Str('NONE'))]));
  AddObject('\_SB_.CIO2.PRT0', Receiver, False,
    Dsd([Pair('port', Int(0))], [Pair('endpoint0', Str('EP00')), Pair('endpoint1', Str('EP01'))]));
  { Remote by the device and its port's and endpoint's numbers. }
  AddObject('\_SB_.CIO2.EP00', Receiver, False,
    Dsd([Pair('endpoint', Int(0)), Pair('clock-lanes', Int(0)),
         Pair('remote-endpoint', Pack([MakeNodeReference(Camera), Int(0), Int(0)]))], []));
  { One argument only: no remote. }
  AddObject('\_SB_.CIO2.EP01', Receiver, False,
    Dsd([Pair('endpoint', Int(1)), Pair('remote-endpoint', Pack([MakeNodeReference(Camera), Int(0)]))], []));
  { The camera: embedded packages, port@N and endpoint@N with reg. }
  AddObject('\_SB_.CAM0._DSD', Camera, False,
    Dsd([Pair('rotation', Int(180))], [
      Pair('port@0', Dsd([Pair('reg', Int(0)), Pair('port', Int(0))], [
        Pair('endpoint@0', Dsd([Pair('reg', Int(0)), Pair('endpoint', Int(0)),
          Pair('remote-endpoint', Str('\_SB_.CIO2.EP00'))], [])),
        { A path in an embedded package has no scope: skipped. }
        Pair('endpoint@1', Str('EP01'))])),
      { Neither properties nor children: dropped. }
      Pair('empty', Pack([])),
      { Properties but no "reg" and no "port": not a port. }
      Pair('misc', Dsd([Pair('colour', Int(3))], []))]));
  { A device with no _DSD. }
  Lone := AddObject('\_SB_.LONE', Bus, True, Default(TAmlValue));
  Access.Context := nil;
  Access.Resolve := @ResolvePath;
  Access.Evaluate := @EvaluateObject;
  Access.Parent := @ObjectParent;
  Access.IsDevice := @ObjectIsDevice;
end;

procedure TestAcpiGraph;
var
  Forest: ^TAcpiDataForest;
  First, Second, Remote, Back, Node: LongInt;
  Port, Id: LongWord;
  Number: QWord;
  Names: string;
begin
  BuildNamespace;
  New(Forest);
  FillChar(Forest^, SizeOf(Forest^), 0);
  AddAcpiDeviceDataNodes(Forest^, Access, Receiver);
  Check(Forest^.DeviceCount = 1, 'the receiver''s _DSD read');
  Check(FindAcpiDataNode(Forest^, FindObject('\_SB_.CIO2.PRT0')) <> NoAcpiDataNode, 'PRT0 is a data node');
  Check(FindAcpiDataNode(Forest^, FindObject('\_SB_.CIO2.EP01')) <> NoAcpiDataNode, 'EP01 is a data node');
  Node := NextAcpiDataSubnode(Forest^, Receiver, NoAcpiDataNode, NoAcpiDataNode);
  Check((Node <> NoAcpiDataNode) and (Forest^.Nodes[Node].Name = 'port0'), 'the receiver''s first data node');
  Check(NextAcpiDataSubnode(Forest^, Receiver, NoAcpiDataNode, Node) = NoAcpiDataNode,
    'a link to no object is no node');

  First := NextAcpiGraphEndpoint(Forest^, Receiver, NoAcpiDataNode);
  Check((First <> NoAcpiDataNode) and (Forest^.Nodes[First].Handle = FindObject('\_SB_.CIO2.EP00')),
    'the first endpoint: a "port" property''s port, an "endpoint" property''s endpoint');
  ParseAcpiGraphEndpoint(Forest^, First, Port, Id);
  Check((Port = 0) and (Id = 0), 'port 0 endpoint 0 from "port" and "endpoint"');
  Second := NextAcpiGraphEndpoint(Forest^, Receiver, First);
  Check((Second <> NoAcpiDataNode) and (Forest^.Nodes[Second].Handle = FindObject('\_SB_.CIO2.EP01')),
    'the second endpoint');
  ParseAcpiGraphEndpoint(Forest^, Second, Port, Id);
  Check((Port = 0) and (Id = 1), 'endpoint 1');
  Check(NextAcpiGraphEndpoint(Forest^, Receiver, Second) = NoAcpiDataNode, 'two endpoints');

  Remote := AcpiGraphRemoteEndpoint(Forest^, Access, First);
  Check(Forest^.DeviceCount = 2, 'the camera''s _DSD read for the reference');
  Check((Remote <> NoAcpiDataNode) and (Forest^.Nodes[Remote].Name = 'endpoint@0') and
    (Forest^.Nodes[Remote].Device = Camera), 'the device reference with port 0 endpoint 0: the camera''s endpoint@0');
  Check(AcpiGraphPortParent(Forest^, Remote) = Camera, 'its port''s device');
  ParseAcpiGraphEndpoint(Forest^, Remote, Port, Id);
  Check((Port = 0) and (Id = 0), 'the camera''s port and endpoint from reg');
  Check(AcpiGraphRemoteEndpoint(Forest^, Access, Second) = NoAcpiDataNode, 'a reference with one argument');

  Back := AcpiGraphRemoteEndpoint(Forest^, Access, Remote);
  Check(Back = First, 'the camera''s path string names the receiver''s endpoint');
  Check(AcpiGraphPortParent(Forest^, Back) = Receiver, 'the receiver');

  { The camera's own graph. }
  First := NextAcpiGraphEndpoint(Forest^, Camera, NoAcpiDataNode);
  Check(First = Remote, 'the camera''s endpoint@0 (port@0 by its name and reg)');
  Check(NextAcpiGraphEndpoint(Forest^, Camera, First) = NoAcpiDataNode,
    'a path below an embedded package is skipped');
  Names := '';
  Node := NextAcpiDataSubnode(Forest^, Camera, NoAcpiDataNode, NoAcpiDataNode);
  while Node <> NoAcpiDataNode do
  begin
    Names := Names + Forest^.Nodes[Node].Name + ' ';
    Node := NextAcpiDataSubnode(Forest^, Camera, NoAcpiDataNode, Node);
  end;
  Check(Names = 'port@0 misc ', 'the camera''s data nodes, the empty one dropped (' + Names + ')');
  Node := NextAcpiDataSubnode(Forest^, Camera, NoAcpiDataNode, NoAcpiDataNode);
  Check(AcpiDataNodeInteger(Forest^, Node, 'reg', Number) and (Number = 0), 'a data node''s property');

  { Read once only. }
  Evaluations := 0;
  AddAcpiDeviceDataNodes(Forest^, Access, Camera);
  Check(Evaluations = 0, 'a device''s data nodes are added once');
  AddAcpiDeviceDataNodes(Forest^, Access, Lone);
  Check((Forest^.DeviceCount = 3) and (NextAcpiGraphEndpoint(Forest^, Lone, NoAcpiDataNode) = NoAcpiDataNode),
    'a device with no _DSD has no graph');
  ReleaseAcpiDataForest(Forest^);
  Check((Forest^.Count = 0) and (Forest^.DeviceCount = 0), 'released');
  Dispose(Forest);
end;

{ --- sound machines ----------------------------------------------------------------- }

var
  PresentIds: array of string;

function IdPresent(Context: Pointer; Id: PChar): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(PresentIds) do
    if PresentIds[Index] = Id then
      Exit(True);
  Result := False;
end;

function MachineOf(Table: TSoundMachineTable; const Ids: array of string; const Vendor: string = '';
  const Board: string = ''): string;
var
  Index: LongInt;
  System: TSoundMachineSystem;
  Match: TSoundMachineMatch;
begin
  SetLength(PresentIds, Length(Ids));
  for Index := 0 to High(Ids) do
    PresentIds[Index] := Ids[Index];
  System.Context := nil;
  System.Present := @IdPresent;
  System.SystemVendor := PChar(Vendor);
  System.BoardName := PChar(Board);
  if FindSoundMachine(Table, System, Match) then
    Result := string(Match.Machine^.DriverName) + '/' + string(Match.Id)
  else
    Result := '-';
end;

procedure CheckMachine(Table: TSoundMachineTable; const Ids: array of string; const Wanted: string;
  const Vendor: string = ''; const Board: string = '');
var
  Found: string;
begin
  Found := MachineOf(Table, Ids, Vendor, Board);
  Check(Found = Wanted, 'machine ' + Wanted + ' (found ' + Found + ')');
end;

procedure TestSoundMachines;
var
  Machine: PSoundMachine;
begin
  Check(SoundMachineTableOf($1022, $15E2, $01) = SoundMachineTableAmdAcp, 'ACP revision 01h');
  Check(SoundMachineTableOf($1022, $15E2, $6F) = SoundMachineTableAmdRembrandt, 'ACP revision 6Fh');
  Check(SoundMachineTableOf($1022, $15E2, $63) = SoundMachineTableAmdAcp63, 'ACP revision 63h');
  Check((SoundMachineTableOf($1022, $15E2, $70) = SoundMachineTableAmdAcp70) and
    (SoundMachineTableOf($1022, $15E2, $72) = SoundMachineTableAmdAcp70), 'ACP revisions 70h to 72h');
  Check(SoundMachineTableOf($1022, $15E2, $00) = SoundMachineTableNone, 'ACP revision 0');
  Check(SoundMachineTableOf($1022, $15E3, $63) = SoundMachineTableNone, 'another AMD function');
  Check(SoundMachineTableOf($8086, $5A98, 0) = SoundMachineTableIntelBroxton, 'Apollo Lake');
  Check(SoundMachineTableOf($8086, $3198, 0) = SoundMachineTableIntelGeminiLake, 'Gemini Lake');
  Check((SoundMachineTableOf($8086, $51C8, 0) = SoundMachineTableIntelAlderLake) and
    (SoundMachineTableOf($8086, $7AD0, 0) = SoundMachineTableIntelAlderLake) and
    (SoundMachineTableOf($8086, $54C8, 0) = SoundMachineTableIntelAlderLake), 'Alder Lake P, S and N');
  Check(SoundMachineTableOf($8086, $A0C8, 0) = SoundMachineTableNone, 'Tiger Lake is not in these tables');
  Check((SoundMachineCount(SoundMachineTableAmdAcp) = 5) and (SoundMachineCount(SoundMachineTableAmdRembrandt) = 3) and
    (SoundMachineCount(SoundMachineTableAmdAcp63) = 1) and (SoundMachineCount(SoundMachineTableAmdAcp70) = 1) and
    (SoundMachineCount(SoundMachineTableIntelBroxton) = 6) and
    (SoundMachineCount(SoundMachineTableIntelGeminiLake) = 5) and
    (SoundMachineCount(SoundMachineTableIntelAlderLake) = 12), 'the tables'' entries, as Linux''s');

  CheckMachine(SoundMachineTableAmdAcp, ['RTL5682', '10EC1019'], 'acp3xalc5682s1019/RTL5682');
  CheckMachine(SoundMachineTableAmdAcp, ['RTL5682', '10EC1019', 'MX98360A'], 'acp3xalc5682sm98360/RTL5682');
  CheckMachine(SoundMachineTableAmdAcp, ['10EC5682'], '-');
  CheckMachine(SoundMachineTableAmdAcp, ['AMDI1019'], 'renoir-acp/AMDI1019');
  CheckMachine(SoundMachineTableAmdRembrandt, ['10508825', 'MX98360A', 'AMDI0007'], 'rmb-nau8825-max/10508825');
  CheckMachine(SoundMachineTableAmdRembrandt, ['10508825', 'AMDI0007'], 'rembrandt-acp/AMDI0007');
  CheckMachine(SoundMachineTableAmdAcp63, ['AMDI0052'], 'acp63-acp/AMDI0052');
  CheckMachine(SoundMachineTableAmdAcp63, ['AMDI0029'], '-');
  CheckMachine(SoundMachineTableAmdAcp70, ['AMDI0029'], 'acp70-acp/AMDI0029');

  CheckMachine(SoundMachineTableIntelGeminiLake, ['RTL5682', 'MX98357A'], 'glk_rt5682_def/RTL5682');
  CheckMachine(SoundMachineTableIntelGeminiLake, ['RTL5682'], '-');
  CheckMachine(SoundMachineTableIntelGeminiLake, ['ESSX8326'], 'sof-essx8336/ESSX8326');
  CheckMachine(SoundMachineTableIntelGeminiLake, ['INT343A', 'DLGS7219', 'MX98357A'], 'glk_alc298s_i2s/INT343A');
  Machine := SoundMachineAt(SoundMachineTableIntelGeminiLake, 0);
  Check((string(Machine^.FirmwareFile) = 'intel/dsp_fw_glk.bin') and
    (string(Machine^.TopologyFile) = 'sof-glk-alc298.tplg'), 'glk_alc298s_i2s''s firmware and topology');

  CheckMachine(SoundMachineTableIntelAlderLake, ['10EC5682'], 'adl_rt5682_def/10EC5682');
  CheckMachine(SoundMachineTableIntelAlderLake, ['10EC5682', 'INTC10B0'], 'adl_rt5682_c1_h02/10EC5682');
  CheckMachine(SoundMachineTableIntelAlderLake, ['RTL5682', 'MX98357A'], 'adl_mx98357_rt5682/RTL5682');
  CheckMachine(SoundMachineTableIntelAlderLake, ['10508825'], 'adl_nau8825_def/10508825');
  CheckMachine(SoundMachineTableIntelAlderLake, ['10508825', 'RTL1019'], 'adl_rt1019p_8825/10508825');
  CheckMachine(SoundMachineTableIntelAlderLake, ['ESSX8336'], 'sof-essx8336/ESSX8336');
  CheckMachine(SoundMachineTableIntelAlderLake, ['ESSX8316', 'INTC10B0'], 'adl_es83x6_c1_h02/ESSX8316');
  CheckMachine(SoundMachineTableIntelAlderLake, ['CSC3541'], 'adl_cs35l41/CSC3541');
  CheckMachine(SoundMachineTableIntelAlderLake, ['INTC10B0'], 'adl_lt6911_hdmi_ssp/INTC10B0');
  CheckMachine(SoundMachineTableIntelAlderLake, ['10EC5650'], 'adl_rt5682_def/10EC5650');
  CheckMachine(SoundMachineTableIntelAlderLake, [], '-');

  CheckMachine(SoundMachineTableIntelBroxton, ['INT34C3'], 'bxt_tdf8532/INT34C3', 'Acme', 'Board');
  CheckMachine(SoundMachineTableIntelBroxton, ['INT34C3'], '-', 'Intel Corp.', 'Apollolake RVP1A');
  CheckMachine(SoundMachineTableIntelBroxton, ['INT34C3'], 'bxt_tdf8532/INT34C3', 'Intel Corp.', 'Other board');
  CheckMachine(SoundMachineTableIntelBroxton, ['DLGS7219', 'MX98357A'], 'bxt_da7219_mx98357a/DLGS7219');
  CheckMachine(SoundMachineTableIntelBroxton, ['104C5122'], 'sof_pcm512x/104C5122');
  Check(MachineOf(SoundMachineTableNone, ['AMDI0052']) = '-', 'no table, no machine');
end;

begin
  AmlHost.Allocate := @HostAllocate;
  AmlHost.Free := @HostFree;
  TestAcpiGraph;
  TestSoundMachines;
  if Failures > 0 then
  begin
    WriteLn('FIRMWARE DESCRIPTION TEST FAILED: ', Failures, ' of ', Checks, ' checks');
    Halt(1);
  end;
  WriteLn('FIRMWARE DESCRIPTION TEST PASSED: ', Checks, ' checks');
end.
