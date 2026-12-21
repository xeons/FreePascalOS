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
  The connection tracking table of address translation: one entry for
  each flow (TCP connection, UDP flow, ICMP echo identifier) that a host
  on a shared network began towards the outside.

  An entry holds the inside endpoint (the host's address and port), the
  remote endpoint and the outside endpoint the flow appears as (the
  uplink's address and the port chosen for it), the protocol's state,
  when it expires and what it carried. ICMP echo uses the identifier as
  both ports of the inside and outside endpoints, and 0 as the remote
  port (the reply's identifier is the outside one).

  Entries are found two ways, each through a hash table of chains:
    - by the inside endpoint (protocol, inside address and port), which
      gives a flow going out (with the remote endpoint) and the outside
      port an inside endpoint already has (endpoint-independent
      mapping, RFC 4787 REQ-1);
    - by the outside endpoint (protocol, outside address and port),
      which gives a reply coming in (with the remote endpoint: only the
      remote the flow went to may answer, RFC 4787 REQ-8's address and
      port dependent filtering) and who owns an outside port.
  Expired entries are removed by ExpireConnections; when the table is
  full the one closest to expiring gives way. The caller allocates the
  table (it is large) and serialises its use.
  Self-contained, so the host tests use it as it is.
}
unit Network.ConnectionTracking;

{$mode objfpc}
{$pointermath on}

interface

uses
  Network.TcpTracking;

const
  MaximumTrackedConnections = 2048;
  TrackingBucketCount = 1024;
  NoConnection = -1;
  NoExpiry = High(QWord);

type
  PTrackedConnection = ^TTrackedConnection;
  TTrackedConnection = record
    InUse: Boolean;
    { IP protocol number: 1 (ICMP), 6 (TCP) or 17 (UDP). }
    Protocol: Byte;
    { Some datagram came back from the remote endpoint. }
    SeenReply: Boolean;
    Tcp: TTcpTracking;
    InsideAddress: LongWord;
    InsidePort: Word;
    RemotePort: Word;
    RemoteAddress: LongWord;
    OutsideAddress: LongWord;
    OutsidePort: Word;
    { The caller's (which share made it). }
    Tag: LongWord;
    { In the caller's clock (nanoseconds). }
    ExpiresAt: QWord;
    PacketsOut: QWord;
    PacketsIn: QWord;
    NextByInside: Integer;
    NextByOutside: Integer;
  end;

  PConnectionTable = ^TConnectionTable;
  TConnectionTable = record
    Seed: LongWord;
    Count: Integer;
    Connections: array[0..MaximumTrackedConnections - 1] of TTrackedConnection;
    ByInside: array[0..TrackingBucketCount - 1] of Integer;
    ByOutside: array[0..TrackingBucketCount - 1] of Integer;
  end;

{ An empty table; Seed makes its hashes unpredictable. }
procedure InitializeConnectionTable(out Table: TConnectionTable; Seed: LongWord);
{ The flow from the inside endpoint to the remote one. }
function FindInsideConnection(constref Table: TConnectionTable; Protocol: Byte; InsideAddress: LongWord;
  InsidePort: Word; RemoteAddress: LongWord; RemotePort: Word): Integer;
{ The flow a datagram from the remote endpoint to the outside one
  belongs to. }
function FindOutsideConnection(constref Table: TConnectionTable; Protocol: Byte; RemoteAddress: LongWord;
  RemotePort: Word; OutsideAddress: LongWord; OutsidePort: Word): Integer;
{ A flow of the inside endpoint that appears as OutsideAddress (any
  remote), so a new flow of it can keep its outside port. }
function FindInsideMapping(constref Table: TConnectionTable; Protocol: Byte; InsideAddress: LongWord;
  InsidePort: Word; OutsideAddress: LongWord): Integer;
{ A flow that has the outside endpoint (any remote): who owns the port. }
function FindOutsidePortOwner(constref Table: TConnectionTable; Protocol: Byte; OutsideAddress: LongWord;
  OutsidePort: Word): Integer;
{ A new entry, expiring at ExpiresAt; NoConnection only if the table
  has no room even after expired entries went (Now) and the one closest
  to expiring gave way. }
function AddConnection(var Table: TConnectionTable; Protocol: Byte; InsideAddress: LongWord; InsidePort: Word;
  RemoteAddress: LongWord; RemotePort: Word; OutsideAddress: LongWord; OutsidePort: Word; Tag: LongWord;
  Now, ExpiresAt: QWord): Integer;
procedure RemoveConnection(var Table: TConnectionTable; Index: Integer);
{ Removes the entries that expired by Now; returns how many. }
function ExpireConnections(var Table: TConnectionTable; Now: QWord): Integer;
{ Removes every entry with Tag; returns how many. }
function RemoveTaggedConnections(var Table: TConnectionTable; Tag: LongWord): Integer;
{ How many entries have Tag. }
function CountTaggedConnections(constref Table: TConnectionTable; Tag: LongWord): Integer;
{ When the next entry expires (NoExpiry: none). }
function EarliestExpiry(constref Table: TConnectionTable): QWord;
{ A hash of an endpoint with the table's seed (also the start of a port
  search). }
function HashEndpoint(Seed: LongWord; Protocol: Byte; Address: LongWord; Port: Word): LongWord;

implementation

{ Clears Count bytes (the kernel's run time cannot zero a record by
  itself). }
procedure ClearBytes(Target: Pointer; Count: SizeUInt);
var
  Position: SizeUInt;
begin
  Position := 0;
  while Position < Count do
  begin
    PByte(Target)[Position] := 0;
    Inc(Position);
  end;
end;

{$push}{$Q-} { the mix multiplies modulo 2^64 }
function HashEndpoint(Seed: LongWord; Protocol: Byte; Address: LongWord; Port: Word): LongWord;
var
  Value: QWord;
begin
  { A multiply and xor-shift mix (as splitmix64's finaliser). }
  Value := (QWord(Address) shl 24) xor (QWord(Port) shl 8) xor Protocol xor (QWord(Seed) shl 32);
  Value := (Value xor (Value shr 30)) * QWord($BF58476D1CE4E5B9);
  Value := (Value xor (Value shr 27)) * QWord($94D049BB133111EB);
  Value := Value xor (Value shr 31);
  Result := LongWord(Value) xor LongWord(Value shr 32);
end;
{$pop}

function Bucket(Seed: LongWord; Protocol: Byte; Address: LongWord; Port: Word): Integer;
begin
  Result := Integer(HashEndpoint(Seed, Protocol, Address, Port) mod TrackingBucketCount);
end;

procedure InitializeConnectionTable(out Table: TConnectionTable; Seed: LongWord);
var
  Index: Integer;
begin
  Table.Seed := Seed;
  Table.Count := 0;
  for Index := 0 to MaximumTrackedConnections - 1 do
  begin
    ClearBytes(@Table.Connections[Index], SizeOf(TTrackedConnection));
    Table.Connections[Index].NextByInside := NoConnection;
    Table.Connections[Index].NextByOutside := NoConnection;
  end;
  for Index := 0 to TrackingBucketCount - 1 do
  begin
    Table.ByInside[Index] := NoConnection;
    Table.ByOutside[Index] := NoConnection;
  end;
end;

function FindInsideConnection(constref Table: TConnectionTable; Protocol: Byte; InsideAddress: LongWord;
  InsidePort: Word; RemoteAddress: LongWord; RemotePort: Word): Integer;
var
  Entry: PTrackedConnection;
begin
  Result := Table.ByInside[Bucket(Table.Seed, Protocol, InsideAddress, InsidePort)];
  while Result <> NoConnection do
  begin
    Entry := @Table.Connections[Result];
    if (Entry^.Protocol = Protocol) and (Entry^.InsideAddress = InsideAddress) and
       (Entry^.InsidePort = InsidePort) and (Entry^.RemoteAddress = RemoteAddress) and
       (Entry^.RemotePort = RemotePort) then
      Exit;
    Result := Entry^.NextByInside;
  end;
end;

function FindOutsideConnection(constref Table: TConnectionTable; Protocol: Byte; RemoteAddress: LongWord;
  RemotePort: Word; OutsideAddress: LongWord; OutsidePort: Word): Integer;
var
  Entry: PTrackedConnection;
begin
  Result := Table.ByOutside[Bucket(Table.Seed, Protocol, OutsideAddress, OutsidePort)];
  while Result <> NoConnection do
  begin
    Entry := @Table.Connections[Result];
    if (Entry^.Protocol = Protocol) and (Entry^.OutsideAddress = OutsideAddress) and
       (Entry^.OutsidePort = OutsidePort) and (Entry^.RemoteAddress = RemoteAddress) and
       (Entry^.RemotePort = RemotePort) then
      Exit;
    Result := Entry^.NextByOutside;
  end;
end;

function FindInsideMapping(constref Table: TConnectionTable; Protocol: Byte; InsideAddress: LongWord;
  InsidePort: Word; OutsideAddress: LongWord): Integer;
var
  Entry: PTrackedConnection;
begin
  Result := Table.ByInside[Bucket(Table.Seed, Protocol, InsideAddress, InsidePort)];
  while Result <> NoConnection do
  begin
    Entry := @Table.Connections[Result];
    if (Entry^.Protocol = Protocol) and (Entry^.InsideAddress = InsideAddress) and
       (Entry^.InsidePort = InsidePort) and (Entry^.OutsideAddress = OutsideAddress) then
      Exit;
    Result := Entry^.NextByInside;
  end;
end;

function FindOutsidePortOwner(constref Table: TConnectionTable; Protocol: Byte; OutsideAddress: LongWord;
  OutsidePort: Word): Integer;
var
  Entry: PTrackedConnection;
begin
  Result := Table.ByOutside[Bucket(Table.Seed, Protocol, OutsideAddress, OutsidePort)];
  while Result <> NoConnection do
  begin
    Entry := @Table.Connections[Result];
    if (Entry^.Protocol = Protocol) and (Entry^.OutsideAddress = OutsideAddress) and
       (Entry^.OutsidePort = OutsidePort) then
      Exit;
    Result := Entry^.NextByOutside;
  end;
end;

{ Takes the entry out of the chain starting at Head (by inside or by
  outside). }
procedure Unlink(var Table: TConnectionTable; var Head: Integer; Index: Integer; ByInside: Boolean);
var
  Current: Integer;
  Previous: Integer;
  Next: Integer;
begin
  Previous := NoConnection;
  Current := Head;
  while Current <> NoConnection do
  begin
    if ByInside then
      Next := Table.Connections[Current].NextByInside
    else
      Next := Table.Connections[Current].NextByOutside;
    if Current = Index then
    begin
      if Previous = NoConnection then
        Head := Next
      else if ByInside then
        Table.Connections[Previous].NextByInside := Next
      else
        Table.Connections[Previous].NextByOutside := Next;
      Exit;
    end;
    Previous := Current;
    Current := Next;
  end;
end;

procedure RemoveConnection(var Table: TConnectionTable; Index: Integer);
var
  Entry: PTrackedConnection;
begin
  if (Index < 0) or (Index >= MaximumTrackedConnections) or not Table.Connections[Index].InUse then
    Exit;
  Entry := @Table.Connections[Index];
  Unlink(Table, Table.ByInside[Bucket(Table.Seed, Entry^.Protocol, Entry^.InsideAddress, Entry^.InsidePort)],
    Index, True);
  Unlink(Table, Table.ByOutside[Bucket(Table.Seed, Entry^.Protocol, Entry^.OutsideAddress, Entry^.OutsidePort)],
    Index, False);
  ClearBytes(Entry, SizeOf(TTrackedConnection));
  Entry^.NextByInside := NoConnection;
  Entry^.NextByOutside := NoConnection;
  Dec(Table.Count);
end;

function ExpireConnections(var Table: TConnectionTable; Now: QWord): Integer;
var
  Index: Integer;
begin
  Result := 0;
  if Table.Count = 0 then
    Exit;
  for Index := 0 to MaximumTrackedConnections - 1 do
    if Table.Connections[Index].InUse and (Table.Connections[Index].ExpiresAt <= Now) then
    begin
      RemoveConnection(Table, Index);
      Inc(Result);
    end;
end;

function RemoveTaggedConnections(var Table: TConnectionTable; Tag: LongWord): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to MaximumTrackedConnections - 1 do
    if Table.Connections[Index].InUse and (Table.Connections[Index].Tag = Tag) then
    begin
      RemoveConnection(Table, Index);
      Inc(Result);
    end;
end;

function CountTaggedConnections(constref Table: TConnectionTable; Tag: LongWord): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to MaximumTrackedConnections - 1 do
    if Table.Connections[Index].InUse and (Table.Connections[Index].Tag = Tag) then
      Inc(Result);
end;

function EarliestExpiry(constref Table: TConnectionTable): QWord;
var
  Index: Integer;
begin
  Result := NoExpiry;
  if Table.Count = 0 then
    Exit;
  for Index := 0 to MaximumTrackedConnections - 1 do
    if Table.Connections[Index].InUse and (Table.Connections[Index].ExpiresAt < Result) then
      Result := Table.Connections[Index].ExpiresAt;
end;

function FreeSlot(constref Table: TConnectionTable): Integer;
var
  Index: Integer;
begin
  for Index := 0 to MaximumTrackedConnections - 1 do
    if not Table.Connections[Index].InUse then
      Exit(Index);
  Result := NoConnection;
end;

function ClosestToExpiring(constref Table: TConnectionTable): Integer;
var
  Index: Integer;
begin
  Result := NoConnection;
  for Index := 0 to MaximumTrackedConnections - 1 do
    if Table.Connections[Index].InUse and
       ((Result = NoConnection) or (Table.Connections[Index].ExpiresAt < Table.Connections[Result].ExpiresAt)) then
      Result := Index;
end;

function AddConnection(var Table: TConnectionTable; Protocol: Byte; InsideAddress: LongWord; InsidePort: Word;
  RemoteAddress: LongWord; RemotePort: Word; OutsideAddress: LongWord; OutsidePort: Word; Tag: LongWord;
  Now, ExpiresAt: QWord): Integer;
var
  Entry: PTrackedConnection;
  InsideBucket: Integer;
  OutsideBucket: Integer;
begin
  if Table.Count >= MaximumTrackedConnections then
  begin
    ExpireConnections(Table, Now);
    if Table.Count >= MaximumTrackedConnections then
      RemoveConnection(Table, ClosestToExpiring(Table));
  end;
  Result := FreeSlot(Table);
  if Result = NoConnection then
    Exit;
  Entry := @Table.Connections[Result];
  ClearBytes(Entry, SizeOf(TTrackedConnection));
  Entry^.InUse := True;
  Entry^.Protocol := Protocol;
  Entry^.InsideAddress := InsideAddress;
  Entry^.InsidePort := InsidePort;
  Entry^.RemoteAddress := RemoteAddress;
  Entry^.RemotePort := RemotePort;
  Entry^.OutsideAddress := OutsideAddress;
  Entry^.OutsidePort := OutsidePort;
  Entry^.Tag := Tag;
  Entry^.ExpiresAt := ExpiresAt;
  InsideBucket := Bucket(Table.Seed, Protocol, InsideAddress, InsidePort);
  OutsideBucket := Bucket(Table.Seed, Protocol, OutsideAddress, OutsidePort);
  Entry^.NextByInside := Table.ByInside[InsideBucket];
  Table.ByInside[InsideBucket] := Result;
  Entry^.NextByOutside := Table.ByOutside[OutsideBucket];
  Table.ByOutside[OutsideBucket] := Result;
  Inc(Table.Count);
end;

end.
