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
  A user-mode driver as an object: a TDriver subclass overrides what it
  handles; the host (Driver.Host) calls it from one thread, in order,
  for the relay's control messages and for each request of its class
  device's ring. A test harness (Driver.Replay) calls it the same way.

  Requests arrive with StartRequest; a driver completes each once, now or
  later (Complete), through the completer the host set. A request's
  data (TDriverRequest.Data) is in the ring's shared pool: it stays
  valid until the request is completed. Cancel names a request it was
  given; the driver completes it with ErrorInterrupted if it still can,
  or ignores the cancel if the request is already done. Every request
  carries a deadline (uptime milliseconds): a driver completes before
  it (with ErrorTimedOut if it must), or the relay takes the request
  away and restarts the driver as hung.

  Timers: NextTimer says when TimerDue is wanted next (0: never).

  A bus with transfers of its own (a USB interface: Driver.UsbBus) has
  its completions taken in ServeBus, after the requests, each turn of
  the host.

  A driver of a user-mode class service (DriverClassService: a printer,
  scanner, fingerprint or smart card reader) gets the channel the
  driver service connected to the service's port for it
  (ServiceChannel, -1 if none): the host waits on ServiceWaitHandle too
  and calls ServeService each turn.

  SurpriseRemoved says the device is gone: nothing more reaches it, the
  host ends after it.
}
unit Driver.Objects;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus;

type
  TDriverRequest = record
    Entry: TAbiDriverRingEntry;
    { Entry.BufferLength bytes in the pool, nil without a buffer. }
    Data: PByte;
  end;
  PDriverRequest = ^TDriverRequest;

  TRequestCompleter = class
  public
    procedure Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64); virtual; abstract;
    { The same with when the device's report the completion carries
      came (microseconds since boot), for the relay's latency figures. }
    procedure CompleteWithTime(const Request: TDriverRequest; Status: LongInt; Value: Int64; ReportTime: QWord);
      virtual;
  end;

  TClassDeviceList = record
    Count: LongWord;
    Classes: array[0..DriverMaximumClassDevices - 1] of LongWord;
  end;

  TDriver = class
  protected
    FBus: TDeviceBus;
    FCompleter: TRequestCompleter;
    FIdentifier: string;
    FGeneration: LongWord;
    FCheckFlags: LongWord;
    { Set by the driver when it has a new restart record to save. }
    FRecordChanged: Boolean;
    FServiceChannel: Int64;
  public
    constructor Create;
    function Name: string; virtual; abstract;
    function Version: string; virtual; abstract;
    { The device is the driver's (Bus); RestartRecord is what its last
      instance saved, empty if none. }
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; virtual;
    function StartDevice(out Classes: TClassDeviceList): LongInt; virtual; abstract;
    procedure StopDevice(Reason: LongWord); virtual;
    procedure OpenClient(Context, ProcessId, UserId: LongWord); virtual;
    procedure CloseClient(Context: LongWord); virtual;
    procedure StartRequest(const Request: TDriverRequest); virtual; abstract;
    procedure Cancel(RequestId: QWord); virtual; abstract;
    procedure InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord); virtual;
    function NextTimer: QWord; virtual;
    procedure TimerDue(Now: QWord); virtual;
    { The record to save now (FRecordChanged was set); False: none. }
    function TakeRestartRecord(out RecordBytes: TBytes): Boolean; virtual;
    { Every interrupt the driver connected, for the host to wait on. }
    function InterruptCount: LongInt; virtual;
    function InterruptAt(Index: LongInt): TDeviceInterrupt; virtual;
    procedure ServeBus; virtual;
    procedure SurpriseRemoved; virtual;
    { System suspend (DriverMessageSuspend, before programs are frozen)
      and resume (DriverMessageResume, after they are thawed): the
      device quieted and brought back. By default nothing: the device
      stays as it is (the kernel's bus suspends below it). }
    function Suspend: LongInt; virtual;
    procedure Resume; virtual;
    { A handle the host waits on besides its own (-1: none; by default
      the service channel), and the driver's turn at it. }
    function ServiceWaitHandle: Int64; virtual;
    procedure ServeService; virtual;
    property ServiceChannel: Int64 read FServiceChannel write FServiceChannel;
    procedure Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64);
    property Completer: TRequestCompleter read FCompleter write FCompleter;
    property Bus: TDeviceBus read FBus;
    property CheckFlags: LongWord read FCheckFlags write FCheckFlags;
    property RecordChanged: Boolean read FRecordChanged;
  end;

  TDriverClass = class of TDriver;

implementation

constructor TDriver.Create;
begin
  inherited Create;
  FServiceChannel := -1;
end;

function TDriver.ServiceWaitHandle: Int64;
begin
  Result := FServiceChannel;
end;

procedure TDriver.ServeService;
begin
end;

procedure TRequestCompleter.CompleteWithTime(const Request: TDriverRequest; Status: LongInt; Value: Int64;
  ReportTime: QWord);
begin
  Complete(Request, Status, Value);
end;

procedure TDriver.ServeBus;
begin
end;

procedure TDriver.SurpriseRemoved;
begin
end;

function TDriver.Suspend: LongInt;
begin
  Result := ErrorNone;
end;

procedure TDriver.Resume;
begin
end;

function TDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  FBus := DeviceBus;
  FIdentifier := Identifier;
  FGeneration := Generation;
  Result := ErrorNone;
end;

procedure TDriver.StopDevice(Reason: LongWord);
begin
end;

procedure TDriver.OpenClient(Context, ProcessId, UserId: LongWord);
begin
end;

procedure TDriver.CloseClient(Context: LongWord);
begin
end;

procedure TDriver.InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord);
begin
  Interrupt.Acknowledge;
end;

function TDriver.NextTimer: QWord;
begin
  Result := 0;
end;

procedure TDriver.TimerDue(Now: QWord);
begin
end;

function TDriver.TakeRestartRecord(out RecordBytes: TBytes): Boolean;
begin
  RecordBytes := nil;
  FRecordChanged := False;
  Result := False;
end;

function TDriver.InterruptCount: LongInt;
begin
  Result := 0;
end;

function TDriver.InterruptAt(Index: LongInt): TDeviceInterrupt;
begin
  Result := nil;
end;

procedure TDriver.Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64);
begin
  FCompleter.Complete(Request, Status, Value);
end;

end.
