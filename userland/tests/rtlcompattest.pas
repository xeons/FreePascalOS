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
  rtlcompattest - checks what the runtime library gives programs written
  for Free Pascal on other systems

  rtlcompattest

  * string comparisons are exact, as on Linux: spaces and punctuation
    count, case-sensitive ones compare bytes, case-insensitive ones the
    bytes after Unicode upper-casing, and string lists find only what
    they hold; AnsiUpperCase keeps the length;
  * dynlibs: LoadLibrary, GetProcAddress, FreeLibrary and
    GetLoadErrorStr on libdynpascal.so and on a library that is not
    there;
  * dos: FindFirst and FindNext, file attributes and times, FSplit,
    FExpand, FSearch, the environment, the date, disk sizes and Exec
    with DosExitCode;
  * masks: MatchesMask, sets, mask lists and the Windows variant.

  Prints one line per check and "rtlcompattest: N passed, M failed";
  exits with 1 if a check failed.
}
program rtlcompattest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  dynlibs,
  Dos,
  Masks;

type
  TNumberFunction = function: LongInt;

var
  Passed: Integer = 0;
  Failed: Integer = 0;
  WorkDirectory: string;

procedure Check(Condition: Boolean; const Description: string);
begin
  if Condition then
  begin
    Inc(Passed);
    WriteLn('pass: ', Description);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Description);
  end;
end;

procedure WriteTextFile(const Path, Text: string);
var
  Output: TextFile;
begin
  AssignFile(Output, Path);
  Rewrite(Output);
  Write(Output, Text);
  CloseFile(Output);
end;

{ --- Comparisons ------------------------------------------------------------ }

procedure TestComparisons;
var
  List: TStringList;
begin
  Check(AnsiCompareText('X-Foo', 'XFoo') <> 0, 'AnsiCompareText(''X-Foo'', ''XFoo'') <> 0');
  Check(AnsiCompareStr('a b', 'ab') <> 0, 'AnsiCompareStr(''a b'', ''ab'') <> 0');
  Check(not AnsiSameText('.', ' '), 'AnsiSameText(''.'', '' '') is false');
  Check(AnsiCompareText('GET /x HTTP/1.1', 'GET /x HTTP/11') <> 0, 'AnsiCompareText keeps the dot of HTTP/1.1');
  Check(AnsiCompareText('abc', 'ABC') = 0, 'AnsiCompareText(''abc'', ''ABC'') = 0');
  Check(AnsiCompareText('été', 'ÉTÉ') = 0, 'AnsiCompareText folds é and É');
  Check(AnsiCompareText('straße', 'STRASSE') > 0, 'AnsiCompareText(''straße'', ''STRASSE'') > 0 (ß stays ß)');
  Check(AnsiCompareStr('B', 'a') < 0, 'AnsiCompareStr: ''B'' before ''a''');
  Check(AnsiCompareText('a', 'B') < 0, 'AnsiCompareText: ''a'' before ''B''');
  Check(AnsiCompareStr('z', 'é') < 0, 'AnsiCompareStr: code point order');
  Check(UnicodeCompareText(UTF8Decode('ÄB'), UTF8Decode('äb')) = 0, 'UnicodeCompareText folds Ä');
  Check(UnicodeCompareStr('a b', 'ab') <> 0, 'UnicodeCompareStr keeps spaces');
  Check(AnsiUpperCase('abc') = 'ABC', 'AnsiUpperCase keeps the length');
  Check(AnsiUpperCase('grüße') = 'GRÜßE', 'AnsiUpperCase maps ü');
  List := TStringList.Create;
  try
    List.Add('mydb');
    Check(List.IndexOf('my-db') = -1, 'unsorted TStringList.IndexOf(''my-db'') does not find ''mydb''');
    List.Sorted := True;
    List.Add('other');
    Check(List.IndexOf('my-db') = -1, 'sorted TStringList.IndexOf(''my-db'') does not find ''mydb''');
    Check(List.IndexOf('MYDB') = 0, 'TStringList.IndexOf ignores case');
  finally
    List.Free;
  end;
end;

{ --- dynlibs ------------------------------------------------------------------ }

procedure TestDynLibs;
var
  Handle: TLibHandle;
  Initializations: TNumberFunction;
begin
  Check(SharedSuffix = 'so', 'SharedSuffix is so');
  Handle := LoadLibrary('libdynpascal.' + SharedSuffix);
  Check(Handle <> NilHandle, 'dynlibs.LoadLibrary(''libdynpascal.so'')');
  if Handle = NilHandle then
    Exit;
  Check(GetLoadErrorStr = '', 'GetLoadErrorStr is empty after a library loaded');
  Initializations := TNumberFunction(GetProcAddress(Handle, 'dynpascal_initializations'));
  Check(Assigned(Initializations) and (Initializations() = 1), 'GetProcAddress, and the library initialized once');
  Check(GetProcedureAddress(Handle, 'no_such_symbol') = nil, 'GetProcedureAddress of a missing symbol is nil');
  Check(SafeLoadLibrary('libdynpascal.so') = Handle, 'SafeLoadLibrary gives the loaded library');
  Check(FreeLibrary(Handle) and UnloadLibrary(Handle), 'FreeLibrary and UnloadLibrary');
  Check(LoadLibrary('libnosuchlibrary.so') = NilHandle, 'LoadLibrary of a missing library is NilHandle');
  Check(Pos('libnosuchlibrary.so: ', GetLoadErrorStr) = 1, 'GetLoadErrorStr names it (' + GetLoadErrorStr + ')');
end;

{ --- dos ------------------------------------------------------------------------ }

procedure TestDosFiles;
var
  Search: SearchRec;
  Found: TStringList;
  F: File;
  Attributes: Word;
  Time, NewTime: LongInt;
  Stamp: DateTime;
  Directory: DirStr;
  Name: NameStr;
  Extension: ExtStr;
begin
  WriteTextFile(WorkDirectory + '/one.txt', 'one');
  WriteTextFile(WorkDirectory + '/two.txt', 'two!');
  WriteTextFile(WorkDirectory + '/three.dat', 'x');
  CreateDir(WorkDirectory + '/sub');

  Found := TStringList.Create;
  try
    Found.Sorted := True;
    Dos.FindFirst(WorkDirectory + '/*.txt', AnyFile, Search);
    while DosError = 0 do
    begin
      Found.Add(Search.Name + '=' + IntToStr(Search.Size));
      Dos.FindNext(Search);
    end;
    Check(DosError = 18, 'FindNext ends with DosError 18');
    Dos.FindClose(Search);
    Check(Found.CommaText = 'one.txt=3,two.txt=4', 'FindFirst and FindNext with a wildcard (' + Found.CommaText + ')');
  finally
    Found.Free;
  end;
  Dos.FindFirst(WorkDirectory + '/sub', Dos.Directory, Search);
  Check((DosError = 0) and ((Search.Attr and Dos.Directory) <> 0), 'FindFirst of a directory with the Directory attribute');
  Dos.FindClose(Search);
  Dos.FindFirst(WorkDirectory + '/*.none', AnyFile, Search);
  Check(DosError = 18, 'FindFirst with no match: DosError 18');
  Dos.FindFirst(WorkDirectory + '/missing/*', AnyFile, Search);
  Check(DosError = 3, 'FindFirst in a missing directory: DosError 3');

  Assign(F, WorkDirectory + '/one.txt');
  GetFAttr(F, Attributes);
  Check((DosError = 0) and ((Attributes and Archive) <> 0) and ((Attributes and ReadOnly) = 0), 'GetFAttr of a file');
  SetFAttr(F, ReadOnly);
  GetFAttr(F, Attributes);
  Check((Attributes and ReadOnly) <> 0, 'SetFAttr makes it read-only');
  SetFAttr(F, Archive);
  GetFAttr(F, Attributes);
  Check((Attributes and ReadOnly) = 0, 'SetFAttr makes it writable again');

  Stamp.Year := 2020;
  Stamp.Month := 2;
  Stamp.Day := 29;
  Stamp.Hour := 13;
  Stamp.Min := 14;
  Stamp.Sec := 16;
  PackTime(Stamp, NewTime);
  SetFTime(F, NewTime);
  GetFTime(F, Time);
  Check((DosError = 0) and (Time = NewTime), 'SetFTime and GetFTime of a closed file');
  Reset(F, 1);
  GetFTime(F, Time);
  Check(Time = NewTime, 'GetFTime of an open file');
  Close(F);
  Assign(F, WorkDirectory + '/missing.txt');
  GetFAttr(F, Attributes);
  Check(DosError = 2, 'GetFAttr of a missing file: DosError 2');

  FSplit('/a/b/c.tar.gz', Directory, Name, Extension);
  Check((Directory = '/a/b/') and (Name = 'c.tar') and (Extension = '.gz'), 'FSplit');
  Check(FExpand('/a/./b/../c') = '/a/c', 'FExpand of an absolute path');
  Check(FExpand('x') = IncludeTrailingPathDelimiter(GetCurrentDir) + 'x', 'FExpand of a relative name');
  Check(FSearch('sh', '/nowhere;/bin') = '/bin/sh', 'FSearch along a list');
  Check(FSearch('nosuchprogram', '/bin') = '', 'FSearch of a missing name');

  DeleteFile(WorkDirectory + '/one.txt');
  DeleteFile(WorkDirectory + '/two.txt');
  DeleteFile(WorkDirectory + '/three.dat');
  RemoveDir(WorkDirectory + '/sub');
end;

procedure TestDosSystem;
var
  Year, Month, Day, WeekDay: Word;
  Hour, Minute, Second, Hundredths: Word;
begin
  Check(GetEnv('HOME') = GetEnvironmentVariable('HOME'), 'GetEnv');
  Check((EnvCount > 0) and (Pos('=', EnvStr(1)) > 1), 'EnvCount and EnvStr');
  GetDate(Year, Month, Day, WeekDay);
  Check((Year >= 2024) and (Month in [1..12]) and (WeekDay <= 6), 'GetDate');
  GetTime(Hour, Minute, Second, Hundredths);
  Check((Hour < 24) and (Minute < 60) and (Hundredths < 100), 'GetTime');
  Check(DosVersion <> $FFFF, 'DosVersion answers');
  Check(DiskSize(0) > 0, 'DiskSize of the current volume');
  Check(DiskFree(0) <= DiskSize(0), 'DiskFree is at most DiskSize');
  Exec('/bin/sh', '-c "exit 3"');
  Check((DosError = 0) and (DosExitCode = 3), 'Exec and DosExitCode');
  Exec('/bin/nosuchprogram', '');
  Check(DosError <> 0, 'Exec of a missing program sets DosError');
end;

{ --- masks ---------------------------------------------------------------------- }

procedure TestMasks;
begin
  Check(MatchesMask('readme.TXT', '*.txt'), 'MatchesMask ignores case');
  Check(not MatchesMask('readme.TXT', '*.txt', True), 'MatchesMask, case-sensitive');
  Check(MatchesMask('é.c', '?.c'), '? takes one UTF-8 character');
  Check(MatchesMask('k1', '[a-z][0-9]') and not MatchesMask('b', '[!a-c]'), 'sets and negated sets');
  Check(MatchesMaskList('a.pas', '*.txt;*.pas'), 'MatchesMaskList');
  Check(MatchesWindowsMask('readme', '*.*') and not MatchesMask('readme', '*.*'), 'MatchesWindowsMask');
end;

begin
  WorkDirectory := GetTempDir(False);
  if WorkDirectory = '' then
    WorkDirectory := '/tmp';
  WorkDirectory := ExcludeTrailingPathDelimiter(WorkDirectory) + '/rtlcompattest' + IntToStr(GetProcessID);
  ForceDirectories(WorkDirectory);
  TestComparisons;
  TestDynLibs;
  TestDosFiles;
  TestDosSystem;
  TestMasks;
  RemoveDir(WorkDirectory);
  WriteLn('rtlcompattest: ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then
    Halt(1);
end.
