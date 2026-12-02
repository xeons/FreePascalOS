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
  A serial line's settings (speed, data bits, parity, stop bits, flow
  control) and the QWord they travel in between programs and the kernel
  (ControlSerialGetSettings, ControlSerialSetSettings: see
  Abi.SerialPorts.inc for the layout). Self-contained, used by the
  kernel, libsystem and the host tests.
}
unit SerialLineSettings;

{$mode objfpc}

interface

const
  { The speeds a setting may ask for; whether a port makes one is its
    clock's business. }
  MinimumSerialBaudRate = 50;
  MaximumSerialBaudRate = 16000000;
  MinimumSerialDataBits = 5;
  MaximumSerialDataBits = 8;

  { What a port has until someone sets it: 115200 8N1, no flow control. }
  DefaultSerialBaudRate = 115200;

type
  TSerialLineSettings = record
    BaudRate: LongWord;
    { 5 to 8. }
    DataBits: Byte;
    { SerialParity* }
    Parity: Byte;
    { SerialStopBits* }
    StopBits: Byte;
    { SerialFlow* }
    FlowControl: Byte;
  end;

procedure GetDefaultSerialSettings(out Settings: TSerialLineSettings);
{ True if every field is in range and the combination exists on some
  UART (1.5 stop bits only with 5 data bits). }
function SerialSettingsAreValid(constref Settings: TSerialLineSettings): Boolean;
function EncodeSerialSettings(constref Settings: TSerialLineSettings): QWord;
{ False (Settings undefined) if Value has bits outside the layout or
  does not describe valid settings. }
function DecodeSerialSettings(Value: QWord; out Settings: TSerialLineSettings): Boolean;
function SerialSettingsAreEqual(constref First, Second: TSerialLineSettings): Boolean;

implementation

uses
  Abi.SystemCalls;

const
  BaudRateMask = QWord($FFFFFFFF);
  DataBitsShift = 32;
  DataBitsMask = $F;
  ParityShift = 36;
  ParityMask = $7;
  StopBitsShift = 39;
  StopBitsMask = $3;
  FlowControlShift = 41;
  FlowControlMask = $3;
  { Bits 43-63 are not used. }
  UsedBits = QWord($7FFFFFFFFFF);

procedure GetDefaultSerialSettings(out Settings: TSerialLineSettings);
begin
  Settings.BaudRate := DefaultSerialBaudRate;
  Settings.DataBits := 8;
  Settings.Parity := SerialParityNone;
  Settings.StopBits := SerialStopBitsOne;
  Settings.FlowControl := SerialFlowNone;
end;

function SerialSettingsAreValid(constref Settings: TSerialLineSettings): Boolean;
begin
  Result := (Settings.BaudRate >= MinimumSerialBaudRate) and (Settings.BaudRate <= MaximumSerialBaudRate) and
    (Settings.DataBits >= MinimumSerialDataBits) and (Settings.DataBits <= MaximumSerialDataBits) and
    (Settings.Parity <= SerialParitySpace) and (Settings.StopBits <= SerialStopBitsTwo) and
    (Settings.FlowControl <= SerialFlowRtsCts);
  if Result and (Settings.StopBits = SerialStopBitsOneAndHalf) then
    Result := Settings.DataBits = 5;
end;

function EncodeSerialSettings(constref Settings: TSerialLineSettings): QWord;
begin
  Result := QWord(Settings.BaudRate) or
    (QWord(Settings.DataBits and DataBitsMask) shl DataBitsShift) or
    (QWord(Settings.Parity and ParityMask) shl ParityShift) or
    (QWord(Settings.StopBits and StopBitsMask) shl StopBitsShift) or
    (QWord(Settings.FlowControl and FlowControlMask) shl FlowControlShift);
end;

function DecodeSerialSettings(Value: QWord; out Settings: TSerialLineSettings): Boolean;
begin
  Settings.BaudRate := LongWord(Value and BaudRateMask);
  Settings.DataBits := Byte((Value shr DataBitsShift) and DataBitsMask);
  Settings.Parity := Byte((Value shr ParityShift) and ParityMask);
  Settings.StopBits := Byte((Value shr StopBitsShift) and StopBitsMask);
  Settings.FlowControl := Byte((Value shr FlowControlShift) and FlowControlMask);
  Result := ((Value and not UsedBits) = 0) and SerialSettingsAreValid(Settings);
end;

function SerialSettingsAreEqual(constref First, Second: TSerialLineSettings): Boolean;
begin
  Result := EncodeSerialSettings(First) = EncodeSerialSettings(Second);
end;

end.
