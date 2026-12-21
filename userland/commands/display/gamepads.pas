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
  gamepads - the game controllers from the command line

  gamepads [list]                  the controllers connected, a line each
  gamepads watch [SECONDS]         prints what they do (default 30 s)
  gamepads state SLOT              everything one reports now
  gamepads rumble SLOT LOW HIGH [MS] [LT RT]
                                   its motors (0-65535) for MS (1000)
  gamepads player SLOT N           the player number its lights show
  gamepads color SLOT R G B        its light bar's colour (0-255)
  gamepads inject KIND [NAME]      root: a virtual controller driven by
                                   standard input (tests)

  inject makes an Xbox 360 pad (KIND xbox360) or a generic USB game pad
  (KIND hid: two sticks, a hat, twelve buttons) through
  /dev/gamepadinjector, prints its slot, and reads lines:

    press NAME | release NAME      a standard button (south, east, start,
                                   dpad-up, ...; hid: 1-12)
    axis NAME VALUE                leftx, lefty, rightx, righty
                                   (-32768-32767), lefttrigger,
                                   righttrigger (0-32767); hid: x, y, z, rz
    sleep MS
    outputs                        prints what the driver sent the pad
    quit                           (or the end of input) disconnects it

  Exit status 1 when a slot has no controller or a request failed.
}
program gamepads;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Streams,
  Sys.Time,
  Sys.Gamepads;

const
  Usage = 'Usage: gamepads [list] | watch [SECONDS] | state SLOT | rumble SLOT LOW HIGH [MS] [LT RT]'#10 +
    '       | player SLOT N | color SLOT R G B | inject xbox360|hid [NAME]'#10;
  { The generic pad inject makes: Z, Rz, X, Y (0-255), a hat with a
    null state, twelve buttons (seven-byte reports). }
  GenericPadDescriptor: array[0..74] of Byte = (
    $05, $01, $09, $05, $A1, $01,
    $15, $00, $26, $FF, $00, $75, $08, $95, $04,
    $09, $32, $09, $35, $09, $30, $09, $31, $81, $02,
    $15, $00, $25, $07, $35, $00, $46, $3B, $01, $65, $14,
    $75, $04, $95, $01, $09, $39, $81, $42,
    $65, $00, $75, $04, $95, $01, $81, $01,
    $05, $09, $19, $01, $29, $0C, $15, $00, $25, $01,
    $75, $01, $95, $0C, $81, $02,
    $75, $04, $95, $01, $81, $01,
    $C0);

var
  Controllers: TGamepads;

procedure Say(const Text: string);
begin
  PrintStringLine(Text);
  FlushStream(StandardOutput);
end;

procedure Fail(const Text: string);
begin
  PrintErrorStringLine('gamepads: ' + Text);
  Halt(1);
end;

function NumberArgument(Index: Integer): Int64;
begin
  if (ParamCount < Index) or not TryStrToInt64(ParamStr(Index), Result) then
  begin
    PrintErrorString(Usage);
    Halt(2);
  end;
end;

function DescriptionText(const Description: TAbiGamepadDescription): string;
begin
  Result := Format('%d: %s (%.4x:%.4x, %s', [Description.Slot, StrPas(@Description.Name[0]), Description.Vendor,
    Description.Product, GamepadProtocolName(Description.Protocol)]);
  if Description.Layout = GamepadLayoutStandard then
    Result := Result + ', standard layout'
  else
    Result := Result + Format(', %d buttons, %d axes, %d hats', [Description.ButtonCount, Description.AxisCount,
      Description.HatCount]);
  if (Description.Features and GamepadFeatureRumble) <> 0 then
    Result := Result + ', rumble';
  if (Description.Features and GamepadFeatureTriggerRumble) <> 0 then
    Result := Result + ', trigger rumble';
  if (Description.Features and GamepadFeatureLightColor) <> 0 then
    Result := Result + ', light bar';
  if (Description.Features and GamepadFeatureTouchpad) <> 0 then
    Result := Result + ', touch pad';
  if (Description.Features and GamepadFeatureMotion) <> 0 then
    Result := Result + ', motion';
  if Description.Player >= 0 then
    Result := Result + Format(', player %d', [Description.Player + 1]);
  Result := Result + ')';
end;

procedure ListControllers;
var
  Slots: Int64;
  Slot: Integer;
  Description: TAbiGamepadDescription;
begin
  Slots := Controllers.ConnectedSlots;
  if Slots <= 0 then
  begin
    Say('no game controllers');
    Exit;
  end;
  for Slot := 0 to GamepadSlots - 1 do
    if ((Slots shr Slot) and 1) <> 0 then
      if Controllers.Describe(Slot, Description) = ErrorNone then
        Say(DescriptionText(Description));
end;

function ButtonText(const Description: TAbiGamepadDescription; Button: LongWord): string;
begin
  if Description.Layout = GamepadLayoutStandard then
    Result := GamepadButtonName(Button)
  else
    Result := IntToStr(Button + 1);
end;

function EventText(const Event: TAbiGamepadEvent): string;
var
  Description: TAbiGamepadDescription;
begin
  Controllers.Describe(Event.Slot, Description);
  Result := Format('%d.%.3d %d ', [Event.Time div 1000, Event.Time mod 1000, Event.Slot]);
  case Event.Kind of
    GamepadEventConnected: Result := Result + 'connected ' + DescriptionText(Description);
    GamepadEventDisconnected: Result := Result + 'disconnected';
    GamepadEventButton:
      if Event.Value <> 0 then
        Result := Result + 'press ' + ButtonText(Description, Event.Code)
      else
        Result := Result + 'release ' + ButtonText(Description, Event.Code);
    GamepadEventAxis:
      if Description.Layout = GamepadLayoutStandard then
        Result := Result + Format('axis %s %d', [GamepadAxisName(Event.Code), Event.Value])
      else
        Result := Result + Format('axis %d %d', [Event.Code, Event.Value]);
    GamepadEventHat: Result := Result + Format('hat %d %d', [Event.Code, Event.Value]);
    GamepadEventTouch: Result := Result + Format('touch %d %d %d %d', [Event.Code, Event.Value, Event.X, Event.Y]);
    GamepadEventGyroscope: Result := Result + Format('gyroscope %d %d %d', [Event.X, Event.Y, Event.Z]);
    GamepadEventAccelerometer: Result := Result + Format('accelerometer %d %d %d', [Event.X, Event.Y, Event.Z]);
    GamepadEventBattery: Result := Result + Format('battery %d%% state %d', [Event.Value, Event.Code]);
  else
    Result := Result + Format('event %d', [Event.Kind]);
  end;
end;

procedure Watch(Seconds: Int64);
var
  Deadline: QWord;
  Event: TAbiGamepadEvent;
begin
  Deadline := UptimeMilliseconds + QWord(Seconds) * 1000;
  while UptimeMilliseconds < Deadline do
  begin
    while Controllers.ReadEvent(Event) do
      Say(EventText(Event));
    Sleep(10);
  end;
end;

procedure ShowState(Slot: LongInt);
var
  State: TAbiGamepadState;
  Description: TAbiGamepadDescription;
  Text: string;
  Index: LongWord;
begin
  if (Controllers.Describe(Slot, Description) <> ErrorNone) or (Description.Connected = 0) or
     (Controllers.GetState(Slot, State) <> ErrorNone) then
    Fail(Format('no controller in slot %d', [Slot]));
  Say(DescriptionText(Description));
  Text := 'buttons:';
  for Index := 0 to GamepadMaximumButtons - 1 do
    if ((State.Buttons shr Index) and 1) <> 0 then
      Text := Text + ' ' + ButtonText(Description, Index);
  Say(Text);
  Text := 'axes:';
  for Index := 1 to Description.AxisCount do
    Text := Text + ' ' + IntToStr(State.Axes[Index - 1]);
  Say(Text);
  if Description.HatCount > 0 then
    Say(Format('hats: %d %d %d %d', [State.Hats[0], State.Hats[1], State.Hats[2], State.Hats[3]]));
  if Description.TouchCount > 0 then
    Say(Format('touch: %d %d,%d  %d %d,%d', [State.Touches[0].Down, State.Touches[0].X, State.Touches[0].Y,
      State.Touches[1].Down, State.Touches[1].X, State.Touches[1].Y]));
  if (Description.Features and GamepadFeatureMotion) <> 0 then
    Say(Format('gyroscope: %d %d %d  accelerometer: %d %d %d', [State.Gyroscope[0], State.Gyroscope[1],
      State.Gyroscope[2], State.Accelerometer[0], State.Accelerometer[1], State.Accelerometer[2]]));
  Say(Format('battery: %d%% state %d, reports %d', [State.BatteryLevel, State.BatteryState, State.ReportCount]));
end;

procedure Rumble;
var
  Milliseconds: Int64;
  LeftTrigger: Int64;
  RightTrigger: Int64;
  Slot: LongInt;
begin
  Slot := NumberArgument(2);
  Milliseconds := 1000;
  if ParamCount >= 5 then
    Milliseconds := NumberArgument(5);
  LeftTrigger := 0;
  RightTrigger := 0;
  if ParamCount >= 7 then
  begin
    LeftTrigger := NumberArgument(6);
    RightTrigger := NumberArgument(7);
  end;
  if Controllers.SetRumble(Slot, Word(NumberArgument(3)), Word(NumberArgument(4)), Word(LeftTrigger),
       Word(RightTrigger)) <> ErrorNone then
    Fail('the rumble could not be set');
  Sleep(Milliseconds);
  Controllers.SetRumble(Slot, 0, 0);
end;

{ --- inject --------------------------------------------------------------------- }

type
  TInjectedPad = record
    Kind: string;
    Handle: LongInt;
    Buttons: QWord;
    Axes: array[0..GamepadStandardAxes - 1] of LongInt;
    Hat: Integer;
  end;

function Xbox360Report(const Pad: TInjectedPad): TBytes;
const
  { The standard buttons' bits in bytes 2 and 3 (byte * 8 + bit), -1
    for those the pad does not have. }
  Places: array[0..GamepadStandardButtons - 1] of Integer = (
    12, 13, 14, 15, 5, 10, 4, 6, 7, 8, 9, 0, 1, 2, 3, -1, -1, -1, -1, -1, -1);
var
  Button: Integer;
  Value: SmallInt;

  procedure PutStick(Offset: Integer; Value: LongInt);
  begin
    Result[Offset] := Byte(Value);
    Result[Offset + 1] := Byte(Value shr 8);
  end;

begin
  Result := nil;
  SetLength(Result, 20);
  FillChar(Result[0], 20, 0);
  Result[1] := $14;
  for Button := 0 to GamepadStandardButtons - 1 do
    if (Places[Button] >= 0) and (((Pad.Buttons shr Button) and 1) <> 0) then
      Result[2 + Places[Button] div 8] := Result[2 + Places[Button] div 8] or (1 shl (Places[Button] mod 8));
  Result[4] := Byte(Pad.Axes[GamepadAxisLeftTrigger] * 255 div 32767);
  Result[5] := Byte(Pad.Axes[GamepadAxisRightTrigger] * 255 div 32767);
  PutStick(6, Pad.Axes[GamepadAxisLeftX]);
  { The pad's Y axes are up positive. }
  Value := SmallInt(-Pad.Axes[GamepadAxisLeftY] - Ord(Pad.Axes[GamepadAxisLeftY] = -32768));
  PutStick(8, Value);
  PutStick(10, Pad.Axes[GamepadAxisRightX]);
  Value := SmallInt(-Pad.Axes[GamepadAxisRightY] - Ord(Pad.Axes[GamepadAxisRightY] = -32768));
  PutStick(12, Value);
end;

function GenericReport(const Pad: TInjectedPad): TBytes;
  function Unsigned(Value: LongInt): Byte;
  begin
    Result := Byte((Value + 32768) * 255 div 65535);
  end;
begin
  Result := nil;
  SetLength(Result, 7);
  { Z, Rz, X, Y: axes 2, 3, 0, 1 by Linux's order. }
  Result[0] := Unsigned(Pad.Axes[2]);
  Result[1] := Unsigned(Pad.Axes[3]);
  Result[2] := Unsigned(Pad.Axes[0]);
  Result[3] := Unsigned(Pad.Axes[1]);
  Result[4] := Byte(Pad.Hat);
  Result[5] := Byte(Pad.Buttons);
  Result[6] := Byte(Pad.Buttons shr 8) and $0F;
end;

function ReportOf(const Pad: TInjectedPad): TBytes;
begin
  if Pad.Kind = 'hid' then
    Result := GenericReport(Pad)
  else
    Result := Xbox360Report(Pad);
end;

function HexText(const Data: RawByteString): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Data) do
    Result := Result + IntToHex(Ord(Data[Index]), 2);
end;

procedure PrintOutputs(Injector: TGamepadInjector; const Pad: TInjectedPad);
var
  Data: RawByteString;
  Transport: Word;
  ReportId: Word;
begin
  repeat
    Data := Injector.ReadOutput(Pad.Handle, Transport, ReportId);
    if Data <> '' then
      Say(Format('output %d %d %s', [Transport, ReportId, HexText(Data)]));
  until Data = '';
end;

function ButtonOf(const Pad: TInjectedPad; const Name: string): LongInt;
begin
  if Pad.Kind = 'hid' then
  begin
    if not TryStrToInt(Name, Result) or (Result < 1) or (Result > 12) then
      Exit(-1);
    Dec(Result);
  end
  else
    Result := GamepadButtonOfName(Name);
end;

function AxisOf(const Pad: TInjectedPad; const Name: string): LongInt;
begin
  if Pad.Kind <> 'hid' then
    Exit(GamepadAxisOfName(Name));
  case LowerCase(Name) of
    'x': Result := 0;
    'y': Result := 1;
    'z': Result := 2;
    'rz': Result := 3;
  else
    Result := -1;
  end;
end;

{ One command line; False to stop. }
function RunInjectCommand(Injector: TGamepadInjector; var Pad: TInjectedPad; const Line: string): Boolean;
var
  Words: TStringArray;
  Number: LongInt;
  Value: LongInt;
begin
  Result := True;
  Words := Line.Trim.Split([' '], TStringSplitOptions.ExcludeEmpty);
  if Length(Words) = 0 then
    Exit;
  case LowerCase(Words[0]) of
    'press', 'release':
      begin
        if Length(Words) < 2 then
          Exit;
        Number := ButtonOf(Pad, Words[1]);
        if Number < 0 then
        begin
          Say('no button ' + Words[1]);
          Exit;
        end;
        if LowerCase(Words[0]) = 'press' then
          Pad.Buttons := Pad.Buttons or (QWord(1) shl Number)
        else
          Pad.Buttons := Pad.Buttons and not (QWord(1) shl Number);
      end;
    'axis':
      begin
        if (Length(Words) < 3) or not TryStrToInt(Words[2], Value) then
          Exit;
        Number := AxisOf(Pad, Words[1]);
        if Number < 0 then
        begin
          Say('no axis ' + Words[1]);
          Exit;
        end;
        Pad.Axes[Number] := Value;
      end;
    'hat':
      if (Length(Words) >= 2) and TryStrToInt(Words[1], Value) then
        Pad.Hat := Value;
    'sleep':
      begin
        if (Length(Words) >= 2) and TryStrToInt(Words[1], Value) then
          Sleep(Value);
        Exit;
      end;
    'outputs':
      begin
        PrintOutputs(Injector, Pad);
        Exit;
      end;
    'quit':
      Exit(False);
  else
    begin
      Say('unknown command ' + Words[0]);
      Exit;
    end;
  end;
  if Injector.Report(Pad.Handle, ReportOf(Pad)) <> ErrorNone then
    Say('the report was refused');
end;

procedure Inject;
var
  Injector: TGamepadInjector;
  Pad: TInjectedPad;
  Slot: LongInt;
  Name: string;
  Line: string;
  HadLineEnd: Boolean;
  Error: LongInt;
begin
  Pad := Default(TInjectedPad);
  Pad.Hat := 8;
  Pad.Kind := LowerCase(ParamStr(2));
  Name := ParamStr(3);
  Injector := TGamepadInjector.Create;
  if Injector.Open <> ErrorNone then
    Fail('/dev/gamepadinjector could not be opened (root only)');
  if Pad.Kind = 'hid' then
    Error := Injector.Connect(GamepadProtocolHid, $0079, $0011, $0107, Name, GenericPadDescriptor, Pad.Handle, Slot)
  else if Pad.Kind = 'xbox360' then
    Error := Injector.Connect(GamepadProtocolXbox360, $045E, $028E, $0114, Name, [], Pad.Handle, Slot)
  else
  begin
    PrintErrorString(Usage);
    Halt(2);
  end;
  if Error <> ErrorNone then
    Fail('the virtual controller could not be made');
  Injector.Report(Pad.Handle, ReportOf(Pad));
  Say(Format('slot %d', [Slot]));
  while ReadTextLine(StandardInput, Line, HadLineEnd) do
    if not RunInjectCommand(Injector, Pad, Line) then
      Break;
  Injector.Disconnect(Pad.Handle);
  Injector.Free;
end;

var
  Command: string;
begin
  Command := 'list';
  if ParamCount >= 1 then
    Command := LowerCase(ParamStr(1));
  if Command = 'inject' then
  begin
    Inject;
    Exit;
  end;
  Controllers := TGamepads.Create;
  if Controllers.Open <> ErrorNone then
    Fail('/dev/gamepads could not be opened');
  case Command of
    'list': ListControllers;
    'watch':
      if ParamCount >= 2 then
        Watch(NumberArgument(2))
      else
        Watch(30);
    'state': ShowState(NumberArgument(2));
    'rumble': Rumble;
    'player':
      if Controllers.SetPlayer(NumberArgument(2), NumberArgument(3) - 1) <> ErrorNone then
        Fail('the lights could not be set');
    'color':
      if Controllers.SetColor(NumberArgument(2), NumberArgument(3), NumberArgument(4), NumberArgument(5)) <>
         ErrorNone then
        Fail('the light bar could not be set');
  else
    begin
      PrintErrorString(Usage);
      Halt(2);
    end;
  end;
  Controllers.Free;
end.
