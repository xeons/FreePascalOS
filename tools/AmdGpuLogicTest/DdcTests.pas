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
  AmdGpu.DdcEngine and AmdGpu.DisplayObjects: the I2C engine's fields
  against every DCN's generated ones, the DDC lines' registers and the
  resource pools' num_ddc and I2C speeds, an EDID read through a model
  of the engine (the arbiter, the 144-byte buffer, the transactions,
  the pad's GPIO state put back), and the video BIOS's display paths
  (object table v1.4 and v1.5, the I2C record, the GPIO pin table, the
  UNIPHY transmitters).
}
unit DdcTests;

{$mode objfpc}

interface

procedure RunDdcTests;

implementation

uses
  SysUtils,
  AmdTestSupport,
  AmdGpu.Discovery,
  AmdGpu.RegisterTypes,
  AmdGpu.DisplayIoRegisters,
  AmdGpu.DdcEngine,
  AmdGpu.DisplayObjects,
  AmdGpu.Reg.Dcn300,
  AmdGpu.Reg.Dcn302,
  AmdGpu.Reg.Dcn314,
  AmdGpu.Reg.Dcn320,
  AmdGpu.Reg.Dcn321,
  AmdGpu.Reg.Dcn410;

{$I ddcfields.inc}

procedure CheckRegister(constref Register: TAmdRegister; Offset: LongWord; Segment: Byte; const What: string);
begin
  CheckNumber(Register.Offset, Offset, What + ' offset');
  CheckNumber(Register.Segment, Segment, What + ' segment');
end;

procedure TestLines;
var
  Io: TAmdDisplayIoRegisters;
begin
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 0, 0), Io), 'DCN 3.0.0');
  CheckNumber(Io.DdcCount, 6, 'DCN 3.0.0 num_ddc');
  CheckRegister(Io.I2cControl, $1E98, 2, 'DCN 3.0.0 DC_I2C_CONTROL');
  CheckRegister(Io.DdcLines[1].Setup, $1EA5, 2, 'DCN 3.0.0 DC_I2C_DDC2_SETUP');
  CheckRegister(Io.I2cData, $1EB2, 2, 'DCN 3.0.0 DC_I2C_DATA');
  CheckRegister(Io.DdcLines[0].PadA, $28D1, 2, 'DCN 3.0.0 DC_GPIO_DDC1_A');
  CheckRegister(Io.DdcLines[4].PadA, $28E1, 2, 'DCN 3.0.0 DC_GPIO_DDC5_A');
  CheckRegister(Io.PhyAuxControl, $28FF, 2, 'DCN 3.0.0 PHY_AUX_CNTL');
  CheckRegister(Io.AuxControl5, $291D, 2, 'DCN 3.0.0 DC_GPIO_AUX_CTRL_5');
  CheckRegister(Io.Digs[1].HdmiAcr48N, $21AC, 2, 'DCN 3.0.0 DIG1_HDMI_ACR_48_1');
  CheckRegister(Io.Digs[2].Afmt60958Control2, $227F, 2, 'DCN 3.0.0 AFMT2_AFMT_60958_2');
  CheckRegister(Io.Digs[3].HdmiControl, $2393, 2, 'DCN 3.0.0 DIG3_HDMI_CONTROL');
  CheckNumber(Io.I2cSpeedKhz, 100, 'DCN 3.0.0 i2c_speed_in_khz');
  CheckNumber(Io.I2cHdcpSpeedKhz, 100, 'DCN 3.0.0 i2c_speed_in_khz_hdcp');
  Check(not Io.I2cMemoryLowPower and not Io.I2cClockEnable, 'DCN 3.0.0 has neither I2C light sleep nor clock enable');

  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 0, 2), Io), 'DCN 3.0.2');
  CheckNumber(Io.DdcCount, 5, 'DCN 3.0.2 num_ddc');
  CheckNumber(Io.I2cHdcpSpeedKhz, 5, 'DCN 3.0.2 i2c_speed_in_khz_hdcp');
  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 0, 3), Io), 'DCN 3.0.3');
  CheckNumber(Io.DdcCount, 2, 'DCN 3.0.3 num_ddc');
  CheckNumber(Io.I2cHdcpSpeedKhz, 5, 'DCN 3.0.3 i2c_speed_in_khz_hdcp');

  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 1, 4), Io), 'DCN 3.1.4');
  CheckNumber(Io.DdcCount, 5, 'DCN 3.1.4 num_ddc');
  Check(Io.I2cMemoryLowPower, 'DCN 3.1.4 sets enable_mem_low_power.bits.i2c');
  CheckRegister(Io.I2cMemoryPowerControl, $1EDE, 2, 'DCN 3.1.4 DIO_MEM_PWR_CTRL');
  CheckRegister(Io.Digs[1].HdmiAcr48N, $21AD, 2, 'DCN 3.1.4 DIG1_HDMI_ACR_48_1');
  CheckRegister(Io.Digs[3].HdmiControl, $2394, 2, 'DCN 3.1.4 DIG3_HDMI_CONTROL');

  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(3, 2, 1), Io), 'DCN 3.2.1');
  CheckNumber(Io.DdcCount, 5, 'DCN 3.2.1 num_ddc');
  CheckRegister(Io.DdcLines[4].PadA, $28E1, 2, 'DCN 3.2.1 DC_GPIO_DDC5_A');
  CheckRegister(Io.Digs[1].HdmiAcr48N, $21AD, 2, 'DCN 3.2.1 DIG1_HDMI_ACR_48_1');
  CheckNumber(Io.HdmiDeepColorDepth.Mask, $30000000, 'DCN 3.2.1 HDMI_DEEP_COLOR_DEPTH');
  CheckNumber(Io.HdmiDeepColorEnable.Mask, $01000000, 'DCN 3.2.1 HDMI_DEEP_COLOR_ENABLE');

  Check(ChooseAmdDisplayIoRegisters(AmdIpVersion(4, 0, 1), Io), 'DCN 4.0.1');
  CheckNumber(Io.DdcCount, 4, 'DCN 4.0.1 num_ddc');
  Check(Io.I2cClockEnable, 'DCN 4.0.1 sets DC_I2C_DDC1_CLK_EN');
  CheckNumber(Io.I2cSpeedKhz, 95, 'DCN 4.0.1 i2c_speed_in_khz');
  CheckNumber(Io.I2cHdcpSpeedKhz, 95, 'DCN 4.0.1 i2c_speed_in_khz_hdcp');
  CheckRegister(Io.Digs[1].HdmiAcr48N, $21DB, 2, 'DCN 4.0.1 DIG1_HDMI_ACR_48_1');
  CheckRegister(Io.Digs[2].Afmt60958Control2, $22C7, 2, 'DCN 4.0.1 AFMT2_AFMT_60958_2');
  CheckRegister(Io.Digs[3].HdmiControl, $240A, 2, 'DCN 4.0.1 DIG3_HDMI_CONTROL');
end;

{ --- A model of the engine ------------------------------------------------------ }

var
  Io: TAmdDisplayIoRegisters;
  Registers: array[0..$3FFF] of LongWord;
  Buffer: array[0..1023] of Byte;
  BufferIndex: LongWord;
  { The arbiter's grant to a software request (1, or 2: the DMCU's). }
  Grant: LongWord;
  Edid: array[0..511] of Byte;
  Segment: LongWord;
  Offset: LongWord;
  Gos: LongInt;
  Transactions: string;
  Delays: QWord;
  Writes: LongInt;

function Same(constref A, B: TAmdRegister): Boolean;
begin
  Result := (A.Offset = B.Offset) and (A.Segment = B.Segment);
end;

{ The engine runs its queued transactions: each starts with its address
  byte in the buffer, a write's bytes after it, a read's bytes put there. }
procedure Execute;
var
  Count: LongInt;
  Index: LongInt;
  Transaction: LongWord;
  Bytes: LongInt;
  Position: LongWord;
  Address: Byte;
  Byte_: LongInt;
begin
  Inc(Gos);
  Count := LongInt((Registers[Io.I2cControl.Offset] and AmdI2cControlTransactionCountMask) shr
    AmdI2cControlTransactionCountShift) + 1;
  Position := 0;
  for Index := 0 to Count - 1 do
  begin
    Transaction := Registers[Io.I2cTransactions[Index].Offset];
    Bytes := LongInt((Transaction and AmdI2cTransactionCountMask) shr AmdI2cTransactionCountShift);
    Address := Buffer[Position];
    Inc(Position);
    Transactions := Transactions + IntToHex(Address, 2) + ':' + IntToHex(Transaction, 8) + ' ';
    for Byte_ := 0 to Bytes - 1 do
    begin
      if (Transaction and AmdI2cTransactionRead) <> 0 then
      begin
        Buffer[Position] := Edid[(Segment * 256 + Offset) and 511];
        Inc(Offset);
      end
      else if (Address shr 1) = $30 then
        Segment := Buffer[Position]
      else
        Offset := Buffer[Position];
      Inc(Position);
    end;
  end;
  Registers[Io.I2cSwStatus.Offset] := AmdI2cSwDone;
end;

function ModelRead(Context: Pointer; const Register: TAmdRegister): LongWord;
begin
  if Same(Register, Io.I2cData) then
  begin
    Result := LongWord(Buffer[BufferIndex and 1023]) shl AmdI2cDataByteShift;
    Inc(BufferIndex);
  end
  else
    Result := Registers[Register.Offset];
end;

procedure ModelWrite(Context: Pointer; const Register: TAmdRegister; Value: LongWord);
var
  Status: LongWord;
begin
  Inc(Writes);
  if Same(Register, Io.I2cData) then
  begin
    if (Value and AmdI2cDataIndexWrite) <> 0 then
      BufferIndex := (Value and AmdI2cDataIndexMask) shr AmdI2cDataIndexShift;
    if (Value and AmdI2cDataRead) = 0 then
    begin
      Buffer[BufferIndex and 1023] := (Value and AmdI2cDataByteMask) shr AmdI2cDataByteShift;
      Inc(BufferIndex);
    end;
    Exit;
  end;
  if Same(Register, Io.I2cArbitration) then
  begin
    Status := (Registers[Register.Offset] and AmdI2cArbitrationAccessMask) shr AmdI2cArbitrationAccessShift;
    if (Value and AmdI2cArbitrationSwRequest) <> 0 then
      Status := Grant;
    if (Value and AmdI2cArbitrationSwDone) <> 0 then
      Status := 0;
    Registers[Register.Offset] := (Value and not (AmdI2cArbitrationSwRequest or AmdI2cArbitrationSwDone or
      AmdI2cArbitrationAccessMask)) or (Status shl AmdI2cArbitrationAccessShift);
    Exit;
  end;
  Registers[Register.Offset] := Value;
  if Same(Register, Io.I2cControl) then
  begin
    if (Value and AmdI2cControlSwStatusReset) <> 0 then
      Registers[Io.I2cSwStatus.Offset] := 0;
    { GO starts the queue and reads back 0. }
    if (Value and AmdI2cControlGo) <> 0 then
    begin
      Registers[Register.Offset] := Value and not LongWord(AmdI2cControlGo);
      Execute;
    end;
  end;
end;

procedure ModelDelay(Context: Pointer; Microseconds: LongWord);
begin
  Inc(Delays, Microseconds);
end;

function Access: TAmdDdcAccess;
begin
  Result.Context := nil;
  Result.Read := @ModelRead;
  Result.Write := @ModelWrite;
  Result.Delay := @ModelDelay;
end;

procedure ResetModel(DcnVersion: LongWord);
var
  Index: LongInt;
begin
  ChooseAmdDisplayIoRegisters(DcnVersion, Io);
  FillChar(Registers, SizeOf(Registers), 0);
  FillChar(Buffer, SizeOf(Buffer), 0);
  BufferIndex := 0;
  Grant := 1;
  for Index := 0 to High(Edid) do
    Edid[Index] := Byte(Index xor $5A);
  Segment := 0;
  Offset := 0;
  Gos := 0;
  Transactions := '';
  Delays := 0;
  Writes := 0;
end;

procedure TestEngine;
var
  Data: array[0..AmdEdidBlockBytes - 1] of Byte;
  Index: LongInt;
  Matches: Boolean;
  Line: TAmdDdcLineRegisters;
  Speed: LongWord;
begin
  { Navi 33, DDC3: a 100 MHz crystal (the engine's reference its half),
    MICROSECOND_TIME_BASE_DIV left 0 by the model; the pad in AUX mode
    with its enables set (the 2 ms wait), its GPIO state put back. }
  ResetModel(AmdIpVersion(3, 2, 1));
  Line := Io.DdcLines[2];
  Registers[Line.PadMask.Offset] := AmdPadAuxMode or AmdPadDataMask or AmdPadClockMask;
  Registers[Line.PadA.Offset] := AmdPadDataA;
  Registers[Line.PadEnable.Offset] := AmdPadDataEnable or AmdPadClockEnable;
  Registers[Io.PhyAuxControl.Offset] := $0000C000;
  Check(AmdDdcReadEdidBlock(Access, Io, 2, 50000, 0, @Data[0]), 'EDID block 0 over DDC3');
  Matches := True;
  for Index := 0 to High(Data) do
    if Data[Index] <> Byte(Index xor $5A) then
      Matches := False;
  Check(Matches, 'EDID block 0''s bytes from the buffer after the write''s two bytes');
  CheckNumber(Gos, 1, 'one GO for the offset write and the read');
  Check(Transactions = 'A0:00011100 A1:00803101 ',
    'transaction 0 writes one byte without a stop, transaction 1 reads 128 with the stop (' + Transactions + ')');
  CheckNumber((Registers[Io.I2cControl.Offset] and AmdI2cControlDdcSelectMask) shr AmdI2cControlDdcSelectShift, 2,
    'DC_I2C_DDC_SELECT is the line');
  Speed := Registers[Line.Speed.Offset];
  CheckNumber((Speed and AmdDdcSpeedPrescaleMask) shr AmdDdcSpeedPrescaleShift, 500,
    'prescale: (2 x 50000 kHz / 2) / 100 kHz');
  CheckNumber(Speed and AmdDdcSpeedThresholdMask, 2, 'threshold 2');
  CheckNumber((Speed and AmdDdcSpeedStartStopMask) shr AmdDdcSpeedStartStopShift, 2, 'start/stop timing 2 over 50 kHz');
  CheckNumber(Registers[Line.Setup.Offset] and (AmdDdcSetupTimeLimitMask or AmdDdcSetupEnable or
    AmdDdcSetupSendResetLength), $03000044, 'setup: time limit 3, enabled, reset length 9''s bit');
  CheckNumber(Registers[Line.PadMask.Offset], AmdPadDataPullDown or AmdPadClockPullDown or AmdPadDataMask or
    AmdPadClockMask, 'the pad: pull-downs on, out of AUX mode, the masks put back');
  CheckNumber(Registers[Line.PadA.Offset], AmdPadDataA, 'the pad''s A put back');
  CheckNumber(Registers[Line.PadEnable.Offset], AmdPadDataEnable or AmdPadClockEnable, 'the pad''s EN put back');
  CheckNumber(Registers[Io.AuxControl5.Offset], LongWord(1) shl 14, 'DDC_PAD3_I2CMODE');
  CheckNumber(Registers[Io.PhyAuxControl.Offset], LongWord(1) shl 14, 'AUX3_PAD_RXSEL 1 (the field''s other bit cleared)');
  Check(Delays >= 2000, 'the 2 ms before the pad leaves AUX mode');
  CheckNumber((Registers[Io.I2cArbitration.Offset] and AmdI2cArbitrationAccessMask) shr AmdI2cArbitrationAccessShift, 0,
    'the engine handed back');

  { Block 2: the segment pointer first, three transactions. }
  ResetModel(AmdIpVersion(3, 2, 1));
  Check(AmdDdcReadEdidBlock(Access, Io, 0, 50000, 2, @Data[0]), 'EDID block 2');
  Check(Transactions = '60:00011100 A0:00011100 A1:00803101 ', 'segment, offset, read (' + Transactions + ')');
  Check((Data[0] = ((256 xor $5A) and $FF)) and (Data[127] = ((383 xor $5A) and $FF)), 'block 2 is segment 1''s first half');

  { The DMCU holds the engine: no transaction, the pad put back. }
  ResetModel(AmdIpVersion(3, 2, 1));
  Grant := 2;
  Registers[Io.DdcLines[0].PadMask.Offset] := AmdPadDataMask or AmdPadClockMask;
  Check(not AmdDdcReadEdidBlock(Access, Io, 0, 50000, 0, @Data[0]), 'no EDID while the DMCU has the engine');
  CheckNumber(Gos, 0, 'nothing started');
  CheckNumber(Registers[Io.DdcLines[0].PadMask.Offset] and (AmdPadDataMask or AmdPadClockMask),
    AmdPadDataMask or AmdPadClockMask, 'the pad given back to software');

  { The line's hardware owns it: not even opened. }
  ResetModel(AmdIpVersion(3, 2, 1));
  Registers[Io.DdcLines[0].HwStatus.Offset] := 2;
  Check(not AmdDdcReadEdidBlock(Access, Io, 0, 50000, 0, @Data[0]), 'no EDID while the line''s hardware uses it');
  CheckNumber(Writes, 0, 'nothing written');
  Check(not AmdDdcReadEdidBlock(Access, Io, 5, 50000, 0, @Data[0]), 'a line past num_ddc');

  { DCN 4.0.1: DC_I2C_DDC1_CLK_EN, 95 kHz kept after the release, the
    MICROSECOND_TIME_BASE_DIV reference (100 MHz, XTAL_REF_DIV 2). }
  ResetModel(AmdIpVersion(4, 0, 1));
  Registers[Io.TimeBaseDivider.Offset] := 100 or (2 shl AmdCrystalDividerShift);
  Check(AmdDdcReadEdidBlock(Access, Io, 1, 0, 0, @Data[0]), 'DCN 4.0.1 EDID');
  Check((Registers[Io.DdcLines[1].Setup.Offset] and AmdDdcSetupClockEnable) <> 0, 'DCN 4.0.1 DDC2 clock enabled');
  CheckNumber((Registers[Io.DdcLines[1].Speed.Offset] and AmdDdcSpeedPrescaleMask) shr AmdDdcSpeedPrescaleShift,
    (100000 div 2) div 95, 'DCN 4.0.1 prescale at the HDCP speed after the release');

  { DCN 3.1.4: the I2C memory out of light sleep, back in it after. }
  ResetModel(AmdIpVersion(3, 1, 4));
  Check(AmdDdcReadEdidBlock(Access, Io, 0, 50000, 0, @Data[0]), 'DCN 3.1.4 EDID');
  CheckNumber(Registers[Io.I2cMemoryPowerControl.Offset] and AmdI2cLightSleepForce, 1,
    'DCN 3.1.4 I2C memory forced to light sleep again');
end;

{ --- The display paths -------------------------------------------------------------- }

procedure Put16(var Image: array of Byte; Offset: LongWord; Value: Word);
begin
  Image[Offset] := Value and $FF;
  Image[Offset + 1] := Value shr 8;
end;

procedure TestPaths;
const
  ObjectTable = $100;
  PinTable = $300;
  DceTable = $400;
  { Connector ids: HDMI type A enum 1, DisplayPort enum 1 and 2, USB-C. }
  HdmiConnector = $310C;
  DpConnector1 = $3113;
  DpConnector2 = $3213;
  UsbConnector = $3117;
  { Encoders: UNIPHY enum 1 and 2 (A, B), UNIPHY1 enum 1 (C), UNIPHY3 (G). }
  UniphyA = $211E;
  UniphyB = $221E;
  UniphyC = $2120;
  UniphyG = $2125;
var
  Image: array[0..$7FF] of Byte;
  Paths: TAmdDisplayPaths;
  Minor: Byte;
  Entry: LongWord;

  procedure Path(Index: LongWord; Connector, Records, Encoder: Word);
  begin
    Entry := ObjectTable + 8 + Index * 16;
    Put16(Image, Entry, Connector);
    Put16(Image, Entry + 2, Records);
    Put16(Image, Entry + 4, Encoder);
  end;

begin
  for Minor := 4 to 5 do
  begin
    FillChar(Image, SizeOf(Image), 0);
    Put16(Image, ObjectTable, 8 + 5 * 16);
    Image[ObjectTable + 2] := 1;
    Image[ObjectTable + 3] := Minor;
    Image[ObjectTable + 6] := 5;
    Path(0, HdmiConnector, $80, UniphyA);
    Path(1, DpConnector1, $90, UniphyB);
    Path(2, DpConnector2, $A0, UniphyC);
    Path(3, UsbConnector, $FF0, UniphyG);
    Path(4, $3214, $B0, 0);
    { HDMI: an HPD record, then I2C id 0x93 (hardware, engine 1, line 3). }
    Image[ObjectTable + $80] := 2;
    Image[ObjectTable + $81] := 5;
    Image[ObjectTable + $85] := 1;
    Image[ObjectTable + $86] := 4;
    Image[ObjectTable + $87] := $93;
    Image[ObjectTable + $88] := $A0;
    Image[ObjectTable + $89] := $FF;
    { DP 1: an I2C id the pin table lacks, then 0x91. }
    Image[ObjectTable + $90] := 1;
    Image[ObjectTable + $91] := 4;
    Image[ObjectTable + $92] := $95;
    Image[ObjectTable + $94] := 1;
    Image[ObjectTable + $95] := 4;
    Image[ObjectTable + $96] := $91;
    Image[ObjectTable + $98] := $FF;
    { DP 2: no records. }
    Image[ObjectTable + $A0] := $FF;
    { The pin table (content revision 1): 0x91 and 0x93's data registers. }
    Put16(Image, PinTable, 4 + 3 * 8);
    Image[PinTable + 2] := 2;
    Image[PinTable + 3] := 1;
    Put16(Image, PinTable + 4, $5D91);
    Image[PinTable + 4 + 6] := $91;
    Put16(Image, PinTable + 12, $5DA1);
    Image[PinTable + 12 + 6] := $93;
    Put16(Image, PinTable + 20, $5DB1);
    Image[PinTable + 20 + 6] := $14;
    { dce_info v4.5: dce_refclk_10khz 10000 (100 MHz). }
    Image[DceTable + 2] := 4;
    Image[DceTable + 3] := 5;
    Put16(Image, DceTable + 12, 10000);

    Check(ParseAmdDisplayPaths(@Image[0], SizeOf(Image), ObjectTable, PinTable, DceTable, Paths),
      'display object table v1.' + IntToStr(Minor));
    CheckNumber(Paths.Count, 4, 'v1.' + IntToStr(Minor) + ': the paths with an encoder');
    CheckNumber(Paths.CrystalKhz, 100000, 'the DCE reference clock');
    CheckNumber(LongWord(Paths.Paths[0].Transmitter), 0, 'UNIPHY enum 1 is transmitter A');
    CheckNumber(LongWord(Paths.Paths[1].Transmitter), 1, 'UNIPHY enum 2 is transmitter B');
    CheckNumber(LongWord(Paths.Paths[2].Transmitter), 2, 'UNIPHY1 enum 1 is transmitter C');
    CheckNumber(LongWord(Paths.Paths[3].Transmitter), 6, 'UNIPHY3 enum 1 is transmitter G');
    Check(Paths.Paths[0].HasDdc and (Paths.Paths[0].I2cId = $93) and (Paths.Paths[0].DdcRegister = $5DA1),
      'the HDMI connector''s I2C record past its HPD record');
    Check(Paths.Paths[1].HasDdc and (Paths.Paths[1].I2cId = $91) and (Paths.Paths[1].DdcRegister = $5D91),
      'a record whose pin is missing is passed over');
    Check(not Paths.Paths[2].HasDdc, 'no records, no DDC');
    Check(not Paths.Paths[3].HasDdc, 'records past the image, no DDC');
    CheckNumber(Paths.Paths[0].ConnectorObject, HdmiConnector, 'the connector object');
    CheckNumber(AmdObjectNumber(Paths.Paths[0].ConnectorObject), AmdConnectorHdmiTypeA, 'HDMI type A');
    CheckNumber(LongWord(FindAmdPathOfTransmitter(Paths, 2)), 2, 'transmitter C''s path');
    Check(FindAmdPathOfTransmitter(Paths, 4) < 0, 'no path drives transmitter E');
  end;

  Image[ObjectTable + 3] := 3;
  Check(not ParseAmdDisplayPaths(@Image[0], SizeOf(Image), ObjectTable, PinTable, DceTable, Paths),
    'object table v1.3 is not v1.4 or v1.5');
  Image[ObjectTable + 3] := 4;
  Image[PinTable + 3] := 2;
  Check(ParseAmdDisplayPaths(@Image[0], SizeOf(Image), ObjectTable, PinTable, DceTable, Paths) and
    not Paths.Paths[0].HasDdc, 'a pin table of content revision 2 is not read');
  Check(not ParseAmdDisplayPaths(@Image[0], SizeOf(Image), 0, PinTable, 0, Paths) and (Paths.CrystalKhz = 0),
    'no object table');
  CheckNumber(LongWord(AmdTransmitterOfEncoder($231E)), LongWord(-1), 'UNIPHY enum 3 is no transmitter');
  CheckNumber(LongWord(AmdTransmitterOfEncoder($2225)), LongWord(-1), 'UNIPHY3 enum 2 is no transmitter');
  CheckNumber(LongWord(AmdTransmitterOfEncoder($3121)), LongWord(-1), 'a connector is no encoder');
  CheckNumber(LongWord(AmdTransmitterOfEncoder($2221)), 5, 'UNIPHY2 enum 2 is transmitter F');
end;

procedure RunDdcTests;
begin
  TestFields;
  TestLines;
  TestEngine;
  TestPaths;
end;

end.
