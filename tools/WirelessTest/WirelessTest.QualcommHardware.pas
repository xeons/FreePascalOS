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
  ath11k's PCI side (QualcommWireless.Hardware) against Linux: the MHI
  controller configurations against ath11k/mhi.c's tables compiled on
  the host (WirelessTest.QualcommLayouts.inc), the hardware parameter
  table generated from core.c, the revision read, the window register
  and the reset sequence against a modelled BAR.
}
unit WirelessTest.QualcommHardware;

{$mode objfpc}{$H+}

interface

procedure TestQualcommHardware;

implementation

uses
  SysUtils,
  TestChecks,
  Mhi.Definitions,
  Mhi.Host,
  QualcommWireless.HardwareTables,
  QualcommWireless.Hardware;

{$I WirelessTest.QualcommLayouts.inc}

type
  TBarModel = record
    Registers: array[0..$1FFFFF div 4] of LongWord;
  end;

var
  Bar: TBarModel;
  Log: string;

function BarRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := Bar.Registers[Offset div 4];
end;

procedure BarWrite(Context: Pointer; Offset, Value: LongWord);
begin
  Bar.Registers[Offset div 4] := Value;
  Log := Log + 'w' + IntToHex(Offset, 5) + '=' + IntToHex(Value, 8) + ' ';
end;

procedure BarDelay(Context: Pointer; Milliseconds: LongWord);
begin
  Log := Log + 'd' + IntToStr(Milliseconds) + ' ';
end;

procedure CheckMhiConfiguration(Revision: LongWord; const Chip: string; MaximumChannels, TimeoutMs, BufferLength,
  Channels, Events: Int64; const ChannelValues: array of Int64; const EventValues: array of Int64);
var
  Configuration: TMhiControllerConfiguration;
  Index: Integer;
begin
  Check(Ath11kMhiConfiguration(Revision, Configuration), 'ath11k hw: ' + Chip + ' has an MHI configuration');
  Check((Configuration.MaximumChannels = MaximumChannels) and (Configuration.TimeoutMs = TimeoutMs) and
    (Configuration.BufferLength = BufferLength) and (Configuration.ChannelCount = Channels) and
    (Configuration.EventCount = Events), 'ath11k hw: ath11k_mhi_config_' + Chip + ' is Linux''s');
  for Index := 0 to 1 do
    with Configuration.Channels[Index] do
      Check((Number = ChannelValues[Index * 8 + 0]) and (Elements = ChannelValues[Index * 8 + 1]) and
        (EventRing = ChannelValues[Index * 8 + 2]) and (Direction = ChannelValues[Index * 8 + 3]) and
        (ChannelValues[Index * 8 + 4] = 0) and (ExecutionMask = ChannelValues[Index * 8 + 5]) and
        (PollConfiguration = ChannelValues[Index * 8 + 6]) and (Doorbell = ChannelValues[Index * 8 + 7]),
        'ath11k hw: ath11k_mhi_channels_' + Chip + '[' + IntToStr(Index) + '] is Linux''s');
  for Index := 0 to 1 do
    with Configuration.Events[Index] do
      Check((Elements = EventValues[Index * 6 + 0]) and (ModerationMs = EventValues[Index * 6 + 1]) and
        (Vector = EventValues[Index * 6 + 2]) and (EventValues[Index * 6 + 3] = 0) and
        (Mode = EventValues[Index * 6 + 4]) and (DataType = EventValues[Index * 6 + 5]),
        'ath11k hw: ath11k_mhi_events_' + Chip + '[' + IntToStr(Index) + '] is Linux''s');
end;

procedure TestMhiConfigurations;
begin
  CheckMhiConfiguration(Ath11kHardwareQca6390Hw20, 'qca6390', QcomValue_ath11k_mhi_config_qca6390_max_channels,
    QcomValue_ath11k_mhi_config_qca6390_timeout_ms, QcomValue_ath11k_mhi_config_qca6390_buf_len,
    QcomValue_ath11k_mhi_config_qca6390_num_channels, QcomValue_ath11k_mhi_config_qca6390_num_events,
    [QcomValue_ath11k_mhi_channels_qca6390_0_num, QcomValue_ath11k_mhi_channels_qca6390_0_num_elements,
     QcomValue_ath11k_mhi_channels_qca6390_0_event_ring, QcomValue_ath11k_mhi_channels_qca6390_0_dir,
     QcomValue_ath11k_mhi_channels_qca6390_0_type, QcomValue_ath11k_mhi_channels_qca6390_0_ee_mask,
     QcomValue_ath11k_mhi_channels_qca6390_0_pollcfg, QcomValue_ath11k_mhi_channels_qca6390_0_doorbell,
     QcomValue_ath11k_mhi_channels_qca6390_1_num, QcomValue_ath11k_mhi_channels_qca6390_1_num_elements,
     QcomValue_ath11k_mhi_channels_qca6390_1_event_ring, QcomValue_ath11k_mhi_channels_qca6390_1_dir,
     QcomValue_ath11k_mhi_channels_qca6390_1_type, QcomValue_ath11k_mhi_channels_qca6390_1_ee_mask,
     QcomValue_ath11k_mhi_channels_qca6390_1_pollcfg, QcomValue_ath11k_mhi_channels_qca6390_1_doorbell],
    [QcomValue_ath11k_mhi_events_qca6390_0_num_elements, QcomValue_ath11k_mhi_events_qca6390_0_irq_moderation_ms,
     QcomValue_ath11k_mhi_events_qca6390_0_irq, QcomValue_ath11k_mhi_events_qca6390_0_channel,
     QcomValue_ath11k_mhi_events_qca6390_0_mode, QcomValue_ath11k_mhi_events_qca6390_0_data_type,
     QcomValue_ath11k_mhi_events_qca6390_1_num_elements, QcomValue_ath11k_mhi_events_qca6390_1_irq_moderation_ms,
     QcomValue_ath11k_mhi_events_qca6390_1_irq, QcomValue_ath11k_mhi_events_qca6390_1_channel,
     QcomValue_ath11k_mhi_events_qca6390_1_mode, QcomValue_ath11k_mhi_events_qca6390_1_data_type]);
  CheckMhiConfiguration(Ath11kHardwareQcn9074Hw10, 'qcn9074', QcomValue_ath11k_mhi_config_qcn9074_max_channels,
    QcomValue_ath11k_mhi_config_qcn9074_timeout_ms, QcomValue_ath11k_mhi_config_qcn9074_buf_len,
    QcomValue_ath11k_mhi_config_qcn9074_num_channels, QcomValue_ath11k_mhi_config_qcn9074_num_events,
    [QcomValue_ath11k_mhi_channels_qcn9074_0_num, QcomValue_ath11k_mhi_channels_qcn9074_0_num_elements,
     QcomValue_ath11k_mhi_channels_qcn9074_0_event_ring, QcomValue_ath11k_mhi_channels_qcn9074_0_dir,
     QcomValue_ath11k_mhi_channels_qcn9074_0_type, QcomValue_ath11k_mhi_channels_qcn9074_0_ee_mask,
     QcomValue_ath11k_mhi_channels_qcn9074_0_pollcfg, QcomValue_ath11k_mhi_channels_qcn9074_0_doorbell,
     QcomValue_ath11k_mhi_channels_qcn9074_1_num, QcomValue_ath11k_mhi_channels_qcn9074_1_num_elements,
     QcomValue_ath11k_mhi_channels_qcn9074_1_event_ring, QcomValue_ath11k_mhi_channels_qcn9074_1_dir,
     QcomValue_ath11k_mhi_channels_qcn9074_1_type, QcomValue_ath11k_mhi_channels_qcn9074_1_ee_mask,
     QcomValue_ath11k_mhi_channels_qcn9074_1_pollcfg, QcomValue_ath11k_mhi_channels_qcn9074_1_doorbell],
    [QcomValue_ath11k_mhi_events_qcn9074_0_num_elements, QcomValue_ath11k_mhi_events_qcn9074_0_irq_moderation_ms,
     QcomValue_ath11k_mhi_events_qcn9074_0_irq, QcomValue_ath11k_mhi_events_qcn9074_0_channel,
     QcomValue_ath11k_mhi_events_qcn9074_0_mode, QcomValue_ath11k_mhi_events_qcn9074_0_data_type,
     QcomValue_ath11k_mhi_events_qcn9074_1_num_elements, QcomValue_ath11k_mhi_events_qcn9074_1_irq_moderation_ms,
     QcomValue_ath11k_mhi_events_qcn9074_1_irq, QcomValue_ath11k_mhi_events_qcn9074_1_channel,
     QcomValue_ath11k_mhi_events_qcn9074_1_mode, QcomValue_ath11k_mhi_events_qcn9074_1_data_type]);
  Check((QcomValue_ath11k_mhi_channels_qca6390_0_lpm_notify = 0) and
    (QcomValue_ath11k_mhi_channels_qca6390_0_offload_channel = 0) and
    (QcomValue_ath11k_mhi_channels_qca6390_0_doorbell_mode_switch = 0) and
    (QcomValue_ath11k_mhi_channels_qca6390_0_wake_capable = 0) and
    (QcomValue_ath11k_mhi_events_qca6390_0_hardware_event = 0) and
    (QcomValue_ath11k_mhi_events_qca6390_1_hardware_event = 0) and
    (QcomValue_ath11k_mhi_events_qca6390_0_client_managed = 0),
    'ath11k hw: no LPM notify, offload, doorbell mode switch, wake or hardware events (the MHI host has none)');
end;

procedure ResetBar(Access: Pointer);
begin
  FillChar(Bar.Registers, SizeOf(Bar.Registers), 0);
  Log := '';
end;

procedure SetUpAccess(out Access: TAth11kRegisterAccess; Revision: LongWord);
begin
  Access := Default(TAth11kRegisterAccess);
  Access.ReadBar := @BarRead;
  Access.WriteBar := @BarWrite;
  Access.Delay := @BarDelay;
  Access.Parameters := Ath11kFindParameters(Revision);
  if Access.Parameters <> nil then
    Access.Registers := @Ath11kRegisterTables[Access.Parameters^.RegisterTable];
end;

procedure TestRevisions;
var
  Access: TAth11kRegisterAccess;
  Major, Minor, SubVersion: LongWord;

  function Revision(Device: Word; Version, Sub: LongWord): Integer;
  begin
    ResetBar(nil);
    Bar.Registers[TcsrSocHardwareVersion div 4] := Version;
    { TCSR_SOC_HW_SUB_VER goes through window 0x32: offset 0x10010 of it. }
    Bar.Registers[(Ath11kPciWindowStart + (TcsrSocHardwareSubVersion and Ath11kPciWindowRangeMask)) div 4] := Sub;
    Access.RegisterWindow := 0;
    Result := Ath11kReadHardwareRevision(Access, Device, Major, Minor, SubVersion);
  end;

begin
  SetUpAccess(Access, Ath11kHardwareQca6390Hw20);
  Access.Parameters := nil;
  Check(Revision(Qca6390DeviceId, $200, 0) = Ath11kHardwareQca6390Hw20, 'ath11k hw: QCA6390 2.0');
  Check(Revision(Qca6390DeviceId, $100, 0) = Ath11kUnsupported, 'ath11k hw: QCA6390 1.x refused');
  Check(Revision(Wcn6855DeviceId, $201, 0) = Ath11kHardwareWcn6855Hw20, 'ath11k hw: WCN6855 2.0');
  Check(Revision(Wcn6855DeviceId, $210, 0) = Ath11kHardwareWcn6855Hw21, 'ath11k hw: WCN6855 2.1');
  Check(Revision(Wcn6855DeviceId, $211, $1019B0E1) = Ath11kHardwareQca2066Hw21, 'ath11k hw: QCA2066 2.1');
  Check(Revision(Wcn6855DeviceId, $210, $001E60E1) = Ath11kHardwareQca6698aqHw21, 'ath11k hw: QCA6698AQ 2.1');
  Check(Pos('w0310C=40000032', Log) > 0, 'ath11k hw: TCSR_SOC_HW_SUB_VER read through window 0x32');
  Check(Revision(Wcn6855DeviceId, $220, 0) = Ath11kUnsupported, 'ath11k hw: WCN6855 2.2 refused');
  Check(Revision(Qcn9074DeviceId, 0, 0) = Ath11kHardwareQcn9074Hw10, 'ath11k hw: QCN9074 1.0');
  Check(Ath11kIsSupportedDevice($17CB, $1101) and Ath11kIsSupportedDevice($17CB, $1103) and
    Ath11kIsSupportedDevice($17CB, $1104) and not Ath11kIsSupportedDevice($17CB, $1105),
    'ath11k hw: ath11k_pci_id_table');
end;

procedure TestParameters;
var
  Parameters: PAth11kHardwareParameters;
  Revision: LongWord;
  Configuration: TMhiControllerConfiguration;
begin
  for Revision in [Ath11kHardwareQca6390Hw20, Ath11kHardwareQcn9074Hw10, Ath11kHardwareWcn6855Hw20,
    Ath11kHardwareWcn6855Hw21, Ath11kHardwareQca2066Hw21, Ath11kHardwareQca6698aqHw21] do
  begin
    Parameters := Ath11kFindParameters(Revision);
    Check((Parameters <> nil) and (Ath11kFindMsiConfiguration(Revision) <> nil) and
      Ath11kMhiConfiguration(Revision, Configuration), 'ath11k hw: revision ' + IntToStr(Revision) +
      ' has parameters, an MSI and an MHI configuration');
  end;
  Parameters := Ath11kFindParameters(Ath11kHardwareWcn6855Hw21);
  Check((StrPas(Parameters^.FirmwareDirectory) = 'WCN6855/hw2.1') and Parameters^.SupportsRegulatoryDatabase and
    not Parameters^.FixL1ss and Parameters^.M3FirmwareSupport and (Parameters^.QmiServiceInstance = 1),
    'ath11k hw: wcn6855 hw2.1''s parameters');
  Check(StrPas(Ath11kRegisterTableNames[Parameters^.RegisterTable]) = 'wcn6855_regs',
    'ath11k hw: wcn6855 hw2.1 uses wcn6855_regs');
  Parameters := Ath11kFindParameters(Ath11kHardwareQcn9074Hw10);
  Check(Parameters^.StaticWindowMap and (Parameters^.FirmwareMemoryMode = 2) and
    (StrPas(Ath11kRegisterTableNames[Parameters^.RegisterTable]) = 'qcn9074_regs'),
    'ath11k hw: qcn9074''s static window map, memory mode 2 and registers');
end;

procedure TestWindowAndReset;
var
  Access: TAth11kRegisterAccess;
  Value: LongWord;
  UserVectors, UserData, BaseVector: LongWord;
begin
  SetUpAccess(Access, Ath11kHardwareQca6390Hw20);
  ResetBar(nil);
  Bar.Registers[(Ath11kPciWindowStart + ($1F80504 and Ath11kPciWindowRangeMask)) div 4] := $1234;
  Value := Ath11kRead32(Access, WlaonWarmSoftwareEntry);
  Check((Value = $1234) and (Log = 'w0310C=4000003F '), 'ath11k hw: a windowed read selects window 0x3f once');
  Log := '';
  Ath11kRead32(Access, WlaonSocResetCause);
  Check(Log = '', 'ath11k hw: the same window is not selected again');
  SetUpAccess(Access, Ath11kHardwareQcn9074Hw10);
  ResetBar(nil);
  Ath11kWrite32(Access, HalSeqWcssUmacOffset + $10, 5);
  Check(Log = 'w180010=00000005 ', 'ath11k hw: QCN9074 reaches the UMAC through the third window');
  ResetBar(nil);
  Ath11kSelectStaticWindow(Access);
  Check(Log = 'w0310C=40014DC0 ', 'ath11k hw: QCN9074''s static window map (UMAC 0x14 << 12 | CE 0x37 << 6)');
  { The reset: the order of ath11k_pci_sw_reset's writes and delays. }
  SetUpAccess(Access, Ath11kHardwareQca6390Hw20);
  ResetBar(nil);
  Bar.Registers[(Ath11kPciWindowStart + (PciePcieParfLtssm and Ath11kPciWindowRangeMask)) div 4] := ParmLtssmValue;
  Ath11kSoftwareReset(Access, True);
  Check(Pos('d100 ', Log) = 1, 'ath11k hw: the reset starts with 100 ms');
  Check(Pos('w88228=FFFFFFFF', Log) > 0, 'ath11k hw: PCIE_PCIE_INT_ALL_CLEAR written');
  Check((Pos('w00360=00000000 w00368=00000000 w00394=00000000 w0039C=00000000', Log) > 0),
    'ath11k hw: the BHIe vectors cleared');
  Check(Pos('w03008=00000001 d10 w03008=00000000 d10', Log) > 0, 'ath11k hw: the SoC global reset toggles V');
  Check(Pos('w00038=00000002 d10 ', Log) = Length(Log) - Length('w00038=00000002 d10 ') + 1,
    'ath11k hw: MHICTRL reset last');
  Check(Ath11kUserMsiAssignment(Ath11kFindMsiConfiguration(Ath11kHardwareQca6390Hw20), 'CE', 64, UserVectors,
    UserData, BaseVector) and (UserVectors = 10) and (BaseVector = 3) and (UserData = 67),
    'ath11k hw: the CE MSI user (10 vectors from 3)');
  Check(not Ath11kUserMsiAssignment(Ath11kFindMsiConfiguration(Ath11kHardwareQcn9074Hw10), 'WAKE', 0, UserVectors,
    UserData, BaseVector), 'ath11k hw: QCN9074 has no WAKE user');
end;

procedure TestQualcommHardware;
begin
  TestMhiConfigurations;
  TestRevisions;
  TestParameters;
  TestWindowAndReset;
end;

end.
