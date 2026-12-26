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
  The WMI blocks of the ACPI-WMI devices (Drivers.AcpiWmi makes them,
  one function sub-node each) and what their drivers call, as Linux's
  drivers/platform/wmi/core.c has it:
    method blocks   WMxx(instance, method id, input): the input a
                    buffer, or a string when the block's flags say so
                    (wmidev_evaluate_method);
    data blocks     WQxx(instance) (no argument for instance 0 when
                    WQxx is not a method or takes none), WSxx(instance,
                    input) to set (__query_block, wmidev_block_set);
    event blocks    Notify(device, notify id): _WED(notify id) gives
                    the event's data (always evaluated, even with no
                    one listening: some firmware queues the events), then
                    the bound driver and the handler installed for the
                    GUID hear of it.
  Enabling: an event block's WExx(1) (always, as Windows), an expensive
  data block's WCxx(1) (wmi_device_enable); a missing method is no
  error. The GUID calls (WmiFindBlock, WmiInstallNotifyHandler, Linux's
  wmi_evaluate_method and wmi_install_notify_handler) see only blocks
  whose GUID is not duplicated on another block; a driver that is not
  NoSingleton does not bind a duplicated one (wmi_dev_probe).

  Results come back copied (TWmiData: an integer, or the bytes of a
  string or buffer; a package's first element's), so a driver keeps
  nothing of the interpreter's. Passive level: the calls take the AML
  interpreter's lock.
}
unit Drivers.WmiBlocks;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.WmiGuidBlocks,
  Io.DeviceNodes;

const
  WmiDataCapacity = 256;
  MaximumWmiDriverGuids = 7;

type
  TWmiDataKind = (WmiDataNone, WmiDataInteger, WmiDataString, WmiDataBuffer, WmiDataPackage);

  TWmiData = record
    Kind: TWmiDataKind;
    { An integer's value; a package's: its element count. }
    Integer: QWord;
    { A string's or buffer's bytes (at most WmiDataCapacity kept), and
      how many it had. }
    Length: LongWord;
    Bytes: array[0..WmiDataCapacity - 1] of Byte;
  end;

  PWmiBlock = ^TWmiBlock;
  TWmiEventRoutine = procedure(Block: PWmiBlock; constref Data: TWmiData; Context: Pointer);

  TWmiBlock = record
    Block: TWmiGuidBlock;
    GuidText: TWmiGuidText;
    { The PNP0C14 device's namespace node (a PAmlNode). }
    Device: Pointer;
    ReadTakesNoArguments: Boolean;
    Duplicated: Boolean;
    NoEventData: Boolean;
    Setable: Boolean;
    { Listed (its bus is running). }
    Live: Boolean;
    Node: PDeviceNode;
    { The driver bound to its node, and whether it is ready for events
      (Linux's driver_ready). }
    DriverNotify: TWmiEventRoutine;
    DriverContext: Pointer;
    DriverReady: Boolean;
    { wmi_install_notify_handler's. }
    Handler: TWmiEventRoutine;
    HandlerContext: Pointer;
  end;

  TWmiDriver = record
    Name: PChar;
    { The GUIDs it binds (upper or lower case), ending with nil. }
    Guids: PPChar;
    { Takes the block (Context: the driver's, given to Notify and
      Remove); False declines it. }
    Probe: function(Block: PWmiBlock; out Context: Pointer): Boolean;
    Remove: procedure(Block: PWmiBlock; Context: Pointer);
    { Its events (nil: none). }
    Notify: TWmiEventRoutine;
    { It may bind several blocks with the same GUID. }
    NoSingleton: Boolean;
  end;

{ A driver of WMI blocks (the record stays where it is). }
procedure RegisterWmiDriver(constref Driver: TWmiDriver);

function WmiEvaluateMethod(Block: PWmiBlock; Instance: Byte; MethodId: LongWord; Input: PByte;
  InputLength: LongWord; out Output: TWmiData): Boolean;
function WmiQueryBlock(Block: PWmiBlock; Instance: Byte; out Output: TWmiData): Boolean;
function WmiSetBlock(Block: PWmiBlock; Instance: Byte; Input: PByte; InputLength: LongWord): Boolean;
{ Linux's deprecated calls by GUID (wmi_evaluate_method, wmi_query_block,
  wmi_set_block): the block with Guid that is not duplicated; the query
  and the set enable the block around the call (wmi_device_enable:
  WCxx(1) and WCxx(0) for an expensive data block). False without such
  a block or when the call failed. }
function WmiEvaluateMethodByGuid(Guid: PChar; Instance: Byte; MethodId: LongWord; Input: PByte;
  InputLength: LongWord; out Output: TWmiData): Boolean;
function WmiQueryBlockByGuid(Guid: PChar; Instance: Byte; out Output: TWmiData): Boolean;
function WmiSetBlockByGuid(Guid: PChar; Instance: Byte; Input: PByte; InputLength: LongWord): Boolean;
{ The length of Data as wmi_unmarshal_acpi_object gives it (an integer
  4 bytes, a string its UTF-16 form with the length word and the
  terminating zero, a buffer its bytes); a package's is not known here
  (-1). }
function WmiUnmarshalledLength(constref Data: TWmiData): Int64;
{ The block with Guid that is not duplicated, nil if none. }
function WmiFindBlock(Guid: PChar): PWmiBlock;
function WmiHasGuid(Guid: PChar): Boolean;
{ Its instance count, -1 without such a block. }
function WmiInstanceCount(Guid: PChar): LongInt;
{ Routine hears the events of Guid's block; False if there is none or
  it has a handler already. }
function WmiInstallNotifyHandler(Guid: PChar; Routine: TWmiEventRoutine; Context: Pointer): Boolean;
procedure WmiRemoveNotifyHandler(Guid: PChar);

{ For Drivers.AcpiWmi. }
procedure AddWmiBlock(Block: PWmiBlock);
{ The blocks of Device leave the list. }
procedure RemoveWmiBlocksOf(Device: Pointer);
{ How many listed blocks have Guid. }
function WmiGuidCount(constref Guid: TWmiGuid): LongInt;
{ wmi_device_enable; False if the method failed. }
function EnableWmiBlock(Block: PWmiBlock; Enable: Boolean): Boolean;
{ The event's data to the bound driver (if ready) and the handler. }
procedure DeliverWmiEvent(Block: PWmiBlock; constref Data: TWmiData);
{ Value into Data (a package: its first element, Integer the count). }
procedure CopyWmiData(Value: Pointer; out Data: TWmiData);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Mutex,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Io.AcpiNamespace,
  Debug.Output;

const
  MaximumBlocks = 48;
  MaximumWmiDrivers = 8;

type
  TWmiDriverSlot = record
    Description: TDriverDescription;
    Matches: array[0..MaximumWmiDriverGuids] of TDeviceMatch;
    Driver: ^TWmiDriver;
  end;
  PWmiDriverSlot = ^TWmiDriverSlot;

var
  Blocks: array[0..MaximumBlocks - 1] of PWmiBlock;
  BlockCount: LongInt;
  { Held around a driver's or handler's routine and around their
    changes (Linux's notify_lock); and over the list. }
  NotifyLock: TMutex;
  NotifyLockReady: Boolean;
  DriverSlots: array[0..MaximumWmiDrivers - 1] of TWmiDriverSlot;
  DriverSlotCount: LongInt;
  GoingRoutineAdded: Boolean;

procedure EnsureLock;
begin
  if not NotifyLockReady then
  begin
    InitializeMutex(NotifyLock);
    NotifyLockReady := True;
  end;
end;

procedure CopyWmiData(Value: Pointer; out Data: TWmiData);
var
  Source: PAmlValue;
  Element: PAmlValue;
  Count: LongWord;
begin
  ZeroMemory(@Data, SizeOf(Data));
  Source := PAmlValue(Value);
  if Source = nil then
    Exit;
  if Source^.Kind = AmlPackage then
  begin
    Data.Kind := WmiDataPackage;
    Data.Integer := Source^.Package^.Count;
    if Source^.Package^.Count = 0 then
      Exit;
    Element := @Source^.Package^.Elements[0];
  end
  else
    Element := Source;
  case Element^.Kind of
    AmlInteger:
      begin
        if Data.Kind = WmiDataNone then
          Data.Kind := WmiDataInteger;
        if Source^.Kind <> AmlPackage then
          Data.Integer := Element^.Integer;
      end;
    AmlString, AmlBuffer:
      begin
        if Data.Kind = WmiDataNone then
        begin
          if Element^.Kind = AmlString then
            Data.Kind := WmiDataString
          else
            Data.Kind := WmiDataBuffer;
        end;
        Data.Length := ValueLength(Element^);
        Count := Data.Length;
        if Count > WmiDataCapacity then
          Count := WmiDataCapacity;
        if Count > 0 then
          CopyMemory(@Data.Bytes[0], ValueData(Element^), Count);
      end;
  end;
end;

{ Evaluates the block's method Name with Count arguments into Output;
  the interpreter's lock taken here. }
function EvaluateBlockMethod(Block: PWmiBlock; Name: PChar; Arguments: PAmlValue; Count: Integer;
  out Output: TWmiData): Boolean;
var
  Value: TAmlValue;
begin
  ZeroMemory(@Output, SizeOf(Output));
  Result := False;
  if (Block = nil) or (Block^.Device = nil) then
    Exit;
  LockAmlInterpreter;
  if EvaluatePath(PAmlNode(Block^.Device), Name, Arguments, Count, Value) then
  begin
    CopyWmiData(@Value, Output);
    ReleaseValue(Value);
    Result := True;
  end;
  UnlockAmlInterpreter;
end;

function WmiEvaluateMethod(Block: PWmiBlock; Instance: Byte; MethodId: LongWord; Input: PByte;
  InputLength: LongWord; out Output: TWmiData): Boolean;
var
  Arguments: array[0..2] of TAmlValue;
  Name: TWmiMethodName;
  Index: Integer;
begin
  ZeroMemory(@Output, SizeOf(Output));
  Result := False;
  if (Block = nil) or ((Block^.Block.Flags and WmiFlagMethod) = 0) or (Block^.Block.InstanceCount <= Instance) then
    Exit;
  Arguments[0] := MakeInteger(Instance);
  Arguments[1] := MakeInteger(MethodId);
  if (Block^.Block.Flags and WmiFlagString) <> 0 then
    Arguments[2] := MakeString(Input, InputLength)
  else
    Arguments[2] := MakeBufferFrom(Input, InputLength);
  WmiBlockMethodName(Block^.Block, 'M', Name);
  Result := EvaluateBlockMethod(Block, @Name[0], @Arguments[0], 3, Output);
  for Index := 0 to 2 do
    ReleaseValue(Arguments[Index]);
end;

function WmiQueryBlock(Block: PWmiBlock; Instance: Byte; out Output: TWmiData): Boolean;
var
  Argument: TAmlValue;
  Name: TWmiMethodName;
  Count: Integer;
begin
  ZeroMemory(@Output, SizeOf(Output));
  Result := False;
  if (Block = nil) or (Block^.Block.InstanceCount <= Instance) or
     ((Block^.Block.Flags and (WmiFlagEvent or WmiFlagMethod)) <> 0) then
    Exit;
  Argument := MakeInteger(Instance);
  Count := 1;
  if (Instance = 0) and Block^.ReadTakesNoArguments then
    Count := 0;
  WmiBlockMethodName(Block^.Block, 'Q', Name);
  Result := EvaluateBlockMethod(Block, @Name[0], @Argument, Count, Output);
  ReleaseValue(Argument);
end;

function WmiSetBlock(Block: PWmiBlock; Instance: Byte; Input: PByte; InputLength: LongWord): Boolean;
var
  Arguments: array[0..1] of TAmlValue;
  Name: TWmiMethodName;
  Output: TWmiData;
begin
  Result := False;
  if (Block = nil) or (Block^.Block.InstanceCount <= Instance) or
     ((Block^.Block.Flags and (WmiFlagEvent or WmiFlagMethod)) <> 0) then
    Exit;
  Arguments[0] := MakeInteger(Instance);
  if (Block^.Block.Flags and WmiFlagString) <> 0 then
    Arguments[1] := MakeString(Input, InputLength)
  else
    Arguments[1] := MakeBufferFrom(Input, InputLength);
  WmiBlockMethodName(Block^.Block, 'S', Name);
  Result := EvaluateBlockMethod(Block, @Name[0], @Arguments[0], 2, Output);
  ReleaseValue(Arguments[0]);
  ReleaseValue(Arguments[1]);
end;

function EnableWmiBlock(Block: PWmiBlock; Enable: Boolean): Boolean;
var
  Name: TWmiMethodName;
  Argument: TAmlValue;
  Output: TWmiData;
begin
  Result := True;
  if (Block^.Block.Flags and WmiFlagMethod) <> 0 then
    Exit;
  if (Block^.Block.Flags and WmiFlagEvent) <> 0 then
    WmiEventEnableName(Block^.Block, Name)
  else
  begin
    if (Block^.Block.Flags and WmiFlagExpensive) = 0 then
      Exit;
    WmiBlockMethodName(Block^.Block, 'C', Name);
  end;
  LockAmlInterpreter;
  { Not every block marked so has the method: as Windows, no error. }
  if FindChild(PAmlNode(Block^.Device), SegmentOf(@Name[0])) = nil then
  begin
    UnlockAmlInterpreter;
    Exit;
  end;
  UnlockAmlInterpreter;
  Argument := MakeInteger(Ord(Enable));
  Result := EvaluateBlockMethod(Block, @Name[0], @Argument, 1, Output);
  ReleaseValue(Argument);
end;

{ --- The list ------------------------------------------------------------------ }

procedure AddWmiBlock(Block: PWmiBlock);
begin
  EnsureLock;
  AcquireMutex(NotifyLock);
  if BlockCount < MaximumBlocks then
  begin
    Blocks[BlockCount] := Block;
    Inc(BlockCount);
    Block^.Live := True;
  end;
  ReleaseMutex(NotifyLock);
end;

procedure RemoveWmiBlocksOf(Device: Pointer);
var
  Index: LongInt;
  Kept: LongInt;
begin
  EnsureLock;
  AcquireMutex(NotifyLock);
  Kept := 0;
  for Index := 0 to BlockCount - 1 do
    if Blocks[Index]^.Device = Device then
      Blocks[Index]^.Live := False
    else
    begin
      Blocks[Kept] := Blocks[Index];
      Inc(Kept);
    end;
  BlockCount := Kept;
  ReleaseMutex(NotifyLock);
end;

function WmiGuidCount(constref Guid: TWmiGuid): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to BlockCount - 1 do
    if WmiGuidsEqual(Blocks[Index]^.Block.Guid, Guid) then
      Inc(Result);
end;

function WmiFindBlock(Guid: PChar): PWmiBlock;
var
  Index: LongInt;
begin
  Result := nil;
  for Index := 0 to BlockCount - 1 do
    if not Blocks[Index]^.Duplicated and WmiGuidMatchesText(Blocks[Index]^.Block.Guid, Guid) then
      Exit(Blocks[Index]);
end;

function WmiEvaluateMethodByGuid(Guid: PChar; Instance: Byte; MethodId: LongWord; Input: PByte;
  InputLength: LongWord; out Output: TWmiData): Boolean;
begin
  Result := WmiEvaluateMethod(WmiFindBlock(Guid), Instance, MethodId, Input, InputLength, Output);
end;

procedure WarnEnable(Block: PWmiBlock; Enable: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('wmi');
  DebugWrite(@Block^.GuidText[0]);
  if Enable then
    DebugWriteLine(': Failed to enable device')
  else
    DebugWriteLine(': Failed to disable device');
  DebugEndMessage;
end;

function WmiQueryBlockByGuid(Guid: PChar; Instance: Byte; out Output: TWmiData): Boolean;
var
  Block: PWmiBlock;
begin
  ZeroMemory(@Output, SizeOf(Output));
  Block := WmiFindBlock(Guid);
  if Block = nil then
    Exit(False);
  if not EnableWmiBlock(Block, True) then
    WarnEnable(Block, True);
  Result := WmiQueryBlock(Block, Instance, Output);
  if not EnableWmiBlock(Block, False) then
    WarnEnable(Block, False);
end;

function WmiSetBlockByGuid(Guid: PChar; Instance: Byte; Input: PByte; InputLength: LongWord): Boolean;
var
  Block: PWmiBlock;
begin
  Block := WmiFindBlock(Guid);
  if Block = nil then
    Exit(False);
  if not EnableWmiBlock(Block, True) then
    WarnEnable(Block, True);
  Result := WmiSetBlock(Block, Instance, Input, InputLength);
  if not EnableWmiBlock(Block, False) then
    WarnEnable(Block, False);
end;

function WmiUnmarshalledLength(constref Data: TWmiData): Int64;
begin
  case Data.Kind of
    WmiDataInteger: Result := 4;
    WmiDataString: Result := 2 + (Int64(Data.Length) + 1) * 2;
    WmiDataBuffer: Result := Data.Length;
  else
    Result := -1;
  end;
end;

function WmiHasGuid(Guid: PChar): Boolean;
begin
  Result := WmiFindBlock(Guid) <> nil;
end;

function WmiInstanceCount(Guid: PChar): LongInt;
var
  Block: PWmiBlock;
begin
  Block := WmiFindBlock(Guid);
  if Block = nil then
    Exit(-1);
  Result := Block^.Block.InstanceCount;
end;

function WmiInstallNotifyHandler(Guid: PChar; Routine: TWmiEventRoutine; Context: Pointer): Boolean;
var
  Block: PWmiBlock;
begin
  EnsureLock;
  Block := WmiFindBlock(Guid);
  if Block = nil then
    Exit(False);
  AcquireMutex(NotifyLock);
  Result := not Assigned(Block^.Handler);
  if Result then
  begin
    Block^.Handler := Routine;
    Block^.HandlerContext := Context;
  end;
  ReleaseMutex(NotifyLock);
  if Result and not EnableWmiBlock(Block, True) then
    WarnEnable(Block, True);
end;

procedure WmiRemoveNotifyHandler(Guid: PChar);
var
  Block: PWmiBlock;
begin
  EnsureLock;
  Block := WmiFindBlock(Guid);
  if Block = nil then
    Exit;
  AcquireMutex(NotifyLock);
  if Assigned(Block^.Handler) then
  begin
    Block^.Handler := nil;
    Block^.HandlerContext := nil;
    ReleaseMutex(NotifyLock);
    if not EnableWmiBlock(Block, False) then
      WarnEnable(Block, False);
    Exit;
  end;
  ReleaseMutex(NotifyLock);
end;

procedure DeliverWmiEvent(Block: PWmiBlock; constref Data: TWmiData);
begin
  EnsureLock;
  AcquireMutex(NotifyLock);
  if Block^.DriverReady and Assigned(Block^.DriverNotify) then
    Block^.DriverNotify(Block, Data, Block^.DriverContext);
  if Assigned(Block^.Handler) then
    Block^.Handler(Block, Data, Block^.HandlerContext);
  ReleaseMutex(NotifyLock);
end;

{ --- Drivers of blocks ----------------------------------------------------------- }

function StartWmiNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Slot: PWmiDriverSlot;
  Block: PWmiBlock;
  Context: Pointer;
begin
  Slot := PWmiDriverSlot(Node^.Driver^.BusRoutine);
  Block := PWmiBlock(SubFunctionInterface(Node));
  if (Slot = nil) or (Block = nil) or not Block^.Live then
  begin
    SetNodeReason(Node, 'its ACPI-WMI device''s driver (acpi-wmi) is not running');
    Exit(DeviceStartFailed);
  end;
  if Block^.Duplicated and not Slot^.Driver^.NoSingleton then
  begin
    SetNodeReason(Node, 'a legacy WMI driver cannot be instantiated multiple times (its GUID is duplicated)');
    Exit(DeviceStartDeclined);
  end;
  if not EnableWmiBlock(Block, True) then
    DebugWriteLine('[wmi] failed to enable the device -- probing anyway');
  Context := nil;
  if Assigned(Slot^.Driver^.Probe) and not Slot^.Driver^.Probe(Block, Context) then
  begin
    EnableWmiBlock(Block, False);
    SetNodeReason(Node, 'its probe did not take the block (the log says why)');
    Exit(DeviceStartDeclined);
  end;
  EnsureLock;
  AcquireMutex(NotifyLock);
  Block^.DriverNotify := Slot^.Driver^.Notify;
  Block^.DriverContext := Context;
  Block^.DriverReady := True;
  ReleaseMutex(NotifyLock);
  Node^.DriverContext := Block;
  Result := DeviceStartOk;
end;

function StopWmiNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Slot: PWmiDriverSlot;
  Block: PWmiBlock;
  Context: Pointer;
begin
  Result := True;
  Slot := PWmiDriverSlot(Node^.Driver^.BusRoutine);
  Block := PWmiBlock(Node^.DriverContext);
  if Block = nil then
    Exit;
  EnsureLock;
  AcquireMutex(NotifyLock);
  Block^.DriverReady := False;
  Context := Block^.DriverContext;
  Block^.DriverNotify := nil;
  Block^.DriverContext := nil;
  ReleaseMutex(NotifyLock);
  if Assigned(Slot^.Driver^.Remove) then
    Slot^.Driver^.Remove(Block, Context);
  if Block^.Live and not EnableWmiBlock(Block, False) then
    DebugWriteLine('[wmi] failed to disable the device');
end;

procedure RemoveWmiNode(Node: PDeviceNode);
begin
  Node^.DriverContext := nil;
end;

{ A module's WMI driver went (Io.DeviceManager's driver going routine,
  after its nodes were stopped): its slot, which points at the module's
  driver record and GUID texts, is cleared and free for the next, as
  Linux's wmi_driver_unregister undoes __wmi_driver_register. }
procedure ForgetWmiDriver(Driver: PDriverDescription);
var
  Index: Integer;
begin
  for Index := 0 to DriverSlotCount - 1 do
    if @DriverSlots[Index].Description = Driver then
      ZeroMemory(@DriverSlots[Index], SizeOf(DriverSlots[Index]));
end;

procedure RegisterWmiDriver(constref Driver: TWmiDriver);
var
  Slot: PWmiDriverSlot;
  Count: Integer;
  Guid: PPChar;
  Index: Integer;
begin
  if not GoingRoutineAdded then
  begin
    AddDriverGoingRoutine(@ForgetWmiDriver);
    GoingRoutineAdded := True;
  end;
  Slot := nil;
  for Index := 0 to DriverSlotCount - 1 do
    if DriverSlots[Index].Driver = nil then
    begin
      Slot := @DriverSlots[Index];
      Break;
    end;
  if Slot = nil then
  begin
    if DriverSlotCount >= MaximumWmiDrivers then
      Exit;
    Slot := @DriverSlots[DriverSlotCount];
    Inc(DriverSlotCount);
  end;
  Slot^.Driver := @Driver;
  Count := 0;
  Guid := Driver.Guids;
  while (Guid <> nil) and (Guid^ <> nil) and (Count < MaximumWmiDriverGuids) do
  begin
    Slot^.Matches[Count] := WmiGuidMatch(Guid^, nil);
    Inc(Count);
    Inc(Guid);
  end;
  Slot^.Matches[Count] := EndOfMatches;
  RegisterBusDriver(Slot^.Description, DeviceBusSubFunction, Driver.Name, @Slot^.Matches[0], DeviceServiceIoSystem,
    @StartWmiNode);
  Slot^.Description.BusRoutine := Slot;
  Slot^.Description.StopDevice := @StopWmiNode;
  Slot^.Description.RemoveDevice := @RemoveWmiNode;
  { The description is the core's, the driver the module's: it is the
    module's driver (its unload unregisters it, and ForgetWmiDriver
    clears the slot). }
  SetDriverOwnerAddress(Slot^.Description, @Driver);
end;

end.
