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
  What pages may learn of the device they run on, from the process that
  embeds the engine (the web content process asks the system, webbrowse
  the host): its memory, its processors and the keyboard layout. Nothing
  is known until the embedder sets the queries.

  - Device Memory: navigator.deviceMemory is the memory in GiB rounded
    to the nearest power of two and kept between 0.25 and 8, as the
    specification asks to make devices hard to tell apart.
  - navigator.hardwareConcurrency: the logical processors the system
    runs (at least 1).
  - The keyboard layout's name ("us", "uk", "de", "fr": the system's
    layouts), for the Keyboard Map API.
}
unit Web.DeviceInfo;

{$mode objfpc}
{$H+}

interface

type
  TDeviceMemoryQuery = function: Int64;
  TKeyboardLayoutQuery = function: string;
  TProcessorCountQuery = function: Integer;

var
  { The device's physical memory in bytes (nil, or 0 and under: not
    known). }
  DeviceMemoryQuery: TDeviceMemoryQuery = nil;
  { The keyboard layout's name (nil or '': "us"). }
  KeyboardLayoutQuery: TKeyboardLayoutQuery = nil;
  { The logical processors the system runs (nil, or 0 and under: not
    known). }
  ProcessorCountQuery: TProcessorCountQuery = nil;

const
  DeviceMemoryLowerBound = 0.25;
  DeviceMemoryUpperBound = 8;
  { What a device whose memory is not known reports. }
  DeviceMemoryUnknown = 4;
  DefaultKeyboardLayout = 'us';

{ navigator.deviceMemory for Bytes of memory. }
function DeviceMemoryBucket(Bytes: Int64): Double;
{ navigator.deviceMemory for this device. }
function DeviceMemoryGigabytes: Double;
function KeyboardLayoutName: string;
{ navigator.hardwareConcurrency: the logical processors (1 when not
  known). }
function LogicalProcessorCount: Integer;

implementation

function DeviceMemoryBucket(Bytes: Int64): Double;
var
  Mebibytes, Lower: Int64;
begin
  if Bytes <= 0 then
    Exit(DeviceMemoryUnknown);
  Mebibytes := Bytes div (1024 * 1024);
  { The power of two nearest the memory in MiB (the lower one when the
    memory is half way). }
  Lower := 1;
  while Lower * 2 <= Mebibytes do
    Lower := Lower * 2;
  if Mebibytes - Lower > Lower * 2 - Mebibytes then
    Lower := Lower * 2;
  Result := Lower / 1024;
  if Result < DeviceMemoryLowerBound then
    Result := DeviceMemoryLowerBound
  else if Result > DeviceMemoryUpperBound then
    Result := DeviceMemoryUpperBound;
end;

function DeviceMemoryGigabytes: Double;
begin
  if Assigned(DeviceMemoryQuery) then
    Result := DeviceMemoryBucket(DeviceMemoryQuery())
  else
    Result := DeviceMemoryUnknown;
end;

function KeyboardLayoutName: string;
begin
  Result := '';
  if Assigned(KeyboardLayoutQuery) then
    Result := KeyboardLayoutQuery();
  if Result = '' then
    Result := DefaultKeyboardLayout;
end;

function LogicalProcessorCount: Integer;
begin
  Result := 0;
  if Assigned(ProcessorCountQuery) then
    Result := ProcessorCountQuery();
  if Result < 1 then
    Result := 1;
end;

end.
