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
  The Intel driver's scan path without the hardware: the firmware numbers
  it uses (band numbers, scan command and notification ids, flags)
  against iwlwifi's headers (WirelessTest.IntelLayouts.inc), the band of
  each channel in a scan request, the frequency of a received frame from
  its RX MPDU descriptor, and the scan notifications and frame counts
  the boot log shows (IntelWireless.ScanStatistics).
}
unit WirelessTest.IntelScan;

{$mode objfpc}{$H+}

interface

procedure TestIntelScan;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Definitions,
  IntelWireless.Commands,
  IntelWireless.FirmwareFile,
  IntelWireless.ScanStatistics,
  IntelWireless.RestartPolicy;

{$i WirelessTest.IntelLayouts.inc}

procedure TestFirmwareNumbers;
begin
  Check(PhyBand5 = IwlValue_PHY_BAND_5, 'PHY_BAND_5 is the firmware''s');
  Check(PhyBand24 = IwlValue_PHY_BAND_24, 'PHY_BAND_24 is the firmware''s');
  Check(PhyBand6 = IwlValue_PHY_BAND_6, 'PHY_BAND_6 is the firmware''s');
  Check(CommandScanConfig = IwlValue_SCAN_CFG_CMD, 'SCAN_CFG_CMD id');
  Check(CommandScanRequest = IwlValue_SCAN_REQ_UMAC, 'SCAN_REQ_UMAC id');
  Check(CommandScanAbort = IwlValue_SCAN_ABORT_UMAC, 'SCAN_ABORT_UMAC id');
  Check(CommandScanComplete = IwlValue_SCAN_COMPLETE_UMAC, 'SCAN_COMPLETE_UMAC id');
  Check(CommandScanStart = IwlValue_SCAN_START_NOTIFICATION_UMAC, 'SCAN_START_NOTIFICATION_UMAC id');
  Check(CommandScanIterationComplete = IwlValue_SCAN_ITERATION_COMPLETE_UMAC, 'SCAN_ITERATION_COMPLETE_UMAC id');
  Check(CommandRxMpdu = IwlValue_REPLY_RX_MPDU_CMD, 'REPLY_RX_MPDU_CMD id');
  Check(ScanStatusCompleted = IwlValue_IWL_SCAN_OFFLOAD_COMPLETED, 'scan status: completed');
  Check(ScanStatusAborted = IwlValue_IWL_SCAN_OFFLOAD_ABORTED, 'scan status: aborted');
  Check(ScanCompleteStatus = IwlAt_iwl_umac_scan_complete_status, 'SCAN_COMPLETE_UMAC status offset');
  Check(ApiBandInReceive = 59, 'IWL_UCODE_TLV_API_BAND_IN_RX_DATA');
end;

{ Each channel of a scan carries its band in flags bits 30-31: 2.4 GHz
  as PHY_BAND_24 (1), 5 GHz as PHY_BAND_5 (0). Swapped, the firmware is
  asked for 2.4 GHz channel numbers on 5 GHz and the reverse, and hears
  nothing. }
procedure TestScanChannelBands;
var
  Scan: TScanParameters;
  Buffer: TCommandBuffer;
  Base: Integer;
  Flags: LongWord;
begin
  FillChar(Scan, SizeOf(Scan), 0);
  Scan.Uid := 1;
  Scan.SsidCount := 1;
  Scan.ChannelCount := 2;
  Scan.Channels[0].Channel := 1;
  Scan.Channels[0].Band := PhyBand24;
  Scan.Channels[1].Channel := 36;
  Scan.Channels[1].Band := PhyBand5;
  Scan.Channels[1].Passive := True;
  EncodeScanRequest(@Buffer[0], Scan);
  Base := IwlAt_iwl_scan_req_umac_v17_scan_params + IwlAt_iwl_scan_req_params_v17_channel_params +
    IwlAt_iwl_scan_channel_params_v7_channel_config;
  Flags := GetLong(@Buffer[0], Base + IwlAt_iwl_scan_channel_cfg_umac_flags);
  Check(Flags shr IwlValue_IWL_CHAN_CFG_FLAGS_BAND_POS = IwlValue_PHY_BAND_24, 'channel 1 is asked for on 2.4 GHz');
  Check((Flags and 1) = 1, 'channel 1 probes for the broadcast SSID');
  Flags := GetLong(@Buffer[0], Base + IwlSize_iwl_scan_channel_cfg_umac +
    IwlAt_iwl_scan_channel_cfg_umac_flags);
  Check(Flags shr IwlValue_IWL_CHAN_CFG_FLAGS_BAND_POS = IwlValue_PHY_BAND_5, 'channel 36 is asked for on 5 GHz');
  Check((Flags and $FFFFF) = 1,
    'a no-IR channel 36 has the SSID bitmap too (iwl_mvm_umac_scan_cfg_channels_v7; the firmware keeps to no-IR)');
  Check((GetWord(@Buffer[0], IwlAt_iwl_scan_req_umac_v17_scan_params + IwlAt_iwl_scan_req_params_v17_general_params +
    IwlAt_iwl_scan_general_params_v11_flags) and IwlValue_IWL_UMAC_SCAN_GEN_FLAGS_V2_PASS_ALL) <> 0,
    'the scan passes every beacon and probe response up');
end;

{ The band of a received frame (iwl_mvm_rx_mpdu_mq). }
procedure TestReceivedFrequency;
begin
  Check(ReceivedFrequency(IwlValue_PHY_BAND_24 shl 6, 6, True) = 2437, 'RX: channel 6 on PHY_BAND_24 is 2437 MHz');
  Check(ReceivedFrequency(IwlValue_PHY_BAND_5 shl 6, 36, True) = 5180, 'RX: channel 36 on PHY_BAND_5 is 5180 MHz');
  Check(ReceivedFrequency(IwlValue_PHY_BAND_6 shl 6, 37, True) = 6135, 'RX: channel 37 on PHY_BAND_6 is 6135 MHz');
  Check(ReceivedFrequency((IwlValue_PHY_BAND_24 shl 6) or 3, 11, True) = 2462, 'RX: the MAC bits are not the band');
  Check(ReceivedFrequency(0, 11, False) = 2462, 'RX without the band: channel 11 is 2.4 GHz');
  Check(ReceivedFrequency(0, 149, False) = 5745, 'RX without the band: channel 149 is 5 GHz');
  Check(IwlValue_IWL_RX_MPDU_MAC_PHY_BAND_BAND_MASK = $C0, 'the band is mac_phy_band bits 6-7');
  Check(IwlAt_iwl_rx_mpdu_desc_mac_phy_band = 7, 'mac_phy_band at 7');
  Check(IwlAt_iwl_rx_mpdu_desc_v3_channel = 42, 'v3 channel at 42');
end;

procedure TestScanNotifications;
var
  Payload: array[0..15] of Byte;
  Complete: TScanComplete;
  Iteration: TScanIteration;
  Statistics: TScanStatistics;
begin
  FillChar(Payload, SizeOf(Payload), 0);
  Payload[IwlAt_iwl_umac_scan_complete_uid] := 5;
  Payload[IwlAt_iwl_umac_scan_complete_last_schedule] := 1;
  Payload[IwlAt_iwl_umac_scan_complete_last_iter] := 1;
  Payload[IwlAt_iwl_umac_scan_complete_status] := IwlValue_IWL_SCAN_OFFLOAD_COMPLETED;
  Payload[IwlAt_iwl_umac_scan_complete_ebs_status] := 3;
  Check(DecodeScanComplete(@Payload[0], IwlSize_iwl_umac_scan_complete, Complete), 'SCAN_COMPLETE_UMAC decoded');
  Check((Complete.Uid = 5) and (Complete.Status = ScanStatusCompleted) and (Complete.EbsStatus = 3),
    'SCAN_COMPLETE_UMAC: uid, status, EBS status');
  Check(not DecodeScanComplete(@Payload[0], 6, Complete), 'a short SCAN_COMPLETE_UMAC is refused');
  FillChar(Payload, SizeOf(Payload), 0);
  Payload[IwlAt_iwl_umac_scan_iter_complete_notif_uid] := 5;
  Payload[IwlAt_iwl_umac_scan_iter_complete_notif_scanned_channels] := 38;
  Payload[IwlAt_iwl_umac_scan_iter_complete_notif_last_channel] := 165;
  Check(DecodeScanIteration(@Payload[0], IwlSize_iwl_umac_scan_iter_complete_notif, Iteration),
    'SCAN_ITERATION_COMPLETE_UMAC decoded');
  Check((Iteration.Uid = 5) and (Iteration.ScannedChannels = 38) and (Iteration.LastChannel = 165),
    'SCAN_ITERATION_COMPLETE_UMAC: uid, channels, last channel');
  ResetScanStatistics(Statistics);
  CountScanIteration(Statistics, Iteration);
  CountScanFrame(Statistics, $80, True);
  CountScanFrame(Statistics, $80, True);
  CountScanFrame(Statistics, $50, True);
  CountScanFrame(Statistics, $40, True);
  CountScanFrame(Statistics, $88, True);
  CountScanFrame(Statistics, $80, False);
  Check((Statistics.Beacons = 2) and (Statistics.ProbeResponses = 1) and (Statistics.OtherManagement = 1) and
    (Statistics.Data = 1) and (Statistics.Bad = 1), 'frames heard during a scan counted by kind');
  Check((Statistics.Iterations = 1) and (Statistics.ChannelsScanned = 38), 'scan iterations counted');
end;

procedure TestBandCounts;
var
  Statistics: TScanStatistics;
begin
  ResetScanStatistics(Statistics);
  CountScanBand(Statistics, $80, 2437);
  CountScanBand(Statistics, $50, 2412);
  CountScanBand(Statistics, $80, 5180);
  CountScanBand(Statistics, $80, 6135);
  CountScanBand(Statistics, $40, 2437);
  Check((Statistics.ByBand[0] = 2) and (Statistics.ByBand[1] = 1) and (Statistics.ByBand[2] = 1),
    'beacons and probe responses counted by band (2.4, 5, 6 GHz), probe requests not');
end;

{ Restarts after firmware errors: three in a row, then none until the
  firmware has run five quiet minutes (or the radio is turned off and on). }
procedure TestRestartBudget;
var
  Budget: TRestartBudget;
begin
  ResetRestartBudget(Budget);
  Check(TakeRestart(Budget, 1000) and TakeRestart(Budget, 2000) and TakeRestart(Budget, 3000),
    'three firmware restarts in a row are allowed');
  Check(not TakeRestart(Budget, 4000), 'a fourth error in a row leaves the adapter off');
  Check(TakeRestart(Budget, 3000 + RestartQuietMilliseconds) and (Budget.Count = 1),
    'five quiet minutes after the last restart earn the count back');
  ResetRestartBudget(Budget);
  Check(TakeRestart(Budget, 5000), 'turning the radio off and on resets the count');
end;

procedure TestIntelScan;
begin
  TestBandCounts;
  TestRestartBudget;
  TestFirmwareNumbers;
  TestScanChannelBands;
  TestReceivedFrequency;
  TestScanNotifications;
end;

end.
