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
  usbdrivertest: the user-mode USB drivers in a running system, for
  make usb-user-mode-driver-test (driver.test=usb,usb-virtual):

    usbdrivertest read N         N reads of the usbtest driver's class
                                 device (/dev/usbtest0..9, QEMU's USB
                                 keyboard driven from user mode), each
                                 printed: "report 1: 00 00 04 ..."
    usbdrivertest wait-read      one read, its outcome printed ("read
                                 failed: error 19" when the keyboard is
                                 unplugged under it)
    usbdrivertest counters       the reports the driver counted
    usbdrivertest light PERCENT  sets the keyboard backlight (every
                                 light, the user-mode qmk-backlight's
                                 among them) and waits up to 15 s for
                                 the level read back from the lights to
                                 be PERCENT
    usbdrivertest audio SECONDS  starts usbisotest's audio period
                                 measurement (/dev/usbisotest0..9) for
                                 SECONDS and prints how busy the
                                 processors were meanwhile ("busy 1.2%
                                 of 4"); the driver logs the figures
    usbdrivertest busy SECONDS   how busy the processors are over
                                 SECONDS (a kernel driver's stream for
                                 comparison)

  Exit status 0 when it did what it was asked, 1 otherwise.
}
program usbdrivertest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Platform,
  Sys.SystemUsage;

const
  DriverControlUsbTestCounters = 1;
  DriverControlUsbTestAudioPeriods = 2;
  LightWaitMilliseconds = 15000;

function OpenUsbTest(out Path: string): Int64;
var
  Index: LongInt;
begin
  for Index := 0 to 9 do
  begin
    Path := '/dev/usbtest' + IntToStr(Index);
    Result := KernelOpen(PChar(Path), OpenRead or OpenWrite);
    if Result >= 0 then
      Exit;
  end;
  Path := '';
end;

function ReportText(const Buffer: array of Byte; Count: Int64): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to Count - 1 do
    Result := Result + ' ' + IntToHex(Buffer[Index], 2);
end;

function Read(Count: LongInt): Boolean;
var
  Handle: Int64;
  Path: string;
  Buffer: array[0..7] of Byte;
  Index: LongInt;
  Moved: Int64;
begin
  Handle := OpenUsbTest(Path);
  if Handle < 0 then
  begin
    WriteLn('usbdrivertest: no /dev/usbtestN (error ', -Handle, ')');
    Exit(False);
  end;
  WriteLn('usbdrivertest: reading ', Path);
  for Index := 1 to Count do
  begin
    Moved := KernelRead(Handle, @Buffer[0], SizeOf(Buffer));
    if Moved < 0 then
    begin
      WriteLn('read failed: error ', -Moved);
      KernelClose(Handle);
      Exit(False);
    end;
    WriteLn('report ', Index, ':', ReportText(Buffer, Moved));
  end;
  KernelClose(Handle);
  Result := True;
end;

function WaitRead: Boolean;
var
  Handle: Int64;
  Path: string;
  Buffer: array[0..7] of Byte;
  Moved: Int64;
begin
  Handle := OpenUsbTest(Path);
  if Handle < 0 then
  begin
    WriteLn('usbdrivertest: no /dev/usbtestN (error ', -Handle, ')');
    Exit(False);
  end;
  WriteLn('usbdrivertest: waiting on ', Path);
  Moved := KernelRead(Handle, @Buffer[0], SizeOf(Buffer));
  if Moved < 0 then
    WriteLn('read failed: error ', -Moved)
  else
    WriteLn('read done:', ReportText(Buffer, Moved));
  KernelClose(Handle);
  Result := True;
end;

function Counters: Boolean;
var
  Handle: Int64;
  Path: string;
  Value: Int64;
begin
  Handle := OpenUsbTest(Path);
  if Handle < 0 then
    Exit(False);
  Value := KernelControlHandle(Handle, DriverControlUsbTestCounters, 0);
  WriteLn('usbtest counted ', Value, ' reports');
  KernelClose(Handle);
  Result := Value >= 0;
end;

function Light(Percent: LongWord): Boolean;
var
  State: TAbiPlatformState;
  Status: LongInt;
  Waited: LongWord;
begin
  Status := SetPlatformControl(PlatformControlKeyboardBacklight, Percent);
  if Status <> ErrorNone then
  begin
    WriteLn('usbdrivertest: setting the keyboard backlight failed (error ', Status, ')');
    Exit(False);
  end;
  Waited := 0;
  repeat
    if (GetPlatformState(State) = ErrorNone) and ((State.Flags and PlatformHasKeyboardBacklight) <> 0) and
       (State.KeyboardBacklightPercent = Percent) then
    begin
      WriteLn(Format('keyboard backlight %d%% (%s, %d lights)', [State.KeyboardBacklightPercent,
        PChar(@State.KeyboardBacklightName[0]), State.KeyboardBacklightCount]));
      Exit(True);
    end;
    Sleep(250);
    Inc(Waited, 250);
  until Waited >= LightWaitMilliseconds;
  WriteLn(Format('usbdrivertest: the keyboard backlight reads %d%%, not %d%%', [State.KeyboardBacklightPercent,
    Percent]));
  Result := False;
end;

function Busy(Seconds: LongInt): Boolean;
var
  Before, After: TSystemUsage;
  Tenths: LongWord;
begin
  GetSystemUsage(Before);
  Sleep(Seconds * 1000);
  GetSystemUsage(After);
  Tenths := AllProcessorsBusyTenths(Before, After);
  WriteLn('usbdrivertest: busy ', Tenths div 10, '.', Tenths mod 10, '% of ', OnlineProcessors(After),
    ' over ', Seconds, ' s');
  Result := True;
end;

function Audio(Seconds: LongInt): Boolean;
var
  Index: LongInt;
  Handle: Int64;
  Outcome: Int64;
begin
  Handle := -ErrorNotFound;
  for Index := 0 to 9 do
  begin
    Handle := KernelOpen(PChar('/dev/usbisotest' + IntToStr(Index)), OpenRead or OpenWrite);
    if Handle >= 0 then
      Break;
  end;
  if Handle < 0 then
  begin
    WriteLn('usbdrivertest: no /dev/usbisotestN (error ', -Handle, ')');
    Exit(False);
  end;
  Outcome := KernelControlHandle(Handle, DriverControlUsbTestAudioPeriods, Seconds);
  KernelClose(Handle);
  if Outcome < 0 then
  begin
    WriteLn('usbdrivertest: the measurement did not start (error ', -Outcome, ')');
    Exit(False);
  end;
  WriteLn('usbdrivertest: audio periods for ', Seconds, ' s');
  Result := Busy(Seconds);
end;

var
  Done: Boolean;

begin
  if (ParamStr(1) = 'read') and (ParamCount = 2) then
    Done := Read(StrToIntDef(ParamStr(2), 1))
  else if ParamStr(1) = 'wait-read' then
    Done := WaitRead
  else if ParamStr(1) = 'counters' then
    Done := Counters
  else if (ParamStr(1) = 'light') and (ParamCount = 2) then
    Done := Light(StrToIntDef(ParamStr(2), 50))
  else if (ParamStr(1) = 'audio') and (ParamCount = 2) then
    Done := Audio(StrToIntDef(ParamStr(2), 10))
  else if (ParamStr(1) = 'busy') and (ParamCount = 2) then
    Done := Busy(StrToIntDef(ParamStr(2), 10))
  else
  begin
    WriteLn('usage: usbdrivertest read N | wait-read | counters | light PERCENT | audio SECONDS | busy SECONDS');
    Done := False;
  end;
  if not Done then
    Halt(1);
end.
