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
  acpi-wmi: the ACPI-WMI devices (PNP0C14), as Linux's
  drivers/platform/wmi/core.c (acpi_wmi_probe, parse_wdg,
  wmi_create_device, acpi_wmi_notify_handler) drives them.

  Its start evaluates _WDG (a buffer: Firmware.WmiGuidBlocks) and makes
  a WMI block of each entry, a function sub-node "acpi-wmi.block" with
  the GUID as its identifier ("wmi:GUID", Linux's modalias) and as its
  name, for the WMI drivers (Drivers.WmiBlocks.RegisterWmiDriver) to
  bind by GUID:
    - an entry with no instances is left out ("has zero instances");
    - an event block is kept; without _WED it has no event data;
    - a method block needs WMxx, else it is left out ("method block
      execution control method not found");
    - a data block needs WQxx (else left out); WQxx that is not a
      method, or takes no argument, is called without one for instance
      0; with WSxx it can be set;
    - a GUID another listed block has already is duplicated.

  A Notify of the device (while AML runs: only noted, and the "wmi"
  thread woken) is acpi_wmi_notify_handler's: the first event block of
  the device whose notify id is the value has _WED(notify id)
  evaluated (unless it has no event data), and its driver and handler
  hear of it. Stopping the driver stops the blocks' drivers first (they
  are its sub-nodes), then takes its blocks off the list.
}
unit Drivers.AcpiWmi;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterAcpiWmiDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Kernel.Events,
  Processes.Thread,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.WmiGuidBlocks,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Io.AcpiNamespace,
  Io.AcpiEvents,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Drivers.WmiBlocks,
  Debug.Output;

const
  MaximumBuses = 4;
  MaximumBusBlocks = 24;
  QueueLength = 32;
  WmiThreadPriority = 18;
  WmiStackSize = 256 * 1024;

type
  PWmiBus = ^TWmiBus;
  TWmiBus = record
    Device: PPlatformDevice;
    Node: PDeviceNode;
    BlockCount: LongInt;
    Blocks: array[0..MaximumBusBlocks - 1] of TWmiBlock;
  end;

  TQueuedEvent = record
    Device: Pointer;
    Value: LongWord;
  end;

var
  { Read from AML (the Notify handler); written under the interpreter's
    lock. }
  Buses: array[0..MaximumBuses - 1] of PWmiBus;
  Queue: array[0..QueueLength - 1] of TQueuedEvent;
  { Written by Notify (the interpreter's lock held: one at a time),
    read by the thread. }
  QueueHead: PtrUInt;
  QueueTail: PtrUInt;
  QueueDropped: PtrUInt;
  Work: TEvent;
  ThreadStarted: Boolean;
  NotifyRegistered: Boolean;

{ --- Notify ----------------------------------------------------------------------- }

function NoteWmiNotify(Node: Pointer; Value: QWord): Boolean;
var
  Index: LongInt;
  Head: PtrUInt;
begin
  Result := False;
  for Index := 0 to MaximumBuses - 1 do
    if (Buses[Index] <> nil) and (Buses[Index]^.Device^.Node = Node) then
      Result := True;
  if not Result then
    Exit;
  Head := AtomicLoad(QueueHead);
  if Head - AtomicLoad(QueueTail) >= QueueLength then
  begin
    AtomicStore(QueueDropped, AtomicLoad(QueueDropped) + 1);
    Exit;
  end;
  Queue[Head mod QueueLength].Device := Node;
  Queue[Head mod QueueLength].Value := LongWord(Value);
  AtomicStore(QueueHead, Head + 1);
  SignalEvent(Work);
end;

{ The first event block of Device with the notify id (wmi_notify_device
  stops at the first). }
function EventBlockFor(Device: Pointer; Value: LongWord): PWmiBlock;
var
  BusIndex: LongInt;
  Index: LongInt;
  Bus: PWmiBus;
begin
  Result := nil;
  for BusIndex := 0 to MaximumBuses - 1 do
  begin
    Bus := Buses[BusIndex];
    if (Bus = nil) or (Bus^.Device^.Node <> Device) then
      Continue;
    for Index := 0 to Bus^.BlockCount - 1 do
      if ((Bus^.Blocks[Index].Block.Flags and WmiFlagEvent) <> 0) and
         (Bus^.Blocks[Index].Block.NotifyId = Value) then
        Exit(@Bus^.Blocks[Index]);
  end;
end;

procedure HandleEvent(Device: Pointer; Value: LongWord);
var
  Block: PWmiBlock;
  Argument: TAmlValue;
  Result_: TAmlValue;
  Data: TWmiData;
  Evaluated: Boolean;
begin
  ZeroMemory(@Data, SizeOf(Data));
  LockAmlInterpreter;
  Block := EventBlockFor(Device, Value);
  Evaluated := True;
  if (Block <> nil) and not Block^.NoEventData then
  begin
    Argument := MakeInteger(Block^.Block.NotifyId);
    Evaluated := EvaluatePath(PAmlNode(Device), '_WED', @Argument, 1, Result_);
    if Evaluated then
    begin
      CopyWmiData(@Result_, Data);
      ReleaseValue(Result_);
    end;
    ReleaseValue(Argument);
  end;
  UnlockAmlInterpreter;
  if Block = nil then
    Exit;
  if not Evaluated then
  begin
    DebugWrite('[wmi] ');
    DebugWrite(@Block^.GuidText[0]);
    DebugWriteLine(': failed to get event data');
    Exit;
  end;
  DeliverWmiEvent(Block, Data);
end;

procedure RunWmi(Context: Pointer);
var
  Tail: PtrUInt;
  Device: Pointer;
  Value: LongWord;
begin
  while True do
  begin
    WaitForEvent(Work);
    Tail := AtomicLoad(QueueTail);
    while Tail <> AtomicLoad(QueueHead) do
    begin
      Device := Queue[Tail mod QueueLength].Device;
      Value := Queue[Tail mod QueueLength].Value;
      Inc(Tail);
      AtomicStore(QueueTail, Tail);
      HandleEvent(Device, Value);
    end;
  end;
end;

{ --- _WDG ------------------------------------------------------------------------- }

{ acpi_has_method: any object of that name in the device's scope (no
  search upwards), as acpi_get_handle finds it. }
function HasMethod(Device: PAmlNode; constref Name: TWmiMethodName): Boolean;
begin
  Result := FindChild(Device, SegmentOf(@Name[0])) <> nil;
end;

function HasMethodNamed(Device: PAmlNode; Name: PChar): Boolean;
begin
  Result := FindChild(Device, SegmentOf(Name)) <> nil;
end;

procedure WarnFirmware(Path: PChar; Name: PChar; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('wmi');
  DebugWrite(Path);
  DebugWrite(': firmware bug: ');
  DebugWrite(Name);
  DebugWrite(' ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ wmi_create_device's checks; False leaves the block out. The
  interpreter's lock held. }
function CheckBlock(Bus: PWmiBus; Block: PWmiBlock): Boolean;
var
  Device: PAmlNode;
  Name: TWmiMethodName;
  Query: PAmlNode;
begin
  Device := PAmlNode(Bus^.Device^.Node);
  Result := True;
  if (Block^.Block.Flags and WmiFlagEvent) <> 0 then
    Exit;
  if (Block^.Block.Flags and WmiFlagMethod) <> 0 then
  begin
    WmiBlockMethodName(Block^.Block, 'M', Name);
    if not HasMethod(Device, Name) then
    begin
      WarnFirmware(@Bus^.Device^.Path[0], @Name[0], 'method block execution control method not found');
      Exit(False);
    end;
    Exit;
  end;
  WmiBlockMethodName(Block^.Block, 'Q', Name);
  Query := FindChild(Device, SegmentOf(@Name[0]));
  if Query = nil then
  begin
    WarnFirmware(@Bus^.Device^.Path[0], @Name[0], 'data block query control method not found');
    Exit(False);
  end;
  Block^.ReadTakesNoArguments := (Query^.Kind <> NodeMethod) or (Query^.ArgumentCount = 0);
  WmiBlockMethodName(Block^.Block, 'S', Name);
  Block^.Setable := HasMethod(Device, Name);
end;

procedure LogBlock(Bus: PWmiBus; Block: PWmiBlock);
begin
  DebugBeginMessage;
  DebugWriteTag('wmi');
  DebugWrite(@Bus^.Device^.Path[0]);
  DebugWrite(' ');
  DebugWrite(@Block^.GuidText[0]);
  if (Block^.Block.Flags and WmiFlagEvent) <> 0 then
  begin
    DebugWrite(' event 0x');
    DebugWriteHex(Block^.Block.NotifyId, 2);
    if Block^.NoEventData then
      DebugWrite(' (no _WED)');
  end
  else
  begin
    if (Block^.Block.Flags and WmiFlagMethod) <> 0 then
      DebugWrite(' method ')
    else
      DebugWrite(' data ');
    DebugWriteCharacter(Block^.Block.ObjectId[0]);
    DebugWriteCharacter(Block^.Block.ObjectId[1]);
  end;
  DebugWrite(' instances ');
  DebugWriteDecimal(Block^.Block.InstanceCount);
  if (Block^.Block.Flags and WmiFlagExpensive) <> 0 then
    DebugWrite(' expensive');
  if (Block^.Block.Flags and WmiFlagString) <> 0 then
    DebugWrite(' string');
  if Block^.Duplicated then
    DebugWrite(' duplicated');
  DebugWriteLine('');
  DebugEndMessage;
end;

{ parse_wdg; the blocks kept, in the bus. }
function ReadGuidBlocks(Bus: PWmiBus): Boolean;
var
  Value: TAmlValue;
  Parsed: array[0..MaximumBusBlocks - 1] of TWmiGuidBlock;
  Total: LongInt;
  Index: LongInt;
  Block: PWmiBlock;
  HasEventData: Boolean;
  Device: PAmlNode;
begin
  Result := False;
  Device := PAmlNode(Bus^.Device^.Node);
  LockAmlInterpreter;
  if not EvaluatePath(Device, '_WDG', nil, 0, Value) then
  begin
    UnlockAmlInterpreter;
    Exit;
  end;
  if Value.Kind <> AmlBuffer then
  begin
    ReleaseValue(Value);
    UnlockAmlInterpreter;
    Exit;
  end;
  Total := ParseWmiGuidBlocks(ValueData(Value), ValueLength(Value), @Parsed[0], MaximumBusBlocks);
  ReleaseValue(Value);
  HasEventData := HasMethodNamed(Device, '_WED');
  if Total > MaximumBusBlocks then
  begin
    DebugBeginMessage;
    DebugWriteTag('wmi');
    DebugWrite(@Bus^.Device^.Path[0]);
    DebugWrite(': _WDG has ');
    DebugWriteDecimal(Total);
    DebugWrite(' blocks, the first ');
    DebugWriteDecimal(MaximumBusBlocks);
    DebugWriteLine(' are kept');
    DebugEndMessage;
    Total := MaximumBusBlocks;
  end;
  for Index := 0 to Total - 1 do
  begin
    Block := @Bus^.Blocks[Bus^.BlockCount];
    ZeroMemory(Block, SizeOf(TWmiBlock));
    Block^.Block := Parsed[Index];
    FormatWmiGuid(Block^.Block.Guid, Block^.GuidText);
    Block^.Device := Device;
    if Parsed[Index].InstanceCount = 0 then
    begin
      DebugWrite('[wmi] ');
      DebugWrite(@Block^.GuidText[0]);
      DebugWriteLine(' has zero instances');
      Continue;
    end;
    if ((Parsed[Index].Flags and WmiFlagEvent) <> 0) and not HasEventData then
      Block^.NoEventData := True;
    if not CheckBlock(Bus, Block) then
      Continue;
    Inc(Bus^.BlockCount);
  end;
  UnlockAmlInterpreter;
  { Listed outside the interpreter's lock: the list's lock is taken
    before it when an event is delivered. }
  for Index := 0 to Bus^.BlockCount - 1 do
  begin
    Bus^.Blocks[Index].Duplicated := WmiGuidCount(Bus^.Blocks[Index].Block.Guid) > 0;
    AddWmiBlock(@Bus^.Blocks[Index]);
  end;
  Result := True;
end;

procedure MakeBlockNodes(Bus: PWmiBus);
var
  Index: LongInt;
  Identity: TSubFunctionIdentity;
  Instance: array[0..15] of Char;
  Block: PWmiBlock;
begin
  for Index := 0 to Bus^.BlockCount - 1 do
  begin
    Block := @Bus^.Blocks[Index];
    LogBlock(Bus, Block);
    if Bus^.Node = nil then
      Continue;
    ZeroMemory(@Identity, SizeOf(Identity));
    CopyText(@Identity.Name[0], WmiBlockFunction, SizeOf(Identity.Name));
    CopyText(@Identity.WmiGuid[0], @Block^.GuidText[0], SizeOf(Identity.WmiGuid));
    Instance[0] := #0;
    AppendText(@Instance[0], SizeOf(Instance), 'block');
    AppendDecimalText(@Instance[0], SizeOf(Instance), LongWord(Index));
    Block^.Node := CreateSubFunctionNode(Bus^.Node, @Instance[0], Identity, @Block^.GuidText[0], Block);
    if Block^.Node <> nil then
    begin
      SetNodeIntegerProperty(Block^.Node, 'wmi.instance-count', Block^.Block.InstanceCount);
      SetNodeIntegerProperty(Block^.Node, 'wmi.flags', Block^.Block.Flags);
      if (Block^.Block.Flags and WmiFlagEvent) <> 0 then
        SetNodeIntegerProperty(Block^.Node, 'wmi.notify-id', Block^.Block.NotifyId);
    end;
  end;
end;

{ --- The driver ------------------------------------------------------------------- }

function ProbeAcpiWmi(Device: PPlatformDevice): Boolean;
var
  Bus: PWmiBus;
  Slot: LongInt;
  Index: LongInt;
begin
  Result := False;
  if Device^.Node = nil then
    Exit;
  Slot := -1;
  for Index := MaximumBuses - 1 downto 0 do
    if Buses[Index] = nil then
      Slot := Index;
  if Slot < 0 then
    Exit;
  Bus := AllocateZeroedKernelMemory(SizeOf(TWmiBus));
  if Bus = nil then
    Exit;
  Bus^.Device := Device;
  Bus^.Node := PDeviceNode(Device^.DeviceNode);
  if not ReadGuidBlocks(Bus) then
  begin
    DebugWrite('[wmi] ');
    DebugWrite(@Device^.Path[0]);
    DebugWriteLine(': failed to parse _WDG');
    RemoveWmiBlocksOf(Device^.Node);
    FreeKernelMemory(Bus);
    Exit;
  end;
  if not ThreadStarted then
  begin
    InitializeEvent(Work, EventKindSynchronization, False);
    ThreadStarted := CreateSystemThread(@RunWmi, nil, WmiThreadPriority, 'wmi', False, WmiStackSize) <> nil;
  end;
  LockAmlInterpreter;
  Buses[Slot] := Bus;
  UnlockAmlInterpreter;
  if Bus^.Node <> nil then
  begin
    Bus^.Node^.DriverContext := Bus;
    SetNodeIntegerProperty(Bus^.Node, 'wmi.blocks', Bus^.BlockCount);
  end;
  MakeBlockNodes(Bus);
  Result := True;
end;

function StopAcpiWmi(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Bus: PWmiBus;
  Index: LongInt;
begin
  Result := True;
  if Node = nil then
    Exit;
  Bus := PWmiBus(Node^.DriverContext);
  if Bus = nil then
    Exit;
  LockAmlInterpreter;
  for Index := 0 to MaximumBuses - 1 do
    if Buses[Index] = Bus then
      Buses[Index] := nil;
  UnlockAmlInterpreter;
  RemoveWmiBlocksOf(Device^.Node);
end;

procedure RemoveAcpiWmi(Device: PPlatformDevice; Node: PDeviceNode);
var
  Bus: PWmiBus;
begin
  if Node = nil then
    Exit;
  Bus := PWmiBus(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Bus <> nil then
    FreeKernelMemory(Bus);
end;

const
  WmiIds: array[0..1] of PChar = ('PNP0C14', nil);
  WmiDriver: TPlatformDriver = (Name: 'acpi-wmi'; Ids: @WmiIds[0]; Probe: @ProbeAcpiWmi);

procedure RegisterAcpiWmiDriver;
begin
  if not NotifyRegistered then
  begin
    RegisterNotifyHandler(@NoteWmiNotify);
    NotifyRegistered := True;
  end;
  RegisterAcpiPlatformDriver(WmiDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(WmiDriver, @StopAcpiWmi, @RemoveAcpiWmi, nil, nil);
end;

end.
