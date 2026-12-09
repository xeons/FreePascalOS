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
  Which datagrams a router passes on, by their addresses:

    IPv4 (RFC 1812 5.3.7, 4.2.2.11; RFC 3927 7): never a source or
    destination in 0.0.0.0/8, 127.0.0.0/8 or 169.254.0.0/16 (link-local),
    a multicast or reserved (240.0.0.0/4, the limited broadcast) one.
    Subnet broadcasts are the caller's to know (RFC 2644: not
    forwarded).

    IPv6 (RFC 4291 2.5.6, RFC 4007 9): never to a link-local, multicast
    (no multicast routing here), loopback or unspecified destination,
    nor from an unspecified, multicast or loopback source; a datagram
    from a link-local source to a wider destination is answered with
    "beyond scope of source address" (RFC 4443 3.1, code 2).
  Self-contained, so the host tests use it as it is.
}
unit Network.ForwardingRules;

{$mode objfpc}

interface

type
  TIpv6ForwardingVerdict = (Ipv6ForwardAllowed, Ipv6ForwardDropped, Ipv6ForwardBeyondScope);

{ False for an address no router passes on (either side). }
function Ipv4AddressMayBeForwarded(Address: LongWord): Boolean;
function Ipv4DatagramMayBeForwarded(Source, Destination: LongWord): Boolean;
function Ipv6ForwardingVerdict(constref Source, Destination: array of Byte): TIpv6ForwardingVerdict;

implementation

function Ipv4AddressMayBeForwarded(Address: LongWord): Boolean;
var
  FirstByte: LongWord;
begin
  FirstByte := Address shr 24;
  Result := (FirstByte <> 0) and (FirstByte <> 127) and ((Address and $FFFF0000) <> $A9FE0000) and
    (FirstByte < 224);
end;

function Ipv4DatagramMayBeForwarded(Source, Destination: LongWord): Boolean;
begin
  Result := Ipv4AddressMayBeForwarded(Source) and Ipv4AddressMayBeForwarded(Destination);
end;

function AllZeroFrom(constref Address: array of Byte; First: Integer): Boolean;
var
  Index: Integer;
begin
  for Index := First to 15 do
    if Address[Index] <> 0 then
      Exit(False);
  Result := True;
end;

function IsUnspecified(constref Address: array of Byte): Boolean;
begin
  Result := AllZeroFrom(Address, 0);
end;

function IsLoopback(constref Address: array of Byte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 14 do
    if Address[Index] <> 0 then
      Exit(False);
  Result := Address[15] = 1;
end;

function IsMulticast(constref Address: array of Byte): Boolean;
begin
  Result := Address[0] = $FF;
end;

function IsLinkLocal(constref Address: array of Byte): Boolean;
begin
  Result := (Address[0] = $FE) and ((Address[1] and $C0) = $80);
end;

function Ipv6ForwardingVerdict(constref Source, Destination: array of Byte): TIpv6ForwardingVerdict;
begin
  if (Length(Source) < 16) or (Length(Destination) < 16) or IsUnspecified(Destination) or
     IsLoopback(Destination) or IsMulticast(Destination) or IsLinkLocal(Destination) or
     IsUnspecified(Source) or IsLoopback(Source) or IsMulticast(Source) then
    Exit(Ipv6ForwardDropped);
  if IsLinkLocal(Source) then
    Exit(Ipv6ForwardBeyondScope);
  Result := Ipv6ForwardAllowed;
end;

end.
