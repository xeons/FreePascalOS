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
  ASIX AX88179 and AX88178A (Linux 7.3.7's drivers/net/usb/
  ax88179_178a.c): the register sequences and the framing, over a
  table of routines that reach the device (vendor requests to the
  device: 1 the MAC's registers with the value the register and the
  index its length, 2 the PHY's with the value the PHY and the index
  the register, 4 the EEPROM, 5 the eFuse), so that the sequences run
  against a model of the chip in make usb-descriptor-test and against
  the device in Drivers.UsbAx88179.

  Each routine is the Linux function its comment names, in the same
  order of requests with the same values.
}
unit Drivers.Ax88179Rules;

{$mode objfpc}
{$pointermath on}

interface

const
  AxAccessMac = $01;
  AxAccessPhy = $02;
  AxAccessEeprom = $04;
  AxAccessEfuse = $05;
  AxPhyId = $03;

  AxPhysicalLinkStatus = $02;
  AxUsbSuperSpeed = $04;
  AxUsbHighSpeed = $02;
  AxGeneralStatus = $03;
  AxSecondLoad = $04;
  AxSromAddress = $07;
  AxSromCommand = $0A;
  AxEepromRead = $04;
  AxEepromBusy = $10;
  AxSromDataLow = $08;
  AxSromDataHigh = $09;
  AxRxControl = $0B;
  AxRxControlDropCrcError = $0100;
  AxRxControlIpe = $0200;
  AxRxControlStart = $0080;
  AxRxControlAcceptPhysical = $0020;
  AxRxControlAcceptMulticast = $0010;
  AxRxControlAcceptBroadcast = $0008;
  AxRxControlAllMulticast = $0002;
  AxRxControlPromiscuous = $0001;
  AxRxControlStop = $0000;
  AxNodeId = $10;
  AxMulticastFilterArray = $16;
  AxMulticastFilterSize = 8;
  AxMaximumMulticast = 64;
  AxMediumStatusMode = $22;
  AxMediumGigaMode = $01;
  AxMediumFullDuplex = $02;
  AxMediumEnable125MHz = $08;
  AxMediumRxFlowControl = $10;
  AxMediumTxFlowControl = $20;
  AxMediumReceiveEnable = $100;
  AxMediumPortSpeed = $200;
  AxMediumJumboEnable = $8040;
  AxMonitorMode = $24;
  AxMonitorModeRemoteWakeLink = $02;
  AxMonitorModeRemoteWakeMagic = $04;
  AxMonitorModePmePolarity = $20;
  AxMonitorModePmeType = $40;
  AxGpioControl = $25;
  AxGpioControlGpio3 = $80;
  AxGpioControlGpio2 = $40;
  AxGpioControlGpio1 = $20;
  AxPhyPowerResetControl = $26;
  AxPhyPowerResetBulkInZero = $0010;
  AxPhyPowerResetIprl = $0020;
  AxPhyPowerResetAutoDetach = $1000;
  AxRxBulkInQueueControl = $2E;
  AxClockSelect = $33;
  AxClockSelectBcs = $01;
  AxClockSelectAcs = $02;
  AxClockSelectUlr = $08;
  AxRxChecksumControl = $34;
  AxTxChecksumControl = $35;
  AxChecksumIp = $01;
  AxChecksumTcp = $02;
  AxChecksumUdp = $04;
  AxChecksumTcpV6 = $20;
  AxChecksumUdpV6 = $40;
  AxLedControl = $73;
  AxPauseWaterLevelHigh = $54;
  AxPauseWaterLevelLow = $55;

  GmiiPhyStatus = $11;
  GmiiPhyStatusSpeedMask = $C000;
  GmiiPhyStatusGiga = $8000;
  GmiiPhyStatus100 = $4000;
  GmiiPhyStatusFull = $2000;
  GmiiPhyStatusLink = $400;
  GmiiLedActive = $1A;
  GmiiLedActiveMask = $FF8F;
  GmiiLedLink = $1C;
  GmiiLedLinkMask = $F888;
  GmiiPhyPage = $1E;
  GmiiPhyPageSelect = $1F;
  GmiiPageExtended = $0007;
  GmiiPage0 = $0000;
  GmiiPage3 = $0003;
  GmiiPage5 = $0005;

  MiiBmcr = $00;
  MiiBmsr = $01;
  MiiAdvertise = $04;
  MiiLpa = $05;
  MiiCtrl1000 = $09;
  MiiStat1000 = $0A;
  MiiMmdControl = $0D;
  MiiMmdData = $0E;
  MiiPhyAddress = $19;
  MiiMmdControlNoIncrement = $4000;
  BmcrAutonegotiationEnable = $1000;
  BmcrAutonegotiationRestart = $0200;
  BmcrFullDuplex = $0100;
  BmcrSpeed1000 = $0040;
  BmcrSpeed100 = $2000;
  BmsrAutonegotiationComplete = $0020;
  MdioMmdPcs = 3;
  MdioMmdAn = 7;
  MdioPcsEeeAble = 20;
  MdioAnEeeAdvertise = 60;
  MdioAnEeeLinkPartner = 61;
  MdioEee100Tx = $0002;
  MdioEee1000T = $0004;

  { The interrupt endpoint's link bit (AX_INT_PPLS_LINK) and the
    receive header's bits. }
  AxInterruptLink = $00010000;
  AxRxHeaderCrcError = $20000000;
  AxRxHeaderDropError = $80000000;
  AxTxHeaderPadding = $80008000;
  AxTxHeaderBytes = 8;

  { The LED value (EEPROM 42h, eFuse 51 and 52). }
  Led0Active = $0001;
  Led0Link10 = $0002;
  Led0Link100 = $0004;
  Led0Link1000 = $0008;
  Led0FullDuplex = $0010;
  Led0Usb3Mask = $001F;
  Led1Active = $0020;
  Led1Link10 = $0040;
  Led1Link100 = $0080;
  Led1Link1000 = $0100;
  Led1FullDuplex = $0200;
  Led1Usb3Mask = $03E0;
  Led2Active = $0400;
  Led2Link10 = $0800;
  Led2Link100 = $1000;
  Led2Link1000 = $2000;
  Led2FullDuplex = $4000;
  Led2Usb3Mask = $7C00;
  LedValid = $8000;

type
  { The device's requests: the bytes moved (below 0: failed). }
  TAxRequest = function(Context: Pointer; Command: Byte; Value, Index, Size: Word; Data: PByte): LongInt;

  TAx88179Access = record
    Context: Pointer;
    Read: TAxRequest;
    Write: TAxRequest;
    Sleep: procedure(Context: Pointer; Milliseconds: LongWord);
    Milliseconds: function(Context: Pointer): QWord;
  end;

  { struct ax88179_data, and what the driver keeps of usbnet's. }
  TAx88179State = record
    RxControl: Word;
    EeeEnabled: Boolean;
    EeeActive: Boolean;
    WakeSupported: Boolean;
    { The address: in, the one usbnet has (random); out, the chip's if
      it has a usable one. }
    Address: array[0..5] of Byte;
    RxUrbSize: LongWord;
    Mtu: LongWord;
    LinkUp: Boolean;
    SpeedMegabits: LongWord;
    FullDuplex: Boolean;
  end;

  TAxFrameSink = procedure(Context: Pointer; Frame: PByte; Length: LongWord);

{ AX88179_BULKIN_SIZE[Index]'s 5 bytes. }
procedure AxBulkInSize(Index: Integer; Bytes: PByte);
{ ax88179_reset (the PHY powered, the clocks, the address, the bulk IN
  and checksum settings, the receive control, the medium, the LEDs,
  EEE off, autonegotiation restarted). }
procedure Ax88179Reset(const Access: TAx88179Access; var State: TAx88179State);
{ ax88179_link_reset: the medium for the PHY's speed; State.LinkUp
  says whether the carrier goes on. }
procedure Ax88179LinkReset(const Access: TAx88179Access; var State: TAx88179State);
{ ax88179_net_reset (usbnet's reset at open). }
procedure Ax88179NetReset(const Access: TAx88179Access; var State: TAx88179State);
{ ax88179_stop: receiving off. }
procedure Ax88179Stop(const Access: TAx88179Access);
{ ax88179_unbind: receiving stopped, the clocks and the PHY off. }
procedure Ax88179Unbind(const Access: TAx88179Access);
{ ax88179_set_multicast's register values: the receive control and,
  when it is used (UseFilter), the 8-byte hash filter. }
procedure Ax88179MulticastFilter(Promiscuous, AllMulticast: Boolean; Addresses: PByte; Count: LongWord;
  out RxControl: Word; out UseFilter: Boolean; Filter: PByte);
{ ax88179_set_multicast. }
procedure Ax88179SetMulticast(const Access: TAx88179Access; var State: TAx88179State; Promiscuous,
  AllMulticast: Boolean; Addresses: PByte; Count: LongWord);
{ ether_crc of a 6-byte address. }
function EthernetCrc(Address: PByte): LongWord;
{ ax88179_status: whether a report gives the link (Link). }
function Ax88179StatusLink(Data: PByte; Length: LongWord; out Link: Boolean): Boolean;
{ ax88179_rx_fixup: each packet of a transfer to Sink; true when the
  last one was delivered (Linux's 1), false otherwise (an rx error for
  usbnet). Errors counts packets dropped for CRC, drop or runt. }
function TakeAx88179Transfer(Data: PByte; Length: LongWord; Sink: TAxFrameSink; Context: Pointer;
  var Errors: LongWord): Boolean;
{ ax88179_tx_fixup: Frame behind its 8-byte header in Buffer; the
  transfer's length. }
function BuildAx88179Frame(Frame: PByte; Length, MaximumPacket: LongWord; Buffer: PByte): LongWord;
{ ax88179_convert_old_led's value for the old LED mode byte. }
function Ax88179OldLedValue(Mode: Byte): Word;
{ ax88179_led_setting's GMII_LED_ACT, GMII_LED_LINK and AX_LEDCTRL
  values for a LED value and the registers read. }
procedure Ax88179LedRegisters(LedValue, ActiveRead, LinkRead: Word; out Active, Link: Word; out FullDuplex: Byte);
{ The eFuse's checksum and LED value (ax88179_check_efuse). }
function Ax88179EfuseLed(Efuse: PByte; out LedValue: Word): Boolean;
{ The EEPROM's first 12 bytes' checksum (ax88179_check_eeprom). }
function Ax88179EepromValid(Eeprom: PByte): Boolean;

implementation

const
  BulkInSizes: array[0..3, 0..4] of Byte = (
    (7, $4F, 0, $12, $FF),
    (7, $20, 3, $16, $FF),
    (7, $AE, 7, $18, $FF),
    (7, $CC, $4C, $18, 8));
  { HZ / 10. }
  PollMilliseconds = 100;
  EthernetHeaderBytes = 14;

procedure AxBulkInSize(Index: Integer; Bytes: PByte);
var
  Position: Integer;
begin
  for Position := 0 to 4 do
    Bytes[Position] := BulkInSizes[Index, Position];
end;

{ ax88179_read_cmd and ax88179_write_cmd: 2 and 4 byte values little
  endian. }
function ReadValue(const Access: TAx88179Access; Command: Byte; Value, Index, Size: Word; out Data: LongWord): LongInt;
var
  Bytes: array[0..3] of Byte;
begin
  Bytes[0] := 0;
  Bytes[1] := 0;
  Bytes[2] := 0;
  Bytes[3] := 0;
  Result := Access.Read(Access.Context, Command, Value, Index, Size, @Bytes[0]);
  Data := Bytes[0] or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or (LongWord(Bytes[3]) shl 24);
end;

function ReadWord(const Access: TAx88179Access; Command: Byte; Value, Index: Word; out Data: Word): LongInt;
var
  Read: LongWord;
begin
  Result := ReadValue(Access, Command, Value, Index, 2, Read);
  Data := Word(Read);
end;

function ReadByte(const Access: TAx88179Access; Command: Byte; Value, Index: Word; out Data: Byte): LongInt;
var
  Read: LongWord;
begin
  Result := ReadValue(Access, Command, Value, Index, 1, Read);
  Data := Byte(Read);
end;

function WriteWord(const Access: TAx88179Access; Command: Byte; Value, Index: Word; Data: Word): LongInt;
var
  Bytes: array[0..1] of Byte;
begin
  Bytes[0] := Byte(Data);
  Bytes[1] := Byte(Data shr 8);
  Result := Access.Write(Access.Context, Command, Value, Index, 2, @Bytes[0]);
end;

function WriteByte(const Access: TAx88179Access; Command: Byte; Value, Index: Word; Data: Byte): LongInt;
begin
  Result := Access.Write(Access.Context, Command, Value, Index, 1, @Data);
end;

function ReadMacWord(const Access: TAx88179Access; Register: Word): Word;
begin
  Result := 0;
  ReadWord(Access, AxAccessMac, Register, 2, Result);
end;

function ReadMacByte(const Access: TAx88179Access; Register: Word): Byte;
begin
  Result := 0;
  ReadByte(Access, AxAccessMac, Register, 1, Result);
end;

procedure WriteMacWord(const Access: TAx88179Access; Register: Word; Value: Word);
begin
  WriteWord(Access, AxAccessMac, Register, 2, Value);
end;

procedure WriteMacByte(const Access: TAx88179Access; Register: Word; Value: Byte);
begin
  WriteByte(Access, AxAccessMac, Register, 1, Value);
end;

{ ax88179_mdio_read / ax88179_mdio_write. }
function ReadPhy(const Access: TAx88179Access; Register: Word): Word;
begin
  Result := 0;
  ReadWord(Access, AxAccessPhy, AxPhyId, Register, Result);
end;

procedure WritePhy(const Access: TAx88179Access; Register: Word; Value: Word);
begin
  WriteWord(Access, AxAccessPhy, AxPhyId, Register, Value);
end;

{ ax88179_phy_mmd_indirect. }
procedure SelectMmd(const Access: TAx88179Access; Address, Device: Word);
begin
  WritePhy(Access, MiiMmdControl, Device);
  WritePhy(Access, MiiMmdData, Address);
  WritePhy(Access, MiiMmdControl, Device or MiiMmdControlNoIncrement);
end;

{ ax88179_phy_read_mmd_indirect: below 0 failed. }
function ReadMmd(const Access: TAx88179Access; Address, Device: Word): LongInt;
var
  Value: Word;
begin
  SelectMmd(Access, Address, Device);
  Value := 0;
  Result := ReadWord(Access, AxAccessPhy, AxPhyId, MiiMmdData, Value);
  if Result >= 0 then
    Result := Value;
end;

procedure WriteMmd(const Access: TAx88179Access; Address, Device, Data: Word);
begin
  SelectMmd(Access, Address, Device);
  WritePhy(Access, MiiMmdData, Data);
end;

function EthernetCrc(Address: PByte): LongWord;
var
  Crc: LongWord;
  Index, Bit: Integer;
  Reversed: LongWord;
begin
  { bitrev32(crc32_le(~0, data, 6)). }
  Crc := $FFFFFFFF;
  for Index := 0 to 5 do
  begin
    Crc := Crc xor Address[Index];
    for Bit := 0 to 7 do
      if (Crc and 1) <> 0 then
        Crc := (Crc shr 1) xor $EDB88320
      else
        Crc := Crc shr 1;
  end;
  Reversed := 0;
  for Bit := 0 to 31 do
    if (Crc and (LongWord(1) shl Bit)) <> 0 then
      Reversed := Reversed or (LongWord(1) shl (31 - Bit));
  Result := Reversed;
end;

function Ax88179OldLedValue(Mode: Byte): Word;
begin
  case Mode of
    $FE:
      Result := Led0Active or Led1Link1000 or Led2Link100 or LedValid;
    $FD:
      Result := Led0Active or Led1Link1000 or Led2Link100 or Led2Link10 or LedValid;
    $FC:
      Result := Led0Active or Led1Active or Led1Link1000 or Led2Active or Led2Link100 or Led2Link10 or LedValid;
  else
    { FFh and every other. }
    Result := Led0Active or Led1Link10 or Led1Link100 or Led1Link1000 or Led2Active or Led2Link10 or
      Led2Link100 or Led2Link1000 or LedValid;
  end;
end;

{ ax88179_convert_old_led: the old mode from EEPROM 3Ch's high byte. }
function ConvertOldLed(const Access: TAx88179Access; out LedValue: Word): Boolean;
var
  Led: Word;
begin
  Led := 0;
  LedValue := 0;
  Result := ReadWord(Access, AxAccessEeprom, $3C, 1, Led) >= 0;
  if Result then
    LedValue := Ax88179OldLedValue(Byte(Led shr 8));
end;

function Ax88179EepromValid(Eeprom: PByte): Boolean;
var
  Sum: Word;
begin
  Sum := Word(Eeprom[6]) + Eeprom[7] + Eeprom[8] + Eeprom[9];
  Sum := (Sum shr 8) + (Sum and $FF);
  Result := Sum + Eeprom[10] = $FF;
end;

{ Waits for the SROM command's busy bit to clear, polling (Linux spins
  on the register for HZ / 10). }
function WaitSromIdle(const Access: TAx88179Access): Boolean;
var
  Deadline: QWord;
  Value: Byte;
begin
  Deadline := Access.Milliseconds(Access.Context) + PollMilliseconds;
  repeat
    Value := 0;
    ReadByte(Access, AxAccessMac, AxSromCommand, 1, Value);
    if Access.Milliseconds(Access.Context) > Deadline then
      Exit(False);
  until (Value and AxEepromBusy) = 0;
  Result := True;
end;

{ ax88179_check_eeprom. }
function CheckEeprom(const Access: TAx88179Access): Boolean;
var
  Eeprom: array[0..19] of Byte;
  Index: Integer;
begin
  Result := False;
  for Index := 0 to 5 do
  begin
    if WriteByte(Access, AxAccessMac, AxSromAddress, 1, Byte(Index)) < 0 then
      Exit;
    if WriteByte(Access, AxAccessMac, AxSromCommand, 1, AxEepromRead) < 0 then
      Exit;
    if not WaitSromIdle(Access) then
      Exit;
    Eeprom[Index * 2] := 0;
    Eeprom[Index * 2 + 1] := 0;
    Access.Read(Access.Context, AxAccessMac, AxSromDataLow, 2, 2, @Eeprom[Index * 2]);
    if (Index = 0) and (Eeprom[0] = $FF) then
      Exit;
  end;
  Result := Ax88179EepromValid(@Eeprom[0]);
end;

function Ax88179EfuseLed(Efuse: PByte; out LedValue: Word): Boolean;
var
  Sum: Word;
  Index: Integer;
begin
  LedValue := 0;
  Result := False;
  if Efuse[0] = $FF then
    Exit;
  Sum := 0;
  for Index := 0 to 63 do
    Sum := Sum + Efuse[Index];
  while Sum > 255 do
    Sum := (Sum and $FF) + ((Sum shr 8) and $FF);
  if Sum <> $FF then
    Exit;
  LedValue := (Word(Efuse[51]) shl 8) or Efuse[52];
  Result := True;
end;

{ ax88179_check_efuse. }
function CheckEfuse(const Access: TAx88179Access; out LedValue: Word): Boolean;
var
  Efuse: array[0..63] of Byte;
  Index: Integer;
begin
  LedValue := 0;
  for Index := 0 to 63 do
    Efuse[Index] := 0;
  if Access.Read(Access.Context, AxAccessEfuse, 0, 64, 64, @Efuse[0]) < 0 then
    Exit(False);
  Result := Ax88179EfuseLed(@Efuse[0], LedValue);
end;

procedure Ax88179LedRegisters(LedValue, ActiveRead, LinkRead: Word; out Active, Link: Word; out FullDuplex: Byte);
begin
  Active := ActiveRead and GmiiLedActiveMask;
  Link := LinkRead and GmiiLedLinkMask;
  if (LedValue and Led0Active) <> 0 then
    Active := Active or $10;
  if (LedValue and Led1Active) <> 0 then
    Active := Active or $20;
  if (LedValue and Led2Active) <> 0 then
    Active := Active or $40;
  if (LedValue and Led0Link10) <> 0 then
    Link := Link or $0001;
  if (LedValue and Led1Link10) <> 0 then
    Link := Link or $0010;
  if (LedValue and Led2Link10) <> 0 then
    Link := Link or $0100;
  if (LedValue and Led0Link100) <> 0 then
    Link := Link or $0002;
  if (LedValue and Led1Link100) <> 0 then
    Link := Link or $0020;
  if (LedValue and Led2Link100) <> 0 then
    Link := Link or $0200;
  if (LedValue and Led0Link1000) <> 0 then
    Link := Link or $0004;
  if (LedValue and Led1Link1000) <> 0 then
    Link := Link or $0040;
  if (LedValue and Led2Link1000) <> 0 then
    Link := Link or $0400;
  FullDuplex := 0;
  if (LedValue and Led0FullDuplex) <> 0 then
    FullDuplex := FullDuplex or $01
  else if (LedValue and Led0Usb3Mask) = 0 then
    FullDuplex := FullDuplex or $02;
  if (LedValue and Led1FullDuplex) <> 0 then
    FullDuplex := FullDuplex or $04
  else if (LedValue and Led1Usb3Mask) = 0 then
    FullDuplex := FullDuplex or $08;
  if (LedValue and Led2FullDuplex) <> 0 then
    FullDuplex := FullDuplex or $10
  else if (LedValue and Led2Usb3Mask) = 0 then
    FullDuplex := FullDuplex or $20;
end;

{ ax88179_led_setting. }
function LedSetting(const Access: TAx88179Access): Boolean;
var
  Value: Byte;
  LedValue, ActiveRead, LinkRead, Active, Link: Word;
  FullDuplex: Byte;
begin
  Result := False;
  Value := 0;
  LedValue := 0;
  ReadByte(Access, AxAccessMac, AxGeneralStatus, 1, Value);
  if (Value and AxSecondLoad) = 0 then
    { UA1. }
    if WriteByte(Access, AxAccessMac, AxGpioControl, 1, AxGpioControlGpio3 or AxGpioControlGpio2 or
       AxGpioControlGpio1) < 0 then
      Exit;
  if CheckEeprom(Access) then
  begin
    if WriteByte(Access, AxAccessMac, AxSromAddress, 1, $42) < 0 then
      Exit;
    if WriteByte(Access, AxAccessMac, AxSromCommand, 1, AxEepromRead) < 0 then
      Exit;
    if not WaitSromIdle(Access) then
      Exit;
    Value := 0;
    ReadByte(Access, AxAccessMac, AxSromDataHigh, 1, Value);
    LedValue := Word(Value) shl 8;
    Value := 0;
    ReadByte(Access, AxAccessMac, AxSromDataLow, 1, Value);
    LedValue := LedValue or Value;
    if (LedValue = $FFFF) or ((LedValue and LedValid) = 0) then
      ConvertOldLed(Access, LedValue);
  end
  else if CheckEfuse(Access, LedValue) then
  begin
    if (LedValue = $FFFF) or ((LedValue and LedValid) = 0) then
      ConvertOldLed(Access, LedValue);
  end
  else
    ConvertOldLed(Access, LedValue);
  WritePhy(Access, GmiiPhyPageSelect, GmiiPageExtended);
  WritePhy(Access, GmiiPhyPage, $2C);
  ActiveRead := ReadPhy(Access, GmiiLedActive);
  LinkRead := ReadPhy(Access, GmiiLedLink);
  Ax88179LedRegisters(LedValue, ActiveRead, LinkRead, Active, Link, FullDuplex);
  WritePhy(Access, GmiiLedActive, Active);
  WritePhy(Access, GmiiLedLink, Link);
  WritePhy(Access, GmiiPhyPageSelect, GmiiPage0);
  WriteMacByte(Access, AxLedControl, FullDuplex);
  Result := True;
end;

{ ax88179_auto_detach (EEPROM 43h's bit 8). }
procedure AutoDetach(const Access: TAx88179Access);
var
  Value: Word;
  Clock: Byte;
begin
  Value := 0;
  if ReadWord(Access, AxAccessEeprom, $43, 1, Value) < 0 then
    Exit;
  if (Value = $FFFF) or ((Value and $0100) = 0) then
    Exit;
  Clock := ReadMacByte(Access, AxClockSelect);
  WriteMacByte(Access, AxClockSelect, Clock or AxClockSelectUlr);
  Value := ReadMacWord(Access, AxPhyPowerResetControl);
  WriteMacWord(Access, AxPhyPowerResetControl, Value or AxPhyPowerResetAutoDetach);
end;

function AddressIsValid(Address: PByte): Boolean;
var
  Index: Integer;
  Any: Boolean;
begin
  { is_valid_ether_addr: not multicast, not zero. }
  Any := False;
  for Index := 0 to 5 do
    Any := Any or (Address[Index] <> 0);
  Result := Any and ((Address[0] and 1) = 0);
end;

{ ax88179_get_mac_addr (no device tree address here). }
procedure GetMacAddress(const Access: TAx88179Access; var State: TAx88179State);
var
  Chip: array[0..5] of Byte;
  Index: Integer;
begin
  for Index := 0 to 5 do
    Chip[Index] := 0;
  Access.Read(Access.Context, AxAccessMac, AxNodeId, 6, 6, @Chip[0]);
  if AddressIsValid(@Chip[0]) then
    for Index := 0 to 5 do
      State.Address[Index] := Chip[Index];
  Access.Write(Access.Context, AxAccessMac, AxNodeId, 6, 6, @State.Address[0]);
end;

{ mii_ethtool_gset's reads: the speed and duplex. }
procedure MiiSpeed(const Access: TAx88179Access; out Speed: LongWord; out FullDuplex: Boolean);
const
  Advertised10Half = $01;
  Advertised10Full = $02;
  Advertised100Half = $04;
  Advertised100Full = $08;
  Advertised1000Half = $10;
  Advertised1000Full = $20;
var
  Bmcr, Bmsr, Ctrl1000, Stat1000, Advertise, Partner: Word;
  Advertising, PartnerAdvertising, Negotiated: LongWord;

  function FromAdvertise(Value: Word): LongWord;
  begin
    Result := 0;
    if (Value and $0020) <> 0 then
      Result := Result or Advertised10Half;
    if (Value and $0040) <> 0 then
      Result := Result or Advertised10Full;
    if (Value and $0080) <> 0 then
      Result := Result or Advertised100Half;
    if (Value and $0100) <> 0 then
      Result := Result or Advertised100Full;
  end;

begin
  Bmcr := ReadPhy(Access, MiiBmcr);
  Bmsr := ReadPhy(Access, MiiBmsr);
  Ctrl1000 := ReadPhy(Access, MiiCtrl1000);
  Stat1000 := ReadPhy(Access, MiiStat1000);
  Advertise := ReadPhy(Access, MiiAdvertise);
  Advertising := FromAdvertise(Advertise);
  if (Ctrl1000 and $0100) <> 0 then
    Advertising := Advertising or Advertised1000Half;
  if (Ctrl1000 and $0200) <> 0 then
    Advertising := Advertising or Advertised1000Full;
  if (Bmcr and BmcrAutonegotiationEnable) <> 0 then
  begin
    PartnerAdvertising := 0;
    if (Bmsr and BmsrAutonegotiationComplete) <> 0 then
    begin
      Partner := ReadPhy(Access, MiiLpa);
      PartnerAdvertising := FromAdvertise(Partner);
      if (Stat1000 and $0400) <> 0 then
        PartnerAdvertising := PartnerAdvertising or Advertised1000Half;
      if (Stat1000 and $0800) <> 0 then
        PartnerAdvertising := PartnerAdvertising or Advertised1000Full;
    end;
    Negotiated := Advertising and PartnerAdvertising;
    if (Negotiated and (Advertised1000Full or Advertised1000Half)) <> 0 then
    begin
      Speed := 1000;
      FullDuplex := (Negotiated and Advertised1000Full) <> 0;
    end
    else if (Negotiated and (Advertised100Full or Advertised100Half)) <> 0 then
    begin
      Speed := 100;
      FullDuplex := (Negotiated and Advertised100Full) <> 0;
    end
    else
    begin
      Speed := 10;
      FullDuplex := (Negotiated and Advertised10Full) <> 0;
    end;
  end
  else
  begin
    if ((Bmcr and BmcrSpeed1000) <> 0) and ((Bmcr and BmcrSpeed100) = 0) then
      Speed := 1000
    else if (Bmcr and BmcrSpeed100) <> 0 then
      Speed := 100
    else
      Speed := 10;
    FullDuplex := (Bmcr and BmcrFullDuplex) <> 0;
  end;
end;

{ ax88179_chk_eee. }
function CheckEee(const Access: TAx88179Access; var State: TAx88179State): Boolean;
var
  Speed: LongWord;
  FullDuplex: Boolean;
  Capability, Partner, Advertised: LongInt;
  Supported: LongWord;
begin
  Result := False;
  State.EeeActive := False;
  MiiSpeed(Access, Speed, FullDuplex);
  if not FullDuplex then
    Exit;
  Capability := ReadMmd(Access, MdioPcsEeeAble, MdioMmdPcs);
  if (Capability < 0) or ((Capability and (MdioEee100Tx or MdioEee1000T or $0008 or $0010 or $0020 or $0040)) = 0)
  then
    Exit;
  Partner := ReadMmd(Access, MdioAnEeeLinkPartner, MdioMmdAn);
  if Partner < 0 then
    Exit;
  Advertised := ReadMmd(Access, MdioAnEeeAdvertise, MdioMmdAn);
  if Advertised < 0 then
    Exit;
  if Speed = 1000 then
    Supported := MdioEee1000T
  else
    Supported := MdioEee100Tx;
  if (LongWord(Partner) and LongWord(Advertised) and Supported) = 0 then
    Exit;
  State.EeeActive := True;
  Result := True;
end;

{ ax88179_disable_eee. }
procedure DisableEee(const Access: TAx88179Access);
begin
  WritePhy(Access, GmiiPhyPageSelect, GmiiPage3);
  WritePhy(Access, MiiPhyAddress, $3246);
  WritePhy(Access, GmiiPhyPageSelect, GmiiPage0);
end;

procedure Ax88179Reset(const Access: TAx88179Access; var State: TAx88179State);
var
  Bytes: array[0..4] of Byte;
  Monitor: Byte;
  Bmcr: Word;
begin
  WriteMacWord(Access, AxPhyPowerResetControl, 0);
  WriteMacWord(Access, AxPhyPowerResetControl, AxPhyPowerResetIprl);
  Access.Sleep(Access.Context, 500);
  WriteMacByte(Access, AxClockSelect, AxClockSelectAcs or AxClockSelectBcs);
  Access.Sleep(Access.Context, 200);
  AutoDetach(Access);
  GetMacAddress(Access, State);
  AxBulkInSize(0, @Bytes[0]);
  Access.Write(Access.Context, AxAccessMac, AxRxBulkInQueueControl, 5, 5, @Bytes[0]);
  State.RxUrbSize := 1024 * 20;
  WriteMacByte(Access, AxPauseWaterLevelLow, $34);
  WriteMacByte(Access, AxPauseWaterLevelHigh, $52);
  WriteMacByte(Access, AxRxChecksumControl, AxChecksumIp or AxChecksumTcp or AxChecksumUdp or AxChecksumTcpV6 or
    AxChecksumUdpV6);
  WriteMacByte(Access, AxTxChecksumControl, AxChecksumIp or AxChecksumTcp or AxChecksumUdp or AxChecksumTcpV6 or
    AxChecksumUdpV6);
  WriteMacWord(Access, AxRxControl, AxRxControlDropCrcError or AxRxControlIpe or AxRxControlStart or
    AxRxControlAcceptPhysical or AxRxControlAllMulticast or AxRxControlAcceptBroadcast);
  WriteMacByte(Access, AxMonitorMode, AxMonitorModePmeType or AxMonitorModePmePolarity or
    AxMonitorModeRemoteWakeMagic);
  WriteMacWord(Access, AxMediumStatusMode, AxMediumReceiveEnable or AxMediumTxFlowControl or AxMediumRxFlowControl or
    AxMediumFullDuplex or AxMediumGigaMode);
  Monitor := 0;
  State.WakeSupported := ReadByte(Access, AxAccessMac, AxMonitorMode, 1, Monitor) > 0;
  LedSetting(Access);
  State.EeeEnabled := False;
  State.EeeActive := False;
  DisableEee(Access);
  { ax88179_ethtool_get_eee (stops at a failed read), then set_eee
    with nothing advertised. }
  if ReadMmd(Access, MdioPcsEeeAble, MdioMmdPcs) >= 0 then
    if ReadMmd(Access, MdioAnEeeAdvertise, MdioMmdAn) >= 0 then
      ReadMmd(Access, MdioAnEeeLinkPartner, MdioMmdAn);
  WriteMmd(Access, MdioAnEeeAdvertise, MdioMmdAn, 0);
  { mii_nway_restart. }
  Bmcr := ReadPhy(Access, MiiBmcr);
  if (Bmcr and BmcrAutonegotiationEnable) <> 0 then
    WritePhy(Access, MiiBmcr, Bmcr or BmcrAutonegotiationRestart);
  { usbnet_link_change(dev, 0, 0). }
  State.LinkUp := False;
end;

procedure Ax88179LinkReset(const Access: TAx88179Access; var State: TAx88179State);
var
  Bytes: array[0..4] of Byte;
  LinkStatus: Byte;
  Mode, PhyStatus: Word;
  Fifo: LongWord;
  Deadline: QWord;
begin
  State.LinkUp := False;
  Deadline := Access.Milliseconds(Access.Context) + PollMilliseconds;
  Fifo := $40000000;
  while (Fifo and $40000000) <> 0 do
  begin
    WriteMacWord(Access, AxRxControl, 0);
    WriteMacWord(Access, AxRxControl, State.RxControl);
    { The TX FIFO full or empty. }
    Fifo := 0;
    ReadValue(Access, $81, $8C, 0, 4, Fifo);
    if Access.Milliseconds(Access.Context) > Deadline then
      Exit;
  end;
  Mode := AxMediumReceiveEnable or AxMediumTxFlowControl or AxMediumRxFlowControl;
  LinkStatus := ReadMacByte(Access, AxPhysicalLinkStatus);
  PhyStatus := ReadPhy(Access, GmiiPhyStatus);
  if (PhyStatus and GmiiPhyStatusLink) = 0 then
    Exit
  else if (PhyStatus and GmiiPhyStatusSpeedMask) = GmiiPhyStatusGiga then
  begin
    Mode := Mode or AxMediumGigaMode or AxMediumEnable125MHz;
    if State.Mtu > 1500 then
      Mode := Mode or AxMediumJumboEnable;
    if (LinkStatus and AxUsbSuperSpeed) <> 0 then
      AxBulkInSize(0, @Bytes[0])
    else if (LinkStatus and AxUsbHighSpeed) <> 0 then
      AxBulkInSize(1, @Bytes[0])
    else
      AxBulkInSize(3, @Bytes[0]);
    State.SpeedMegabits := 1000;
  end
  else if (PhyStatus and GmiiPhyStatusSpeedMask) = GmiiPhyStatus100 then
  begin
    Mode := Mode or AxMediumPortSpeed;
    if (LinkStatus and (AxUsbSuperSpeed or AxUsbHighSpeed)) <> 0 then
      AxBulkInSize(2, @Bytes[0])
    else
      AxBulkInSize(3, @Bytes[0]);
    State.SpeedMegabits := 100;
  end
  else
  begin
    AxBulkInSize(3, @Bytes[0]);
    State.SpeedMegabits := 10;
  end;
  Access.Write(Access.Context, AxAccessMac, AxRxBulkInQueueControl, 5, 5, @Bytes[0]);
  State.RxUrbSize := 1024 * (LongWord(Bytes[3]) + 2);
  State.FullDuplex := (PhyStatus and GmiiPhyStatusFull) <> 0;
  if State.FullDuplex then
    Mode := Mode or AxMediumFullDuplex;
  WriteMacWord(Access, AxMediumStatusMode, Mode);
  State.EeeEnabled := CheckEee(Access, State);
  State.LinkUp := True;
end;

procedure Ax88179NetReset(const Access: TAx88179Access; var State: TAx88179State);
var
  Value: Word;
begin
  Value := ReadPhy(Access, GmiiPhyStatus);
  if Value <> 0 then
  begin
    Value := ReadMacWord(Access, AxMediumStatusMode);
    if (Value and AxMediumReceiveEnable) = 0 then
      WriteMacWord(Access, AxMediumStatusMode, Value or AxMediumReceiveEnable);
  end
  else
    Ax88179Reset(Access, State);
end;

procedure Ax88179Stop(const Access: TAx88179Access);
var
  Value: Word;
begin
  Value := ReadMacWord(Access, AxMediumStatusMode);
  WriteMacWord(Access, AxMediumStatusMode, Value and not AxMediumReceiveEnable);
end;

procedure Ax88179Unbind(const Access: TAx88179Access);
begin
  WriteMacWord(Access, AxRxControl, AxRxControlStop);
  { A 16-bit zero written as one byte, as Linux. }
  WriteMacByte(Access, AxClockSelect, 0);
  WriteMacWord(Access, AxPhyPowerResetControl, 0);
end;

procedure Ax88179MulticastFilter(Promiscuous, AllMulticast: Boolean; Addresses: PByte; Count: LongWord;
  out RxControl: Word; out UseFilter: Boolean; Filter: PByte);
var
  Index: Integer;
  Bits: LongWord;
begin
  RxControl := AxRxControlStart or AxRxControlAcceptBroadcast or AxRxControlIpe;
  UseFilter := False;
  if Promiscuous then
    RxControl := RxControl or AxRxControlPromiscuous
  else if AllMulticast or (Count > AxMaximumMulticast) then
    RxControl := RxControl or AxRxControlAllMulticast
  else if Count > 0 then
  begin
    for Index := 0 to AxMulticastFilterSize - 1 do
      Filter[Index] := 0;
    for Index := 0 to Integer(Count) - 1 do
    begin
      Bits := EthernetCrc(Addresses + Index * 6) shr 26;
      Filter[Bits shr 3] := Filter[Bits shr 3] or (1 shl (Bits and 7));
    end;
    UseFilter := True;
    RxControl := RxControl or AxRxControlAcceptMulticast;
  end;
end;

procedure Ax88179SetMulticast(const Access: TAx88179Access; var State: TAx88179State; Promiscuous,
  AllMulticast: Boolean; Addresses: PByte; Count: LongWord);
var
  Filter: array[0..AxMulticastFilterSize - 1] of Byte;
  UseFilter: Boolean;
begin
  Ax88179MulticastFilter(Promiscuous, AllMulticast, Addresses, Count, State.RxControl, UseFilter, @Filter[0]);
  if UseFilter then
    Access.Write(Access.Context, AxAccessMac, AxMulticastFilterArray, AxMulticastFilterSize, AxMulticastFilterSize,
      @Filter[0]);
  WriteMacWord(Access, AxRxControl, State.RxControl);
end;

function Ax88179StatusLink(Data: PByte; Length: LongWord; out Link: Boolean): Boolean;
var
  First: LongWord;
begin
  Link := False;
  Result := Length >= 8;
  if not Result then
    Exit;
  First := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
  Link := (First and AxInterruptLink) <> 0;
end;

function TakeAx88179Transfer(Data: PByte; Length: LongWord; Sink: TAxFrameSink; Context: Pointer;
  var Errors: LongWord): Boolean;
var
  Header, PacketHeader: LongWord;
  PacketCount: LongWord;
  HeaderOffset: LongWord;
  Remaining: LongWord;
  Position: LongWord;
  Entry: PByte;
  PacketLength, Padded: LongWord;
begin
  Result := False;
  if Length < 4 then
    Exit;
  Remaining := Length - 4;
  Header := Data[Remaining] or (LongWord(Data[Remaining + 1]) shl 8) or (LongWord(Data[Remaining + 2]) shl 16) or
    (LongWord(Data[Remaining + 3]) shl 24);
  PacketCount := Header and $FFFF;
  HeaderOffset := Header shr 16;
  if PacketCount = 0 then
    Exit;
  if PacketCount * 4 + HeaderOffset > Remaining then
    Exit;
  Entry := Data + HeaderOffset;
  { Packets end where the metadata starts. }
  Remaining := HeaderOffset;
  Position := 0;
  while PacketCount > 0 do
  begin
    PacketHeader := Entry[0] or (LongWord(Entry[1]) shl 8) or (LongWord(Entry[2]) shl 16) or
      (LongWord(Entry[3]) shl 24);
    Inc(Entry, 4);
    Dec(PacketCount);
    PacketLength := (PacketHeader shr 16) and $1FFF;
    Padded := (PacketLength + 7) and $FFF8;
    if PacketLength = 0 then
      Continue;
    if Padded > Remaining then
      Exit;
    if ((PacketHeader and (AxRxHeaderCrcError or AxRxHeaderDropError)) <> 0) or
       (PacketLength < 2 + EthernetHeaderBytes) then
    begin
      Inc(Errors);
      Position := Position + Padded;
      Remaining := Remaining - Padded;
      Continue;
    end;
    { Past the 2-byte IP alignment header. }
    Sink(Context, Data + Position + 2, PacketLength - 2);
    if Padded = Remaining then
      Exit(True);
    Position := Position + Padded;
    Remaining := Remaining - Padded;
  end;
end;

function BuildAx88179Frame(Frame: PByte; Length, MaximumPacket: LongWord; Buffer: PByte): LongWord;
var
  Second: LongWord;
  Index: Integer;
begin
  Second := 0;
  if (MaximumPacket <> 0) and ((Length + AxTxHeaderBytes) mod MaximumPacket = 0) then
    Second := Second or AxTxHeaderPadding;
  Buffer[0] := Byte(Length);
  Buffer[1] := Byte(Length shr 8);
  Buffer[2] := Byte(Length shr 16);
  Buffer[3] := Byte(Length shr 24);
  Buffer[4] := Byte(Second);
  Buffer[5] := Byte(Second shr 8);
  Buffer[6] := Byte(Second shr 16);
  Buffer[7] := Byte(Second shr 24);
  for Index := 0 to Integer(Length) - 1 do
    Buffer[AxTxHeaderBytes + Index] := Frame[Index];
  Result := Length + AxTxHeaderBytes;
end;

end.
