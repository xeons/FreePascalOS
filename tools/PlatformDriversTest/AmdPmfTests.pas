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
  AMD PMF's logic (Drivers.AmdPmfCore) against a played SMU mailbox and
  APMF/APTS methods: the firmware buffers' sizes as pmf.h packs them,
  the mailbox's sequence and answers, the APMF interface, the static
  slider (V1 tables and V2 APTS states) for each profile and power
  source with the OS slider's event, auto mode's and CnQF's
  transitions, the SBIOS events, the views.
}
unit AmdPmfTests;

{$mode objfpc}{$H+}

interface

procedure RunAmdPmfTests;

implementation

uses
  SysUtils,
  Io.ViewText,
  Drivers.AmdPmfTypes,
  Drivers.AmdPmfCore,
  PlatformTestChecks;

type
  TSent = record
    Message: Byte;
    Argument: LongWord;
  end;

var
  Mailbox: array[0..$FFF] of LongWord;
  Reply: LongWord;
  StuckResponse: Boolean;
  GetValue: LongWord;
  Sent: array[0..255] of TSent;
  SentCount: LongInt;
  Slept: QWord;
  Source: LongInt;
  { APMF function n's buffer, APTS state n's. }
  ApmfBuffers: array[0..31] of array[0..255] of Byte;
  ApmfLengths: array[0..31] of LongWord;
  AptsBuffers: array[0..15] of array[0..63] of Byte;
  LastParam: array[0..63] of Byte;
  LastParamLength: LongWord;
  LastFunction: LongInt;
  CallCounts: array[0..31] of LongInt;
  MetricsBuffer: array[0..4095] of Byte;
  MetricsStartedWith: LongInt;
  { What the SMU puts in the table at SET_TRANSFER_TABLE. }
  TableApuPower, TableDgpuPower: LongWord;
  Logged: string;

function Read32(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := Mailbox[Offset div 4];
end;

procedure Write32(Context: Pointer; Offset, Value: LongWord);
begin
  Mailbox[Offset div 4] := Value;
  if Offset = PmfRegisterMessage then
  begin
    Sent[SentCount].Message := Value;
    Sent[SentCount].Argument := Mailbox[PmfRegisterArgument div 4];
    Inc(SentCount);
    if not StuckResponse then
      Mailbox[PmfRegisterResponse div 4] := Reply;
    Mailbox[PmfRegisterArgument div 4] := GetValue;
    if Value = PmfSetTransferTable then
    begin
      PLongWord(@MetricsBuffer[SmuPmfMetricsApuPowerOffset])^ := TableApuPower;
      PLongWord(@MetricsBuffer[SmuPmfMetricsDgpuPowerOffset])^ := TableDgpuPower;
    end;
  end;
end;

procedure SleepFor(Context: Pointer; Microseconds: LongWord);
begin
  Inc(Slept, Microseconds);
end;

function CallApmf(Context: Pointer; FunctionIndex: LongWord; Param: Pointer; ParamLength: LongWord;
  Output: Pointer; Capacity: LongWord; out Length: LongWord; out IsBuffer: Boolean): Boolean;
begin
  LastFunction := FunctionIndex;
  Inc(CallCounts[FunctionIndex]);
  LastParamLength := ParamLength;
  if Param <> nil then
    Move(Param^, LastParam[0], ParamLength);
  Length := ApmfLengths[FunctionIndex];
  IsBuffer := Length > 0;
  if (Output <> nil) and (Length > 0) then
    Move(ApmfBuffers[FunctionIndex][0], Output^, Length);
  Result := True;
end;

function CallApts(Context: Pointer; Index: LongWord; Output: Pointer; Capacity: LongWord;
  out Length: LongWord; out IsBuffer: Boolean): Boolean;
begin
  Length := SizeOf(TPmfAptsGranularOutput);
  IsBuffer := True;
  Move(AptsBuffers[Index][0], Output^, Length);
  Result := True;
end;

function PowerSource(Context: Pointer): LongInt;
begin
  Result := Source;
end;

var
  TheDevice: TPmfDevice;

function AllocateMetrics(Context: Pointer; Size: LongWord): Boolean;
begin
  TheDevice.MetricsTable := @MetricsBuffer[0];
  TheDevice.MetricsPhysical := $12345678000;
  Result := True;
end;

procedure StartMetrics(Context: Pointer; FirstDelayMilliseconds: LongWord);
begin
  MetricsStartedWith := FirstDelayMilliseconds;
end;

procedure Log(Context: Pointer; Text: PChar);
begin
  Logged := Logged + StrPas(Text) + #10;
end;

procedure Reset;
var
  Access: TPmfAccess;
begin
  FillChar(Mailbox, SizeOf(Mailbox), 0);
  FillChar(ApmfBuffers, SizeOf(ApmfBuffers), 0);
  FillChar(ApmfLengths, SizeOf(ApmfLengths), 0);
  FillChar(AptsBuffers, SizeOf(AptsBuffers), 0);
  FillChar(CallCounts, SizeOf(CallCounts), 0);
  Mailbox[PmfRegisterResponse div 4] := 1;
  Reply := PmfResultOk;
  StuckResponse := False;
  GetValue := 0;
  SentCount := 0;
  Slept := 0;
  Source := PowerSourceAc;
  MetricsStartedWith := -1;
  Logged := '';
  Access.Context := nil;
  Access.Read32 := @Read32;
  Access.Write32 := @Write32;
  Access.SleepMicroseconds := @SleepFor;
  Access.CallApmf := @CallApmf;
  Access.CallApts := @CallApts;
  Access.PowerSource := @PowerSource;
  Access.AllocateMetrics := @AllocateMetrics;
  Access.StartMetrics := @StartMetrics;
  Access.Log := @Log;
  InitializePmfDevice(TheDevice, Access);
  SelectPmfMailbox(TheDevice, AmdCpuIdPs);
end;

procedure SetBuffer(FunctionIndex: LongInt; constref Data; Size: LongWord);
begin
  Move(Data, ApmfBuffers[FunctionIndex][0], Size);
  PWord(@ApmfBuffers[FunctionIndex][0])^ := Size;
  ApmfLengths[FunctionIndex] := Size;
end;

procedure SetInterface(Functions: LongWord; Version: Word);
var
  Verify: TApmfVerifyInterface;
begin
  Verify.Size := SizeOf(Verify);
  Verify.Version := Version;
  Verify.NotificationMask := 0;
  Verify.SupportedFunctions := Functions;
  SetBuffer(ApmfFunctionVerifyInterface, Verify, SizeOf(Verify));
end;

function Bit(FunctionIndex: LongInt): LongWord;
begin
  Result := LongWord(1) shl (FunctionIndex - 1);
end;

procedure CheckSent(Index: LongInt; Message: Byte; Argument: LongWord; const What: string);
begin
  CheckNumber(Sent[Index].Message, Message, What + ' message');
  CheckNumber(Sent[Index].Argument, Argument, What + ' argument');
end;

procedure TestLayouts;
begin
  CheckNumber(SizeOf(TApmfVerifyInterface), 12, 'apmf_verify_interface');
  CheckNumber(SizeOf(TApmfSystemParameters), 15, 'apmf_system_params');
  CheckNumber(SizeOf(TApmfSbiosRequest), 31, 'apmf_sbios_req');
  CheckNumber(SizeOf(TApmfSbiosRequestV1), 72, 'apmf_sbios_req_v1');
  CheckNumber(SizeOf(TApmfSbiosRequestV2), 61, 'apmf_sbios_req_v2');
  CheckNumber(SizeOf(TApmfFanIndex), 7, 'apmf_fan_idx');
  CheckNumber(SizeOf(TApmfSpsPropertyGranular), 26, 'apmf_sps_prop_granular');
  CheckNumber(SizeOf(TApmfStaticSliderGranularOutput), 158, 'apmf_static_slider_granular_output');
  CheckNumber(SizeOf(TApmfStaticSliderGranularOutputV2), 10, 'apmf_static_slider_granular_output_v2');
  CheckNumber(SizeOf(TPmfAptsGranularOutput), 22, 'amd_pmf_apts_granular_output');
  CheckNumber(SizeOf(TOsPowerSlider), 3, 'os_power_slider');
  CheckNumber(SizeOf(TSbiosHeartbeatEventV2), 6, 'sbios_hb_event_v2');
  CheckNumber(SizeOf(TApmfAutoMode), 146, 'apmf_auto_mode');
  CheckNumber(SizeOf(TApmfCnqfPowerSet), 30, 'apmf_cnqf_power_set');
  CheckNumber(SizeOf(TApmfDynamicSliderOutput), 148, 'apmf_dyn_slider_output');
end;

procedure TestMailbox;
var
  Value: LongWord;
begin
  Reset;
  Check(SelectPmfMailbox(TheDevice, AmdCpuIdRmb), 'Rembrandt has the PMF mailbox');
  Check(not SelectPmfMailbox(TheDevice, $1630), 'Renoir has not');
  SelectPmfMailbox(TheDevice, AmdCpuId1ahM80hRoot);
  CheckNumber(TheDevice.MessageRegister, $A04, '1Ah M80h message register (V2)');
  CheckNumber(TheDevice.ArgumentRegisters[2], $AB0, '1Ah M80h third argument');
  SelectPmfMailbox(TheDevice, AmdCpuIdPs);
  CheckNumber(SendPmfCommand(TheDevice, PmfSetSpl, False, 25000, nil), 0, 'SET_SPL');
  CheckSent(0, $03, 25000, 'SET_SPL');
  GetValue := 54000;
  CheckNumber(SendPmfCommand(TheDevice, PmfGetSpl, True, 0, @Value), 0, 'GET_SPL');
  CheckNumber(Value, 54000, 'GET_SPL''s answer from the argument register');
  CheckNumber(Slept, 2000, 'the data waited for (usleep_range 2000)');
  Reply := PmfResultRejectBusy;
  CheckNumber(SendPmfCommand(TheDevice, PmfSetSpl, False, 1, nil), PmfErrorBusy, 'busy');
  Reply := PmfResultUnknown;
  Mailbox[PmfRegisterResponse div 4] := 1;
  CheckNumber(SendPmfCommand(TheDevice, PmfSetSpl, False, 1, nil), PmfErrorInvalid, 'unknown command');
  Reply := PmfResultRejectPrerequisite;
  CheckNumber(SendPmfCommand(TheDevice, PmfSetSpl, False, 1, nil), PmfErrorIo, 'prerequisite');
  Check(Pos('SMU cmd failed. err: 0xfd', Logged) > 0, 'the failure logged as the reference does');
  Mailbox[PmfRegisterResponse div 4] := 0;
  Slept := 0;
  CheckNumber(SendPmfCommand(TheDevice, PmfSetSpl, False, 1, nil), PmfErrorTimedOut, 'no answer');
  CheckNumber(Slept, 1000000, 'polled for 50 us x 20000');
  CheckNumber(FixedQ88FromInteger(45), 45 * 256, 'Q8.8');
end;

procedure TestInterface;
var
  Parameters: TApmfSystemParameters;
begin
  Reset;
  SetInterface(Bit(ApmfFunctionGetSystemParameters) or Bit(ApmfFunctionStaticSliderGranular), 1);
  FillChar(Parameters, SizeOf(Parameters), 0);
  Parameters.HeartbeatInterval := 30;
  SetBuffer(ApmfFunctionGetSystemParameters, Parameters, SizeOf(Parameters));
  CheckNumber(PmfAcpiInitialize(TheDevice), 0, 'apmf_acpi_init');
  CheckNumber(TheDevice.InterfaceVersion, 1, 'APMF V1');
  Check(PmfFunctionSupported(TheDevice, ApmfFunctionStaticSliderGranular), 'function 9 (bit 8)');
  Check(not PmfFunctionSupported(TheDevice, ApmfFunctionAutoMode), 'no auto mode');
  CheckNumber(TheDevice.HeartbeatInterval, 30, 'heartbeat interval');
  { A header smaller than the structure. }
  PWord(@ApmfBuffers[ApmfFunctionGetSystemParameters][0])^ := 10;
  CheckNumber(PmfAcpiInitialize(TheDevice), PmfErrorInvalid, 'a short buffer');
  ApmfLengths[ApmfFunctionVerifyInterface] := 0;
  CheckNumber(PmfAcpiInitialize(TheDevice), PmfErrorInvalid, 'not a buffer');
  Check(Pos('object is not a buffer', Logged) > 0, 'logged');
end;

procedure FillSlider;
var
  Output: TApmfStaticSliderGranularOutput;
  Index: LongInt;
begin
  FillChar(Output, SizeOf(Output), 0);
  for Index := 0 to 5 do
  begin
    Output.Properties[Index].Spl := 1000 * (Index + 1);
    Output.Properties[Index].Fppt := 1000 * (Index + 1) + 1;
    Output.Properties[Index].Sppt := 1000 * (Index + 1) + 2;
    Output.Properties[Index].SpptApuOnly := 1000 * (Index + 1) + 3;
    Output.Properties[Index].SttMinimum := 1000 * (Index + 1) + 4;
    Output.Properties[Index].SttSkinTemperature[0] := 40 + Index;
    Output.Properties[Index].SttSkinTemperature[1] := 50 + Index;
  end;
  SetBuffer(ApmfFunctionStaticSliderGranular, Output, SizeOf(Output));
end;

procedure TestStaticSlider;
var
  Buffer: array[0..1023] of Char;
  View: TViewText;
  Apts: TPmfAptsGranularOutput;
  States: TApmfStaticSliderGranularOutputV2;
begin
  Reset;
  SetInterface(Bit(ApmfFunctionStaticSliderGranular) or Bit(ApmfFunctionOsPowerSliderUpdate), 1);
  PmfAcpiInitialize(TheDevice);
  FillSlider;
  InitializePmfSps(TheDevice);
  { Balanced on AC: prop[0][1], the table's second entry. }
  CheckNumber(SentCount, 7, 'seven limits');
  CheckSent(0, PmfSetSpl, 2000, 'SPL');
  CheckSent(1, PmfSetFppt, 2001, 'FPPT');
  CheckSent(2, PmfSetSppt, 2002, 'SPPT');
  CheckSent(3, PmfSetSpptApuOnly, 2003, 'SPPT APU only');
  CheckSent(4, PmfSetSttMinimumLimit, 2004, 'STT minimum');
  CheckSent(5, PmfSetSttLimitApu, 41 shl 8, 'STT APU (Q8.8)');
  CheckSent(6, PmfSetSttLimitHs2, 51 shl 8, 'STT HS2 (Q8.8)');
  { Low power on battery: the OS slider's event, then prop[1][2]. }
  Source := PowerSourceDc;
  SentCount := 0;
  CheckNumber(SetPmfProfile(TheDevice, PmfProfileLowPower), 0, 'low-power');
  CheckNumber(LastFunction, ApmfFunctionOsPowerSliderUpdate, 'the OS slider''s event (the limits go to the SMU)');
  CheckNumber(CallCounts[ApmfFunctionOsPowerSliderUpdate], 1, 'APMF 8 called');
  CheckSent(0, PmfSetSpl, 6000, 'DC power saver SPL (sixth entry)');
  SentCount := 0;
  Source := PowerSourceAc;
  SetPmfProfile(TheDevice, PmfProfilePerformance);
  CheckNumber(LastParamLength, 3, 'os_power_slider is three bytes');
  CheckNumber(LastParam[2], 1 shl PmfAcBestPerformance, 'AC best performance (bit 4)');
  CheckSent(0, PmfSetSpl, 1000, 'AC performance SPL (first entry)');
  SetPmfProfile(TheDevice, PmfProfileQuiet);
  CheckNumber(LastParam[2], 1 shl PmfAcBetterBattery, 'quiet is the power saver');
  CheckNumber(SetPmfProfile(TheDevice, 1), PmfErrorUnsupported, 'cool is not offered');
  { current_power_limits reads the SMU. }
  SetPmfProfile(TheDevice, PmfProfileBalanced);
  GetValue := 7;
  StartViewText(View, @Buffer[0], SizeOf(Buffer));
  ViewPmfCurrentPowerLimits(TheDevice, View);
  CheckText(StrPas(@Buffer[0]), 'spl:7 fppt:7 sppt:7 sppt_apu_only:7 stt_min:7 stt[APU]:7 stt[HS2]: 7'#10,
    'current_power_limits');
  { V2: the state index per source and mode, the APTS state's limits. }
  Reset;
  SetInterface(Bit(ApmfFunctionStaticSliderGranular), 2);
  PmfAcpiInitialize(TheDevice);
  FillChar(States, SizeOf(States), 0);
  States.PowerStates[PowerSourceAc, PowerModeBalanced] := 4;
  States.PowerStates[PowerSourceAc, PowerModeBestPerformance] := 16;
  SetBuffer(ApmfFunctionStaticSliderGranular, States, SizeOf(States));
  FillChar(Apts, SizeOf(Apts), 0);
  Apts.Size := SizeOf(Apts);
  Apts.Value.PmfPpt := 33000;
  Apts.Value.PptPmfApuOnly := 30000;
  Apts.Value.SttMinimumLimit := 15000;
  Apts.Value.SttSkinTemperatureLimitApu := 45;
  Apts.Value.SttSkinTemperatureLimitHs2 := 48;
  Move(Apts, AptsBuffers[4][0], SizeOf(Apts));
  InitializePmfSps(TheDevice);
  CheckNumber(SentCount, 5, 'V2: five limits');
  CheckSent(0, PmfSetPmfPpt, 33000, 'PMF PPT');
  CheckSent(1, PmfSetPmfPptApuOnly, 30000, 'PMF PPT APU only');
  CheckSent(2, PmfSetSttMinimumLimit, 15000, 'V2 STT minimum');
  CheckSent(3, PmfSetSttLimitApu, 45 shl 8, 'V2 STT APU');
  CheckSent(4, PmfSetSttLimitHs2, 48 shl 8, 'V2 STT HS2');
  SentCount := 0;
  CheckNumber(SetPmfProfile(TheDevice, PmfProfilePerformance), PmfErrorInvalid, 'APTS index 16 is past the states');
  CheckNumber(SentCount, 0, 'nothing sent');
end;

procedure FillAutoMode;
var
  Output: TApmfAutoMode;
begin
  FillChar(Output, SizeOf(Output), 0);
  Output.BalancedToPerformance := 2000;
  Output.PerformanceToBalanced := 3000;
  Output.QuietToBalanced := 2000;
  Output.BalancedToQuiet := 5000;
  Output.PowerFloorPerformance := 30000;
  Output.PowerFloorBalanced := 20000;
  Output.PowerFloorQuiet := 10000;
  Output.PowerDeltaBalancedToPerformance := 0;
  Output.PowerDeltaPerformanceToBalanced := 5000;
  Output.PowerDeltaQuietToBalanced := 0;
  Output.PowerDeltaBalancedToQuiet := 5000;
  Output.SplPerformance := 45000;
  Output.SplBalanced := 30000;
  Output.SplQuiet := 15000;
  Output.SplPerformanceOnLap := 35000;
  Output.FanIdPerformance := 2;
  Output.FanIdBalanced := PmfFanIndexAuto;
  Output.FanIdQuiet := 0;
  SetBuffer(ApmfFunctionAutoMode, Output, SizeOf(Output));
end;

procedure PutMetrics(Apu, Dgpu: LongWord);
begin
  TableApuPower := Apu;
  TableDgpuPower := Dgpu;
end;

procedure TestAutoMode;
var
  Request: TApmfSbiosRequest;
  Index: LongInt;
begin
  Reset;
  SetInterface(Bit(ApmfFunctionAutoMode) or Bit(ApmfFunctionSbiosRequests) or Bit(ApmfFunctionSetFanIndex), 1);
  PmfAcpiInitialize(TheDevice);
  FillAutoMode;
  InitializePmfFeatures(TheDevice);
  CheckNumber(MetricsStartedWith, 3000, 'the metrics loop starts after three rounds');
  CheckSent(0, PmfSetDramAddressHigh, $123, 'DRAM address high');
  CheckSent(1, PmfSetDramAddressLow, $45678000, 'DRAM address low');
  CheckNumber(TheDevice.AutoMode.Transitions[AutoTransitionToQuiet].PowerThreshold, 15000,
    'to quiet: balanced floor - delta');
  CheckNumber(TheDevice.AutoMode.Transitions[AutoTransitionFromPerformanceToBalance].PowerThreshold, 25000,
    'performance to balanced: performance floor - delta');
  Check(TheDevice.AutoMode.Modes[AutoPerformance].FanControl.Manual, 'fan 2 is manual');
  Check(not TheDevice.AutoMode.Modes[AutoBalance].FanControl.Manual, 'FAN_INDEX_AUTO is not');
  CheckNumber(PmfMovingAverage(TheDevice, 900), 900, 'the first sample fills the history');
  CheckNumber(PmfMovingAverage(TheDevice, 0), 600, 'then a moving average of three');
  { AMT on from the firmware. }
  FillChar(Request, SizeOf(Request), 0);
  Request.PendingRequest := 1 shl ApmfAmtNotification;
  Request.AmtEvent := 1;
  SetBuffer(ApmfFunctionSbiosRequests, Request, SizeOf(Request));
  SentCount := 0;
  HandlePmfSbiosEvent(TheDevice);
  Check(TheDevice.AmtEnabled, 'AMT enabled');
  CheckSent(0, PmfSetSpl, 30000, 'the balanced mode applied');
  CheckNumber(LastFunction, ApmfFunctionSetFanIndex, 'and its fan');
  CheckNumber(LastParam[2], 0, 'FAN_INDEX_AUTO: not manual');
  { A heavy load: performance after balanced_to_perf (2 s). }
  TheDevice.SocketPowerHistoryIndex := -1;
  TheDevice.StartTime := 0;
  PutMetrics(25000, 10000);
  SentCount := 0;
  for Index := 1 to 3 do
    SamplePmfMetrics(TheDevice, Index * 1000);
  CheckNumber(TheDevice.AutoMode.CurrentMode, AutoPerformance, 'performance after 2 s over the balanced floor');
  CheckSent(2, PmfSetSpl, 45000, 'the performance SPL at the second sample (after its transfer)');
  CheckSent(0, PmfSetTransferTable, PmfMetricsTableId, 'the table transferred first');
  { CQL: on the lap. }
  Request.PendingRequest := 1 shl ApmfCqlNotification;
  Request.CqlEvent := 1;
  SetBuffer(ApmfFunctionSbiosRequests, Request, SizeOf(Request));
  SentCount := 0;
  HandlePmfSbiosEvent(TheDevice);
  CheckNumber(TheDevice.AutoMode.Transitions[AutoTransitionToPerformance].TargetMode, AutoPerformanceOnLap,
    'performance means on the lap');
  CheckSent(0, PmfSetSpl, 35000, 'the on-lap limits');
  { AMT off: the static slider's, when offered (not here: nothing). }
  Request.PendingRequest := 1 shl ApmfAmtNotification;
  Request.AmtEvent := 0;
  SetBuffer(ApmfFunctionSbiosRequests, Request, SizeOf(Request));
  SentCount := 0;
  HandlePmfSbiosEvent(TheDevice);
  Check(not TheDevice.AmtEnabled, 'AMT disabled');
  CheckNumber(SentCount, 0, 'no static slider to go back to');
end;

procedure TestCnqf;
var
  Output: TApmfDynamicSliderOutput;
  Index: LongInt;
  Buffer: array[0..63] of Char;
  View: TViewText;
begin
  Reset;
  SetInterface(Bit(ApmfFunctionDynamicSliderAc) or Bit(ApmfFunctionStaticSliderGranular), 1);
  PmfAcpiInitialize(TheDevice);
  FillSlider;
  FillChar(Output, SizeOf(Output), 0);
  Output.Flags := 1;
  Output.PerformanceToTurbo := 1000;
  Output.BalancedToPerformance := 1000;
  Output.BalancedToQuiet := 60000;
  Output.QuietToBalanced := 1000;
  Output.PerformanceToBalanced := 60000;
  Output.TurboToPerformance := 60000;
  Output.PowerSets[ApmfCnqfTurbo].PowerFloor := 40000;
  Output.PowerSets[ApmfCnqfPerformance].PowerFloor := 30000;
  Output.PowerSets[ApmfCnqfBalance].PowerFloor := 20000;
  Output.PowerSets[ApmfCnqfQuiet].PowerFloor := 5000;
  Output.PowerSets[ApmfCnqfTurbo].Spl := 54000;
  Output.PowerSets[ApmfCnqfPerformance].Spl := 45000;
  Output.PowerSets[ApmfCnqfBalance].Spl := 30000;
  Output.PowerSets[ApmfCnqfBalance].FanId := PmfFanIndexAuto;
  SetBuffer(ApmfFunctionDynamicSliderAc, Output, SizeOf(Output));
  SentCount := 0;
  InitializePmfFeatures(TheDevice);
  Check(TheDevice.CnqfSupported and TheDevice.CnqfEnabled, 'CnQF on (the firmware''s flags)');
  CheckNumber(PmfCnqfPowerSource(TheDevice), PowerSourceAc, 'AC only: AC');
  CheckNumber(TheDevice.Cnqf.Transitions[PowerSourceAc, CnqfTransitionToTurbo].PowerThreshold, 30000,
    'to turbo: the performance floor');
  { Balanced: after a second at 35 W, performance (priority 1 before
    turbo's 0 needs 30 W too: turbo wins, priority order). }
  TheDevice.StartTime := 0;
  PutMetrics(35000, 0);
  SamplePmfMetrics(TheDevice, 1000);
  CheckNumber(TheDevice.Cnqf.CurrentMode, CnqfModeTurbo, 'turbo, the highest priority met');
  { Not balanced: CnQF leaves the user's choice alone. }
  TheDevice.CurrentProfile := PmfProfilePerformance;
  SentCount := 0;
  CheckNumber(TransitionPmfCnqf(TheDevice, 0, 1000), PmfErrorInvalid, 'not under performance');
  CheckNumber(SentCount, 0, 'nothing sent');
  TheDevice.CurrentProfile := PmfProfileBalanced;
  StartViewText(View, @Buffer[0], SizeOf(Buffer));
  ViewPmfCnqfEnable(TheDevice, View);
  CheckText(StrPas(@Buffer[0]), 'on'#10, 'cnqf_enable');
  SentCount := 0;
  CheckNumber(WritePmfCnqfEnable(TheDevice, 'off', 3), 3, 'echo off > cnqf_enable');
  Check(not TheDevice.CnqfEnabled, 'CnQF off');
  CheckSent(0, PmfSetSpl, 2000, 'the static slider''s balanced limits back');
  CheckNumber(WritePmfCnqfEnable(TheDevice, 'x', 1), PmfErrorInvalid, 'kstrtobool refuses');
  CheckNumber(WritePmfCnqfEnable(TheDevice, '1'#10, 2), 2, 'echo 1');
  Check(TheDevice.CnqfEnabled, 'CnQF on again');
  { The power source changed: CnQF holds it under balanced. }
  SentCount := 0;
  PmfPowerSourceChanged(TheDevice);
  CheckNumber(SentCount, 0, 'CnQF keeps the limits');
  TheDevice.CnqfEnabled := False;
  PmfPowerSourceChanged(TheDevice);
  CheckNumber(SentCount, 7, 'the static slider''s for the new source');
  for Index := 0 to 0 do;
end;

procedure TestHeartbeat;
begin
  Reset;
  CheckNumber(NotifyPmfHeartbeatV2(TheDevice, HeartbeatOnSuspend), 0, 'heartbeat V2 suspend');
  CheckNumber(LastFunction, ApmfFunctionSbiosHeartbeatV2, 'APMF 16');
  CheckNumber(LastParamLength, 6, 'six bytes');
  CheckNumber(LastParam[4], 1, 'suspend byte');
  CheckNumber(LastParam[2] + LastParam[3] + LastParam[5], 0, 'only it');
  CheckNumber(NotifyPmfHeartbeatV2(TheDevice, 9), PmfErrorInvalid, 'unknown flag');
end;

procedure RunAmdPmfTests;
begin
  TestLayouts;
  TestMailbox;
  TestInterface;
  TestStaticSlider;
  TestAutoMode;
  TestCnqf;
  TestHeartbeat;
end;

end.
