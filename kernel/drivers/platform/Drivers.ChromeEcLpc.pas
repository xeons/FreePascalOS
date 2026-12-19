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
  The ChromeOS embedded controller over LPC I/O ports, as a Nuvoton NPCX
  controller (the Framework Laptop 16's, and the AMD Framework Laptop
  13's) offers it: the behaviour of Linux's cros_ec_lpc.c without its
  Microchip MEC variant (the Intel Framework laptops' controllers, which
  reach the same ranges through an EMI window and share them with the
  firmware's AML under a mutex: not driven here).

  A host command (SendEcCommand):
  1. the request (Drivers.ChromeEcCommands.BuildHostRequest) is written
     byte by byte at EcPortHostPacket (800h);
  2. EcCommandProtocol3 (DAh) is written to the command port (204h);
  3. the status (204h) is read until neither "from host" nor
     "processing" is set: 200-300 us first, then every millisecond, for
     a second at most (as Linux's ec_response_timed_out);
  4. the result byte is read at the data port (200h), then the response
     header and its data from 800h, all of it summing to zero.
  The memory map is only read (ReadEcMemoryMap), byte by byte.

  The ports are reached through routines in TEcPorts, so the host test
  (tools/LaptopPlatformTest) plays a controller; the kernel's are
  Hal.PortIo's (Drivers.FrameworkEc). Callers keep commands one at a
  time (a mutex) and call from a thread (it sleeps).
}
unit Drivers.ChromeEcLpc;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.ChromeEcCommands;

const
  { SendEcCommand's own failures (else the controller's result code). }
  EcTransferTimedOut = -1;
  EcTransferBadResponse = -2;
  EcTransferTooLong = -3;
  EcWaitMilliseconds = 1000;

type
  TEcReadPort = function(Port: Word): Byte;
  TEcWritePort = procedure(Port: Word; Value: Byte);
  TEcSleep = procedure(Milliseconds: LongWord);
  TEcStall = procedure(Microseconds: LongWord);
  TEcNow = function: QWord;

  TEcPorts = record
    ReadPort: TEcReadPort;
    WritePort: TEcWritePort;
    Sleep: TEcSleep;
    Stall: TEcStall;
    { Milliseconds, counting up. }
    Now: TEcNow;
    MemoryMapBase: Word;
  end;

{ The memory map's Count bytes from Offset into Buffer. }
procedure ReadEcMemoryMap(const Ports: TEcPorts; Offset, Count: LongWord; Buffer: PByte);
procedure ReadWholeEcMemoryMap(const Ports: TEcPorts; out Map: TEcMemoryMap);
{ Sends Command and reads its answer into Response (Capacity bytes);
  returns the controller's result code (EcResultSuccess: 0) or an
  EcTransfer* failure; ResponseLength: the data's length. }
function SendEcCommand(const Ports: TEcPorts; Command: Word; Version: Byte; Parameters: PByte;
  ParameterLength: LongWord; Response: PByte; Capacity: LongWord; out ResponseLength: LongWord): LongInt;

implementation

procedure ReadEcMemoryMap(const Ports: TEcPorts; Offset, Count: LongWord; Buffer: PByte);
var
  Index: LongWord;
begin
  if Count = 0 then
    Exit;
  for Index := 0 to Count - 1 do
    if Offset + Index < EcMemoryMapSize then
      Buffer[Index] := Ports.ReadPort(Word(Ports.MemoryMapBase + Offset + Index))
    else
      Buffer[Index] := 0;
end;

procedure ReadWholeEcMemoryMap(const Ports: TEcPorts; out Map: TEcMemoryMap);
begin
  ReadEcMemoryMap(Ports, 0, EcMemoryMapSize, @Map[0]);
end;

{ True once the controller has taken the command and answered. }
function WaitUntilAnswered(const Ports: TEcPorts): Boolean;
var
  Deadline: QWord;
begin
  Ports.Stall(250);
  Deadline := Ports.Now() + EcWaitMilliseconds;
  repeat
    if (Ports.ReadPort(EcPortHostCommand) and EcStatusBusyMask) = 0 then
      Exit(True);
    Ports.Sleep(1);
  until Ports.Now() > Deadline;
  { One last look: the sleep may have overslept the deadline. }
  Result := (Ports.ReadPort(EcPortHostCommand) and EcStatusBusyMask) = 0;
end;

function SendEcCommand(const Ports: TEcPorts; Command: Word; Version: Byte; Parameters: PByte;
  ParameterLength: LongWord; Response: PByte; Capacity: LongWord; out ResponseLength: LongWord): LongInt;
var
  Packet: array[0..EcHostPacketSize - 1] of Byte;
  Length: LongWord;
  Index: LongWord;
  Header: TEcResponseHeader;
  Code: Byte;
begin
  ResponseLength := 0;
  Length := BuildHostRequest(Command, Version, Parameters, ParameterLength, @Packet[0]);
  if Length = 0 then
    Exit(EcTransferTooLong);
  for Index := 0 to Length - 1 do
    Ports.WritePort(Word(EcPortHostPacket + Index), Packet[Index]);
  Ports.WritePort(EcPortHostCommand, EcCommandProtocol3);
  if not WaitUntilAnswered(Ports) then
    Exit(EcTransferTimedOut);
  Code := Ports.ReadPort(EcPortHostData);
  for Index := 0 to EcHostHeaderSize - 1 do
    Packet[Index] := Ports.ReadPort(Word(EcPortHostPacket + Index));
  ReadResponseHeader(@Packet[0], Header);
  if (Header.Version <> EcHostResponseVersion) or (Header.DataLength > Capacity) or
     (Header.DataLength > EcHostPacketSize - EcHostHeaderSize) then
  begin
    if Code <> EcResultSuccess then
      Exit(Code);
    Exit(EcTransferBadResponse);
  end;
  if Header.DataLength > 0 then
    for Index := 0 to Header.DataLength - 1 do
      Packet[EcHostHeaderSize + Index] := Ports.ReadPort(Word(EcPortHostPacket + EcHostHeaderSize + Index));
  if CheckHostResponse(@Packet[0], Capacity) <> EcResponseValid then
    Exit(EcTransferBadResponse);
  if Header.Result <> EcResultSuccess then
    Exit(Header.Result);
  if Code <> EcResultSuccess then
    Exit(Code);
  if Header.DataLength > 0 then
    for Index := 0 to LongWord(Header.DataLength) - 1 do
      Response[Index] := Packet[EcHostHeaderSize + Index];
  ResponseLength := Header.DataLength;
  Result := EcResultSuccess;
end;

end.
