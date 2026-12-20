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
  How the connection manager's logic reaches the routers: reading and
  writing their configuration spaces, waiting, and the time. In the
  kernel these are control packets through the host interface
  (Usb4.ControlChannel); in the host tests a simulated router answers.
  So router setup, paths and tunnels are the same code in both.

  Plain Pascal, host tested (make usb4-test).
}
unit Usb4.Access;

{$mode objfpc}
{$pointermath on}

interface

uses
  Usb4.Routes;

type
  TUsb4Result = (
    Usb4Success,
    { No answer, after the retries. }
    Usb4TimedOut,
    { A router answered with an error notification (LastRouterError). }
    Usb4RouterError,
    { The adapter on the way is not connected (the router went away). }
    Usb4NotConnected,
    { The host interface could not send. }
    Usb4TransportFailed,
    Usb4NotSupported,
    Usb4Busy,
    Usb4NoResources,
    Usb4BadData);

  TUsb4ReadRoutine = function(Context: Pointer; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
    Count: Integer; Data: PLongWord): TUsb4Result;
  TUsb4WriteRoutine = function(Context: Pointer; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
    Count: Integer; Data: PLongWord): TUsb4Result;
  TUsb4DelayRoutine = procedure(Context: Pointer; Milliseconds: LongWord);
  TUsb4ClockRoutine = function(Context: Pointer): QWord;
  { The adapter through which the router at Route is reached from above:
    what a response's adapter field says (a read of ROUTER_CS_0). }
  TUsb4UpstreamRoutine = function(Context: Pointer; Route: TUsb4Route; out Adapter: Byte): TUsb4Result;

  TUsb4Access = record
    Context: Pointer;
    Read: TUsb4ReadRoutine;
    Write: TUsb4WriteRoutine;
    Delay: TUsb4DelayRoutine;
    { Milliseconds since some start. }
    Clock: TUsb4ClockRoutine;
    UpstreamAdapter: TUsb4UpstreamRoutine;
  end;

function ReadDwords(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Count: Integer; Data: PLongWord): TUsb4Result;
function WriteDwords(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Count: Integer; Data: PLongWord): TUsb4Result;
function ReadDword(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  out Value: LongWord): TUsb4Result;
function WriteDword(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Value: LongWord): TUsb4Result;
{ Reads, changes (clears Clear, sets SetBits) and writes back one DWORD. }
function ModifyDword(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Clear, SetBits: LongWord): TUsb4Result;
{ Polls the DWORD until (value and Mask) = Wanted, at most TimeoutMs. }
function WaitForBits(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Mask, Wanted: LongWord; TimeoutMs: LongWord; PollMs: LongWord): TUsb4Result;
procedure DelayMilliseconds(constref Access: TUsb4Access; Milliseconds: LongWord);
function Usb4ResultName(Value: TUsb4Result): PChar;

implementation

uses
  Usb4.ControlPackets;

function ReadDwords(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Count: Integer; Data: PLongWord): TUsb4Result;
var
  Done: Integer;
  Part: Integer;
begin
  Done := 0;
  Result := Usb4Success;
  while (Done < Count) and (Result = Usb4Success) do
  begin
    Part := Count - Done;
    if Part > Usb4MaximumTransferDwords then
      Part := Usb4MaximumTransferDwords;
    Result := Access.Read(Access.Context, Route, Adapter, Space, Offset + Done, Part, Data + Done);
    Inc(Done, Part);
  end;
end;

function WriteDwords(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Count: Integer; Data: PLongWord): TUsb4Result;
var
  Done: Integer;
  Part: Integer;
begin
  Done := 0;
  Result := Usb4Success;
  while (Done < Count) and (Result = Usb4Success) do
  begin
    Part := Count - Done;
    if Part > Usb4MaximumTransferDwords then
      Part := Usb4MaximumTransferDwords;
    Result := Access.Write(Access.Context, Route, Adapter, Space, Offset + Done, Part, Data + Done);
    Inc(Done, Part);
  end;
end;

function ReadDword(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  out Value: LongWord): TUsb4Result;
begin
  Value := 0;
  Result := Access.Read(Access.Context, Route, Adapter, Space, Offset, 1, @Value);
end;

function WriteDword(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Value: LongWord): TUsb4Result;
begin
  Result := Access.Write(Access.Context, Route, Adapter, Space, Offset, 1, @Value);
end;

function ModifyDword(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Clear, SetBits: LongWord): TUsb4Result;
var
  Value: LongWord;
begin
  Result := ReadDword(Access, Route, Adapter, Space, Offset, Value);
  if Result <> Usb4Success then
    Exit;
  Value := (Value and not Clear) or SetBits;
  Result := WriteDword(Access, Route, Adapter, Space, Offset, Value);
end;

procedure DelayMilliseconds(constref Access: TUsb4Access; Milliseconds: LongWord);
begin
  if Assigned(Access.Delay) then
    Access.Delay(Access.Context, Milliseconds);
end;

function WaitForBits(constref Access: TUsb4Access; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word;
  Mask, Wanted: LongWord; TimeoutMs: LongWord; PollMs: LongWord): TUsb4Result;
var
  Start: QWord;
  Value: LongWord;
begin
  Start := Access.Clock(Access.Context);
  repeat
    Result := ReadDword(Access, Route, Adapter, Space, Offset, Value);
    if Result <> Usb4Success then
      Exit;
    if (Value and Mask) = Wanted then
      Exit(Usb4Success);
    DelayMilliseconds(Access, PollMs);
  until Access.Clock(Access.Context) - Start > TimeoutMs;
  Result := Usb4TimedOut;
end;

function Usb4ResultName(Value: TUsb4Result): PChar;
begin
  case Value of
    Usb4Success: Result := 'done';
    Usb4TimedOut: Result := 'no answer';
    Usb4RouterError: Result := 'the router refused';
    Usb4NotConnected: Result := 'not connected';
    Usb4TransportFailed: Result := 'the host interface failed';
    Usb4NotSupported: Result := 'not supported';
    Usb4Busy: Result := 'busy';
    Usb4NoResources: Result := 'no HopIDs or buffers left';
    Usb4BadData: Result := 'malformed data';
  else
    Result := 'unknown';
  end;
end;

end.
