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
  A grant's reach into the ACPI namespace (U4): its own device's
  methods and nothing else.

  Evaluating (ControlGrantAcpiEvaluate): the method is looked up among
  the device's own children only (no path: a name, no scope search
  upwards, as acpi_evaluate_object with a relative single segment
  would), checked against the policy (Relay.I2cPolicy: listed in the
  manifest, not one of the kernel's power or enumeration methods; a
  _DSM's UUID and function), and run on the ACPI thread
  (Relay.AcpiCalls). Its argument is an integer, a buffer or a string;
  a _DSM's goes in a package of one (none: an empty package, as
  acpi_evaluate_dsm with argv4 NULL). The result comes back as an
  integer, a buffer, a string or a package of integers.

  Power (ControlGrantSetPower): the device's _PS0 or _PS3, run by the
  kernel (the design's "power through power calls": the driver says the
  state, the kernel knows the methods); without them, nothing to do.

  Notifications: a device's Notify (Io.AcpiEvents' handler, while AML
  runs: only noted) is queued for its watcher, up to
  GrantAcpiMaximumNotifications values (the rest counted lost), and its
  interrupt source fires (an edge source: Relay.Interrupts); the driver
  takes the values (ControlGrantAcpiTakeNotifications). The watch is
  the binding's for the relay's life.
}
unit Relay.AcpiGrant;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.SpinLock,
  Relay.Interrupts,
  Relay.I2cPolicy;

type
  PAcpiWatch = ^TAcpiWatch;
  TAcpiWatch = record
    Node: Pointer;
    Source: TInterruptSource;
    Masked: Boolean;
    Lock: TSpinLock;
    Count: LongWord;
    Lost: LongWord;
    Values: array[0..GrantAcpiMaximumNotifications - 1] of LongWord;
  end;

{ The device's method or _DSM (Node: its AML node) as Request asks. }
function EvaluateGrantMethod(Node: Pointer; constref Policy: TI2cGrantPolicy; var Request: TAbiGrantAcpiEvaluate;
  Argument: PByte; Output: PByte; Capacity: LongWord): LongInt;
{ _PS0 or _PS3 of Node. }
function SetGrantPower(Node: Pointer; State: LongWord): LongInt;
{ Starts and ends watching Node's notifications (Watch is the caller's,
  kept while watched). }
procedure WatchAcpiNode(Watch: PAcpiWatch; Node: Pointer);
procedure UnwatchAcpiNode(Watch: PAcpiWatch);
procedure TakeAcpiNotifications(Watch: PAcpiWatch; out Notifications: TAbiGrantAcpiNotifications);

implementation

uses
  Runtime.Memory,
  Kernel.PriorityLevel,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Io.AcpiEvents,
  Relay.AcpiCalls;

{ --- Evaluating ------------------------------------------------------------------ }

function IsDeviceFunction(constref Name: array of Char): Boolean;
begin
  Result := (Name[0] = '_') and (Name[1] = 'D') and (Name[2] = 'S') and (Name[3] = 'M');
end;

type
  TEvaluation = record
    Node: PAmlNode;
    Request: ^TAbiGrantAcpiEvaluate;
    Argument: PByte;
    Output: PByte;
    Capacity: LongWord;
    Status: LongInt;
  end;
  PEvaluation = ^TEvaluation;

function ArgumentValue(Kind: LongWord; Integer: QWord; Data: PByte; Length: LongWord): TAmlValue;
begin
  case Kind of
    GrantAcpiInteger: Result := MakeInteger(Integer);
    GrantAcpiBuffer: Result := MakeBufferFrom(Data, Length);
    GrantAcpiString: Result := MakeString(Data, Length);
  else
    Result := MakeInteger(0);
  end;
end;

procedure StoreResult(Evaluation: PEvaluation; const Value: TAmlValue);
var
  Request: ^TAbiGrantAcpiEvaluate;
  Length: LongWord;
  Index: LongWord;
  Element: PAmlValue;
begin
  Request := Evaluation^.Request;
  Request^.ResultKind := GrantAcpiNone;
  Request^.ResultLength := 0;
  Request^.ResultInteger := 0;
  case Value.Kind of
    AmlInteger:
      begin
        Request^.ResultKind := GrantAcpiInteger;
        Request^.ResultInteger := Value.Integer;
      end;
    AmlBuffer, AmlString:
      begin
        if Value.Kind = AmlBuffer then
          Request^.ResultKind := GrantAcpiBuffer
        else
          Request^.ResultKind := GrantAcpiString;
        Length := ValueLength(Value);
        if Length > Evaluation^.Capacity then
        begin
          Evaluation^.Status := ErrorMessageTooLong;
          Exit;
        end;
        if Length > 0 then
          CopyMemory(Evaluation^.Output, ValueData(Value), Length);
        Request^.ResultLength := Length;
      end;
    AmlPackage:
      begin
        Request^.ResultKind := GrantAcpiIntegers;
        if Value.Package = nil then
          Exit;
        if Value.Package^.Count * 8 > Evaluation^.Capacity then
        begin
          Evaluation^.Status := ErrorMessageTooLong;
          Exit;
        end;
        Index := 0;
        while Index < Value.Package^.Count do
        begin
          Element := @Value.Package^.Elements[Index];
          if Element^.Kind <> AmlInteger then
          begin
            Evaluation^.Status := ErrorUnsupported;
            Exit;
          end;
          PQWord(Evaluation^.Output + Index * 8)^ := Element^.Integer;
          Inc(Index);
        end;
        Request^.ResultLength := Value.Package^.Count * 8;
      end;
  end;
end;

procedure EvaluateOnAcpiThread(Context: Pointer);
var
  Evaluation: PEvaluation;
  Request: ^TAbiGrantAcpiEvaluate;
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Package: TAmlValue;
  Count: Integer;
  Value: TAmlValue;
  Index: Integer;
begin
  Evaluation := PEvaluation(Context);
  Request := Evaluation^.Request;
  Method := FindChild(Evaluation^.Node, TAmlNameSegment(Request^.Method));
  if Method = nil then
  begin
    Evaluation^.Status := ErrorNotFound;
    Exit;
  end;
  Count := 0;
  if IsDeviceFunction(Request^.Method) then
  begin
    Arguments[0] := MakeBufferFrom(@Request^.Uuid[0], SizeOf(Request^.Uuid));
    Arguments[1] := MakeInteger(Request^.Revision);
    Arguments[2] := MakeInteger(Request^.FunctionIndex);
    if Request^.ArgumentKind = GrantAcpiNone then
      Arguments[3] := MakePackage(0)
    else
    begin
      Package := MakePackage(1);
      if Package.Package <> nil then
        Package.Package^.Elements[0] := ArgumentValue(Request^.ArgumentKind, Request^.ArgumentInteger,
          Evaluation^.Argument, Request^.ArgumentLength);
      Arguments[3] := Package;
    end;
    Count := 4;
  end
  else if Request^.ArgumentKind <> GrantAcpiNone then
  begin
    Arguments[0] := ArgumentValue(Request^.ArgumentKind, Request^.ArgumentInteger, Evaluation^.Argument,
      Request^.ArgumentLength);
    Count := 1;
  end;
  if EvaluateNode(Method, @Arguments[0], Count, Value) then
  begin
    Evaluation^.Status := ErrorNone;
    StoreResult(Evaluation, Value);
    ReleaseValue(Value);
  end
  else
    Evaluation^.Status := ErrorIo;
  for Index := 0 to Count - 1 do
    ReleaseValue(Arguments[Index]);
end;

function EvaluateGrantMethod(Node: Pointer; constref Policy: TI2cGrantPolicy; var Request: TAbiGrantAcpiEvaluate;
  Argument: PByte; Output: PByte; Capacity: LongWord): LongInt;
var
  Evaluation: TEvaluation;
  Name: TAcpiMethodName;
begin
  if Node = nil then
    Exit(ErrorUnsupported);
  if not (Request.ArgumentKind in [GrantAcpiNone, GrantAcpiInteger, GrantAcpiBuffer, GrantAcpiString]) then
    Exit(ErrorInvalidArgument);
  Name := TAcpiMethodName(Request.Method);
  if IsDeviceFunction(Name) then
    Result := CheckDeviceFunction(Policy, Request.Uuid, Request.FunctionIndex)
  else
    Result := CheckAcpiMethod(Policy, Name);
  if Result <> ErrorNone then
    Exit;
  Evaluation.Node := PAmlNode(Node);
  Evaluation.Request := @Request;
  Evaluation.Argument := Argument;
  Evaluation.Output := Output;
  Evaluation.Capacity := Capacity;
  Evaluation.Status := ErrorIo;
  if not RunAcpiCall(@EvaluateOnAcpiThread, @Evaluation) then
    Exit(ErrorOutOfMemory);
  Result := Evaluation.Status;
end;

{ --- Power ------------------------------------------------------------------------ }

type
  TPowerCall = record
    Node: PAmlNode;
    Method: TAmlNameSegment;
    Status: LongInt;
  end;
  PPowerCall = ^TPowerCall;

procedure PowerOnAcpiThread(Context: Pointer);
var
  Call: PPowerCall;
  Method: PAmlNode;
  Value: TAmlValue;
begin
  Call := PPowerCall(Context);
  Method := FindChild(Call^.Node, Call^.Method);
  Call^.Status := ErrorNone;
  if Method = nil then
    Exit;
  if EvaluateNode(Method, nil, 0, Value) then
    ReleaseValue(Value)
  else
    Call^.Status := ErrorIo;
end;

function SetGrantPower(Node: Pointer; State: LongWord): LongInt;
var
  Call: TPowerCall;
begin
  if Node = nil then
    Exit(ErrorNone);
  Call.Node := PAmlNode(Node);
  if State = GrantPowerD0 then
    Call.Method := SegmentOf('_PS0')
  else
    Call.Method := SegmentOf('_PS3');
  Call.Status := ErrorIo;
  if not RunAcpiCall(@PowerOnAcpiThread, @Call) then
    Exit(ErrorOutOfMemory);
  Result := Call.Status;
end;

{ --- Notifications ------------------------------------------------------------------ }

const
  MaximumWatches = 16;

var
  Watches: array[0..MaximumWatches - 1] of PAcpiWatch;
  WatchesLock: TSpinLock;
  WatchingReady: Boolean = False;

procedure MaskWatch(Context: Pointer);
begin
  PAcpiWatch(Context)^.Masked := True;
end;

procedure UnmaskWatch(Context: Pointer);
begin
  PAcpiWatch(Context)^.Masked := False;
end;

function WatchAsserting(Context: Pointer): Boolean;
begin
  Result := False;
end;

const
  WatchOperations: TInterruptSourceOperations = (Mask: @MaskWatch; Unmask: @UnmaskWatch;
    IsAsserting: @WatchAsserting);

{ Io.AcpiEvents' handler: while AML runs (the interpreter's lock held,
  a thread). }
function TakeNotify(Node: Pointer; Value: QWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  WatchLevel: TPriorityLevel;
  Index: LongInt;
  Watch: PAcpiWatch;
  Fire: PInterruptSource;
begin
  Result := False;
  Fire := nil;
  PreviousLevel := AcquireSpinLock(WatchesLock);
  for Index := 0 to MaximumWatches - 1 do
  begin
    Watch := Watches[Index];
    if (Watch = nil) or (Watch^.Node <> Node) then
      Continue;
    WatchLevel := AcquireSpinLock(Watch^.Lock);
    if Watch^.Count < GrantAcpiMaximumNotifications then
    begin
      Watch^.Values[Watch^.Count] := LongWord(Value);
      Inc(Watch^.Count);
    end
    else
      Inc(Watch^.Lost);
    ReleaseSpinLock(Watch^.Lock, WatchLevel);
    Fire := @Watch^.Source;
    Result := True;
    Break;
  end;
  ReleaseSpinLock(WatchesLock, PreviousLevel);
  if Fire <> nil then
    InterruptSourceFired(Fire);
end;

procedure WatchAcpiNode(Watch: PAcpiWatch; Node: Pointer);
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
begin
  if not WatchingReady then
  begin
    InitializeSpinLock(WatchesLock);
    WatchingReady := True;
    RegisterNotifyHandler(@TakeNotify);
  end;
  FillMemory(Watch, SizeOf(TAcpiWatch), 0);
  Watch^.Node := Node;
  Watch^.Masked := True;
  InitializeSpinLock(Watch^.Lock);
  Watch^.Source.Operations := @WatchOperations;
  Watch^.Source.Context := Watch;
  Watch^.Source.LevelTriggered := False;
  if Node = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(WatchesLock);
  for Index := 0 to MaximumWatches - 1 do
    if Watches[Index] = nil then
    begin
      Watches[Index] := Watch;
      Break;
    end;
  ReleaseSpinLock(WatchesLock, PreviousLevel);
end;

procedure UnwatchAcpiNode(Watch: PAcpiWatch);
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
begin
  if not WatchingReady then
    Exit;
  PreviousLevel := AcquireSpinLock(WatchesLock);
  for Index := 0 to MaximumWatches - 1 do
    if Watches[Index] = Watch then
      Watches[Index] := nil;
  ReleaseSpinLock(WatchesLock, PreviousLevel);
end;

procedure TakeAcpiNotifications(Watch: PAcpiWatch; out Notifications: TAbiGrantAcpiNotifications);
var
  PreviousLevel: TPriorityLevel;
begin
  FillMemory(@Notifications, SizeOf(Notifications), 0);
  PreviousLevel := AcquireSpinLock(Watch^.Lock);
  Notifications.Count := Watch^.Count;
  Notifications.Lost := Watch^.Lost;
  if Watch^.Count > 0 then
    CopyMemory(@Notifications.Values[0], @Watch^.Values[0], Watch^.Count * SizeOf(LongWord));
  Watch^.Count := 0;
  Watch^.Lost := 0;
  ReleaseSpinLock(Watch^.Lock, PreviousLevel);
end;

end.
