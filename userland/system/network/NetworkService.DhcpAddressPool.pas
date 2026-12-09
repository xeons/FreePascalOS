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
  The addresses the DHCP server of a shared interface hands out, and to
  whom (RFC 2131 4.3.1's choice):

    - a client that has (or had) an address keeps it;
    - else the address it asks for, if it is in the range and free;
    - else the first free address of the range.

  An offer holds its address for OfferSeconds; an acknowledgment binds
  it for the lease. An address a client declined (another host has it)
  is kept from everyone for DeclinedSeconds. Leases are kept in memory
  only: after a restart clients that come back ask for their address
  again (INIT-REBOOT) and get it if it is still free.

  The range is the interface's network from host 100 to host 199 (or
  every host of a smaller network), never the server's own address.
  Times are milliseconds of the uptime clock. Pure, for the host tests.
}
unit NetworkService.DhcpAddressPool;

{$mode objfpc}
{$H+}

interface

uses
  NetworkService.DhcpMessages;

const
  OfferSeconds = 60;
  DeclinedSeconds = 600;
  DefaultLeaseSeconds = 3600;

type
  TPoolLeaseState = (PoolLeaseOffered, PoolLeaseBound, PoolLeaseDeclined);

  TPoolLease = record
    HardwareAddress: TEthernetAddress;
    Address: LongWord;
    State: TPoolLeaseState;
    ExpiresAt: QWord;
  end;

  TDhcpAddressPool = class
  private
    FServerAddress: LongWord;
    FFirst: LongWord;
    FLast: LongWord;
    FLeaseSeconds: LongWord;
    FLeases: array of TPoolLease;
    function FindByHardware(constref HardwareAddress: TEthernetAddress): Integer;
    function FindByAddress(Address: LongWord): Integer;
    function IsFree(Address: LongWord; constref HardwareAddress: TEthernetAddress; Now: QWord): Boolean;
    procedure Forget(Index: Integer);
    procedure Hold(constref HardwareAddress: TEthernetAddress; Address: LongWord; State: TPoolLeaseState;
      ExpiresAt: QWord);
  public
    { Addresses as numbers (the first byte highest). }
    constructor Create(ServerAddress, PrefixLength, LeaseSeconds: LongWord);
    function InRange(Address: LongWord): Boolean;
    { The address to offer the client (0: none left); held for a while. }
    function Offer(constref HardwareAddress: TEthernetAddress; Requested: LongWord; Now: QWord): LongWord;
    { The client takes Address (a REQUEST): False if it may not have it. }
    function Acknowledge(constref HardwareAddress: TEthernetAddress; Address: LongWord; Now: QWord): Boolean;
    procedure Release(constref HardwareAddress: TEthernetAddress; Address: LongWord);
    procedure Decline(constref HardwareAddress: TEthernetAddress; Address: LongWord; Now: QWord);
    { Forgets what ran out. }
    procedure Expire(Now: QWord);
    function BoundCount(Now: QWord): Integer;
    property First: LongWord read FFirst;
    property Last: LongWord read FLast;
    property LeaseSeconds: LongWord read FLeaseSeconds;
  end;

{ The range of a server at ServerAddress/PrefixLength: hosts 100-199 of
  its network, or every host of a network too small for that. False if
  the network has no room for clients. }
function DefaultDhcpRange(ServerAddress, PrefixLength: LongWord; out First, Last: LongWord): Boolean;

implementation

const
  MillisecondsPerSecond = 1000;

function DefaultDhcpRange(ServerAddress, PrefixLength: LongWord; out First, Last: LongWord): Boolean;
var
  Mask: LongWord;
  Network: LongWord;
  Broadcast: LongWord;
begin
  First := 0;
  Last := 0;
  if (PrefixLength = 0) or (PrefixLength > 30) then
    Exit(False);
  Mask := LongWord($FFFFFFFF shl (32 - PrefixLength));
  Network := ServerAddress and Mask;
  Broadcast := Network or not Mask;
  if Broadcast - Network > 200 then
  begin
    First := Network + 100;
    Last := Network + 199;
  end
  else
  begin
    First := Network + 1;
    Last := Broadcast - 1;
  end;
  Result := Last > First;
end;

function SameHardware(constref First, Second: TEthernetAddress): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

constructor TDhcpAddressPool.Create(ServerAddress, PrefixLength, LeaseSeconds: LongWord);
begin
  inherited Create;
  FServerAddress := ServerAddress;
  FLeaseSeconds := LeaseSeconds;
  if FLeaseSeconds = 0 then
    FLeaseSeconds := DefaultLeaseSeconds;
  DefaultDhcpRange(ServerAddress, PrefixLength, FFirst, FLast);
end;

function TDhcpAddressPool.InRange(Address: LongWord): Boolean;
begin
  Result := (Address >= FFirst) and (Address <= FLast) and (Address <> FServerAddress) and (FFirst <> 0);
end;

function TDhcpAddressPool.FindByHardware(constref HardwareAddress: TEthernetAddress): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FLeases) do
    if (FLeases[Index].State <> PoolLeaseDeclined) and SameHardware(FLeases[Index].HardwareAddress, HardwareAddress) then
      Exit(Index);
  Result := -1;
end;

function TDhcpAddressPool.FindByAddress(Address: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FLeases) do
    if FLeases[Index].Address = Address then
      Exit(Index);
  Result := -1;
end;

procedure TDhcpAddressPool.Forget(Index: Integer);
begin
  FLeases[Index] := FLeases[High(FLeases)];
  SetLength(FLeases, Length(FLeases) - 1);
end;

function TDhcpAddressPool.IsFree(Address: LongWord; constref HardwareAddress: TEthernetAddress; Now: QWord): Boolean;
var
  Index: Integer;
begin
  if not InRange(Address) then
    Exit(False);
  Index := FindByAddress(Address);
  Result := (Index < 0) or (FLeases[Index].ExpiresAt <= Now) or
    ((FLeases[Index].State <> PoolLeaseDeclined) and SameHardware(FLeases[Index].HardwareAddress, HardwareAddress));
end;

procedure TDhcpAddressPool.Hold(constref HardwareAddress: TEthernetAddress; Address: LongWord;
  State: TPoolLeaseState; ExpiresAt: QWord);
var
  Index: Integer;
begin
  { One lease a client, one client an address. }
  if State <> PoolLeaseDeclined then
  begin
    Index := FindByHardware(HardwareAddress);
    if (Index >= 0) and (FLeases[Index].Address <> Address) then
      Forget(Index);
  end;
  Index := FindByAddress(Address);
  if Index < 0 then
  begin
    SetLength(FLeases, Length(FLeases) + 1);
    Index := High(FLeases);
  end;
  FLeases[Index].HardwareAddress := HardwareAddress;
  FLeases[Index].Address := Address;
  FLeases[Index].State := State;
  FLeases[Index].ExpiresAt := ExpiresAt;
end;

function TDhcpAddressPool.Offer(constref HardwareAddress: TEthernetAddress; Requested: LongWord;
  Now: QWord): LongWord;
var
  Index: Integer;
  Candidate: LongWord;
begin
  Result := 0;
  Index := FindByHardware(HardwareAddress);
  if (Index >= 0) and InRange(FLeases[Index].Address) then
    Result := FLeases[Index].Address
  else if (Requested <> 0) and IsFree(Requested, HardwareAddress, Now) then
    Result := Requested
  else if FFirst <> 0 then
  begin
    Candidate := FFirst;
    while Candidate <= FLast do
    begin
      if IsFree(Candidate, HardwareAddress, Now) then
      begin
        Result := Candidate;
        Break;
      end;
      Inc(Candidate);
    end;
  end;
  if Result = 0 then
    Exit;
  Index := FindByHardware(HardwareAddress);
  if (Index >= 0) and (FLeases[Index].Address = Result) and (FLeases[Index].State = PoolLeaseBound) and
     (FLeases[Index].ExpiresAt > Now) then
    Exit;
  Hold(HardwareAddress, Result, PoolLeaseOffered, Now + OfferSeconds * MillisecondsPerSecond);
end;

function TDhcpAddressPool.Acknowledge(constref HardwareAddress: TEthernetAddress; Address: LongWord;
  Now: QWord): Boolean;
begin
  if not IsFree(Address, HardwareAddress, Now) then
    Exit(False);
  Hold(HardwareAddress, Address, PoolLeaseBound, Now + QWord(FLeaseSeconds) * MillisecondsPerSecond);
  Result := True;
end;

procedure TDhcpAddressPool.Release(constref HardwareAddress: TEthernetAddress; Address: LongWord);
var
  Index: Integer;
begin
  Index := FindByAddress(Address);
  if (Index >= 0) and (FLeases[Index].State <> PoolLeaseDeclined) and
     SameHardware(FLeases[Index].HardwareAddress, HardwareAddress) then
    Forget(Index);
end;

procedure TDhcpAddressPool.Decline(constref HardwareAddress: TEthernetAddress; Address: LongWord; Now: QWord);
var
  Index: Integer;
begin
  Index := FindByAddress(Address);
  if (Index >= 0) and not SameHardware(FLeases[Index].HardwareAddress, HardwareAddress) and
     (FLeases[Index].ExpiresAt > Now) then
    Exit;
  if InRange(Address) then
    Hold(HardwareAddress, Address, PoolLeaseDeclined, Now + DeclinedSeconds * MillisecondsPerSecond);
end;

procedure TDhcpAddressPool.Expire(Now: QWord);
var
  Index: Integer;
begin
  Index := High(FLeases);
  while Index >= 0 do
  begin
    if FLeases[Index].ExpiresAt <= Now then
      Forget(Index);
    Dec(Index);
  end;
end;

function TDhcpAddressPool.BoundCount(Now: QWord): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(FLeases) do
    if (FLeases[Index].State = PoolLeaseBound) and (FLeases[Index].ExpiresAt > Now) then
      Inc(Result);
end;

end.
