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
  The Intel driver's values as iwlwifi computes them for what lies
  outside a single command's layout: the transmit queue sizes
  (iwl_mvm_get_queue_size), the decisions on missed beacons and on the
  end of the session protection, the rate the firmware's rate scaling
  reports, the 6 GHz power envelope of AP_TX_POWER_CONSTRAINTS_CMD
  (mac80211's TPE parsing and rearranging) and the scan's timing.
}
unit WirelessTest.IntelDeviceEvents;

{$mode objfpc}{$H+}

interface

procedure TestIntelDeviceEvents;

implementation

uses
  SysUtils,
  TestChecks,
  IntelWireless.Commands,
  IntelWireless.QueueSizes,
  IntelWireless.FirmwareEvents,
  IntelWireless.DeviceCommands,
  IntelWireless.PowerEnvelope;

{$i WirelessTest.IntelLayouts.inc}

procedure TestQueueSizes;
begin
  Check(StationQueueSize(False) = 256, 'a station TID queue without HE: IWL_DEFAULT_QUEUE_SIZE (256)');
  Check(StationQueueSize(True) = 1024, 'with HE: IWL_DEFAULT_QUEUE_SIZE_HE (1024)');
  Check(ManagementTidQueueSize = 128, 'the management TID: max(IWL_MGMT_QUEUE_SIZE 16, min_txq_size 128)');
  Check((QueueSizeCode(256) = 5) and (QueueSizeCode(1024) = 7) and (QueueSizeCode(128) = 4) and
    (QueueSizeCode(16) = 1), 'cb_size: TFD_QUEUE_CB_SIZE (log2 - 3)');
end;

function Missed(SinceReceived, Consecutive: LongWord): TMissedBeaconAction;
var
  Notification: TMissedBeacons;
begin
  Notification.LinkId := 0;
  Notification.SinceLastReceived := SinceReceived;
  Notification.Consecutive := Consecutive;
  Result := MissedBeaconsAction(Notification);
end;

procedure TestDecisions;
begin
  Check(Missed(4, 19) = MissedBeaconConnectionLoss, 'missed beacons: 19 in a row, 4 since a frame: connection loss');
  Check(Missed(3, 30) = MissedBeaconNothing, 'missed beacons: 30 in a row but a frame 3 beacons ago: no loss');
  Check(Missed(9, 9) = MissedBeaconLoss, 'missed beacons: 9 since a frame: beacon loss only');
  Check(Missed(8, 8) = MissedBeaconNothing, 'missed beacons: 8: nothing');
  Check(Missed(16, 16) = MissedBeaconLoss, 'missed beacons: 16 (the old limit) does not disconnect');
  Check(SessionProtectionLosesConnection(True, 0), 'session protection over, associated, no beacon heard: lost');
  Check(not SessionProtectionLosesConnection(True, 1), 'session protection over with the DTIM period known: kept');
  Check(not SessionProtectionLosesConnection(False, 0), 'session protection over before the association: nothing');
end;

procedure TestRates;
begin
  Check(RateHundredKbps($0003, 2) = 110, 'CCK 11 Mbps');
  Check(RateHundredKbps($0107, 2) = 540, 'OFDM 54 Mbps');
  Check(RateHundredKbps($0207, 2) = 650, 'HT MCS 7, 20 MHz: 65 Mbps');
  Check(RateHundredKbps($1319 or $100000, 2) = 8667, 'VHT MCS 9, 2 streams, 80 MHz, short GI: 866.7 Mbps');
  Check(RateHundredKbps($141B, 2) = 12010, 'HE MCS 11, 2 streams, 80 MHz, 0.8 us: 1201 Mbps');
  Check(RateHundredKbps($140B or $200000, 2) = 5671, 'HE MCS 11, 80 MHz, 1.6 us: 567.1 Mbps');
  Check(RateHundredKbps($142B, 3) = 12010, 'format 3: the second stream at bit 5');
end;

procedure TestPowerEnvelope;
var
  Elements: array[0..63] of Byte;
  Length: Integer;
  Constraints: TTxPowerConstraints;
  Index: Integer;
begin
  { HE operation with 6 GHz information: control field REG_INFO SP (1),
    then a local EIRP envelope (count 1: 20 and 40 MHz), a regulatory
    client EIRP (count 0), a local PSD (count 1: N 1 for 20 MHz, K 1
    more) and a regulatory client PSD (count 0: one value for all). }
  FillChar(Elements, SizeOf(Elements), 0);
  Length := 0;
  Elements[0] := 255; Elements[1] := 1 + 6 + 5; Elements[2] := 36;
  Elements[3] := 0; Elements[4] := 0; Elements[5] := $02;
  Elements[9] := 37; Elements[10] := 1 shl 3; Elements[11] := 39; Elements[12] := 0; Elements[13] := 6;
  Length := 14;
  Elements[Length] := 195; Elements[Length + 1] := 3; Elements[Length + 2] := $01;
  Elements[Length + 3] := 40; Elements[Length + 4] := 46;
  Inc(Length, 5);
  Elements[Length] := 195; Elements[Length + 1] := 2; Elements[Length + 2] := 2 shl 3;
  Elements[Length + 3] := 36;
  Inc(Length, 4);
  Elements[Length] := 195; Elements[Length + 1] := 4; Elements[Length + 2] := $01 or (1 shl 3);
  Elements[Length + 3] := 10; Elements[Length + 4] := 1; Elements[Length + 5] := 12;
  Inc(Length, 6);
  Elements[Length] := 195; Elements[Length + 1] := 2; Elements[Length + 2] := 3 shl 3;
  Elements[Length + 3] := 11;
  Inc(Length, 4);
  Check(AccessPointPowerType(@Elements[0], Length) = ApPowerStandard, 'TPE: the HE operation''s REG_INFO SP');
  { The access point on 6135 MHz (channel 37), 40 MHz centred on 6145:
    the primary is the lower 20 MHz. }
  Check(StationTxPowerConstraints(@Elements[0], Length, 6135, 40, 6145, Constraints) and
    (Constraints.ApType = IwlValue_IWL_6GHZ_AP_TYPE_SP), 'AP_TX_POWER: ap_type SP');
  Check((Constraints.Eirp[0] = 36) and (Constraints.Eirp[1] = 46) and (Constraints.Eirp[2] = 127),
    'AP_TX_POWER EIRP: min(local, regulatory client) per width, 127 beyond');
  Check((Constraints.Psd[0] = 10) and (Constraints.Psd[1] = 11) and (Constraints.Psd[2] = 11),
    'AP_TX_POWER PSD: the primary first, min with the client''s (one value for all 16)');
  { The primary the upper 20 MHz: the N entry moves after the K one. }
  StationTxPowerConstraints(@Elements[0], Length, 6155, 40, 6145, Constraints);
  Check((Constraints.Psd[0] = 11) and (Constraints.Psd[1] = 10), 'AP_TX_POWER PSD rearranged as the channel''s order');
  Elements[10] := 2 shl 3;
  Check(AccessPointPowerType(@Elements[0], Length) = ApPowerVeryLow, 'TPE: REG_INFO VLP');
  Elements[10] := 7 shl 3;
  Check(not StationTxPowerConstraints(@Elements[0], Length, 6135, 40, 6145, Constraints),
    'no AP_TX_POWER_CONSTRAINTS without a power type');
  for Index := 0 to 15 do
    Check(Constraints.Psd[Index] = NoTransmitPowerLimit, 'unset: PSD defaults');
end;

procedure TestScanTiming;
var
  Scan: ^TScanParameters;
  Buffer: TCommandBuffer;
  General: Integer;
begin
  New(Scan);
  FillChar(Scan^, SizeOf(Scan^), 0);
  Scan^.SsidCount := 1;
  Scan^.ChannelCount := 1;
  Scan^.Channels[0].Channel := 1;
  Scan^.Channels[0].Band := PhyBand24;
  General := IwlAt_iwl_scan_req_umac_v17_scan_params + IwlAt_iwl_scan_req_params_v17_general_params;
  EncodeScanRequest(@Buffer[0], Scan^);
  Check((GetLong(@Buffer[0], General + IwlAt_iwl_scan_general_params_v11_max_out_of_time) = 0) and
    (GetLong(@Buffer[0], General + IwlAt_iwl_scan_general_params_v11_suspend_time) = 0),
    'no channel in use: IWL_SCAN_TYPE_UNASSOC (0, 0)');
  Scan^.ChannelInUse := True;
  EncodeScanRequest(@Buffer[0], Scan^);
  Check((GetLong(@Buffer[0], General + IwlAt_iwl_scan_general_params_v11_max_out_of_time) = 120) and
    (GetLong(@Buffer[0], General + IwlAt_iwl_scan_general_params_v11_suspend_time) = 30) and
    (GetLong(@Buffer[0], General + IwlAt_iwl_scan_general_params_v11_max_out_of_time + 4) = 0) and
    (GetLong(@Buffer[0], General + IwlAt_iwl_scan_general_params_v11_suspend_time + 4) = 0),
    'a channel in use: IWL_SCAN_TYPE_WILD (120, 30) on the first LMAC, none on the second (no CDB)');
  Dispose(Scan);
end;

{ A padded QoS data MPDU (26-byte header, 2 pad bytes, 10 bytes of body):
  the descriptor's length counts the padding. }
procedure TestHeaderPadding;
var
  Frame: array[0..63] of Byte;
  Output: array[0..63] of Byte;
  Index, Length: Integer;
begin
  FillChar(Frame, SizeOf(Frame), 0);
  FillChar(Output, SizeOf(Output), $EE);
  Frame[0] := $88; { QoS data }
  Frame[1] := $02; { from DS }
  for Index := 2 to 25 do
    Frame[Index] := Index;
  Frame[26] := $FF;
  Frame[27] := $FF;
  for Index := 0 to 9 do
    Frame[28 + Index] := $40 + Index;
  Length := RemoveHeaderPadding(@Frame[0], 38, @Output[0]);
  Check(Length = 36, 'a padded MPDU is 2 bytes shorter than the descriptor says (iwl_mvm_create_skb len -= 2), got ' +
    IntToStr(Length));
  Check((CompareByte(Output[0], Frame[0], 26) = 0) and (Output[26] = $40) and (Output[35] = $49),
    'the padding goes; the header and the body are kept, nothing after the body');
  Check(Output[36] = $EE, 'nothing is written past the frame');
  Frame[0] := $08; { data, no QoS: 24-byte header }
  Check(RemoveHeaderPadding(@Frame[0], 36, @Output[0]) = 34, 'a non-QoS padded MPDU loses 2 bytes too');
  Check(RemoveHeaderPadding(@Frame[0], 25, @Output[0]) = -1, 'too short for the header and the padding');
end;

procedure TestIntelDeviceEvents;
begin
  TestQueueSizes;
  TestHeaderPadding;
  TestDecisions;
  TestRates;
  TestPowerEnvelope;
  TestScanTiming;
end;

end.
