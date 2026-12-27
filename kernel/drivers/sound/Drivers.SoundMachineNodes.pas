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
  The sound machine an audio controller's table finds (Drivers.
  SoundMachines) as a composite node, "composite:sound-machine": its
  parts the controller, the codec whose ACPI device matched and each
  codec the entry's quirk asked for, as Linux's machine device
  (platform_device_register_data with the entry's drv_name) stands for
  the board's card. Properties: machine.driver (drv_name),
  machine.table, machine.firmware (fw_filename) and machine.topology
  (sof_tplg_filename) where the entry has them.

  A description only: the codecs' and the machine's drivers (ASoC's
  I2S/TDM side) are not built, so the composite shows what the board
  is and waits for a driver. Passive level.
}
unit Drivers.SoundMachineNodes;

{$mode objfpc}

interface

uses
  Io.Pci,
  Io.DeviceNodes;

{ Registers Controller's machine, if its table finds one; False if none. }
function RegisterSoundMachine(Controller: PDeviceNode; Pci: PPciDevice): Boolean;

implementation

uses
  Runtime.Text,
  Io.TextBuffers,
  Io.AcpiMatching,
  Io.DeviceComposites,
  Firmware.ReportTables,
  Firmware.SmbiosStrings,
  Abi.SystemCalls,
  Drivers.SoundMachines,
  Debug.Output;

const
  SoundMachineKind = 'sound-machine';

function NodeHasAcpiId(Node: PDeviceNode; Id: PChar): Boolean;
begin
  Result := (Node <> nil) and (Node^.State <> DeviceStateRemoved) and Node^.Acpi.Present and
    AcpiIdentityHasId(Node^.Acpi, Id);
end;

function AcpiIdPresent(Context: Pointer; Id: PChar): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to DeviceNodeCount - 1 do
    if NodeHasAcpiId(DeviceNodeAt(Index), Id) then
      Exit(True);
  Result := False;
end;

{ A part: the node with the ACPI id Argument points to. }
function IsCodecOfMachine(Node: PDeviceNode; Argument: QWord): Boolean;
begin
  Result := NodeHasAcpiId(Node, PChar(PtrUInt(Argument)));
end;

function RegisterSoundMachine(Controller: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Table: TSoundMachineTable;
  System: TSoundMachineSystem;
  Header: TAbiSmbiosTables;
  Smbios: PByte;
  Vendor: array[0..63] of Char;
  Board: array[0..63] of Char;
  Match: TSoundMachineMatch;
  Description: TCompositeDescription;
  Location: array[0..DeviceLocationLength - 1] of Char;
  Name: array[0..DeviceNameTextLength - 1] of Char;
  Index: LongInt;
  Composite: PDeviceNode;
begin
  Result := False;
  Table := SoundMachineTableOf(Pci^.VendorId, Pci^.DeviceId, Pci^.Revision);
  if Table = SoundMachineTableNone then
    Exit;
  System.Context := nil;
  System.Present := @AcpiIdPresent;
  Vendor[0] := #0;
  Board[0] := #0;
  Smbios := ReportedSmbiosTable(Header);
  if Smbios <> nil then
  begin
    FindSmbiosString(Smbios, Header.TableLength, SmbiosTypeSystem, SmbiosManufacturerField, @Vendor[0], SizeOf(Vendor));
    FindSmbiosString(Smbios, Header.TableLength, SmbiosTypeBoard, SmbiosProductNameField, @Board[0], SizeOf(Board));
  end;
  System.SystemVendor := @Vendor[0];
  System.BoardName := @Board[0];
  if not FindSoundMachine(Table, System, Match) then
    Exit;
  Location[0] := #0;
  AppendText(@Location[0], SizeOf(Location), @Controller^.Location[0]);
  AppendText(@Location[0], SizeOf(Location), '/machine');
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'Sound machine ');
  AppendText(@Name[0], SizeOf(Name), Match.Machine^.DriverName);
  InitializeCompositeDescription(Description, SoundMachineKind, @Location[0], @Name[0], Controller);
  AddCompositePart(Description, 'controller', 'the audio controller', True, Controller, nil, 0);
  AddCompositePart(Description, 'codec', Match.Id, True, nil, @IsCodecOfMachine, QWord(PtrUInt(Match.Id)));
  if Match.Machine^.Quirk = SoundMachineCodecList then
    for Index := 0 to MaximumMachineQuirkCodecs - 1 do
      if Match.Machine^.QuirkCodecs[Index] <> nil then
        AddCompositePart(Description, 'amplifier', Match.Machine^.QuirkCodecs[Index], True, nil, @IsCodecOfMachine,
          QWord(PtrUInt(Match.Machine^.QuirkCodecs[Index])));
  Composite := RegisterCompositeNode(Description);
  if Composite = nil then
    Exit;
  SetNodeTextProperty(Composite, 'machine.driver', Match.Machine^.DriverName);
  SetNodeTextProperty(Composite, 'machine.table', SoundMachineTableName(Table));
  if Match.Machine^.FirmwareFile <> nil then
    SetNodeTextProperty(Composite, 'machine.firmware', Match.Machine^.FirmwareFile);
  if Match.Machine^.TopologyFile <> nil then
    SetNodeTextProperty(Composite, 'machine.topology', Match.Machine^.TopologyFile);
  DebugBeginMessage;
  DebugWrite('[sound] machine ');
  DebugWrite(Match.Machine^.DriverName);
  DebugWrite(' (');
  DebugWrite(Match.Id);
  DebugWrite(', ');
  DebugWrite(SoundMachineTableName(Table));
  DebugWriteLine(')');
  DebugEndMessage;
  Result := True;
end;

end.
