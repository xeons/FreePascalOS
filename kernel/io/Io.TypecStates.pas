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
  A USB Type-C port's state as its driver reports it to the connector
  class (Io.TypecConnectors): the roles, what is plugged in, the
  contract, the cable and the partner's alternate modes. Plain Pascal
  (the UCSI decoding, Io.UcsiProtocol, fills it on the host too).
}
unit Io.TypecStates;

{$mode objfpc}

interface

const
  TypecOrientationUnknown = 0;
  TypecOrientationNormal = 1;
  TypecOrientationReverse = 2;
  TypecAccessoryNone = 0;
  TypecAccessoryAudio = 1;
  TypecAccessoryDebug = 2;
  TypecUsbMode2 = 2;
  TypecUsbMode3 = 3;
  TypecUsbMode4 = 4;
  TypecSvidDisplayPort = $FF01;
  TypecSvidThunderbolt = $8087;
  MaximumTypecModes = 2;
  TypecOperationDefault = 0;
  TypecOperation1_5A = 1;
  TypecOperation3_0A = 2;
  TypecOperationPd = 3;

type
  TTypecPortState = record
    Connected: Boolean;
    PowerSource: Boolean;
    DataHost: Boolean;
    VconnSource: Boolean;
    DualPower: Boolean;
    DualData: Boolean;
    PdCapable: Boolean;
    Orientation: LongWord;
    Accessory: LongWord;
    UsbMode: LongWord;
    { The contract (millivolts, milliamperes, milliwatts). }
    VoltageMillivolts: LongWord;
    CurrentMilliamps: LongWord;
    MaximumMilliwatts: LongWord;
    CablePresent: Boolean;
    CableActive: Boolean;
    CableSpeed: LongWord;
    CableGeneration: LongWord;
    ModeCount: LongInt;
    ModeSvids: array[0..MaximumTypecModes - 1] of Word;
    ModeNumbers: array[0..MaximumTypecModes - 1] of LongWord;
    ModeActive: array[0..MaximumTypecModes - 1] of Boolean;
    { The policy engine's state ("SNK_READY"), for the port. }
    StateName: array[0..31] of Char;
    { power_operation_mode (TypecOperation*; TypecOperationDefault with
      PdCapable: usb_power_delivery, as the cros-ec ports say it). }
    PowerOperationMode: LongWord;
    { The revisions the port's controller implements, BCD (0x0200 is
      2.0; 0: the class's defaults, 2.0 and 3.0). }
    TypecRevision: Word;
    PdRevision: Word;
  end;

implementation

end.
