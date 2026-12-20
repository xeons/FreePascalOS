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
  Sound to Bluetooth headphones: while a device plays audio
  (BluetoothDeviceAudioActive, A2DP streaming) the Bluetooth sound
  output becomes the default one, and when it stops the default goes
  back to what it was.
}
unit BluetoothService.AudioRoute;

{$mode objfpc}
{$H+}

interface

{ AudioActive: whether some device has its A2DP stream open. }
procedure RouteAudio(AudioActive: Boolean);

implementation

uses
  Abi.SystemCalls,
  Audio.Outputs;

var
  Routed: Boolean;
  PreviousDefault: Integer = -1;

function BluetoothOutput: Integer;
var
  Number: Integer;
  State: TAudioOutputState;
begin
  for Number := 0 to AudioOutputCount - 1 do
    if DescribeAudioOutput(Number, State) and (State.Kind = AudioOutputKindBluetooth) then
      Exit(Number);
  Result := -1;
end;

procedure RouteAudio(AudioActive: Boolean);
var
  Number: Integer;
begin
  if AudioActive = Routed then
    Exit;
  if AudioActive then
  begin
    Number := BluetoothOutput;
    if Number < 0 then
      Exit;
    PreviousDefault := DefaultAudioOutput;
    if PreviousDefault = Number then
      PreviousDefault := -1;
    SetDefaultAudioOutput(Number);
    Routed := True;
    WriteLn('bluetoothservice: sound goes to the Bluetooth output (', AudioOutputPath(Number), ')');
  end
  else
  begin
    if (PreviousDefault >= 0) and (DefaultAudioOutput = BluetoothOutput) then
      SetDefaultAudioOutput(PreviousDefault);
    Routed := False;
    WriteLn('bluetoothservice: sound goes back to the computer''s output');
  end;
  Flush(Output);
end;

end.
