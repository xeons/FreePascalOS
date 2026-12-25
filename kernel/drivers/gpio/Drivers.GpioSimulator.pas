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
  A GPIO controller with no hardware behind it, for the tests (Linux's
  gpio-sim): the ACPI device FPOS0002 (the user-mode driver test's
  SSDT declares one, \_SB.GSIM), driven only with driver.test=gpio.

  Its eight lines are inputs pulled low until a test pulls them
  (PullGpioSimulatorLine, from /dev/relays' ControlRelayGpioSimulator):
  a line made an output reads what was written. A connected interrupt
  line fires on the edge it was connected for (rising for active high,
  falling for active low, both for ActiveBoth) or, level triggered,
  whenever it is pulled to its active level while unmasked, and again
  when unmasked while still active. The handler is called from the
  pulling thread, which the interrupt rules allow of a handler (it runs
  at any level).
}
unit Drivers.GpioSimulator;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

procedure RegisterGpioSimulatorDriver;
{ The test's pull of Pin to Value (-1: none) and the line's state;
  ErrorNotFound without the simulator. }
function PullGpioSimulatorLine(var Line: TAbiRelayGpioSimulator): LongInt;

implementation

uses
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Firmware.AcpiConnections,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Io.GpioControllers,
  Io.DeviceNodes,
  Relay.Index,
  Debug.Output,
  Relay.Admin;

const
  SimulatedPins = 8;

type
  TSimulatedPin = record
    Pulled: Boolean;
    Output: Boolean;
    Written: Boolean;
    Connected: Boolean;
    Masked: Boolean;
    LevelTriggered: Boolean;
    Polarity: Byte;
    Handler: TGpioInterruptHandler;
    Context: Pointer;
  end;

var
  Controller: TGpioController;
  Pins: array[0..SimulatedPins - 1] of TSimulatedPin;
  Lock: TSpinLock;
  Present: Boolean = False;

function LevelOf(Pin: LongWord): Boolean;
begin
  if Pins[Pin].Output then
    Result := Pins[Pin].Written
  else
    Result := Pins[Pin].Pulled;
end;

function IsActive(Pin: LongWord): Boolean;
begin
  if Pins[Pin].Polarity = GpioActiveLow then
    Result := not LevelOf(Pin)
  else
    Result := LevelOf(Pin);
end;

function ConnectPin(Owner: PGpioController; Pin: LongWord; constref Connection: TAcpiGpioConnection;
  Handler: TGpioInterruptHandler; Context: Pointer): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := Pin < SimulatedPins;
  if not Result then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  Pins[Pin].Connected := True;
  Pins[Pin].Masked := False;
  Pins[Pin].LevelTriggered := Connection.LevelTriggered;
  Pins[Pin].Polarity := Connection.Polarity;
  Pins[Pin].Handler := Handler;
  Pins[Pin].Context := Context;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

procedure DisconnectPin(Owner: PGpioController; Pin: LongWord);
var
  PreviousLevel: TPriorityLevel;
begin
  if Pin >= SimulatedPins then
    Exit;
  PreviousLevel := AcquireSpinLock(Lock);
  Pins[Pin].Connected := False;
  Pins[Pin].Masked := True;
  Pins[Pin].Handler := nil;
  Pins[Pin].Context := nil;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

{ The handler to call now (nil: none), the lock held. }
function DueLocked(Pin: LongWord; out Context: Pointer): TGpioInterruptHandler;
begin
  Result := nil;
  Context := nil;
  if Pins[Pin].Connected and not Pins[Pin].Masked and Assigned(Pins[Pin].Handler) then
  begin
    Result := Pins[Pin].Handler;
    Context := Pins[Pin].Context;
  end;
end;

procedure SetPinMasked(Owner: PGpioController; Pin: LongWord; Masked: Boolean);
var
  PreviousLevel: TPriorityLevel;
  Handler: TGpioInterruptHandler;
  Context: Pointer;
begin
  if Pin >= SimulatedPins then
    Exit;
  Handler := nil;
  PreviousLevel := AcquireSpinLock(Lock);
  Pins[Pin].Masked := Masked;
  if not Masked and Pins[Pin].LevelTriggered and IsActive(Pin) then
    Handler := DueLocked(Pin, Context);
  ReleaseSpinLock(Lock, PreviousLevel);
  if Assigned(Handler) then
    Handler(Context);
end;

function ReadPin(Owner: PGpioController; Pin: LongWord): Boolean;
begin
  Result := (Pin < SimulatedPins) and LevelOf(Pin);
end;

procedure WritePin(Owner: PGpioController; Pin: LongWord; High: Boolean);
begin
  if Pin < SimulatedPins then
    Pins[Pin].Written := High;
end;

function SetPinDirection(Owner: PGpioController; Pin: LongWord; Output, High: Boolean): Boolean;
begin
  Result := Pin < SimulatedPins;
  if not Result then
    Exit;
  if Output then
    Pins[Pin].Written := High;
  Pins[Pin].Output := Output;
end;

function PullGpioSimulatorLine(var Line: TAbiRelayGpioSimulator): LongInt;
var
  PreviousLevel: TPriorityLevel;
  WasActive: Boolean;
  Handler: TGpioInterruptHandler;
  Context: Pointer;
  Pin: LongWord;
begin
  if not Present then
    Exit(ErrorNotFound);
  Pin := Line.Pin;
  if Pin >= SimulatedPins then
    Exit(ErrorInvalidArgument);
  Handler := nil;
  PreviousLevel := AcquireSpinLock(Lock);
  if Line.Value >= 0 then
  begin
    WasActive := IsActive(Pin);
    Pins[Pin].Pulled := Line.Value <> 0;
    if not Pins[Pin].Output then
      if (Pins[Pin].LevelTriggered and IsActive(Pin)) or
         (not Pins[Pin].LevelTriggered and ((Pins[Pin].Polarity = GpioActiveBoth) and (WasActive <> IsActive(Pin)) or
         (not WasActive and IsActive(Pin)))) then
        Handler := DueLocked(Pin, Context);
  end;
  Line.Level := Ord(LevelOf(Pin));
  Line.Output := Ord(Pins[Pin].Output);
  Line.Connected := Ord(Pins[Pin].Connected);
  ReleaseSpinLock(Lock, PreviousLevel);
  if Assigned(Handler) then
    Handler(Context);
  Result := ErrorNone;
end;

function ProbeGpioSimulator(Device: PPlatformDevice): Boolean;
begin
  Result := False;
  if not DriverTestOptionHas('gpio') or Present then
    Exit;
  FillMemory(@Pins[0], SizeOf(Pins), 0);
  InitializeSpinLock(Lock);
  FillMemory(@Controller, SizeOf(Controller), 0);
  Controller.Name := 'gpio-sim';
  Controller.Device := Device;
  Controller.PinCount := SimulatedPins;
  Controller.Connect := @ConnectPin;
  Controller.Disconnect := @DisconnectPin;
  Controller.SetMasked := @SetPinMasked;
  Controller.ReadPin := @ReadPin;
  Controller.WritePin := @WritePin;
  Controller.SetDirection := @SetPinDirection;
  RegisterGpioController(@Controller);
  Present := True;
  DebugBeginMessage;
  DebugWriteTag('gpio');
  DebugWrite('GPIO simulator ');
  DebugWrite(@Device^.Path[0]);
  DebugWriteLine(': 8 lines (driver.test=gpio)');
  DebugEndMessage;
  Result := True;
end;

const
  SimulatorIds: array[0..1] of PChar = ('FPOS0002', nil);
  SimulatorDriver: TPlatformDriver = (Name: 'gpio-sim'; Ids: @SimulatorIds[0]; Probe: @ProbeGpioSimulator);

{ A line still connected (a consumer bound) keeps it running. }
function RefuseGpioSimulator(Device: PPlatformDevice): PChar;
begin
  Result := nil;
  if Present then
    Result := GpioControllerStopRefusal(@Controller);
end;

{ As the gpio-sim's removal: the controller unregistered (its consumers
  stopped first and gave their lines back); the pins forgotten. }
function StopGpioSimulator(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  if not Present then
    Exit(True);
  if not UnregisterGpioController(@Controller) then
    Exit(False);
  Present := False;
  Result := True;
end;

procedure RemoveGpioSimulator(Device: PPlatformDevice; Node: PDeviceNode);
begin
  FillMemory(@Pins[0], SizeOf(Pins), 0);
end;

procedure RegisterGpioSimulatorDriver;
begin
  RegisterAcpiPlatformDriver(SimulatorDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  { docs/architecture/stop-and-start.md }
  SetAcpiPlatformDriverStop(SimulatorDriver, @StopGpioSimulator, @RemoveGpioSimulator, @RefuseGpioSimulator, nil);
  { The tests pull its lines through the relay's admin device. }
  SetGpioSimulatorPull(@PullGpioSimulatorLine);
end;

end.
