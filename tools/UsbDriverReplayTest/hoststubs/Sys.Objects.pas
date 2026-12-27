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
  The channel calls of userland's Sys.Objects as the host tests have
  them: a channel is a number with a queue of messages each way, in
  memory. What a driver sends on a channel the test takes
  (TakeStubMessage); what the test puts (PutStubMessage) the driver
  receives. A channel closed by the test's end (CloseStubPeer) answers
  ErrorBrokenPipe once its queue is empty.
}
unit Sys.Objects;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

procedure CloseHandle(Handle: Int64);
function SendMessage(Channel: Int64; Data: Pointer; Length: QWord; const Handles: array of Int64): LongInt;
function ReceiveMessage(Channel: Int64; Buffer: Pointer; Capacity: QWord; out Length: QWord;
  var Handles: array of Int64; out HandleCount: QWord): LongInt;
function WaitForMessage(Channel: Int64; Buffer: Pointer; Capacity: QWord; out Length: QWord;
  var Handles: array of Int64; out HandleCount: QWord; Timeout: Int64): LongInt;

{ The test's end. }
function NewStubChannel: Int64;
function TakeStubMessage(Channel: Int64; out Data: TBytes): Boolean;
procedure PutStubMessage(Channel: Int64; const Data: TBytes);
procedure CloseStubPeer(Channel: Int64);
function StubChannelClosed(Channel: Int64): Boolean;

implementation

type
  TStubChannel = record
    ToTest, ToProgram: array of TBytes;
    PeerClosed, Closed: Boolean;
  end;

var
  Channels: array of TStubChannel;

function Valid(Channel: Int64): Boolean;
begin
  Result := (Channel >= 1) and (Channel <= Length(Channels));
end;

function NewStubChannel: Int64;
begin
  SetLength(Channels, Length(Channels) + 1);
  Channels[High(Channels)] := Default(TStubChannel);
  Result := Length(Channels);
end;

procedure CloseHandle(Handle: Int64);
begin
  if Valid(Handle) then
    Channels[Handle - 1].Closed := True;
end;

function SendMessage(Channel: Int64; Data: Pointer; Length: QWord; const Handles: array of Int64): LongInt;
var
  Bytes: TBytes;
begin
  if not Valid(Channel) or Channels[Channel - 1].Closed then
    Exit(ErrorBadHandle);
  if Channels[Channel - 1].PeerClosed then
    Exit(ErrorBrokenPipe);
  Bytes := nil;
  SetLength(Bytes, Length);
  if Length > 0 then
    Move(Data^, Bytes[0], Length);
  Insert(Bytes, Channels[Channel - 1].ToTest, System.Length(Channels[Channel - 1].ToTest));
  Result := ErrorNone;
end;

function ReceiveMessage(Channel: Int64; Buffer: Pointer; Capacity: QWord; out Length: QWord;
  var Handles: array of Int64; out HandleCount: QWord): LongInt;
var
  Bytes: TBytes;
begin
  Length := 0;
  HandleCount := 0;
  if not Valid(Channel) or Channels[Channel - 1].Closed then
    Exit(ErrorBadHandle);
  if System.Length(Channels[Channel - 1].ToProgram) = 0 then
    if Channels[Channel - 1].PeerClosed then
      Exit(ErrorBrokenPipe)
    else
      Exit(ErrorWouldBlock);
  Bytes := Channels[Channel - 1].ToProgram[0];
  Delete(Channels[Channel - 1].ToProgram, 0, 1);
  if QWord(System.Length(Bytes)) > Capacity then
    Exit(ErrorInvalidArgument);
  Length := System.Length(Bytes);
  if Length > 0 then
    Move(Bytes[0], Buffer^, Length);
  Result := ErrorNone;
end;

function WaitForMessage(Channel: Int64; Buffer: Pointer; Capacity: QWord; out Length: QWord;
  var Handles: array of Int64; out HandleCount: QWord; Timeout: Int64): LongInt;
begin
  Result := ReceiveMessage(Channel, Buffer, Capacity, Length, Handles, HandleCount);
  if Result = ErrorWouldBlock then
    Result := ErrorTimedOut;
end;

function TakeStubMessage(Channel: Int64; out Data: TBytes): Boolean;
begin
  Data := nil;
  Result := Valid(Channel) and (Length(Channels[Channel - 1].ToTest) > 0);
  if Result then
  begin
    Data := Channels[Channel - 1].ToTest[0];
    Delete(Channels[Channel - 1].ToTest, 0, 1);
  end;
end;

procedure PutStubMessage(Channel: Int64; const Data: TBytes);
begin
  if Valid(Channel) then
    Insert(Data, Channels[Channel - 1].ToProgram, Length(Channels[Channel - 1].ToProgram));
end;

procedure CloseStubPeer(Channel: Int64);
begin
  if Valid(Channel) then
    Channels[Channel - 1].PeerClosed := True;
end;

function StubChannelClosed(Channel: Int64): Boolean;
begin
  Result := Valid(Channel) and Channels[Channel - 1].Closed;
end;

end.
