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
  Connection sharing for the hotspot: the one place where it asks for
  another connection (the uplink) to be shared to the hotspot's
  interface. The kernel's network stack forwards and translates
  (Sys.ConnectionSharing); the network service answers DNS on the
  hotspot's address for the share (ShareFlagDnsForwarder), so the
  hotspot's own DHCP server names that address as router and DNS
  server. Without an uplink (no default route) the hotspot serves its
  own network alone.
}
unit WirelessService.Sharing;

{$mode objfpc}
{$H+}

interface

{ Shares Uplink (an interface name; '' for the one the default route
  takes) to Downstream (the hotspot's interface). False when it cannot. }
function ShareUplink(const Uplink, Downstream: string): Boolean;
procedure StopSharing(const Downstream: string);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.ConnectionSharing;

procedure Say(const Text: string);
begin
  WriteLn('wireless: ', Text);
  Flush(Output);
end;

function ShareUplink(const Uplink, Downstream: string): Boolean;
var
  Name: string;
  Error: LongInt;
begin
  Name := Uplink;
  if Name = '' then
    Name := DefaultRouteInterface;
  if Name = '' then
  begin
    Say('no connection to share to ' + Downstream + ' (no default route); the hotspot serves its own network only');
    Exit(False);
  end;
  Error := ShareConnection(Name, Downstream, ShareFlagDnsForwarder);
  Result := Error = ErrorNone;
  if Result then
    Say('sharing ' + Name + ' to ' + Downstream)
  else
    Say(Format('sharing %s to %s failed (error %d); the hotspot serves its own network only',
      [Name, Downstream, Error]));
end;

procedure StopSharing(const Downstream: string);
begin
  Sys.ConnectionSharing.StopSharing(Downstream);
end;

end.
