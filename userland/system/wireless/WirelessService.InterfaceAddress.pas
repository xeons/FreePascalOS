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
  The address of an interface the wireless service runs as a hotspot or
  a mesh point: static in the system settings while it runs (the network
  service applies it), and back to what it was (DHCP...) afterwards.
}
unit WirelessService.InterfaceAddress;

{$mode objfpc}
{$H+}

interface

{ Makes InterfaceName static with Address ("192.168.137.1/24"); the
  method it had goes into SavedMethod. False (and logged) on failure. }
function SetStaticAddress(const InterfaceName, Address: string; out SavedMethod: string): Boolean;
{ Puts back the method SetStaticAddress saved. }
procedure RestoreAddress(const InterfaceName, SavedMethod: string);

implementation

uses
  SysUtils,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.NetworkSettings;

procedure Say(const Text: string);
begin
  WriteLn('wireless: ', Text);
  Flush(Output);
end;

function Change(const InterfaceName, Address, Method: string; out OldMethod: string): Boolean;
var
  Store: TSettings;
  Settings: TInterfaceSettings;
begin
  OldMethod := '';
  try
    Store := OpenSystemSettings;
    try
      Settings := ReadInterfaceSettings(Store, InterfaceName);
      Settings.Name := InterfaceName;
      OldMethod := NetworkMethodName(Settings.Method);
      if Address <> '' then
      begin
        Settings.Method := NetworkMethodStatic;
        Settings.Address := Address;
        Settings.Gateway := '';
      end
      else
      begin
        if not ParseNetworkMethod(Method, Settings.Method) then
          Settings.Method := NetworkMethodDhcp;
        Settings.Address := '';
      end;
      Settings.Up := True;
      WriteInterfaceSettings(Store, Settings);
    finally
      Store.Free;
    end;
    Result := True;
  except
    on Error: Exception do
    begin
      Say(InterfaceName + ': the address could not be set: ' + Error.Message);
      Result := False;
    end;
  end;
end;

function SetStaticAddress(const InterfaceName, Address: string; out SavedMethod: string): Boolean;
begin
  Result := Change(InterfaceName, Address, '', SavedMethod);
end;

procedure RestoreAddress(const InterfaceName, SavedMethod: string);
var
  Ignored: string;
begin
  Change(InterfaceName, '', SavedMethod, Ignored);
end;

end.
