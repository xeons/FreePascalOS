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
  Enumerating and configuring a router (USB4 specification 4.2.1, 8.2.1
  and the connection manager's duties in chapter 6):

  1. Its router configuration space: vendor and device, the highest
     adapter number, the USB4 version (ROUTER_CS_4 bits 31:24, the
     major version in 7:5) and the UUID (ROUTER_CS_7 and 8).
  2. Every adapter's basic registers: its type, HopID ranges and
     buffers, and its capabilities (lane, USB4 port, adapter). An
     adapter that does not answer is not implemented.
  3. Enumeration: ROUTER_CS_1 to 4 written with the upstream adapter
     (what the response to a read named), the depth, the route with the
     valid bit, a notification timeout of 255 ms and the connection
     manager's USB4 version (10h, 20h for USB4 version 2 routers).
  4. For a device router: which tunnels it may carry (ROUTER_CS_5: USB3
     tunneling on when its link is USB4 and the parent has a USB3
     downstream adapter, PCIe when the parent has a PCIe downstream
     adapter, the internal xHCI otherwise; Thunderbolt 3 supported by
     the CM), then waiting for "router ready" (ROUTER_CS_6 bit 24).
  5. Configuration valid (ROUTER_CS_5 bit 31) once its links are set
     up, waiting for "configuration ready" (ROUTER_CS_6 bit 25), before
     any tunnel goes through it.

  Plain Pascal over Usb4.Access, host tested (make usb4-test).
}
unit Usb4.RouterSetup;

{$mode objfpc}
{$pointermath on}

interface

uses
  Usb4.Routes,
  Usb4.Access,
  Usb4.Topology;

const
  RouterReadyTimeoutMs = 500;

{ Steps 1 and 2 into Router (its Route set already). }
function ReadRouterIdentity(constref Access: TUsb4Access; var Router: TUsb4Router): TUsb4Result;
function ReadRouterAdapters(constref Access: TUsb4Access; var Router: TUsb4Router): TUsb4Result;
{ Step 3 (UpstreamAdapter: from the access's UpstreamAdapter routine;
  0 for the host router). }
function EnumerateRouter(constref Access: TUsb4Access; var Router: TUsb4Router): TUsb4Result;
{ Step 4 for a device router below Parent. LinkIsUsb4: its link is a
  USB4 link (not Thunderbolt 3). }
function SetUpDeviceRouter(constref Access: TUsb4Access; var Router: TUsb4Router;
  constref Parent: TUsb4Router; LinkIsUsb4: Boolean): TUsb4Result;
{ Step 5 (nothing for the host router). }
function SetConfigurationValid(constref Access: TUsb4Access; constref Router: TUsb4Router): TUsb4Result;
{ Clears the lock of a downstream lane adapter (ADP_CS_4 bit 31) so the
  router below may be reached, and turns its hot plug events on. }
function UnlockAdapter(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): TUsb4Result;
function EnableHotPlugEvents(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): TUsb4Result;

implementation

uses
  Usb4.ControlPackets,
  Usb4.Registers,
  Usb4.Capabilities;

function ReadRouterIdentity(constref Access: TUsb4Access; var Router: TUsb4Router): TUsb4Result;
var
  Header: array[0..4] of LongWord;
  Uuid: array[0..1] of LongWord;
  Version: Byte;
begin
  Result := ReadDwords(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs0, 5, @Header[0]);
  if Result <> Usb4Success then
    Exit;
  Router.VendorId := Header[0] and $FFFF;
  Router.DeviceId := Header[0] shr 16;
  Router.MaxAdapter := (Header[1] shr RouterCs1MaxAdapterShift) and $3F;
  Router.Revision := Header[1] shr RouterCs1RevisionShift;
  Version := Header[4] shr RouterCs4Usb4VersionShift;
  { The major version is in bits 7:5 (1 for USB4 1.0, 2 for 2.0); a
    Thunderbolt 3 router has 0 there. }
  Router.Usb4Version := (Version and RouterCs4Usb4VersionMajorMask) shr 5;
  if ReadDwords(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs7, 2, @Uuid[0]) = Usb4Success then
    Router.Uid := QWord(Uuid[0]) or (QWord(Uuid[1]) shl 32);
  FindRouterCapability(Access, Router.Route, RouterCapabilityTmu, -1, Router.TmuCapability);
  FindRouterCapability(Access, Router.Route, RouterCapabilityVendorSpecific, VendorCapabilityLinkController,
    Router.LinkControllerCapability);
end;

function ReadOneAdapter(constref Access: TUsb4Access; Route: TUsb4Route; var Adapter: TUsb4Adapter): TUsb4Result;
var
  Basic: array[0..AdapterBasicDwords - 1] of LongWord;
  PathEntry: array[0..1] of LongWord;
  Entry: TUsb4PathEntry;
begin
  Result := ReadDwords(Access, Route, Adapter.Number, Usb4SpaceAdapter, AdapterCs0, AdapterBasicDwords, @Basic[0]);
  if Result <> Usb4Success then
    Exit;
  Adapter.Present := True;
  Adapter.AdapterType := Basic[AdapterCs2] and AdapterCs2TypeMask;
  Adapter.MaxInputHop := Basic[AdapterCs5] and AdapterCs5MaxInputHopMask;
  Adapter.MaxOutputHop := (Basic[AdapterCs5] shr AdapterCs5MaxOutputHopShift) and AdapterCs5MaxOutputHopMask;
  Adapter.TotalBuffers := (Basic[AdapterCs4] shr AdapterCs4TotalBuffersShift) and AdapterCs4TotalBuffersMask;
  if Adapter.AdapterType = AdapterTypeLane then
  begin
    FindAdapterCapability(Access, Route, Adapter.Number, AdapterCapabilityLane, Adapter.LaneCapability);
    FindAdapterCapability(Access, Route, Adapter.Number, AdapterCapabilityUsb4Port, Adapter.Usb4PortCapability);
    { The buffers of the control path (HopID 0) of a USB4 port. }
    Adapter.ControlBuffers := 2;
    if (Adapter.Usb4PortCapability <> 0) and
       (ReadDwords(Access, Route, Adapter.Number, Usb4SpacePath, 0, 2, @PathEntry[0]) = Usb4Success) then
    begin
      DecodePathEntry(PathEntry[0], PathEntry[1], Entry);
      if Entry.InitialCredits <> 0 then
        Adapter.ControlBuffers := Entry.InitialCredits;
    end;
  end
  else if Adapter.AdapterType <> AdapterTypeUnused then
    FindAdapterCapability(Access, Route, Adapter.Number, AdapterCapabilityAdapter, Adapter.AdapterCapability);
end;

function ReadRouterAdapters(constref Access: TUsb4Access; var Router: TUsb4Router): TUsb4Result;
var
  Number: Integer;
  Outcome: TUsb4Result;
begin
  Result := Usb4Success;
  for Number := 1 to Router.MaxAdapter do
  begin
    if Number >= Usb4MaximumAdapters then
      Break;
    Router.Adapters[Number].Number := Number;
    Outcome := ReadOneAdapter(Access, Router.Route, Router.Adapters[Number]);
    { An adapter that is not implemented answers with an error; a router
      gone answers nothing. }
    if (Outcome = Usb4TimedOut) or (Outcome = Usb4TransportFailed) or (Outcome = Usb4NotConnected) then
      Exit(Outcome);
  end;
  PairLaneAdapters(Router);
end;

function EnumerateRouter(constref Access: TUsb4Access; var Router: TUsb4Router): TUsb4Result;
var
  Header: array[0..3] of LongWord;
  CmVersion: LongWord;
begin
  { ROUTER_CS_1 to 4, as read, with the fields the CM sets. }
  Result := ReadDwords(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs1, 4, @Header[0]);
  if Result <> Usb4Success then
    Exit;
  Header[0] := Header[0] and not ((LongWord($3F) shl RouterCs1UpstreamShift) or (LongWord(7) shl RouterCs1DepthShift));
  Header[0] := Header[0] or (LongWord(Router.UpstreamAdapter and $3F) shl RouterCs1UpstreamShift) or
    (LongWord(Router.Depth and 7) shl RouterCs1DepthShift);
  Header[1] := LongWord(Router.Route and $FFFFFFFF);
  Header[2] := (LongWord(Router.Route shr 32) and $7FFFFFFF) or RouterCs3Valid;
  if Router.Usb4Version >= 2 then
    CmVersion := RouterCs4CmVersionUsb4Version2
  else
    CmVersion := RouterCs4CmVersionUsb4Version1;
  Header[3] := (Header[3] and not (LongWord(RouterCs4NotificationTimeoutMask) or
    (LongWord($FF) shl RouterCs4CmVersionShift))) or $FF;
  if Router.Usb4Version > 0 then
    Header[3] := Header[3] or (CmVersion shl RouterCs4CmVersionShift);
  Result := WriteDwords(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs1, 4, @Header[0]);
end;

function SetUpDeviceRouter(constref Access: TUsb4Access; var Router: TUsb4Router;
  constref Parent: TUsb4Router; LinkIsUsb4: Boolean): TUsb4Result;
var
  Capabilities: LongWord;
  Control: LongWord;
  HasHostController: Boolean;
begin
  if (Router.Route = 0) or (Router.Usb4Version = 0) then
    Exit(Usb4Success);
  Result := ReadDword(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs6, Capabilities);
  if Result <> Usb4Success then
    Exit;
  HasHostController := (Capabilities and RouterCs6InternalHostController) <> 0;
  Result := ReadDword(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs5, Control);
  if Result <> Usb4Success then
    Exit;
  if LinkIsUsb4 and (FindAdapterOfType(Parent, AdapterTypeUsb3Down, 1) <> 0) then
  begin
    Control := Control or RouterCs5Usb3TunnelingOn;
    HasHostController := False;
  end;
  if FindAdapterOfType(Parent, AdapterTypePcieDown, 1) <> 0 then
  begin
    Control := Control or RouterCs5PcieTunnelingOn;
    { Its own xHCI when USB3 cannot be tunneled (a Thunderbolt 3
      router above). }
    if HasHostController then
      Control := Control or RouterCs5InternalHostControllerOn;
  end;
  Control := Control and not RouterCs5ThunderboltNotSupported;
  Result := WriteDword(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs5, Control);
  if Result <> Usb4Success then
    Exit;
  Result := WaitForBits(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs6, RouterCs6RouterReady,
    RouterCs6RouterReady, RouterReadyTimeoutMs, 1);
end;

function SetConfigurationValid(constref Access: TUsb4Access; constref Router: TUsb4Router): TUsb4Result;
begin
  if (Router.Route = 0) or (Router.Usb4Version = 0) then
    Exit(Usb4Success);
  Result := ModifyDword(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs5, 0, RouterCs5ConfigurationValid);
  if Result <> Usb4Success then
    Exit;
  Result := WaitForBits(Access, Router.Route, 0, Usb4SpaceRouter, RouterCs6, RouterCs6ConfigurationReady,
    RouterCs6ConfigurationReady, RouterReadyTimeoutMs, 1);
end;

function UnlockAdapter(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): TUsb4Result;
begin
  Result := ModifyDword(Access, Route, Adapter, Usb4SpaceAdapter, AdapterCs4, AdapterCs4Lock, 0);
end;

function EnableHotPlugEvents(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): TUsb4Result;
begin
  Result := ModifyDword(Access, Route, Adapter, Usb4SpaceAdapter, AdapterCs5, AdapterCs5DisableHotPlug, 0);
end;

end.
