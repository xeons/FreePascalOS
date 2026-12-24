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
  The host test's stand-in for libsystem's Sys.HardwareData: there is no
  kernel to ask, so every item is "not found" (the device tests read
  recordings through Devices.HardwareReader instead).
}
unit Sys.HardwareData;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

function ReadHardwareRecord(Kind, Index: QWord; out Destination; Size: QWord): LongInt;
function ReadHardwareBytes(Kind, Index: QWord; out Bytes: TBytes): LongInt;
function ReadLiveHardwareBytes(Kind, Index, Capacity: QWord; out Bytes: TBytes): LongInt;

implementation

uses
  Abi.SystemCalls;

function ReadHardwareRecord(Kind, Index: QWord; out Destination; Size: QWord): LongInt;
begin
  FillChar(Destination, Size, 0);
  Result := ErrorNotFound;
end;

function ReadHardwareBytes(Kind, Index: QWord; out Bytes: TBytes): LongInt;
begin
  Bytes := nil;
  Result := ErrorNotFound;
end;

function ReadLiveHardwareBytes(Kind, Index, Capacity: QWord; out Bytes: TBytes): LongInt;
begin
  Bytes := nil;
  Result := ErrorNotFound;
end;

end.
