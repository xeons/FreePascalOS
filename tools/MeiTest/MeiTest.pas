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
  Host test of the MEI driver's core (kernel/drivers/mei) against a
  played ME (MeiFirmware.inc): the HBM messages' encoding and decoding,
  the H_CSR / ME_CSR_HA state machine and the circular buffers, the
  link start with its version handshake, enumeration and properties,
  the MKHI version message, a dynamic client's connect, write, read and
  disconnect with flow control, a firmware reset, the stop, D0i3 and
  the failure paths (no ready, no answer, a corrupted header, too many
  resets, an unsupported version).
}
program MeiTest;

{$mode objfpc}

uses
  SysUtils,
  Classes,
  Math,
  Drivers.MeiTypes,
  Drivers.MeiHardware,
  Drivers.MeiHbm,
  Drivers.MeiClients,
  Drivers.MeiTransfers,
  Drivers.MeiInterrupt,
  Drivers.MeiInit,
  Drivers.MeiMkhi,
  Drivers.MeiRequests,
  Drivers.MeiFiles,
  Drivers.MeiPciIds;

{$I MeiFirmware.inc}

var
  Device: TMeiDevice;
  Failures, Checks: Integer;
  Now: QWord;
  Lines: TStringList;
  PendingWork: set of TMeiWork;
  TimerArmed: Integer;
  Client: TMeiHostClient;
  { Request blocks allocated and not yet released. }
  LiveBlocks: Integer;
  FailAllocations: Boolean;
  ChangedClients: Integer;

procedure Check(Condition: Boolean; const Name: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', Name);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const Name: string);
begin
  Check(Actual = Expected, Format('%s (got %d, expected %d)', [Name, Actual, Expected]));
end;

function Logged(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Lines.Count - 1 do
    if Pos(Text, Lines[Index]) > 0 then
      Exit(True);
  Result := False;
end;

procedure TestLock(Device: PMeiDevice);
begin
end;

{ An interrupt reaches the host: the quick handler, then the thread. }
function Deliver: Boolean;
begin
  Result := MeiQuickInterrupt(@Device);
  if Result then
    MeiThreadHandler(@Device);
end;

function TestWait(Device: PMeiDevice; Milliseconds: LongWord): Boolean;
begin
  Result := Deliver;
  if not Result then
    Inc(Now, Min(Milliseconds, 10));
end;

procedure TestWake(Device: PMeiDevice);
begin
end;

procedure TestWork(Device: PMeiDevice; Work: TMeiWork);
begin
  Include(PendingWork, Work);
end;

procedure TestTimer(Device: PMeiDevice);
begin
  Inc(TimerArmed);
end;

function TestClock(Device: PMeiDevice): QWord;
begin
  Result := Now;
end;

function TestAllocate(Device: PMeiDevice; Bytes: LongWord): Pointer;
begin
  if FailAllocations then
    Exit(nil);
  Result := AllocMem(Bytes);
  Inc(LiveBlocks);
end;

procedure TestRelease(Device: PMeiDevice; Memory: Pointer);
begin
  FreeMem(Memory);
  Dec(LiveBlocks);
end;

procedure TestClientChanged(Client: PMeiHostClient);
begin
  Inc(ChangedClients);
end;

procedure TestLog(Device: PMeiDevice; Text: PChar; Kind: TMeiLogKind; Number: Int64);
begin
  case Kind of
    MeiLogDecimal: Lines.Add(StrPas(Text) + IntToStr(Number));
    MeiLogHex: Lines.Add(StrPas(Text) + IntToHex(Number, 8));
  else
    Lines.Add(StrPas(Text));
  end;
end;

procedure Pump;
var
  Rounds: Integer;
begin
  Rounds := 0;
  while Deliver and (Rounds < 200) do
    Inc(Rounds);
end;

procedure RunWork;
begin
  while PendingWork <> [] do
  begin
    if MeiWorkReset in PendingWork then
    begin
      Exclude(PendingWork, MeiWorkReset);
      if MeiResetWork(@Device) then
        Include(PendingWork, MeiWorkReset);
      Pump;
    end
    else
    begin
      Exclude(PendingWork, MeiWorkRescan);
      MeiRescanBus(@Device, @Client);
    end;
  end;
end;

procedure NewDevice;
var
  Index: Integer;
begin
  ResetPlayedMe;
  FillChar(Device, SizeOf(Device), 0);
  Device.ReadRegister := @PlayedRead;
  Device.WriteRegister := @PlayedWrite;
  Device.ReadConfig := @PlayedConfig;
  Device.Lock := @TestLock;
  Device.Unlock := @TestLock;
  Device.WaitForChange := @TestWait;
  Device.Wake := @TestWake;
  Device.ScheduleWork := @TestWork;
  Device.ScheduleTimer := @TestTimer;
  Device.SynchronizeInterrupt := @TestLock;
  Device.CancelWork := @TestLock;
  Device.RemoveBusDevices := @TestLock;
  Device.Clock := @TestClock;
  Device.Log := @TestLog;
  Device.Allocate := @TestAllocate;
  Device.Release := @TestRelease;
  Device.ClientChanged := @TestClientChanged;
  FailAllocations := False;
  ChangedClients := 0;
  Device.StatusRegisterCount := 6;
  for Index := 0 to 5 do
    Device.StatusRegisters[Index] := MeiStatusRegisterOffset(Index);
  Device.FirmwareVersionSupported := True;
  MeiInitializeDevice(@Device);
  Lines.Clear;
  PendingWork := [];
  TimerArmed := 0;
  Now := 1000;
end;

function Started: LongInt;
begin
  Result := MeiStart(@Device);
  Pump;
end;

{$I MeiChecks.inc}
{$I MeiQueueChecks.inc}
{$I MeiFileChecks.inc}

begin
  Lines := TStringList.Create;
  Failures := 0;
  Checks := 0;
  CheckEncoding;
  CheckRegisters;
  CheckStartVersion20;
  CheckStartVersion22;
  CheckMkhi;
  CheckDynamicClient;
  CheckFirmwareReset;
  CheckStop;
  CheckD0i3;
  CheckFailures;
  CheckQueues;
  CheckFiles;
  Lines.Free;
  if Failures = 0 then
    WriteLn('MeiTest: all ', Checks, ' checks passed')
  else
  begin
    WriteLn('MeiTest: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
end.
