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
  webbrowse's device for pages (Web.DeviceInfo): the Linux host's memory
  from /proc/meminfo and its processors from /proc/cpuinfo; the keyboard layout is the engine's default (us),
  as the host's layout is not the system's.
}
unit WebBrowse.HostDevice;

{$mode objfpc}
{$H+}

interface

implementation

uses
  SysUtils,
  Classes,
  Web.DeviceInfo;

var
  HostMemoryBytes: Int64 = -1;
  HostProcessorCount: Integer = -1;

{ MemTotal of /proc/meminfo, in bytes (0 when it cannot be read). }
function ReadHostMemory: Int64;
var
  Lines: TStringList;
  Index: Integer;
  Fields: string;
begin
  Result := 0;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile('/proc/meminfo');
    except
      on EStreamError do
        Exit;
    end;
    for Index := 0 to Lines.Count - 1 do
      if Copy(Lines[Index], 1, 9) = 'MemTotal:' then
      begin
        Fields := Trim(Copy(Lines[Index], 10, MaxInt));
        if Pos(' ', Fields) > 0 then
          Fields := Copy(Fields, 1, Pos(' ', Fields) - 1);
        Exit(StrToInt64Def(Fields, 0) * 1024);
      end;
  finally
    Lines.Free;
  end;
end;

{ The processors /proc/cpuinfo lists (0 when it cannot be read). }
function ReadHostProcessors: Integer;
var
  Lines: TStringList;
  Index: Integer;
begin
  Result := 0;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile('/proc/cpuinfo');
    except
      on EStreamError do
        Exit;
    end;
    for Index := 0 to Lines.Count - 1 do
      if (Copy(Lines[Index], 1, 9) = 'processor') and (Pos(':', Lines[Index]) > 0) then
        Inc(Result);
  finally
    Lines.Free;
  end;
end;

function HostProcessors: Integer;
begin
  if HostProcessorCount < 0 then
    HostProcessorCount := ReadHostProcessors;
  Result := HostProcessorCount;
end;

function HostMemory: Int64;
begin
  if HostMemoryBytes < 0 then
    HostMemoryBytes := ReadHostMemory;
  Result := HostMemoryBytes;
end;

initialization
  DeviceMemoryQuery := @HostMemory;
  ProcessorCountQuery := @HostProcessors;
end.
