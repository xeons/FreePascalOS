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
  Where the report goes: a folder of its own on the boot volume (the EFI
  system partition the machine started from: FAT, readable on any other
  computer), FreePascalOS/reports/report-YYYYMMDD-HHMMSS. The boot
  volume is the FAT volume with FreePascalOS/kernel.elf, preferably on
  the same disk as the system volume (a USB stick holds both). Without
  one the report goes to /var/log/hwreport on the system volume.

  The boot logs of the boots before (/var/log/boot-N.log, Io.BootLogFile)
  are copied into the report's boot-logs folder too: after a boot that
  hung, the next one's report brings its log along.
}
unit HardwareReport.Destination;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

{ The folder for a new report under Base (made), or under the boot
  volume or /var/log/hwreport when Base is ''. '' if none could be
  made. }
function MakeReportFolder(const Base: string): string;

{ Copies the newest Count boot logs into Folder/boot-logs; how many. }
function CopyBootLogs(const Folder: string; Count: Integer): Integer;

implementation

uses
  Classes,
  Abi.SystemCalls,
  Sys.Information;

const
  VolumesDirectory = '/volumes/';
  BootFolder = 'FreePascalOS';
  ReportsFolder = 'reports';
  FallbackDirectory = '/var/log/hwreport';
  LogDirectory = '/var/log/';

{ The disk part of a volume name: "usb0p2" -> "usb0". }
function DiskOf(const VolumeName: string): string;
var
  Position: Integer;
begin
  Position := Length(VolumeName);
  while (Position > 0) and (VolumeName[Position] in ['0'..'9']) do
    Dec(Position);
  if (Position > 1) and (VolumeName[Position] = 'p') then
    Result := Copy(VolumeName, 1, Position - 1)
  else
    Result := VolumeName;
end;

function FindBootVolume: string;
var
  Index: Integer;
  Volume: TVolumeInformation;
  SystemDisk: string;
  Name: string;
begin
  Result := '';
  SystemDisk := '';
  Index := 0;
  while GetVolume(Index, Volume) do
  begin
    if Volume.IsSystemVolume <> 0 then
      SystemDisk := DiskOf(PChar(@Volume.Name[0]));
    Inc(Index);
  end;
  Index := 0;
  while GetVolume(Index, Volume) do
  begin
    Name := PChar(@Volume.Name[0]);
    if (Volume.IsReadOnly = 0) and FileExists(VolumesDirectory + Name + '/' + BootFolder + '/kernel.elf') then
    begin
      if (Result = '') or (DiskOf(Name) = SystemDisk) then
        Result := VolumesDirectory + Name;
    end;
    Inc(Index);
  end;
end;

function MakeReportFolder(const Base: string): string;
var
  Parent: string;
  Stamp: string;
  Attempt: Integer;
  BootVolume: string;
begin
  Result := '';
  Parent := Base;
  if Parent = '' then
  begin
    BootVolume := FindBootVolume;
    if BootVolume <> '' then
      Parent := BootVolume + '/' + BootFolder + '/' + ReportsFolder
    else
      Parent := FallbackDirectory;
  end;
  if not ForceDirectories(Parent) then
  begin
    if Base <> '' then
      Exit;
    Parent := FallbackDirectory;
    if not ForceDirectories(Parent) then
      Exit;
  end;
  Stamp := 'report-' + FormatDateTime('yyyymmdd-hhnnss', Now);
  for Attempt := 0 to 99 do
  begin
    Result := IncludeTrailingPathDelimiter(Parent) + Stamp;
    if Attempt > 0 then
      Result := Result + '-' + IntToStr(Attempt);
    if not DirectoryExists(Result) and CreateDir(Result) then
      Exit;
  end;
  Result := '';
end;

{ The numbers of the boot logs there, newest first. }
function BootLogNumbers: TStringList;
var
  Search: TSearchRec;
  Number: Integer;
begin
  Result := TStringList.Create;
  if FindFirst(LogDirectory + 'boot-*.log', faAnyFile, Search) = 0 then
  begin
    repeat
      if TryStrToInt(Copy(Search.Name, 6, Length(Search.Name) - 9), Number) then
        Result.AddObject(Format('%.8d', [Number]), TObject(PtrInt(Number)));
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
  Result.Sort;
end;

function CopyBootLogs(const Folder: string; Count: Integer): Integer;
var
  Numbers: TStringList;
  Index: Integer;
  Target: string;
  Name: string;
  Source: TFileStream;
  Copy_: TFileStream;
begin
  Result := 0;
  Numbers := BootLogNumbers;
  try
    if Numbers.Count = 0 then
      Exit;
    Target := IncludeTrailingPathDelimiter(Folder) + 'boot-logs';
    if not ForceDirectories(Target) then
      Exit;
    for Index := Numbers.Count - 1 downto 0 do
    begin
      if Result = Count then
        Break;
      Name := 'boot-' + IntToStr(PtrInt(Numbers.Objects[Index])) + '.log';
      try
        Source := TFileStream.Create(LogDirectory + Name, fmOpenRead or fmShareDenyNone);
        try
          Copy_ := TFileStream.Create(Target + '/' + Name, fmCreate);
          try
            Copy_.CopyFrom(Source, 0);
          finally
            Copy_.Free;
          end;
        finally
          Source.Free;
        end;
        Inc(Result);
      except
        on Exception do
          ;
      end;
    end;
  finally
    Numbers.Free;
  end;
end;

end.
