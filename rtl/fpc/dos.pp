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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Dos for FreePascalOS: the Turbo Pascal compatible unit of every Free
  Pascal target. The declarations (rtl/inc/dosh.inc) and the portable
  part (rtl/inc/dos.inc: PackTime, UnpackTime, FSplit, DosExitCode, the
  routines that do nothing outside DOS) are Free Pascal's; this unit
  supplies the rest on the runtime's SysUtils, which has the system
  calls for each of them already:

    FindFirst, FindNext, FindClose   SysUtils' search; the attributes and
                                     the packed time are SysUtils' too
    GetFAttr, SetFAttr               FileGetAttr, FileSetAttr by the name
                                     the file variable was assigned
    GetFTime, SetFTime               FileGetDate, FileSetDate on the open
                                     file's handle
    DiskFree, DiskSize               drive 0 is the volume of the current
                                     directory, any other the system volume
    Exec                             a new process, waited for; its exit
                                     code is DosExitCode
    GetDate, GetTime, GetMsCount     the clock, in UTC like all runtime
                                     times (the kernel keeps no time zone)
    DosVersion                       the kernel's release, major in the low
                                     byte, minor in the high byte
    GetEnv, EnvCount, EnvStr         the process's environment

  SetDate and SetTime change nothing: the clock is the kernel's, set from
  the hardware and the network. DosError holds the DOS codes: 2 no such
  file, 3 no such path, 5 access denied, 6 bad handle, 8 out of memory,
  11 not a program, 18 no more files.
}
{$mode objfpc}
{$H-}
unit Dos;

interface

const
  FileNameLen = 255;

type
  SearchRec = record
    { The SysUtils search behind this one; nil when none is open. }
    SearchState: Pointer;
    Attr: Byte;
    { Packed date and time (PackTime) of the last change. }
    Time: LongInt;
    Size: Int64;
    Name: String[FileNameLen];
  end;

{$define HAS_FILENAMELEN}
{$i dosh.inc}

implementation

uses
  SysUtils;

{$define HAS_GETMSCOUNT}
{$define HAS_FEXPAND}

{$i dos.inc}

{$i Abi.SystemCalls.inc}

const
  DosNoError = 0;
  DosFileNotFound = 2;
  DosPathNotFound = 3;
  DosAccessDenied = 5;
  DosInvalidHandle = 6;
  DosOutOfMemory = 8;
  DosInvalidFormat = 11;
  DosNoMoreFiles = 18;

{ The DOS code for an Abi error code (GetLastOSError). }
function DosErrorOf(OSError: LongInt): Integer;
begin
  case OSError of
    ErrorNone: Result := DosNoError;
    ErrorNotFound: Result := DosFileNotFound;
    ErrorNotDirectory, ErrorNameTooLong: Result := DosPathNotFound;
    ErrorAccessDenied, ErrorNotPermitted, ErrorReadOnly, ErrorIsDirectory, ErrorBusy, ErrorExists:
      Result := DosAccessDenied;
    ErrorBadHandle: Result := DosInvalidHandle;
    ErrorOutOfMemory: Result := DosOutOfMemory;
    ErrorBadExecutable: Result := DosInvalidFormat;
  else
    Result := DosAccessDenied;
  end;
end;

procedure SetDosErrorFromSystem;
begin
  DosError := DosErrorOf(GetLastOSError);
end;

{ --- Info, date and time ------------------------------------------------------ }

{ Reads the number at Text[Index], moving past it. }
function ReadNumber(const Text: AnsiString; var Index: Integer): Word;
begin
  Result := 0;
  while (Index <= Length(Text)) and (Text[Index] in ['0'..'9']) do
  begin
    Result := Result * 10 + Word(Ord(Text[Index]) - Ord('0'));
    Inc(Index);
  end;
end;

function DosVersion: Word;
var
  Information: TAbiSystemInformation;
  Release: AnsiString;
  Index: Integer;
  Major, Minor: Word;
begin
  Result := 0;
  FillChar(Information, SizeOf(Information), 0);
  if SystemCall(CallGetSystemInformation, QWord(@Information), 0, 0, 0, 0, 0) < 0 then
    Exit;
  Release := StrPas(PChar(@Information.Release[0]));
  Index := 1;
  Major := ReadNumber(Release, Index);
  Minor := 0;
  if (Index <= Length(Release)) and (Release[Index] = '.') then
  begin
    Inc(Index);
    Minor := ReadNumber(Release, Index);
  end;
  Result := Lo(Major) or (Word(Lo(Minor)) shl 8);
end;

procedure GetDate(var Year, Month, MDay, WDay: Word);
var
  Today: TDateTime;
begin
  Today := Date;
  DecodeDate(Today, Year, Month, MDay);
  { DayOfWeek counts from Sunday = 1; DOS from Sunday = 0. }
  WDay := DayOfWeek(Today) - 1;
end;

procedure GetTime(var Hour, Minute, Second, Sec100: Word);
var
  Milliseconds: Word;
begin
  DecodeTime(Time, Hour, Minute, Second, Milliseconds);
  Sec100 := Milliseconds div 10;
end;

procedure SetDate(Year, Month, Day: Word);
begin
end;

procedure SetTime(Hour, Minute, Second, Sec100: Word);
begin
end;

function GetMsCount: Int64;
begin
  Result := Int64(GetTickCount64);
end;

{ --- Exec ----------------------------------------------------------------------- }

procedure Exec(const Path: PathStr; const ComLine: ComStr);
begin
  LastDosExitCode := 0;
  DosError := DosNoError;
  if Path = '' then
  begin
    DosError := DosFileNotFound;
    Exit;
  end;
  try
    LastDosExitCode := ExecuteProcess(AnsiString(Path), AnsiString(ComLine));
  except
    on Error: EOSError do
      DosError := DosErrorOf(Error.ErrorCode);
    on EOutOfMemory do
      DosError := DosOutOfMemory;
  end;
end;

{ --- Disks ---------------------------------------------------------------------- }

function DiskFree(Drive: Byte): Int64;
begin
  Result := SysUtils.DiskFree(Drive);
end;

function DiskSize(Drive: Byte): Int64;
begin
  Result := SysUtils.DiskSize(Drive);
end;

{ --- Searching ------------------------------------------------------------------ }

type
  PSysUtilsSearch = ^TSearchRec;

{ Copies what the SysUtils search found into F. }
procedure TakeFound(var F: SearchRec);
var
  Found: PSysUtilsSearch;
begin
  Found := PSysUtilsSearch(F.SearchState);
  F.Attr := Byte(Found^.Attr);
  { TimeStamp rather than the packed Time, which FPC 3.2.4 deprecates. }
  F.Time := DateTimeToFileDate(Found^.TimeStamp);
  F.Size := Found^.Size;
  F.Name := Found^.Name;
end;

procedure FindClose(var F: SearchRec);
var
  Found: PSysUtilsSearch;
begin
  Found := PSysUtilsSearch(F.SearchState);
  if Found = nil then
    Exit;
  SysUtils.FindClose(Found^);
  Dispose(Found);
  F.SearchState := nil;
end;

{ Ends the search after its last name, as DOS programs rarely call
  FindClose. }
procedure EndSearch(var F: SearchRec; Error: Integer);
begin
  FindClose(F);
  DosError := Error;
end;

procedure FindFirst(const Path: PathStr; Attr: Word; var F: SearchRec);
var
  Found: PSysUtilsSearch;
begin
  F.SearchState := nil;
  F.Name := '';
  New(Found);
  F.SearchState := Found;
  { A volume label search finds nothing: there are none. }
  if (Attr and VolumeID) <> 0 then
    Attr := Attr and not VolumeID;
  if SysUtils.FindFirst(AnsiString(Path), Attr, Found^) = 0 then
  begin
    TakeFound(F);
    DosError := DosNoError;
  end
  else if (ExtractFilePath(AnsiString(Path)) <> '') and not DirectoryExists(ExtractFilePath(AnsiString(Path))) then
    EndSearch(F, DosPathNotFound)
  else
    EndSearch(F, DosNoMoreFiles);
end;

procedure FindNext(var F: SearchRec);
begin
  if F.SearchState = nil then
  begin
    DosError := DosNoMoreFiles;
    Exit;
  end;
  if SysUtils.FindNext(PSysUtilsSearch(F.SearchState)^) = 0 then
  begin
    TakeFound(F);
    DosError := DosNoError;
  end
  else
    EndSearch(F, DosNoMoreFiles);
end;

{ --- Files ---------------------------------------------------------------------- }

{ The name a file or text variable was assigned (FileRec and TextRec
  keep it at the same place, in single or two byte characters). }
function NameOfFile(var F): RawByteString;
begin
{$if SizeOf(TFileTextRecChar) = 1}
  Result := StrPas(PAnsiChar(@FileRec(F).Name[0]));
{$else}
  Result := ToSingleByteFileSystemEncodedFileName(UnicodeString(PUnicodeChar(@FileRec(F).Name[0])));
{$endif}
end;

{ The open handle of a file or text variable, or -1 if it is closed. }
function HandleOfFile(var F): THandle;
begin
  if (FileRec(F).Mode = fmInput) or (FileRec(F).Mode = fmOutput) or (FileRec(F).Mode = fmInOut) then
    Result := FileRec(F).Handle
  else
    Result := THandle(-1);
end;

procedure GetFAttr(var F; var Attr: Word);
var
  Attributes: LongInt;
begin
  Attr := 0;
  Attributes := FileGetAttr(NameOfFile(F));
  if Attributes < 0 then
    SetDosErrorFromSystem
  else
  begin
    Attr := Word(Attributes and AnyFile);
    DosError := DosNoError;
  end;
end;

procedure SetFAttr(var F; Attr: Word);
begin
  if FileSetAttr(NameOfFile(F), Attr) <> 0 then
    SetDosErrorFromSystem
  else
    DosError := DosNoError;
end;

procedure GetFTime(var F; var Time: LongInt);
var
  Handle: THandle;
  Age: LongInt;
begin
  Time := 0;
  Handle := HandleOfFile(F);
  if Handle = THandle(-1) then
    Age := FileAge(NameOfFile(F))
  else
    Age := FileGetDate(Handle);
  if Age = -1 then
    SetDosErrorFromSystem
  else
  begin
    Time := Age;
    DosError := DosNoError;
  end;
end;

procedure SetFTime(var F; Time: LongInt);
var
  Handle: THandle;
  Outcome: LongInt;
begin
  Handle := HandleOfFile(F);
  if Handle = THandle(-1) then
    Outcome := FileSetDate(NameOfFile(F), Time)
  else
    Outcome := FileSetDate(Handle, Time);
  if Outcome <> 0 then
    SetDosErrorFromSystem
  else
    DosError := DosNoError;
end;

function FExpand(const Path: PathStr): PathStr;
begin
  Result := ExpandFileName(AnsiString(Path));
end;

{ Path itself if it names a file, else the first directory of DirList
  (separated by ';' or ':') holding it; '' if none does. }
function FSearch(Path: PathStr; DirList: String): PathStr;
var
  Start, Finish: Integer;
  Directory, Candidate: AnsiString;
begin
  Result := '';
  if Path = '' then
    Exit;
  if FileExists(AnsiString(Path)) and not DirectoryExists(AnsiString(Path)) then
    Exit(Path);
  { A name with a directory part is not looked for elsewhere. }
  if Pos('/', Path) > 0 then
    Exit;
  Start := 1;
  while Start <= Length(DirList) do
  begin
    Finish := Start;
    while (Finish <= Length(DirList)) and not (DirList[Finish] in [';', ':']) do
      Inc(Finish);
    Directory := Copy(DirList, Start, Finish - Start);
    if Directory <> '' then
    begin
      Candidate := IncludeTrailingPathDelimiter(Directory) + Path;
      if FileExists(Candidate) and not DirectoryExists(Candidate) then
        Exit(Candidate);
    end;
    Start := Finish + 1;
  end;
end;

{ --- Environment ---------------------------------------------------------------- }

function EnvCount: LongInt;
begin
  Result := GetEnvironmentVariableCount;
end;

function EnvStr(Index: LongInt): String;
begin
  Result := GetEnvironmentString(Index);
end;

function GetEnv(EnvVar: String): String;
begin
  Result := GetEnvironmentVariable(AnsiString(EnvVar));
end;

end.
