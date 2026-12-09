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
  interface - forwarding, NAT and DNS forwarding, which the kernel's
  network stack is to provide. Until that sharing API exists this only
  says so; the hotspot then serves its own network alone.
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

procedure Say(const Text: string);
begin
  WriteLn('wireless: ', Text);
  Flush(Output);
end;

function ShareUplink(const Uplink, Downstream: string): Boolean;
var
  Name: string;
begin
  Name := Uplink;
  if Name = '' then
    Name := 'the default route''s interface';
  Say('sharing ' + Name + ' to ' + Downstream + ': sharing not available (no forwarding or NAT in the network ' +
    'stack yet); the hotspot serves its own network only');
  Result := False;
end;

procedure StopSharing(const Downstream: string);
begin
end;

end.
