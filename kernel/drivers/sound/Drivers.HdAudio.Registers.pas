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
  An HD Audio controller's registers (the HD Audio specification,
  section 3.3), and the immediate command interface that sends one verb
  to a codec at a time and waits for its response (polled; the
  controller's command lock serializes it).
}
unit Drivers.HdAudio.Registers;

{$mode objfpc}
{$pointermath on}

interface

const
  RegisterCapabilities = $00;
  RegisterGlobalControl = $08;
  RegisterStateChange = $0E;
  RegisterInterruptControl = $20;
  RegisterInterruptStatus = $24;

function Read8(Base: PByte; Offset: LongWord): Byte;
procedure Write8(Base: PByte; Offset: LongWord; Value: Byte);
function Read16(Base: PByte; Offset: LongWord): Word;
procedure Write16(Base: PByte; Offset: LongWord; Value: Word);
function Read32(Base: PByte; Offset: LongWord): LongWord;
procedure Write32(Base: PByte; Offset: LongWord; Value: LongWord);

{ Sends Command through the immediate command interface and returns
  the codec's response; False if the interface stayed busy or no answer
  came. }
function SendImmediateCommand(Registers: PByte; Command: LongWord; out Response: LongWord): Boolean;

implementation

uses
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock;

const
  RegisterCommandOut = $60;
  RegisterCommandIn = $64;
  RegisterCommandStatus = $68;
  CommandBusy = 1;
  CommandResultValid = 2;
  CommandTimeoutMilliseconds = 100;

function Read8(Base: PByte; Offset: LongWord): Byte;
begin
  Result := PByte(Base + Offset)^;
  FullMemoryBarrier;
end;

procedure Write8(Base: PByte; Offset: LongWord; Value: Byte);
begin
  FullMemoryBarrier;
  PByte(Base + Offset)^ := Value;
end;

function Read16(Base: PByte; Offset: LongWord): Word;
begin
  Result := PWord(Base + Offset)^;
  FullMemoryBarrier;
end;

procedure Write16(Base: PByte; Offset: LongWord; Value: Word);
begin
  FullMemoryBarrier;
  PWord(Base + Offset)^ := Value;
end;

function Read32(Base: PByte; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Base + Offset)^;
  FullMemoryBarrier;
end;

procedure Write32(Base: PByte; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Base + Offset)^ := Value;
end;

function WaitFor16(Base: PByte; Offset: LongWord; Mask, Expected: Word): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockTickCount + MillisecondsToTicks(CommandTimeoutMilliseconds);
  while (Read16(Base, Offset) and Mask) <> Expected do
  begin
    if ClockTickCount > Deadline then
      Exit(False);
    CpuRelax;
  end;
  Result := True;
end;

function SendImmediateCommand(Registers: PByte; Command: LongWord; out Response: LongWord): Boolean;
begin
  Response := 0;
  if not WaitFor16(Registers, RegisterCommandStatus, CommandBusy, 0) then
    Exit(False);
  Write16(Registers, RegisterCommandStatus, CommandResultValid);
  Write32(Registers, RegisterCommandOut, Command);
  Write16(Registers, RegisterCommandStatus, CommandBusy);
  Result := WaitFor16(Registers, RegisterCommandStatus, CommandBusy or CommandResultValid, CommandResultValid);
  if Result then
    Response := Read32(Registers, RegisterCommandIn);
end;

end.
