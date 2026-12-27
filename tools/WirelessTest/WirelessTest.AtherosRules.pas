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

unit WirelessTest.AtherosRules;

{ The ath10k port's channel rules (cfg80211's channel power and HT40
  flags, mac80211's access point power level) and the management frames
  over WMI (the MGMT_TX_SEND command, the completion events), against
  Linux's values. }

{$mode objfpc}{$H+}

interface

procedure TestAtherosRules;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Regulatory,
  AtherosWireless.ChannelRules,
  AtherosWireless.WmiManagement;

procedure TestChannelPower;
var
  Us, Guam, NorthKorea: Integer;
begin
  { handle_channel_custom on ath_world_regdom_*: 20 dBm in 2.4 GHz, 30 dBm
    in 5 GHz. }
  Check(ChannelMaximumPower(True, -1, 2412) = 20, 'ath10k world 2.4 GHz channel power 20 dBm');
  Check(ChannelMaximumPower(True, -1, 2484) = 20, 'ath10k world channel 14 power 20 dBm');
  Check(ChannelMaximumPower(True, -1, 5180) = 30, 'ath10k world 5 GHz channel power 30 dBm');
  Us := FindRegulatoryCountry('U', 'S');
  Check(Us >= 0, 'ath10k regdb has US');
  Check(ChannelMaximumPower(False, Us, 2437) = 30, 'ath10k US 2.4 GHz 30 dBm (strict reg: the rule EIRP)');
  Check(ChannelMaximumPower(False, Us, 5180) = 23, 'ath10k US 5150-5250 23 dBm');
  Check(ChannelMaximumPower(False, Us, 5745) = 30, 'ath10k US 5730-5850 30 dBm');
  Check(ChannelMaximumPower(False, Us, 5000) = 30, 'ath10k no rule: the default world power');
  { reg_process_ht_flags_channel: the rule's bandwidth (AUTO_BW from the
    adjacent rules). }
  Check(RuleAllowsHt40(True, -1, 2412) and RuleAllowsHt40(True, -1, 5825), 'ath10k world rules allow HT40');
  Check(RuleAllowsHt40(False, Us, 5180), 'ath10k US 5180 allows HT40 (AUTO_BW span 200 MHz)');
  Guam := FindRegulatoryCountry('G', 'U');
  NorthKorea := FindRegulatoryCountry('K', 'P');
  Check((Guam >= 0) and not RuleAllowsHt40(False, Guam, 5180), 'ath10k GU 5170-5250 @ 20: NO_HT40');
  Check((NorthKorea >= 0) and not RuleAllowsHt40(False, NorthKorea, 2412), 'ath10k KP 2.4 GHz @ 20: NO_HT40');
  Check(ChannelMaximumPower(False, Guam, 5180) = 17, 'ath10k GU 5180 17 dBm');
end;

procedure TestAccessPointPower;
const
  { Country US, 36+4 at 23 dBm, 149+5 at 30 dBm, pad; power constraint 3. }
  Elements5: array[0..14] of Byte = (7, 10, Ord('U'), Ord('S'), $20, 36, 4, 23, 149, 5, 30, 0, 32, 1, 3);
  { Country US, 1+11 at 30 dBm, no constraint. }
  Elements24: array[0..7] of Byte = (7, 6, Ord('U'), Ord('S'), $20, 1, 11, 30);
  { Odd country length: invalid. }
  Odd: array[0..10] of Byte = (7, 9, Ord('U'), Ord('S'), $20, 36, 4, 23, 149, 5, 30);
  { Cisco DTPC at 17 dBm. }
  Dtpc: array[0..7] of Byte = (150, 6, $00, $40, $96, $00, 17, 0);
  { Country 23 - 3 and DTPC 17: the smaller. }
  Both: array[0..22] of Byte = (7, 10, Ord('U'), Ord('S'), $20, 36, 4, 23, 149, 5, 30, 0, 32, 1, 3,
    150, 6, $00, $40, $96, $00, 17, 0);
var
  Level: LongInt;
begin
  Check(AccessPointPowerLevel(@Elements5[0], Length(Elements5), CapabilitySpectrumManagement, 5180, Level) and
    (Level = 20), 'ath10k AP level 23 - 3 on channel 36');
  Check(AccessPointPowerLevel(@Elements5[0], Length(Elements5), CapabilityRadioMeasurement, 5745, Level) and
    (Level = 27), 'ath10k AP level 30 - 3 on channel 149');
  Check(not AccessPointPowerLevel(@Elements5[0], Length(Elements5), 0, 5180, Level),
    'ath10k country power only with spectrum management or radio measurement');
  Check(not AccessPointPowerLevel(@Elements5[0], Length(Elements5), CapabilitySpectrumManagement, 5500, Level),
    'ath10k no triplet for the channel: no level');
  Check(AccessPointPowerLevel(@Elements24[0], Length(Elements24), CapabilitySpectrumManagement, 2437, Level) and
    (Level = 30), 'ath10k AP level 2.4 GHz channel 6 30 dBm');
  Check(not AccessPointPowerLevel(@Odd[0], Length(Odd), CapabilitySpectrumManagement, 5180, Level),
    'ath10k odd country element ignored');
  Check(AccessPointPowerLevel(@Dtpc[0], Length(Dtpc), 0, 5180, Level) and (Level = 17), 'ath10k Cisco DTPC 17 dBm');
  Check(AccessPointPowerLevel(@Both[0], Length(Both), CapabilitySpectrumManagement, 5180, Level) and (Level = 17),
    'ath10k country 20 and DTPC 17: 17');
  Check(ConnectionPower(30, True, 20) = 20, 'ath10k txpower cut by the AP level');
  Check(ConnectionPower(20, True, 27) = 20, 'ath10k txpower kept at the channel power');
  Check(ConnectionPower(23, False, 0) = 23, 'ath10k txpower without an AP level');
end;

procedure TestManagementOverWmi;
var
  Buffer: array[0..255] of Byte;
  Frame: array[0..69] of Byte;
  Index, Length: Integer;
  Completions: TWmiManagementCompletions;
  Event: TByteArray;
begin
  Check(not ManagementOverWmi(False, False) and ManagementOverWmi(True, False) and ManagementOverWmi(False, True),
    'ath10k management path: WMI with the feature or the service');
  Check(WmiManagementTransmitSendCommand = $7008, 'ath10k WMI_TLV_MGMT_TX_SEND_CMD 0x7008');
  for Index := 0 to High(Frame) do
    Frame[Index] := Index;
  Length := BuildManagementTransmitSend(@Buffer[0], 0, 5, $12345678, @Frame[0], 24);
  Check(Length = 4 + 28 + 4 + 24, 'ath10k mgmt tx send length (24-byte frame)');
  CheckBytes(@Buffer[0], 36, '1C00A601' + '00000000' + '05000000' + '00000000' + '7856341200000000' + '18000000' +
    '18000000' + '18001100', 'ath10k mgmt tx send command and byte array header');
  CheckBytes(@Buffer[36], 4, '00010203', 'ath10k mgmt tx send frame copy');
  Length := BuildManagementTransmitSend(@Buffer[0], 0, 1, 0, @Frame[0], 70);
  Check((Length = 4 + 28 + 4 + 64) and (Buffer[24] = 70) and (Buffer[28] = 64),
    'ath10k mgmt tx send copies 64 bytes (WMI_TLV_MGMT_TX_FRAME_MAX_LEN)');
  Length := BuildManagementTransmitSend(@Buffer[0], 0, 1, 0, @Frame[0], 30);
  Check((Length = 4 + 28 + 4 + 32) and (Buffer[28] = 32), 'ath10k mgmt tx send buf_len rounded up to 4');
  Event := HexToBytes('1400A701' + '03000000' + '00000000' + '00000000' + '00000000' + '00000000');
  Check(ParseManagementCompletion(@Event[0], System.Length(Event), Completions) and (Completions.Count = 1) and
    (Completions.DescriptorIds[0] = 3) and (Completions.Statuses[0] = 0), 'ath10k mgmt tx completion desc 3 ok');
  Event := HexToBytes('04002802' + '02000000' + '08001000' + '07000000' + '09000000' + '08001000' + '00000000' +
    '01000000');
  Check(ParseManagementBundle(@Event[0], System.Length(Event), Completions) and (Completions.Count = 2) and
    (Completions.DescriptorIds[0] = 7) and (Completions.DescriptorIds[1] = 9) and (Completions.Statuses[0] = 0) and
    (Completions.Statuses[1] = 1), 'ath10k mgmt tx bundle 2 reports');
  Event := HexToBytes('04002802' + '02000000' + '08001000' + '07000000' + '09000000');
  Check(not ParseManagementBundle(@Event[0], System.Length(Event), Completions), 'ath10k bundle without statuses: EPROTO');
end;

procedure TestAtherosRules;
begin
  TestChannelPower;
  TestAccessPointPower;
  TestManagementOverWmi;
end;

end.
