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
  AMD PMF's logic (drivers/platform/x86/amd/pmf: core.c's mailbox,
  acpi.c, sps.c, auto-mode.c, cnqf.c, metrics.c's table), over the
  access the caller gives: the SMU mailbox's registers, the APMF and
  APTS methods, the power source. Plain Pascal, so the host test plays
  the firmware. The caller serialises every call (Linux's lock,
  update_mutex and cb_mutex as one).
}
unit Drivers.AmdPmfCore;

{$mode objfpc}

interface

uses
  Io.ViewText,
  Drivers.AmdPmfTypes;

const
  PmfErrorInvalid = -22;
  PmfErrorBusy = -16;
  PmfErrorIo = -5;
  PmfErrorTimedOut = -110;
  PmfErrorUnsupported = -95;
  PmfErrorNoMemory = -12;

  { Linux's platform profiles (Power.PlatformProfiles uses the same). }
  PmfProfileLowPower = 0;
  PmfProfileQuiet = 2;
  PmfProfileBalanced = 3;
  PmfProfileBalancedPerformance = 4;
  PmfProfilePerformance = 5;

type
  PPmfDevice = ^TPmfDevice;

  TPmfAccess = record
    Context: Pointer;
    Read32: function(Context: Pointer; Offset: LongWord): LongWord;
    Write32: procedure(Context: Pointer; Offset, Value: LongWord);
    SleepMicroseconds: procedure(Context: Pointer; Microseconds: LongWord);
    { Evaluates APMF(Function, Param or 0): False if evaluation failed;
      else IsBuffer and up to Capacity bytes of the buffer in Output,
      Length its whole length. }
    CallApmf: function(Context: Pointer; FunctionIndex: LongWord; Param: Pointer; ParamLength: LongWord;
      Output: Pointer; Capacity: LongWord; out Length: LongWord; out IsBuffer: Boolean): Boolean;
    { APTS(1, Index, 0), the same way. }
    CallApts: function(Context: Pointer; Index: LongWord; Output: Pointer; Capacity: LongWord;
      out Length: LongWord; out IsBuffer: Boolean): Boolean;
    { PowerSourceAc or PowerSourceDc (power_supply_is_system_supplied). }
    PowerSource: function(Context: Pointer): LongInt;
    { The metrics table's buffer: Size bytes the SMU writes; False if it
      cannot be had. Sets the device's MetricsTable and MetricsPhysical. }
    AllocateMetrics: function(Context: Pointer; Size: LongWord): Boolean;
    { The metrics loop starts after FirstDelay milliseconds. }
    StartMetrics: procedure(Context: Pointer; FirstDelayMilliseconds: LongWord);
    { dev_err, dev_warn and dev_info's text. }
    Log: procedure(Context: Pointer; Text: PChar);
  end;

  TPmfDevice = record
    Access: TPmfAccess;
    CpuId: LongWord;
    MessageRegister: LongWord;
    ResponseRegister: LongWord;
    ArgumentRegisters: array[0..2] of LongWord;
    SupportedFunctions: LongWord;
    InterfaceVersion: Word;
    Notifications: LongWord;
    HeartbeatInterval: LongInt;
    CurrentProfile: LongWord;
    AmtEnabled: Boolean;
    CnqfEnabled: Boolean;
    CnqfSupported: Boolean;
    SmartPcEnabled: Boolean;
    MetricsLoopMilliseconds: LongWord;
    MetricsTable: Pointer;
    MetricsPhysical: QWord;
    MetricsTableSize: LongWord;
    MetricsStarted: Boolean;
    DramLow: LongWord;
    DramHigh: LongWord;
    DramSize: LongWord;
    SocketPowerHistory: array[0..PmfAverageSampleSize - 1] of LongInt;
    SocketPowerHistoryIndex: LongInt;
    StartTime: Int64;
    { sps.c's, auto-mode.c's and cnqf.c's stores. }
    SpsStore: TPmfStaticSliderGranular;
    SpsStoreV2: TApmfStaticSliderGranularOutputV2;
    AptsStore: array[0..AptsMaximumStates - 1] of TPmfAptsOutput;
    AutoMode: TAutoModeConfiguration;
    Cnqf: TCnqfConfiguration;
  end;

  { The mailbox's registers for a root complex: False if not PMF's. }
function SelectPmfMailbox(var Device: TPmfDevice; CpuId: LongWord): Boolean;
procedure InitializePmfDevice(out Device: TPmfDevice; constref Access: TPmfAccess);
function PmfFunctionSupported(constref Device: TPmfDevice; Index: LongWord): Boolean;
function PmfSupportsAccumulatorMetrics(constref Device: TPmfDevice): Boolean;
function FixedQ88FromInteger(Value: LongWord): LongWord;
function SendPmfCommand(var Device: TPmfDevice; Message: Byte; Get: Boolean; Argument: LongWord;
  Data: PLongWord): LongInt;
function PmfCallStoreBuffer(var Device: TPmfDevice; FunctionIndex: LongWord; Destination: Pointer;
  Size: LongWord): LongInt;
function PmfCallVoid(var Device: TPmfDevice; FunctionIndex: LongWord; Param: Pointer; ParamLength: LongWord): Boolean;

{ acpi.c }
function PmfAcpiInitialize(var Device: TPmfDevice): LongInt;
function SendPmfHeartbeat(var Device: TPmfDevice): Boolean;
function NotifyPmfHeartbeatV2(var Device: TPmfDevice; Flag: Byte): LongInt;
function PmfUpdateFanIndex(var Device: TPmfDevice; Manual: Boolean; Index: LongWord): LongInt;
function PmfOsPowerSliderUpdate(var Device: TPmfDevice; Event: Byte): LongInt;
function PmfNeedsSbiosEvents(constref Device: TPmfDevice): Boolean;
procedure HandlePmfSbiosEvent(var Device: TPmfDevice);

{ sps.c }
procedure InitializePmfSps(var Device: TPmfDevice);
procedure UpdatePmfSlider(var Device: TPmfDevice; Operation: LongInt; Index: LongInt;
  var Table: TPmfStaticSliderGranular);
function SetPmfSpsPowerLimits(var Device: TPmfDevice): LongInt;
function GetPmfProfileMode(var Device: TPmfDevice): LongInt;
function PmfProfileIsBalanced(constref Device: TPmfDevice): Boolean;
function PmfPowerSliderUpdateEvent(var Device: TPmfDevice): LongInt;
function SetPmfProfile(var Device: TPmfDevice; Profile: LongWord): LongInt;

{ auto-mode.c }
procedure InitializePmfAutoMode(var Device: TPmfDevice);
procedure TransitionPmfAutoMode(var Device: TPmfDevice; SocketPower: LongInt; ElapsedMilliseconds: Int64);
procedure UpdatePmfToCql(var Device: TPmfDevice; IsCqlEvent: Boolean);
procedure ResetPmfAmt(var Device: TPmfDevice);
procedure HandlePmfAmt(var Device: TPmfDevice);
function PmfMovingAverage(var Device: TPmfDevice; SocketPower: LongInt): LongInt;

{ cnqf.c }
function InitializePmfCnqf(var Device: TPmfDevice): LongInt;
function TransitionPmfCnqf(var Device: TPmfDevice; SocketPower: LongInt; ElapsedMilliseconds: Int64): LongInt;
function PmfCnqfPowerSource(var Device: TPmfDevice): LongInt;
function WritePmfCnqfEnable(var Device: TPmfDevice; Text: PChar; Count: LongInt): LongInt;

{ metrics.c }
function SetPmfDramAddress(var Device: TPmfDevice; AllocateBuffer: Boolean): LongInt;
function GetPmfTableDramAddress(var Device: TPmfDevice): LongInt;
{ One round of amd_pmf_get_metrics at Now (milliseconds). }
procedure SamplePmfMetrics(var Device: TPmfDevice; Now: Int64);

{ core.c: amd_pmf_init_features is the static slider (when offered),
  Smart PC, then auto mode or CnQF (InitializePmfModes) when Smart PC
  is not on. }
function PmfOffersStaticSlider(constref Device: TPmfDevice): Boolean;
procedure InitializePmfFeatures(var Device: TPmfDevice);
procedure InitializePmfModes(var Device: TPmfDevice);
{ The power supply notifier (amd_pmf_pwr_src_notify_call). }
procedure PmfPowerSourceChanged(var Device: TPmfDevice);

{ Views: debugfs's current_power_limits (interface V1 only), sysfs's
  cnqf_enable (when CnQF is supported). }
procedure ViewPmfCurrentPowerLimits(var Device: TPmfDevice; var View: TViewText);
procedure ViewPmfCnqfEnable(var Device: TPmfDevice; var View: TViewText);

implementation

uses
  Runtime.Memory;

procedure Say(var Device: TPmfDevice; constref View: TViewText);
begin
  if Assigned(Device.Access.Log) then
    Device.Access.Log(Device.Access.Context, View.Buffer);
end;

procedure SayText(var Device: TPmfDevice; Text: PChar);
begin
  if Assigned(Device.Access.Log) then
    Device.Access.Log(Device.Access.Context, Text);
end;

procedure SayNumber(var Device: TPmfDevice; Text: PChar; Value: Int64; Hex: Boolean; Tail: PChar);
var
  Buffer: array[0..159] of Char;
  View: TViewText;
begin
  StartViewText(View, @Buffer[0], SizeOf(Buffer));
  AddViewText(View, Text);
  if Hex then
    AddViewHex(View, QWord(Value), 1)
  else
    AddViewSigned(View, Value);
  AddViewText(View, Tail);
  Say(Device, View);
end;

function SelectPmfMailbox(var Device: TPmfDevice; CpuId: LongWord): Boolean;
begin
  Result := True;
  case CpuId of
    AmdCpuIdRmb, AmdCpuIdPs, AmdCpuId1ahM20hRoot, AmdCpuId1ahM60hRoot:
      begin
        Device.MessageRegister := PmfRegisterMessage;
        Device.ResponseRegister := PmfRegisterResponse;
        Device.ArgumentRegisters[0] := PmfRegisterArgument;
        Device.ArgumentRegisters[1] := 0;
        Device.ArgumentRegisters[2] := 0;
      end;
    AmdCpuId1ahM80hRoot:
      begin
        Device.MessageRegister := PmfRegisterMessageV2;
        Device.ResponseRegister := PmfRegisterResponseV2;
        Device.ArgumentRegisters[0] := PmfRegisterArgument0V2;
        Device.ArgumentRegisters[1] := PmfRegisterArgument1V2;
        Device.ArgumentRegisters[2] := PmfRegisterArgument2V2;
      end;
  else
    Exit(False);
  end;
  Device.CpuId := CpuId;
end;

procedure InitializePmfDevice(out Device: TPmfDevice; constref Access: TPmfAccess);
begin
  FillMemory(@Device, SizeOf(Device), 0);
  Device.Access := Access;
  Device.CurrentProfile := PmfProfileBalanced;
  Device.MetricsLoopMilliseconds := 1000;
  Device.SocketPowerHistoryIndex := -1;
end;

function PmfFunctionSupported(constref Device: TPmfDevice; Index: LongWord): Boolean;
begin
  { Bit n: function n + 1. }
  if (Index = 0) or (Index > 32) then
    Exit(False);
  Result := (Device.SupportedFunctions and (LongWord(1) shl (Index - 1))) <> 0;
end;

function PmfSupportsAccumulatorMetrics(constref Device: TPmfDevice): Boolean;
begin
  Result := Device.CpuId = AmdCpuId1ahM80hRoot;
end;

function FixedQ88FromInteger(Value: LongWord): LongWord;
begin
  Result := Value shl 8;
end;

function ReadRegister(var Device: TPmfDevice; Offset: LongWord): LongWord;
begin
  Result := Device.Access.Read32(Device.Access.Context, Offset);
end;

procedure WriteRegister(var Device: TPmfDevice; Offset, Value: LongWord);
begin
  Device.Access.Write32(Device.Access.Context, Offset, Value);
end;

{ readx_poll_timeout(ioread32, resp, val, val != 0, 50, 50 * 20000). }
function PollResponse(var Device: TPmfDevice; out Value: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    Value := ReadRegister(Device, Device.ResponseRegister);
    if Value <> 0 then
      Exit(True);
    if Waited >= PmfMessageDelayMicroseconds * PmfResponseLoopMaximum then
      Exit(False);
    Device.Access.SleepMicroseconds(Device.Access.Context, PmfMessageDelayMicroseconds);
    Inc(Waited, PmfMessageDelayMicroseconds);
  until False;
end;

function SendPmfCommand(var Device: TPmfDevice; Message: Byte; Get: Boolean; Argument: LongWord;
  Data: PLongWord): LongInt;
var
  Value: LongWord;
begin
  if not PollResponse(Device, Value) then
  begin
    SayText(Device, 'failed to talk to SMU');
    Exit(PmfErrorTimedOut);
  end;
  WriteRegister(Device, Device.ResponseRegister, 0);
  WriteRegister(Device, Device.ArgumentRegisters[0], Argument);
  WriteRegister(Device, Device.MessageRegister, Message);
  if not PollResponse(Device, Value) then
  begin
    SayText(Device, 'SMU response timed out');
    Exit(PmfErrorTimedOut);
  end;
  Result := 0;
  case Value of
    PmfResultOk:
      if Get then
      begin
        { PMFW may take longer to give the data back. }
        Device.Access.SleepMicroseconds(Device.Access.Context, PmfDelayMinimumMicroseconds);
        if Data <> nil then
          Data^ := ReadRegister(Device, Device.ArgumentRegisters[0]);
        if PmfSupportsAccumulatorMetrics(Device) and (Message = PmfGet1ahM80hMetricsTableDramAddress) then
        begin
          Device.DramHigh := ReadRegister(Device, Device.ArgumentRegisters[1]);
          Device.DramSize := ReadRegister(Device, Device.ArgumentRegisters[2]);
        end;
      end;
    PmfResultRejectBusy:
      begin
        SayNumber(Device, 'SMU not ready. err: 0x', Value, True, '');
        Result := PmfErrorBusy;
      end;
    PmfResultUnknown:
      begin
        SayNumber(Device, 'SMU cmd unknown. err: 0x', Value, True, '');
        Result := PmfErrorInvalid;
      end;
  else
    begin
      SayNumber(Device, 'SMU cmd failed. err: 0x', Value, True, '');
      Result := PmfErrorIo;
    end;
  end;
end;

{ --- acpi.c ------------------------------------------------------------------------- }

function PmfCallVoid(var Device: TPmfDevice; FunctionIndex: LongWord; Param: Pointer; ParamLength: LongWord): Boolean;
var
  Length: LongWord;
  IsBuffer: Boolean;
begin
  Result := Device.Access.CallApmf(Device.Access.Context, FunctionIndex, Param, ParamLength, nil, 0, Length, IsBuffer);
  if not Result then
    SayNumber(Device, 'APMF method:', FunctionIndex, False, ' call failed');
end;

function CheckBuffer(var Device: TPmfDevice; Buffer: PByte; Length: LongWord; IsBuffer, NeedTwo: Boolean;
  Size: LongWord): LongInt;
var
  Header: LongWord;
begin
  if not IsBuffer then
  begin
    SayText(Device, 'object is not a buffer');
    Exit(PmfErrorInvalid);
  end;
  if NeedTwo and (Length < 2) then
  begin
    SayText(Device, 'buffer too small');
    Exit(PmfErrorInvalid);
  end;
  Header := PWord(Buffer)^;
  if Length < Header then
  begin
    SayNumber(Device, 'buffer smaller than header size ', Length, False, '');
    Exit(PmfErrorInvalid);
  end;
  if Header < Size then
  begin
    SayNumber(Device, 'buffer too small ', Header, False, '');
    Exit(PmfErrorInvalid);
  end;
  Result := 0;
end;

const
  StoreCapacity = 512;

function PmfCallStoreBuffer(var Device: TPmfDevice; FunctionIndex: LongWord; Destination: Pointer;
  Size: LongWord): LongInt;
var
  Buffer: array[0..StoreCapacity - 1] of Byte;
  Length: LongWord;
  IsBuffer: Boolean;
begin
  FillMemory(@Buffer[0], SizeOf(Buffer), 0);
  if not Device.Access.CallApmf(Device.Access.Context, FunctionIndex, nil, 0, @Buffer[0], SizeOf(Buffer),
    Length, IsBuffer) then
  begin
    SayNumber(Device, 'APMF method:', FunctionIndex, False, ' call failed');
    Exit(PmfErrorIo);
  end;
  Result := CheckBuffer(Device, @Buffer[0], Length, IsBuffer, True, Size);
  if Result = 0 then
    CopyMemory(Destination, @Buffer[0], Size);
end;

function PmfAptsStoreBuffer(var Device: TPmfDevice; Index: LongWord; Destination: Pointer; Size: LongWord): LongInt;
var
  Buffer: array[0..StoreCapacity - 1] of Byte;
  Length: LongWord;
  IsBuffer: Boolean;
begin
  FillMemory(@Buffer[0], SizeOf(Buffer), 0);
  if not Device.Access.CallApts(Device.Access.Context, Index, @Buffer[0], SizeOf(Buffer), Length, IsBuffer) then
  begin
    SayNumber(Device, 'APTS state_idx:', Index, False, ' call failed');
    Exit(PmfErrorIo);
  end;
  { apts_if_call_store_buffer has no two-byte check. }
  Result := CheckBuffer(Device, @Buffer[0], Length, IsBuffer, False, Size);
  if Result = 0 then
    CopyMemory(Destination, @Buffer[0], Size);
end;

function VerifyInterface(var Device: TPmfDevice): LongInt;
var
  Output: TApmfVerifyInterface;
begin
  Result := PmfCallStoreBuffer(Device, ApmfFunctionVerifyInterface, @Output, SizeOf(Output));
  if Result <> 0 then
    Exit;
  { Only set if not already set by a quirk. }
  if Device.SupportedFunctions = 0 then
    Device.SupportedFunctions := Output.SupportedFunctions;
  Device.InterfaceVersion := Output.Version;
  Device.Notifications := Output.NotificationMask;
end;

function GetSystemParameters(var Device: TPmfDevice): LongInt;
var
  Parameters: TApmfSystemParameters;
begin
  if not PmfFunctionSupported(Device, ApmfFunctionGetSystemParameters) then
    Exit(PmfErrorInvalid);
  Result := PmfCallStoreBuffer(Device, ApmfFunctionGetSystemParameters, @Parameters, SizeOf(Parameters));
  if Result <> 0 then
    Exit;
  Device.HeartbeatInterval := LongInt(Parameters.HeartbeatInterval);
end;

function PmfAcpiInitialize(var Device: TPmfDevice): LongInt;
begin
  Result := VerifyInterface(Device);
  if Result <> 0 then
  begin
    SayNumber(Device, 'APMF verify interface failed :', Result, False, '');
    Exit;
  end;
  { The caller sends the heartbeat (V1, interval not 0). }
  Result := GetSystemParameters(Device);
end;

function SendPmfHeartbeat(var Device: TPmfDevice): Boolean;
var
  Length: LongWord;
  IsBuffer: Boolean;
begin
  Result := Device.Access.CallApmf(Device.Access.Context, ApmfFunctionSbiosHeartbeat, nil, 0, nil, 0, Length,
    IsBuffer);
  if not Result then
    SayNumber(Device, 'APMF method:', ApmfFunctionSbiosHeartbeat, False, ' call failed');
end;

function NotifyPmfHeartbeatV2(var Device: TPmfDevice; Flag: Byte): LongInt;
var
  Arguments: TSbiosHeartbeatEventV2;
begin
  FillMemory(@Arguments, SizeOf(Arguments), 0);
  Arguments.Size := SizeOf(Arguments);
  case Flag of
    HeartbeatOnLoad: Arguments.Load := 1;
    HeartbeatOnUnload: Arguments.Unload := 1;
    HeartbeatOnSuspend: Arguments.Suspend := 1;
    HeartbeatOnResume: Arguments.Resume := 1;
  else
    Exit(PmfErrorInvalid);
  end;
  if not PmfCallVoid(Device, ApmfFunctionSbiosHeartbeatV2, @Arguments, SizeOf(Arguments)) then
    Exit(PmfErrorIo);
  Result := 0;
end;

function PmfUpdateFanIndex(var Device: TPmfDevice; Manual: Boolean; Index: LongWord): LongInt;
var
  Arguments: TApmfFanIndex;
begin
  Arguments.Size := SizeOf(Arguments);
  Arguments.FanControlMode := Ord(Manual);
  Arguments.FanControlIndex := Index;
  if not PmfCallVoid(Device, ApmfFunctionSetFanIndex, @Arguments, SizeOf(Arguments)) then
    Exit(PmfErrorIo);
  Result := 0;
end;

function PmfOsPowerSliderUpdate(var Device: TPmfDevice; Event: Byte): LongInt;
var
  Arguments: TOsPowerSlider;
begin
  Arguments.Size := SizeOf(Arguments);
  Arguments.SliderEvent := Event;
  if not PmfCallVoid(Device, ApmfFunctionOsPowerSliderUpdate, @Arguments, SizeOf(Arguments)) then
    Exit(PmfErrorIo);
  Result := 0;
end;

function PmfNeedsSbiosEvents(constref Device: TPmfDevice): Boolean;
begin
  Result := PmfFunctionSupported(Device, ApmfFunctionAutoMode) and
    PmfFunctionSupported(Device, ApmfFunctionSbiosRequests);
end;

procedure HandlePmfSbiosEvent(var Device: TPmfDevice);
var
  Request: TApmfSbiosRequest;
  Status: LongInt;
begin
  Status := PmfCallStoreBuffer(Device, ApmfFunctionSbiosRequests, @Request, SizeOf(Request));
  if Status <> 0 then
  begin
    SayNumber(Device, 'Failed to get SBIOS requests:', Status, False, '');
    Exit;
  end;
  if (Request.PendingRequest and (LongWord(1) shl ApmfAmtNotification)) <> 0 then
  begin
    Device.AmtEnabled := Request.AmtEvent <> 0;
    if Device.AmtEnabled then
      HandlePmfAmt(Device)
    else
      ResetPmfAmt(Device);
  end;
  if (Request.PendingRequest and (LongWord(1) shl ApmfCqlNotification)) <> 0 then
    if Device.AmtEnabled then
      UpdatePmfToCql(Device, Request.CqlEvent <> 0);
end;

{ --- sps.c -------------------------------------------------------------------------- }

procedure LoadSpsDefaults(var Device: TPmfDevice);
var
  Output: TApmfStaticSliderGranularOutput;
  Source, Mode, Index: LongInt;
begin
  FillMemory(@Output, SizeOf(Output), 0);
  FillMemory(@Device.SpsStore, SizeOf(Device.SpsStore), 0);
  if PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) then
    PmfCallStoreBuffer(Device, ApmfFunctionStaticSliderGranular, @Output, SizeOf(Output));
  Index := 0;
  for Source := 0 to PowerSourceCount - 1 do
    for Mode := 0 to PowerModeCount - 1 do
    begin
      Device.SpsStore.Properties[Source, Mode] := Output.Properties[Index];
      Inc(Index);
    end;
end;

procedure LoadSpsDefaultsV2(var Device: TPmfDevice);
var
  Output: TApmfStaticSliderGranularOutputV2;
begin
  FillMemory(@Output, SizeOf(Output), 0);
  if PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) then
    PmfCallStoreBuffer(Device, ApmfFunctionStaticSliderGranular, @Output, SizeOf(Output));
  Device.SpsStoreV2 := Output;
end;

procedure LoadAptsDefaults(var Device: TPmfDevice);
var
  Output: TPmfAptsGranularOutput;
  Index: LongInt;
begin
  FillMemory(@Device.AptsStore, SizeOf(Device.AptsStore), 0);
  for Index := 0 to AptsMaximumStates - 1 do
  begin
    FillMemory(@Output, SizeOf(Output), 0);
    if PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) then
      PmfAptsStoreBuffer(Device, Index, @Output, SizeOf(Output));
    Device.AptsStore[Index] := Output.Value;
  end;
end;

procedure UpdateSliderV2(var Device: TPmfDevice; Index: LongInt);
begin
  SendPmfCommand(Device, PmfSetPmfPpt, False, Device.AptsStore[Index].PmfPpt, nil);
  SendPmfCommand(Device, PmfSetPmfPptApuOnly, False, Device.AptsStore[Index].PptPmfApuOnly, nil);
  SendPmfCommand(Device, PmfSetSttMinimumLimit, False, Device.AptsStore[Index].SttMinimumLimit, nil);
  SendPmfCommand(Device, PmfSetSttLimitApu, False,
    FixedQ88FromInteger(Device.AptsStore[Index].SttSkinTemperatureLimitApu), nil);
  SendPmfCommand(Device, PmfSetSttLimitHs2, False,
    FixedQ88FromInteger(Device.AptsStore[Index].SttSkinTemperatureLimitHs2), nil);
end;

procedure UpdatePmfSlider(var Device: TPmfDevice; Operation: LongInt; Index: LongInt;
  var Table: TPmfStaticSliderGranular);
var
  Source: LongInt;
  Value: LongWord;
begin
  Source := Device.Access.PowerSource(Device.Access.Context);
  if Operation = SliderSet then
    with Device.SpsStore.Properties[Source, Index] do
    begin
      SendPmfCommand(Device, PmfSetSpl, False, Spl, nil);
      SendPmfCommand(Device, PmfSetFppt, False, Fppt, nil);
      SendPmfCommand(Device, PmfSetSppt, False, Sppt, nil);
      SendPmfCommand(Device, PmfSetSpptApuOnly, False, SpptApuOnly, nil);
      SendPmfCommand(Device, PmfSetSttMinimumLimit, False, SttMinimum, nil);
      SendPmfCommand(Device, PmfSetSttLimitApu, False, FixedQ88FromInteger(SttSkinTemperature[SttTemperatureApu]), nil);
      SendPmfCommand(Device, PmfSetSttLimitHs2, False, FixedQ88FromInteger(SttSkinTemperature[SttTemperatureHs2]), nil);
    end
  else if Operation = SliderGet then
  begin
    SendPmfCommand(Device, PmfGetSpl, True, PmfArgumentNone, @Table.Properties[Source, Index].Spl);
    SendPmfCommand(Device, PmfGetFppt, True, PmfArgumentNone, @Table.Properties[Source, Index].Fppt);
    SendPmfCommand(Device, PmfGetSppt, True, PmfArgumentNone, @Table.Properties[Source, Index].Sppt);
    SendPmfCommand(Device, PmfGetSpptApuOnly, True, PmfArgumentNone, @Table.Properties[Source, Index].SpptApuOnly);
    SendPmfCommand(Device, PmfGetSttMinimumLimit, True, PmfArgumentNone, @Table.Properties[Source, Index].SttMinimum);
    { The skin temperatures are bytes the reference writes 32 bits
      into: the low byte is what stays. }
    Value := 0;
    SendPmfCommand(Device, PmfGetSttLimitApu, True, PmfArgumentNone, @Value);
    Table.Properties[Source, Index].SttSkinTemperature[SttTemperatureApu] := Byte(Value);
    Value := 0;
    SendPmfCommand(Device, PmfGetSttLimitHs2, True, PmfArgumentNone, @Value);
    Table.Properties[Source, Index].SttSkinTemperature[SttTemperatureHs2] := Byte(Value);
  end;
end;

function UpdateSpsPowerLimitsV2(var Device: TPmfDevice; Mode: LongInt): LongInt;
var
  Source, Index: LongInt;
begin
  Source := Device.Access.PowerSource(Device.Access.Context);
  case Mode of
    PowerModePerformance: Index := Device.SpsStoreV2.PowerStates[Source, PowerModeBestPerformance];
    PowerModeBalancedPower: Index := Device.SpsStoreV2.PowerStates[Source, PowerModeBalanced];
    PowerModePowerSaver: Index := Device.SpsStoreV2.PowerStates[Source, PowerModeBestPowerEfficiency];
  else
    Exit(PmfErrorInvalid);
  end;
  if Index >= AptsMaximumStates then
  begin
    SayNumber(Device, 'Invalid APTS index: ', Index, False, '');
    Exit(PmfErrorInvalid);
  end;
  UpdateSliderV2(Device, Index);
  Result := 0;
end;

function SetPmfSpsPowerLimits(var Device: TPmfDevice): LongInt;
var
  Mode: LongInt;
  Unused: TPmfStaticSliderGranular;
begin
  Mode := GetPmfProfileMode(Device);
  if Mode < 0 then
    Exit(Mode);
  if Device.InterfaceVersion = PmfInterfaceV2 then
    Exit(UpdateSpsPowerLimitsV2(Device, Mode));
  UpdatePmfSlider(Device, SliderSet, Mode, Unused);
  Result := 0;
end;

function PmfProfileIsBalanced(constref Device: TPmfDevice): Boolean;
begin
  Result := Device.CurrentProfile = PmfProfileBalanced;
end;

function GetPmfProfileMode(var Device: TPmfDevice): LongInt;
begin
  case Device.CurrentProfile of
    PmfProfilePerformance, PmfProfileBalancedPerformance:
      Result := PowerModePerformance;
    PmfProfileBalanced:
      Result := PowerModeBalancedPower;
    PmfProfileLowPower, PmfProfileQuiet:
      Result := PowerModePowerSaver;
  else
    begin
      SayText(Device, 'Unknown Platform Profile.');
      Result := PmfErrorUnsupported;
    end;
  end;
end;

function PmfPowerSliderUpdateEvent(var Device: TPmfDevice): LongInt;
var
  Flag: Byte;
  Mode, Source: LongInt;
begin
  Flag := 0;
  Mode := GetPmfProfileMode(Device);
  if Mode < 0 then
    Exit(Mode);
  Source := Device.Access.PowerSource(Device.Access.Context);
  if Source = PowerSourceAc then
    case Mode of
      PowerModePerformance: Flag := Flag or (1 shl PmfAcBestPerformance);
      PowerModeBalancedPower: Flag := Flag or (1 shl PmfAcBetterPerformance);
      PowerModePowerSaver: Flag := Flag or (1 shl PmfAcBetterBattery);
    end
  else if Source = PowerSourceDc then
    case Mode of
      PowerModePerformance: Flag := Flag or (1 shl PmfDcBestPerformance);
      PowerModeBalancedPower: Flag := Flag or (1 shl PmfDcBetterPerformance);
      PowerModePowerSaver: Flag := Flag or (1 shl PmfDcBatterySaver);
    end;
  PmfOsPowerSliderUpdate(Device, Flag);
  Result := 0;
end;

function SetPmfProfile(var Device: TPmfDevice; Profile: LongWord): LongInt;
begin
  Device.CurrentProfile := Profile;
  Result := 0;
  { Tell the EC the slider moved. }
  if PmfFunctionSupported(Device, ApmfFunctionOsPowerSliderUpdate) then
  begin
    Result := PmfPowerSliderUpdateEvent(Device);
    if Result <> 0 then
      Exit;
  end;
  if PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) then
    Result := SetPmfSpsPowerLimits(Device);
end;

procedure InitializePmfSps(var Device: TPmfDevice);
begin
  Device.CurrentProfile := PmfProfileBalanced;
  if PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) then
  begin
    if Device.InterfaceVersion = PmfInterfaceV2 then
    begin
      LoadSpsDefaultsV2(Device);
      LoadAptsDefaults(Device);
    end
    else
      LoadSpsDefaults(Device);
    { The balanced mode's limits. }
    SetPmfSpsPowerLimits(Device);
  end;
end;

{ --- auto-mode.c -------------------------------------------------------------------- }

procedure SendPowerControl(var Device: TPmfDevice; constref Control: TPmfPowerTableControl);
begin
  SendPmfCommand(Device, PmfSetSpl, False, Control.Spl, nil);
  SendPmfCommand(Device, PmfSetFppt, False, Control.Fppt, nil);
  SendPmfCommand(Device, PmfSetSppt, False, Control.Sppt, nil);
  SendPmfCommand(Device, PmfSetSpptApuOnly, False, Control.SpptApuOnly, nil);
  SendPmfCommand(Device, PmfSetSttMinimumLimit, False, Control.SttMinimum, nil);
  SendPmfCommand(Device, PmfSetSttLimitApu, False, FixedQ88FromInteger(Control.SttSkinTemperature[SttTemperatureApu]),
    nil);
  SendPmfCommand(Device, PmfSetSttLimitHs2, False, FixedQ88FromInteger(Control.SttSkinTemperature[SttTemperatureHs2]),
    nil);
end;

procedure SetAutoMode(var Device: TPmfDevice; Index: LongInt);
begin
  SendPowerControl(Device, Device.AutoMode.Modes[Index].PowerControl);
  if PmfFunctionSupported(Device, ApmfFunctionSetFanIndex) then
    PmfUpdateFanIndex(Device, Device.AutoMode.Modes[Index].FanControl.Manual,
      Device.AutoMode.Modes[Index].FanControl.FanId);
end;

function PmfMovingAverage(var Device: TPmfDevice; SocketPower: LongInt): LongInt;
var
  Index, Total: LongInt;
begin
  if Device.SocketPowerHistoryIndex = -1 then
    for Index := 0 to PmfAverageSampleSize - 1 do
      Device.SocketPowerHistory[Index] := SocketPower;
  Device.SocketPowerHistoryIndex := (Device.SocketPowerHistoryIndex + 1) mod PmfAverageSampleSize;
  Device.SocketPowerHistory[Device.SocketPowerHistoryIndex] := SocketPower;
  Total := 0;
  for Index := 0 to PmfAverageSampleSize - 1 do
    Inc(Total, Device.SocketPowerHistory[Index]);
  Result := Total div PmfAverageSampleSize;
end;

procedure TransitionPmfAutoMode(var Device: TPmfDevice; SocketPower: LongInt; ElapsedMilliseconds: Int64);
var
  Average: LongInt;
  Update: Boolean;
  Index: LongInt;
begin
  Average := PmfMovingAverage(Device, SocketPower);
  Update := False;
  for Index := 0 to AutoTransitionCount - 1 do
    with Device.AutoMode.Transitions[Index] do
    begin
      { The reference compares an int with u32 thresholds: as unsigned. }
      if (ShiftingUp and (LongWord(Average) >= PowerThreshold)) or
         (not ShiftingUp and (LongWord(Average) <= PowerThreshold)) then
      begin
        if Timer < TimeConstant then
          Timer := LongWord(Int64(Timer) + ElapsedMilliseconds);
      end
      else
        Timer := 0;
      if (Timer >= TimeConstant) and not Applied then
      begin
        Applied := True;
        Update := True;
      end
      else if (Timer <= TimeConstant) and Applied then
      begin
        Applied := False;
        Update := True;
      end;
    end;
  if Update then
    for Index := 0 to AutoTransitionCount - 1 do
      if Device.AutoMode.Transitions[Index].Applied then
      begin
        if Device.AutoMode.CurrentMode <> Device.AutoMode.Transitions[Index].TargetMode then
        begin
          Device.AutoMode.CurrentMode := Device.AutoMode.Transitions[Index].TargetMode;
          SetAutoMode(Device, Device.AutoMode.CurrentMode);
        end;
        Break;
      end;
end;

procedure UpdatePmfToCql(var Device: TPmfDevice; IsCqlEvent: Boolean);
var
  Mode: LongWord;
begin
  Mode := Device.AutoMode.CurrentMode;
  if IsCqlEvent then
    Device.AutoMode.Transitions[AutoTransitionToPerformance].TargetMode := AutoPerformanceOnLap
  else
    Device.AutoMode.Transitions[AutoTransitionToPerformance].TargetMode := AutoPerformance;
  if ((Mode = AutoPerformance) or (Mode = AutoPerformanceOnLap)) and
     (Mode <> Device.AutoMode.Transitions[AutoTransitionToPerformance].TargetMode) then
  begin
    Mode := Device.AutoMode.Transitions[AutoTransitionToPerformance].TargetMode;
    SetAutoMode(Device, Mode);
  end;
end;

procedure ComputeAutoThresholds(var Config: TAutoModeConfiguration);
begin
  with Config do
  begin
    Transitions[AutoTransitionToQuiet].PowerThreshold :=
      Modes[AutoBalance].PowerFloor - Transitions[AutoTransitionToQuiet].PowerDelta;
    Transitions[AutoTransitionToPerformance].PowerThreshold :=
      Modes[AutoBalance].PowerFloor - Transitions[AutoTransitionToPerformance].PowerDelta;
    Transitions[AutoTransitionFromQuietToBalance].PowerThreshold :=
      Modes[AutoQuiet].PowerFloor - Transitions[AutoTransitionFromQuietToBalance].PowerDelta;
    Transitions[AutoTransitionFromPerformanceToBalance].PowerThreshold :=
      Modes[AutoPerformance].PowerFloor - Transitions[AutoTransitionFromPerformanceToBalance].PowerDelta;
  end;
end;

procedure SetControl(var Control: TPmfPowerTableControl; Spl, Sppt, Fppt, SpptApuOnly, SttMinimum: LongWord;
  Apu, Hs2: Byte);
begin
  Control.Spl := Spl;
  Control.Sppt := Sppt;
  Control.Fppt := Fppt;
  Control.SpptApuOnly := SpptApuOnly;
  Control.SttMinimum := SttMinimum;
  Control.SttSkinTemperature[SttTemperatureApu] := Apu;
  Control.SttSkinTemperature[SttTemperatureHs2] := Hs2;
end;

procedure LoadAutoModeDefaults(var Device: TPmfDevice);
var
  Output: TApmfAutoMode;
  Index: LongInt;
begin
  {$push}{$R-}{$Q-}
  FillMemory(@Output, SizeOf(Output), 0);
  PmfCallStoreBuffer(Device, ApmfFunctionAutoMode, @Output, SizeOf(Output));
  with Device.AutoMode do
  begin
    Transitions[AutoTransitionToQuiet].TimeConstant := Output.BalancedToQuiet;
    Transitions[AutoTransitionToPerformance].TimeConstant := Output.BalancedToPerformance;
    Transitions[AutoTransitionFromQuietToBalance].TimeConstant := Output.QuietToBalanced;
    Transitions[AutoTransitionFromPerformanceToBalance].TimeConstant := Output.PerformanceToBalanced;
    Modes[AutoQuiet].PowerFloor := Output.PowerFloorQuiet;
    Modes[AutoBalance].PowerFloor := Output.PowerFloorBalanced;
    Modes[AutoPerformance].PowerFloor := Output.PowerFloorPerformance;
    Modes[AutoPerformanceOnLap].PowerFloor := Output.PowerFloorPerformance;
    Transitions[AutoTransitionToQuiet].PowerDelta := Output.PowerDeltaBalancedToQuiet;
    Transitions[AutoTransitionToPerformance].PowerDelta := Output.PowerDeltaBalancedToPerformance;
    Transitions[AutoTransitionFromQuietToBalance].PowerDelta := Output.PowerDeltaQuietToBalanced;
    Transitions[AutoTransitionFromPerformanceToBalance].PowerDelta := Output.PowerDeltaPerformanceToBalanced;
  end;
  ComputeAutoThresholds(Device.AutoMode);
  {$pop}
  with Output do
  begin
    SetControl(Device.AutoMode.Modes[AutoQuiet].PowerControl, SplQuiet, SpptQuiet, FpptQuiet, SpptApuOnlyQuiet,
      SttMinimumLimitQuiet, SttApuQuiet, SttHs2Quiet);
    SetControl(Device.AutoMode.Modes[AutoBalance].PowerControl, SplBalanced, SpptBalanced, FpptBalanced,
      SpptApuOnlyBalanced, SttMinimumLimitBalanced, SttApuBalanced, SttHs2Balanced);
    SetControl(Device.AutoMode.Modes[AutoPerformance].PowerControl, SplPerformance, SpptPerformance,
      FpptPerformance, SpptApuOnlyPerformance, SttMinimumLimitPerformance, SttApuPerformance, SttHs2Performance);
    SetControl(Device.AutoMode.Modes[AutoPerformanceOnLap].PowerControl, SplPerformanceOnLap,
      SpptPerformanceOnLap, FpptPerformanceOnLap, SpptApuOnlyPerformanceOnLap, SttMinimumLimitPerformanceOnLap,
      SttApuPerformanceOnLap, SttHs2PerformanceOnLap);
    Device.AutoMode.Modes[AutoQuiet].FanControl.FanId := FanIdQuiet;
    Device.AutoMode.Modes[AutoBalance].FanControl.FanId := FanIdBalanced;
    Device.AutoMode.Modes[AutoPerformance].FanControl.FanId := FanIdPerformance;
    Device.AutoMode.Modes[AutoPerformanceOnLap].FanControl.FanId := FanIdPerformance;
  end;
  with Device.AutoMode do
  begin
    Transitions[AutoTransitionToQuiet].TargetMode := AutoQuiet;
    Transitions[AutoTransitionToPerformance].TargetMode := AutoPerformance;
    Transitions[AutoTransitionFromQuietToBalance].TargetMode := AutoBalance;
    Transitions[AutoTransitionFromPerformanceToBalance].TargetMode := AutoBalance;
    Transitions[AutoTransitionToQuiet].ShiftingUp := False;
    Transitions[AutoTransitionToPerformance].ShiftingUp := True;
    Transitions[AutoTransitionFromQuietToBalance].ShiftingUp := True;
    Transitions[AutoTransitionFromPerformanceToBalance].ShiftingUp := False;
    for Index := 0 to AutoModeCount - 1 do
      Modes[Index].FanControl.Manual := Modes[Index].FanControl.FanId <> PmfFanIndexAuto;
    CurrentMode := AutoBalance;
  end;
  Device.SocketPowerHistoryIndex := -1;
end;

procedure ResetPmfAmt(var Device: TPmfDevice);
begin
  { With both the static slider and auto mode the static slider's
    limits come back when auto mode ends. }
  if PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) then
    SetPmfSpsPowerLimits(Device);
end;

procedure HandlePmfAmt(var Device: TPmfDevice);
begin
  SetAutoMode(Device, Device.AutoMode.CurrentMode);
end;

{ --- metrics.c ---------------------------------------------------------------------- }

function SetPmfDramAddress(var Device: TPmfDevice; AllocateBuffer: Boolean): LongInt;
begin
  if AllocateBuffer then
  begin
    case Device.CpuId of
      AmdCpuIdPs, AmdCpuIdRmb:
        Device.MetricsTableSize := SmuPmfMetricsSize;
      AmdCpuId1ahM20hRoot, AmdCpuId1ahM60hRoot:
        Device.MetricsTableSize := SmuPmfMetricsV2Size;
    else
      SayNumber(Device, 'Invalid CPU id: 0x', Device.CpuId, True, '');
    end;
    if (Device.MetricsTable = nil) and
       not Device.Access.AllocateMetrics(Device.Access.Context, Device.MetricsTableSize) then
      Exit(PmfErrorNoMemory);
  end;
  if Device.MetricsTable = nil then
    Exit(PmfErrorNoMemory);
  SendPmfCommand(Device, PmfSetDramAddressHigh, False, LongWord(Device.MetricsPhysical shr 32), nil);
  SendPmfCommand(Device, PmfSetDramAddressLow, False, LongWord(Device.MetricsPhysical and $FFFFFFFF), nil);
  Result := 0;
end;

function GetPmfTableDramAddress(var Device: TPmfDevice): LongInt;
begin
  Result := SendPmfCommand(Device, PmfGet1ahM80hMetricsTableDramAddress, True, PmfArgumentNone, @Device.DramLow);
  if Result <> 0 then
  begin
    SayNumber(Device, 'Failed to get DRAM address: ', Result, False, '');
    Exit;
  end;
  if Device.DramSize <> PmfMetricsV3Size then
  begin
    SayNumber(Device, 'Metrics table size mismatch: got ', Device.DramSize, False, ', expected 3648');
    Exit(PmfErrorInvalid);
  end;
end;

procedure StartMetricsTable(var Device: TPmfDevice);
begin
  if SetPmfDramAddress(Device, True) <> 0 then
    Exit;
  { A small delay first, or the PMFW gives stale values. }
  if not Device.MetricsStarted then
  begin
    Device.MetricsStarted := True;
    Device.Access.StartMetrics(Device.Access.Context, Device.MetricsLoopMilliseconds * 3);
  end;
end;

procedure SamplePmfMetrics(var Device: TPmfDevice; Now: Int64);
var
  Elapsed: Int64;
  SocketPower: LongInt;
  Table: PByte;
begin
  Table := PByte(Device.MetricsTable);
  if Table = nil then
    Exit;
  FillMemory(Table, SmuPmfMetricsSize, 0);
  SendPmfCommand(Device, PmfSetTransferTable, False, PmfMetricsTableId, nil);
  Elapsed := Now - Device.StartTime;
  SocketPower := LongInt(PLongWord(Table + SmuPmfMetricsApuPowerOffset)^ +
    PLongWord(Table + SmuPmfMetricsDgpuPowerOffset)^);
  if Device.AmtEnabled then
    TransitionPmfAutoMode(Device, SocketPower, Elapsed);
  if Device.CnqfEnabled then
    TransitionPmfCnqf(Device, SocketPower, Elapsed);
  Device.StartTime := Now;
end;

procedure InitializePmfAutoMode(var Device: TPmfDevice);
begin
  LoadAutoModeDefaults(Device);
  StartMetricsTable(Device);
end;

{ --- cnqf.c ------------------------------------------------------------------------- }

procedure SetCnqf(var Device: TPmfDevice; Source, Index: LongInt);
begin
  SendPowerControl(Device, Device.Cnqf.Modes[Source, Index].PowerControl);
  if PmfFunctionSupported(Device, ApmfFunctionSetFanIndex) then
    PmfUpdateFanIndex(Device, Device.Cnqf.Modes[Source, Index].FanControl.Manual,
      Device.Cnqf.Modes[Source, Index].FanControl.FanId);
end;

procedure UpdateCnqfThresholds(var Config: TCnqfConfiguration; Source: LongInt);
begin
  with Config do
  begin
    Transitions[Source, CnqfTransitionToQuiet].PowerThreshold := Modes[Source, CnqfModeBalance].PowerFloor;
    Transitions[Source, CnqfTransitionToTurbo].PowerThreshold := Modes[Source, CnqfModePerformance].PowerFloor;
    Transitions[Source, CnqfTransitionFromBalanceToPerformance].PowerThreshold :=
      Modes[Source, CnqfModeBalance].PowerFloor;
    Transitions[Source, CnqfTransitionFromPerformanceToBalance].PowerThreshold :=
      Modes[Source, CnqfModePerformance].PowerFloor;
    Transitions[Source, CnqfTransitionFromQuietToBalance].PowerThreshold := Modes[Source, CnqfModeQuiet].PowerFloor;
    Transitions[Source, CnqfTransitionFromTurboToPerformance].PowerThreshold :=
      Modes[Source, CnqfModeTurbo].PowerFloor;
  end;
end;

function PmfCnqfPowerSource(var Device: TPmfDevice): LongInt;
begin
  if PmfFunctionSupported(Device, ApmfFunctionDynamicSliderAc) and
     PmfFunctionSupported(Device, ApmfFunctionDynamicSliderDc) then
    Result := Device.Access.PowerSource(Device.Access.Context)
  else if PmfFunctionSupported(Device, ApmfFunctionDynamicSliderDc) then
    Result := PowerSourceDc
  else
    Result := PowerSourceAc;
end;

function TransitionPmfCnqf(var Device: TPmfDevice; SocketPower: LongInt; ElapsedMilliseconds: Int64): LongInt;
var
  Source, Index: LongInt;
  Average: LongWord;
begin
  {$push}{$R-}{$Q-}
  Source := PmfCnqfPowerSource(Device);
  if not PmfProfileIsBalanced(Device) then
    { The user's choice comes first: CnQF runs only under balanced. }
    Exit(PmfErrorInvalid);
  SetCnqf(Device, Source, Device.Cnqf.CurrentMode);
  for Index := 0 to CnqfTransitionCount - 1 do
    with Device.Cnqf.Transitions[Source, Index] do
    begin
      Timer := LongWord(Int64(Timer) + ElapsedMilliseconds);
      TotalPower := TotalPower + LongWord(SocketPower);
      Inc(Count);
      if (Timer >= TimeConstant) and (Count <> 0) then
      begin
        Average := TotalPower div Count;
        Timer := 0;
        TotalPower := 0;
        Count := 0;
        Priority := (ShiftingUp and (Average >= PowerThreshold)) or (not ShiftingUp and (Average <= PowerThreshold));
      end;
    end;
  for Index := 0 to CnqfTransitionCount - 1 do
    if Device.Cnqf.Transitions[Source, Index].Priority then
    begin
      if Device.Cnqf.CurrentMode <> Device.Cnqf.Transitions[Source, Index].TargetMode then
      begin
        Device.Cnqf.CurrentMode := Device.Cnqf.Transitions[Source, Index].TargetMode;
        SetCnqf(Device, Source, Device.Cnqf.CurrentMode);
      end;
      Break;
    end;
  Result := 0;
  {$pop}
end;

procedure SetCnqfTransition(var Transition: TCnqfTransition; TimeConstant, Target: LongWord; ShiftingUp: Boolean);
begin
  Transition.TimeConstant := TimeConstant;
  Transition.TargetMode := Target;
  Transition.ShiftingUp := ShiftingUp;
end;

procedure UpdateCnqfTransitions(var Config: TCnqfConfiguration; Source: LongInt; constref Output: TApmfDynamicSliderOutput);
begin
  SetCnqfTransition(Config.Transitions[Source, CnqfTransitionToQuiet], Output.BalancedToQuiet, CnqfModeQuiet, False);
  SetCnqfTransition(Config.Transitions[Source, CnqfTransitionFromBalanceToPerformance], Output.BalancedToPerformance,
    CnqfModePerformance, True);
  SetCnqfTransition(Config.Transitions[Source, CnqfTransitionFromQuietToBalance], Output.QuietToBalanced,
    CnqfModeBalance, True);
  SetCnqfTransition(Config.Transitions[Source, CnqfTransitionFromPerformanceToBalance], Output.PerformanceToBalanced,
    CnqfModeBalance, False);
  SetCnqfTransition(Config.Transitions[Source, CnqfTransitionFromTurboToPerformance], Output.TurboToPerformance,
    CnqfModePerformance, False);
  SetCnqfTransition(Config.Transitions[Source, CnqfTransitionToTurbo], Output.PerformanceToTurbo, CnqfModeTurbo, True);
end;

procedure SetCnqfMode(var Mode: TPmfModeSettings; constref PowerSet: TApmfCnqfPowerSet);
begin
  Mode.PowerFloor := PowerSet.PowerFloor;
  Mode.PowerControl.Fppt := PowerSet.Fppt;
  Mode.PowerControl.Sppt := PowerSet.Sppt;
  Mode.PowerControl.SpptApuOnly := PowerSet.SpptApuOnly;
  Mode.PowerControl.Spl := PowerSet.Spl;
  Mode.PowerControl.SttMinimum := PowerSet.SttMinimumLimit;
  Mode.PowerControl.SttSkinTemperature[SttTemperatureApu] := PowerSet.SttSkinTemperature[SttTemperatureApu];
  Mode.PowerControl.SttSkinTemperature[SttTemperatureHs2] := PowerSet.SttSkinTemperature[SttTemperatureHs2];
  Mode.FanControl.FanId := PowerSet.FanId;
end;

procedure UpdateCnqfModes(var Config: TCnqfConfiguration; Source: LongInt; constref Output: TApmfDynamicSliderOutput);
begin
  SetCnqfMode(Config.Modes[Source, CnqfModeQuiet], Output.PowerSets[ApmfCnqfQuiet]);
  SetCnqfMode(Config.Modes[Source, CnqfModeBalance], Output.PowerSets[ApmfCnqfBalance]);
  SetCnqfMode(Config.Modes[Source, CnqfModePerformance], Output.PowerSets[ApmfCnqfPerformance]);
  SetCnqfMode(Config.Modes[Source, CnqfModeTurbo], Output.PowerSets[ApmfCnqfTurbo]);
end;

function CheckCnqfFlags(var Device: TPmfDevice): LongWord;
var
  Output: TApmfDynamicSliderOutput;
begin
  FillMemory(@Output, SizeOf(Output), 0);
  if PmfFunctionSupported(Device, ApmfFunctionDynamicSliderAc) then
    PmfCallStoreBuffer(Device, ApmfFunctionDynamicSliderAc, @Output, SizeOf(Output))
  else if PmfFunctionSupported(Device, ApmfFunctionDynamicSliderDc) then
    PmfCallStoreBuffer(Device, ApmfFunctionDynamicSliderDc, @Output, SizeOf(Output));
  Result := Output.Flags;
end;

function LoadCnqfDefaults(var Device: TPmfDevice): LongInt;
var
  Output: TApmfDynamicSliderOutput;
  Source, Mode: LongInt;
begin
  for Source := 0 to PowerSourceCount - 1 do
  begin
    if not PmfFunctionSupported(Device, ApmfFunctionDynamicSliderAc + LongWord(Source)) then
      Continue;
    FillMemory(@Output, SizeOf(Output), 0);
    if Source = PowerSourceAc then
      Result := PmfCallStoreBuffer(Device, ApmfFunctionDynamicSliderAc, @Output, SizeOf(Output))
    else
      Result := PmfCallStoreBuffer(Device, ApmfFunctionDynamicSliderDc, @Output, SizeOf(Output));
    if Result <> 0 then
    begin
      SayNumber(Device, 'APMF apmf_get_dyn_slider_def_dc failed :', Result, False, '');
      Exit;
    end;
    UpdateCnqfModes(Device.Cnqf, Source, Output);
    UpdateCnqfTransitions(Device.Cnqf, Source, Output);
    UpdateCnqfThresholds(Device.Cnqf, Source);
    for Mode := 0 to CnqfModeCount - 1 do
      Device.Cnqf.Modes[Source, Mode].FanControl.Manual :=
        Device.Cnqf.Modes[Source, Mode].FanControl.FanId <> PmfFanIndexAuto;
  end;
  Device.Cnqf.CurrentMode := CnqfModeBalance;
  Result := 0;
end;

function InitializePmfCnqf(var Device: TPmfDevice): LongInt;
begin
  Result := LoadCnqfDefaults(Device);
  if Result < 0 then
    Exit;
  StartMetricsTable(Device);
  Device.CnqfSupported := True;
  Device.CnqfEnabled := CheckCnqfFlags(Device) <> 0;
  { The balanced thermals for CnQF. }
  if Device.CnqfEnabled and PmfProfileIsBalanced(Device) then
    SetCnqf(Device, PmfCnqfPowerSource(Device), Device.Cnqf.CurrentMode);
end;

{ kstrtobool: 1, y, Y, t, T, on; 0, n, N, f, F, off. }
function ParseBoolean(Text: PChar; Count: LongInt; out Value: Boolean): Boolean;
begin
  Result := Count > 0;
  if not Result then
    Exit;
  case Text[0] of
    '1', 'y', 'Y', 't', 'T': Value := True;
    '0', 'n', 'N', 'f', 'F': Value := False;
    'o', 'O':
      begin
        if Count < 2 then
          Exit(False);
        case Text[1] of
          'n', 'N': Value := True;
          'f', 'F': Value := False;
        else
          Exit(False);
        end;
      end;
  else
    Result := False;
  end;
end;

function WritePmfCnqfEnable(var Device: TPmfDevice; Text: PChar; Count: LongInt): LongInt;
var
  Input: Boolean;
  Source: LongInt;
begin
  if not ParseBoolean(Text, Count, Input) then
    Exit(PmfErrorInvalid);
  Source := PmfCnqfPowerSource(Device);
  Device.CnqfEnabled := Input;
  if Device.CnqfEnabled and PmfProfileIsBalanced(Device) then
    SetCnqf(Device, Source, Device.Cnqf.CurrentMode)
  else if PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) then
    SetPmfSpsPowerLimits(Device);
  Result := Count;
end;

{ --- core.c ------------------------------------------------------------------------- }

function PmfOffersStaticSlider(constref Device: TPmfDevice): Boolean;
begin
  Result := PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) or
    PmfFunctionSupported(Device, ApmfFunctionOsPowerSliderUpdate);
end;

procedure InitializePmfFeatures(var Device: TPmfDevice);
begin
  if PmfOffersStaticSlider(Device) then
    InitializePmfSps(Device);
  { Smart PC (the caller's: it needs the AMD TEE). }
  if not Device.SmartPcEnabled then
    InitializePmfModes(Device);
end;

procedure InitializePmfModes(var Device: TPmfDevice);
begin
  if PmfFunctionSupported(Device, ApmfFunctionAutoMode) then
    InitializePmfAutoMode(Device)
  else if PmfFunctionSupported(Device, ApmfFunctionDynamicSliderAc) or
          PmfFunctionSupported(Device, ApmfFunctionDynamicSliderDc) then
    if InitializePmfCnqf(Device) <> 0 then
      SayText(Device, 'CnQF Init failed');
end;

procedure PmfPowerSourceChanged(var Device: TPmfDevice);
begin
  if PmfFunctionSupported(Device, ApmfFunctionAutoMode) or
     PmfFunctionSupported(Device, ApmfFunctionDynamicSliderDc) or
     PmfFunctionSupported(Device, ApmfFunctionDynamicSliderAc) then
    if (Device.AmtEnabled or Device.CnqfEnabled) and PmfProfileIsBalanced(Device) then
      Exit;
  if PmfFunctionSupported(Device, ApmfFunctionStaticSliderGranular) then
    SetPmfSpsPowerLimits(Device);
  if PmfFunctionSupported(Device, ApmfFunctionOsPowerSliderUpdate) then
    PmfPowerSliderUpdateEvent(Device);
end;

procedure ViewPmfCurrentPowerLimits(var Device: TPmfDevice; var View: TViewText);
var
  Table: TPmfStaticSliderGranular;
  Mode, Source: LongInt;
begin
  Mode := GetPmfProfileMode(Device);
  if Mode < 0 then
    Exit;
  Source := Device.Access.PowerSource(Device.Access.Context);
  FillMemory(@Table, SizeOf(Table), 0);
  UpdatePmfSlider(Device, SliderGet, Mode, Table);
  with Table.Properties[Source, Mode] do
  begin
    AddViewText(View, 'spl:');
    AddViewDecimal(View, Spl);
    AddViewText(View, ' fppt:');
    AddViewDecimal(View, Fppt);
    AddViewText(View, ' sppt:');
    AddViewDecimal(View, Sppt);
    AddViewText(View, ' sppt_apu_only:');
    AddViewDecimal(View, SpptApuOnly);
    AddViewText(View, ' stt_min:');
    AddViewDecimal(View, SttMinimum);
    AddViewText(View, ' stt[APU]:');
    AddViewDecimal(View, SttSkinTemperature[SttTemperatureApu]);
    AddViewText(View, ' stt[HS2]: ');
    AddViewDecimal(View, SttSkinTemperature[SttTemperatureHs2]);
    AddViewCharacter(View, #10);
  end;
end;

procedure ViewPmfCnqfEnable(var Device: TPmfDevice; var View: TViewText);
begin
  if Device.CnqfEnabled then
    AddViewLine(View, 'on')
  else
    AddViewLine(View, 'off');
end;

end.
