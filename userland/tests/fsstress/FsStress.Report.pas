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
  What fsstress tells: progress notes and failures, one line each,
  prefixed with the name of the volume under test, from any thread. The
  first failure is kept for the verdict line, which the test script
  reads:

    FSSTRESS PASS <name> <details>
    FSSTRESS FAIL <name>: <the first failure>

  A content mismatch names the file, the offset and the expected and
  actual bytes there (MismatchText).
}
unit FsStress.Report;

{$mode objfpc}{$H+}

interface

procedure SetReportName(const Name: string);
function ReportName: string;
procedure Note(const Text: string);
procedure ReportFailure(const Text: string);
function FailureCount: LongInt;
function FirstFailure: string;
{ Prints the verdict; True when nothing failed. }
function PrintVerdict(const Details: string): Boolean;

{ "path at offset N: expected 0a 0b ..., read 0a 0c ..." for up to 16
  bytes from the mismatch. }
function MismatchText(const Path: string; Offset: QWord; Expected, Actual: PByte; Count: QWord): string;
{ The error's name and number ("no space (28)"). }
function ErrorText(Code: LongInt): string;

implementation

uses
  SysUtils,
  Sys.Errors,
  Sys.Time;

var
  ReportLock: TRTLCriticalSection;
  CurrentName: string = 'fsstress';
  Failures: LongInt = 0;
  FirstFailureText: string = '';
  StartMilliseconds: QWord = 0;

procedure SetReportName(const Name: string);
begin
  CurrentName := Name;
end;

function ReportName: string;
begin
  Result := CurrentName;
end;

{ Seconds since the program started, to tenths. }
function ElapsedText: string;
var
  Elapsed: QWord;
begin
  Elapsed := UptimeMilliseconds - StartMilliseconds;
  Result := Format('%d.%ds', [Elapsed div 1000, (Elapsed mod 1000) div 100]);
end;

procedure Note(const Text: string);
begin
  EnterCriticalSection(ReportLock);
  try
    WriteLn('fsstress[', CurrentName, '] ', ElapsedText, ': ', Text);
    Flush(Output);
  finally
    LeaveCriticalSection(ReportLock);
  end;
end;

procedure ReportFailure(const Text: string);
begin
  EnterCriticalSection(ReportLock);
  try
    Inc(Failures);
    if Failures = 1 then
      FirstFailureText := Text;
    { Past a few, the rest only count: one bug tends to make many. }
    if Failures <= 20 then
      WriteLn('fsstress[', CurrentName, ']: FAIL: ', Text);
    Flush(Output);
  finally
    LeaveCriticalSection(ReportLock);
  end;
end;

function FailureCount: LongInt;
begin
  Result := InterlockedExchangeAdd(Failures, 0);
end;

function FirstFailure: string;
begin
  EnterCriticalSection(ReportLock);
  try
    Result := FirstFailureText;
  finally
    LeaveCriticalSection(ReportLock);
  end;
end;

function PrintVerdict(const Details: string): Boolean;
begin
  Result := FailureCount = 0;
  EnterCriticalSection(ReportLock);
  try
    if Result then
      WriteLn('FSSTRESS PASS ', CurrentName, ' ', Details)
    else
      WriteLn('FSSTRESS FAIL ', CurrentName, ': ', FirstFailureText, ' (', Failures, ' failures; ', Details, ')');
    Flush(Output);
  finally
    LeaveCriticalSection(ReportLock);
  end;
end;

function HexBytes(Bytes: PByte; Count: QWord): string;
var
  Index: QWord;
begin
  Result := '';
  Index := 0;
  while Index < Count do
  begin
    if Index > 0 then
      Result := Result + ' ';
    Result := Result + IntToHex(Bytes[Index], 2);
    Inc(Index);
  end;
end;

function MismatchText(const Path: string; Offset: QWord; Expected, Actual: PByte; Count: QWord): string;
begin
  if Count > 16 then
    Count := 16;
  Result := Format('%s at offset %d: expected %s, read %s',
    [Path, Offset, HexBytes(Expected, Count), HexBytes(Actual, Count)]);
end;

function ErrorText(Code: LongInt): string;
begin
  Result := string(ErrorMessage(Code)) + ' (' + IntToStr(Code) + ')';
end;

initialization
  InitCriticalSection(ReportLock);
  StartMilliseconds := UptimeMilliseconds;

end.
