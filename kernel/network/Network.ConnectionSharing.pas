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
  Forwarding switches and connection shares: what the forwarders
  (Network.Ipv4Forwarding, Network.Ipv6Forwarding) ask before passing a
  datagram on, and the translation table they share.

  Forwarding is off at first. Each interface has its switches
  (TNetworkInterface.Forwarding, ForwardingIpv4 and ForwardingIpv6),
  and there is one for every interface; a datagram may be forwarded if
  its arrival interface allows it. A share (an uplink and a downstream
  interface) allows IPv4 from its downstream interface (and IPv6 with
  ShareFlagIpv6Forwarding) whatever the switches say, translates what
  leaves by its uplink from there (Network.AddressTranslation), and
  keeps datagrams from its uplink to its downstream network out unless
  they are answers or ShareFlagAllowInbound.

  The translation table is allocated with the first share and kept;
  each share's flows carry its tag, so stopping it forgets them. The
  network thread expires flows (RunSharingTimers). Used under the
  network lock.
}
unit Network.ConnectionSharing;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Network.Interfaces,
  Network.ConnectionTracking;

type
  PConnectionShare = ^TConnectionShare;
  TConnectionShare = record
    InUse: Boolean;
    Uplink: PNetworkInterface;
    Downstream: PNetworkInterface;
    { ShareFlag*. }
    Flags: LongWord;
    { Marks its flows in the translation table. }
    Tag: LongWord;
  end;

{ May a datagram that arrived on the interface be forwarded? }
function Ipv4ForwardingAllowedFrom(NetworkInterface: PNetworkInterface): Boolean;
function Ipv6ForwardingAllowedFrom(NetworkInterface: PNetworkInterface): Boolean;
{ The share whose downstream interface it is, or whose uplink; nil if
  none. }
function ShareOfDownstream(NetworkInterface: PNetworkInterface): PConnectionShare;
function IsSharedUplink(NetworkInterface: PNetworkInterface): Boolean;
{ The translation table (nil before the first share), and the counter
  of its port searches. }
function TranslationTable: PConnectionTable;
function TranslationCounter: PLongWord;

{ The system call's requests (root checked by the caller). }
function ShareConnection(constref Request: TAbiConnectionShare): LongInt;
function StopSharing(constref Request: TAbiConnectionShare): LongInt;
function SetForwarding(constref Settings: TAbiForwardingSettings): LongInt;
function GetForwarding(var Settings: TAbiForwardingSettings): LongInt;
{ Fills Records (room for Capacity); returns how many there are. }
function ListShares(Records: PAbiConnectionShare; Capacity: LongWord): LongWord;
function ListTranslations(Records: PAbiTranslationEntry; Capacity: LongWord): LongWord;
{ On the network thread: forgets expired flows. }
procedure RunSharingTimers(Now: QWord);
{ Asks for the timer of the earliest flow (after a new one). }
procedure ScheduleSharingTimer(Now: QWord);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Random,
  Network.Addresses,
  Network.Core,
  Network.TcpTracking,
  Network.AddressTranslation,
  Debug.Output;

const
  NanosecondsPerSecond = QWord(1000000000);
  { Flows are expired at most once a second. }
  ExpiryGranularity = NanosecondsPerSecond;

var
  Shares: array[0..MaximumConnectionShares - 1] of TConnectionShare;
  ForwardingEverywhere: LongWord;
  Table: PConnectionTable;
  PortCounter: LongWord;
  NextTag: LongWord;

function ShareOfDownstream(NetworkInterface: PNetworkInterface): PConnectionShare;
var
  Index: Integer;
begin
  for Index := 0 to MaximumConnectionShares - 1 do
    if Shares[Index].InUse and (Shares[Index].Downstream = NetworkInterface) then
      Exit(@Shares[Index]);
  Result := nil;
end;

function IsSharedUplink(NetworkInterface: PNetworkInterface): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to MaximumConnectionShares - 1 do
    if Shares[Index].InUse and (Shares[Index].Uplink = NetworkInterface) then
      Exit(True);
  Result := False;
end;

function Ipv4ForwardingAllowedFrom(NetworkInterface: PNetworkInterface): Boolean;
begin
  if NetworkInterface^.IsLoopback then
    Exit(False);
  Result := (((NetworkInterface^.Forwarding or ForwardingEverywhere) and ForwardingIpv4) <> 0) or
    (ShareOfDownstream(NetworkInterface) <> nil);
end;

function Ipv6ForwardingAllowedFrom(NetworkInterface: PNetworkInterface): Boolean;
var
  Share: PConnectionShare;
begin
  if NetworkInterface^.IsLoopback then
    Exit(False);
  if ((NetworkInterface^.Forwarding or ForwardingEverywhere) and ForwardingIpv6) <> 0 then
    Exit(True);
  Share := ShareOfDownstream(NetworkInterface);
  Result := (Share <> nil) and ((Share^.Flags and ShareFlagIpv6Forwarding) <> 0);
end;

function TranslationTable: PConnectionTable;
begin
  Result := Table;
end;

function TranslationCounter: PLongWord;
begin
  Result := @PortCounter;
end;

procedure WriteShareChange(Share: PConnectionShare; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('network');
  DebugWrite(@Share^.Downstream^.Name[0]);
  DebugWrite(': ');
  DebugWrite(What);
  DebugWrite(' ');
  DebugWrite(@Share^.Uplink^.Name[0]);
  DebugWriteLine('');
  DebugEndMessage;
end;

function FindNamedInterface(Name: PChar; out NetworkInterface: PNetworkInterface): LongInt;
var
  Text: array[0..NetworkInterfaceNameCapacity] of Char;
begin
  CopyText(@Text[0], Name, NetworkInterfaceNameCapacity);
  Text[NetworkInterfaceNameCapacity] := #0;
  NetworkInterface := FindInterfaceByName(@Text[0]);
  if NetworkInterface = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
end;

function ShareConnection(constref Request: TAbiConnectionShare): LongInt;
var
  Uplink: PNetworkInterface;
  Downstream: PNetworkInterface;
  Share: PConnectionShare;
  Index: Integer;
begin
  Result := FindNamedInterface(@Request.UplinkName[0], Uplink);
  if Result <> ErrorNone then
    Exit;
  Result := FindNamedInterface(@Request.DownstreamName[0], Downstream);
  if Result <> ErrorNone then
    Exit;
  if Uplink^.IsLoopback or Downstream^.IsLoopback or (Uplink = Downstream) or IsSharedUplink(Downstream) or
     (ShareOfDownstream(Uplink) <> nil) then
    Exit(ErrorInvalidArgument);
  if Table = nil then
  begin
    Table := PConnectionTable(AllocateKernelMemory(SizeOf(TConnectionTable)));
    if Table = nil then
      Exit(ErrorOutOfMemory);
    InitializeConnectionTable(Table^, LongWord(RandomQWord));
    PortCounter := LongWord(RandomQWord);
  end;
  Share := ShareOfDownstream(Downstream);
  if Share <> nil then
  begin
    RemoveTaggedConnections(Table^, Share^.Tag);
    Share^.InUse := False;
  end
  else
  begin
    for Index := 0 to MaximumConnectionShares - 1 do
      if not Shares[Index].InUse then
      begin
        Share := @Shares[Index];
        Break;
      end;
    if Share = nil then
      Exit(ErrorNoSpace);
  end;
  Inc(NextTag);
  Share^.InUse := True;
  Share^.Uplink := Uplink;
  Share^.Downstream := Downstream;
  Share^.Flags := Request.Flags;
  Share^.Tag := NextTag;
  WriteShareChange(Share, 'shares the connection of');
  Result := ErrorNone;
end;

function StopSharing(constref Request: TAbiConnectionShare): LongInt;
var
  Downstream: PNetworkInterface;
  Share: PConnectionShare;
begin
  Result := FindNamedInterface(@Request.DownstreamName[0], Downstream);
  if Result <> ErrorNone then
    Exit;
  Share := ShareOfDownstream(Downstream);
  if Share = nil then
    Exit(ErrorNotFound);
  if Table <> nil then
    RemoveTaggedConnections(Table^, Share^.Tag);
  WriteShareChange(Share, 'no longer shares the connection of');
  Share^.InUse := False;
end;

function SetForwarding(constref Settings: TAbiForwardingSettings): LongInt;
var
  NetworkInterface: PNetworkInterface;
  Value: LongWord;
begin
  Value := Settings.Forwarding and (ForwardingIpv4 or ForwardingIpv6);
  if Settings.InterfaceName[0] = #0 then
  begin
    ForwardingEverywhere := Value;
    Exit(ErrorNone);
  end;
  Result := FindNamedInterface(@Settings.InterfaceName[0], NetworkInterface);
  if Result <> ErrorNone then
    Exit;
  if NetworkInterface^.IsLoopback then
    Exit(ErrorInvalidArgument);
  NetworkInterface^.Forwarding := Value;
end;

function GetForwarding(var Settings: TAbiForwardingSettings): LongInt;
var
  NetworkInterface: PNetworkInterface;
begin
  Settings.Forwarding := ForwardingEverywhere;
  if Settings.InterfaceName[0] = #0 then
    Exit(ErrorNone);
  Result := FindNamedInterface(@Settings.InterfaceName[0], NetworkInterface);
  if Result <> ErrorNone then
    Exit;
  Settings.Forwarding := 0;
  if Ipv4ForwardingAllowedFrom(NetworkInterface) then
    Settings.Forwarding := Settings.Forwarding or ForwardingIpv4;
  if Ipv6ForwardingAllowedFrom(NetworkInterface) then
    Settings.Forwarding := Settings.Forwarding or ForwardingIpv6;
end;

procedure SumShareCounters(Tag: LongWord; var Description: TAbiConnectionShare);
var
  Index: Integer;
begin
  if Table = nil then
    Exit;
  for Index := 0 to MaximumTrackedConnections - 1 do
    if Table^.Connections[Index].InUse and (Table^.Connections[Index].Tag = Tag) then
    begin
      Inc(Description.TranslationCount);
      Description.PacketsOut := Description.PacketsOut + Table^.Connections[Index].PacketsOut;
      Description.PacketsIn := Description.PacketsIn + Table^.Connections[Index].PacketsIn;
    end;
end;

function ListShares(Records: PAbiConnectionShare; Capacity: LongWord): LongWord;
var
  Index: Integer;
  Description: TAbiConnectionShare;
begin
  Result := 0;
  for Index := 0 to MaximumConnectionShares - 1 do
    if Shares[Index].InUse then
    begin
      if Result < Capacity then
      begin
        FillMemory(@Description, SizeOf(Description), 0);
        CopyText(@Description.UplinkName[0], @Shares[Index].Uplink^.Name[0], NetworkInterfaceNameCapacity);
        CopyText(@Description.DownstreamName[0], @Shares[Index].Downstream^.Name[0], NetworkInterfaceNameCapacity);
        Description.Flags := Shares[Index].Flags;
        if Shares[Index].Uplink^.HasAddress then
          WriteIpv4Address(@Description.OutsideAddress[0], Shares[Index].Uplink^.Address);
        SumShareCounters(Shares[Index].Tag, Description);
        Records[Result] := Description;
      end;
      Inc(Result);
    end;
end;

function AbiTcpState(State: TTcpTrackingState): LongWord;
begin
  case State of
    TcpTrackingSynSent: Result := TcpStateSynSent;
    TcpTrackingSynReceived: Result := TcpStateSynReceived;
    TcpTrackingEstablished: Result := TcpStateEstablished;
    TcpTrackingFinWait: Result := TcpStateFinWait1;
    TcpTrackingLastAck: Result := TcpStateLastAck;
    TcpTrackingTimeWait: Result := TcpStateTimeWait;
  else
    Result := TcpStateClosed;
  end;
end;

function ListTranslations(Records: PAbiTranslationEntry; Capacity: LongWord): LongWord;
var
  Index: Integer;
  Entry: PTrackedConnection;
  Description: TAbiTranslationEntry;
  Now: QWord;
begin
  Result := 0;
  if Table = nil then
    Exit;
  Now := NetworkNow;
  for Index := 0 to MaximumTrackedConnections - 1 do
  begin
    Entry := @Table^.Connections[Index];
    if not Entry^.InUse then
      Continue;
    if Result < Capacity then
    begin
      FillMemory(@Description, SizeOf(Description), 0);
      Description.Protocol := Entry^.Protocol;
      if Entry^.Protocol = TranslatedProtocolTcp then
        Description.State := AbiTcpState(Entry^.Tcp.State);
      WriteIpv4Address(@Description.InsideAddress[0], Entry^.InsideAddress);
      WriteIpv4Address(@Description.RemoteAddress[0], Entry^.RemoteAddress);
      WriteIpv4Address(@Description.OutsideAddress[0], Entry^.OutsideAddress);
      Description.InsidePort := Entry^.InsidePort;
      Description.RemotePort := Entry^.RemotePort;
      Description.OutsidePort := Entry^.OutsidePort;
      if Entry^.SeenReply then
        Description.Answered := 1;
      if Entry^.ExpiresAt > Now then
        Description.ExpiresInSeconds := LongWord((Entry^.ExpiresAt - Now) div NanosecondsPerSecond);
      Description.PacketsOut := Entry^.PacketsOut;
      Description.PacketsIn := Entry^.PacketsIn;
      Records[Result] := Description;
    end;
    Inc(Result);
  end;
end;

procedure ScheduleSharingTimer(Now: QWord);
var
  Earliest: QWord;
begin
  if (Table = nil) or (Table^.Count = 0) then
    Exit;
  Earliest := EarliestExpiry(Table^);
  if Earliest < Now + ExpiryGranularity then
    Earliest := Now + ExpiryGranularity;
  RequestNetworkWakeAt(Earliest);
end;

procedure RunSharingTimers(Now: QWord);
begin
  if (Table = nil) or (Table^.Count = 0) then
    Exit;
  ExpireConnections(Table^, Now);
  ScheduleSharingTimer(Now);
end;

end.
