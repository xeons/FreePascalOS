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
  The commands the Intel driver sends on the AX210's firmware 89 (MLD
  API), against the versions that firmware lists in its command-version
  table (IWL_UCODE_TLV_FW_CMD_VERSIONS): each must be one the driver's
  encoder writes, at the size iwlwifi gives that version
  (WirelessTest.IntelLayouts.inc). A command missing from the table is
  taken at the version iwlwifi assumes then (iwl_fw_lookup_cmd_ver's
  default). The first join on the Framework Laptop 16 stopped the
  firmware with RLC_CONFIG sent 24 bytes long where version 2 is 32.
}
unit WirelessTest.IntelCommandVersions;

{$mode objfpc}{$H+}

interface

procedure TestIntelCommandVersions(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  IntelWireless.Commands,
  IntelWireless.LegacyCommands,
  IntelWireless.FirmwareFile;

{$i WirelessTest.IntelLayouts.inc}

type
  TCommandRange = record
    Group, Command: Byte;
    Name: string;
    Default, Lowest, Highest: Integer;
  end;

const
  { What the driver's encoders handle (Lowest..Highest), and the
    version iwlwifi takes when the firmware does not say (Default). }
  JoinCommands: array[0..13] of TCommandRange = (
    (Group: GroupLong; Command: CommandPhyContext; Name: 'PHY_CONTEXT_CMD'; Default: 1; Lowest: 1; Highest: 4),
    (Group: GroupDataPath; Command: CommandRlcConfig; Name: 'RLC_CONFIG_CMD'; Default: 0; Lowest: 0; Highest: 99),
    (Group: GroupMacConfiguration; Command: CommandMacConfig; Name: 'MAC_CONFIG_CMD'; Default: 1; Lowest: 1;
      Highest: 3),
    (Group: GroupMacConfiguration; Command: CommandLinkConfig; Name: 'LINK_CONFIG_CMD'; Default: 1; Lowest: 1;
      Highest: 4),
    (Group: GroupMacConfiguration; Command: CommandStaConfig; Name: 'STA_CONFIG_CMD'; Default: 0; Lowest: 0;
      Highest: 1),
    (Group: GroupMacConfiguration; Command: CommandStaRemove; Name: 'STA_REMOVE_CMD'; Default: 1; Lowest: 1;
      Highest: 1),
    (Group: GroupMacConfiguration; Command: CommandSessionProtection; Name: 'SESSION_PROTECTION_CMD'; Default: 1;
      Lowest: 1; Highest: 2),
    (Group: GroupDataPath; Command: CommandScdQueueConfig; Name: 'SCD_QUEUE_CONFIG_CMD'; Default: 3; Lowest: 3;
      Highest: 3),
    (Group: GroupDataPath; Command: CommandTlcConfig; Name: 'TLC_MNG_CONFIG_CMD'; Default: 4; Lowest: 3;
      Highest: 4),
    (Group: GroupDataPath; Command: CommandSecurityKey; Name: 'SEC_KEY_CMD'; Default: 1; Lowest: 1; Highest: 1),
    (Group: GroupDataPath; Command: CommandRxBaidAllocation; Name: 'RX_BAID_ALLOCATION_CONFIG_CMD'; Default: 1;
      Lowest: 1; Highest: 2),
    (Group: GroupLong; Command: CommandMacPowerTable; Name: 'MAC_PM_POWER_TABLE'; Default: 1; Lowest: 1;
      Highest: 1),
    (Group: GroupLong; Command: CommandTransmit; Name: 'TX_CMD'; Default: 10; Lowest: 10; Highest: 11),
    (Group: GroupLong; Command: CommandScanRequest; Name: 'SCAN_REQ_UMAC'; Default: 17; Lowest: 14; Highest: 17));

procedure TestRlcConfig;
var
  Buffer: TCommandBuffer;
begin
  FillChar(Buffer, SizeOf(Buffer), $EE);
  Check(EncodeRlcConfig(@Buffer[0], 0, 3) = IwlSize_iwl_rlc_config_cmd, 'RLC_CONFIG v2 is ' +
    IntToStr(IwlSize_iwl_rlc_config_cmd) + ' bytes (iwl_rlc_config_cmd)');
  Check((Buffer[IwlAt_iwl_rlc_config_cmd_sad] = 0) and (Buffer[IwlAt_iwl_rlc_config_cmd_flags] = 0) and
    (Buffer[IwlSize_iwl_rlc_config_cmd - 1] = 0), 'RLC_CONFIG: no antenna diversity, the rest cleared');
  Check(Buffer[IwlAt_iwl_rlc_config_cmd_rlc_rx_chain_info] <> 0, 'RLC_CONFIG: the receive chains at rlc.rx_chain_info');
  Check(not RlcConfigWanted(0) and not RlcConfigWanted(1), 'no RLC_CONFIG before version 2 (the chains go in the PHY context)');
  Check(RlcConfigWanted(2), 'RLC_CONFIG version 2 is sent');
  Check(not RlcConfigWanted(3), 'no RLC_CONFIG from version 3 (the firmware chooses the chains)');
end;

procedure TestFirmwareVersions(const Folder: string);
var
  Path: string;
  Stream: TFileStream;
  Data: array of Byte;
  Image: ^TFirmwareImage;
  Index, Version: Integer;
  Entry: TCommandRange;
begin
  Path := IncludeTrailingPathDelimiter(Folder) + 'intel/iwlwifi/iwlwifi-ty-a0-gf-a0-89.ucode';
  if not FileExists(Path) then
  begin
    WriteLn('note: ', Path, ' is not there; the command version checks are skipped');
    Exit;
  end;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  New(Image);
  FillChar(Image^, SizeOf(Image^), 0);
  ParseFirmwareFile(@Data[0], Length(Data), Image^);
  Check(Image^.Valid and (Image^.CommandVersionCount > 100), 'ty-a0-gf-a0-89: its command version table');
  for Index := 0 to High(JoinCommands) do
  begin
    Entry := JoinCommands[Index];
    Version := CommandVersion(Image^, Entry.Group, Entry.Command, Entry.Default);
    Check((Version >= Entry.Lowest) and (Version <= Entry.Highest), Format('ty-a0-gf-a0-89: %s version %d is one ' +
      'the driver writes (%d-%d)', [Entry.Name, Version, Entry.Lowest, Entry.Highest]));
  end;
  Version := CommandVersion(Image^, GroupDataPath, CommandRlcConfig, 0);
  Check((Version = 2) and RlcConfigWanted(Version), 'ty-a0-gf-a0-89: RLC_CONFIG version 2, sent after the PHY context');
  Check(CommandVersion(Image^, GroupLong, CommandPhyContext, 1) = 4, 'ty-a0-gf-a0-89: PHY_CONTEXT version 4');
  Dispose(Image);
end;

procedure TestIntelCommandVersions(const Folder: string);
begin
  TestRlcConfig;
  TestFirmwareVersions(Folder);
end;

end.
