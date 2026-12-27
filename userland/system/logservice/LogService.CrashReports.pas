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
  Crash reports on the disk: the system log service reads every crash
  record (/dev/crashes, Sys.CrashReports) as it reads the kernel's log
  and keeps each in /var/crash as TIME-NAME-PID.crash (the record's
  text, owned by the program's user and readable by them alone; root
  reads all), the newest CrashFileLimit of them, so they can be looked
  at later (the Log Viewer's Problem reports). Each one is also a
  record of the System channel: an error, event LogEventProgramCrashed,
  with the fields Program, ProcessId, Kind and Report.

  The folder holds no other files of its own: what is not NAME.crash is
  left alone and not counted.
}
unit LogService.CrashReports;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Sys.CrashReports;

const
  DefaultCrashDirectory = '/var/crash';
  CrashFileLimit = 50;
  CrashFileExtension = '.crash';

type
  { What became of a record: its report and where it was kept ('' if
    it could not be). }
  TKeptCrashHandler = procedure(Report: TCrashReport; const Path: string) of object;

  TCrashKeeper = class
  private
    FFeed: Int64;
    FDirectory: string;
    function Keep(Report: TCrashReport): string;
    procedure Prune;
  public
    constructor Create(const Directory: string);
    destructor Destroy; override;
    { Takes every record made since the last time; how many. }
    function Take(Handler: TKeptCrashHandler): LongInt;
    property Directory: string read FDirectory;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files;

constructor TCrashKeeper.Create(const Directory: string);
begin
  inherited Create;
  FDirectory := ExcludeTrailingPathDelimiter(Directory);
  CreateDirectory(PChar(FDirectory));
  ChangeMode(PChar(FDirectory), &755);
  FFeed := OpenCrashFeed;
end;

destructor TCrashKeeper.Destroy;
begin
  if FFeed >= 0 then
    CloseFile(FFeed);
  inherited Destroy;
end;

function SafeName(const Name: string): string;
var
  Index: LongInt;
begin
  Result := Name;
  if Result = '' then
    Result := 'program';
  for Index := 1 to Length(Result) do
    if not (Result[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.']) then
      Result[Index] := '_';
end;

function TCrashKeeper.Keep(Report: TCrashReport): string;
var
  Stream: TFileStream;
  Path: string;
  Suffix: LongInt;
begin
  Result := '';
  Path := Format('%s/%.10d-%s-%d', [FDirectory, Report.Time, SafeName(Report.ProgramName), Report.ProcessId]);
  Suffix := 0;
  while FileExists(Path + CrashFileExtension) do
  begin
    Inc(Suffix);
    Path := Format('%s/%.10d-%s-%d-%d', [FDirectory, Report.Time, SafeName(Report.ProgramName), Report.ProcessId,
      Suffix]);
  end;
  Path := Path + CrashFileExtension;
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Report.Text <> '' then
        Stream.WriteBuffer(Report.Text[1], Length(Report.Text));
    finally
      Stream.Free;
    end;
  except
    Exit;
  end;
  ChangeMode(PChar(Path), &600);
  if Report.UserId >= 0 then
    ChangeOwner(PChar(Path), Report.UserId, -1, False);
  Result := Path;
end;

procedure TCrashKeeper.Prune;
var
  Names: TStringList;
  Found: TSearchRec;
begin
  Names := TStringList.Create;
  try
    if FindFirst(FDirectory + '/*' + CrashFileExtension, faAnyFile, Found) = 0 then
    begin
      repeat
        if (Found.Attr and faDirectory) = 0 then
          Names.Add(Found.Name);
      until FindNext(Found) <> 0;
      FindClose(Found);
    end;
    Names.Sort;
    { The names start with the time: the oldest go first. }
    while Names.Count > CrashFileLimit do
    begin
      DeleteFile(FDirectory + '/' + Names[0]);
      Names.Delete(0);
    end;
  finally
    Names.Free;
  end;
end;

function TCrashKeeper.Take(Handler: TKeptCrashHandler): LongInt;
var
  Text, Path: string;
  Report: TCrashReport;
begin
  Result := 0;
  if FFeed < 0 then
  begin
    FFeed := OpenCrashFeed;
    if FFeed < 0 then
      Exit;
  end;
  while ReadCrashRecord(FFeed, Text) do
  begin
    Report := TCrashReport.Create;
    try
      if not Report.Parse(Text) then
        Continue;
      Path := Keep(Report);
      Inc(Result);
      if Assigned(Handler) then
        Handler(Report, Path);
    finally
      Report.Free;
    end;
  end;
  if Result > 0 then
    Prune;
end;

end.
