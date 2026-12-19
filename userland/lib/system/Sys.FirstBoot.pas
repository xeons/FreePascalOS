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
  First-boot setup of a system written to a disk ready-made (a
  preinstalled image, an SD card): while the marker file /etc/firstboot
  is there (or the kernel option firstboot is given), the system is not
  set up yet, and the first boot asks for the language, the region and
  time zone, the keyboard, the first user, the computer's name and the
  network before anyone logs in. Setting it up removes the marker.

  Who asks: in text mode login (on the console, before its prompt or
  automatic login) runs FirstBootProgram (/bin/setup --first-boot); in
  graphical mode the session manager runs the installer's first-boot
  mode (/app/installer/installer --first-boot) when the image has the
  installer, else a terminal with setup --first-boot, before the login
  window. Both set the system up through libinstallation
  (Installation.FirstBootSetup). An image is made with the marker by make system-disk
  FIRST_BOOT=yes, or by an installer with MarkFirstBoot.
}
unit Sys.FirstBoot;

{$mode objfpc}
{$H+}

interface

const
  FirstBootMarker = '/etc/firstboot';
  FirstBootOption = 'firstboot';
  FirstBootProgram = '/bin/setup';
  FirstBootInstaller = '/app/installer/installer';
  { The option of both. }
  FirstBootModeOption = '--first-boot';

{ The system is not set up yet: the marker is there, or the kernel
  option firstboot is given. }
function FirstBootPending: Boolean;
{ Removes the marker (root); an error code (none if it was not there). }
function ClearFirstBootMarker: LongInt;
{ Puts the marker on the system whose root folder is Root ('' for this
  one); an error code. }
function MarkFirstBoot(const Root: string): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.KernelOptions;

function FirstBootPending: Boolean;
begin
  Result := PathExists(PChar(FirstBootMarker)) or KernelOptionIsSet(FirstBootOption);
end;

function ClearFirstBootMarker: LongInt;
begin
  if not PathExists(PChar(FirstBootMarker)) then
    Exit(ErrorNone);
  Result := RemovePath(PChar(FirstBootMarker));
end;

function MarkFirstBoot(const Root: string): LongInt;
const
  Text: string = 'This system is set up at its first boot (Sys.FirstBoot).'#10;
var
  Handle: Int64;
begin
  Handle := OpenFile(PChar(ExcludeTrailingPathDelimiter(Root) + FirstBootMarker), OpenWrite or OpenCreate or
    OpenTruncate);
  if Handle < 0 then
    Exit(LongInt(-Handle));
  WriteFile(Handle, @Text[1], Length(Text));
  CloseFile(Handle);
  Result := ErrorNone;
end;

end.
