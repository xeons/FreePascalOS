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
  Where the report goes: a folder of its own on the boot volume (the EFI
  system partition the machine started from: FAT, readable on any other
  computer), FreePascalOS/reports/report-YYYYMMDD-HHMMSS-MACHINE, the
  machine's maker and model from SMBIOS (report-20261223-181500-
  Framework-Laptop-16-AMD-Ryzen-7040-Se), so the reports of several
  machines on one stick are told apart; a folder already there is never
  written over (-2, -3... are added). The boot volume is the FAT volume
  with FreePascalOS/kernel.elf, preferably on the same disk as the
  system volume (a USB stick holds both). Without one the report goes
  to /var/log/hwreport on the system volume.

  The boot logs of the boots before (/var/log/boot-N.log, Io.BootLogFile)
  are copied into the report's boot-logs folder too: after a boot that
  hung, the next one's report brings its log along. They count against
  the report's budget (TReportWriter.SpaceLimit), as everything does.
}
unit HardwareReport.Destination;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  HardwareReport.Writer;

const
  { The most a report may take of its volume, and what it leaves free
    for other reports and the boot files' updates. }
  ReportBudgetBytes = 48 * 1024 * 1024;
  KeepFreeBytes = 4 * 1024 * 1024;
  BootLogMaximumBytes = 2 * 1024 * 1024;

{ The folder for a new report under Base (made), or under the boot
  volume or /var/log/hwreport when Base is ''. '' if none could be
  made. }
function MakeReportFolder(const Base: string): string;

{ The machine's name for a folder: SMBIOS maker and product, only
  letters, digits and '-', at most 40 characters ('' when not known). }
function MachineFolderName: string;

{ Free bytes on the volume Path is on; False when not known. }
function VolumeFreeBytes(const Path: string; out FreeBytes: QWord): Boolean;
{ The budget for a report in Folder: ReportBudgetBytes, or less when its
  volume has less free (KeepFreeBytes kept); 0 when not known. }
function ReportBudget(const Folder: string): QWord;

{ Copies the newest Count boot logs into the writer's boot-logs folder,
  as far as its budget allows (of a log over BootLogMaximumBytes only
  its end, where a boot that went wrong stops); how many. }
function CopyBootLogs(Writer: TReportWriter; Count: Integer): Integer;

implementation

uses
  Classes,
  Abi.SystemCalls,
  Sys.HardwareData,
  Sys.Information,
  Util.BootOptions,
  HardwareReport.Smbios;

const
  BootFolder = 'FreePascalOS';
  ReportsFolder = 'reports';
  FallbackDirectory = '/var/log/hwreport';
  LogDirectory = '/var/log/';
  VolumesDirectory = '/volumes/';
  SmbiosSystemInformation = 1;
  SmbiosManufacturerField = 4;
  SmbiosProductField = 5;

function MachineFolderName: string;
var
  Item: TBytes;
  Maker: string;
  Product: string;
begin
  Maker := '';
  Product := '';
  if ReadHardwareBytes(HardwareDataSmbios, 0, Item) = ErrorNone then
  begin
    Maker := Trim(SmbiosText(Item, SmbiosSystemInformation, SmbiosManufacturerField));
    Product := Trim(SmbiosText(Item, SmbiosSystemInformation, SmbiosProductField));
  end;
  if Product = '' then
    Product := Trim(MachineModel);
  Result := MachineFolderText(Maker, Product);
end;

function MakeReportFolder(const Base: string): string;
var
  Parent: string;
  Attempt: Integer;
  BootVolume: string;
  Machine: string;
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
  Machine := MachineFolderName;
  for Attempt := 1 to 99 do
  begin
    Result := IncludeTrailingPathDelimiter(Parent) + ReportFolderName(Now, Machine, Attempt);
    if not DirectoryExists(Result) and not FileExists(Result) and CreateDir(Result) then
      Exit;
  end;
  Result := '';
end;

function VolumeFreeBytes(const Path: string; out FreeBytes: QWord): Boolean;
var
  Index: Integer;
  Volume: TVolumeInformation;
  Prefix: string;
begin
  FreeBytes := 0;
  Result := False;
  Index := 0;
  while GetVolume(Index, Volume) do
  begin
    Prefix := VolumesDirectory + PChar(@Volume.Name[0]) + '/';
    if (Copy(IncludeTrailingPathDelimiter(Path), 1, Length(Prefix)) = Prefix) and (Volume.HasFreeSpace <> 0) then
    begin
      FreeBytes := Volume.FreeBytes;
      Exit(True);
    end;
    Inc(Index);
  end;
end;

function ReportBudget(const Folder: string): QWord;
var
  FreeBytes: QWord;
begin
  Result := ReportBudgetBytes;
  if not VolumeFreeBytes(Folder, FreeBytes) then
    Exit;
  if FreeBytes <= KeepFreeBytes then
    Result := 1
  else if FreeBytes - KeepFreeBytes < Result then
    Result := FreeBytes - KeepFreeBytes;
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

function CopyBootLogs(Writer: TReportWriter; Count: Integer): Integer;
var
  Numbers: TStringList;
  Index: Integer;
  Target: string;
  Name: string;
  Source: TFileStream;
  Copy_: TFileStream;
  Size: QWord;
  Start: Int64;
  Description: string;
begin
  Result := 0;
  Numbers := BootLogNumbers;
  try
    if Numbers.Count = 0 then
      Exit;
    Target := IncludeTrailingPathDelimiter(Writer.Folder) + 'boot-logs';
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
          Size := Source.Size;
          Start := 0;
          Description := '';
          if Size > BootLogMaximumBytes then
          begin
            Start := Size - BootLogMaximumBytes;
            Description := Format('an earlier boot''s kernel log: its last %s of %s', [SizeText(BootLogMaximumBytes),
              SizeText(Size)]);
            Size := BootLogMaximumBytes;
          end;
          if not Writer.MayWrite('boot-logs/' + Name, Size) then
            Continue;
          Copy_ := TFileStream.Create(Target + '/' + Name, fmCreate);
          try
            Source.Position := Start;
            Copy_.CopyFrom(Source, Size);
          finally
            Copy_.Free;
          end;
        finally
          Source.Free;
        end;
        Writer.NoteFile('boot-logs/' + Name, Size, Description);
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
