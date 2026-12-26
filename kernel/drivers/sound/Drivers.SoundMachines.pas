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
  Sound machine tables: which board-level sound card (an ASoC machine
  driver in Linux) an audio DSP's I2S/TDM links make, found from the
  ACPI devices of its codecs and amplifiers, as Linux 7.3.7's
  snd_soc_acpi_find_machine (sound/soc/soc-acpi.c) walks a controller's
  table:

  - an entry matches when its id, or one of its comp_ids (the id then
    becoming that one), is an ACPI device that is there
    (snd_soc_acpi_id_present, acpi_dev_present on _HID and _CID);
  - with snd_soc_acpi_codec_list as its quirk, every codec of its
    quirk_data must be there too, else the entry is passed over; with
    apl_quirk (bxt_tdf8532), not on Intel's Apollo Lake RVP1A board
    (DMI system vendor "Intel Corp.", board "Apollolake RVP1A");
  - the first entry that matches is the machine.

  The tables (each entry's id, comp_ids, drv_name, fw_filename,
  sof_tplg_filename and quirk codecs as Linux has them):
  - AMD's ACP (1022:15E2) by its PCI revision as acp-pci.c picks them:
    01h snd_soc_acpi_amd_acp_machines, 6Fh snd_soc_acpi_amd_rmb_acp_
    machines, 63h snd_soc_acpi_amd_acp63_acp_machines, 70h to 72h
    snd_soc_acpi_amd_acp70_acp_machines (amd-acpi-mach.c);
  - Intel's audio DSPs by PCI device as the SOF PCI drivers pick them:
    Broxton/Apollo Lake 5A98h (pci-apl.c, snd_soc_acpi_intel_bxt_
    machines), Gemini Lake 3198h (glk), Alder Lake 7AD0h, 51C8h, 51C9h,
    51CCh, 51CDh and 54C8h (pci-tgl.c, snd_soc_acpi_intel_adl_machines;
    its SoundWire alt_machines are not I2S machines and not here).

  What ACPI knows of the parts only (no DSP, no topology): which of
  Linux's AMD ACP drivers takes the function (snd_amd_acp_find_config's
  DMI and ACPI flags) is the caller's.

  Plain Pascal, built by the host test.
}
unit Drivers.SoundMachines;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumMachineIds = 3;
  MaximumMachineQuirkCodecs = 3;

type
  TSoundMachineQuirk = (SoundMachineNoQuirk, SoundMachineCodecList, SoundMachineApolloLakeQuirk);

  PSoundMachine = ^TSoundMachine;
  TSoundMachine = record
    { id, or comp_ids (Ids[0] nil when the entry has comp_ids). }
    Id: PChar;
    CompatibleIds: array[0..MaximumMachineIds - 1] of PChar;
    DriverName: PChar;
    FirmwareFile: PChar;
    TopologyFile: PChar;
    Quirk: TSoundMachineQuirk;
    QuirkCodecs: array[0..MaximumMachineQuirkCodecs - 1] of PChar;
  end;

  TSoundMachineTable = (SoundMachineTableNone, SoundMachineTableAmdAcp, SoundMachineTableAmdRembrandt,
    SoundMachineTableAmdAcp63, SoundMachineTableAmdAcp70, SoundMachineTableIntelBroxton,
    SoundMachineTableIntelGeminiLake, SoundMachineTableIntelAlderLake);

  { An ACPI device with Id as its _HID or a _CID is there. }
  TSoundMachineIdPresent = function(Context: Pointer; Id: PChar): Boolean;

  TSoundMachineSystem = record
    Context: Pointer;
    Present: TSoundMachineIdPresent;
    { DMI's system vendor and board name, for apl_quirk. }
    SystemVendor: PChar;
    BoardName: PChar;
  end;

  TSoundMachineMatch = record
    Machine: PSoundMachine;
    { The id that matched (one of comp_ids for such an entry). }
    Id: PChar;
  end;

{ The table of a PCI audio function, SoundMachineTableNone if none. }
function SoundMachineTableOf(VendorId, DeviceId: Word; Revision: Byte): TSoundMachineTable;
function SoundMachineTableName(Table: TSoundMachineTable): PChar;
function SoundMachineCount(Table: TSoundMachineTable): LongInt;
function SoundMachineAt(Table: TSoundMachineTable; Index: LongInt): PSoundMachine;
{ snd_soc_acpi_find_machine. }
function FindSoundMachine(Table: TSoundMachineTable; constref System: TSoundMachineSystem;
  out Match: TSoundMachineMatch): Boolean;

implementation

const
  { The firmware files the SST (non-SOF) driver would load. }
  GlkFirmware = 'intel/dsp_fw_glk.bin';
  BxtFirmware = 'intel/dsp_fw_bxtn.bin';

  AmdAcpMachines: array[0..4] of TSoundMachine = (
    (Id: '10EC5682'; CompatibleIds: (nil, nil, nil); DriverName: 'acp3xalc56821019'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineCodecList; QuirkCodecs: ('10EC1019', nil, nil)),
    (Id: 'RTL5682'; CompatibleIds: (nil, nil, nil); DriverName: 'acp3xalc5682sm98360'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineCodecList; QuirkCodecs: ('MX98360A', nil, nil)),
    (Id: 'RTL5682'; CompatibleIds: (nil, nil, nil); DriverName: 'acp3xalc5682s1019'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineCodecList; QuirkCodecs: ('10EC1019', nil, nil)),
    (Id: 'AMDI1019'; CompatibleIds: (nil, nil, nil); DriverName: 'renoir-acp'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: 'ESSX8336'; CompatibleIds: (nil, nil, nil); DriverName: 'acp3x-es83xx'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)));

  AmdRembrandtMachines: array[0..2] of TSoundMachine = (
    (Id: '10508825'; CompatibleIds: (nil, nil, nil); DriverName: 'rmb-nau8825-max'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineCodecList; QuirkCodecs: ('MX98360A', nil, nil)),
    (Id: 'AMDI0007'; CompatibleIds: (nil, nil, nil); DriverName: 'rembrandt-acp'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: 'RTL5682'; CompatibleIds: (nil, nil, nil); DriverName: 'rmb-rt5682s-rt1019'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineCodecList; QuirkCodecs: ('10EC1019', nil, nil)));

  AmdAcp63Machines: array[0..0] of TSoundMachine = (
    (Id: 'AMDI0052'; CompatibleIds: (nil, nil, nil); DriverName: 'acp63-acp'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)));

  AmdAcp70Machines: array[0..0] of TSoundMachine = (
    (Id: 'AMDI0029'; CompatibleIds: (nil, nil, nil); DriverName: 'acp70-acp'; FirmwareFile: nil;
     TopologyFile: nil; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)));

  BroxtonMachines: array[0..5] of TSoundMachine = (
    (Id: 'INT343A'; CompatibleIds: (nil, nil, nil); DriverName: 'bxt_alc298s_i2s'; FirmwareFile: BxtFirmware;
     TopologyFile: 'sof-apl-rt298.tplg'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: 'DLGS7219'; CompatibleIds: (nil, nil, nil); DriverName: 'bxt_da7219_mx98357a'; FirmwareFile: BxtFirmware;
     TopologyFile: 'sof-apl-da7219.tplg'; Quirk: SoundMachineCodecList; QuirkCodecs: ('MX98357A', nil, nil)),
    (Id: '104C5122'; CompatibleIds: (nil, nil, nil); DriverName: 'sof_pcm512x'; FirmwareFile: nil;
     TopologyFile: 'sof-apl-pcm512x.tplg'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: '1AEC8804'; CompatibleIds: (nil, nil, nil); DriverName: 'sof-wm8804'; FirmwareFile: nil;
     TopologyFile: 'sof-apl-wm8804.tplg'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: 'INT34C3'; CompatibleIds: (nil, nil, nil); DriverName: 'bxt_tdf8532'; FirmwareFile: nil;
     TopologyFile: 'sof-apl-tdf8532.tplg'; Quirk: SoundMachineApolloLakeQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: nil; CompatibleIds: ('ESSX8316', 'ESSX8326', 'ESSX8336'); DriverName: 'sof-essx8336'; FirmwareFile: nil;
     TopologyFile: 'sof-apl-es8336'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)));

  GeminiLakeMachines: array[0..4] of TSoundMachine = (
    (Id: 'INT343A'; CompatibleIds: (nil, nil, nil); DriverName: 'glk_alc298s_i2s'; FirmwareFile: GlkFirmware;
     TopologyFile: 'sof-glk-alc298.tplg'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: 'DLGS7219'; CompatibleIds: (nil, nil, nil); DriverName: 'glk_da7219_def'; FirmwareFile: GlkFirmware;
     TopologyFile: 'sof-glk-da7219.tplg'; Quirk: SoundMachineCodecList; QuirkCodecs: ('MX98357A', nil, nil)),
    (Id: nil; CompatibleIds: ('10EC5682', 'RTL5682', nil); DriverName: 'glk_rt5682_def'; FirmwareFile: GlkFirmware;
     TopologyFile: 'sof-glk-rt5682.tplg'; Quirk: SoundMachineCodecList; QuirkCodecs: ('MX98357A', nil, nil)),
    (Id: '10134242'; CompatibleIds: (nil, nil, nil); DriverName: 'glk_cs4242_mx98357a'; FirmwareFile: GlkFirmware;
     TopologyFile: 'sof-glk-cs42l42.tplg'; Quirk: SoundMachineCodecList; QuirkCodecs: ('MX98357A', nil, nil)),
    (Id: nil; CompatibleIds: ('ESSX8316', 'ESSX8326', 'ESSX8336'); DriverName: 'sof-essx8336'; FirmwareFile: nil;
     TopologyFile: 'sof-glk-es8336'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)));

  AlderLakeMachines: array[0..11] of TSoundMachine = (
    (Id: nil; CompatibleIds: ('10EC5682', 'RTL5682', nil); DriverName: 'adl_mx98357_rt5682'; FirmwareFile: nil;
     TopologyFile: 'sof-adl-max98357a-rt5682.tplg'; Quirk: SoundMachineCodecList; QuirkCodecs: ('MX98357A', nil, nil)),
    (Id: '10508825'; CompatibleIds: (nil, nil, nil); DriverName: 'adl_rt1019p_8825'; FirmwareFile: nil;
     TopologyFile: 'sof-adl-rt1019-nau8825.tplg'; Quirk: SoundMachineCodecList; QuirkCodecs: ('RTL1019', nil, nil)),
    (Id: nil; CompatibleIds: ('10EC5682', 'RTL5682', nil); DriverName: 'adl_rt5682_c1_h02'; FirmwareFile: nil;
     TopologyFile: 'sof-adl-rt5682-ssp1-hdmi-ssp02.tplg'; Quirk: SoundMachineCodecList;
     QuirkCodecs: ('INTC10B0', nil, nil)),
    (Id: nil; CompatibleIds: ('ESSX8316', 'ESSX8326', 'ESSX8336'); DriverName: 'adl_es83x6_c1_h02'; FirmwareFile: nil;
     TopologyFile: 'sof-adl-es83x6-ssp1-hdmi-ssp02.tplg'; Quirk: SoundMachineCodecList;
     QuirkCodecs: ('INTC10B0', nil, nil)),
    (Id: nil; CompatibleIds: ('ESSX8316', 'ESSX8326', 'ESSX8336'); DriverName: 'sof-essx8336'; FirmwareFile: nil;
     TopologyFile: 'sof-adl-es8336'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: '10134242'; CompatibleIds: (nil, nil, nil); DriverName: 'adl_cs42l42_def'; FirmwareFile: nil;
     TopologyFile: 'sof-adl'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: 'DLGS7219'; CompatibleIds: (nil, nil, nil); DriverName: 'adl_da7219_def'; FirmwareFile: nil;
     TopologyFile: 'sof-adl'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: '10508825'; CompatibleIds: (nil, nil, nil); DriverName: 'adl_nau8825_def'; FirmwareFile: nil;
     TopologyFile: 'sof-adl'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: '10EC5650'; CompatibleIds: (nil, nil, nil); DriverName: 'adl_rt5682_def'; FirmwareFile: nil;
     TopologyFile: 'sof-adl'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: nil; CompatibleIds: ('10EC5682', 'RTL5682', nil); DriverName: 'adl_rt5682_def'; FirmwareFile: nil;
     TopologyFile: 'sof-adl'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: 'CSC3541'; CompatibleIds: (nil, nil, nil); DriverName: 'adl_cs35l41'; FirmwareFile: nil;
     TopologyFile: 'sof-adl-cs35l41.tplg'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)),
    (Id: 'INTC10B0'; CompatibleIds: (nil, nil, nil); DriverName: 'adl_lt6911_hdmi_ssp'; FirmwareFile: nil;
     TopologyFile: 'sof-adl-nocodec-hdmi-ssp02.tplg'; Quirk: SoundMachineNoQuirk; QuirkCodecs: (nil, nil, nil)));

  AmdVendor = $1022;
  IntelVendor = $8086;
  AcpDevice = $15E2;

function SoundMachineTableOf(VendorId, DeviceId: Word; Revision: Byte): TSoundMachineTable;
begin
  Result := SoundMachineTableNone;
  if (VendorId = AmdVendor) and (DeviceId = AcpDevice) then
    case Revision of
      $01: Result := SoundMachineTableAmdAcp;
      $6F: Result := SoundMachineTableAmdRembrandt;
      $63: Result := SoundMachineTableAmdAcp63;
      $70, $71, $72: Result := SoundMachineTableAmdAcp70;
    end
  else if VendorId = IntelVendor then
    case DeviceId of
      $5A98: Result := SoundMachineTableIntelBroxton;
      $3198: Result := SoundMachineTableIntelGeminiLake;
      $7AD0, $51C8, $51C9, $51CC, $51CD, $54C8: Result := SoundMachineTableIntelAlderLake;
    end;
end;

function SoundMachineTableName(Table: TSoundMachineTable): PChar;
begin
  case Table of
    SoundMachineTableAmdAcp: Result := 'snd_soc_acpi_amd_acp_machines';
    SoundMachineTableAmdRembrandt: Result := 'snd_soc_acpi_amd_rmb_acp_machines';
    SoundMachineTableAmdAcp63: Result := 'snd_soc_acpi_amd_acp63_acp_machines';
    SoundMachineTableAmdAcp70: Result := 'snd_soc_acpi_amd_acp70_acp_machines';
    SoundMachineTableIntelBroxton: Result := 'snd_soc_acpi_intel_bxt_machines';
    SoundMachineTableIntelGeminiLake: Result := 'snd_soc_acpi_intel_glk_machines';
    SoundMachineTableIntelAlderLake: Result := 'snd_soc_acpi_intel_adl_machines';
  else
    Result := '';
  end;
end;

function SoundMachineCount(Table: TSoundMachineTable): LongInt;
begin
  case Table of
    SoundMachineTableAmdAcp: Result := Length(AmdAcpMachines);
    SoundMachineTableAmdRembrandt: Result := Length(AmdRembrandtMachines);
    SoundMachineTableAmdAcp63: Result := Length(AmdAcp63Machines);
    SoundMachineTableAmdAcp70: Result := Length(AmdAcp70Machines);
    SoundMachineTableIntelBroxton: Result := Length(BroxtonMachines);
    SoundMachineTableIntelGeminiLake: Result := Length(GeminiLakeMachines);
    SoundMachineTableIntelAlderLake: Result := Length(AlderLakeMachines);
  else
    Result := 0;
  end;
end;

function SoundMachineAt(Table: TSoundMachineTable; Index: LongInt): PSoundMachine;
begin
  Result := nil;
  if (Index < 0) or (Index >= SoundMachineCount(Table)) then
    Exit;
  case Table of
    SoundMachineTableAmdAcp: Result := @AmdAcpMachines[Index];
    SoundMachineTableAmdRembrandt: Result := @AmdRembrandtMachines[Index];
    SoundMachineTableAmdAcp63: Result := @AmdAcp63Machines[Index];
    SoundMachineTableAmdAcp70: Result := @AmdAcp70Machines[Index];
    SoundMachineTableIntelBroxton: Result := @BroxtonMachines[Index];
    SoundMachineTableIntelGeminiLake: Result := @GeminiLakeMachines[Index];
    SoundMachineTableIntelAlderLake: Result := @AlderLakeMachines[Index];
  end;
end;

{ strstr, as DMI_MATCH compares. }
function Contains(Text, Part: PChar): Boolean;
var
  Start: LongInt;
  Index: LongInt;
begin
  Result := False;
  if (Text = nil) or (Part = nil) then
    Exit;
  Start := 0;
  while Text[Start] <> #0 do
  begin
    Index := 0;
    while (Part[Index] <> #0) and (Text[Start + Index] = Part[Index]) do
      Inc(Index);
    if Part[Index] = #0 then
      Exit(True);
    Inc(Start);
  end;
  Result := Part[0] = #0;
end;

{ snd_soc_acpi_id_present. }
function IdPresent(Machine: PSoundMachine; constref System: TSoundMachineSystem; out Id: PChar): Boolean;
var
  Index: LongInt;
begin
  Id := nil;
  if (Machine^.Id <> nil) and System.Present(System.Context, Machine^.Id) then
  begin
    Id := Machine^.Id;
    Exit(True);
  end;
  for Index := 0 to MaximumMachineIds - 1 do
    if (Machine^.CompatibleIds[Index] <> nil) and System.Present(System.Context, Machine^.CompatibleIds[Index]) then
    begin
      Id := Machine^.CompatibleIds[Index];
      Exit(True);
    end;
  Result := False;
end;

{ The entry's machine_quirk lets it stand. }
function QuirkAllows(Machine: PSoundMachine; constref System: TSoundMachineSystem): Boolean;
var
  Index: LongInt;
begin
  Result := True;
  case Machine^.Quirk of
    SoundMachineCodecList:
      for Index := 0 to MaximumMachineQuirkCodecs - 1 do
        if (Machine^.QuirkCodecs[Index] <> nil) and not System.Present(System.Context, Machine^.QuirkCodecs[Index]) then
          Exit(False);
    SoundMachineApolloLakeQuirk:
      Result := not (Contains(System.SystemVendor, 'Intel Corp.') and Contains(System.BoardName, 'Apollolake RVP1A'));
  end;
end;

function FindSoundMachine(Table: TSoundMachineTable; constref System: TSoundMachineSystem;
  out Match: TSoundMachineMatch): Boolean;
var
  Index: LongInt;
  Machine: PSoundMachine;
  Id: PChar;
begin
  Match.Machine := nil;
  Match.Id := nil;
  for Index := 0 to SoundMachineCount(Table) - 1 do
  begin
    Machine := SoundMachineAt(Table, Index);
    if IdPresent(Machine, System, Id) and QuirkAllows(Machine, System) then
    begin
      Match.Machine := Machine;
      Match.Id := Id;
      Exit(True);
    end;
  end;
  Result := False;
end;

end.
