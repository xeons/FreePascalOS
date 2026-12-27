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
  I2C buses: the controllers (Drivers.DesignWareI2c: AMD's, and Intel's
  LPSS ones through Drivers.IntelLpssI2c) and the devices on
  them, which an I2cSerialBus resource places: the controller's path,
  the device's address and the bus speed it wants.

  A controller registers its bus with two routines: Prepare, run once
  before the first transfer (the timing for a speed: a controller with
  no device on it is never touched), and Transfer: a write, a read or a
  write then a read with a repeated start between (a register's address
  then its contents), at one address. Transfers on a bus take turns (a
  mutex), so several drivers may share it; they wait, so they are made
  from threads.

  A controller that is an SMBus host rather than an I2C master (Intel's
  i801: Drivers.I801Smbus) registers an Smbus routine and its
  functionality (Linux's I2C_FUNC_* as DriverI2cFunction*) instead of
  plain transfers; I2cTransfer on it fails I2cUnsupported. On an I2C
  controller I2cSmbusTransfer is carried out as I2C transfers
  (Io.I2cSmbus, Linux's i2c_smbus_xfer_emulated).

  Runtime power: the controller's node is held around each transfer and
  the setup, taken before the bus's turn (i2c_dw_xfer_common's
  PM_RUNTIME_ACQUIRE_AUTOSUSPEND, i801_access's pm_runtime_get_sync and
  pm_runtime_put_autosuspend), so it is up for it and suspends once its
  delay passes after the last one. A controller whose driver does not
  take part is not affected.
}
unit Io.I2cBuses;

{$mode objfpc}

interface

uses
  Kernel.Mutex,
  Io.PlatformDevices;

const
  { An Intel PCH has up to eight LPSS I2C functions. }
  MaximumI2cBuses = 12;
  I2cStandardSpeed = 100000;
  I2cFastSpeed = 400000;
  I2cFastPlusSpeed = 1000000;

type
  TI2cResult = (
    I2cDone,
    { Nobody answered at the address. }
    I2cNoAnswer,
    { The device refused a byte written. }
    I2cDataRefused,
    { Another controller won the bus. }
    I2cArbitrationLost,
    I2cTimedOut,
    { Anything else the controller reported. }
    I2cFailed,
    I2cBadRequest,
    { The controller cannot carry it out (plain I2C on an SMBus host). }
    I2cUnsupported,
    { The device answered against the protocol (a block count out of
      range). }
    I2cProtocolError);

  PI2cBus = ^TI2cBus;

  { Speed: hertz. }
  TI2cPrepareRoutine = function(Bus: PI2cBus; Speed: LongWord): Boolean;
  TI2cTransferRoutine = function(Bus: PI2cBus; Address: Word; WriteData: PByte; WriteLength: LongWord;
    ReadData: PByte; ReadLength: LongWord): TI2cResult;
  { An SMBus transaction (Protocol DriverSmbus*), its data as
    Abi.Drivers.inc lays it out (Io.I2cSmbus): DataLength in, the bytes
    of data read out. }
  TI2cSmbusRoutine = function(Bus: PI2cBus; Address: Word; Protocol: LongWord; IsRead: Boolean; Command: Byte;
    Data: PByte; var DataLength: LongWord): TI2cResult;

  { How the bus's transfers went since they were last taken
    (TakeI2cBusStatistics): the controller driver keeps them. }
  TI2cBusStatistics = record
    Transfers: QWord;
    { All their time, and the longest one's (nanoseconds). }
    TransferNanoseconds: QWord;
    LongestTransfer: QWord;
    { Polled transfers' sleeps, and how long the longest of them (asked
      for a millisecond) really took. }
    Sleeps: QWord;
    LongestSleep: QWord;
    { The controller's interrupts its handler took, the waits that
      timed out with one due and not taken, and the longest time from
      the handler to the waiting thread running again. }
    Interrupts: QWord;
    MissedInterrupts: QWord;
    LongestWake: QWord;
    { Transfers waited on the interrupt (else polled). }
    InterruptDriven: Boolean;
  end;

  TI2cBus = record
    Name: PChar;
    { The controller's ACPI device, and its device node (a PDeviceNode:
      the ACPI node, or the PCI function's for an LPSS controller). }
    Device: PPlatformDevice;
    Node: Pointer;
    { The controller's own device node, held around each transfer
      (runtime power); nil: none held. }
    PowerNode: Pointer;
    Prepare: TI2cPrepareRoutine;
    Transfer: TI2cTransferRoutine;
    { An SMBus host's (nil: SMBus carried out as I2C transfers), and what
      it can do (DriverI2cFunction*; 0: I2C with SMBus emulated). }
    Smbus: TI2cSmbusRoutine;
    Functionality: LongWord;
    { The controller's kind ("designware", "i801"). }
    Kind: PChar;
    Context: Pointer;
    { Taken around each transfer. }
    Turn: TMutex;
    IsPrepared: Boolean;
    PreparedSpeed: LongWord;
    Transfers: QWord;
    Failures: QWord;
    { Changed under Turn. }
    Statistics: TI2cBusStatistics;
  end;

{ From the controller driver's start: the bus is there, and the devices
  the namespace places on it become device nodes below Bus^.Node
  (Io.I2cBusNodes). }
procedure RegisterI2cBus(Bus: PI2cBus);
{ From the controller driver's stop: the nodes of the devices on it are
  removed (their drivers stopped first) and the bus taken off the list
  (Linux's i2c_del_adapter); False, and it stays, while a driver has one
  of its devices. No transfer runs on it after this returns. }
function UnregisterI2cBus(Bus: PI2cBus): Boolean;
{ The bus registered for Device's I2cSerialBus Source, or nil. }
function FindI2cBus(Device: PPlatformDevice; Source: PChar): PI2cBus;
{ Brings the bus up for Speed (once: later calls keep the first speed);
  False if the controller could not be. }
function PrepareI2cBus(Bus: PI2cBus; Speed: LongWord): Boolean;
{ After a suspend (the controller may have lost its settings): the next
  PrepareI2cBus sets it up again. }
procedure ForgetI2cBusSetup(Bus: PI2cBus);
{ WriteLength bytes then (repeated start) ReadLength bytes at Address;
  either may be 0. Threads only. }
function I2cTransfer(Bus: PI2cBus; Address: Word; WriteData: PByte; WriteLength: LongWord; ReadData: PByte;
  ReadLength: LongWord): TI2cResult;
function I2cResultText(Outcome: TI2cResult): PChar;
{ An SMBus transaction at Address (Io.I2cSmbus lays the data out; Data
  has room for SmbusDataCapacity bytes). Threads only. }
function I2cSmbusTransfer(Bus: PI2cBus; Address: Word; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): TI2cResult;
{ What the bus can carry out (DriverI2cFunction*). }
function I2cBusFunctionality(Bus: PI2cBus): LongWord;
{ The Abi error of an outcome (Linux's errno for it). }
function I2cResultError(Outcome: TI2cResult): LongInt;
{ The registered buses (for the drivers listing). }
function I2cBusCount: Integer;
function I2cBusAt(Index: Integer): PI2cBus;
{ The bus's statistics since the last call, which starts them again
  (InterruptDriven is kept). Threads only (takes the bus's turn). }
procedure TakeI2cBusStatistics(Bus: PI2cBus; out Statistics: TI2cBusStatistics);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Io.I2cSmbus,
  Io.DeviceNodes,
  Io.RuntimePower,
  Io.PlatformConnections,
  Io.I2cBusNodes;

procedure HoldController(Bus: PI2cBus);
begin
  if Bus^.PowerNode <> nil then
    HoldDevicePower(PDeviceNode(Bus^.PowerNode));
end;

procedure ReleaseController(Bus: PI2cBus);
begin
  if Bus^.PowerNode <> nil then
    ReleaseDevicePower(PDeviceNode(Bus^.PowerNode));
end;

var
  Buses: array[0..MaximumI2cBuses - 1] of PI2cBus;
  BusCount: Integer;

procedure RegisterI2cBus(Bus: PI2cBus);
begin
  if BusCount >= MaximumI2cBuses then
    Exit;
  InitializeMutex(Bus^.Turn);
  Buses[BusCount] := Bus;
  Inc(BusCount);
  if Bus^.Node <> nil then
    CreateI2cDeviceNodes(Bus^.Device, Bus^.Node);
end;

function UnregisterI2cBus(Bus: PI2cBus): Boolean;
var
  Index: Integer;
  Found: Integer;
begin
  if (Bus^.Node <> nil) and not RemoveI2cDeviceNodes(PDeviceNode(Bus^.Node)) then
    Exit(False);
  Found := -1;
  for Index := 0 to BusCount - 1 do
    if Buses[Index] = Bus then
      Found := Index;
  if Found >= 0 then
  begin
    for Index := Found to BusCount - 2 do
      Buses[Index] := Buses[Index + 1];
    Dec(BusCount);
    Buses[BusCount] := nil;
  end;
  { A transfer begun before (a driver that never had a node) ends first. }
  AcquireMutex(Bus^.Turn);
  Bus^.IsPrepared := False;
  ReleaseMutex(Bus^.Turn);
  Result := True;
end;

function FindI2cBus(Device: PPlatformDevice; Source: PChar): PI2cBus;
var
  Target: PPlatformDevice;
  Index: Integer;
begin
  Result := nil;
  Target := FindConnectedPlatformDevice(Device, Source);
  if Target = nil then
    Exit;
  for Index := 0 to BusCount - 1 do
    if Buses[Index]^.Device = Target then
      Exit(Buses[Index]);
end;

procedure ForgetI2cBusSetup(Bus: PI2cBus);
begin
  AcquireMutex(Bus^.Turn);
  Bus^.IsPrepared := False;
  ReleaseMutex(Bus^.Turn);
end;

function PrepareI2cBus(Bus: PI2cBus; Speed: LongWord): Boolean;
begin
  HoldController(Bus);
  AcquireMutex(Bus^.Turn);
  if not Bus^.IsPrepared then
  begin
    Bus^.IsPrepared := Bus^.Prepare(Bus, Speed);
    if Bus^.IsPrepared then
      Bus^.PreparedSpeed := Speed;
  end;
  Result := Bus^.IsPrepared;
  ReleaseMutex(Bus^.Turn);
  ReleaseController(Bus);
end;

function I2cTransfer(Bus: PI2cBus; Address: Word; WriteData: PByte; WriteLength: LongWord; ReadData: PByte;
  ReadLength: LongWord): TI2cResult;
begin
  if (Bus = nil) or not Bus^.IsPrepared or ((WriteLength = 0) and (ReadLength = 0)) then
    Exit(I2cBadRequest);
  if not Assigned(Bus^.Transfer) then
    Exit(I2cUnsupported);
  { A fenced driver's stale call (Io.DeviceStopping's fence): the
    device is not reached. }
  if NodeCallerIsFenced then
    Exit(I2cFailed);
  HoldController(Bus);
  AcquireMutex(Bus^.Turn);
  Result := Bus^.Transfer(Bus, Address, WriteData, WriteLength, ReadData, ReadLength);
  Inc(Bus^.Transfers);
  if Result <> I2cDone then
    Inc(Bus^.Failures);
  ReleaseMutex(Bus^.Turn);
  ReleaseController(Bus);
end;

function I2cBusFunctionality(Bus: PI2cBus): LongWord;
begin
  if Bus = nil then
    Exit(0);
  if Bus^.Functionality <> 0 then
    Result := Bus^.Functionality
  else
    Result := EmulatedSmbusFunctionality;
end;

function I2cSmbusTransfer(Bus: PI2cBus; Address: Word; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): TI2cResult;
var
  Plan: TSmbusEmulation;
  Read: array[0..SmbusDataCapacity] of Byte;
begin
  if (Bus = nil) or not Bus^.IsPrepared or (SmbusInputLength(Protocol, IsRead, Data, DataLength) < 0) then
    Exit(I2cBadRequest);
  if (I2cBusFunctionality(Bus) and SmbusFunctionOf(Protocol, IsRead)) = 0 then
    Exit(I2cUnsupported);
  if Assigned(Bus^.Smbus) then
  begin
    HoldController(Bus);
    AcquireMutex(Bus^.Turn);
    Result := Bus^.Smbus(Bus, Address, Protocol, IsRead, Command, Data, DataLength);
    Inc(Bus^.Transfers);
    if Result <> I2cDone then
      Inc(Bus^.Failures);
    ReleaseMutex(Bus^.Turn);
    ReleaseController(Bus);
    Exit;
  end;
  case PlanEmulatedSmbus(Protocol, IsRead, Command, Data, DataLength, Plan) of
    ErrorNone: ;
    ErrorUnsupported: Exit(I2cUnsupported);
  else
    Exit(I2cBadRequest);
  end;
  if Plan.WriteLength = 0 then
    Result := I2cTransfer(Bus, Address, nil, 0, @Read[0], Plan.ReadLength)
  else
    Result := I2cTransfer(Bus, Address, @Plan.Write[0], Plan.WriteLength, @Read[0], Plan.ReadLength);
  if Result = I2cDone then
    FinishEmulatedSmbus(Protocol, IsRead, Plan, @Read[0], Data, DataLength)
  else
    DataLength := 0;
end;

function I2cResultError(Outcome: TI2cResult): LongInt;
begin
  case Outcome of
    I2cDone: Result := ErrorNone;
    I2cNoAnswer: Result := ErrorNoSuchAddress;
    I2cDataRefused: Result := ErrorIo;
    I2cArbitrationLost: Result := ErrorWouldBlock;
    I2cTimedOut: Result := ErrorTimedOut;
    I2cBadRequest: Result := ErrorInvalidArgument;
    I2cUnsupported: Result := ErrorUnsupported;
    I2cProtocolError: Result := ErrorProtocol;
  else
    Result := ErrorIo;
  end;
end;

function I2cBusCount: Integer;
begin
  Result := BusCount;
end;

function I2cBusAt(Index: Integer): PI2cBus;
begin
  if (Index < 0) or (Index >= BusCount) then
    Exit(nil);
  Result := Buses[Index];
end;

procedure TakeI2cBusStatistics(Bus: PI2cBus; out Statistics: TI2cBusStatistics);
var
  InterruptDriven: Boolean;
begin
  AcquireMutex(Bus^.Turn);
  Statistics := Bus^.Statistics;
  InterruptDriven := Bus^.Statistics.InterruptDriven;
  ZeroMemory(@Bus^.Statistics, SizeOf(Bus^.Statistics));
  Bus^.Statistics.InterruptDriven := InterruptDriven;
  ReleaseMutex(Bus^.Turn);
end;

function I2cResultText(Outcome: TI2cResult): PChar;
begin
  case Outcome of
    I2cDone: Result := 'done';
    I2cNoAnswer: Result := 'no answer at the address';
    I2cDataRefused: Result := 'data refused';
    I2cArbitrationLost: Result := 'arbitration lost';
    I2cTimedOut: Result := 'timed out';
    I2cBadRequest: Result := 'bad request';
    I2cUnsupported: Result := 'not supported by the controller';
    I2cProtocolError: Result := 'protocol error';
  else
    Result := 'failed';
  end;
end;

end.
