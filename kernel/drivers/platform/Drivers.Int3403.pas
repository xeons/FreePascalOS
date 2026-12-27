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
  int3403 thermal: Intel's DPTF participants (INT3403, INTC1043,
  INTC1046, INTC1062, INTC1069, INTC10A1, INTC10D5, INTC10FD,
  INTC10F4), as Linux 7.3.7's int3403_thermal.c. A device whose _TMP
  answers is a sensor; otherwise PTYP says: 03h sensor, 0Bh charger,
  0Ch battery, anything else is not this driver's. A sensor is an
  INT340x thermal zone (Drivers.Int340xZones) with Notify 90h (read it)
  and 81h (trip points changed: read them again, then the zone); 80h is
  ignored; failing to install the handler fails the sensor. A charger
  or battery with a PPSS package is a cooling device of PPSS's count
  minus one states, set with SPPC and read with PPPC; in percent here
  (Power.Cooling): the lowest state at or above it. Stopping takes the
  zone or the cooling device away.
}
unit Drivers.Int3403;

{$mode objfpc}

interface

procedure RegisterInt3403Driver;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiFanStates,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiNamespace,
  Io.AcpiPlatformDrivers,
  Io.AcpiDeviceNotify,
  Power.Cooling,
  Drivers.Int340xZones,
  Debug.Output;

const
  TypeSensor = $03;
  TypeCharger = $0B;
  TypeBattery = $0C;
  PerformanceChanged = $80;
  TripPointsChanged = $81;
  ThermalEvent = $90;

type
  PParticipant = ^TParticipant;
  TParticipant = record
    Device: PPlatformDevice;
    Node: PAmlNode;
    Kind: QWord;
    Zone: PInt340xZone;
    MaximumState: LongWord;
    Notified: Boolean;
    CoolingNumber: Integer;
  end;

procedure NoteParticipant(Context: Pointer; Value: LongWord);
var
  Participant: PParticipant;
begin
  Participant := PParticipant(Context);
  if (Participant^.Kind <> TypeSensor) or (Participant^.Zone = nil) then
    Exit;
  case Value of
    PerformanceChanged: ;
    ThermalEvent: UpdateInt340xZone(Participant^.Zone);
    TripPointsChanged:
      begin
        UpdateInt340xTrips(Participant^.Zone);
        UpdateInt340xZone(Participant^.Zone);
      end;
  end;
end;

function SetPerformanceState(Context: Pointer; Percent: LongWord): Boolean;
var
  Participant: PParticipant;
  Argument: TAmlValue;
  Ignored: TAmlValue;
begin
  Participant := PParticipant(Context);
  Argument := MakeInteger(FanStateForPercent(Participant^.MaximumState, Percent));
  LockAmlInterpreter;
  Result := EvaluatePath(Participant^.Node, 'SPPC', @Argument, 1, Ignored);
  if Result then
    ReleaseValue(Ignored);
  UnlockAmlInterpreter;
end;

function AddCooling(Participant: PParticipant): Boolean;
var
  Value: TAmlValue;
  Known: Boolean;
  Name: array[0..4] of Char;
  Count: LongWord;
begin
  LockAmlInterpreter;
  Known := EvaluatePath(Participant^.Node, 'PPSS', nil, 0, Value);
  Count := 0;
  if Known then
  begin
    Known := (Value.Kind = AmlPackage) and (Value.Package <> nil);
    if Known then
      Count := Value.Package^.Count;
    ReleaseValue(Value);
    if not Known then
      DebugWriteLine('[int3403] Invalid PPSS data');
  end;
  UnlockAmlInterpreter;
  if not Known then
    Exit(False);
  if Count > 0 then
    Participant^.MaximumState := Count - 1;
  Move(Participant^.Node^.Name, Name[0], 4);
  Name[4] := #0;
  Participant^.CoolingNumber := RegisterCoolingDevice(@Name[0], CoolingAcpiDevice, @SetPerformanceState,
    Participant);
  Result := Participant^.CoolingNumber >= 0;
end;

function ProbeParticipant(Device: PPlatformDevice): Boolean;
var
  Participant: PParticipant;
  Value: TAmlValue;
  HasTemperature: Boolean;
  Kind: QWord;
begin
  Result := False;
  if Device^.Node = nil then
    Exit;
  LockAmlInterpreter;
  { acpi_evaluate_integer_exclusive: an integer is wanted (a buffer
    ACPICA's repair of the predefined name makes one of). }
  HasTemperature := EvaluatePath(PAmlNode(Device^.Node), '_TMP', nil, 0, Value);
  if HasTemperature then
  begin
    HasTemperature := ValueToInteger(Value, True, Kind);
    ReleaseValue(Value);
  end;
  if HasTemperature then
    Kind := TypeSensor
  else
    Kind := EvaluateInteger(PAmlNode(Device^.Node), 'PTYP', High(QWord));
  UnlockAmlInterpreter;
  if (Kind <> TypeSensor) and (Kind <> TypeCharger) and (Kind <> TypeBattery) then
    Exit;
  Participant := AllocateZeroedKernelMemory(SizeOf(TParticipant));
  if Participant = nil then
    Exit;
  Participant^.Device := Device;
  Participant^.Node := PAmlNode(Device^.Node);
  Participant^.Kind := Kind;
  Participant^.CoolingNumber := -1;
  if Kind = TypeSensor then
  begin
    Participant^.Zone := AddInt340xZone(Participant^.Node, Device^.DeviceNode, nil, nil);
    if Participant^.Zone = nil then
    begin
      FreeKernelMemory(Participant);
      Exit;
    end;
    Participant^.Notified := InstallAcpiDeviceNotify(Participant^.Node, @NoteParticipant, Participant);
    if not Participant^.Notified then
    begin
      RemoveInt340xZone(Participant^.Zone);
      FreeKernelMemory(Participant);
      Exit;
    end;
  end
  else if not AddCooling(Participant) then
  begin
    FreeKernelMemory(Participant);
    Exit;
  end;
  if Device^.DeviceNode <> nil then
  begin
    PDeviceNode(Device^.DeviceNode)^.DriverContext := Participant;
    SetNodeIntegerProperty(PDeviceNode(Device^.DeviceNode), 'int3403.type', Int64(Kind));
  end;
  DebugBeginMessage;
  DebugWriteTag('int3403');
  DebugWrite(@Device^.Path[0]);
  case Kind of
    TypeSensor: DebugWrite(': sensor, thermal zone ');
    TypeCharger: DebugWrite(': charger, cooling device ');
  else
    DebugWrite(': battery, cooling device ');
  end;
  DebugWriteCharacter(Participant^.Node^.Name[0]);
  DebugWriteCharacter(Participant^.Node^.Name[1]);
  DebugWriteCharacter(Participant^.Node^.Name[2]);
  DebugWriteCharacter(Participant^.Node^.Name[3]);
  if Kind <> TypeSensor then
  begin
    DebugWrite(' of ');
    DebugWriteDecimal(Participant^.MaximumState);
    DebugWrite(' states');
  end;
  DebugWriteLine('');
  DebugEndMessage;
  Result := True;
end;

function StopParticipant(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Participant: PParticipant;
begin
  Result := True;
  if (Node = nil) or (Node^.DriverContext = nil) then
    Exit;
  Participant := PParticipant(Node^.DriverContext);
  if Participant^.Notified then
    RemoveAcpiDeviceNotify(Participant^.Node);
  Participant^.Notified := False;
  RemoveInt340xZone(Participant^.Zone);
  Participant^.Zone := nil;
  if Participant^.CoolingNumber >= 0 then
    UnregisterCoolingDevice(Participant^.CoolingNumber);
  Participant^.CoolingNumber := -1;
end;

procedure RemoveParticipant(Device: PPlatformDevice; Node: PDeviceNode);
begin
  if (Node = nil) or (Node^.DriverContext = nil) then
    Exit;
  FreeKernelMemory(Node^.DriverContext);
  Node^.DriverContext := nil;
end;

const
  ParticipantIds: array[0..9] of PChar = ('INT3403', 'INTC1043', 'INTC1046', 'INTC1062', 'INTC1069', 'INTC10A1',
    'INTC10D5', 'INTC10FD', 'INTC10F4', nil);
  ParticipantDriver: TPlatformDriver = (Name: 'int3403 thermal'; Ids: @ParticipantIds[0];
    Probe: @ProbeParticipant);

procedure RegisterInt3403Driver;
begin
  PrepareAcpiDeviceNotify;
  RegisterAcpiPlatformDriver(ParticipantDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(ParticipantDriver, @StopParticipant, @RemoveParticipant, nil, nil);
end;

end.
