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
  The MediaTek driver's country and power commands: the CLC tables of
  linux-firmware's RAM code files (the region, the records, the power
  table chosen by encapsulation, a country's rules), SET_CLC against
  __mt7921_mcu_set_clc's layout, the CLC answer and the UNII bands it
  rules out, and SET_RATE_TX_POWER's batches (mt76's channel lists, the
  161 limits of mt76_connac_mcu_build_sku, the last-message marker, the
  limit from a regulatory maximum).
}
unit WirelessTest.MediatekPower;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestMediatekPower(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  MediatekWireless.FirmwareFile,
  MediatekWireless.Messages,
  MediatekWireless.PowerTables;

{$i WirelessTest.MediatekLayouts.inc}

var
  Buffer: array[0..4095] of Byte;

procedure TestLayouts;
begin
  Check(ClcHeaderBytes = MtkSize_mt7921_clc, 'mt7921_clc''s header');
  Check(ClcRuleHeaderBytes = MtkSize_mt7921_clc_rule, 'mt7921_clc_rule''s header');
  Check(ClcRequestBytes = MtkSize_mt7921_mcu_set_clc_req, '__mt7921_mcu_set_clc''s request');
  Check(SkuLimitBytes = MtkSize_mt76_connac_sku_tlv - MtkAt_mt76_connac_sku_tlv_pwr_limit, 'MT_SKU_POWER_LIMIT');
  Check(SkuEntryBytes = MtkSize_mt76_connac_sku_tlv, 'mt76_connac_sku_tlv');
  Check(RatePowerHeaderBytes = MtkSize_mt76_connac_tx_power_limit_tlv, 'mt76_connac_tx_power_limit_tlv');
  Check(MtkAt_mt76_connac2_fw_region_type = 25, 'the region type the RAM code parser reads');
end;

procedure TestClc(const Folder: string; const Name: string; ExpectTwoPowerTables: Boolean);
var
  Stream: TMemoryStream;
  Firmware: TMediatekFirmware;
  Offset, Length, Position: LongWord;
  Tables, Other: TClcTables;
  Rule: PByte;
  Rules, Size: Integer;
begin
  if not FileExists(Folder + '/mediatek/' + Name) then
  begin
    WriteLn('SKIP ', Name, ' (not in ', Folder, ')');
    Exit;
  end;
  Stream := TMemoryStream.Create;
  try
    Stream.LoadFromFile(Folder + '/mediatek/' + Name);
    Check(ParseMediatekRam(Stream.Memory, Stream.Size, Firmware), Name + ' parses');
    Check(FindClcRegion(Firmware, Offset, Length), Name + ' carries CLC tables (a region of type 2 not downloaded)');
    if Length = 0 then
      Exit;
    Check(ParseClcTables(PByte(Stream.Memory) + Offset, Length, 0, Tables) and (Tables.Records[ClcPower] <> nil),
      Name + ': the CLC records walk, a power table for encapsulation 0');
    if ExpectTwoPowerTables then
    begin
      Check(ParseClcTables(PByte(Stream.Memory) + Offset, Length, 1, Other) and
        (Other.Records[ClcPower] <> Tables.Records[ClcPower]) and ((Other.Records[ClcPower][7] and 1) = 1),
        Name + ': encapsulation 1 takes the other power table');
      Check(Tables.Records[ClcRegulatory] <> nil, Name + ': the regulatory record (kept, not sent)');
    end;
    Rules := 0;
    Position := 0;
    while NextClcRule(Tables, ClcPower, Position, 'U', 'S', Rule) do
    begin
      Inc(Rules);
      if Rules = 1 then
      begin
        FillChar(Buffer, SizeOf(Buffer), 0);
        Size := BuildClcCommand(@Buffer[0], SizeOf(Buffer), ClcPower, EnvironmentAny, ClcCapabilityEvent, 0, Rule);
        Check(Size = ClcRequestBytes + GetWord(Rule, MtkAt_mt7921_clc_rule_len), Name + ': SET_CLC carries the rule''s data');
        Check((Buffer[MtkAt_mt7921_mcu_set_clc_req_ver] = 1) and
          (GetWord(@Buffer[0], MtkAt_mt7921_mcu_set_clc_req_len) = Size) and
          (Buffer[MtkAt_mt7921_mcu_set_clc_req_idx] = ClcPower) and
          (Buffer[MtkAt_mt7921_mcu_set_clc_req_cap] = ClcCapabilityEvent) and
          (Buffer[MtkAt_mt7921_mcu_set_clc_req_alpha2] = Ord('U')) and
          (Buffer[MtkAt_mt7921_mcu_set_clc_req_alpha2 + 1] = Ord('S')) and
          (Buffer[MtkAt_mt7921_mcu_set_clc_req_type] = Rule[MtkAt_mt7921_clc_rule_type]) and
          (Buffer[MtkAt_mt7921_mcu_set_clc_req_mtcl_conf] = $FF) and
          CompareMem(@Buffer[ClcRequestBytes], Rule + MtkAt_mt7921_clc_rule_data, Size - ClcRequestBytes),
          Name + ': SET_CLC''s header');
      end;
    end;
    Check(Rules >= 1, Name + ': the US has CLC rules (' + IntToStr(Rules) + ')');
    Position := 0;
    Check(NextClcRule(Tables, ClcPower, Position, '0', '0', Rule), Name + ': the world "00" has a rule');
    Position := 0;
    Check(not NextClcRule(Tables, ClcPower, Position, 'Q', 'Q', Rule), Name + ': no rule for an unknown country');
  finally
    Stream.Free;
  end;
end;

procedure TestClcAnswer;
var
  Answer: array[0..71] of Byte;
  Config: Byte;
begin
  FillChar(Answer, SizeOf(Answer), 0);
  Answer[4 + MtkAt_mt7921_clc_info_tlv_chan_conf] := $1E;
  Check(ParseClcAnswer(@Answer[0], SizeOf(Answer), Config) and (Config = $1E), 'the CLC answer''s chan_conf');
  Check(ClcDisablesChannel($1E, 5865) and not ClcDisablesChannel($1F, 5865), 'UNII-4 (channel 173) follows bit 0');
  Check(not ClcDisablesChannel($00, 5825), 'channel 165 is not UNII-4');
  Check(ClcDisablesChannel($1D, 5955) and not ClcDisablesChannel($1D, 6435), 'UNII-5 and UNII-6 follow bits 1 and 2');
  Check(ClcDisablesChannel($0F, 6995) and not ClcDisablesChannel($FF, 6995), 'UNII-8 follows bit 4');
end;

procedure TestRatePower;
var
  Limits: array[0..127] of ShortInt;
  Length, Index, Batches: Integer;
  Sku: PByte;
  Fine: Boolean;
begin
  Check((RatePowerChannelCount(1) = 14) and (RatePowerChannelCount(2) = 48) and (RatePowerChannelCount(3) = 109),
    'mt76''s channel lists for the rate power command');
  Check((RatePowerBatchCount(1) = 2) and (RatePowerBatchCount(2) = 6) and (RatePowerBatchCount(3) = 14),
    'batches of 8 channels');
  Check((RatePowerLastChannel(True, True) = 233) and (RatePowerLastChannel(True, False) = 177) and
    (RatePowerLastChannel(False, False) = 14), 'the last channel of the highest band');
  Check(ChannelPowerLimit(True, True, 23) = 46, 'a 23 dBm channel: 46 half-dB');
  Check(ChannelPowerLimit(True, True, 70) = 127, 'at most 127');
  Check((ChannelPowerLimit(False, True, 20) = 127) and (ChannelPowerLimit(True, False, 20) = 127),
    'a channel not listed or disabled keeps 127');
  for Index := 0 to High(Limits) do
    Limits[Index] := ShortInt(40 + Index); { past 87 they wrap, as before }
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildRatePowerBatch(@Buffer[0], SizeOf(Buffer), 2, 5, 'D', 'E', 177, Limits);
  Check(Length = RatePowerHeaderBytes + 8 * SkuEntryBytes, 'the last 5 GHz batch: 8 channels');
  Check((Buffer[MtkAt_mt76_connac_tx_power_limit_tlv_n_chan] = 8) and
    (Buffer[MtkAt_mt76_connac_tx_power_limit_tlv_band] = 2) and
    (Buffer[MtkAt_mt76_connac_tx_power_limit_tlv_last_msg] = 1) and
    (Buffer[MtkAt_mt76_connac_tx_power_limit_tlv_alpha2] = Ord('D')) and
    (Buffer[MtkAt_mt76_connac_tx_power_limit_tlv_alpha2 + 1] = Ord('E')), 'its header (last message, country)');
  Check((Buffer[RatePowerHeaderBytes + MtkAt_mt76_connac_sku_tlv_channel] = 155) and
    (Buffer[RatePowerHeaderBytes + 7 * SkuEntryBytes] = 177), 'its channels 155 .. 177');
  Sku := @Buffer[RatePowerHeaderBytes + MtkAt_mt76_connac_sku_tlv_pwr_limit];
  Fine := (Sku[0] = 127) and (Sku[3] = 127) and (Sku[4] = 80) and (Sku[28] = 80) and (Sku[29] = 80) and
    (Sku[38] = 80) and (Sku[39] = 127) and (Sku[40] = 127) and (Sku[41] = 80) and (Sku[75] = 127) and
    (Sku[76] = 127) and (Sku[77] = 80) and (Sku[160] = 80);
  Check(Fine, 'mt76_connac_mcu_build_sku: no CCK on 5 GHz, OFDM/HT/VHT/HE at the limit, VHT''s unused pairs at 127');
  FillChar(Buffer, SizeOf(Buffer), 0);
  BuildRatePowerBatch(@Buffer[0], SizeOf(Buffer), 1, 0, '0', '0', 233, Limits);
  Sku := @Buffer[RatePowerHeaderBytes + 1];
  Check((Sku[0] = 40) and (Sku[3] = 40) and (Buffer[MtkAt_mt76_connac_tx_power_limit_tlv_last_msg] = 0),
    '2.4 GHz: CCK at the limit, not the last message');
  Batches := 0;
  for Index := 0 to RatePowerBatchCount(3) - 1 do
    if BuildRatePowerBatch(@Buffer[0], SizeOf(Buffer), 3, Index, '0', '0', 233, Limits) > 0 then
      Inc(Batches);
  Check((Batches = 14) and (Buffer[MtkAt_mt76_connac_tx_power_limit_tlv_n_chan] = 5) and
    (Buffer[MtkAt_mt76_connac_tx_power_limit_tlv_last_msg] = 1), '6 GHz: 14 batches, the last of 5 channels');
end;

procedure TestMediatekPower(const Folder: string);
begin
  TestLayouts;
  TestClc(Folder, 'WIFI_RAM_CODE_MT7961_1.bin', False);
  TestClc(Folder, 'WIFI_RAM_CODE_MT7922_1.bin', True);
  TestClcAnswer;
  TestRatePower;
end;

end.
