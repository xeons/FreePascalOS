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
  pcidrivertest: the user-mode PCI drivers in a running system, for
  make user-mode-pci-qemu-test (driver.test=pci; rtl8139test's device,
  /dev/rtl8139test0..9):

    pcidrivertest loop N            N frames looped back through the
                                    card's DMA ("loop: K of N alike")
    pcidrivertest loop-repeat N M   M rounds of loop N 150 ms apart, each round
                                    waiting out a restart (the device
                                    failing with ErrorNoDevice or the
                                    like is tried again for up to 10 s):
                                    "loop-repeat: R of M rounds alike"
    pcidrivertest counters          frames looped and interrupts taken
    pcidrivertest exit              the driver's host exits
    pcidrivertest bad-dma           the card's DMA goes outside its
                                    domain
    pcidrivertest hang-irq          the driver stops acknowledging its
                                    interrupt

  Exit status 0 when it did what it was asked, 1 otherwise.
}
program pcidrivertest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel;

const
  Rtl8139TestLoopback = 1;
  Rtl8139TestCounters = 2;
  Rtl8139TestExit = 3;
  Rtl8139TestBadDma = 4;
  Rtl8139TestHangInterrupt = 5;

function OpenCard(out Path: string): Int64;
var
  Index: LongInt;
begin
  for Index := 0 to 9 do
  begin
    Path := '/dev/rtl8139test' + IntToStr(Index);
    Result := KernelOpen(PChar(Path), OpenRead or OpenWrite);
    if Result >= 0 then
      Exit;
  end;
  Path := '';
end;

{ The control's answer, or below 0 an error. }
function Control(Code: LongWord; Argument: Int64): Int64;
var
  Handle: Int64;
  Path: string;
begin
  Handle := OpenCard(Path);
  if Handle < 0 then
    Exit(Handle);
  Result := KernelControlHandle(Handle, Code, Argument);
  KernelClose(Handle);
end;

function Loop(Count: LongInt): Boolean;
var
  Alike: Int64;
begin
  Alike := Control(Rtl8139TestLoopback, Count);
  if Alike < 0 then
  begin
    WriteLn('pcidrivertest: loop failed with error ', -Alike);
    Exit(False);
  end;
  WriteLn('loop: ', Alike, ' of ', Count, ' alike');
  Result := Alike = Count;
end;

function LoopRepeat(Count, Rounds: LongInt): Boolean;
var
  Round: LongInt;
  Alike: Int64;
  Good: LongInt;
  Deadline: QWord;
begin
  Good := 0;
  for Round := 1 to Rounds do
  begin
    Deadline := GetTickCount64 + 10000;
    repeat
      Alike := Control(Rtl8139TestLoopback, Count);
      if Alike = Count then
        Break;
      Sleep(100);
    until GetTickCount64 > Deadline;
    if Alike = Count then
      Inc(Good)
    else
      WriteLn('pcidrivertest: round ', Round, ' answered ', Alike);
    { Rounds spread over time, so crash-every's restarts fall between
      and within them. }
    Sleep(150);
  end;
  WriteLn('loop-repeat: ', Good, ' of ', Rounds, ' rounds alike');
  Result := Good = Rounds;
end;

function Ask(Code: LongWord; const Name: string): Boolean;
var
  Answer: Int64;
begin
  Answer := Control(Code, 0);
  { The host exiting may fail the control itself. }
  WriteLn('pcidrivertest: ', Name, ' answered ', Answer);
  Result := True;
end;

var
  Command: string;
  Counters: Int64;
begin
  Command := ParamStr(1);
  if (Command = 'loop') and (ParamCount = 2) then
    Halt(Ord(not Loop(StrToIntDef(ParamStr(2), 1))))
  else if (Command = 'loop-repeat') and (ParamCount = 3) then
    Halt(Ord(not LoopRepeat(StrToIntDef(ParamStr(2), 1), StrToIntDef(ParamStr(3), 1))))
  else if Command = 'counters' then
  begin
    Counters := Control(Rtl8139TestCounters, 0);
    if Counters < 0 then
    begin
      WriteLn('pcidrivertest: counters failed with error ', -Counters);
      Halt(1);
    end;
    WriteLn('counters: looped ', Counters and $FFFFFFFF, ' interrupts ', Counters shr 32);
  end
  else if Command = 'exit' then
    Halt(Ord(not Ask(Rtl8139TestExit, 'exit')))
  else if Command = 'bad-dma' then
    Halt(Ord(not Ask(Rtl8139TestBadDma, 'bad-dma')))
  else if Command = 'hang-irq' then
    Halt(Ord(not Ask(Rtl8139TestHangInterrupt, 'hang-irq')))
  else
  begin
    WriteLn('usage: pcidrivertest loop N | loop-repeat N M | counters | exit | bad-dma | hang-irq');
    Halt(1);
  end;
end.
