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
  The SDIO bus (Linux 7.3.7's drivers/mmc/core/sdio_bus.c): function
  drivers registered with their sdio_device_id tables, each function
  of a card that came up offered to them in order (sdio_add_func,
  sdio_bus_match: class, vendor and device, SDIO_ANY_ID matching
  anything), its device tree node the host's child whose reg is the
  function's number (sdio_set_of_node), and taken away again before
  the card goes (sdio_remove_func, the driver's remove).

  With the host's device node (a real machine) each function is a
  function sub-node of it ("mmc.sdio", Io.SubFunctions) carrying its
  class, vendor and device, as Linux's SDIO bus makes a device with
  the modalias "sdio:cCCvVVVVdDDDD": the module loader loads the driver
  whose rules name it (brcmfmac's sdio:v02D0dA9BF...), and the device
  manager binds the node to the driver's sub-function driver
  (SdioFunctionNodeMatches, BindSdioFunctionNode), which probes it.
  Without a node (the host tests) the functions are offered to the
  registered drivers directly.

  Drivers are called at passive level with the host not claimed; they
  claim it (ClaimMmcHost) around their I/O, as sdio_claim_host has it.
}
unit Drivers.Mmc.SdioBus;

{$mode objfpc}

interface

uses
  Io.DeviceMatching,
  Io.DeviceNodes,
  Drivers.Mmc.Sdio;

const
  SdioAnyId = $FFFF;
  SdioAnyClass = $FF;
  MaximumSdioDrivers = 4;

type
  PSdioDeviceId = ^TSdioDeviceId;
  TSdioDeviceId = record
    InterfaceClass: Byte;
    Vendor: Word;
    Device: Word;
    DriverData: PtrUInt;
  end;

  PSdioDriver = ^TSdioDriver;
  TSdioDriver = record
    Name: PChar;
    { Ends with an entry of vendor 0. }
    Ids: PSdioDeviceId;
    { The function matched Id: True if the driver took it. }
    Probe: function(Func: PSdioFunction; Id: PSdioDeviceId): Boolean;
    Remove: procedure(Func: PSdioFunction);
  end;

{ A driver's functions offered to it, those of cards already present
  too. }
procedure RegisterSdioDriver(Driver: PSdioDriver);
{ The functions it took removed from it, and the driver forgotten. }
procedure UnregisterSdioDriver(Driver: PSdioDriver);
{ The card's functions offered to the drivers (the host released);
  HostTreeNode the host's node (-1: none). How many were taken. }
function AddSdioCard(Card: PSdioCard; HostTreeNode: LongInt; HostNode: PDeviceNode): Integer;
{ Each bound function's remove, last function first. }
procedure RemoveSdioCard(Card: PSdioCard);
{ For a function driver's sub-function driver: the device manager's
  matches of Ids (Matches has room for Capacity entries, the end
  included), and the bind and unbind of the node it starts and
  removes. }
procedure SdioFunctionNodeMatches(Ids: PSdioDeviceId; Matches: PDeviceMatch; Capacity: Integer);
function BindSdioFunctionNode(Node: PDeviceNode; Driver: PSdioDriver): Boolean;
procedure UnbindSdioFunctionNode(Node: PDeviceNode);
{ The id a function matches in Ids, or nil (sdio_match_one). }
function MatchSdioFunction(Func: PSdioFunction; Ids: PSdioDeviceId): PSdioDeviceId;

implementation

uses
  Runtime.Memory,
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Io.DeviceManager,
  Debug.Output;

const
  MaximumSdioCards = 4;

var
  Drivers: array[0..MaximumSdioDrivers - 1] of PSdioDriver;
  DriverCount: Integer;
  { The cards present, for a driver that registers after them (a module
    loaded later: the bus's driver_register probes the devices there). }
  Cards: array[0..MaximumSdioCards - 1] of PSdioCard;

function ProbeFunction(Func: PSdioFunction; Driver: PSdioDriver): Boolean;
var
  Id: PSdioDeviceId;
begin
  Result := False;
  { A function with a node is the device manager's to bind. }
  if (Func^.Driver <> nil) or (Func^.Node <> nil) then
    Exit;
  Id := MatchSdioFunction(Func, Driver^.Ids);
  if (Id <> nil) and Driver^.Probe(Func, Id) then
  begin
    Func^.Driver := Driver;
    Result := True;
  end;
end;

procedure RegisterSdioDriver(Driver: PSdioDriver);
var
  CardIndex, Index: Integer;
begin
  if DriverCount >= MaximumSdioDrivers then
    Exit;
  Drivers[DriverCount] := Driver;
  Inc(DriverCount);
  for CardIndex := 0 to MaximumSdioCards - 1 do
    if Cards[CardIndex] <> nil then
      for Index := 1 to Cards[CardIndex]^.FunctionCount do
        ProbeFunction(@Cards[CardIndex]^.Functions[Index], Driver);
end;

procedure UnregisterSdioDriver(Driver: PSdioDriver);
var
  CardIndex, Index, Slot: Integer;
  Func: PSdioFunction;
begin
  for CardIndex := 0 to MaximumSdioCards - 1 do
    if Cards[CardIndex] <> nil then
      for Index := Cards[CardIndex]^.FunctionCount downto 1 do
      begin
        Func := @Cards[CardIndex]^.Functions[Index];
        if Func^.Driver = Driver then
        begin
          if Assigned(Driver^.Remove) then
            Driver^.Remove(Func);
          Func^.Driver := nil;
        end;
      end;
  for Slot := 0 to DriverCount - 1 do
    if Drivers[Slot] = Driver then
    begin
      Drivers[Slot] := Drivers[DriverCount - 1];
      Dec(DriverCount);
      Break;
    end;
end;

function MatchSdioFunction(Func: PSdioFunction; Ids: PSdioDeviceId): PSdioDeviceId;
begin
  Result := nil;
  if Ids = nil then
    Exit;
  while Ids^.Vendor <> 0 do
  begin
    if ((Ids^.InterfaceClass = SdioAnyClass) or (Ids^.InterfaceClass = Func^.InterfaceClass)) and
       ((Ids^.Vendor = SdioAnyId) or (Ids^.Vendor = Func^.Vendor)) and
       ((Ids^.Device = SdioAnyId) or (Ids^.Device = Func^.Device)) then
      Exit(Ids);
    Inc(Ids);
  end;
end;

{ sdio_set_of_node: the child whose reg is the function's number. }
function FunctionTreeNode(HostTreeNode: LongInt; Number: Byte): LongInt;
var
  Tree: PDeviceTree;
  Child: LongInt;
  Reg: LongWord;
begin
  Result := -1;
  Tree := SystemDeviceTree;
  if (Tree = nil) or (HostTreeNode < 0) then
    Exit;
  Child := FirstChildNode(Tree^, HostTreeNode);
  while Child <> NoNode do
  begin
    if ReadCellProperty(Tree^, Child, 'reg', Reg) and (Reg = Number) then
      Exit(Child);
    Child := NextSiblingNode(Tree^, Child);
  end;
end;

function AddSdioCard(Card: PSdioCard; HostTreeNode: LongInt; HostNode: PDeviceNode): Integer;
var
  Index: Integer;
  DriverIndex: Integer;
  Func: PSdioFunction;
  Identity: TSubFunctionIdentity;
  Instance: array[0..7] of Char;
begin
  Result := 0;
  for Index := 1 to Card^.FunctionCount do
  begin
    Func := @Card^.Functions[Index];
    Func^.TreeNode := FunctionTreeNode(HostTreeNode, Index);
    Func^.Driver := nil;
    Func^.Node := nil;
    DebugBeginMessage;
    DebugWriteTag('mmc');
    DebugWrite('SDIO function ');
    DebugWriteDecimal(Index);
    DebugWrite(': ');
    DebugWriteHex(Func^.Vendor, 4);
    DebugWrite(':');
    DebugWriteHex(Func^.Device, 4);
    DebugWrite(' class ');
    DebugWriteDecimal(Func^.InterfaceClass);
    DebugWrite(', blocks of ');
    DebugWriteDecimal(Func^.MaximumBlockSize);
    DebugWriteLine(' at most');
    DebugEndMessage;
    if HostNode <> nil then
    begin
      ZeroMemory(@Identity, SizeOf(Identity));
      MoveMemory(@Identity.Name[0], PChar(SdioFunctionName), Length(SdioFunctionName));
      Identity.HasCodecIdentity := True;
      Identity.VendorId := Func^.Vendor;
      Identity.DeviceId := Func^.Device;
      Identity.FunctionType := Func^.InterfaceClass;
      Instance := 'func0';
      Instance[4] := Char(Ord('0') + Index);
      Func^.Node := CreateSubFunctionNode(HostNode, @Instance[0], Identity, 'SDIO function', Func);
      if Func^.Node <> nil then
      begin
        { Bound once a driver for it is there (now, or when its module
          has loaded). }
        Inc(Result);
        Continue;
      end;
    end;
    for DriverIndex := 0 to DriverCount - 1 do
      if ProbeFunction(Func, Drivers[DriverIndex]) then
      begin
        Inc(Result);
        Break;
      end;
  end;
  for Index := 0 to MaximumSdioCards - 1 do
    if Cards[Index] = nil then
    begin
      Cards[Index] := Card;
      Break;
    end;
end;

procedure SdioFunctionNodeMatches(Ids: PSdioDeviceId; Matches: PDeviceMatch; Capacity: Integer);
var
  Count: Integer;
  Vendor, Device: LongWord;
begin
  Count := 0;
  while (Ids <> nil) and (Ids^.Vendor <> 0) and (Count < Capacity - 1) do
  begin
    Vendor := Ids^.Vendor;
    if Vendor = SdioAnyId then
      Vendor := MatchAny;
    Device := Ids^.Device;
    if Device = SdioAnyId then
      Device := MatchAny;
    Matches[Count] := SdioFunctionMatch(Vendor, Device, nil);
    Inc(Count);
    Inc(Ids);
  end;
  Matches[Count] := EndOfMatches;
end;

function BindSdioFunctionNode(Node: PDeviceNode; Driver: PSdioDriver): Boolean;
var
  Func: PSdioFunction;
  Id: PSdioDeviceId;
begin
  Result := False;
  Func := PSdioFunction(SubFunctionInterface(Node));
  if (Func = nil) or (Func^.Driver <> nil) then
    Exit;
  Id := MatchSdioFunction(Func, Driver^.Ids);
  if (Id <> nil) and Driver^.Probe(Func, Id) then
  begin
    Func^.Driver := Driver;
    Result := True;
  end;
end;

procedure UnbindSdioFunctionNode(Node: PDeviceNode);
var
  Func: PSdioFunction;
begin
  Func := PSdioFunction(SubFunctionInterface(Node));
  if (Func = nil) or (Func^.Driver = nil) then
    Exit;
  if Assigned(PSdioDriver(Func^.Driver)^.Remove) then
    PSdioDriver(Func^.Driver)^.Remove(Func);
  Func^.Driver := nil;
end;

procedure RemoveSdioCard(Card: PSdioCard);
var
  Index: Integer;
  Func: PSdioFunction;
begin
  for Index := 0 to MaximumSdioCards - 1 do
    if Cards[Index] = Card then
      Cards[Index] := nil;
  for Index := Card^.FunctionCount downto 1 do
  begin
    Func := @Card^.Functions[Index];
    if Func^.Driver <> nil then
    begin
      if Assigned(PSdioDriver(Func^.Driver)^.Remove) then
        PSdioDriver(Func^.Driver)^.Remove(Func);
      Func^.Driver := nil;
    end;
    { The card is gone, and its function's node with it (the interface
      first: the card's memory goes after this). }
    if Func^.Node <> nil then
    begin
      PDeviceNode(Func^.Node)^.BusDevice := nil;
      RemoveDeviceNode(PDeviceNode(Func^.Node));
      Func^.Node := nil;
    end;
  end;
end;

end.
