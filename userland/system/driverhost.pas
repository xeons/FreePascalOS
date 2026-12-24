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
  driverhost: runs one user-mode driver (docs/architecture/
  driver-framework-user-mode.md). The driver service starts it as the
  user "driver" for a relay:

      driverhost <channel handle> <driver library>

  with the relay's control channel passed under that handle number. It
  restricts itself (no network, no writing files, no new processes, no
  ports, no process control, files to read only under /lib and /etc),
  loads its package's library, /lib/drivers/<library>/<library>.so, and asks it for its driver object
  (driver_create), then gives up files altogether (RestrictAllFiles).
  Only then does the relay, which checks all of this itself, give it
  the device grant. From there libdriver's dispatcher (Driver.Host)
  serves the relay until the device is stopped or the channel breaks.

  It cannot do anything but drive its device: no grant but the one sent
  for it (bound to this process), no files, no network, no programs.
}
program driverhost;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Libraries,
  Sys.Restrictions,
  Driver.Objects,
  Driver.Host;

type
  TCreateDriver = function: TDriver;

const
  DriverFolder = '/lib/drivers/';
  RestrictionsBeforeLoading = RestrictionsAll;

function ValidLibraryName(const Name: string): Boolean;
var
  Index: LongInt;
begin
  Result := (Name <> '') and (Length(Name) < DriverNameLength);
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['a'..'z', '0'..'9', '-', '_', '.']) then
      Exit(False);
  Result := Result and (Pos('..', Name) = 0);
end;

var
  Channel: Int64;
  LibraryName: string;
  LibraryHandle: Int64;
  CreateDriver: TCreateDriver;
  Driver: TDriver;
  Host: TDriverHost;
  Path: string;
  ServiceChannel: Int64 = -1;

begin
  if (ParamCount < 2) or (ParamCount > 3) or not TryStrToInt64(ParamStr(1), Channel) or (Channel < 0) or
     ((ParamCount = 3) and (not TryStrToInt64(ParamStr(3), ServiceChannel) or (ServiceChannel < 0))) then
  begin
    WriteLn(StdErr, 'usage: driverhost <channel handle> <driver library> [<service channel handle>]');
    Halt(2);
  end;
  LibraryName := ParamStr(2);
  if not ValidLibraryName(LibraryName) then
  begin
    WriteLn(StdErr, 'driverhost: not a driver library name: ', LibraryName);
    Halt(2);
  end;
  if RestrictThisProcess(RestrictionsBeforeLoading) <> ErrorNone then
  begin
    WriteLn(StdErr, 'driverhost: could not restrict itself');
    Halt(1);
  end;
  { A package's library (/lib/drivers/NAME/NAME.so); a name ending in
    .so is a library of its own in the folder. }
  if (Length(LibraryName) > 3) and (Copy(LibraryName, Length(LibraryName) - 2, 3) = '.so') then
    Path := DriverFolder + LibraryName
  else
    Path := DriverFolder + LibraryName + '/' + LibraryName + '.so';
  LibraryHandle := LoadLibrary(PChar(Path));
  if LibraryHandle < 0 then
  begin
    WriteLn(StdErr, 'driverhost: cannot load ', Path, ' (error ', -LibraryHandle, ')');
    Halt(1);
  end;
  CreateDriver := TCreateDriver(FindSymbol(LibraryHandle, 'driver_create'));
  if CreateDriver = nil then
  begin
    WriteLn(StdErr, 'driverhost: ', Path, ' has no driver_create');
    Halt(1);
  end;
  Driver := CreateDriver();
  Driver.ServiceChannel := ServiceChannel;
  if RestrictThisProcess(RestrictAllFiles) <> ErrorNone then
  begin
    WriteLn(StdErr, 'driverhost: could not give up files');
    Halt(1);
  end;
  Host := TDriverHost.Create(Channel, Driver);
  ExitCode := Host.Run;
end.
