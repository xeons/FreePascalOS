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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  The relay test device's driver (Relay.TestDevice in the kernel): the
  user-mode twin of the I/O self test's driver (Kernel.IoSelfTest).

    - Reads wait for data: bytes written to the device, or the value of
      each interrupt raised (4 bytes, little endian). The interrupt
      path is a real driver's: read the status register, read the
      data, clear the line (write 1), acknowledge.
    - Controls (ControlRelayTest*): Echo answers Argument + 1 at once;
      Delay completes after Argument ms, or with ErrorTimedOut just
      before its deadline; Hold waits for its cancel (or the deadline);
      Crash crashes the host; Probe tries what the sandbox must refuse
      (RelayTest.Probes); Stall completes after Argument ms whatever
      its deadline or a cancel (a driver that hangs); Record answers
      the interrupts handled, kept across restarts in the restart
      record.
    - A cancel completes a waiting request with ErrorInterrupted.

  Nothing here calls the kernel: a host test runs it on a replay bus.
}
unit RelayTest.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.Objects;

type
  TWaitKind = (WaitRead, WaitDelay, WaitHold, WaitStall);

  TWaitingRequest = record
    Request: TDriverRequest;
    Kind: TWaitKind;
    { Uptime ms when it completes; 0: only by data or a cancel. }
    DueAt: QWord;
    { The status it completes with when DueAt comes. }
    DueStatus: LongInt;
    DueValue: Int64;
  end;

  TProbeFunction = function(Bus: TDeviceBus): LongWord;
  TClockFunction = function: QWord;

  TRelayTestDriver = class(TDriver)
  private
    FLine: TDeviceInterrupt;
    FWaiting: array of TWaitingRequest;
    FWaitingCount: LongInt;
    FData: TBytes;
    FInterruptsHandled: QWord;
    procedure Wait(const Request: TDriverRequest; Kind: TWaitKind; DueAt: QWord; DueStatus: LongInt;
      DueValue: Int64);
    procedure RemoveWaiting(Index: LongInt);
    procedure FeedReads;
    procedure TakeControl(const Request: TDriverRequest);
    function BeforeDeadline(const Request: TDriverRequest): QWord;
  public
    Probe: TProbeFunction;
    Clock: TClockFunction;
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    procedure InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord); override;
    function NextTimer: QWord; override;
    procedure TimerDue(Now: QWord); override;
    function TakeRestartRecord(out RecordBytes: TBytes): Boolean; override;
    function InterruptCount: LongInt; override;
    function InterruptAt(Index: LongInt): TDeviceInterrupt; override;
    property WaitingCount: LongInt read FWaitingCount;
    property InterruptsHandled: QWord read FInterruptsHandled;
  end;

const
  { Completes this long before a request's deadline at the latest. }
  DeadlineMarginMilliseconds = 100;
  MaximumBufferedBytes = 4096;

implementation

const
  RegistersResource = 0;
  LineResource = 1;

destructor TRelayTestDriver.Destroy;
begin
  FLine.Free;
  inherited Destroy;
end;

function TRelayTestDriver.Name: string;
begin
  Result := 'relaytest';
end;

function TRelayTestDriver.Version: string;
begin
  Result := '1.0';
end;

function TRelayTestDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
var
  Description: TAbiGrantDescription;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if Result = ErrorNone then
    Result := Bus.Describe(Description);
  if Result <> ErrorNone then
    Exit;
  if (Description.ResourceCount < 2) or (Description.Resources[RegistersResource].Kind <> GrantResourceMemory) or
     (Description.Resources[RegistersResource].Length < RelayTestRegisterBytes) or
     (Description.Resources[LineResource].Kind <> GrantResourceInterrupt) then
    Exit(ErrorNoDevice);
  if Length(RestartRecord) = SizeOf(QWord) then
    Move(RestartRecord[0], FInterruptsHandled, SizeOf(QWord));
end;

function TRelayTestDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
begin
  Classes := Default(TClassDeviceList);
  Result := Bus.ConnectInterrupt(LineResource, FLine);
  if Result <> ErrorNone then
    Exit;
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassTest;
end;

function TRelayTestDriver.BeforeDeadline(const Request: TDriverRequest): QWord;
begin
  Result := 0;
  if Request.Entry.Deadline > DeadlineMarginMilliseconds then
    Result := Request.Entry.Deadline - DeadlineMarginMilliseconds;
end;

procedure TRelayTestDriver.Wait(const Request: TDriverRequest; Kind: TWaitKind; DueAt: QWord; DueStatus: LongInt;
  DueValue: Int64);
begin
  if FWaitingCount = Length(FWaiting) then
    SetLength(FWaiting, 16 + 2 * FWaitingCount);
  FWaiting[FWaitingCount].Request := Request;
  FWaiting[FWaitingCount].Kind := Kind;
  FWaiting[FWaitingCount].DueAt := DueAt;
  FWaiting[FWaitingCount].DueStatus := DueStatus;
  FWaiting[FWaitingCount].DueValue := DueValue;
  Inc(FWaitingCount);
end;

procedure TRelayTestDriver.RemoveWaiting(Index: LongInt);
begin
  if Index < FWaitingCount - 1 then
    Move(FWaiting[Index + 1], FWaiting[Index], (FWaitingCount - Index - 1) * SizeOf(TWaitingRequest));
  Dec(FWaitingCount);
end;

procedure TRelayTestDriver.FeedReads;
var
  Index: LongInt;
  Bytes: LongInt;
  Request: TDriverRequest;
begin
  Index := 0;
  while (Index < FWaitingCount) and (Length(FData) > 0) do
  begin
    if FWaiting[Index].Kind <> WaitRead then
    begin
      Inc(Index);
      Continue;
    end;
    Request := FWaiting[Index].Request;
    Bytes := Length(FData);
    if Bytes > LongInt(Request.Entry.BufferLength) then
      Bytes := Request.Entry.BufferLength;
    Move(FData[0], Request.Data^, Bytes);
    FData := Copy(FData, Bytes, Length(FData) - Bytes);
    RemoveWaiting(Index);
    Complete(Request, ErrorNone, Bytes);
  end;
end;

procedure TRelayTestDriver.TakeControl(const Request: TDriverRequest);
var
  Now: QWord;
  DueAt: QWord;
  Status: LongInt;
begin
  Now := Clock();
  case Request.Entry.Code of
    ControlRelayTestEcho:
      Complete(Request, ErrorNone, Request.Entry.Value + 1);
    ControlRelayTestDelay:
      begin
        DueAt := Now + QWord(Request.Entry.Value);
        Status := ErrorNone;
        if (BeforeDeadline(Request) <> 0) and (DueAt > BeforeDeadline(Request)) then
        begin
          DueAt := BeforeDeadline(Request);
          Status := ErrorTimedOut;
        end;
        Wait(Request, WaitDelay, DueAt, Status, 0);
      end;
    ControlRelayTestHold:
      Wait(Request, WaitHold, BeforeDeadline(Request), ErrorTimedOut, 0);
    ControlRelayTestCrash:
      { A real crash: the host dies of the fault. Sent again after the
        restart, it has done its work: done. }
      if (Request.Entry.Flags and DriverEntryReplayed) <> 0 then
        Complete(Request, ErrorNone, 0)
      else
        PLongWord(nil)^ := $DEAD;
    ControlRelayTestProbe:
      if Assigned(Probe) then
        Complete(Request, ErrorNone, Probe(Bus))
      else
        Complete(Request, ErrorUnsupported, 0);
    ControlRelayTestStall:
      Wait(Request, WaitStall, Now + QWord(Request.Entry.Value), ErrorNone, 0);
    ControlRelayTestRecord:
      Complete(Request, ErrorNone, Int64(FInterruptsHandled));
  else
    Complete(Request, ErrorUnsupported, 0);
  end;
end;

procedure TRelayTestDriver.StartRequest(const Request: TDriverRequest);
var
  Bytes: LongInt;
  Start: LongInt;
begin
  case Request.Entry.Operation of
    DriverRequestRead:
      begin
        Wait(Request, WaitRead, BeforeDeadline(Request), ErrorTimedOut, 0);
        FeedReads;
      end;
    DriverRequestWrite:
      begin
        Bytes := Request.Entry.BufferLength;
        if Length(FData) + Bytes > MaximumBufferedBytes then
          Bytes := MaximumBufferedBytes - Length(FData);
        Start := Length(FData);
        SetLength(FData, Start + Bytes);
        if Bytes > 0 then
          Move(Request.Data^, FData[Start], Bytes);
        Complete(Request, ErrorNone, Bytes);
        FeedReads;
      end;
    DriverRequestControl:
      TakeControl(Request);
  else
    Complete(Request, ErrorInvalidArgument, 0);
  end;
end;

procedure TRelayTestDriver.Cancel(RequestId: QWord);
var
  Index: LongInt;
  Request: TDriverRequest;
begin
  for Index := 0 to FWaitingCount - 1 do
    if FWaiting[Index].Request.Entry.RequestId = RequestId then
    begin
      { A stalled request does not even see its cancel. }
      if FWaiting[Index].Kind = WaitStall then
        Exit;
      Request := FWaiting[Index].Request;
      RemoveWaiting(Index);
      Complete(Request, ErrorInterrupted, 0);
      Exit;
    end;
end;

procedure TRelayTestDriver.InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord);
var
  Value: LongWord;
  Start: LongInt;
begin
  if (Bus.Read32(RegistersResource, RelayTestRegisterStatus) and 1) <> 0 then
  begin
    Value := Bus.Read32(RegistersResource, RelayTestRegisterData);
    Bus.Write32(RegistersResource, RelayTestRegisterStatus, 1);
    Inc(FInterruptsHandled);
    FRecordChanged := True;
    if Length(FData) + 4 <= MaximumBufferedBytes then
    begin
      Start := Length(FData);
      SetLength(FData, Start + 4);
      Move(Value, FData[Start], 4);
    end;
  end;
  Interrupt.Acknowledge;
  FeedReads;
end;

function TRelayTestDriver.NextTimer: QWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to FWaitingCount - 1 do
    if (FWaiting[Index].DueAt <> 0) and ((Result = 0) or (FWaiting[Index].DueAt < Result)) then
      Result := FWaiting[Index].DueAt;
end;

procedure TRelayTestDriver.TimerDue(Now: QWord);
var
  Index: LongInt;
  Waiting: TWaitingRequest;
begin
  Index := 0;
  while Index < FWaitingCount do
  begin
    Waiting := FWaiting[Index];
    if (Waiting.DueAt = 0) or (Waiting.DueAt > Now) then
    begin
      Inc(Index);
      Continue;
    end;
    RemoveWaiting(Index);
    Complete(Waiting.Request, Waiting.DueStatus, Waiting.DueValue);
  end;
end;

function TRelayTestDriver.TakeRestartRecord(out RecordBytes: TBytes): Boolean;
begin
  FRecordChanged := False;
  SetLength(RecordBytes, SizeOf(QWord));
  Move(FInterruptsHandled, RecordBytes[0], SizeOf(QWord));
  Result := True;
end;

function TRelayTestDriver.InterruptCount: LongInt;
begin
  if FLine <> nil then
    Result := 1
  else
    Result := 0;
end;

function TRelayTestDriver.InterruptAt(Index: LongInt): TDeviceInterrupt;
begin
  if Index = 0 then
    Result := FLine
  else
    Result := nil;
end;

end.
