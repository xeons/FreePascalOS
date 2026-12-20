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
  Walking the capability lists of router and adapter configuration
  spaces (USB4 specification 8.2.1.3, 8.2.2.2).

  Each capability starts with a DWORD whose byte 0 is the DWORD offset
  of the next capability (0 ends the list) and byte 1 its id. In a
  router's list, vendor specific capabilities (id 05h) have their own
  id in byte 2 and a length in byte 3; a length of 0 marks the long
  form, whose next offset is the low 16 bits of the second DWORD. The
  first capability's offset is in ROUTER_CS_1 or ADP_CS_1 (bits 7:0).

  Firmware and devices are not trusted: a walk ends after 64 steps, at
  an offset beyond the configuration space, or when an offset comes
  back that was visited before (a list pointing at itself).

  Plain Pascal over Usb4.Access, host tested (make usb4-test).
}
unit Usb4.Capabilities;

{$mode objfpc}

interface

uses
  Usb4.Routes,
  Usb4.Access;

const
  Usb4CapabilityWalkLimit = 64;
  { DWORD offsets are 13 bits. }
  Usb4ConfigurationSpaceDwords = $2000;

{ The DWORD offset of router capability CapabilityId (for vendor specific
  ones, with vendor id VendorId; -1 for any other), 0 if absent. }
function FindRouterCapability(constref Access: TUsb4Access; Route: TUsb4Route; CapabilityId: Byte;
  VendorId: Integer; out Offset: Word): TUsb4Result;
{ The same in adapter Adapter's configuration space. }
function FindAdapterCapability(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte;
  CapabilityId: Byte; out Offset: Word): TUsb4Result;

implementation

uses
  Usb4.ControlPackets,
  Usb4.Registers;

type
  TVisited = record
    Count: Integer;
    Offsets: array[0..Usb4CapabilityWalkLimit - 1] of Word;
  end;

function Visit(var Visited: TVisited; Offset: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Visited.Count - 1 do
    if Visited.Offsets[Index] = Offset then
      Exit(False);
  if Visited.Count >= Usb4CapabilityWalkLimit then
    Exit(False);
  Visited.Offsets[Visited.Count] := Offset;
  Inc(Visited.Count);
  Result := True;
end;

function FindRouterCapability(constref Access: TUsb4Access; Route: TUsb4Route; CapabilityId: Byte;
  VendorId: Integer; out Offset: Word): TUsb4Result;
var
  Header: array[0..1] of LongWord;
  Current: LongWord;
  Visited: TVisited;
  Id: Byte;
begin
  Offset := 0;
  Visited.Count := 0;
  Result := ReadDword(Access, Route, 0, Usb4SpaceRouter, RouterCs1, Current);
  if Result <> Usb4Success then
    Exit;
  Current := Current and RouterCs1NextCapabilityMask;
  while (Current <> 0) and (Current < Usb4ConfigurationSpaceDwords - 1) and Visit(Visited, Current) do
  begin
    Result := ReadDwords(Access, Route, 0, Usb4SpaceRouter, Current, 2, @Header[0]);
    if Result <> Usb4Success then
      Exit;
    Id := (Header[0] shr 8) and $FF;
    if (Id = CapabilityId) and ((Id <> RouterCapabilityVendorSpecific) or (VendorId < 0) or
       (Integer((Header[0] shr 16) and $FF) = VendorId)) then
    begin
      Offset := Current;
      Exit(Usb4Success);
    end;
    if (Id = RouterCapabilityVendorSpecific) and (((Header[0] shr 24) and $FF) = 0) then
      Current := Header[1] and $FFFF
    else
      Current := Header[0] and $FF;
  end;
  Result := Usb4Success;
end;

function FindAdapterCapability(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte;
  CapabilityId: Byte; out Offset: Word): TUsb4Result;
var
  Header: LongWord;
  Current: LongWord;
  Visited: TVisited;
begin
  Offset := 0;
  Visited.Count := 0;
  Result := ReadDword(Access, Route, Adapter, Usb4SpaceAdapter, AdapterCs1, Current);
  if Result <> Usb4Success then
    Exit;
  Current := Current and AdapterCs1NextCapabilityMask;
  while (Current <> 0) and (Current < Usb4ConfigurationSpaceDwords) and Visit(Visited, Current) do
  begin
    Result := ReadDword(Access, Route, Adapter, Usb4SpaceAdapter, Current, Header);
    if Result <> Usb4Success then
      Exit;
    if ((Header shr 8) and $FF) = CapabilityId then
    begin
      Offset := Current;
      Exit(Usb4Success);
    end;
    Current := Header and $FF;
  end;
  Result := Usb4Success;
end;

end.
