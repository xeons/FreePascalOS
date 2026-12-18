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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Game controllers (/dev/gamepads; Abi.Gamepads.inc).

    Gamepads := TGamepads.Create;
    if Gamepads.Open <> ErrorNone then ...
    while Gamepads.ReadEvent(Event) do
      case Event.Kind of
        GamepadEventConnected: Gamepads.Describe(Event.Slot, Description);
        GamepadEventButton: ...
      end;
    Gamepads.SetRumble(Slot, $FFFF, 0);
    Gamepads.Free;

  ReadEvent never waits; Handle can be waited on with others
  (Sys.Objects.WaitForHandles), ready while events wait.

  TGamepadInjector makes virtual controllers (/dev/gamepadinjector,
  root only) for tests.
}
unit Sys.Gamepads;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  TGamepads = class
  private
    FHandle: Int64;
    FEvents: array[0..63] of TAbiGamepadEvent;
    FEventCount: Integer;
    FEventIndex: Integer;
    function GetIsOpen: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function Open: LongInt;
    procedure Close;
    { The next event; False if none waits. }
    function ReadEvent(out Event: TAbiGamepadEvent): Boolean;
    function Describe(Slot: LongInt; out Description: TAbiGamepadDescription): LongInt;
    function GetState(Slot: LongInt; out State: TAbiGamepadState): LongInt;
    function SetRumble(Slot: LongInt; LowFrequency, HighFrequency: Word; LeftTrigger: Word = 0;
      RightTrigger: Word = 0): LongInt;
    function SetPlayer(Slot: LongInt; Player: LongInt): LongInt;
    function SetColor(Slot: LongInt; Red, Green, Blue: Byte): LongInt;
    { Bit N: slot N has a controller (or minus an error code). }
    function ConnectedSlots: Int64;
    property Handle: Int64 read FHandle;
    property IsOpen: Boolean read GetIsOpen;
  end;

  TGamepadInjector = class
  private
    FHandle: Int64;
    function Inject(var Injection: TAbiGamepadInjection): LongInt;
  public
    constructor Create;
    destructor Destroy; override;
    function Open: LongInt;
    { A new virtual controller; Handle names it, Slot is its slot (-1
      for a wireless receiver until a pad connects). For
      GamepadProtocolHid, Descriptor is its report descriptor. }
    function Connect(Protocol, Vendor, Product, Version: Word; const Name: string; const Descriptor: array of Byte;
      out Handle, Slot: LongInt): LongInt;
    function Report(Handle: LongInt; const Data: array of Byte): LongInt;
    function Disconnect(Handle: LongInt): LongInt;
    { The oldest message sent to the controller ('' if none); Transport
      is GamepadOutput*, ReportId a HID report's id. }
    function ReadOutput(Handle: LongInt; out Transport, ReportId: Word): RawByteString;
  end;

{ "Xbox 360", "DualSense", ... }
function GamepadProtocolName(Protocol: LongWord): string;
{ "south", "dpad-up", ...: the standard layout's names (SDL's, in small
  letters); '' past them. }
function GamepadButtonName(Button: LongWord): string;
function GamepadAxisName(Axis: LongWord): string;
{ The standard button or axis of a name; -1 if none. }
function GamepadButtonOfName(const Name: string): LongInt;
function GamepadAxisOfName(const Name: string): LongInt;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Errors;

const
  GamepadsPath = '/dev/gamepads';
  InjectorPath = '/dev/gamepadinjector';
  ButtonNames: array[0..GamepadStandardButtons - 1] of string = (
    'south', 'east', 'west', 'north', 'back', 'guide', 'start', 'leftstick', 'rightstick',
    'leftshoulder', 'rightshoulder', 'dpad-up', 'dpad-down', 'dpad-left', 'dpad-right', 'misc',
    'rightpaddle1', 'leftpaddle1', 'rightpaddle2', 'leftpaddle2', 'touchpad');
  AxisNames: array[0..GamepadStandardAxes - 1] of string = (
    'leftx', 'lefty', 'rightx', 'righty', 'lefttrigger', 'righttrigger');

function ResultOf(Value: Int64): LongInt;
begin
  if Value < 0 then
    Result := ErrorCodeOf(Value)
  else
    Result := ErrorNone;
end;

constructor TGamepads.Create;
begin
  inherited Create;
  FHandle := -1;
end;

destructor TGamepads.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TGamepads.GetIsOpen: Boolean;
begin
  Result := FHandle >= 0;
end;

function TGamepads.Open: LongInt;
var
  NewHandle: Int64;
begin
  Close;
  NewHandle := KernelOpen(GamepadsPath, OpenRead or OpenWrite);
  if NewHandle < 0 then
    Exit(ErrorCodeOf(NewHandle));
  FHandle := NewHandle;
  Result := ErrorNone;
end;

procedure TGamepads.Close;
begin
  if FHandle >= 0 then
    KernelClose(FHandle);
  FHandle := -1;
  FEventCount := 0;
  FEventIndex := 0;
end;

function TGamepads.ReadEvent(out Event: TAbiGamepadEvent): Boolean;
var
  Bytes: Int64;
begin
  if FEventIndex >= FEventCount then
  begin
    FEventIndex := 0;
    FEventCount := 0;
    if FHandle < 0 then
      Exit(False);
    Bytes := KernelRead(FHandle, @FEvents[0], SizeOf(FEvents));
    if Bytes <= 0 then
      Exit(False);
    FEventCount := Bytes div SizeOf(TAbiGamepadEvent);
  end;
  Event := FEvents[FEventIndex];
  Inc(FEventIndex);
  Result := True;
end;

function TGamepads.Describe(Slot: LongInt; out Description: TAbiGamepadDescription): LongInt;
begin
  Description := Default(TAbiGamepadDescription);
  Description.Slot := LongWord(Slot);
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlGamepadDescribe, @Description,
    SizeOf(Description), ControlDataIn or ControlDataOut));
end;

function TGamepads.GetState(Slot: LongInt; out State: TAbiGamepadState): LongInt;
begin
  State := Default(TAbiGamepadState);
  State.Slot := LongWord(Slot);
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlGamepadGetState, @State, SizeOf(State),
    ControlDataIn or ControlDataOut));
end;

function TGamepads.SetRumble(Slot: LongInt; LowFrequency, HighFrequency: Word; LeftTrigger: Word;
  RightTrigger: Word): LongInt;
var
  Rumble: TAbiGamepadRumble;
begin
  Rumble := Default(TAbiGamepadRumble);
  Rumble.Slot := LongWord(Slot);
  Rumble.LowFrequency := LowFrequency;
  Rumble.HighFrequency := HighFrequency;
  Rumble.LeftTrigger := LeftTrigger;
  Rumble.RightTrigger := RightTrigger;
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlGamepadSetRumble, @Rumble, SizeOf(Rumble),
    ControlDataIn));
end;

function TGamepads.SetPlayer(Slot: LongInt; Player: LongInt): LongInt;
var
  Lights: TAbiGamepadLights;
begin
  Lights := Default(TAbiGamepadLights);
  Lights.Slot := LongWord(Slot);
  Lights.Flags := GamepadLightsPlayer;
  Lights.Player := Player;
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlGamepadSetLights, @Lights, SizeOf(Lights),
    ControlDataIn));
end;

function TGamepads.SetColor(Slot: LongInt; Red, Green, Blue: Byte): LongInt;
var
  Lights: TAbiGamepadLights;
begin
  Lights := Default(TAbiGamepadLights);
  Lights.Slot := LongWord(Slot);
  Lights.Flags := GamepadLightsColor;
  Lights.Red := Red;
  Lights.Green := Green;
  Lights.Blue := Blue;
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlGamepadSetLights, @Lights, SizeOf(Lights),
    ControlDataIn));
end;

function TGamepads.ConnectedSlots: Int64;
begin
  Result := KernelControlHandle(FHandle, ControlGamepadListConnected, 0);
end;

{ --- The injector ------------------------------------------------------------- }

constructor TGamepadInjector.Create;
begin
  inherited Create;
  FHandle := -1;
end;

destructor TGamepadInjector.Destroy;
begin
  if FHandle >= 0 then
    KernelClose(FHandle);
  inherited Destroy;
end;

function TGamepadInjector.Open: LongInt;
var
  NewHandle: Int64;
begin
  NewHandle := KernelOpen(InjectorPath, OpenRead or OpenWrite);
  if NewHandle < 0 then
    Exit(ErrorCodeOf(NewHandle));
  FHandle := NewHandle;
  Result := ErrorNone;
end;

function TGamepadInjector.Inject(var Injection: TAbiGamepadInjection): LongInt;
begin
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlGamepadInject, @Injection, SizeOf(Injection),
    ControlDataIn or ControlDataOut));
end;

function TGamepadInjector.Connect(Protocol, Vendor, Product, Version: Word; const Name: string;
  const Descriptor: array of Byte; out Handle, Slot: LongInt): LongInt;
var
  Injection: TAbiGamepadInjection;
  Index: Integer;
begin
  Injection := Default(TAbiGamepadInjection);
  Injection.Operation := GamepadInjectConnect;
  Injection.Protocol := Protocol;
  Injection.Vendor := Vendor;
  Injection.Product := Product;
  Injection.Version := Version;
  for Index := 1 to Length(Name) do
    if Index < GamepadNameLength then
      Injection.Name[Index - 1] := Name[Index];
  Injection.DataLength := Length(Descriptor);
  if Injection.DataLength > GamepadInjectionDataLength then
    Exit(ErrorInvalidArgument);
  if Length(Descriptor) > 0 then
    Move(Descriptor[0], Injection.Data[0], Length(Descriptor));
  Result := Inject(Injection);
  Handle := Injection.Handle;
  Slot := Injection.Slot;
end;

function TGamepadInjector.Report(Handle: LongInt; const Data: array of Byte): LongInt;
var
  Injection: TAbiGamepadInjection;
begin
  if (Length(Data) = 0) or (Length(Data) > GamepadInjectionDataLength) then
    Exit(ErrorInvalidArgument);
  Injection := Default(TAbiGamepadInjection);
  Injection.Operation := GamepadInjectReport;
  Injection.Handle := Handle;
  Injection.DataLength := Length(Data);
  Move(Data[0], Injection.Data[0], Length(Data));
  Result := Inject(Injection);
end;

function TGamepadInjector.Disconnect(Handle: LongInt): LongInt;
var
  Injection: TAbiGamepadInjection;
begin
  Injection := Default(TAbiGamepadInjection);
  Injection.Operation := GamepadInjectDisconnect;
  Injection.Handle := Handle;
  Result := Inject(Injection);
end;

function TGamepadInjector.ReadOutput(Handle: LongInt; out Transport, ReportId: Word): RawByteString;
var
  Injection: TAbiGamepadInjection;
begin
  Result := '';
  Transport := 0;
  ReportId := 0;
  Injection := Default(TAbiGamepadInjection);
  Injection.Operation := GamepadInjectReadOutput;
  Injection.Handle := Handle;
  if (Inject(Injection) <> ErrorNone) or (Injection.DataLength = 0) then
    Exit;
  SetLength(Result, Injection.DataLength);
  Move(Injection.Data[0], Result[1], Injection.DataLength);
  Transport := Injection.Protocol;
  ReportId := Injection.Version;
end;

{ --- Names ---------------------------------------------------------------------- }

function GamepadProtocolName(Protocol: LongWord): string;
begin
  case Protocol of
    GamepadProtocolHid: Result := 'HID';
    GamepadProtocolXbox360: Result := 'Xbox 360';
    GamepadProtocolXbox360Wireless: Result := 'Xbox 360 wireless';
    GamepadProtocolXboxOne: Result := 'Xbox One (GIP)';
    GamepadProtocolDualShock3: Result := 'DualShock 3';
    GamepadProtocolDualShock4: Result := 'DualShock 4';
    GamepadProtocolDualSense: Result := 'DualSense';
  else
    Result := 'unknown';
  end;
end;

function GamepadButtonName(Button: LongWord): string;
begin
  if Button < GamepadStandardButtons then
    Result := ButtonNames[Button]
  else
    Result := '';
end;

function GamepadAxisName(Axis: LongWord): string;
begin
  if Axis < GamepadStandardAxes then
    Result := AxisNames[Axis]
  else
    Result := '';
end;

function GamepadButtonOfName(const Name: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to GamepadStandardButtons - 1 do
    if ButtonNames[Index] = LowerCase(Name) then
      Exit(Index);
  Result := -1;
end;

function GamepadAxisOfName(const Name: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to GamepadStandardAxes - 1 do
    if AxisNames[Index] = LowerCase(Name) then
      Exit(Index);
  Result := -1;
end;

end.
