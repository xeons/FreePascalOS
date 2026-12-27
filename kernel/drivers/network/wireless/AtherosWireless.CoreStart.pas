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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The firmware's start (ath10k_core_start from the BMI on), what
  ath10k_start sends once it runs (the pdev parameters, the antennas,
  the regulatory domain), and the station interface
  (ath10k_add_interface, then mac80211's ieee80211_set_wmm_default).
  Linux starts the firmware twice (ath10k_core_probe_fw, then again from
  ath10k_start); it is started once here. Passive level under the
  configuration mutex.
}
unit AtherosWireless.CoreStart;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types,
  AtherosWireless.WmiPeerCommands;

{ ath10k_core_start (normal mode), after PowerUp. }
function StartCore(Device: PAtherosDevice): Integer;
{ ath10k_start's commands after ath10k_core_start. }
function StartRadio(Device: PAtherosDevice): Integer;
{ ath10k_add_interface for the station (vdev 0) and the default WMM
  parameters of an interface just opened. }
function AddStationInterface(Device: PAtherosDevice): Integer;
{ ath10k_conf_tx for mac80211's access category AccessCategory
  (Parameters' txop in mac80211's 32 us units). }
function ConfigureAccessCategory(Device: PAtherosDevice; AccessCategory: Integer;
  const Parameters: TWmiWmmAccessCategory): Integer;

implementation

uses
  Kernel.Timers,
  AtherosWireless.Registers,
  AtherosWireless.FirmwareFile,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.Capabilities,
  AtherosWireless.Regulatory,
  AtherosWireless.Pipes,
  AtherosWireless.Htc,
  AtherosWireless.Bmi,
  AtherosWireless.Boot,
  AtherosWireless.Wmi,
  AtherosWireless.HttReceiveRing,
  AtherosWireless.HttTransmit,
  AtherosWireless.Commands,
  AtherosWireless.Channels;

const
  { PEER_DEFAULT_STATS_UPDATE_PERIOD. }
  PeerStatsUpdatePeriod = 500;
  { ATH10K_QUIET_PERIOD_DEFAULT, ATH10K_QUIET_START_OFFSET. }
  QuietPeriod = 100;
  QuietStartOffset = 10;
  { WMI_STA_PS_PARAM_UAPSD's trigger and delivery bits by mac80211's
    access category (VO: AC3, VI: AC2, BE: AC1, BK: AC0), the user
    priority and WMM access category ath10k_conf_tx_uapsd gives them,
    and the slot of wmi_tlv_vdev_set_wmm_cmd (BE, BK, VI, VO). }
  UapsdBits: array[0..3] of LongWord = ($C0, $30, $0C, $03);
  UapsdPriorities: array[0..3] of LongWord = (7, 5, 2, 0);
  UapsdCategories: array[0..3] of LongWord = (3, 2, 1, 0);
  WmmSlots: array[0..3] of Integer = (3, 2, 0, 1);
  StaPowerSaveReceiveWakePolicyPollUapsd = 1;

{ ath10k_core_reset_rx_filter. }
function ResetReceiveFilter(Device: PAtherosDevice): Integer;
begin
  Result := CreateVdev(Device, 0);
  if Result <> 0 then
    Exit;
  Result := DeleteVdev(Device, 0);
  if Result <> 0 then
    Exit;
  Result := WmiBarrier(Device);
end;

function StartCore(Device: PAtherosDevice): Integer;
begin
  Result := LoadFirmware(Device);
  if Result <> 0 then
    Exit;
  if Device^.Stage <= StageBmi then
  begin
    Report(Device, 'stopped after the firmware download (ath10k.stage)');
    Exit(ErrorShutDown);
  end;
  InitializeHtc(Device);
  Result := BmiFinish(Device);
  if Result <> 0 then
    Exit;
  ResetHttTransmit(Device);
  ResetHttReceive(Device);
  { ath10k_pci_hif_start: interrupts, the receive buffers, ASPM back. }
  Device^.Started := True;
  EnableInterrupts(Device);
  PostAllReceiveBuffers(Device);
  RestoreLinkPowerManagement(Device);
  SetTimer(Device^.PollTimer, PollMilliseconds, Device^.PollCall);
  Result := HtcWaitTarget(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not wait for target: ', Result);
    Exit;
  end;
  Result := HttConnect(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to connect htt: ', Result);
    Exit;
  end;
  Result := WmiConnect(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not connect wmi: ', Result);
    Exit;
  end;
  Result := HtcStart(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to start htc: ', Result);
    Exit;
  end;
  Result := WmiWaitServiceReady(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'wmi service ready event not received: ', Result);
    Exit;
  end;
  Device^.InOrder := HasService(Device, ServiceRxFullReorder);
  if Device^.Stage <= StageFirmware then
  begin
    Report(Device, 'stopped after the service ready event (ath10k.stage)');
    Exit(ErrorShutDown);
  end;
  Result := WmiSendInit(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not send WMI init command: ', Result);
    Exit;
  end;
  Result := WmiWaitUnifiedReady(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'wmi unified ready event not received: ', Result);
    Exit;
  end;
  { No compat services for TLV firmware; no pdev_set_base_macaddr op. }
  Result := ResetReceiveFilter(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to reset rx filter: ', Result);
    Exit;
  end;
  Result := RefillHttRing(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to refill htt rx ring: ', Result);
    Exit;
  end;
  Result := HttSetup(Device);
  if Result <> 0 then
    ReportNumber(Device, 'failed to setup htt: ', Result);
end;

function StartRadio(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
  Oui: LongWord;
begin
  if (Device^.SystemCapabilities and SystemCapabilityRfkill) <> 0 then
  begin
    { ath10k_mac_rfkill_config. }
    Result := SetPdevParameter(Device, PdevHardwareRfkillConfig, RfkillConfiguration);
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to set rfkill config: ', Result);
      Exit;
    end;
  end;
  Result := SetPdevParameter(Device, PdevPmfQos, 1);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to enable PMF QOS: ', Result);
    Exit;
  end;
  Result := SetPdevParameter(Device, PdevDynamicBandwidth, 1);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to enable dynamic BW: ', Result);
    Exit;
  end;
  if HasService(Device, ServiceSpoofMacSupport) then
  begin
    Oui := (LongWord(Device^.MacAddress[0]) shl 16) or (LongWord(Device^.MacAddress[1]) shl 8) or
      Device^.MacAddress[2];
    Buffer := WmiBegin(Device);
    Result := WmiSend(Device, WmiScanProbeRequestOuiCommand, BuildScanProbeRequestOui(Buffer, Oui));
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to set prob req oui: ', Result);
      Exit;
    end;
  end;
  if HasService(Device, ServiceAdaptiveOcs) then
  begin
    Buffer := WmiBegin(Device);
    Result := WmiSend(Device, WmiAdaptiveOcsCommand, BuildAdaptiveOcs(Buffer, True));
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to enable adaptive qcs: ', Result);
      Exit;
    end;
  end;
  if HasService(Device, ServiceBurst) then
  begin
    Result := SetPdevParameter(Device, PdevBurstEnable, 0);
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to disable burst: ', Result);
      Exit;
    end;
  end;
  Result := SetPdevParameter(Device, PdevIdlePowerSaveConfig, 1);
  if (Result <> 0) and (Result <> ErrorNotSupported) then
  begin
    ReportNumber(Device, 'failed to enable idle_ps_config: ', Result);
    Exit;
  end;
  { __ath10k_set_antenna (its results are not checked). }
  SetPdevParameter(Device, PdevTransmitChainMask, Device^.ChainMask);
  SetPdevParameter(Device, PdevReceiveChainMask, Device^.ChainMask);
  Result := SetPdevParameter(Device, PdevArpAccessCategoryOverride, 0);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to set arp ac override parameter: ', Result);
    Exit;
  end;
  { No adaptive CCA: the firmware lacks ATH10K_FW_FEATURE_SUPPORTS_ADAPTIVE_CCA. }
  if HasFeature(Device^.Firmware, FeatureAdaptiveCca) then
    Report(Device, 'adaptive CCA not ported; left to the firmware');
  Result := SetPdevParameter(Device, PdevAniEnable, 1);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to enable ani by default: ', Result);
    Exit;
  end;
  if HasService(Device, ServicePeerStatsInfo) then
  begin
    Result := SetPdevParameter(Device, PdevPeerStatsUpdatePeriod, PeerStatsUpdatePeriod);
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to set peer stats period: ', Result);
      Exit;
    end;
  end;
  { BT coexistence only with ATH10K_FW_FEATURE_BTCOEX_PARAM, which no
    QCA6174/QCA9377 firmware has; no BB timing service on these. }
  Result := UpdateRegulatory(Device);
  { ath10k_thermal_set_throttling at throttle state 0: quiet mode off. }
  if HasService(Device, ServiceThermalThrottling) then
  begin
    Buffer := WmiBegin(Device);
    Result := WmiSend(Device, WmiPdevSetQuietModeCommand, BuildPdevSetQuietMode(Buffer, QuietPeriod, 0,
      QuietStartOffset, 0));
    if Result <> 0 then
      ReportNumber(Device, 'failed to set quiet mode: ', Result);
  end;
  Result := 0;
end;

{ ath10k_conf_tx_uapsd (Enable False: U-APSD is never asked for). }
function ConfigureUapsd(Device: PAtherosDevice; AccessCategory: Integer): Integer;
var
  Value: LongWord;
begin
  Device^.Uapsd := Device^.Uapsd and not UapsdBits[AccessCategory];
  Result := SetStaPowerSaveParameter(Device, StaPowerSaveUapsd, Device^.Uapsd);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to set uapsd params: ', Result);
    Exit;
  end;
  if Device^.Uapsd <> 0 then
    Value := StaPowerSaveReceiveWakePolicyPollUapsd
  else
    Value := StaPowerSaveReceiveWakePolicyWake;
  Result := SetStaPowerSaveParameter(Device, StaPowerSaveReceiveWakePolicy, Value);
  if Result <> 0 then
    ReportNumber(Device, 'failed to set rx wake param: ', Result);
  { ath10k_mac_vif_recalc_ps_wake_threshold. }
  if Device^.Uapsd <> 0 then
    Value := StaPowerSaveTransmitWakeThresholdNever
  else
    Value := StaPowerSaveTransmitWakeThresholdAlways;
  Result := SetStaPowerSaveParameter(Device, StaPowerSaveTransmitWakeThreshold, Value);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to recalc ps wake threshold: ', Result);
    Exit;
  end;
  { ath10k_mac_vif_recalc_ps_poll_count. }
  if Device^.Uapsd <> 0 then
    Value := StaPowerSavePsPollCountUapsd
  else
    Value := StaPowerSavePsPollCountNoMaximum;
  Result := SetStaPowerSaveParameter(Device, StaPowerSavePsPollCount, Value);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to recalc ps poll count: ', Result);
    Exit;
  end;
  { The firmware's U-APSD auto trigger turned off. }
  if HasService(Device, ServiceStaUapsdBasicAutoTrigger) or HasService(Device, ServiceStaUapsdVariableAutoTrigger) then
  begin
    Result := SendStaUapsdAutoTrigger(Device, UapsdCategories[AccessCategory], UapsdPriorities[AccessCategory]);
    if Result <> 0 then
      ReportNumber(Device, 'failed to set uapsd auto trigger: ', Result);
  end;
end;

function ConfigureAccessCategory(Device: PAtherosDevice; AccessCategory: Integer;
  const Parameters: TWmiWmmAccessCategory): Integer;
var
  Slot: ^TWmiWmmAccessCategory;
begin
  if (AccessCategory < 0) or (AccessCategory > 3) then
    Exit(ErrorInvalid);
  Slot := @Device^.Wmm[WmmSlots[AccessCategory]];
  Slot^.ContentionWindowMinimum := Parameters.ContentionWindowMinimum;
  Slot^.ContentionWindowMaximum := Parameters.ContentionWindowMaximum;
  Slot^.Aifs := Parameters.Aifs;
  { The hardware's TXOP is in microseconds, mac80211's in 32 us. }
  Slot^.Txop := Parameters.Txop * 32;
  Result := SendWmm(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to set vdev wmm params: ', Result);
    Exit;
  end;
  Result := ConfigureUapsd(Device, AccessCategory);
  if Result <> 0 then
    ReportNumber(Device, 'failed to set sta uapsd: ', Result);
end;

{ get_nss_from_chainmask. }
function StreamsOfChainMask(ChainMask: LongWord): LongWord;
begin
  if (ChainMask and $F) = $F then
    Result := 4
  else if (ChainMask and $7) = $7 then
    Result := 3
  else if (ChainMask and $3) = $3 then
    Result := 2
  else
    Result := 1;
end;

function AddStationInterface(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
  AccessCategory: Integer;
  Parameters: TWmiWmmAccessCategory;
begin
  Device^.VdevId := 0;
  Result := CreateVdev(Device, Device^.VdevId);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to create WMI vdev: ', Result);
    Exit;
  end;
  Device^.VdevCreated := True;
  { No VDEV_DISABLE_4_ADDR_SRC_LRN service on TLV firmware. }
  if HasService(Device, ServiceStaKeepAlive) then
  begin
    { ath10k_mac_vif_disable_keepalive: mac80211 polls an idle link. }
    Buffer := WmiBegin(Device);
    Result := WmiSend(Device, WmiStaKeepAliveCommand, BuildStaKeepAlive(Buffer, Device^.VdevId, 1,
      StaKeepAliveMethodNullFrame, StaKeepAliveIntervalDisable));
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to disable keepalive on vdev: ', Result);
      Exit;
    end;
  end;
  { ath10k_update_vif_offload: native wifi frames (an error ignored). }
  SetVdevParameter(Device, VdevTransmitEncapsulation, EncapsulationNativeWifi);
  if Device^.ChainMask <> 0 then
  begin
    Result := SetVdevParameter(Device, VdevSpatialStreams, StreamsOfChainMask(Device^.ChainMask));
    if Result <> 0 then
    begin
      ReportNumber(Device, 'failed to set vdev nss: ', Result);
      Exit;
    end;
  end;
  Result := SetStaPowerSaveParameter(Device, StaPowerSaveReceiveWakePolicy, StaPowerSaveReceiveWakePolicyWake);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to set vdev rx wake policy: ', Result);
    Exit;
  end;
  Result := SetStaPowerSaveParameter(Device, StaPowerSaveTransmitWakeThreshold,
    StaPowerSaveTransmitWakeThresholdAlways);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to recalc ps wake threshold: ', Result);
    Exit;
  end;
  Result := SetStaPowerSaveParameter(Device, StaPowerSavePsPollCount, StaPowerSavePsPollCountNoMaximum);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to recalc ps poll count: ', Result);
    Exit;
  end;
  { ath10k_mac_set_txbf_conf: nothing before association for TLV
    firmware (WMI_TXBF_CONF_AFTER_ASSOC). }
  Result := SetVdevParameter(Device, VdevRtsThreshold, $FFFFFFFF);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to set rts threshold for vdev: ', Result);
    Exit;
  end;
  { bss_conf.txpower is INT_MIN until a channel: no txpower yet. }
  Device^.TransmitPower := 0;
  { ieee80211_set_wmm_default for a station just opened: no QoS, no
    channel (not 11b). }
  for AccessCategory := 0 to 3 do
  begin
    DefaultWmmParameters(AccessCategory, False, False, Parameters);
    ConfigureAccessCategory(Device, AccessCategory, Parameters);
  end;
  Result := 0;
end;

end.
