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
  /dev/userlog: lines written to it go to the user log (Io.UserLog),
  which the boot log's thread keeps in user-N.log beside boot-N.log.
  Root's alone (rw-------): the log service writes what it keeps there.
  Reading it gives nothing.
}
unit Drivers.UserLogDevice;

{$mode objfpc}

interface

procedure InitializeUserLogDevice;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Io.Manager,
  Io.UserLog;

function ReadUserLogDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Request.Information := 0;
  Result := ErrorNone;
end;

function WriteUserLogDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  AppendUserLog(PChar(Request.Buffer), Request.Length);
  Request.Information := Int64(Request.Length);
  Result := ErrorNone;
end;

procedure InitializeUserLogDevice;
const
  OwnerReadWrite = $180; { rw------- }
var
  Dispatch: TDispatchTable;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @ReadUserLogDevice;
  Dispatch[IoFunctionWrite] := @WriteUserLogDevice;
  CreateDevice(CreateDriver('userlog', Dispatch), 'userlog', DeviceKindCharacter, OwnerReadWrite, 0);
end;

end.
