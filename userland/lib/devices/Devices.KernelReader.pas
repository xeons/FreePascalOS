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
  The hardware data back end's reader on the running system: the kernel
  (CallReadHardwareData, through Sys.HardwareData; the kernel log as
  hwreport reads it).
}
unit Devices.KernelReader;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Devices.HardwareReader;

type
  TKernelHardwareReader = class(THardwareReader)
  public
    function ReadItem(Kind, Index: QWord; out Bytes: TBytes): LongInt; override;
    function KernelLogLines: TStringList; override;
    function IsRoot: Boolean; override;
    function Name: string; override;
    function ClassDeviceLines: TStringList; override;
  end;

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  Sys.NetworkInterfaces,
  HardwareReport.Run,
  HardwareReport.System;

function TKernelHardwareReader.ReadItem(Kind, Index: QWord; out Bytes: TBytes): LongInt;
begin
  Result := ReadHardwareBytes(Kind, Index, Bytes);
end;

function TKernelHardwareReader.KernelLogLines: TStringList;
begin
  Result := ReadKernelLogLines;
end;

function TKernelHardwareReader.IsRoot: Boolean;
begin
  Result := RunningAsRoot;
end;

function TKernelHardwareReader.Name: string;
begin
  Result := 'the kernel (hardware data)';
end;

{ The device files that are a class device: what a driver publishes for
  programs (not /dev/null and the like). }
function IsClassDeviceFile(const Name: string): Boolean;
const
  Prefixes: array[0..14] of string = ('disk', 'audio', 'camera', 'gamepads', 'display', 'dri', 'bluetooth', 'input',
    'mouse', 'keyboard', 'tpm', 'serial', 'battery', 'backlight', 'printer');
var
  Prefix: string;
begin
  for Prefix in Prefixes do
    if Copy(Name, 1, Length(Prefix)) = Prefix then
      Exit(True);
  Result := False;
end;

function HardwareAddressText(constref NetworkInterface: TAbiNetworkInterface): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Integer(NetworkInterface.HardwareAddressLength) - 1 do
    if Index < HardwareAddressCapacity then
    begin
      if Result <> '' then
        Result := Result + ':';
      Result := Result + LowerCase(IntToHex(NetworkInterface.HardwareAddress[Index], 2));
    end;
end;

function TKernelHardwareReader.ClassDeviceLines: TStringList;
var
  Search: TSearchRec;
  Interfaces: TNetworkInterfaceList;
  Index: Integer;
  Names: TStringList;
begin
  Result := TStringList.Create;
  Names := TStringList.Create;
  try
    Names.Sorted := True;
    if FindFirst('/dev/*', faAnyFile, Search) = 0 then
    begin
      repeat
        if (Search.Name <> '.') and (Search.Name <> '..') and IsClassDeviceFile(Search.Name) then
          Names.Add(Search.Name);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    for Index := 0 to Names.Count - 1 do
      Result.Add('file'#9'/dev/' + Names[Index]);
  finally
    Names.Free;
  end;
  if ListNetworkInterfaces(Interfaces) = ErrorNone then
    for Index := 0 to High(Interfaces) do
      Result.Add('network'#9 + StrPas(@Interfaces[Index].Name[0]) + #9 + StrPas(@Interfaces[Index].Description[0]) +
        #9 + HardwareAddressText(Interfaces[Index]));
end;

end.
