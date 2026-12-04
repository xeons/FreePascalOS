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
  The kernel's log as records of the System channel, source "kernel".

  The kernel keeps its log in memory from its first line
  (CallReadHardwareData, HardwareDataKernelLogLine; Debug.LogRing): the
  first 1024 lines of the boot for good, the later ones in a ring. The
  service reads it from where it left off in this boot (the store's
  KernelSequence, so a service started again does not take lines
  twice), at start and then twice a second, so the boot's messages from
  before the service ran are there too. A line too long for one of the
  kernel's slots is joined again; lines programs wrote to the console
  (Origin) are left out, the programs log those themselves.

  Each line becomes a record: its time is the boot's start plus the
  line's uptime; "[tag] text" gives the field Subsystem; its colour
  codes go. A line naming a failure is a warning, an error or (a panic)
  critical. The kernel's report of a program it ended ("[process] NAME
  (ID): ... terminated", Processes.LoadedModules) is one error record,
  event 1, with the back trace's lines (the indented ones after it)
  in its message, and the fields Program and ProcessId.
}
unit LogService.KernelFeed;

{$mode objfpc}
{$H+}

interface

uses
  Sys.LogRecords;

type
  TKernelRecordHandler = procedure(var LogRecord: TLogRecord) of object;

{ Reads the kernel's lines after Sequence (updated), handing each
  record to Handler; how many lines were read. }
function ReadKernelLog(var Sequence: LongWord; BootStartNanoseconds: Int64;
  Handler: TKernelRecordHandler): LongInt;

const
  KernelEventMessage = 0;
  KernelEventProgramEnded = 1;
  KernelEventLinesLost = 2;
  KernelSource = 'kernel';

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.HardwareData;

const
  ReadLimit = 4096;

function StripColours(const Text: string): string;
var
  Index: LongInt;
begin
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    if (Text[Index] = #27) and (Index < Length(Text)) and (Text[Index + 1] = '[') then
    begin
      Inc(Index, 2);
      while (Index <= Length(Text)) and not (Text[Index] in ['@'..'~']) do
        Inc(Index);
      Inc(Index);
      Continue;
    end;
    if Text[Index] >= ' ' then
      Result := Result + Text[Index];
    Inc(Index);
  end;
end;

function ContainsWord(const LowerText, Word: string): Boolean;
begin
  Result := Pos(Word, LowerText) > 0;
end;

function SeverityOfLine(const Text: string): TLogSeverity;
var
  Lower: string;
begin
  Lower := LowerCase(Text);
  if ContainsWord(Lower, 'panic') then
    Result := SeverityCritical
  else if ContainsWord(Lower, 'terminated') or ContainsWord(Lower, ' error') or ContainsWord(Lower, 'failed') or
     ContainsWord(Lower, 'fault') then
    Result := SeverityError
  else if ContainsWord(Lower, 'warning') or ContainsWord(Lower, 'timed out') or ContainsWord(Lower, 'refused') or
     ContainsWord(Lower, 'not responding') then
    Result := SeverityWarning
  else
    Result := SeverityInfo;
end;

function NewKernelRecord(const Text: string; UptimeNanoseconds: QWord; BootStartNanoseconds: Int64): TLogRecord;
var
  Closing: LongInt;
begin
  Result := NewLogRecord(KernelSource, Text, SeverityOfLine(Text));
  Result.Channel := ChannelSystem;
  Result.Flags := LogRecordFlagKernel or LogRecordFlagAttested;
  Result.MonotonicNanoseconds := UptimeNanoseconds;
  Result.WallClockNanoseconds := BootStartNanoseconds + Int64(UptimeNanoseconds);
  Result.Executable := 'kernel';
  Result.UserName := 'root';
  if (Length(Text) > 2) and (Text[1] = '[') then
  begin
    Closing := Pos(']', Text);
    if (Closing > 2) and (Closing < 24) then
      AddLogField(Result, 'Subsystem', Copy(Text, 2, Closing - 2));
  end;
end;

{ "[process] NAME (ID): ... terminated" }
function IsProgramEndReport(const Text: string): Boolean;
begin
  Result := (Copy(Text, 1, 10) = '[process] ') and (Copy(Text, 11, 1) <> ' ') and (Pos('terminated', Text) > 0);
end;

function IsReportContinuation(const Text: string): Boolean;
begin
  Result := Copy(Text, 1, 12) = '[process]   ';
end;

procedure DescribeProgramEnd(var LogRecord: TLogRecord);
var
  Text: string;
  Open: LongInt;
  Close: LongInt;
begin
  LogRecord.EventId := KernelEventProgramEnded;
  LogRecord.Severity := SeverityError;
  Text := Copy(LogRecord.Message, 11, MaxInt);
  Open := Pos(' (', Text);
  Close := Pos('):', Text);
  if (Open > 0) and (Close > Open) then
  begin
    AddLogField(LogRecord, 'Program', Copy(Text, 1, Open - 1));
    AddLogField(LogRecord, 'ProcessId', Copy(Text, Open + 2, Close - Open - 2));
  end;
end;

function ReadKernelLog(var Sequence: LongWord; BootStartNanoseconds: Int64;
  Handler: TKernelRecordHandler): LongInt;
var
  Line: TAbiKernelLogLine;
  Wanted: LongWord;
  Text: string;
  Pending: TLogRecord;
  HasPending: Boolean;
  PendingIsReport: Boolean;
  Lost: TLogRecord;

  procedure FlushPending;
  begin
    if HasPending then
      Handler(Pending);
    HasPending := False;
    PendingIsReport := False;
  end;

begin
  Result := 0;
  HasPending := False;
  PendingIsReport := False;
  while Result < ReadLimit do
  begin
    Wanted := Sequence + 1;
    if ReadHardwareRecord(HardwareDataKernelLogLine, Wanted, Line, SizeOf(Line)) <> ErrorNone then
      Break;
    if Line.Sequence < Wanted then
      Break;
    if Line.Sequence > Wanted then
    begin
      { The ring went round before the service read these. }
      FlushPending;
      Lost := NewKernelRecord(Format('%d lines of the kernel log were lost before they were read',
        [Line.Sequence - Wanted]), Line.UptimeNanoseconds, BootStartNanoseconds);
      Lost.EventId := KernelEventLinesLost;
      Lost.Severity := SeverityWarning;
      Handler(Lost);
    end;
    Sequence := Line.Sequence;
    Inc(Result);
    if Line.Length > HardwareLogLineCapacity then
      Line.Length := HardwareLogLineCapacity;
    SetString(Text, PChar(@Line.Text[0]), Line.Length);
    Text := StripColours(Text);
    if Line.Origin = KernelLogOriginConsole then
    begin
      if Line.Continued = 0 then
        FlushPending;
      Continue;
    end;
    if (Line.Continued <> 0) and HasPending then
    begin
      Pending.Message := Pending.Message + Text;
      Continue;
    end;
    if PendingIsReport and IsReportContinuation(Text) then
    begin
      Pending.Message := Pending.Message + #10 + Trim(Copy(Text, 10, MaxInt));
      Continue;
    end;
    FlushPending;
    if Trim(Text) = '' then
      Continue;
    Pending := NewKernelRecord(Text, Line.UptimeNanoseconds, BootStartNanoseconds);
    HasPending := True;
    if IsProgramEndReport(Text) then
    begin
      DescribeProgramEnd(Pending);
      PendingIsReport := True;
    end;
  end;
  FlushPending;
end;

end.
