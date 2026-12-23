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
  What the user-mode drivers of USB interfaces share (U1: the keyboard
  light, game controller and test class drivers): a TDriver over a
  TUsbDeviceBus, publishing one class device.

  - AddDevice takes the bus (it must be a USB interface's) and its
    description; StartDevice names the class (ClassKind) after the
    driver's StartUsb.
  - A class that publishes what the device does (a light found, a
    controller's state) does it with class events (Publish): the relay
    keeps reads of DriverControlClassEvent posted, each completed with
    one TAbiDriverClassEvent; events wait here, in order (up to
    EventQueueLimit, the oldest state events dropped first), while no
    read is posted.
  - Every other request goes to ClassRequest; cancels of posted event
    reads complete them ErrorInterrupted, others go to CancelRequest.
  - The bus's completions go to UsbCompleted (ServeBus), in order.
  - Submit hands a transfer to the bus, Say writes a line to the host's
    log (standard error) with the driver's name and the device's
    identifier.
}
unit Driver.UsbClass;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.UsbBus,
  Driver.Objects;

const
  EventQueueLimit = 64;

type
  TUptimeFunction = function: QWord;

  TUsbClassDriver = class(TDriver)
  private
    FEventReads: array of TDriverRequest;
    FEvents: array of TAbiDriverClassEvent;
    procedure SendEvents;
  protected
    FUsb: TUsbDeviceBus;
    FUsbDescription: TAbiGrantUsbDescription;
    FGone: Boolean;
    function ClassKind: LongWord; virtual; abstract;
    { The device is the driver's: set it up (StartDevice). }
    function StartUsb: LongInt; virtual; abstract;
    procedure UsbCompleted(const Completion: TUsbCompletion); virtual; abstract;
    procedure ClassRequest(const Request: TDriverRequest); virtual;
    procedure CancelRequest(RequestId: QWord); virtual;
    procedure Publish(const Event: TAbiDriverClassEvent);
    function Submit(const Transfer: TUsbTransfer): Boolean;
    procedure Say(const Text: string);
    { Uptime milliseconds (Clock's; 0 without one). }
    function Now: QWord;
  public
    { The host's clock (HostUptime), a test's own. }
    Clock: TUptimeFunction;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    procedure ServeBus; override;
    procedure SurpriseRemoved; override;
    { Event reads posted, events waiting (for tests). }
    function PostedEventReads: LongInt;
    function WaitingEvents: LongInt;
    property UsbDescription: TAbiGrantUsbDescription read FUsbDescription;
  end;

function BlankClassEvent(Kind: LongWord): TAbiDriverClassEvent;

implementation

function BlankClassEvent(Kind: LongWord): TAbiDriverClassEvent;
begin
  Result := Default(TAbiDriverClassEvent);
  Result.Size := SizeOf(Result);
  Result.Kind := Kind;
end;

function TUsbClassDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is TUsbDeviceBus) then
    Exit(ErrorUnsupported);
  FUsb := TUsbDeviceBus(DeviceBus);
  Result := FUsb.DescribeUsb(FUsbDescription);
end;

function TUsbClassDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
begin
  Classes := Default(TClassDeviceList);
  Result := StartUsb;
  if Result <> ErrorNone then
    Exit;
  Classes.Count := 1;
  Classes.Classes[0] := ClassKind;
end;

procedure TUsbClassDriver.ClassRequest(const Request: TDriverRequest);
begin
  Complete(Request, ErrorUnsupported, 0);
end;

procedure TUsbClassDriver.CancelRequest(RequestId: QWord);
begin
end;

procedure TUsbClassDriver.SendEvents;
var
  Request: TDriverRequest;
begin
  while (Length(FEventReads) > 0) and (Length(FEvents) > 0) do
  begin
    Request := FEventReads[0];
    Delete(FEventReads, 0, 1);
    Move(FEvents[0], Request.Data^, SizeOf(TAbiDriverClassEvent));
    { With the report's time: the relay measures the stages. }
    if FCompleter <> nil then
      FCompleter.CompleteWithTime(Request, ErrorNone, SizeOf(TAbiDriverClassEvent), FEvents[0].ReportTime)
    else
      Complete(Request, ErrorNone, SizeOf(TAbiDriverClassEvent));
    Delete(FEvents, 0, 1);
  end;
end;

procedure TUsbClassDriver.Publish(const Event: TAbiDriverClassEvent);
var
  Index: LongInt;
  Dropped: Boolean;
begin
  if Length(FEvents) >= EventQueueLimit then
  begin
    { A state that waits is stale once a newer one comes. }
    Dropped := False;
    for Index := 0 to High(FEvents) do
      if FEvents[Index].Kind = DriverClassEventGamepadState then
      begin
        Delete(FEvents, Index, 1);
        Dropped := True;
        Break;
      end;
    if not Dropped then
      Delete(FEvents, 0, 1);
  end;
  SetLength(FEvents, Length(FEvents) + 1);
  FEvents[High(FEvents)] := Event;
  SendEvents;
end;

function TUsbClassDriver.Submit(const Transfer: TUsbTransfer): Boolean;
var
  Id: QWord;
  Status: LongInt;
begin
  if FGone or (FUsb = nil) then
    Exit(False);
  Status := FUsb.Submit(Transfer, Id);
  Result := Status = ErrorNone;
  if not Result and (Status <> ErrorNoDevice) then
    Say(Format('%s transfer on endpoint %.2x not submitted (error %d)', [UsbOperationName(Transfer.Operation),
      Transfer.Endpoint, Status]));
end;

procedure TUsbClassDriver.Say(const Text: string);
begin
  WriteLn(StdErr, Name, ' (', FIdentifier, '): ', Text);
end;

function TUsbClassDriver.Now: QWord;
begin
  if Assigned(Clock) then
    Result := Clock()
  else
    Result := 0;
end;

procedure TUsbClassDriver.StartRequest(const Request: TDriverRequest);
begin
  if (Request.Entry.Operation = DriverRequestRead) and (Request.Entry.Code = DriverControlClassEvent) then
  begin
    if (Request.Data = nil) or (Request.Entry.BufferLength < SizeOf(TAbiDriverClassEvent)) then
    begin
      Complete(Request, ErrorInvalidArgument, 0);
      Exit;
    end;
    SetLength(FEventReads, Length(FEventReads) + 1);
    FEventReads[High(FEventReads)] := Request;
    SendEvents;
    Exit;
  end;
  ClassRequest(Request);
end;

procedure TUsbClassDriver.Cancel(RequestId: QWord);
var
  Index: LongInt;
  Request: TDriverRequest;
begin
  for Index := 0 to High(FEventReads) do
    if FEventReads[Index].Entry.RequestId = RequestId then
    begin
      Request := FEventReads[Index];
      Delete(FEventReads, Index, 1);
      Complete(Request, ErrorInterrupted, 0);
      Exit;
    end;
  CancelRequest(RequestId);
end;

procedure TUsbClassDriver.ServeBus;
var
  Completion: TUsbCompletion;
  Taken: LongInt;
begin
  if FUsb = nil then
    Exit;
  Taken := 0;
  while (Taken < 256) and FUsb.TakeCompletion(Completion) do
  begin
    Inc(Taken);
    if Completion.Status = ErrorNoDevice then
      FGone := True;
    UsbCompleted(Completion);
  end;
end;

procedure TUsbClassDriver.SurpriseRemoved;
begin
  FGone := True;
end;

function TUsbClassDriver.PostedEventReads: LongInt;
begin
  Result := Length(FEventReads);
end;

function TUsbClassDriver.WaitingEvents: LongInt;
begin
  Result := Length(FEvents);
end;

end.
