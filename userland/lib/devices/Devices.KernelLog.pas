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
  The Log tab: the kernel log lines about one device. A line is about
  the device when its tag is the device's driver's ("[nvme]",
  "[iwlwifi]"), or when its tag is the bus's ("[pci]", "[usb]") and it
  names the device ("03:00.0", "Port 1-3.2:"). That is M0's driver
  attribution by log prefix; the device manager's own timeline (M2)
  replaces it.
}
unit Devices.KernelLog;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model;

{ The lines of Lines about Node (the caller frees the list). }
function LogLinesFor(Node: TDeviceNode; Lines: TStrings): TStringList;
{ Is Tag one of the buses' own tags, whose lines need the device's name
  in them? }
function IsBusTag(const Tag: string): Boolean;

implementation

uses
  SysUtils,
  Devices.LogNodes;

function IsBusTag(const Tag: string): Boolean;
begin
  Result := (Tag = 'pci') or (Tag = 'usb') or (Tag = 'acpi') or (Tag = 'i2c') or (Tag = 'display') or
    (Tag = 'network') or (Tag = 'usb4') or (Tag = 'xhci') or (Tag = 'interrupts') or (Tag = 'i2c-hid');
end;

function NamesNode(Node: TDeviceNode; const Text: string): Boolean;
var
  Mark: string;
begin
  for Mark in Node.LogMarks do
    if (Mark <> '') and (Pos(Mark, Text) > 0) then
      Exit(True);
  Result := False;
end;

function LogLinesFor(Node: TDeviceNode; Lines: TStrings): TStringList;
var
  Line: string;
  Tag, Text: string;
  Wanted: Boolean;
begin
  Result := TStringList.Create;
  for Line in Lines do
  begin
    if not SplitLogLine(Line, Tag, Text) then
      Continue;
    if Node.LogTags.IndexOf(Tag) >= 0 then
      { The device's own driver's lines; a bus's lines only where they
        name it. }
      Wanted := not IsBusTag(Tag) or (Node.LogMarks.Count = 0) or NamesNode(Node, Text)
    else
      Wanted := IsBusTag(Tag) and NamesNode(Node, Text);
    if Wanted then
      Result.Add(Line);
  end;
end;

end.
