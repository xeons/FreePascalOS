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

  Drivers are called at passive level with the host not claimed; they
  claim it (ClaimMmcHost) around their I/O, as sdio_claim_host has it.
}
unit Drivers.Mmc.SdioBus;

{$mode objfpc}

interface

uses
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

procedure RegisterSdioDriver(Driver: PSdioDriver);
{ The card's functions offered to the drivers (the host released);
  HostTreeNode the host's node (-1: none). How many were taken. }
function AddSdioCard(Card: PSdioCard; HostTreeNode: LongInt): Integer;
{ Each bound function's remove, last function first. }
procedure RemoveSdioCard(Card: PSdioCard);
{ The id a function matches in Ids, or nil (sdio_match_one). }
function MatchSdioFunction(Func: PSdioFunction; Ids: PSdioDeviceId): PSdioDeviceId;

implementation

uses
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Debug.Output;

var
  Drivers: array[0..MaximumSdioDrivers - 1] of PSdioDriver;
  DriverCount: Integer;

procedure RegisterSdioDriver(Driver: PSdioDriver);
begin
  if DriverCount < MaximumSdioDrivers then
  begin
    Drivers[DriverCount] := Driver;
    Inc(DriverCount);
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

function AddSdioCard(Card: PSdioCard; HostTreeNode: LongInt): Integer;
var
  Index: Integer;
  DriverIndex: Integer;
  Func: PSdioFunction;
  Id: PSdioDeviceId;
begin
  Result := 0;
  for Index := 1 to Card^.FunctionCount do
  begin
    Func := @Card^.Functions[Index];
    Func^.TreeNode := FunctionTreeNode(HostTreeNode, Index);
    Func^.Driver := nil;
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
    for DriverIndex := 0 to DriverCount - 1 do
    begin
      Id := MatchSdioFunction(Func, Drivers[DriverIndex]^.Ids);
      if (Id <> nil) and Drivers[DriverIndex]^.Probe(Func, Id) then
      begin
        Func^.Driver := Drivers[DriverIndex];
        Inc(Result);
        Break;
      end;
    end;
  end;
end;

procedure RemoveSdioCard(Card: PSdioCard);
var
  Index: Integer;
  Func: PSdioFunction;
begin
  for Index := Card^.FunctionCount downto 1 do
  begin
    Func := @Card^.Functions[Index];
    if Func^.Driver <> nil then
    begin
      if Assigned(PSdioDriver(Func^.Driver)^.Remove) then
        PSdioDriver(Func^.Driver)^.Remove(Func);
      Func^.Driver := nil;
    end;
  end;
end;

end.
