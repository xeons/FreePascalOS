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
  The classes a user-mode driver publishes besides the test class
  (docs/architecture/driver-framework-user-mode.md, "The relay"): a
  keyboard light (Relay.LightClass), a game controller
  (Relay.GamepadClass), a camera (Relay.CameraClass, which keeps its
  own camera event and fill reads posted) and a serial port
  (Relay.SerialClass, which keeps its own event and receive reads
  posted), a hardware random number generator (Relay.RandomClass), an
  input device (Relay.InputClass) and a block device
  (Relay.BlockClass), each keeping its own reads posted (1.5). A driver of a user-mode class service (DriverClassService)
  publishes nothing here.

  What the driver publishes comes up the ring as class events: the relay
  keeps EventReadsPosted reads of DriverControlClassEvent posted (no
  deadline), the driver completes one with a TAbiDriverClassEvent when
  it has something to say (a light found, a controller's state), and the
  relay hands the event to the class part and posts the read again. What
  the framework asks of the driver goes down as the class's requests
  (DriverControlLight*, DriverControlGamepad*), sent by the class part
  from the worker (ServeClass). Nothing the frameworks call here waits
  for the driver host: a class routine notes what is wanted and wakes
  the worker.

  After a restart the posted reads are sent again to the new instance
  with everything else waiting, and the class part applies again what
  was set through it (a light's level, a controller's rumble and
  lights); after a removal its registrations are withdrawn
  (WithdrawClass), with nothing posted any more.
}
unit Relay.Classes;

{$mode objfpc}

interface

uses
  Relay.Types;

{ The class state of a relay publishing ClassKind; False if memory ran
  out. Made with the relay (the kernel's, like it). }
function InitializeClass(Relay: PRelay): Boolean;
{ The driver instance runs: the event reads are posted, and what was set
  is applied again. Worker. }
procedure ClassInstanceRunning(Relay: PRelay);
{ The worker's turn: requests the class part owes the driver. }
procedure ServeClass(Relay: PRelay);
{ The device is gone: the class's registrations are taken back. Worker,
  after the requests were failed. }
procedure WithdrawClass(Relay: PRelay);

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Events,
  Io.Manager,
  Relay.Requests,
  Relay.LightClass,
  Relay.GamepadClass,
  Relay.SensorClass,
  Relay.CameraClass,
  Relay.SerialClass,
  PendingDriversAbi,
  Relay.RandomClass,
  Relay.InputClass,
  Relay.BlockClass;

const
  EventReadsPosted = 4;

type
  TEventRead = record
    Request: TIoRequest;
    Event: TAbiDriverClassEvent;
    { A sensor's reads (DriverControlSensorEvent) take this instead. }
    Sensor: TAbiDriverSensorEvent;
    Relay: PRelay;
    Posted: Boolean;
  end;
  PEventRead = ^TEventRead;

  PClassState = ^TClassState;
  TClassState = record
    Reads: array[0..EventReadsPosted - 1] of TEventRead;
    Withdrawn: Boolean;
  end;

function StateOf(Relay: PRelay): PClassState;
begin
  Result := PClassState(Relay^.ClassState);
end;

procedure PostRead(Read: PEventRead); forward;

procedure TakeEvent(Request: PIoRequest);
var
  Read: PEventRead;
  Relay: PRelay;
begin
  Read := PEventRead(Request^.CompletionContext);
  Relay := Read^.Relay;
  Read^.Posted := False;
  if StateOf(Relay)^.Withdrawn then
    Exit;
  if Relay^.ClassKind = DriverClassSensor then
  begin
    if (Request^.Status = ErrorNone) and (Request^.Information >= SizeOf(LongWord) * 2) and
       (Read^.Sensor.Size >= SizeOf(TAbiDriverSensorEvent)) then
      TakeSensorEvent(Relay, Read^.Sensor);
  end
  else if (Request^.Status = ErrorNone) and (Request^.Information >= SizeOf(LongWord) * 2) and
     (Read^.Event.Size >= SizeOf(TAbiDriverClassEvent)) then
    case Relay^.ClassKind of
      DriverClassKeyboardLight: TakeLightEvent(Relay, Read^.Event);
      DriverClassGamepad: TakeGamepadEvent(Relay, Read^.Event);
    end;
  { Failed with the device (ErrorNoDevice): nothing more is posted; a
    read refused (ErrorInterrupted, a malformed event) goes again. }
  if Request^.Status <> ErrorNoDevice then
    PostRead(Read);
end;

procedure PostRead(Read: PEventRead);
begin
  if Read^.Posted then
    Exit;
  FillMemory(@Read^.Request, SizeOf(TIoRequest), 0);
  FillMemory(@Read^.Event, SizeOf(TAbiDriverClassEvent), 0);
  Read^.Request.Operation := IoFunctionRead;
  Read^.Request.Device := Read^.Relay^.ClassDevice;
  if Read^.Relay^.ClassKind = DriverClassSensor then
  begin
    FillMemory(@Read^.Sensor, SizeOf(TAbiDriverSensorEvent), 0);
    Read^.Request.Buffer := @Read^.Sensor;
    Read^.Request.Length := SizeOf(TAbiDriverSensorEvent);
    Read^.Request.ControlCode := DriverControlSensorEvent;
  end
  else
  begin
    Read^.Request.Buffer := @Read^.Event;
    Read^.Request.Length := SizeOf(TAbiDriverClassEvent);
    Read^.Request.ControlCode := DriverControlClassEvent;
  end;
  Read^.Request.Status := StatusPending;
  Read^.Request.CompletionRoutine := @TakeEvent;
  Read^.Request.CompletionContext := Read;
  Read^.Posted := True;
  if SendRelayRequest(Read^.Relay, Read^.Request) <> StatusPending then
    Read^.Posted := False;
end;

function InitializeClass(Relay: PRelay): Boolean;
var
  Index: LongInt;
  State: PClassState;
begin
  Result := True;
  if Relay^.ClassKind = DriverClassCamera then
    Exit(InitializeCameraClass(Relay));
  if Relay^.ClassKind = DriverClassRandom then
    Exit(InitializeRandomClass(Relay));
  if Relay^.ClassKind = DriverClassInput then
    Exit(InitializeInputClass(Relay));
  if Relay^.ClassKind = DriverClassBlock then
    Exit(InitializeBlockClass(Relay));
  if Relay^.ClassKind = DriverClassSerial then
    Exit(InitializeSerialClass(Relay));
  if not (Relay^.ClassKind in [DriverClassKeyboardLight, DriverClassGamepad, DriverClassSensor]) then
    Exit;
  if Relay^.ClassState = nil then
    Relay^.ClassState := AllocateZeroedKernelMemory(SizeOf(TClassState))
  else
    FillMemory(Relay^.ClassState, SizeOf(TClassState), 0);
  State := StateOf(Relay);
  if State = nil then
    Exit(False);
  for Index := 0 to EventReadsPosted - 1 do
    State^.Reads[Index].Relay := Relay;
  case Relay^.ClassKind of
    DriverClassKeyboardLight: Result := InitializeLightClass(Relay);
    DriverClassGamepad: Result := InitializeGamepadClass(Relay);
    DriverClassSensor: Result := InitializeSensorClass(Relay);
  end;
end;

procedure ClassInstanceRunning(Relay: PRelay);
var
  Index: LongInt;
  State: PClassState;
begin
  if Relay^.ClassKind = DriverClassCamera then
  begin
    CameraInstanceRunning(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassRandom then
  begin
    RandomInstanceRunning(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassInput then
  begin
    InputInstanceRunning(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassBlock then
  begin
    BlockInstanceRunning(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassSerial then
  begin
    SerialInstanceRunning(Relay);
    Exit;
  end;
  State := StateOf(Relay);
  if (State = nil) or State^.Withdrawn then
    Exit;
  { Reads posted before stay posted (sent again to this instance). }
  for Index := 0 to EventReadsPosted - 1 do
    PostRead(@State^.Reads[Index]);
  case Relay^.ClassKind of
    DriverClassKeyboardLight: LightInstanceRunning(Relay);
    DriverClassGamepad: GamepadInstanceRunning(Relay);
  end;
end;

procedure ServeClass(Relay: PRelay);
var
  State: PClassState;
begin
  if Relay^.ClassKind = DriverClassCamera then
  begin
    ServeCameraClass(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassRandom then
  begin
    ServeRandomClass(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassInput then
  begin
    ServeInputClass(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassBlock then
  begin
    ServeBlockClass(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassSerial then
  begin
    ServeSerialClass(Relay);
    Exit;
  end;
  State := StateOf(Relay);
  if (State = nil) or State^.Withdrawn then
    Exit;
  case Relay^.ClassKind of
    DriverClassKeyboardLight: ServeLightClass(Relay);
    DriverClassGamepad: ServeGamepadClass(Relay);
  end;
end;

procedure WithdrawClass(Relay: PRelay);
var
  State: PClassState;
begin
  if Relay^.ClassKind = DriverClassCamera then
  begin
    WithdrawCameraClass(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassRandom then
  begin
    WithdrawRandomClass(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassInput then
  begin
    WithdrawInputClass(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassBlock then
  begin
    WithdrawBlockClass(Relay);
    Exit;
  end;
  if Relay^.ClassKind = DriverClassSerial then
  begin
    WithdrawSerialClass(Relay);
    Exit;
  end;
  State := StateOf(Relay);
  if (State = nil) or State^.Withdrawn then
    Exit;
  State^.Withdrawn := True;
  case Relay^.ClassKind of
    DriverClassKeyboardLight: WithdrawLightClass(Relay);
    DriverClassGamepad: WithdrawGamepadClass(Relay);
    DriverClassSensor: WithdrawSensorClass(Relay);
  end;
end;

end.
