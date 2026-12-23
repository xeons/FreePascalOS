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
  Host test of the class device framework's decisions (make
  device-classes-test; docs/architecture/device-classes.md): the class
  device table (claiming back a held device by class, node and name,
  parking, settling, Linux-style numbering), attribute paging, the
  power supply properties (Linux's names and words, the notable
  changes, the system's summary as power_supply_is_system_supplied),
  hwmon channel names, the light triggers (supply triggers' names and
  outputs), the SCSI midlayer's sense decoding and dispositions, and
  the SD card registers' decoding.

  Prints every failed check and exits with 1 if there was one.
}
program DeviceClassesTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Runtime.Text,
  Io.ClassDeviceTable,
  Io.ClassAttributes,
  Io.PowerSupplyProperties,
  Io.HardwareMonitorChannels,
  Io.LightTriggerRules,
  Io.ScsiSense,
  Io.MmcCardRegisters;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('DEVICE CLASSES TEST: failed: ', What);
    Inc(Failures);
  end;
end;

var
  Table: TClassDeviceTable;

procedure CheckTable;
var
  First, Second, Again: LongInt;
  Claimed: Boolean;
  Gone: TClassSlotList;
  Count: LongInt;
  FirstId: LongWord;
begin
  InitializeClassTable(Table);
  First := AddClassSlot(Table, DeviceClassPowerSupply, 7, 'BAT1', 'Battery', Claimed);
  Check((First >= 0) and not Claimed, 'a new supply takes a slot');
  FirstId := Table.Slots[First].Id;
  Second := AddClassSlot(Table, DeviceClassHardwareMonitor, 7, 'hwmon0', 'k10temp', Claimed);
  Check((Second >= 0) and (Second <> First), 'a second device another slot');
  Check(LowestFreeClassNumber(Table, DeviceClassHardwareMonitor, 'hwmon') = 1, 'hwmon1 is next');
  { The node's driver restarts: held, removed (parked), claimed back. }
  HoldClassSlotsOfNode(Table, 7, False);
  Check(RemoveClassSlot(Table, First), 'a held node''s device is parked');
  Check(Table.Slots[First].State = ClassSlotParked, 'parked');
  Again := AddClassSlot(Table, DeviceClassPowerSupply, 7, 'BAT1', 'Battery', Claimed);
  Check(Claimed and (Again = First), 'the same class, node and name claim it back');
  Check(Table.Slots[Again].Id = FirstId, 'with its identifier');
  Check(Table.Slots[Again].Flags and ClassDeviceHeld = 0, 'no longer held');
  { The monitor was not registered again: settle lists it. }
  Count := SettleClassSlotsOfNode(Table, 7, Gone);
  Check((Count = 1) and (Gone[0] = Second), 'settling lists what was not claimed back');
  { Not held: freed at once. }
  Check(not RemoveClassSlot(Table, Again), 'a device of a node not held is freed');
  Check(Table.Slots[Again].State = ClassSlotFree, 'free');
  Check(FindClassSlot(Table, FirstId) = NoClassSlot, 'and not found');
end;

procedure CheckAttributes;
var
  Items: array[0..1] of TAbiClassAttribute;
  List: TClassAttributeList;
begin
  StartAttributeList(List, @Items[0], 2, 1);
  AddIntegerAttribute(List, 'a', 1);
  AddTextAttribute(List, 'b', 'two');
  AddIntegerAttribute(List, 'c', 3, ClassAttributeWritable);
  AddIntegerAttribute(List, 'd', 4);
  Check(List.Count = 2, 'a page holds its capacity');
  Check(AttributeIs(Items[0], 'b') and (Items[0].Kind = ClassAttributeKindText), 'skipping the first');
  Check(AttributeIs(Items[1], 'c') and (Items[1].Flags = ClassAttributeWritable), 'flags kept');
  Check(AttributeListHasMore(List), 'more after the page');
end;

procedure CheckPowerSupplies;
var
  Old, New: TPowerSupplyValues;
  Text: array[0..63] of Char;
  Readings: array[0..2] of TPowerSupplyReading;
  Summary: TSystemPowerSummary;
begin
  Check(TextIsEqual(PowerPropertyName(PowerStatus), 'status'), 'status is Linux''s name');
  Check(TextIsEqual(PowerPropertyName(PowerTimeToEmpty), 'time_to_empty_now'), 'time_to_empty_now');
  Check(TextIsEqual(PowerSupplyStatusText(PowerSupplyStatusNotCharging), 'Not charging'), 'Not charging');
  Check(TextIsEqual(PowerSupplyTypeText(PowerSupplyTypeMains), 'Mains'), 'Mains');
  Check(TextIsEqual(PowerSupplyUsbTypeText(PowerSupplyUsbPd), 'PD'), 'PD');
  Check(TechnologyOfBatteryType('LION') = PowerSupplyTechnologyLion, 'LION is Li-ion');
  Check(TechnologyOfBatteryType('LiP') = PowerSupplyTechnologyLipo, 'LiP is Li-poly');
  ClearPowerSupplyValues(Old);
  SetPowerValue(Old, PowerCapacity, 50);
  SetPowerValue(Old, PowerVoltageNow, 15000000);
  New := Old;
  SetPowerValue(New, PowerVoltageNow, 15100000);
  Check(not PowerSupplyChangeIsNotable(Old, New, @Text[0], SizeOf(Text)), 'a voltage change is not an event');
  SetPowerValue(New, PowerCapacity, 49);
  Check(PowerSupplyChangeIsNotable(Old, New, @Text[0], SizeOf(Text)), 'a capacity change is');
  Check(StrPos(@Text[0], 'capacity=49') <> nil, 'named in the event: ' + StrPas(@Text[0]));
  { No system supply: a desktop, supplied. }
  SummarizeSystemPower(nil, 0, Summary);
  Check(Summary.Supplied and not Summary.HasBattery, 'no supplies: supplied');
  FillChar(Readings, SizeOf(Readings), 0);
  Readings[0].SupplyType := PowerSupplyTypeBattery;
  ClearPowerSupplyValues(Readings[0].Values);
  SetPowerValue(Readings[0].Values, PowerPresent, 1);
  SetPowerValue(Readings[0].Values, PowerStatus, PowerSupplyStatusDischarging);
  SetPowerValue(Readings[0].Values, PowerCapacity, 80);
  Readings[1].SupplyType := PowerSupplyTypeMains;
  ClearPowerSupplyValues(Readings[1].Values);
  SetPowerValue(Readings[1].Values, PowerOnline, 0);
  SummarizeSystemPower(@Readings[0], 2, Summary);
  Check(not Summary.Supplied and Summary.HasBattery, 'mains offline: on battery');
  Check(Summary.CapacityPercent = 80, 'the battery''s capacity');
  SetPowerValue(Readings[1].Values, PowerOnline, 1);
  SummarizeSystemPower(@Readings[0], 2, Summary);
  Check(Summary.Supplied, 'mains online: supplied');
end;

procedure CheckHwmon;
var
  Channels: THwmonChannels;
  Prefix: array[0..15] of Char;
  Items: array[0..15] of TAbiClassAttribute;
  List: TClassAttributeList;
  Index: LongInt;
  Found: Boolean;
begin
  FillChar(Channels, SizeOf(Channels), 0);
  AddHwmonChannel(Channels, HwmonVoltage, 'in');
  AddHwmonChannel(Channels, HwmonTemperature, 'Tctl');
  AddHwmonChannel(Channels, HwmonTemperature, 'Tccd1');
  AddHwmonChannel(Channels, HwmonFan, nil);
  HwmonChannelPrefix(Channels, 0, @Prefix[0], SizeOf(Prefix));
  Check(TextIsEqual(@Prefix[0], 'in0'), 'voltages count from 0');
  HwmonChannelPrefix(Channels, 2, @Prefix[0], SizeOf(Prefix));
  Check(TextIsEqual(@Prefix[0], 'temp2'), 'temperatures from 1');
  HwmonChannelPrefix(Channels, 3, @Prefix[0], SizeOf(Prefix));
  Check(TextIsEqual(@Prefix[0], 'fan1'), 'fans from 1');
  Channels.Channels[1].Valid := True;
  Channels.Channels[1].Input := 45250;
  StartAttributeList(List, @Items[0], 16, 0);
  DescribeHwmonChannels('k10temp', Channels, List);
  Check(AttributeIs(Items[0], 'name'), 'the name first');
  Found := False;
  for Index := 0 to List.Count - 1 do
    if AttributeIs(Items[Index], 'temp1_input') and (Items[Index].Value = 45250) then
      Found := True;
  Check(Found, 'temp1_input in millidegrees');
end;

procedure CheckTriggers;
var
  Supply: array[0..31] of Char;
  Rule: TSupplyTriggerRule;
  Name: array[0..47] of Char;
begin
  Check(ParseSupplyTrigger('BAT1-charging-or-full', @Supply[0], SizeOf(Supply), Rule) and
    (Rule = SupplyChargingOrFull) and TextIsEqual(@Supply[0], 'BAT1'), 'the longest suffix wins');
  Check(ParseSupplyTrigger('BAT1-full', @Supply[0], SizeOf(Supply), Rule) and (Rule = SupplyFull), '-full');
  Check(ParseSupplyTrigger('ACAD-online', @Supply[0], SizeOf(Supply), Rule) and (Rule = SupplyOnline) and
    TextIsEqual(@Supply[0], 'ACAD'), '-online');
  Check(not ParseSupplyTrigger('kbd-capslock', nil, 0, Rule), 'not a supply trigger');
  SupplyTriggerName('BAT0', SupplyChargingBlinkFullSolid, @Name[0], SizeOf(Name));
  Check(TextIsEqual(@Name[0], 'BAT0-charging-blink-full-solid'), 'the trigger''s name');
  Check(SupplyTriggerOutput(SupplyChargingBlinkFullSolid, PowerSupplyStatusCharging, False) = TriggerBlinking,
    'blinks while charging');
  Check(SupplyTriggerOutput(SupplyChargingBlinkFullSolid, PowerSupplyStatusFull, False) = TriggerOn,
    'solid when full');
  Check(SupplyTriggerOutput(SupplyCharging, PowerSupplyStatusDischarging, False) = TriggerOff, 'off discharging');
  Check(SupplyTriggerOutput(SupplyOnline, 0, True) = TriggerOn, 'online');
  Check(LightTriggerKindOf('none') = TriggerNone, 'none');
  Check(LightTriggerKindOf('disk-activity') = TriggerBlink, 'disk-activity blinks');
  Check(LightTriggerKindOf('kbd-capslock') = TriggerState, 'kbd-capslock is a state');
end;

procedure CheckScsi;
const
  Fixed: array[0..17] of Byte = ($70, 0, $06, 0, 0, 0, 0, 10, 0, 0, 0, 0, $29, $00, 0, 0, 0, 0);
  Descriptor: array[0..7] of Byte = ($72, $02, $04, $01, 0, 0, 0, 0);
  NoMedium: array[0..17] of Byte = ($70, 0, $02, 0, 0, 0, 0, 10, 0, 0, 0, 0, $3A, $00, 0, 0, 0, 0);
  Deferred: array[0..17] of Byte = ($71, 0, $03, 0, 0, 0, 0, 10, 0, 0, 0, 0, $11, $00, 0, 0, 0, 0);
var
  Sense: TScsiSense;
begin
  Check(DecodeScsiSense(@Fixed[0], SizeOf(Fixed), Sense) and (Sense.Key = SenseUnitAttention) and
    (Sense.Code = $29), 'fixed format');
  Check(ScsiSenseAction(Sense, False) = ScsiActionRetry, 'a unit attention on a disk: again');
  Check(ScsiSenseAction(Sense, True) = ScsiActionFail, 'on a removable medium: fails (medium changed)');
  Check(DecodeScsiSense(@Descriptor[0], SizeOf(Descriptor), Sense) and (Sense.Key = SenseNotReady) and
    (Sense.Code = $04) and (Sense.Qualifier = $01), 'descriptor format');
  Check(ScsiSenseAction(Sense, False) = ScsiActionRetry, 'becoming ready: again');
  Check(DecodeScsiSense(@NoMedium[0], SizeOf(NoMedium), Sense) and (ScsiSenseAction(Sense, True) = ScsiActionFail),
    'no medium: fails');
  Check(TextIsEqual(ScsiAdditionalSenseText($3A, 0), 'Medium not present'), 'its text');
  Check(DecodeScsiSense(@Deferred[0], SizeOf(Deferred), Sense) and Sense.Deferred and
    (ScsiSenseAction(Sense, False) = ScsiActionRetry), 'a deferred error: again');
  Check(not DecodeScsiSense(nil, 0, Sense), 'no sense');
  Check(TextIsEqual(ScsiSenseKeyName(SenseIllegalRequest), 'Illegal Request'), 'sense key names');
  Check(TextIsEqual(ScsiDeviceTypeName(ScsiTypeRom), 'CD-ROM'), 'CD-ROM');
end;

procedure CheckSdRegisters;
var
  Cid: array[0..3] of LongWord;
  Identity: TSdCardIdentity;
  Text: array[0..63] of Char;
begin
  { A SanDisk card: MID 03h, OID "SD", PNM "SC32G", PRV 8.0, PSN
    12345678h, MDT 2021/05; as the host keeps it (bits 127..8 shifted
    down by 8). Bits 127..0 are 035344 5343333247 80 12345678 0155 xx. }
  Cid[3] := $00035344;
  Cid[2] := $53433332;
  Cid[1] := $47801234;
  Cid[0] := $56780155;
  DecodeSdCid(Cid, Identity);
  Check(Identity.ManufacturerId = $03, 'manfid');
  Check(Identity.OemId = $5344, 'oemid');
  Check(TextIsEqual(@Identity.Name[0], 'SC32G'), 'name: ' + StrPas(@Identity.Name[0]));
  Check((Identity.HardwareRevision = 8) and (Identity.FirmwareRevision = 0), 'revisions');
  Check(Identity.Serial = $12345678, 'serial');
  Check((Identity.Year = 2021) and (Identity.Month = 5), 'date');
  FormatSdDate(Identity, @Text[0], SizeOf(Text));
  Check(TextIsEqual(@Text[0], '05/2021'), 'date text: ' + StrPas(@Text[0]));
  FormatSdRegister(Cid, @Text[0], SizeOf(Text));
  Check(TextIsEqual(@Text[0], '035344534333324780123456780155' + '00'), 'cid text: ' + StrPas(@Text[0]));
end;

begin
  CheckTable;
  CheckAttributes;
  CheckPowerSupplies;
  CheckHwmon;
  CheckTriggers;
  CheckScsi;
  CheckSdRegisters;
  if Failures > 0 then
  begin
    WriteLn('DEVICE CLASSES TEST: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
  WriteLn('DEVICE CLASSES TEST: all ', Checks, ' checks passed');
end.
