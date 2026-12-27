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
  A hardware monitor's channels as Linux's hwmon names them
  (Documentation/hwmon/sysfs-interface.rst): temperatures temp1, temp2
  (millidegrees Celsius), fans fan1 (RPM), voltages in0, in1 (millivolts:
  the only kind counted from 0), currents curr1 (milliamperes), power
  power1 (microwatts), fan controls pwm1 (0 to 255); each with _input
  and, where the driver has them, _label, _max, _crit and _fault.

  Plain Pascal; the host test (make device-classes-test) builds it.
}
unit Io.HardwareMonitorChannels;

{$mode objfpc}

interface

uses
  Io.ClassAttributes;

const
  HwmonLabelLength = 32;
  MaximumHwmonChannels = 32;

type
  THwmonSensorKind = (HwmonTemperature, HwmonFan, HwmonVoltage, HwmonCurrent, HwmonPower, HwmonPwm);

  THwmonChannel = record
    Kind: THwmonSensorKind;
    Label_: array[0..HwmonLabelLength - 1] of Char;
    { The reading in the kind's unit; Valid False: the sensor did not
      answer (written as _fault 1, no _input). }
    Input: Int64;
    Valid: Boolean;
    HasMaximum: Boolean;
    Maximum: Int64;
    HasCritical: Boolean;
    Critical: Int64;
  end;
  PHwmonChannel = ^THwmonChannel;

  THwmonChannels = record
    Count: LongInt;
    Channels: array[0..MaximumHwmonChannels - 1] of THwmonChannel;
  end;

{ The channel's prefix: "temp1", "in0", "pwm2" (its number within its
  kind, Linux's way). }
procedure HwmonChannelPrefix(constref Channels: THwmonChannels; Index: LongInt; Prefix: PChar; Capacity: LongInt);
procedure DescribeHwmonChannels(Name: PChar; constref Channels: THwmonChannels; var List: TClassAttributeList);
function AddHwmonChannel(var Channels: THwmonChannels; Kind: THwmonSensorKind; Label_: PChar): LongInt;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers;

const
  KindNames: array[THwmonSensorKind] of PChar = ('temp', 'fan', 'in', 'curr', 'power', 'pwm');

procedure HwmonChannelPrefix(constref Channels: THwmonChannels; Index: LongInt; Prefix: PChar; Capacity: LongInt);
var
  Before: LongInt;
  Number: LongWord;
begin
  Number := 0;
  for Before := 0 to Index - 1 do
    if Channels.Channels[Before].Kind = Channels.Channels[Index].Kind then
      Inc(Number);
  if Channels.Channels[Index].Kind <> HwmonVoltage then
    Inc(Number);
  Prefix[0] := #0;
  AppendText(Prefix, Capacity, KindNames[Channels.Channels[Index].Kind]);
  AppendDecimalText(Prefix, Capacity, Number);
end;

procedure AddNamed(var List: TClassAttributeList; Prefix, Suffix: PChar; Value: Int64);
var
  Name: array[0..ClassAttributeNameLength - 1] of Char;
begin
  CopyText(@Name[0], Prefix, SizeOf(Name));
  AppendText(@Name[0], SizeOf(Name), Suffix);
  AddIntegerAttribute(List, @Name[0], Value);
end;

procedure DescribeHwmonChannels(Name: PChar; constref Channels: THwmonChannels; var List: TClassAttributeList);
var
  Index: LongInt;
  Prefix: array[0..15] of Char;
  AttributeName: array[0..ClassAttributeNameLength - 1] of Char;
  Channel: PHwmonChannel;
begin
  AddTextAttribute(List, 'name', Name);
  for Index := 0 to Channels.Count - 1 do
  begin
    Channel := @Channels.Channels[Index];
    HwmonChannelPrefix(Channels, Index, @Prefix[0], SizeOf(Prefix));
    if Channel^.Kind = HwmonPwm then
    begin
      if Channel^.Valid then
        AddIntegerAttribute(List, @Prefix[0], Channel^.Input);
      Continue;
    end;
    if Channel^.Valid then
      AddNamed(List, @Prefix[0], '_input', Channel^.Input);
    if Channel^.Label_[0] <> #0 then
    begin
      CopyText(@AttributeName[0], @Prefix[0], SizeOf(AttributeName));
      AppendText(@AttributeName[0], SizeOf(AttributeName), '_label');
      AddTextAttribute(List, @AttributeName[0], @Channel^.Label_[0]);
    end;
    if Channel^.HasMaximum then
      AddNamed(List, @Prefix[0], '_max', Channel^.Maximum);
    if Channel^.HasCritical then
      AddNamed(List, @Prefix[0], '_crit', Channel^.Critical);
    if not Channel^.Valid then
      AddNamed(List, @Prefix[0], '_fault', 1);
  end;
end;

function AddHwmonChannel(var Channels: THwmonChannels; Kind: THwmonSensorKind; Label_: PChar): LongInt;
begin
  if Channels.Count >= MaximumHwmonChannels then
    Exit(-1);
  Result := Channels.Count;
  ZeroMemory(@Channels.Channels[Result], SizeOf(THwmonChannel));
  Channels.Channels[Result].Kind := Kind;
  if Label_ <> nil then
    CopyText(@Channels.Channels[Result].Label_[0], Label_, HwmonLabelLength);
  Inc(Channels.Count);
end;

end.
