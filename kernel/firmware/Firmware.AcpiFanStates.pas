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
  An ACPI 4.0 fan's objects, as Linux 7.3.7's drivers/acpi/fan_core.c
  reads them: _FIF (revision, fine grain control, step size 1-9 with 0
  taken as 1 and more than 9 as 9, low speed notification), _FPS (a
  revision, then performance states of control, trip point, speed in
  rpm, noise level and power in mW, sorted by speed) and _FST
  (revision, control, speed; exactly three integers). With fine grain
  control the states are 0..100 / step size, each step times the step
  size given to _FSL (the last one 100); else the states are _FPS's, each
  state's control given to _FSL. A value of FFFFFFFFh or more is not
  given (acpi_fan_speed_valid, acpi_fan_power_valid).
  Pure, over the interpreter's values (tools/AcpiPowerTest).
}
unit Firmware.AcpiFanStates;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.AmlValues;

const
  MaximumFanStates = 16;
  FanValueNotGiven = $FFFFFFFF;

type
  TAcpiFanInformation = record
    Revision: Byte;
    FineGrain: Boolean;
    StepSize: Byte;
    LowSpeedNotification: Byte;
  end;

  TAcpiFanState = record
    Control: QWord;
    TripPoint: QWord;
    Speed: QWord;
    NoiseLevel: QWord;
    Power: QWord;
  end;

  TAcpiFanStates = record
    Count: Integer;
    States: array[0..MaximumFanStates - 1] of TAcpiFanState;
  end;

  TAcpiFanStatus = record
    Revision: QWord;
    Control: QWord;
    Speed: QWord;
  end;

function ParseFanInformation(const Value: TAmlValue; out Information: TAcpiFanInformation): Boolean;
{ False for fewer than two elements or a state that is not five integers. }
function ParseFanStates(const Value: TAmlValue; out States: TAcpiFanStates): Boolean;
function ParseFanStatus(const Value: TAmlValue; out Status: TAcpiFanStatus): Boolean;
{ fan_get_max_state of an ACPI 4.0 fan. }
function FanMaximumState(constref Information: TAcpiFanInformation; constref States: TAcpiFanStates): LongWord;
{ What _FSL is given for State; False past the maximum. }
function FanStateControl(constref Information: TAcpiFanInformation; constref States: TAcpiFanStates;
  State: LongWord; out Control: QWord): Boolean;
{ The state _FST's control is (fan_get_state_acpi4); False if it is none. }
function FanStateOfControl(constref Information: TAcpiFanInformation; constref States: TAcpiFanStates;
  Control: QWord; out State: LongWord): Boolean;
{ The state for a speed in percent: the lowest at or above it. }
function FanStateForPercent(MaximumState, Percent: LongWord): LongWord;
function FanValueIsGiven(Value: QWord): Boolean;

implementation

function FanValueIsGiven(Value: QWord): Boolean;
begin
  Result := Value < FanValueNotGiven;
end;

{ acpi_extract_package with "N..." : Count integers at least. }
function ReadIntegers(const Value: TAmlValue; Count: Integer; Numbers: PQWord): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if (Value.Kind <> AmlPackage) or (Value.Package = nil) or (Value.Package^.Count < LongWord(Count)) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    if Value.Package^.Elements[Index].Kind <> AmlInteger then
      Exit;
    Numbers[Index] := Value.Package^.Elements[Index].Integer;
  end;
  Result := True;
end;

function ParseFanInformation(const Value: TAmlValue; out Information: TAcpiFanInformation): Boolean;
var
  Fields: array[0..3] of QWord;
begin
  Information.Revision := 0;
  Information.FineGrain := False;
  Information.StepSize := 1;
  Information.LowSpeedNotification := 0;
  Result := ReadIntegers(Value, 4, @Fields[0]);
  if not Result then
    Exit;
  { The fields are u8 in Linux's struct. }
  Information.Revision := Byte(Fields[0]);
  Information.FineGrain := Byte(Fields[1]) <> 0;
  Information.StepSize := Byte(Fields[2]);
  Information.LowSpeedNotification := Byte(Fields[3]);
  if Information.StepSize = 0 then
    Information.StepSize := 1
  else if Information.StepSize > 9 then
    Information.StepSize := 9;
end;

function ParseFanStates(const Value: TAmlValue; out States: TAcpiFanStates): Boolean;
var
  Index, Place: Integer;
  Fields: array[0..4] of QWord;
  Moving: TAcpiFanState;
begin
  States.Count := 0;
  Result := False;
  if (Value.Kind <> AmlPackage) or (Value.Package = nil) or (Value.Package^.Count < 2) then
    Exit;
  for Index := 1 to Integer(Value.Package^.Count) - 1 do
  begin
    if not ReadIntegers(Value.Package^.Elements[Index], 5, @Fields[0]) then
    begin
      States.Count := 0;
      Exit;
    end;
    if States.Count >= MaximumFanStates then
      Break;
    States.States[States.Count].Control := Fields[0];
    States.States[States.Count].TripPoint := Fields[1];
    States.States[States.Count].Speed := Fields[2];
    States.States[States.Count].NoiseLevel := Fields[3];
    States.States[States.Count].Power := Fields[4];
    Inc(States.Count);
  end;
  { By speed, slowest first. }
  for Index := 1 to States.Count - 1 do
  begin
    Moving := States.States[Index];
    Place := Index;
    while (Place > 0) and (States.States[Place - 1].Speed > Moving.Speed) do
    begin
      States.States[Place] := States.States[Place - 1];
      Dec(Place);
    end;
    States.States[Place] := Moving;
  end;
  Result := True;
end;

function ParseFanStatus(const Value: TAmlValue; out Status: TAcpiFanStatus): Boolean;
var
  Fields: array[0..2] of QWord;
begin
  Status.Revision := 0;
  Status.Control := 0;
  Status.Speed := 0;
  Result := (Value.Kind = AmlPackage) and (Value.Package <> nil) and (Value.Package^.Count = 3) and
    ReadIntegers(Value, 3, @Fields[0]);
  if not Result then
    Exit;
  Status.Revision := Fields[0];
  Status.Control := Fields[1];
  Status.Speed := Fields[2];
end;

function FanMaximumState(constref Information: TAcpiFanInformation; constref States: TAcpiFanStates): LongWord;
begin
  if Information.FineGrain then
    Result := 100 div Information.StepSize
  else if States.Count > 0 then
    Result := LongWord(States.Count - 1)
  else
    Result := 0;
end;

function FanStateControl(constref Information: TAcpiFanInformation; constref States: TAcpiFanStates;
  State: LongWord; out Control: QWord): Boolean;
begin
  Control := 0;
  Result := (State <= FanMaximumState(Information, States)) and (Information.FineGrain or (States.Count > 0));
  if not Result then
    Exit;
  if Information.FineGrain then
  begin
    Control := QWord(State) * Information.StepSize;
    { Only the last step may be made up. }
    if Control + Information.StepSize > 100 then
      Control := 100;
  end
  else
    Control := States.States[State].Control;
end;

function FanStateOfControl(constref Information: TAcpiFanInformation; constref States: TAcpiFanStates;
  Control: QWord; out State: LongWord): Boolean;
var
  Index: Integer;
begin
  State := 0;
  if Information.FineGrain and (Control <= 100) then
  begin
    State := LongWord(Control) div Information.StepSize;
    Exit(True);
  end;
  for Index := 0 to States.Count - 1 do
    if States.States[Index].Control = Control then
    begin
      State := LongWord(Index);
      Exit(True);
    end;
  Result := False;
end;

function FanStateForPercent(MaximumState, Percent: LongWord): LongWord;
begin
  if Percent > 100 then
    Percent := 100;
  Result := (Percent * MaximumState + 99) div 100;
end;

end.
