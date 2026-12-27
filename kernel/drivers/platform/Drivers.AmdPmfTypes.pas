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
  AMD's Platform Management Framework (drivers/platform/x86/amd/pmf,
  pmf.h): the SMU mailbox's messages, the APMF and APTS functions and
  the firmware's buffers, laid out as pmf.h packs them.
}
unit Drivers.AmdPmfTypes;

{$mode objfpc}
{$packrecords 1}

interface

const
  PmfPolicyBufferMaximumSize = $4B000;
  PmfPolicySignCookie = $31535024;
  PmfPolicyCookieOffset = $10;

  { The root complex's device ids (pmf_pci_ids). }
  AmdCpuIdRmb = $14B5;
  AmdCpuIdPs = $14E8;
  AmdCpuId1ahM20hRoot = $1507;
  AmdCpuId1ahM60hRoot = $1122;
  AmdCpuId1ahM80hRoot = $115B;

  { The mailbox (core.c). }
  PmfRegisterMessage = $A18;
  PmfRegisterResponse = $A78;
  PmfRegisterArgument = $A58;
  PmfRegisterMessageV2 = $A04;
  PmfRegisterResponseV2 = $A08;
  PmfRegisterArgument0V2 = $A0C;
  PmfRegisterArgument1V2 = $AAC;
  PmfRegisterArgument2V2 = $AB0;
  PmfMappingSize = $1000;
  PmfBaseAddressOffset = $10000;
  PmfBaseAddressLow = $13B102E8;
  PmfBaseAddressHigh = $13B102EC;
  PmfBaseAddressLowMask = $FFFF;
  PmfBaseAddressHighMask = $FFF00000;

  PmfResultOk = $01;
  PmfResultRejectBusy = $FC;
  PmfResultRejectPrerequisite = $FD;
  PmfResultUnknown = $FE;
  PmfResultFailed = $FF;
  PmfMessageDelayMicroseconds = 50;
  PmfResponseLoopMaximum = 20000;
  PmfDelayMinimumMicroseconds = 2000;
  PmfDelayMaximumMicroseconds = 3000;

  { APMF functions. }
  ApmfFunctionVerifyInterface = 0;
  ApmfFunctionGetSystemParameters = 1;
  ApmfFunctionSbiosRequests = 2;
  ApmfFunctionSbiosHeartbeat = 4;
  ApmfFunctionAutoMode = 5;
  ApmfFunctionSetFanIndex = 7;
  ApmfFunctionOsPowerSliderUpdate = 8;
  ApmfFunctionStaticSliderGranular = 9;
  ApmfFunctionDynamicSliderAc = 11;
  ApmfFunctionDynamicSliderDc = 12;
  ApmfFunctionNotifySmartPcUpdates = 14;
  ApmfFunctionSbiosHeartbeatV2 = 16;

  { SMU messages. }
  PmfSetSpl = $03;
  PmfSetSppt = $05;
  PmfSetFppt = $07;
  PmfGetSpl = $0B;
  PmfGetSppt = $0D;
  PmfGetFppt = $0F;
  PmfSetDramAddressHigh = $14;
  PmfSetDramAddressLow = $15;
  PmfSetTransferTable = $16;
  PmfSetSttMinimumLimit = $18;
  PmfSetSttLimitApu = $19;
  PmfSetSttLimitHs2 = $1A;
  PmfSetSpptApuOnly = $1D;
  PmfGetSpptApuOnly = $1E;
  PmfGetSttMinimumLimit = $1F;
  PmfGetSttLimitApu = $20;
  PmfGetSttLimitHs2 = $21;
  PmfSetP3t = $23;
  PmfSetPmfPpt = $25;
  PmfSetPmfPptApuOnly = $26;
  PmfGet1ahM80hMetricsTableLogSample = $0E;
  PmfGet1ahM80hMetricsTableDramAddress = $0F;

  { The OS slider's events (bits). }
  PmfDcBestPerformance = 0;
  PmfDcBetterPerformance = 1;
  PmfDcBatterySaver = 3;
  PmfAcBestPerformance = 4;
  PmfAcBetterPerformance = 5;
  PmfAcBetterBattery = 6;

  PmfFanIndexAuto = $FFFFFFFF;
  PmfArgumentNone = 0;
  PmfAverageSampleSize = 3;

  PmfInterfaceV1 = 1;
  PmfInterfaceV2 = 2;
  AptsMaximumStates = 16;
  PmfCustomBiosInputBits = $1FF80;
  PmfBiosInputsMaximum = 10;
  PmfMetricsTableId = 7;

  { acpi.c's SBIOS notifications. }
  ApmfCqlNotification = 2;
  ApmfAmtNotification = 3;

  { enum power_source, power_modes, power_modes_v2. }
  PowerSourceAc = 0;
  PowerSourceDc = 1;
  PowerSourceCount = 2;
  PowerModePerformance = 0;
  PowerModeBalancedPower = 1;
  PowerModePowerSaver = 2;
  PowerModeCount = 3;
  PowerModeBestPerformance = 0;
  PowerModeBalanced = 1;
  PowerModeBestPowerEfficiency = 2;
  PowerModeEnergySave = 3;
  PowerModeV2Count = 4;
  SttTemperatureApu = 0;
  SttTemperatureHs2 = 1;
  SttTemperatureCount = 2;
  SliderGet = 0;
  SliderSet = 1;

  { enum sbios_hb_v2. }
  HeartbeatOnLoad = 0;
  HeartbeatOnUnload = 1;
  HeartbeatOnSuspend = 2;
  HeartbeatOnResume = 3;

  { Auto mode (enum auto_mode_transition_priority, auto_mode_mode). }
  AutoTransitionToPerformance = 0;
  AutoTransitionFromQuietToBalance = 1;
  AutoTransitionToQuiet = 2;
  AutoTransitionFromPerformanceToBalance = 3;
  AutoTransitionCount = 4;
  AutoQuiet = 0;
  AutoBalance = 1;
  AutoPerformanceOnLap = 2;
  AutoPerformance = 3;
  AutoModeCount = 4;

  { CnQF (enum cnqf_trans_priority, cnqf_mode, apmf_cnqf_pos). }
  CnqfTransitionToTurbo = 0;
  CnqfTransitionFromBalanceToPerformance = 1;
  CnqfTransitionFromQuietToBalance = 2;
  CnqfTransitionToQuiet = 3;
  CnqfTransitionFromPerformanceToBalance = 4;
  CnqfTransitionFromTurboToPerformance = 5;
  CnqfTransitionCount = 6;
  CnqfModeQuiet = 0;
  CnqfModeBalance = 1;
  CnqfModePerformance = 2;
  CnqfModeTurbo = 3;
  CnqfModeCount = 4;
  ApmfCnqfTurbo = 0;
  ApmfCnqfPerformance = 1;
  ApmfCnqfBalance = 2;
  ApmfCnqfQuiet = 3;
  ApmfCnqfCount = 4;

  { The metrics tables' sizes and the socket power's place in the first
    (struct smu_pmf_metrics: apu_power, dgpu_power). }
  SmuPmfMetricsSize = 180;
  SmuPmfMetricsV2Size = 272;
  PmfMetricsV3Size = 3648;
  SmuPmfMetricsApuPowerOffset = 92;
  SmuPmfMetricsDgpuPowerOffset = 96;

type
  TApmfVerifyInterface = record
    Size: Word;
    Version: Word;
    NotificationMask: LongWord;
    SupportedFunctions: LongWord;
  end;

  TApmfSystemParameters = record
    Size: Word;
    ValidMask: LongWord;
    Flags: LongWord;
    CommandCode: Byte;
    HeartbeatInterval: LongWord;
  end;

  TApmfSbiosRequest = record
    Size: Word;
    PendingRequest: LongWord;
    Reserved: Byte;
    CqlEvent: Byte;
    AmtEvent: Byte;
    Fppt: LongWord;
    Sppt: LongWord;
    FpptApuOnly: LongWord;
    Spl: LongWord;
    SttMinimumLimit: LongWord;
    SkinTemperatureApu: Byte;
    SkinTemperatureHs2: Byte;
  end;

  TApmfSbiosRequestV1 = record
    Size: Word;
    PendingRequest: LongWord;
    Reserved: Byte;
    CqlEvent: Byte;
    AmtEvent: Byte;
    Fppt: LongWord;
    Sppt: LongWord;
    SpptApuOnly: LongWord;
    Spl: LongWord;
    SttMinimumLimit: LongWord;
    SkinTemperatureApu: Byte;
    SkinTemperatureHs2: Byte;
    EnableCnqf: Byte;
    CustomPolicy: array[0..PmfBiosInputsMaximum - 1] of LongWord;
  end;

  TApmfSbiosRequestV2 = record
    Size: Word;
    PendingRequest: LongWord;
    Reserved: Byte;
    PptPmf: LongWord;
    PptPmfApuOnly: LongWord;
    SttMinimumLimit: LongWord;
    SkinTemperatureApu: Byte;
    SkinTemperatureHs2: Byte;
    CustomPolicy: array[0..PmfBiosInputsMaximum - 1] of LongWord;
  end;

  TApmfFanIndex = record
    Size: Word;
    FanControlMode: Byte;
    FanControlIndex: LongWord;
  end;

  TApmfSpsPropertyGranular = record
    Fppt: LongWord;
    Sppt: LongWord;
    SpptApuOnly: LongWord;
    Spl: LongWord;
    SttMinimum: LongWord;
    SttSkinTemperature: array[0..SttTemperatureCount - 1] of Byte;
    FanId: LongWord;
  end;

  TApmfStaticSliderGranularOutput = record
    Size: Word;
    Properties: array[0..PowerSourceCount * PowerModeCount - 1] of TApmfSpsPropertyGranular;
  end;

  TApmfStaticSliderGranularOutputV2 = record
    Size: Word;
    PowerStates: array[0..PowerSourceCount - 1, 0..PowerModeV2Count - 1] of Byte;
  end;

  TPmfAptsOutput = record
    TableVersion: Word;
    FanTableIndex: LongWord;
    PmfPpt: LongWord;
    PptPmfApuOnly: LongWord;
    SttMinimumLimit: LongWord;
    SttSkinTemperatureLimitApu: Byte;
    SttSkinTemperatureLimitHs2: Byte;
  end;

  TPmfAptsGranularOutput = record
    Size: Word;
    Value: TPmfAptsOutput;
  end;

  TOsPowerSlider = record
    Size: Word;
    SliderEvent: Byte;
  end;

  TSbiosHeartbeatEventV2 = record
    Size: Word;
    Load: Byte;
    Unload: Byte;
    Suspend: Byte;
    Resume: Byte;
  end;

  TApmfAutoMode = record
    Size: Word;
    BalancedToPerformance: LongWord;
    PerformanceToBalanced: LongWord;
    QuietToBalanced: LongWord;
    BalancedToQuiet: LongWord;
    PowerFloorPerformance: LongWord;
    PowerFloorBalanced: LongWord;
    PowerFloorQuiet: LongWord;
    PowerDeltaBalancedToPerformance: LongWord;
    PowerDeltaPerformanceToBalanced: LongWord;
    PowerDeltaQuietToBalanced: LongWord;
    PowerDeltaBalancedToQuiet: LongWord;
    SttApuPerformanceOnLap: Byte;
    SttHs2PerformanceOnLap: Byte;
    SttApuPerformance: Byte;
    SttHs2Performance: Byte;
    SttApuBalanced: Byte;
    SttHs2Balanced: Byte;
    SttApuQuiet: Byte;
    SttHs2Quiet: Byte;
    SttMinimumLimitPerformanceOnLap: LongWord;
    SttMinimumLimitPerformance: LongWord;
    SttMinimumLimitBalanced: LongWord;
    SttMinimumLimitQuiet: LongWord;
    FpptPerformanceOnLap: LongWord;
    SpptPerformanceOnLap: LongWord;
    SplPerformanceOnLap: LongWord;
    SpptApuOnlyPerformanceOnLap: LongWord;
    FpptPerformance: LongWord;
    SpptPerformance: LongWord;
    SplPerformance: LongWord;
    SpptApuOnlyPerformance: LongWord;
    FpptBalanced: LongWord;
    SpptBalanced: LongWord;
    SplBalanced: LongWord;
    SpptApuOnlyBalanced: LongWord;
    FpptQuiet: LongWord;
    SpptQuiet: LongWord;
    SplQuiet: LongWord;
    SpptApuOnlyQuiet: LongWord;
    FanIdPerformance: LongWord;
    FanIdBalanced: LongWord;
    FanIdQuiet: LongWord;
  end;

  TApmfCnqfPowerSet = record
    PowerFloor: LongWord;
    Fppt: LongWord;
    Sppt: LongWord;
    SpptApuOnly: LongWord;
    Spl: LongWord;
    SttMinimumLimit: LongWord;
    SttSkinTemperature: array[0..SttTemperatureCount - 1] of Byte;
    FanId: LongWord;
  end;

  TApmfDynamicSliderOutput = record
    Size: Word;
    Flags: Word;
    PerformanceToTurbo: LongWord;
    BalancedToPerformance: LongWord;
    QuietToBalanced: LongWord;
    BalancedToQuiet: LongWord;
    PerformanceToBalanced: LongWord;
    TurboToPerformance: LongWord;
    PowerSets: array[0..ApmfCnqfCount - 1] of TApmfCnqfPowerSet;
  end;

  { The driver's own tables (not the firmware's layout). }
  TPmfPowerTableControl = record
    Spl: LongWord;
    Sppt: LongWord;
    Fppt: LongWord;
    SpptApuOnly: LongWord;
    SttMinimum: LongWord;
    SttSkinTemperature: array[0..SttTemperatureCount - 1] of LongWord;
  end;

  TPmfFanTableControl = record
    Manual: Boolean;
    FanId: LongWord;
  end;

  TAutoModeTransition = record
    TimeConstant: LongWord;
    PowerDelta: LongWord;
    PowerThreshold: LongWord;
    Timer: LongWord;
    Applied: Boolean;
    TargetMode: LongWord;
    ShiftingUp: Boolean;
  end;

  TPmfModeSettings = record
    PowerControl: TPmfPowerTableControl;
    FanControl: TPmfFanTableControl;
    PowerFloor: LongWord;
  end;

  TAutoModeConfiguration = record
    Transitions: array[0..AutoTransitionCount - 1] of TAutoModeTransition;
    Modes: array[0..AutoModeCount - 1] of TPmfModeSettings;
    CurrentMode: LongWord;
  end;

  TCnqfTransition = record
    TimeConstant: LongWord;
    PowerThreshold: LongWord;
    Timer: LongWord;
    TotalPower: LongWord;
    Count: LongWord;
    Priority: Boolean;
    ShiftingUp: Boolean;
    TargetMode: LongWord;
  end;

  TCnqfConfiguration = record
    Transitions: array[0..PowerSourceCount - 1, 0..CnqfTransitionCount - 1] of TCnqfTransition;
    Modes: array[0..PowerSourceCount - 1, 0..CnqfModeCount - 1] of TPmfModeSettings;
    CurrentMode: LongWord;
  end;

  TPmfStaticSliderGranular = record
    Properties: array[0..PowerSourceCount - 1, 0..PowerModeCount - 1] of TApmfSpsPropertyGranular;
  end;

implementation

end.
