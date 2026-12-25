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
  crashtest - a program that goes wrong on purpose

  crashtest [--after MILLISECONDS] [--oom] [--raw] [--console] [--title TITLE]

  Shows a window (unless --console) and, MILLISECONDS after it is up
  (1000 by default), goes wrong:

    (no option)  reads memory at address 0 in CrashTestReadNullPointer,
                 called through CrashTestNestedCall: the runtime's
                 unhandled exception (EAccessViolation) and its report
    --raw        the same with no exception dispatcher: the kernel ends
                 it for the fault and makes the record itself
    --oom        takes memory 4 MiB at a time, touching every page,
                 with the out-of-memory score adjustment 1000, until
                 the kernel ends it for memory

  What the crash dialog test (scripts/test-crash-dialog.py) starts.
  Prints "crashtest window N up", then "crashtest going wrong: HOW".
}
program CrashTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Memory,
  Sys.MemoryStatus,
  Sys.Processes,
  Sys.Streams,
  Windowing.Windows,
  Controls.Base,
  Controls.Window,
  Controls.Labels;

const
  CrashTimer = 1;
  Mebibyte = 1024 * 1024;
  StepMebibytes = 4;
  PageBytes = 4096;

type
  TCrashMode = (CrashNullPointer, CrashRaw, CrashOutOfMemory);

  TCrashWindow = class(TControlWindow)
  protected
    procedure TimerFired(TimerId: LongWord); override;
  end;

var
  Mode: TCrashMode = CrashNullPointer;
  AfterMilliseconds: LongWord = 1000;
  OnConsole: Boolean = False;
  WindowTitle: string = 'Crash Test';

procedure Say(const Text: string);
begin
  PrintStringLine(Text);
  FlushStream(StandardOutput);
end;

{ Its own frame in the back trace (the program is built without
  inlining across routines like these). }
function CrashTestReadNullPointer(Address: PLongInt): LongInt;
begin
  Result := Address^;
end;

function CrashTestNestedCall(Depth: LongInt): LongInt;
begin
  if Depth > 0 then
    Result := CrashTestNestedCall(Depth - 1) + 1
  else
    Result := CrashTestReadNullPointer(nil);
end;

procedure TakeMemoryWithoutEnd;
var
  Previous: LongInt;
  Block: PByte;
  Offset: QWord;
begin
  SetOomScoreAdjust(1000, Previous);
  while True do
  begin
    { The commit limit may refuse a block before memory runs short:
      the kernel is left to end this program. }
    try
      Block := PByte(AllocateMemory(StepMebibytes * Mebibyte));
    except
      on EOutOfMemory do
        Block := nil;
    end;
    if Block = nil then
    begin
      SleepMilliseconds(10);
      Continue;
    end;
    Offset := 0;
    while Offset < StepMebibytes * Mebibyte do
    begin
      Block[Offset] := 1;
      Inc(Offset, PageBytes);
    end;
  end;
end;

procedure GoWrong;
begin
  case Mode of
    CrashNullPointer:
      begin
        Say('crashtest going wrong: null pointer');
        Halt(CrashTestNestedCall(3));
      end;
    CrashRaw:
      begin
        Say('crashtest going wrong: null pointer without a dispatcher');
        SystemCall(CallSetExceptionDispatcher, 0, 0, 0, 0, 0, 0);
        Halt(CrashTestNestedCall(3));
      end;
    CrashOutOfMemory:
      begin
        Say('crashtest going wrong: out of memory');
        TakeMemoryWithoutEnd;
      end;
  end;
end;

procedure TCrashWindow.TimerFired(TimerId: LongWord);
begin
  if TimerId = CrashTimer then
  begin
    StopTimer(CrashTimer);
    GoWrong;
  end
  else
    inherited TimerFired(TimerId);
end;

procedure ReadArguments;
var
  Index: LongInt;
begin
  Index := 1;
  while Index <= ParamCount do
  begin
    if (ParamStr(Index) = '--after') and (Index < ParamCount) then
    begin
      Inc(Index);
      AfterMilliseconds := StrToIntDef(ParamStr(Index), 1000);
    end
    else if (ParamStr(Index) = '--title') and (Index < ParamCount) then
    begin
      Inc(Index);
      WindowTitle := ParamStr(Index);
    end
    else if ParamStr(Index) = '--oom' then
      Mode := CrashOutOfMemory
    else if ParamStr(Index) = '--raw' then
      Mode := CrashRaw
    else if ParamStr(Index) = '--console' then
      OnConsole := True;
    Inc(Index);
  end;
end;

var
  Window: TCrashWindow;
  Caption: TLabel;

begin
  ReadArguments;
  if OnConsole then
  begin
    Say('crashtest on the console');
    SleepMilliseconds(AfterMilliseconds);
    GoWrong;
    Exit;
  end;
  Window := TCrashWindow.Create(WindowTitle, 120, 120, 360, 120);
  Caption := TLabel.Create(Window.Root);
  Caption.Text := 'This program will stop working in a moment, on purpose.';
  Caption.SetBounds(16, 16, 320, 40);
  Caption.WordWrap := True;
  Window.Show;
  Say(Format('crashtest window %d up', [Window.Id]));
  Window.StartTimer(CrashTimer, AfterMilliseconds);
  RunMessageLoop;
end.
