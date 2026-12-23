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
  The USB driver test's harness: a completer that keeps what the driver
  completed, a test clock, requests with buffers of their own, USB
  interface descriptions, and the step that lets a driver take what its
  bus completed.
}
unit UsbDriverHarness;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbClass;

type
  TCompletion = record
    RequestId: QWord;
    Status: LongInt;
    Value: Int64;
    ReportTime: QWord;
    Data: TBytes;
  end;

  TListCompleter = class(TRequestCompleter)
  public
    Items: array of TCompletion;
    procedure Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64); override;
    procedure CompleteWithTime(const Request: TDriverRequest; Status: LongInt; Value: Int64; ReportTime: QWord);
      override;
    { The completion of request Id; False if it has none. }
    function Find(Id: QWord; out Completion: TCompletion): Boolean;
    function Count: LongInt;
  end;

  { A request whose buffer lives as long as it does. }
  TTestRequest = class
  public
    Request: TDriverRequest;
    Buffer: TBytes;
    constructor Create(Id: QWord; Operation, Code: LongWord; Value: Int64; BufferLength: LongWord);
  end;

  TEndpointList = array of TAbiGrantUsbEndpoint;

var
  TestNow: QWord = 1000;

function TestClock: QWord;
function Endpoint(Address, Attributes: Byte; MaximumPacket: Word): TAbiGrantUsbEndpoint;
function UsbInterface(Vendor, Product: Word; InterfaceNumber, InterfaceClass, Subclass, Protocol: Byte;
  const Endpoints: array of TAbiGrantUsbEndpoint): TAbiGrantUsbDescription;
{ Lets the driver take its bus's completions until nothing more comes. }
procedure Settle(Driver: TUsbClassDriver);
{ The class event of a completed event read. }
function EventOf(const Completion: TCompletion): TAbiDriverClassEvent;

implementation

const
  { An answer completes in the same step it is asked; ten rounds are
    more than any exchange of the tested drivers takes. }
  SettleRounds = 10;

function TestClock: QWord;
begin
  Result := TestNow;
end;

procedure TListCompleter.Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64);
begin
  CompleteWithTime(Request, Status, Value, 0);
end;

procedure TListCompleter.CompleteWithTime(const Request: TDriverRequest; Status: LongInt; Value: Int64;
  ReportTime: QWord);
var
  Item: TCompletion;
begin
  Item := Default(TCompletion);
  Item.RequestId := Request.Entry.RequestId;
  Item.Status := Status;
  Item.Value := Value;
  Item.ReportTime := ReportTime;
  if (Request.Data <> nil) and (Request.Entry.BufferLength > 0) then
  begin
    SetLength(Item.Data, Request.Entry.BufferLength);
    Move(Request.Data^, Item.Data[0], Request.Entry.BufferLength);
  end;
  Insert(Item, Items, Length(Items));
end;

function TListCompleter.Find(Id: QWord; out Completion: TCompletion): Boolean;
var
  Index: LongInt;
begin
  Completion := Default(TCompletion);
  for Index := 0 to High(Items) do
    if Items[Index].RequestId = Id then
    begin
      Completion := Items[Index];
      Exit(True);
    end;
  Result := False;
end;

function TListCompleter.Count: LongInt;
begin
  Result := Length(Items);
end;

constructor TTestRequest.Create(Id: QWord; Operation, Code: LongWord; Value: Int64; BufferLength: LongWord);
begin
  inherited Create;
  Request := Default(TDriverRequest);
  Request.Entry.RequestId := Id;
  Request.Entry.Operation := Operation;
  Request.Entry.Code := Code;
  Request.Entry.Value := Value;
  Request.Entry.BufferLength := BufferLength;
  SetLength(Buffer, BufferLength);
  if BufferLength > 0 then
  begin
    FillChar(Buffer[0], BufferLength, 0);
    Request.Data := @Buffer[0];
  end;
end;

function Endpoint(Address, Attributes: Byte; MaximumPacket: Word): TAbiGrantUsbEndpoint;
begin
  Result := Default(TAbiGrantUsbEndpoint);
  Result.Address := Address;
  Result.Attributes := Attributes;
  Result.MaximumPacket := MaximumPacket;
  Result.Interval := 1;
end;

function UsbInterface(Vendor, Product: Word; InterfaceNumber, InterfaceClass, Subclass, Protocol: Byte;
  const Endpoints: array of TAbiGrantUsbEndpoint): TAbiGrantUsbDescription;
var
  Index: LongInt;
begin
  Result := Default(TAbiGrantUsbDescription);
  Result.Size := SizeOf(Result);
  Result.Vendor := Vendor;
  Result.Product := Product;
  Result.Release := $0100;
  Result.InterfaceNumber := InterfaceNumber;
  Result.InterfaceClass := InterfaceClass;
  Result.InterfaceSubclass := Subclass;
  Result.InterfaceProtocol := Protocol;
  Result.EndpointCount := Length(Endpoints);
  for Index := 0 to High(Endpoints) do
    Result.Endpoints[Index] := Endpoints[Index];
  StrPLCopy(@Result.Location[0], 'usb:1-2', High(Result.Location));
end;

procedure Settle(Driver: TUsbClassDriver);
var
  Round: LongInt;
begin
  for Round := 1 to SettleRounds do
    Driver.ServeBus;
end;

function EventOf(const Completion: TCompletion): TAbiDriverClassEvent;
begin
  Result := Default(TAbiDriverClassEvent);
  if Length(Completion.Data) >= SizeOf(Result) then
    Move(Completion.Data[0], Result, SizeOf(Result));
end;

end.
