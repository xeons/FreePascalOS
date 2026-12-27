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
  Io.MmcCardRegisters,
  Io.TypecStates,
  Io.UcsiProtocol,
  Io.LightColors;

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
  { An eMMC's (mmc_decode_cid, MMCA version 4): MID 15h, OID 01h, PNM
    "8GTF4R", PRV 10h, PSN 12345678h, MDT 43h (April, 1997 + 3; 16
    years more from extended CSD revision 5). }
  Cid[3] := $00150101;
  Cid[2] := $38475446;
  Cid[1] := $34521012;
  Cid[0] := $34567843;
  DecodeMmcCid(Cid, 8, Identity);
  Check(Identity.ManufacturerId = $15, 'MMC manfid');
  Check(Identity.OemId = $01, 'MMC oemid');
  Check(TextIsEqual(@Identity.Name[0], '8GTF4R'), 'MMC name: ' + StrPas(@Identity.Name[0]));
  Check(Identity.ProductRevision = $10, 'MMC prv');
  Check(Identity.Serial = $12345678, 'MMC serial');
  Check((Identity.Year = 2016) and (Identity.Month = 4), 'MMC date');
  DecodeMmcCid(Cid, 4, Identity);
  Check(Identity.Year = 2000, 'MMC date before extended CSD revision 5');
end;

procedure CheckLightColors;
var
  Values: TLightComponents;
  Colors: array[0..2] of Byte;
  Text: array[0..63] of Char;
begin
  Check(TextIsEqual(LightColorName(LightColorMulti), 'multicolor') and TextIsEqual(LightColorName(LightColorAmber),
    'amber') and TextIsEqual(LightColorName(99), ''), 'light colour names');
  { DIV_ROUND_CLOSEST(brightness * intensity, max_brightness). }
  Check(LightColorComponent(100, 100, 100) = 100, 'a part at full');
  Check(LightColorComponent(50, 255, 100) = 128, 'a part rounded to the closest');
  Check(LightColorComponent(0, 100, 100) = 0, 'a dark part');
  Check(ParseLightIntensities('100 0x20 010' + #10, 3, Values) and (Values[0] = 100) and (Values[1] = 32) and
    (Values[2] = 8), 'multi_intensity read as %i');
  Check(not ParseLightIntensities('100 20', 3, Values), 'multi_intensity: too few');
  Check(not ParseLightIntensities('1 2 3 4', 3, Values), 'multi_intensity: too many');
  Check(not ParseLightIntensities('-1 2 3', 3, Values), 'multi_intensity: negative');
  Values[0] := 255;
  Values[1] := 0;
  Values[2] := 7;
  FormatLightIntensities(Values, 3, @Text[0], SizeOf(Text));
  Check(TextIsEqual(@Text[0], '255 0 7'), 'multi_intensity shown: ' + StrPas(@Text[0]));
  Colors[0] := LightColorRed;
  Colors[1] := LightColorGreen;
  Colors[2] := LightColorBlue;
  FormatLightColorNames(@Colors[0], 3, @Text[0], SizeOf(Text));
  Check(TextIsEqual(@Text[0], 'red green blue'), 'multi_index: ' + StrPas(@Text[0]));
end;

{ A model PPM: one dual role connector with a PD charger dock (20 V at
  3 A of 3.25 A, the second of its two fixed PDOs) in DisplayPort mode. }
type
  TModelPpm = record
    Cci: LongWord;
    Message: array[0..47] of Byte;
    Commands: LongInt;
    Acks: LongInt;
    ConnectorAcks: LongInt;
    Waits: LongInt;
    { CCI refreshed (poll_cci) and read as it is (read_cci). }
    Polls: LongInt;
    Reads: LongInt;
    { CCI names connector 1 on the next command's completion. }
    ChangeOnNext: Boolean;
  end;
  PModelPpm = ^TModelPpm;

procedure SetBits(Data: PByte; Offset, Size: LongWord; Value: QWord);
var
  Index: LongInt;
  Bit: LongWord;
begin
  for Index := 0 to LongInt(Size) - 1 do
  begin
    Bit := Offset + LongWord(Index);
    if ((Value shr Index) and 1) <> 0 then
      Data[Bit div 8] := Data[Bit div 8] or (1 shl (Bit mod 8));
  end;
end;

procedure Answer(Ppm: PModelPpm; Length: LongWord);
begin
  Ppm^.Cci := UcsiCciCommandComplete or (Length shl 8);
end;

function ModelControl(Context: Pointer; Command: QWord): Boolean;
var
  Ppm: PModelPpm;
  Offset: LongWord;
begin
  Ppm := PModelPpm(Context);
  Inc(Ppm^.Commands);
  FillChar(Ppm^.Message, SizeOf(Ppm^.Message), 0);
  Offset := (Command shr 32) and $FF;
  case Command and $FF of
    UcsiPpmReset: Ppm^.Cci := UcsiCciResetComplete;
    UcsiAckCcCi:
      begin
        Inc(Ppm^.Acks);
        if (Command and UcsiAckConnectorChange) <> 0 then
          Inc(Ppm^.ConnectorAcks);
        Ppm^.Cci := UcsiCciAckComplete;
      end;
    UcsiSetNotificationEnable: Answer(Ppm, 0);
    UcsiGetCapability:
      begin
        SetBits(@Ppm^.Message[0], 0, 32, UcsiAttributePowerAcSupply);
        SetBits(@Ppm^.Message[0], 32, 8, 1);
        SetBits(@Ppm^.Message[0], 40, 16, UcsiFeatureAltModeDetails or UcsiFeaturePdoDetails);
        SetBits(@Ppm^.Message[0], 64, 8, 1);
        SetBits(@Ppm^.Message[0], 96, 16, $0300);
        SetBits(@Ppm^.Message[0], 112, 16, $0200);
        Answer(Ppm, 16);
      end;
    UcsiGetConnectorCapability:
      begin
        { DRP and USB 3; provider and consumer. }
        SetBits(@Ppm^.Message[0], 0, 8, $44);
        SetBits(@Ppm^.Message[0], 8, 2, 3);
        Answer(Ppm, 4);
      end;
    UcsiGetConnectorStatus:
      begin
        SetBits(@Ppm^.Message[0], 0, 16, UcsiChangeConnect);
        SetBits(@Ppm^.Message[0], 16, 3, UcsiOpModePd);
        SetBits(@Ppm^.Message[0], 19, 1, 1);
        SetBits(@Ppm^.Message[0], 20, 1, 0);
        SetBits(@Ppm^.Message[0], 21, 8, 3);
        SetBits(@Ppm^.Message[0], 29, 3, UcsiPartnerDfp);
        { RDO: position 2, 3 A operating, 3.25 A maximum. }
        SetBits(@Ppm^.Message[0], 32, 32, (QWord(2) shl 28) or (300 shl 10) or 325);
        Answer(Ppm, 9);
      end;
    UcsiGetPdos:
      begin
        SetBits(@Ppm^.Message[0], 0, 32, (100 shl 10) or 300);
        SetBits(@Ppm^.Message[0], 32, 32, (400 shl 10) or 325);
        Answer(Ppm, 8);
      end;
    UcsiGetAlternateModes:
      if Offset = 0 then
      begin
        SetBits(@Ppm^.Message[0], 0, 16, $FF01);
        SetBits(@Ppm^.Message[0], 16, 32, $1C46);
        Answer(Ppm, 6);
      end
      else
        Answer(Ppm, 0);
    UcsiGetCurrentCam: Answer(Ppm, 1);
  else
    Ppm^.Cci := UcsiCciCommandComplete or UcsiCciNotSupported;
  end;
  if Ppm^.ChangeOnNext and ((Command and $FF) <> UcsiAckCcCi) then
  begin
    Ppm^.Cci := Ppm^.Cci or (1 shl 1);
    Ppm^.ChangeOnNext := False;
  end;
  Result := True;
end;

function ModelReadCci(Context: Pointer; Poll: Boolean; out Cci: LongWord): Boolean;
begin
  if Poll then
    Inc(PModelPpm(Context)^.Polls)
  else
    Inc(PModelPpm(Context)^.Reads);
  Cci := PModelPpm(Context)^.Cci;
  Result := True;
end;

procedure ModelReadMessage(Context: Pointer; Data: PByte; Size: LongWord);
begin
  Move(PModelPpm(Context)^.Message[0], Data^, Size);
end;

{ The model notifies at once: each command's completion. }
function ModelWait(Context: Pointer; Milliseconds: LongWord): Boolean;
begin
  Inc(PModelPpm(Context)^.Waits);
  Result := True;
end;

procedure CheckUcsi;
var
  Ppm: TModelPpm;
  Box: TUcsiMailbox;
  Data: array[0..23] of Byte;
  Capability: TUcsiCapability;
  Reading: TUcsiConnectorReading;
  State: TTypecPortState;
  Values: TPowerSupplyValues;
  Length: LongInt;
begin
  FillChar(Ppm, SizeOf(Ppm), 0);
  FillChar(Box, SizeOf(Box), 0);
  FillChar(Reading, SizeOf(Reading), 0);
  Box.Version := UcsiVersion2_0;
  Box.Transport.Context := @Ppm;
  Box.Transport.Control := @ModelControl;
  Box.Transport.ReadCci := @ModelReadCci;
  Box.Transport.ReadMessage := @ModelReadMessage;
  Box.Transport.Wait := @ModelWait;
  Check(UcsiResetPpm(Box) and (Ppm.Waits = 1), 'ucsi: the PPM reset');
  FillChar(Data, SizeOf(Data), 0);
  Length := UcsiRunCommand(Box, UcsiGetCapability, @Data[0], 16, False);
  DecodeUcsiCapability(@Data[0], Capability);
  Check((Length = 16) and (Ppm.Acks = 1), 'ucsi: a command answered and acknowledged');
  Check((Capability.Connectors = 1) and (Capability.AltModes = 1) and (Capability.PdVersion = $0300) and
    (Capability.TypecVersion = $0200), 'ucsi: GET_CAPABILITY');
  Check((UcsiSupportedNotifications(Capability, UcsiVersion1_2) and UcsiNotifyCamChange) <> 0,
    'ucsi: CAM change notifications with alternate mode details');
  Check(UcsiConnectorCommand(UcsiGetConnectorStatus, 1) = $10012, 'ucsi: a connector''s command');
  Check(UcsiRunCommand(Box, $33, nil, 0, False) = UcsiNotSupported, 'ucsi: not supported');
  Check(Ppm.Acks = 2, 'ucsi: a failed command acknowledged too');
  { ucsi_acpi's way: the notification completes, CCI read as it is. }
  Box.Notifications := True;
  Ppm.Polls := 0;
  Ppm.Reads := 0;
  Check((UcsiRunCommand(Box, UcsiGetCapability, @Data[0], 16, False) = 16) and (Ppm.Polls = 0) and
    (Ppm.Reads = 2), 'ucsi: a command completed by notification, CCI not refreshed');
  Box.Notifications := False;
  Ppm.ChangeOnNext := True;
  UcsiRunCommand(Box, UcsiSetNotificationEnable, nil, 0, False);
  Check(Box.PendingConnectors = 2, 'ucsi: a change during a command kept');
  FillChar(Data, SizeOf(Data), 0);
  UcsiRunCommand(Box, UcsiConnectorCommand(UcsiGetConnectorCapability, 1), @Data[0], 16, False);
  DecodeUcsiConnectorCapability(@Data[0], Box.Version, Reading.Capability);
  FillChar(Data, SizeOf(Data), 0);
  UcsiRunCommand(Box, UcsiConnectorCommand(UcsiGetConnectorStatus, 1), @Data[0], 19, True);
  Check(Ppm.ConnectorAcks = 1, 'ucsi: the connector change acknowledged');
  DecodeUcsiConnectorStatus(@Data[0], Box.Version, Reading.Status);
  Check(Reading.Status.Connected and not Reading.Status.PowerSource and
    (Reading.Status.PowerOperationMode = UcsiOpModePd) and (Reading.Status.PartnerType = UcsiPartnerDfp),
    'ucsi: GET_CONNECTOR_STATUS');
  FillChar(Data, SizeOf(Data), 0);
  UcsiRunCommand(Box, UcsiConnectorCommand(UcsiGetPdos, 1), @Data[0], 16, False);
  Reading.PdoCount := 2;
  Reading.SourcePdos[0] := PLongWord(@Data[0])^;
  Reading.SourcePdos[1] := PLongWord(@Data[4])^;
  Reading.PartnerModeCount := 1;
  Reading.PartnerModes[0].Svid := $FF01;
  Reading.ActiveMode := 0;
  UcsiPortState(Capability, Reading, State);
  Check(State.Connected and not State.PowerSource and not State.DataHost and State.DualPower and State.DualData,
    'ucsi: roles (a DFP partner: the port is the device)');
  Check(State.PdCapable and (State.PowerOperationMode = TypecOperationPd), 'ucsi: power delivery');
  Check((State.VoltageMillivolts = 20000) and (State.CurrentMilliamps = 3000) and (State.MaximumMilliwatts = 65000),
    'ucsi: the contract: ' + IntToStr(State.VoltageMillivolts) + ' mV ' + IntToStr(State.CurrentMilliamps) + ' mA');
  Check((State.ModeCount = 1) and (State.ModeSvids[0] = $FF01) and State.ModeActive[0], 'ucsi: DisplayPort mode');
  Check((State.UsbMode = TypecUsbMode3) and (State.Orientation = TypecOrientationUnknown), 'ucsi: USB 3, no orientation');
  Check((State.TypecRevision = $0200) and (State.PdRevision = $0300), 'ucsi: revisions');
  UcsiSupplyValues(Capability, Reading, Values);
  Check(Values.Values[PowerOnline] = 1, 'ucsi psy: online');
  Check(Values.Values[PowerUsbType] = PowerSupplyUsbPd, 'ucsi psy: usb_type PD');
  Check((Values.Values[PowerVoltageMax] = 20000000) and (Values.Values[PowerVoltageNow] = 20000000), 'ucsi psy: voltage');
  Check((Values.Values[PowerCurrentMax] = 3250000) and (Values.Values[PowerCurrentNow] = 3000000), 'ucsi psy: current');
  Check(Values.Values[PowerScope] = PowerSupplyScopeSystem, 'ucsi psy: scope');
  Reading.Status.Connected := False;
  Reading.Status.PowerOperationMode := UcsiOpModeTypec1_5;
  UcsiSupplyValues(Capability, Reading, Values);
  Check((Values.Values[PowerOnline] = 0) and (Values.Values[PowerCurrentMax] = 0) and
    (Values.Values[PowerUsbType] = PowerSupplyUsbC), 'ucsi psy: nothing plugged in');
end;

begin
  CheckTable;
  CheckAttributes;
  CheckPowerSupplies;
  CheckHwmon;
  CheckTriggers;
  CheckScsi;
  CheckSdRegisters;
  CheckUcsi;
  CheckLightColors;
  if Failures > 0 then
  begin
    WriteLn('DEVICE CLASSES TEST: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
  WriteLn('DEVICE CLASSES TEST: all ', Checks, ' checks passed');
end.
