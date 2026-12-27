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
  Host test of the touchpad's kernel side, the parts with no hardware in
  them: HID over I2C's descriptor and commands (Drivers.I2cHidProtocol),
  the report descriptor's field table (Drivers.HidFieldTable), a
  precision touchpad's layout and features (Drivers.HidDigitizer),
  frames put together from parallel and hybrid reports
  (Drivers.TouchpadFrames), the AMD GPIO pin register's trigger and
  debounce bits and a connected pin's register (Drivers.AmdGpioPins),
  how long a DesignWare I2C transfer spins or waits and when its
  interrupt counts as missed (Drivers.DesignWareI2cWaiting), how a
  legacy IRQ descriptor's interrupt is programmed
  (Firmware.LegacyIrqOverrides) and the DesignWare I2C timing
  counts (Drivers.DesignWareI2cTiming).
}
program TouchpadTest;

{$mode objfpc}

uses
  SysUtils,
  Drivers.HidFieldTable,
  Drivers.HidDigitizer,
  Drivers.TouchpadFrames,
  Drivers.I2cHidProtocol,
  Drivers.AmdGpioPins,
  Drivers.DesignWareI2cTiming,
  Drivers.DesignWareI2cWaiting,
  Firmware.LegacyIrqOverrides,
  TouchpadDescriptors;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: AnsiString);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAILED: ', What);
  end;
end;

procedure CheckEqual(Actual, Expected: Int64; const What: AnsiString);
begin
  Check(Actual = Expected, Format('%s: %d instead of %d', [What, Actual, Expected]));
end;

procedure CheckBytes(const Actual: array of Byte; Length: LongWord; const Expected: array of Byte;
  const What: AnsiString);
var
  Index: Integer;
  Same: Boolean;
  Text: AnsiString;
begin
  Same := Length = LongWord(System.Length(Expected));
  if Same then
    for Index := 0 to High(Expected) do
      Same := Same and (Actual[Index] = Expected[Index]);
  Text := '';
  for Index := 0 to Integer(Length) - 1 do
    Text := Text + IntToHex(Actual[Index], 2) + ' ';
  Check(Same, What + ': ' + Text);
end;

{ --- HID over I2C ---------------------------------------------------------------- }

const
  { A PixArt-like HID descriptor at register 0x20: report descriptor at
    0x21 (0x1C0 bytes), input 0x22 (max 0x23), output 0x24, command
    0x25, data 0x26, 093A:0274 version 0x0005. }
  HidDescriptorBytes: array[0..29] of Byte = (
    $1E, $00, $00, $01, $C0, $01, $21, $00, $22, $00, $23, $00, $24, $00, $23, $00,
    $25, $00, $26, $00, $3A, $09, $74, $02, $05, $00, $00, $00, $00, $00);

procedure TestI2cHidProtocol;
var
  Descriptor: THidI2cDescriptor;
  Bad: array[0..29] of Byte;
  Buffer: array[0..HidI2cCommandCapacity - 1] of Byte;
  Length: LongWord;
  Report: array[0..2] of Byte;
  Input: array[0..7] of Byte;
  Payload: PByte;
  PayloadLength: LongWord;
begin
  Check(DecodeHidI2cDescriptor(@HidDescriptorBytes[0], 30, Descriptor), 'HID descriptor accepted');
  CheckEqual(Descriptor.ReportDescriptorLength, $1C0, 'report descriptor length');
  CheckEqual(Descriptor.ReportDescriptorRegister, $21, 'report descriptor register');
  CheckEqual(Descriptor.InputRegister, $22, 'input register');
  CheckEqual(Descriptor.MaximumInputLength, $23, 'maximum input length');
  CheckEqual(Descriptor.CommandRegister, $25, 'command register');
  CheckEqual(Descriptor.DataRegister, $26, 'data register');
  CheckEqual(Descriptor.VendorId, $093A, 'vendor');
  CheckEqual(Descriptor.ProductId, $0274, 'product');
  Check(not DecodeHidI2cDescriptor(@HidDescriptorBytes[0], 29, Descriptor), 'short descriptor refused');
  Move(HidDescriptorBytes, Bad, SizeOf(Bad));
  Bad[2] := $01;
  Bad[3] := $02;
  Check(not DecodeHidI2cDescriptor(@Bad[0], 30, Descriptor), 'version 2.1 refused');
  DecodeHidI2cDescriptor(@HidDescriptorBytes[0], 30, Descriptor);

  Length := EncodeRegister(@Buffer[0], $20);
  CheckBytes(Buffer, Length, [$20, $00], 'descriptor register');
  Length := EncodeSetPower(@Buffer[0], Descriptor, HidI2cPowerOn);
  CheckBytes(Buffer, Length, [$25, $00, $00, $08], 'SET_POWER on');
  Length := EncodeSetPower(@Buffer[0], Descriptor, HidI2cPowerSleep);
  CheckBytes(Buffer, Length, [$25, $00, $01, $08], 'SET_POWER sleep');
  Length := EncodeReset(@Buffer[0], Descriptor);
  CheckBytes(Buffer, Length, [$25, $00, $00, $01], 'RESET');
  Length := EncodeGetReport(@Buffer[0], Descriptor, HidI2cReportFeature, 9);
  CheckBytes(Buffer, Length, [$25, $00, $39, $02, $26, $00], 'GET_REPORT feature 9');
  Length := EncodeGetReport(@Buffer[0], Descriptor, HidI2cReportFeature, 20);
  CheckBytes(Buffer, Length, [$25, $00, $3F, $02, $14, $26, $00], 'GET_REPORT feature 20 (id in a third byte)');
  Report[0] := 10;
  Report[1] := 3;
  Length := EncodeSetReport(@Buffer[0], Descriptor, HidI2cReportFeature, 10, @Report[0], 2);
  CheckBytes(Buffer, Length, [$25, $00, $3A, $03, $26, $00, $04, $00, $0A, $03], 'SET_REPORT input mode 3');
  CheckEqual(EncodeSetReport(@Buffer[0], Descriptor, HidI2cReportFeature, 1, @Buffer[0],
    HidI2cMaximumSetReport + 1), 0, 'too long SET_REPORT refused');

  FillChar(Input, SizeOf(Input), 0);
  Check(DecodeInput(@Input[0], 8, Payload, PayloadLength) = HidI2cInputReset, 'length 0 is the reset');
  Input[0] := $FF;
  Input[1] := $FF;
  Check(DecodeInput(@Input[0], 8, Payload, PayloadLength) = HidI2cInputNothing, '0xFFFF is nothing');
  Input[0] := 5;
  Input[1] := 0;
  Input[2] := 3;
  Check((DecodeInput(@Input[0], 8, Payload, PayloadLength) = HidI2cInputReport) and (PayloadLength = 3) and
    (Payload^ = 3), 'a 3-byte report');
  Input[0] := 9;
  Check(DecodeInput(@Input[0], 8, Payload, PayloadLength) = HidI2cInputDamaged, 'longer than read: damaged');
end;

{ --- Field table and layout -------------------------------------------------------- }

procedure LayoutOf(const Descriptor: TByteList; out Table: THidFieldTable; out Layout: TTouchpadLayout;
  const Name: AnsiString);
begin
  Check(BuildHidFieldTable(@Descriptor[0], System.Length(Descriptor), Table), Name + ': descriptor parsed');
  Check(not Table.Truncated, Name + ': nothing dropped');
  Check(FindTouchpadLayout(Table, Layout), Name + ': a touchpad found');
end;

procedure TestParallelLayout;
var
  Table: THidFieldTable;
  Layout: TTouchpadLayout;
  Buffer: array[0..63] of Byte;
  Length: LongWord;
  Feature: array[0..1] of Byte;
begin
  LayoutOf(ParallelDescriptor, Table, Layout, 'parallel');
  Check(Layout.UsesReportIds, 'parallel: report ids');
  CheckEqual(Layout.Input.ReportId, 4, 'parallel: input report');
  CheckEqual(Layout.Input.FingerCount, 5, 'parallel: fingers');
  CheckEqual(HidReportBytes(Table, HidInputReport, 4), 29, 'parallel: input report bytes');
  Check(Layout.Input.Fingers[4].X.Present and Layout.Input.Fingers[4].Confidence.Present,
    'parallel: fifth finger has X and confidence');
  Check(not Layout.Input.Fingers[0].Width.Present, 'parallel: no contact size');
  Check(Layout.Input.ContactCount.Present and Layout.Input.ScanTime.Present, 'parallel: contact count, scan time');
  Check(Layout.Input.Buttons[1].Present and not Layout.Input.Buttons[2].Present, 'parallel: one button');
  CheckEqual(Layout.LogicalMaximumX, 3200, 'parallel: X maximum');
  CheckEqual(Layout.LogicalMaximumY, 2000, 'parallel: Y maximum');
  CheckEqual(Layout.WidthHundredthsMm, 11000, 'parallel: width (11 cm)');
  CheckEqual(Layout.HeightHundredthsMm, 6900, 'parallel: height (6.9 cm)');
  Check(Layout.ContactCountMaximum.Present and (Layout.ContactCountMaximum.ReportId = 2),
    'parallel: contact count maximum in feature 2');
  Check(Layout.PadType.Present and (Layout.PadType.ReportId = 2), 'parallel: pad type in feature 2');
  Check(Layout.InputMode.Present and (Layout.InputMode.ReportId = 3), 'parallel: input mode in feature 3');
  Check(Layout.SurfaceSwitch.Present and Layout.ButtonSwitch.Present and (Layout.SurfaceSwitch.ReportId = 6),
    'parallel: switches in feature 6');

  { Contact count maximum 5, pad type 0 (clickpad): 0x05. }
  Feature[0] := 2;
  Feature[1] := $05;
  CheckEqual(ReadFeatureValue(Layout, Layout.ContactCountMaximum, @Feature[0], 2, 0), 5,
    'parallel: contact count maximum read');
  CheckEqual(ReadFeatureValue(Layout, Layout.PadType, @Feature[0], 2, -1), 0, 'parallel: pad type read');

  Length := BuildFeatureReport(Layout, Layout.InputMode, InputModeMultiTouch, @Buffer[0], SizeOf(Buffer));
  CheckBytes(Buffer, Length, [3, 3], 'parallel: input mode report');
  Length := BuildFeatureReport(Layout, Layout.SurfaceSwitch, 1, @Buffer[0], SizeOf(Buffer));
  CheckBytes(Buffer, Length, [6, 1], 'parallel: surface switch report');
  WriteFieldValue(Layout.ButtonSwitch.Field, @Buffer[1], Length - 1, 1);
  CheckBytes(Buffer, Length, [6, 3], 'parallel: surface and button switches together');
end;

procedure TestHybridLayout;
var
  Table: THidFieldTable;
  Layout: TTouchpadLayout;
  Buffer: array[0..63] of Byte;
  Length: LongWord;
begin
  LayoutOf(HybridDescriptor, Table, Layout, 'hybrid');
  CheckEqual(Layout.Input.ReportId, 3, 'hybrid: input report');
  CheckEqual(Layout.Input.FingerCount, 2, 'hybrid: fingers');
  Check(Layout.Input.Fingers[1].Width.Present and Layout.Input.Fingers[1].Height.Present, 'hybrid: contact size');
  CheckEqual(Layout.LogicalMaximumX, 1279, 'hybrid: X maximum');
  CheckEqual(Layout.WidthHundredthsMm, 11176, 'hybrid: width (4.4 inches)');
  CheckEqual(Layout.HeightHundredthsMm, 6985, 'hybrid: height (2.75 inches)');
  Check(Layout.ContactCountMaximum.Present and (Layout.ContactCountMaximum.ReportId = 9), 'hybrid: feature 9');
  Check(not Layout.PadType.Present, 'hybrid: no pad type');
  Check(Layout.InputMode.Present and (Layout.InputMode.ReportId = 10), 'hybrid: input mode in feature 10');
  Check(Layout.LatencyMode.Present and (Layout.LatencyMode.ReportId = 11), 'hybrid: latency mode in feature 11');
  Check(not Layout.SurfaceSwitch.Present, 'hybrid: no surface switch');
  Length := BuildFeatureReport(Layout, Layout.InputMode, InputModeMultiTouch, @Buffer[0], SizeOf(Buffer));
  CheckBytes(Buffer, Length, [10, 3], 'hybrid: input mode report');
end;

{ --- Frames ---------------------------------------------------------------------- }

type
  TFingerReport = record
    Tip: Boolean;
    Confident: Boolean;
    Id: Byte;
    X: Word;
    Y: Word;
  end;

function Finger(Tip: Boolean; Id: Byte; X, Y: Word; Confident: Boolean = True): TFingerReport;
begin
  Result.Tip := Tip;
  Result.Confident := Confident;
  Result.Id := Id;
  Result.X := X;
  Result.Y := Y;
end;

{ A report of the parallel touchpad (report 4: five fingers of 5 bytes,
  scan time, contact count, button byte: 30 bytes with the id). }
function ParallelReport(const Fingers: array of TFingerReport; ScanTime: Word; Button: Boolean;
  out Report: TByteList): LongWord;
var
  Index: Integer;
  Start: Integer;
begin
  SetLength(Report, 30);
  FillChar(Report[0], 30, 0);
  Report[0] := 4;
  for Index := 0 to High(Fingers) do
  begin
    Start := 1 + Index * 5;
    Report[Start] := Ord(Fingers[Index].Confident) or (Ord(Fingers[Index].Tip) shl 1) or (Fingers[Index].Id shl 2);
    Report[Start + 1] := Byte(Fingers[Index].X);
    Report[Start + 2] := Byte(Fingers[Index].X shr 8);
    Report[Start + 3] := Byte(Fingers[Index].Y);
    Report[Start + 4] := Byte(Fingers[Index].Y shr 8);
  end;
  Report[26] := Byte(ScanTime);
  Report[27] := Byte(ScanTime shr 8);
  Report[28] := System.Length(Fingers);
  Report[29] := Ord(Button);
  Result := 30;
end;

procedure TestParallelFrames;
var
  Table: THidFieldTable;
  Layout: TTouchpadLayout;
  Assembler: TTouchpadAssembler;
  Frame: TTouchpadFrame;
  Report: TByteList;
  Length: LongWord;
begin
  LayoutOf(ParallelDescriptor, Table, Layout, 'parallel frames');
  InitializeTouchpadAssembler(Assembler, Layout);
  { Two fingers: at the centre and the far corner. }
  Length := ParallelReport([Finger(True, 0, 1600, 1000), Finger(True, 1, 3200, 2000, False)], 100, False, Report);
  Check(AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'parallel: a frame from one report');
  CheckEqual(Frame.ContactCount, 2, 'parallel: two contacts');
  CheckEqual(Frame.Touching, 2, 'parallel: two touching');
  CheckEqual(Frame.Contacts[0].X, 5500, 'parallel: first X (55 mm)');
  CheckEqual(Frame.Contacts[0].Y, 3450, 'parallel: first Y');
  CheckEqual(Frame.Contacts[1].X, 11000, 'parallel: second X');
  Check(Frame.Contacts[0].Confident and not Frame.Contacts[1].Confident, 'parallel: confidence');
  CheckEqual(Frame.ScanTime, 100, 'parallel: scan time');
  CheckEqual(Frame.Buttons, 0, 'parallel: no button');
  { The second lifts (reported with tip off); the button goes down. }
  Length := ParallelReport([Finger(True, 0, 1610, 1000), Finger(False, 1, 3200, 2000)], 200, True, Report);
  Check(AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'parallel: lift frame');
  CheckEqual(Frame.Touching, 1, 'parallel: one touching after the lift');
  CheckEqual(Frame.Contacts[1].Slot, 1, 'parallel: the lifted contact keeps its slot');
  Check(not Frame.Contacts[1].Touching, 'parallel: lifted contact sent as not touching');
  CheckEqual(Frame.Buttons, 1, 'parallel: button down');
  { The first finger moves on alone; the second is gone, its slot free. }
  Length := ParallelReport([Finger(True, 0, 1620, 1000)], 300, False, Report);
  Check(AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'parallel: one finger frame');
  CheckEqual(Frame.ContactCount, 1, 'parallel: just one contact');
  { A finger the device stops reporting without lifting it is let go. }
  Length := ParallelReport([Finger(True, 2, 100, 100)], 400, False, Report);
  Check(AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'parallel: replaced finger frame');
  CheckEqual(Frame.ContactCount, 2, 'parallel: new contact and the vanished one');
  CheckEqual(Frame.Touching, 1, 'parallel: only the new one touches');
  Check(ReleaseAllContacts(Assembler, Frame) and (Frame.ContactCount = 1) and (Frame.Touching = 0),
    'parallel: released all');
  Check(not ReleaseAllContacts(Assembler, Frame), 'parallel: nothing left to release');
  Report[0] := 1;
  Check(not AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'parallel: mouse report ignored');
end;

{ A report of the hybrid touchpad (report 3: two fingers of 7 bytes, scan
  time, contact count, button). }
function HybridReport(const Fingers: array of TFingerReport; Count: Byte; ScanTime: Word; Button: Boolean;
  out Report: TByteList): LongWord;
var
  Index: Integer;
  Start: Integer;
begin
  SetLength(Report, 19);
  FillChar(Report[0], 19, 0);
  Report[0] := 3;
  for Index := 0 to High(Fingers) do
  begin
    Start := 1 + Index * 7;
    Report[Start] := Ord(Fingers[Index].Confident) or (Ord(Fingers[Index].Tip) shl 1) or (Fingers[Index].Id shl 2);
    Report[Start + 1] := Byte(Fingers[Index].X);
    Report[Start + 2] := Byte(Fingers[Index].X shr 8);
    Report[Start + 3] := Byte(Fingers[Index].Y);
    Report[Start + 4] := Byte(Fingers[Index].Y shr 8);
    Report[Start + 5] := 10;
    Report[Start + 6] := 20;
  end;
  Report[15] := Byte(ScanTime);
  Report[16] := Byte(ScanTime shr 8);
  Report[17] := Count;
  Report[18] := Ord(Button);
  Result := 19;
end;

procedure TestHybridFrames;
var
  Table: THidFieldTable;
  Layout: TTouchpadLayout;
  Assembler: TTouchpadAssembler;
  Frame: TTouchpadFrame;
  Report: TByteList;
  Length: LongWord;
begin
  LayoutOf(HybridDescriptor, Table, Layout, 'hybrid frames');
  InitializeTouchpadAssembler(Assembler, Layout);
  { Three fingers: two in the first report, one in the second. }
  Length := HybridReport([Finger(True, 0, 0, 0), Finger(True, 1, 1279, 799)], 3, 50, True, Report);
  Check(not AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'hybrid: first report waits');
  Length := HybridReport([Finger(True, 2, 640, 400)], 0, 50, False, Report);
  Check(AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'hybrid: second report completes');
  CheckEqual(Frame.ContactCount, 3, 'hybrid: three contacts');
  CheckEqual(Frame.Touching, 3, 'hybrid: three touching');
  CheckEqual(Frame.Contacts[1].X, 11176, 'hybrid: right edge');
  CheckEqual(Frame.Contacts[1].Y, 6985, 'hybrid: bottom edge');
  CheckEqual(Frame.Contacts[2].Slot, 2, 'hybrid: third slot');
  CheckEqual(Frame.Contacts[0].Width, 25, 'hybrid: width (10 thousandths of an inch)');
  CheckEqual(Frame.Contacts[0].Height, 50, 'hybrid: height');
  CheckEqual(Frame.Buttons, 1, 'hybrid: button from the first report');
  { A new frame cut short by another's first report: the unfinished one
    is given up. }
  Length := HybridReport([Finger(True, 0, 10, 10), Finger(True, 1, 20, 20)], 3, 60, False, Report);
  Check(not AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'hybrid: next frame waits');
  Length := HybridReport([Finger(True, 0, 11, 10), Finger(True, 1, 21, 20)], 2, 70, False, Report);
  Check(AddTouchpadReport(Assembler, @Report[0], Length, Frame), 'hybrid: two-finger frame');
  CheckEqual(Frame.Touching, 2, 'hybrid: two touching');
  CheckEqual(Frame.ContactCount, 3, 'hybrid: and the third let go');
  Check(not Frame.Contacts[2].Touching and (Frame.Contacts[2].Slot = 2), 'hybrid: third lifted');
end;

{ --- GPIO pins and I2C timing --------------------------------------------------------- }

procedure TestAmdGpioPins;
var
  Register: LongWord;
begin
  Register := WithTrigger(AmdPinInterruptEnable, True, AmdActiveLow);
  CheckEqual(Register, $B00, 'level, active low');
  CheckEqual(WithTrigger(Register, False, AmdActiveBoth), $C00, 'edge, both edges');
  CheckEqual(WithTrigger(0, True, AmdActiveBoth), $300, 'a level line cannot be both: low');
  CheckEqual(WithDebounce(0, 500), $68, '500 us debounce');
  CheckEqual(DebounceMicroseconds($68), 488, '500 us debounce read back');
  CheckEqual(WithDebounce(0, 2000), $78, '2 ms debounce');
  CheckEqual(WithDebounce(0, 50000), $E3, '50 ms debounce');
  CheckEqual(WithDebounce(0, 1000000), $FF, 'a second: the longest');
  CheckEqual(WithDebounce($FF or AmdPinLevel, 0), AmdPinLevel, 'no debounce');
  CheckEqual(DebounceMicroseconds(0), 0, 'no debounce read back');
end;

{ A touchpad's attention line as its GpioInt has it (level, active low,
  no debounce) on a pin the firmware left as an output-less input. }
procedure TestAmdGpioConnect;
var
  Value: LongWord;
begin
  Value := ConnectedPinValue(AmdPinLevel or AmdPinInterruptStatus, True, AmdActiveLow, 0, False);
  CheckEqual(Value and AmdPinLevelTriggered, AmdPinLevelTriggered, 'connected: level triggered');
  CheckEqual((Value and AmdPinActiveLevelMask) shr AmdPinActiveLevelShift, AmdActiveLow, 'connected: active low');
  CheckEqual(Value and AmdPinInterruptEnable, AmdPinInterruptEnable, 'connected: interrupt enabled');
  CheckEqual(Value and AmdPinInterruptUnmasked, 0, 'connected, settling: masked');
  CheckEqual(Value and AmdPinPending, AmdPinPending, 'connected: status written back as 1 (cleared)');
  CheckEqual(Value and AmdPinDebounceControlMask, 0, 'connected: no debounce');
  Value := ConnectedPinValue(AmdPinDebounceRemoveGlitch or $5 or AmdPinInterruptUnmasked, False, AmdActiveHigh,
    500, True);
  CheckEqual(Value and (AmdPinLevelTriggered or AmdPinActiveLevelMask), 0, 'connected: edge, rising');
  CheckEqual(Value and AmdPinInterruptUnmasked, AmdPinInterruptUnmasked, 'connected: unmasked');
  CheckEqual(DebounceMicroseconds(Value), 488, 'connected: debounce replaced');
  CheckEqual(ConnectedPinValue(AmdPinInterruptUnmasked, True, AmdActiveLow, 0, False) and AmdPinInterruptUnmasked, 0,
    'connected without the controller''s interrupt: stays masked');
  { Disconnected (the touchpad's driver stops; Linux's
    amd_gpio_irq_disable and irq_mask): enable and unmask off, a status
    pending cleared, the trigger and debounce kept for the next
    connection. }
  Value := DisconnectedPinValue(AmdPinLevelTriggered or AmdPinInterruptEnable or AmdPinInterruptUnmasked or
    AmdPinInterruptStatus or AmdPinDebounceRemoveGlitch or $5);
  CheckEqual(Value and (AmdPinInterruptEnable or AmdPinInterruptUnmasked), 0, 'disconnected: disabled and masked');
  CheckEqual(Value and AmdPinPending, AmdPinPending, 'disconnected: status written back as 1 (cleared)');
  CheckEqual(Value and AmdPinLevelTriggered, AmdPinLevelTriggered, 'disconnected: trigger kept');
  CheckEqual(Value and (AmdPinDebounceControlMask or AmdPinDebounceCountMask), AmdPinDebounceRemoveGlitch or $5,
    'disconnected: debounce kept');
  CheckEqual(ConnectedPinValue(DisconnectedPinValue(Value), True, AmdActiveLow, 0, True) and
    (AmdPinInterruptEnable or AmdPinInterruptUnmasked), AmdPinInterruptEnable or AmdPinInterruptUnmasked,
    'connected again: enabled and unmasked');
end;

{ 35 bytes read at 400 kHz (a touchpad's input) and the waiting it
  gets. }
procedure TestDesignWareWaiting;
var
  Expected: QWord;
begin
  Expected := ExpectedTransferNanoseconds(0, 35, 400000);
  { 35 data bytes, the address, a byte of framing: 37 x 9 bits. }
  CheckEqual(Expected, 832500, 'a 35 byte read at 400 kHz');
  CheckEqual(ExpectedTransferNanoseconds(2, 30, 400000), 787500, 'a register write then a 30 byte read');
  CheckEqual(ExpectedTransferNanoseconds(4, 0, 0), 540000, 'a 4 byte write at the default 100 kHz');
  CheckEqual(PolledSpinNanoseconds(Expected), 2165000, 'polled: spins twice the bus time and half a millisecond');
  Check(PolledSpinNanoseconds(Expected) < 3000000, 'polled: a touchpad input never sleeps');
  CheckEqual(PolledSpinNanoseconds(ExpectedTransferNanoseconds(2, 658, 400000)), MaximumSpinNanoseconds,
    'polled: a report descriptor spins at most 20 ms');
  CheckEqual(PolledSpinNanoseconds(High(QWord) div 2), MaximumSpinNanoseconds, 'polled: no overflow');
  CheckEqual(InterruptWaitMilliseconds(Expected), 3, 'interrupt wait: the bus time and 2 ms');
  CheckEqual(InterruptWaitMilliseconds(0), 2, 'interrupt wait: at least 2 ms');
  CheckEqual(InterruptWaitMilliseconds(ExpectedTransferNanoseconds(2, 658, 100000)), 20,
    'interrupt wait: at most 20 ms');
  Check(InterruptWasMissed(5, 5, True), 'due and its handler did not run: missed');
  Check(not InterruptWasMissed(5, 6, True), 'due, the handler ran, the wake-up was late: not missed');
  Check(not InterruptWasMissed(5, 5, False), 'not due: not missed');
end;

{ Legacy IRQ descriptors take the MADT's flags (Linux's rule). }
procedure TestLegacyIrqOverrides;
var
  Programming: TInterruptProgramming;
begin
  { IRQ (Level, ActiveLow, Shared) 6 without an override: ISA edge, high. }
  Programming := ProgrammingOfInterrupt(6, True, True, True, 6, False, False);
  Check((Programming.GlobalInterrupt = 6) and not Programming.LevelTriggered and not Programming.ActiveLow,
    'legacy IRQ 6: the ISA defaults');
  Check(Programming.DescriptorOverridden, 'legacy IRQ 6: the descriptor overridden');
  Programming := ProgrammingOfInterrupt(10, False, False, True, 10, False, False);
  Check(not Programming.DescriptorOverridden and not Programming.LevelTriggered, 'legacy IRQ 10 as written');
  { IRQ 9 under an override to GSI 9, level, active low (the SCI's). }
  Programming := ProgrammingOfInterrupt(9, False, False, True, 9, True, True);
  Check(Programming.LevelTriggered and Programming.ActiveLow, 'legacy IRQ 9: the override''s flags');
  { IRQ 0 overridden to GSI 2. }
  CheckEqual(ProgrammingOfInterrupt(0, False, False, True, 2, False, False).GlobalInterrupt, 2,
    'legacy IRQ 0: the override''s GSI');
  { The keyboard's IRQ 1 keeps its descriptor's level, active low. }
  Programming := ProgrammingOfInterrupt(1, True, True, True, 1, False, False);
  Check(Programming.LevelTriggered and Programming.ActiveLow and not Programming.DescriptorOverridden,
    'IRQ 1: the descriptor''s flags');
  { An extended descriptor is taken as written. }
  Programming := ProgrammingOfInterrupt(7, True, True, False, 99, False, False);
  Check((Programming.GlobalInterrupt = 7) and Programming.LevelTriggered and Programming.ActiveLow and
    not Programming.DescriptorOverridden, 'Interrupt descriptor: as written');
end;

procedure TestDesignWareTiming;
var
  Timing: TDesignWareTiming;
begin
  Check(SpeedModeOf(100000) = I2cModeStandard, '100 kHz: standard');
  Check(SpeedModeOf(400000) = I2cModeFast, '400 kHz: fast');
  Check(SpeedModeOf(1000000) = I2cModeFastPlus, '1 MHz: fast plus');
  ComputeTiming(I2cModeStandard, 150000, 300, Timing);
  CheckEqual(Timing.HighCount, 642, 'standard high count at 150 MHz');
  CheckEqual(Timing.LowCount, 749, 'standard low count at 150 MHz');
  ComputeTiming(I2cModeFast, 150000, 300, Timing);
  CheckEqual(Timing.HighCount, 132, 'fast high count');
  CheckEqual(Timing.LowCount, 239, 'fast low count');
  ComputeTiming(I2cModeFastPlus, 150000, 300, Timing);
  CheckEqual(Timing.HighCount, 81, 'fast plus high count');
  CheckEqual(Timing.LowCount, 119, 'fast plus low count');
  CheckEqual(DefaultSdaHold(150000), 45, 'SDA hold at 150 MHz');
  ComputeTiming(I2cModeFast, 133000, 300, Timing);
  CheckEqual(Timing.HighCount, 117, 'fast high count at 133 MHz (rounded)');
end;

begin
  TestI2cHidProtocol;
  TestParallelLayout;
  TestHybridLayout;
  TestParallelFrames;
  TestHybridFrames;
  TestAmdGpioPins;
  TestAmdGpioConnect;
  TestDesignWareTiming;
  TestDesignWareWaiting;
  TestLegacyIrqOverrides;
  if Failures = 0 then
    WriteLn('TOUCHPAD TEST PASSED (', Checks, ' checks)')
  else
  begin
    WriteLn('TOUCHPAD TEST FAILED (', Failures, ' of ', Checks, ' checks)');
    Halt(1);
  end;
end.
