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
  Message signalled interrupts (MSI) for PCI devices.

  A device that has the MSI capability in its configuration space can
  raise its interrupt by writing a value to an address, instead of
  asserting an interrupt line. That needs no routing tables (lines are
  routed with the ACPI namespace: Io.PciLineInterrupts), and the
  interrupt is never shared with another device, so drivers prefer it.

  The capability: a message control word at offset 2 (bit 0 enables
  MSI, bit 7 means 64-bit addresses, bits 4-6 how many vectors are in
  use - left at one), then the address (low, and high if 64-bit) and the
  16-bit data value.

  Where the messages go: by default to the interrupt routing's own
  receiver (Io.InterruptRouting: the local APIC, a GICv2m frame). A host
  bridge whose devices write their messages somewhere else (the Pi 5's
  PCIe, into the BCM2712's MIP) registers a message controller for its
  segment (RegisterPciMessageController), and every vector of a device
  on that segment comes from it.
}
unit Io.PciMessageInterrupts;

{$mode objfpc}

interface

uses
  Kernel.Interrupts,
  Io.InterruptRouting,
  Io.Pci;

type
  TPciInterruptKind = (PciInterruptNone, PciInterruptMessage, PciInterruptExtendedMessage);

  { Connects Handler to a fresh vector of a message controller and says
    what a device writes, and where, to raise it. }
  TPciMessageControllerConnect = function(Controller: Pointer; Handler: TInterruptHandler; Context: Pointer;
    out Message: TInterruptMessage): Boolean;
  { Gives the vector Message raises back (Handler, Context: what it was
    connected with); a handler running now has returned once it does. }
  TPciMessageControllerDisconnect = function(Controller: Pointer; Handler: TInterruptHandler; Context: Pointer;
    constref Message: TInterruptMessage): Boolean;

{ The messages of the devices on Segment go to Controller. }
procedure RegisterPciMessageController(Segment: Word; Connect: TPciMessageControllerConnect;
  Disconnect: TPciMessageControllerDisconnect; Controller: Pointer);
{ Segment's message controller goes (its host stops): the devices'
  vectors come from the interrupt routing again. }
procedure UnregisterPciMessageController(Segment: Word);

{ A vector for Device, from its segment's message controller (or the
  interrupt routing's): Handler runs when Device writes Message. For
  drivers that program the device's table themselves (RP1's MSI-X). }
function ConnectPciMessageVector(Device: PPciDevice; Handler: TInterruptHandler; Context: Pointer;
  out Message: TInterruptMessage): Boolean;
{ The vector ConnectPciMessageVector gave (Message) back to its message
  controller, or parked by the interrupt routing for the device's next
  connection. Passive level. }
function DisconnectPciMessageVector(Device: PPciDevice; Handler: TInterruptHandler; Context: Pointer;
  constref Message: TInterruptMessage): Boolean;

{ Connects Handler to Device's interrupt by MSI and turns its legacy
  interrupt line off. Returns False if the device has no MSI capability
  or no vector is free. }
function ConnectPciMessageInterrupt(Device: PPciDevice; Handler: TInterruptHandler;
  Context: Pointer): Boolean;

{ Connects Handler to entry 0 of Device's MSI-X table (all other entries
  stay masked) and turns MSI-X on. False if the device has no MSI-X
  capability or no vector is free. A device then signals the interrupts
  it is told to send through entry 0. }
function ConnectPciExtendedMessageInterrupt(Device: PPciDevice; Handler: TInterruptHandler;
  Context: Pointer): Boolean;

const
  { The most MSI-X entries ConnectPciExtendedMessageVectors programs. }
  MaximumExtendedMessageVectors = 16;

{ Connects Handlers[i] with Contexts[i] to entry i of Device's MSI-X
  table for i below Count (every other entry stays masked) and turns
  MSI-X on: Linux's pci_enable_msix_range with entries 0..Count-1. False
  (nothing connected, MSI-X off) if the device has no MSI-X capability,
  its table has fewer than Count entries, Count is 0 or above
  MaximumExtendedMessageVectors, or the vectors ran out. Passive level. }
function ConnectPciExtendedMessageVectors(Device: PPciDevice; Count: LongWord;
  const Handlers: array of TInterruptHandler; const Contexts: array of Pointer): Boolean;
{ Takes the vectors ConnectPciExtendedMessageVectors connected away:
  MSI-X masked and off, the table forgotten, each vector parked for the
  device's next connection; returns once a handler still running has
  finished. Passive level. False if Device had none. }
function DisconnectPciExtendedMessageVectors(Device: PPciDevice): Boolean;

{ MSI-X if the device has it, else MSI. }
function ConnectPciInterrupt(Device: PPciDevice; Handler: TInterruptHandler;
  Context: Pointer): TPciInterruptKind;

{ Takes Device's message interrupt (MSI or MSI-X) whose handler is
  Handler with Context away: off at the device, its MSI-X table no
  longer mapped or reprogrammed on resume, its vector parked for the
  device's next connection (Io.InterruptRouting). Returns once a
  handler still running has finished. Passive level. False if Device
  had none of these. }
function DisconnectPciMessageInterrupt(Device: PPciDevice; Handler: TInterruptHandler; Context: Pointer): Boolean;

{ MSI-X tables are in device memory, which waking from suspend to RAM
  resets (MSI lives in configuration space, which Io.Pci restores):
  every table entry programmed is written again. }
procedure RegisterMessageInterruptPowerHandler;

implementation

uses
  Runtime.Memory,
  Memory.DeviceMapping,
  Io.PowerManagement;

const
  MaximumMessageControllers = 8;

type
  TMessageControllerEntry = record
    Segment: Word;
    Connect: TPciMessageControllerConnect;
    Disconnect: TPciMessageControllerDisconnect;
    Controller: Pointer;
  end;

var
  MessageControllers: array[0..MaximumMessageControllers - 1] of TMessageControllerEntry;
  MessageControllerCount: Integer;

procedure RegisterPciMessageController(Segment: Word; Connect: TPciMessageControllerConnect;
  Disconnect: TPciMessageControllerDisconnect; Controller: Pointer);
begin
  if MessageControllerCount >= MaximumMessageControllers then
    Exit;
  MessageControllers[MessageControllerCount].Segment := Segment;
  MessageControllers[MessageControllerCount].Connect := Connect;
  MessageControllers[MessageControllerCount].Disconnect := Disconnect;
  MessageControllers[MessageControllerCount].Controller := Controller;
  Inc(MessageControllerCount);
end;

procedure UnregisterPciMessageController(Segment: Word);
var
  Index: Integer;
  Kept: Integer;
begin
  Kept := 0;
  for Index := 0 to MessageControllerCount - 1 do
    if MessageControllers[Index].Segment <> Segment then
    begin
      MessageControllers[Kept] := MessageControllers[Index];
      Inc(Kept);
    end;
  MessageControllerCount := Kept;
end;

function ConnectPciMessageVector(Device: PPciDevice; Handler: TInterruptHandler; Context: Pointer;
  out Message: TInterruptMessage): Boolean;
var
  Index: Integer;
  RequesterId: LongWord;
begin
  for Index := 0 to MessageControllerCount - 1 do
    if MessageControllers[Index].Segment = Device^.Segment then
      Exit(MessageControllers[Index].Connect(MessageControllers[Index].Controller, Handler, Context, Message));
  RequesterId := (LongWord(Device^.Bus) shl 8) or (LongWord(Device^.Device) shl 3) or Device^.FunctionNumber;
  Result := ConnectOwnedMessageInterrupt(RequesterId, Handler, Context,
    PciInterruptOwner(Device^.Segment, RequesterId), Message);
end;

function DisconnectPciMessageVector(Device: PPciDevice; Handler: TInterruptHandler; Context: Pointer;
  constref Message: TInterruptMessage): Boolean;
var
  Index: Integer;
  RequesterId: LongWord;
begin
  for Index := 0 to MessageControllerCount - 1 do
    if MessageControllers[Index].Segment = Device^.Segment then
    begin
      if not Assigned(MessageControllers[Index].Disconnect) then
        Exit(False);
      Exit(MessageControllers[Index].Disconnect(MessageControllers[Index].Controller, Handler, Context, Message));
    end;
  RequesterId := (LongWord(Device^.Bus) shl 8) or (LongWord(Device^.Device) shl 3) or Device^.FunctionNumber;
  Result := DisconnectMessageInterrupt(RequesterId, Handler, Context);
end;

const
  MessageControlOffset = 2;
  MessageAddressOffset = 4;
  MessageControlEnable = $0001;
  MessageControl64Bit = $0080;
  MessageControlVectorsInUse = $0070;

  ExtendedControlTableSizeMask = $07FF;
  ExtendedControlFunctionMask = $4000;
  ExtendedControlEnable = $8000;
  ExtendedTableOffset = 4;
  ExtendedTableBarMask = $7;
  ExtendedEntrySize = 16;
  ExtendedEntryAddressLow = 0;
  ExtendedEntryAddressHigh = 4;
  ExtendedEntryData = 8;
  ExtendedEntryVectorControl = 12;
  ExtendedEntryMasked = 1;

function ConnectPciMessageInterrupt(Device: PPciDevice; Handler: TInterruptHandler;
  Context: Pointer): Boolean;
var
  Capability: Word;
  Control: Word;
  Message: TInterruptMessage;
  DataOffset: Word;
begin
  Result := False;
  Capability := FindPciCapability(Device, PciCapabilityMessageInterrupts);
  if Capability = 0 then
    Exit;
  if not ConnectPciMessageVector(Device, Handler, Context, Message) then
    Exit;

  Control := PciRead16(Device, Capability + MessageControlOffset);
  PciWrite32(Device, Capability + MessageAddressOffset, LongWord(Message.Address));
  if (Control and MessageControl64Bit) <> 0 then
  begin
    PciWrite32(Device, Capability + MessageAddressOffset + 4, LongWord(Message.Address shr 32));
    DataOffset := Capability + MessageAddressOffset + 8;
  end
  else
    DataOffset := Capability + MessageAddressOffset + 4;
  PciWrite16(Device, DataOffset, Word(Message.Data));

  PciWrite16(Device, PciConfigurationCommand,
    PciRead16(Device, PciConfigurationCommand) or PciCommandInterruptDisable);
  Control := (Control and not MessageControlVectorsInUse) or MessageControlEnable;
  PciWrite16(Device, Capability + MessageControlOffset, Control);
  Result := True;
end;

type
  { An MSI-X table this unit programmed: entries 0..VectorCount-1 send
    Messages (one vector, Messages[0], for
    ConnectPciExtendedMessageInterrupt). }
  TProgrammedTable = record
    Device: PPciDevice;
    Capability: Word;
    Table: PByte;
    EntryCount: LongWord;
    VectorCount: LongWord;
    Messages: array[0..MaximumExtendedMessageVectors - 1] of TInterruptMessage;
    Handlers: array[0..MaximumExtendedMessageVectors - 1] of TInterruptHandler;
    Contexts: array[0..MaximumExtendedMessageVectors - 1] of Pointer;
    { The mapping the table is in (its page). }
    MapBase: Pointer;
    MapBytes: QWord;
  end;

const
  MaximumProgrammedTables = 32;

var
  ProgrammedTables: array[0..MaximumProgrammedTables - 1] of TProgrammedTable;
  ProgrammedTableCount: Integer;

{ Fills Table: every entry masked but the first VectorCount, which send
  Messages; then MSI-X on (the legacy line off). }
procedure ProgramExtendedTable(const Programmed: TProgrammedTable);
var
  Control: Word;
  Entry: Integer;
  EntryAddress: PByte;
begin
  Control := PciRead16(Programmed.Device, Programmed.Capability + MessageControlOffset);
  { Masked as a whole while the table is filled in. }
  PciWrite16(Programmed.Device, Programmed.Capability + MessageControlOffset,
    Control or ExtendedControlFunctionMask or ExtendedControlEnable);
  for Entry := 0 to Programmed.EntryCount - 1 do
    PLongWord(Programmed.Table + Entry * ExtendedEntrySize + ExtendedEntryVectorControl)^ := ExtendedEntryMasked;
  for Entry := 0 to Integer(Programmed.VectorCount) - 1 do
  begin
    EntryAddress := Programmed.Table + Entry * ExtendedEntrySize;
    PLongWord(EntryAddress + ExtendedEntryAddressLow)^ := LongWord(Programmed.Messages[Entry].Address);
    PLongWord(EntryAddress + ExtendedEntryAddressHigh)^ := LongWord(Programmed.Messages[Entry].Address shr 32);
    PLongWord(EntryAddress + ExtendedEntryData)^ := Programmed.Messages[Entry].Data;
    PLongWord(EntryAddress + ExtendedEntryVectorControl)^ := 0;
  end;
  PciWrite16(Programmed.Device, PciConfigurationCommand,
    PciRead16(Programmed.Device, PciConfigurationCommand) or PciCommandInterruptDisable);
  PciWrite16(Programmed.Device, Programmed.Capability + MessageControlOffset,
    (Control and not ExtendedControlFunctionMask) or ExtendedControlEnable);
end;

procedure ReprogramTables(Context: Pointer);
var
  Index: Integer;
begin
  for Index := 0 to ProgrammedTableCount - 1 do
    ProgramExtendedTable(ProgrammedTables[Index]);
end;

procedure RegisterMessageInterruptPowerHandler;
begin
  { After Io.PCI's handler (registered earlier, same stage). }
  RegisterPowerHandler('MSI-X tables', PowerStagePlatform, nil, @ReprogramTables, nil);
end;

function ConnectPciExtendedMessageInterrupt(Device: PPciDevice; Handler: TInterruptHandler;
  Context: Pointer): Boolean;
var
  Capability: Word;
  Control: Word;
  TableLocation: LongWord;
  Bar: TPciBar;
  EntryCount: LongWord;
  TableBytes: QWord;
  MapStart: QWord;
  MapOffset: QWord;
  Table: PByte;
  Message: TInterruptMessage;
  Programmed: TProgrammedTable;
begin
  Result := False;
  ZeroMemory(@Programmed, SizeOf(Programmed));
  Capability := FindPciCapability(Device, PciCapabilityExtendedMessageInterrupts);
  if Capability = 0 then
    Exit;
  Control := PciRead16(Device, Capability + MessageControlOffset);
  TableLocation := PciRead32(Device, Capability + ExtendedTableOffset);
  if not PciReadBar(Device, Integer(TableLocation and ExtendedTableBarMask), Bar) or Bar.IsIoPort then
    Exit;
  EntryCount := (Control and ExtendedControlTableSizeMask) + 1;
  TableBytes := QWord(EntryCount) * ExtendedEntrySize;
  { Mapped from its page; the table stays mapped while the device lives. }
  MapStart := (Bar.PhysicalAddress + (TableLocation and not ExtendedTableBarMask)) and not QWord($FFF);
  MapOffset := (Bar.PhysicalAddress + (TableLocation and not ExtendedTableBarMask)) and QWord($FFF);
  Table := PByte(MapDeviceMemory(MapStart, MapOffset + TableBytes));
  if Table = nil then
    Exit;
  Programmed.MapBase := Table;
  Programmed.MapBytes := MapOffset + TableBytes;
  Table := Table + MapOffset;
  if not ConnectPciMessageVector(Device, Handler, Context, Message) then
  begin
    UnmapDeviceMemory(Programmed.MapBase, Programmed.MapBytes);
    Exit;
  end;

  Programmed.Device := Device;
  Programmed.Capability := Capability;
  Programmed.Table := Table;
  Programmed.EntryCount := EntryCount;
  Programmed.VectorCount := 1;
  Programmed.Messages[0] := Message;
  Programmed.Handlers[0] := Handler;
  Programmed.Contexts[0] := Context;
  ProgramExtendedTable(Programmed);
  if ProgrammedTableCount < MaximumProgrammedTables then
  begin
    ProgrammedTables[ProgrammedTableCount] := Programmed;
    Inc(ProgrammedTableCount);
  end;
  Result := True;
end;

function DisconnectPciMessageInterrupt(Device: PPciDevice; Handler: TInterruptHandler; Context: Pointer): Boolean;
var
  Capability: Word;
  Index: Integer;
  Found: Integer;
  RequesterId: LongWord;
  MapBase: Pointer;
  MapBytes: QWord;
begin
  Result := False;
  { MSI-X: masked and off, the table forgotten. }
  Found := -1;
  for Index := 0 to ProgrammedTableCount - 1 do
    if ProgrammedTables[Index].Device = Device then
    begin
      Found := Index;
      Break;
    end;
  Capability := FindPciCapability(Device, PciCapabilityExtendedMessageInterrupts);
  if Capability <> 0 then
    PciWrite16(Device, Capability + MessageControlOffset,
      (PciRead16(Device, Capability + MessageControlOffset) or ExtendedControlFunctionMask) and
      not ExtendedControlEnable);
  MapBase := nil;
  MapBytes := 0;
  if Found >= 0 then
  begin
    MapBase := ProgrammedTables[Found].MapBase;
    MapBytes := ProgrammedTables[Found].MapBytes;
    for Index := Found to ProgrammedTableCount - 2 do
      ProgrammedTables[Index] := ProgrammedTables[Index + 1];
    Dec(ProgrammedTableCount);
    { The slot left behind would keep the driver's handler and context
      in the kernel's data, and its module could never be unloaded. }
    ZeroMemory(@ProgrammedTables[ProgrammedTableCount], SizeOf(TProgrammedTable));
  end;
  { MSI: off. }
  Capability := FindPciCapability(Device, PciCapabilityMessageInterrupts);
  if Capability <> 0 then
    PciWrite16(Device, Capability + MessageControlOffset,
      PciRead16(Device, Capability + MessageControlOffset) and not MessageControlEnable);
  RequesterId := (LongWord(Device^.Bus) shl 8) or (LongWord(Device^.Device) shl 3) or Device^.FunctionNumber;
  Result := DisconnectMessageInterrupt(RequesterId, Handler, Context);
  { After the wait: the handler that may have run no longer reads it. }
  if MapBase <> nil then
    UnmapDeviceMemory(MapBase, MapBytes);
  Result := Result or (Found >= 0);
end;

{ Maps Device's MSI-X table (its page on): False if it has none. }
function MapExtendedTable(Device: PPciDevice; out Programmed: TProgrammedTable): Boolean;
var
  Capability: Word;
  Control: Word;
  TableLocation: LongWord;
  Bar: TPciBar;
  TableBytes: QWord;
  MapStart: QWord;
  MapOffset: QWord;
  Table: PByte;
begin
  Result := False;
  ZeroMemory(@Programmed, SizeOf(Programmed));
  Capability := FindPciCapability(Device, PciCapabilityExtendedMessageInterrupts);
  if Capability = 0 then
    Exit;
  Control := PciRead16(Device, Capability + MessageControlOffset);
  TableLocation := PciRead32(Device, Capability + ExtendedTableOffset);
  if not PciReadBar(Device, Integer(TableLocation and ExtendedTableBarMask), Bar) or Bar.IsIoPort then
    Exit;
  Programmed.EntryCount := (Control and ExtendedControlTableSizeMask) + 1;
  TableBytes := QWord(Programmed.EntryCount) * ExtendedEntrySize;
  MapStart := (Bar.PhysicalAddress + (TableLocation and not ExtendedTableBarMask)) and not QWord($FFF);
  MapOffset := (Bar.PhysicalAddress + (TableLocation and not ExtendedTableBarMask)) and QWord($FFF);
  Table := PByte(MapDeviceMemory(MapStart, MapOffset + TableBytes));
  if Table = nil then
    Exit;
  Programmed.MapBase := Table;
  Programmed.MapBytes := MapOffset + TableBytes;
  Programmed.Table := Table + MapOffset;
  Programmed.Device := Device;
  Programmed.Capability := Capability;
  Result := True;
end;

function ConnectPciExtendedMessageVectors(Device: PPciDevice; Count: LongWord;
  const Handlers: array of TInterruptHandler; const Contexts: array of Pointer): Boolean;
var
  Programmed: TProgrammedTable;
  Index: Integer;
  Connected: Integer;
begin
  Result := False;
  if (Count = 0) or (Count > MaximumExtendedMessageVectors) or (LongWord(Length(Handlers)) < Count) or
    (LongWord(Length(Contexts)) < Count) then
    Exit;
  if ProgrammedTableCount >= MaximumProgrammedTables then
    Exit;
  if not MapExtendedTable(Device, Programmed) then
    Exit;
  if Programmed.EntryCount < Count then
  begin
    UnmapDeviceMemory(Programmed.MapBase, Programmed.MapBytes);
    Exit;
  end;
  Connected := 0;
  for Index := 0 to Integer(Count) - 1 do
  begin
    if not ConnectPciMessageVector(Device, Handlers[Index], Contexts[Index], Programmed.Messages[Index]) then
      Break;
    Programmed.Handlers[Index] := Handlers[Index];
    Programmed.Contexts[Index] := Contexts[Index];
    Inc(Connected);
  end;
  if Connected < Integer(Count) then
  begin
    { The vectors ran out: the ones taken go back. }
    for Index := 0 to Connected - 1 do
      DisconnectPciMessageVector(Device, Programmed.Handlers[Index], Programmed.Contexts[Index],
        Programmed.Messages[Index]);
    UnmapDeviceMemory(Programmed.MapBase, Programmed.MapBytes);
    Exit;
  end;
  Programmed.VectorCount := Count;
  ProgramExtendedTable(Programmed);
  ProgrammedTables[ProgrammedTableCount] := Programmed;
  Inc(ProgrammedTableCount);
  Result := True;
end;

function DisconnectPciExtendedMessageVectors(Device: PPciDevice): Boolean;
var
  Index: Integer;
  Found: Integer;
  Programmed: TProgrammedTable;
begin
  Result := False;
  Found := -1;
  for Index := 0 to ProgrammedTableCount - 1 do
    if ProgrammedTables[Index].Device = Device then
    begin
      Found := Index;
      Break;
    end;
  if Found < 0 then
    Exit;
  Programmed := ProgrammedTables[Found];
  for Index := Found to ProgrammedTableCount - 2 do
    ProgrammedTables[Index] := ProgrammedTables[Index + 1];
  Dec(ProgrammedTableCount);
  ZeroMemory(@ProgrammedTables[ProgrammedTableCount], SizeOf(TProgrammedTable));
  { Masked as a whole and off. }
  PciWrite16(Device, Programmed.Capability + MessageControlOffset,
    (PciRead16(Device, Programmed.Capability + MessageControlOffset) or ExtendedControlFunctionMask) and
    not ExtendedControlEnable);
  for Index := 0 to Integer(Programmed.VectorCount) - 1 do
    DisconnectPciMessageVector(Device, Programmed.Handlers[Index], Programmed.Contexts[Index],
      Programmed.Messages[Index]);
  { After the waits: no handler reads the table any more. }
  UnmapDeviceMemory(Programmed.MapBase, Programmed.MapBytes);
  Result := True;
end;

function ConnectPciInterrupt(Device: PPciDevice; Handler: TInterruptHandler;
  Context: Pointer): TPciInterruptKind;
begin
  if ConnectPciExtendedMessageInterrupt(Device, Handler, Context) then
    Result := PciInterruptExtendedMessage
  else if ConnectPciMessageInterrupt(Device, Handler, Context) then
    Result := PciInterruptMessage
  else
    Result := PciInterruptNone;
end;

end.
