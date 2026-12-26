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
  The connectors of an MST topology, as Linux 7.3.7's
  drm_dp_mst_topology.c (MIT) makes and removes them: every output port
  (not an input) of a branch in the topology has a connector
  (drm_dp_mst_port_add_connector, from the link address and from a
  CONNECTION_STATUS_NOTIFY), named by its path property
  (build_mst_prop_path: "mst:<the DP connector's id>-<the RAD's ports>-
  <the port>"), and the connector goes when its port leaves the
  topology. A connector's status is drm_dp_mst_detect_port's: nothing
  without DDPS, a sink (and a branch without sideband messages)
  connected, a legacy converter connected while its LDPS is set.

  The table is synced from the manager after each probe or up request
  (DpMstSyncConnectors); the GPU driver binds each entry to one of its
  KMS connectors. Plain Pascal: make dp-mst-test checks it on the model
  hub.
}
unit Graphics.DpMstConnectors;

{$mode objfpc}

interface

uses
  Graphics.DpMstMessages,
  Graphics.DpMstTopology;

const
  DpMstMaximumConnectors = 16;
  DpMstPathBytes = 48;

type
  TDpMstConnector = record
    InUse: Boolean;
    { The port: its branch's place (lct and RAD) and number. }
    Lct: Byte;
    Rad: array[0..7] of Byte;
    PortNumber: Byte;
    { The branch's index now (it can change across a prune). }
    Branch: LongInt;
    Path: array[0..DpMstPathBytes - 1] of Char;
    Connected: Boolean;
    { The owner's: the KMS connector bound to it, or -1. }
    Slot: LongInt;
  end;
  PDpMstConnector = ^TDpMstConnector;

  TDpMstConnectorTable = record
    BaseConnectorId: LongWord;
    Count: LongInt;
    Entries: array[0..DpMstMaximumConnectors - 1] of TDpMstConnector;
  end;

procedure InitializeDpMstConnectors(out Table: TDpMstConnectorTable; BaseConnectorId: LongWord);
{ build_mst_prop_path. }
procedure DpMstBuildPath(BaseConnectorId: LongWord; Lct: Byte; constref Rad: array of Byte; PortNumber: Byte;
  out Path: array of Char);
{ drm_dp_mst_detect_port. }
function DpMstPortConnected(Port: PDpMstPort): Boolean;
{ The table made to follow the topology: entries for new output ports
  added (Added counts them), entries whose port left removed (their
  Slot given in Removed, Count of them in RemovedCount), statuses
  refreshed. True when anything changed. }
function DpMstSyncConnectors(Manager: PDpMstManager; var Table: TDpMstConnectorTable; out Added: LongInt;
  out Removed: array of LongInt; out RemovedCount: LongInt): Boolean;
{ Every entry gone (MST off); their slots in Removed. }
procedure DpMstDropConnectors(var Table: TDpMstConnectorTable; out Removed: array of LongInt;
  out RemovedCount: LongInt);

implementation

uses
  Runtime.Memory;

procedure InitializeDpMstConnectors(out Table: TDpMstConnectorTable; BaseConnectorId: LongWord);
var
  Index: LongInt;
begin
  ZeroMemory(@Table, SizeOf(Table));
  Table.BaseConnectorId := BaseConnectorId;
  for Index := 0 to DpMstMaximumConnectors - 1 do
    Table.Entries[Index].Slot := -1;
end;

procedure Append(var Path: array of Char; var Length: LongInt; Value: LongWord);
var
  Digits: array[0..9] of Char;
  Count: LongInt;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while (Count > 0) and (Length < High(Path)) do
  begin
    Dec(Count);
    Path[Length] := Digits[Count];
    Inc(Length);
  end;
end;

procedure AppendText(var Path: array of Char; var Length: LongInt; const Text: string);
var
  Index: LongInt;
begin
  for Index := 1 to System.Length(Text) do
    if Length < High(Path) then
    begin
      Path[Length] := Text[Index];
      Inc(Length);
    end;
end;

procedure DpMstBuildPath(BaseConnectorId: LongWord; Lct: Byte; constref Rad: array of Byte; PortNumber: Byte;
  out Path: array of Char);
var
  Length: LongInt;
  Index: LongInt;
  Shift: LongWord;
begin
  ZeroMemory(@Path[0], System.Length(Path));
  Length := 0;
  AppendText(Path, Length, 'mst:');
  Append(Path, Length, BaseConnectorId);
  Index := 0;
  while Index < LongInt(Lct) - 1 do
  begin
    if (Index mod 2) <> 0 then
      Shift := 0
    else
      Shift := 4;
    AppendText(Path, Length, '-');
    Append(Path, Length, (Rad[Index div 2] shr Shift) and $F);
    Inc(Index);
  end;
  AppendText(Path, Length, '-');
  Append(Path, Length, PortNumber);
end;

function DpMstPortConnected(Port: PDpMstPort): Boolean;
begin
  Result := False;
  if (Port = nil) or not Port^.InUse or not Port^.DisplayPortPlugged then
    Exit;
  case Port^.PeerDeviceType of
    DpPeerDeviceMstBranching:
      Result := not Port^.MessageCapable;
    DpPeerDeviceSstSink:
      Result := True;
    DpPeerDeviceDpLegacyConverter:
      Result := Port^.LegacyPlugged;
  end;
end;

function RadNibble(constref Rad: array of Byte; Index: LongInt): Byte;
begin
  if (Index mod 2) <> 0 then
    Result := Rad[Index div 2] and $F
  else
    Result := Rad[Index div 2] shr 4;
end;

{ The same port: lct, the RAD's lct - 1 port numbers, the port number. }
function SamePlace(constref Entry: TDpMstConnector; constref Branch: TDpMstBranch; PortNumber: Byte): Boolean;
var
  Index: LongInt;
begin
  Result := (Entry.Lct = Branch.Lct) and (Entry.PortNumber = PortNumber);
  if not Result then
    Exit;
  Index := 0;
  while Index < LongInt(Branch.Lct) - 1 do
  begin
    if RadNibble(Entry.Rad, Index) <> RadNibble(Branch.Rad, Index) then
      Exit(False);
    Inc(Index);
  end;
end;

function DpMstSyncConnectors(Manager: PDpMstManager; var Table: TDpMstConnectorTable; out Added: LongInt;
  out Removed: array of LongInt; out RemovedCount: LongInt): Boolean;
var
  Seen: array[0..DpMstMaximumConnectors - 1] of Boolean;
  BranchIndex: LongInt;
  PortIndex: LongInt;
  Entry: LongInt;
  Found: LongInt;
  Port: PDpMstPort;
  Branch: PDpMstBranch;
  Connected: Boolean;
begin
  Result := False;
  Added := 0;
  RemovedCount := 0;
  for Entry := 0 to DpMstMaximumConnectors - 1 do
    Seen[Entry] := False;
  if Manager^.MstState then
    for BranchIndex := 0 to DpMstMaximumBranches - 1 do
    begin
      Branch := @Manager^.Branches[BranchIndex];
      if not Branch^.InUse then
        Continue;
      for PortIndex := 0 to DpMstMaximumPorts - 1 do
      begin
        Port := @Branch^.Ports[PortIndex];
        if not Port^.InUse or Port^.Input then
          Continue;
        Found := -1;
        for Entry := 0 to DpMstMaximumConnectors - 1 do
          if Table.Entries[Entry].InUse and SamePlace(Table.Entries[Entry], Branch^, Port^.PortNumber) then
          begin
            Found := Entry;
            Break;
          end;
        if Found < 0 then
        begin
          for Entry := 0 to DpMstMaximumConnectors - 1 do
            if not Table.Entries[Entry].InUse then
            begin
              Found := Entry;
              Break;
            end;
          if Found < 0 then
            Continue;
          ZeroMemory(@Table.Entries[Found], SizeOf(TDpMstConnector));
          Table.Entries[Found].InUse := True;
          Table.Entries[Found].Slot := -1;
          Table.Entries[Found].Lct := Branch^.Lct;
          Move(Branch^.Rad[0], Table.Entries[Found].Rad[0], SizeOf(Branch^.Rad));
          Table.Entries[Found].PortNumber := Port^.PortNumber;
          DpMstBuildPath(Table.BaseConnectorId, Branch^.Lct, Branch^.Rad, Port^.PortNumber,
            Table.Entries[Found].Path);
          Inc(Table.Count);
          Inc(Added);
          Result := True;
        end;
        Seen[Found] := True;
        Table.Entries[Found].Branch := BranchIndex;
        Connected := DpMstPortConnected(Port);
        if Connected <> Table.Entries[Found].Connected then
        begin
          Table.Entries[Found].Connected := Connected;
          Result := True;
        end;
      end;
    end;
  for Entry := 0 to DpMstMaximumConnectors - 1 do
    if Table.Entries[Entry].InUse and not Seen[Entry] then
    begin
      if RemovedCount <= High(Removed) then
      begin
        Removed[RemovedCount] := Table.Entries[Entry].Slot;
        Inc(RemovedCount);
      end;
      Table.Entries[Entry].InUse := False;
      Table.Entries[Entry].Slot := -1;
      Dec(Table.Count);
      Result := True;
    end;
end;

procedure DpMstDropConnectors(var Table: TDpMstConnectorTable; out Removed: array of LongInt;
  out RemovedCount: LongInt);
var
  Entry: LongInt;
begin
  RemovedCount := 0;
  for Entry := 0 to DpMstMaximumConnectors - 1 do
    if Table.Entries[Entry].InUse then
    begin
      if RemovedCount <= High(Removed) then
      begin
        Removed[RemovedCount] := Table.Entries[Entry].Slot;
        Inc(RemovedCount);
      end;
      Table.Entries[Entry].InUse := False;
      Table.Entries[Entry].Slot := -1;
    end;
  Table.Count := 0;
end;

end.
