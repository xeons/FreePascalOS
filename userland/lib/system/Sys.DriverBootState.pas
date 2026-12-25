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
  How this boot chose its drivers, for the desktop, the console and
  Device Manager (docs/architecture/driver-framework.md, "Kernel options
  and the boot menu"): safe mode (the kernel option safemode: the boot
  set and input only), no modules at all (driver.builtin-only), the
  drivers disabled for this boot (driver.disable=, which the boot menu's
  "Disable a driver..." adds to), and last known good: the module the
  last boot was starting when the machine stopped, which /dev/modules
  names ("last-known-good NAME disabled" when driver.last-known-good=on
  left it out, "... named" when it only says so).
}
unit Sys.DriverBootState;

{$mode objfpc}{$H+}

interface

const
  { The kernel option of the setting (Control Panel's Startup page). }
  LastKnownGoodOption = 'driver.last-known-good';

type
  TDriverBootState = record
    SafeMode: Boolean;
    BuiltinOnly: Boolean;
    { driver.disable='s names, as given. }
    Disabled: string;
    { The module the last boot was starting when it stopped ('' none). }
    LastKnownGood: string;
    { ... and it was left out this boot. }
    LastKnownGoodDisabled: Boolean;
    { driver.last-known-good=on in this boot's options. }
    LastKnownGoodSetting: Boolean;
  end;

function ReadDriverBootState: TDriverBootState;
{ What the desktop and the console say about it ('' when the boot is an
  ordinary one): one line a fact. }
function DriverBootNotice(constref State: TDriverBootState): string;

implementation

uses
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.KernelOptions;

const
  ModulesPath = '/dev/modules';
  { The kernel's whole text (Modules.Requests' ModuleListTextCapacity). }
  ModulesTextBytes = 16384;

{ One read: the device writes its whole text at each read and does not
  move on (drivers.pas reads it the same way). }
function ReadModulesText: string;
var
  Handle: Int64;
  Got: Int64;
begin
  Result := '';
  Handle := KernelOpen(ModulesPath, OpenRead);
  if Handle < 0 then
    Exit;
  SetLength(Result, ModulesTextBytes);
  Got := KernelRead(Handle, @Result[1], ModulesTextBytes);
  KernelClose(Handle);
  if Got < 0 then
    Got := 0;
  SetLength(Result, Got);
end;

{ The words of the line of Text starting with Key and a space, '' if none. }
function LineAfter(const Text, Key: string): string;
var
  Position: Integer;
  Finish: Integer;
begin
  Result := '';
  Position := Pos(#10 + Key + ' ', #10 + Text);
  if Position = 0 then
    Exit;
  Position := Position + Length(Key) + 1;
  Finish := Position;
  while (Finish <= Length(Text)) and (Text[Finish] <> #10) do
    Inc(Finish);
  Result := Copy(Text, Position, Finish - Position);
end;

function ReadDriverBootState: TDriverBootState;
var
  Text: string;
  Line: string;
  Space: Integer;
  Value: string;
begin
  Result := Default(TDriverBootState);
  Result.SafeMode := KernelOptionIsSet('safemode');
  Result.BuiltinOnly := KernelOptionIsSet('driver.builtin-only');
  GetKernelOption('driver.disable', Result.Disabled);
  if GetKernelOption(LastKnownGoodOption, Value) then
    Result.LastKnownGoodSetting := (Value = 'on') or (Value = '1') or (Value = 'yes')
  else
    Result.LastKnownGoodSetting := KernelOptionIsSet(LastKnownGoodOption);
  Text := ReadModulesText;
  Line := LineAfter(Text, 'last-known-good');
  if Line <> '' then
  begin
    Space := Pos(' ', Line);
    if Space = 0 then
      Result.LastKnownGood := Line
    else
    begin
      Result.LastKnownGood := Copy(Line, 1, Space - 1);
      Result.LastKnownGoodDisabled := Copy(Line, Space + 1, MaxInt) = 'disabled';
    end;
  end;
end;

function DriverBootNotice(constref State: TDriverBootState): string;
begin
  Result := '';
  if State.SafeMode then
    Result := Result + 'Safe mode: only the boot set''s drivers and input run; the others are left out.' + #10;
  if State.BuiltinOnly then
    Result := Result + 'No driver modules: only the drivers built into the kernel run (driver.builtin-only).' + #10;
  if State.LastKnownGood <> '' then
    if State.LastKnownGoodDisabled then
      Result := Result + 'The last start stopped while ' + State.LastKnownGood +
        ' was starting: it is left out for this boot (last known good).' + #10
    else
      Result := Result + 'The last start stopped while ' + State.LastKnownGood + ' was starting.' + #10;
  if State.Disabled <> '' then
    Result := Result + 'Disabled for this boot: ' + State.Disabled + '.' + #10;
end;

end.
