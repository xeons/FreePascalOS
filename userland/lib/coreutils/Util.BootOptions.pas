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
  The kernel options of the next boots, where the machine starts from:
  the boot volume (the EFI system partition the machine started from:
  the FAT volume with FreePascalOS/kernel.elf, preferably on the system
  volume's disk, mounted under /volumes) holds FreePascalOS/options.txt,
  which the loader reads (Loader.Options); a Raspberry Pi booted
  natively by its firmware reads cmdline.txt at the volume's root
  instead. The words in it are edited in place (Util.KernelOptionText),
  so the file keeps everything else.

  A network boot takes its options from the server, and a machine may
  have no writable boot volume: then there is nothing to write to
  (ErrorNotFound), and the option has to be set where the machine boots
  from.
}
unit Util.BootOptions;

{$mode objfpc}
{$H+}

interface

{ The boot volume's folder ("/volumes/disk0p1"), or '' if none is
  mounted and writable. }
function FindBootVolume: string;
{ The options file of the next boots ("/volumes/disk0p1/FreePascalOS/
  options.txt", or a Raspberry Pi's cmdline.txt), or '' (no boot
  volume). The file need not exist yet. }
function BootOptionsFile: string;
{ The option in the options file of the next boots (False: not there,
  or no file). }
function ReadBootOption(const Name: string; out Value: string): Boolean;
{ Sets option Name to Value in that file (empty Value: removes it).
  ErrorNone, ErrorNotFound (no boot volume), ErrorInvalidArgument (not
  an option's name or value), or the file's error. }
function WriteBootOption(const Name, Value: string): LongInt;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Information,
  Util.KernelOptionText;

const
  VolumesDirectory = '/volumes/';
  BootFolder = 'FreePascalOS';
  LoaderOptionsName = 'options.txt';
  FirmwareOptionsName = 'cmdline.txt';
  { The Raspberry Pi's firmware reads config.txt there. }
  FirmwareConfigurationName = 'config.txt';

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

function BootOptionsFile: string;
var
  Volume: string;
begin
  Volume := FindBootVolume;
  if Volume = '' then
    Exit('');
  Result := Volume + '/' + BootFolder + '/' + LoaderOptionsName;
  { Started by the Raspberry Pi's firmware, without the loader: its
    cmdline.txt is the command line. }
  if not FileExists(Result) and FileExists(Volume + '/' + FirmwareConfigurationName) and
     FileExists(Volume + '/' + FirmwareOptionsName) then
    Result := Volume + '/' + FirmwareOptionsName;
end;

function ReadWholeFile(const Path: string; out Text: string): Boolean;
var
  Stream: TFileStream;
begin
  Text := '';
  if not FileExists(Path) then
    Exit(True);
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Text, Stream.Size);
      if Length(Text) > 0 then
        Stream.ReadBuffer(Text[1], Length(Text));
    finally
      Stream.Free;
    end;
    Result := True;
  except
    on Exception do
      Result := False;
  end;
end;

function ReadBootOption(const Name: string; out Value: string): Boolean;
var
  Path: string;
  Text: string;
begin
  Value := '';
  Path := BootOptionsFile;
  Result := (Path <> '') and ReadWholeFile(Path, Text) and OptionValueInText(Text, Name, Value);
end;

function WriteBootOption(const Name, Value: string): LongInt;
var
  Path: string;
  Text: string;
  Stream: TFileStream;
  Temporary: string;
begin
  if not IsOptionName(Name) or not IsOptionValue(Value) then
    Exit(ErrorInvalidArgument);
  Path := BootOptionsFile;
  if Path = '' then
    Exit(ErrorNotFound);
  if not ReadWholeFile(Path, Text) then
    Exit(ErrorIo);
  Text := SetOptionInText(Text, Name, Value);
  { Written whole beside it first: the old file goes only once the new
    one is complete (FAT renames over no file). }
  Temporary := Path + '.new';
  try
    Stream := TFileStream.Create(Temporary, fmCreate);
    try
      if Length(Text) > 0 then
        Stream.WriteBuffer(Text[1], Length(Text));
    finally
      Stream.Free;
    end;
  except
    on Exception do
      Exit(ErrorIo);
  end;
  if FileExists(Path) and not DeleteFile(Path) then
    Exit(ErrorIo);
  if not RenameFile(Temporary, Path) then
    Exit(ErrorIo);
  Result := ErrorNone;
end;

end.
