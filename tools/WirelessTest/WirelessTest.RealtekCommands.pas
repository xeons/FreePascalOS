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
  The Realtek rtw89 driver's station commands: the role, join
  information, address CAM, CMAC table fields, scan channel and scan
  offload, rate adaptation and BA CAM encoders of
  RealtekWireless.CommandLayouts against the words rtw89's masks make
  (WirelessTest.RealtekLayouts.inc, make-rtw89-layouts.py); the
  security CAM entry; and the rate mask RealtekWireless.RateSelection
  computes from an access point's capabilities.
}
unit WirelessTest.RealtekCommands;

{$mode objfpc}{$H+}

interface

procedure TestRealtekCommands;

implementation

uses
  SysUtils,
  TestChecks,
  RealtekWireless.Descriptors,
  RealtekWireless.CommandLayouts,
  RealtekWireless.RateSelection;

{$I WirelessTest.RealtekLayouts.inc}

function Hex(Value: LongWord): string;
begin
  Result := '$' + IntToHex(Value, 8);
end;

procedure TestWords;
var
  Info: TAddressCamInfo;
  Words: TAddressCamWords;
  Index: Integer;
  Same: Boolean;
  Detail: string;
  Channels: array[0..0] of TScanChannel;
  Buffer: array[0..63] of Byte;
  Offload: TScanOffload;
  Rate: TRateAdaptation;
  Key: array[0..31] of Byte;
begin
  Check(RoleMaintainWord(5, 0, 3, 1, 0, 2) = LinuxSampleRole, 'rtw89 role maintain word ' +
    Hex(RoleMaintainWord(5, 0, 3, 1, 0, 2)));
  Check(JoinInfoWord(5, True, 0, 1, True, 2, 2, 1, 0) = LinuxSampleJoin, 'rtw89 join info word');
  Check(SizeOf(TAddressCamWords) = LinuxAddressCamBytes, 'rtw89 address CAM: 60 bytes');
  FillChar(Info, SizeOf(Info), 0);
  Info.CamIndex := 3;
  Info.Valid := True;
  Info.NetType := NetTypeInfrastructure;
  Info.MacId := 5;
  Info.Port := 1;
  Info.BssidCamIndex := 2;
  Info.BssidValid := True;
  Info.AssociationId := $123;
  Info.Trigger := True;
  Info.BssColor := 9;
  for Index := 0 to 5 do
  begin
    Info.Own[Index] := Index * $11;
    Info.Peer[Index] := $66 + Index * $11;
  end;
  Info.SecurityValid := 5;
  Info.SecurityKeyIds[0] := 1;
  Info.SecurityEntries[0] := 4;
  Info.SecurityKeyIds[2] := 2;
  Info.SecurityEntries[2] := 6;
  FillAddressCam(Info, Words);
  Same := True;
  Detail := '';
  for Index := 0 to 14 do
    if Words[Index] <> LinuxSampleAddressCam[Index] then
    begin
      Same := False;
      Detail := ' (word ' + IntToStr(Index) + ' ' + Hex(Words[Index]) + ', rtw89 ' +
        Hex(LinuxSampleAddressCam[Index]) + ')';
      Break;
    end;
  Check(Same, 'rtw89 address and BSSID CAM entry' + Detail);
  Check((CmacTxPowerMode.Index = LinuxCmacFields[0, 0]) and (CmacTxPowerMode.Mask = LinuxCmacFields[0, 1]) and
    (CmacTxPathEnable.Mask = LinuxCmacFields[1, 1]) and (CmacPathMapB.Mask = LinuxCmacFields[3, 1]) and
    (CmacAntennaSelectD.Mask = LinuxCmacFields[9, 1]) and (CmacManagementReport.Index = LinuxCmacFields[10, 0]) and
    (CmacManagementReport.Mask = LinuxCmacFields[10, 1]) and (CmacDopplerControl.Mask = LinuxCmacFields[11, 1]) and
    (CmacTxPowerTolerance.Mask = LinuxCmacFields[12, 1]) and (CmacDisableRtsFallback.Mask = LinuxCmacFields[13, 1]) and
    (CmacDisableDataFallback.Mask = LinuxCmacFields[14, 1]) and
    (CmacRtsRetryLowestRate.Index = LinuxCmacFields[15, 0]) and
    (CmacRtsRetryLowestRate.Mask = LinuxCmacFields[15, 1]) and
    (CmacRtsTxCountLimitSelect.Mask = LinuxCmacFields[16, 1]) and
    (CmacDataTxCountLimitSelect.Index = LinuxCmacFields[17, 0]) and
    (CmacDataTxCountLimitSelect.Mask = LinuxCmacFields[17, 1]) and
    (CmacUplinkDownlink.Index = LinuxCmacFields[18, 0]) and (CmacUplinkDownlink.Mask = LinuxCmacFields[18, 1]) and
    (CmacMultiPortId.Index = LinuxCmacFields[19, 0]) and (CmacMultiPortId.Mask = LinuxCmacFields[19, 1]) and
    (CmacNominalPadding.Mask = LinuxCmacFields[20, 1]) and (CmacNominalPadding40.Mask = LinuxCmacFields[21, 1]) and
    (CmacNominalPadding80.Mask = LinuxCmacFields[22, 1]) and (CmacNominalPadding160.Index = LinuxCmacFields[23, 0])
    and (CmacNominalPadding160.Mask = LinuxCmacFields[23, 1]) and
    (CmacBsrQueueSizeFormat.Mask = LinuxCmacFields[24, 1]) and (CmacDataDcm.Index = LinuxCmacFields[25, 0]) and
    (CmacDataDcm.Mask = LinuxCmacFields[25, 1]), 'rtw89 CMAC table fields (SET_CMC_TBL_*)');
  FillDefaultCmacTable(@Buffer[0], 5);
  Check((GetLong(@Buffer[0], 0) = $85) and (GetLong(@Buffer[0], 6 * 4) = $00430000) and
    (GetLong(@Buffer[0], 14 * 4) = $FFFF0000), 'rtw89 default CMAC table: MAC ID, two TX paths, path B mapped, masks');
  Check(ScanChannelBytes = LinuxScanChannelBytes, 'rtw89 scan channel element: 28 bytes');
  Check(ScanOffloadBytes = LinuxScanOffloadBytes, 'rtw89 scan offload: 28 bytes');
  FillChar(Channels, SizeOf(Channels), 0);
  with Channels[0] do
  begin
    Period := 105;
    Dwell := 20;
    Center := 52;
    Primary := 52;
    Band := 1;
    NotifyAction := $1F;
    ProbeCount := 2;
    Transmit := True;
    PauseData := True;
    Dfs := True;
    FillChar(ProbeIds, SizeOf(ProbeIds), $FF);
    ProbeIds[0] := 3;
    ProbeIds[1] := 4;
  end;
  Check((FillScanChannels(@Buffer[0], Channels, 0, 1) = 4 + 28) and (Buffer[0] = 1) and (Buffer[1] = 7) and
    (GetLong(@Buffer[0], 4) = LinuxSampleScanChannel[0]) and (GetLong(@Buffer[0], 8) = LinuxSampleScanChannel[1]) and
    (GetLong(@Buffer[0], 12) = LinuxSampleScanChannel[2]) and (GetLong(@Buffer[0], 16) = LinuxSampleScanChannel[3]),
    'rtw89 scan channel list: count, element size, a DFS channel with two probes');
  FillChar(Offload, SizeOf(Offload), 0);
  Offload.Enable := True;
  Offload.TargetChannelMode := True;
  Offload.TargetBand := 1;
  Offload.TargetPrimary := 36;
  Offload.TargetCenter := 36;
  FillScanOffload(@Buffer[0], Offload);
  Check((GetLong(@Buffer[0], 0) = LinuxSampleScanOffload0) and (GetLong(@Buffer[0], 4) = LinuxSampleScanOffload1),
    'rtw89 scan offload: start, back to the operating channel');
  FillChar(Rate, SizeOf(Rate), 0);
  Rate.Mode := $12;
  Rate.BandwidthCapability := 2;
  Rate.UpdateAll := True;
  Rate.ShortGuardInterval := True;
  Rate.Ldpc := True;
  Rate.Stbc := True;
  Rate.Streams := 1;
  Rate.Mask := QWord($FFF000FFF0);
  FillRateAdaptation(@Buffer[0], Rate);
  Check((GetLong(@Buffer[0], 0) = LinuxSampleRate) and (GetLong(@Buffer[0], 4) = $F000FFF0) and
    (GetLong(@Buffer[0], 8) = $FF), 'rtw89 rate adaptation (rtw89_h2c_ra)');
  FillBaCam(@Buffer[0], True, 5, 1, 6, 256, $234);
  Check(GetLong(@Buffer[0], 0) = LinuxSampleBaCam, 'rtw89 BA CAM');
  for Index := 0 to 31 do
    Key[Index] := Index;
  FillSecurityCam(@Buffer[0], 4, KeyTypeCcmp128, False, @Key[0]);
  Check((GetLong(@Buffer[0], 0) = $00140004) and (GetLong(@Buffer[0], 4) = 6) and
    (GetLong(@Buffer[0], 8) = $03020100) and (GetLong(@Buffer[0], 20) = $0F0E0D0C),
    'rtw89 security CAM entry (CCMP-128)');
  FillSecurityCam(@Buffer[0], 4, KeyTypeGcmp256, True, @Key[0]);
  Check((GetLong(@Buffer[0], 0) = $00140005) and (GetLong(@Buffer[0], 4) = $19) and
    (GetLong(@Buffer[0], 8) = $13121110), 'rtw89 security CAM: the second half of a 256-bit key');
  Check(PacketOffloadWord(3, 0, 100) = $00640003, 'rtw89 packet offload word');
  Check((LinuxScanReportChannelMask = $FF) and (LinuxScanReportReasonMask = $F0000) and
    (LinuxScanReportBandMask = $3000000), 'rtw89 scan report fields the driver reads');
end;

procedure TestRates;
const
  { An HE access point: HE capabilities with LDPC, STBC, two streams of
    MCS 0-11 (map 0xFFFA), VHT and HT too. }
  Elements: array[0..65] of Byte = (
    45, 26, $6F, $01, $17, $FF, $FF, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00, $00, $00,
    191, 12, $B0, $01, $80, $33, $FA, $FF, $00, $00, $FA, $FF, $00, $00,
    255, 22, 35, $01, $00, $00, $00, $00, $00, $00, $20, $80, $00, $00, $00, $00, $00, $00, $00, $00, $FA, $FF,
    $FA, $FF);
var
  Info: TRateAdaptation;
begin
  Check(McsRateMask($FFFA, 11, 2) = QWord($FFFFFF000), 'get_mcs_ra_mask: two streams of MCS 0-11');
  Check(McsRateMask($FFFC, 9, 1) = QWord($FF000), 'get_mcs_ra_mask: MCS 0-7 of one stream');
  SelectRates(@Elements[0], 66, False, $FF, 2, 0, 0, True, True, True, Info);
  Check((Info.Mode = RateModeHe or RateModeOfdm) and (Info.Mask = QWord($FFFFFF010)) and (Info.Streams = 1) and
    Info.Ldpc and Info.Stbc and (Info.BandwidthCapability = 2), 'rtw89 RA: HE AP at 80 MHz, two streams, LDPC, STBC '
    + IntToHex(Info.Mask, 16));
  SelectRates(@Elements[0], 42, True, $FFF, 0, 0, 0, True, False, False, Info);
  Check((Info.Mode = RateModeHt or RateModeOfdm or RateModeCck) and (Info.Mask = QWord($FF0FF015)) and
    Info.ShortGuardInterval, 'rtw89 RA: HT at 20 MHz on 2.4 GHz (sub-CCK rates, MCS 0-15, SGI) ' +
    IntToHex(Info.Mask, 16));
  SelectRates(@Elements[0], 0, False, $FF, 0, 0, 0, False, False, False, Info);
  Check((Info.Mode = RateModeOfdm) and (Info.Mask = $FF0), 'rtw89 RA: legacy OFDM only');
end;

procedure TestRealtekCommands;
begin
  TestWords;
  TestRates;
end;

end.
