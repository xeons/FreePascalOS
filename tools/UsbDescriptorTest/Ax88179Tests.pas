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
  The AX88179 sequences (Drivers.Ax88179Rules) replayed against a
  model of the chip: every vendor request is recorded and compared with
  the requests Linux 7.3.7's ax88179_178a.c makes, in order, for a chip
  without EEPROM or eFuse LED settings (ax88179_reset with
  ax88179_led_setting's fallback, ax88179_link_reset at SuperSpeed and
  high speed, gigabit and 100 Mb/s, ax88179_unbind); the framing on
  transfers laid out as the comment in ax88179_rx_fixup describes; the
  multicast hash.
}
unit Ax88179Tests;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestAx88179;

implementation

uses
  SysUtils,
  Drivers.Ax88179Rules,
  UsbTestChecks;

type
  TModel = record
    Mac: array[0..255] of Byte;
    Phy: array[0..31] of Word;
    Fifo: LongWord;
    Clock: QWord;
    Trace: string;
  end;

const
  Ax88179TestAddress: array[0..5] of Byte = ($01, $00, $5E, $00, $00, $01);

var
  Model: TModel;
  Received: array[0..7] of LongWord;
  ReceivedFirst: array[0..7] of Byte;
  ReceivedCount: Integer;

function Hex(Value: LongWord; Digits: Integer): string;
begin
  Result := IntToHex(Value, Digits);
end;

function Bytes(Data: PByte; Size: Word): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Integer(Size) - 1 do
    Result := Result + Hex(Data[Index], 2);
end;

function ModelRead(Context: Pointer; Command: Byte; Value, Index, Size: Word; Data: PByte): LongInt;
var
  Position: Integer;
begin
  Model.Trace := Model.Trace + 'R' + Hex(Command, 2) + ' ' + Hex(Value, 4) + ' ' + Hex(Index, 4) + ' ' +
    IntToStr(Size) + ';';
  Inc(Model.Clock);
  for Position := 0 to Integer(Size) - 1 do
    Data[Position] := $FF;
  case Command of
    AxAccessMac:
      for Position := 0 to Integer(Size) - 1 do
        Data[Position] := Model.Mac[(Value + Position) and $FF];
    AxAccessPhy:
      begin
        Data[0] := Byte(Model.Phy[Index and 31]);
        Data[1] := Byte(Model.Phy[Index and 31] shr 8);
      end;
    $81:
      for Position := 0 to 3 do
        Data[Position] := Byte(Model.Fifo shr (Position * 8));
  end;
  Result := Size;
end;

function ModelWrite(Context: Pointer; Command: Byte; Value, Index, Size: Word; Data: PByte): LongInt;
var
  Position: Integer;
begin
  Model.Trace := Model.Trace + 'W' + Hex(Command, 2) + ' ' + Hex(Value, 4) + ' ' + Hex(Index, 4) + ' ' +
    Bytes(Data, Size) + ';';
  Inc(Model.Clock);
  if Command = AxAccessMac then
    for Position := 0 to Integer(Size) - 1 do
      Model.Mac[(Value + Position) and $FF] := Data[Position];
  if Command = AxAccessPhy then
    Model.Phy[Index and 31] := Data[0] or (Word(Data[1]) shl 8);
  Result := Size;
end;

procedure ModelSleep(Context: Pointer; Milliseconds: LongWord);
begin
  Model.Trace := Model.Trace + 'S' + IntToStr(Milliseconds) + ';';
  Model.Clock := Model.Clock + Milliseconds;
end;

function ModelNow(Context: Pointer): QWord;
begin
  Result := Model.Clock;
end;

procedure StartModel(var Access: TAx88179Access);
var
  Index: Integer;
begin
  for Index := 0 to 255 do
    Model.Mac[Index] := 0;
  for Index := 0 to 31 do
    Model.Phy[Index] := 0;
  { The ASIX address in AX_NODE_ID; SROM data blank (FFh). }
  Model.Mac[$10] := $00;
  Model.Mac[$11] := $0E;
  Model.Mac[$12] := $C6;
  Model.Mac[$13] := $01;
  Model.Mac[$14] := $02;
  Model.Mac[$15] := $03;
  Model.Mac[AxSromDataLow] := $FF;
  Model.Mac[AxSromDataHigh] := $FF;
  Model.Phy[MiiBmcr] := $1140;
  Model.Fifo := 0;
  Model.Clock := 0;
  Model.Trace := '';
  Access.Context := nil;
  Access.Read := @ModelRead;
  Access.Write := @ModelWrite;
  Access.Sleep := @ModelSleep;
  Access.Milliseconds := @ModelNow;
end;

{ An MMD register read through the PHY (ax88179_phy_mmd_indirect). }
function Mmd(Device, Address: Word): string;
begin
  Result := 'W02 0003 000D ' + Hex(Device, 2) + '00;W02 0003 000E ' + Hex(Address, 2) + '00;W02 0003 000D ' +
    Hex(Device, 2) + '40;';
end;

const
  { ax88179_reset for the model, request after request. }
  ResetTrace =
    'W01 0026 0002 0000;W01 0026 0002 2000;S500;W01 0033 0001 03;S200;' +
    { ax88179_auto_detach: EEPROM 43h blank. }
    'R04 0043 0001 2;' +
    { ax88179_get_mac_addr. }
    'R01 0010 0006 6;W01 0010 0006 000EC6010203;' +
    'W01 002E 0005 074F0012FF;W01 0055 0001 34;W01 0054 0001 52;W01 0034 0001 67;W01 0035 0001 67;' +
    'W01 000B 0002 AA03;W01 0024 0001 64;W01 0022 0002 3301;R01 0024 0001 1;' +
    { ax88179_led_setting: UA1 (the GPIOs), no EEPROM (its first word
      FFh), no eFuse, the old mode from EEPROM 3Ch (FFh). }
    'R01 0003 0001 1;W01 0025 0001 E0;W01 0007 0001 00;W01 000A 0001 04;R01 000A 0001 1;R01 0008 0002 2;' +
    'R05 0000 0040 64;R04 003C 0001 2;' +
    'W02 0003 001F 0700;W02 0003 001E 2C00;R02 0003 001A 2;R02 0003 001C 2;W02 0003 001A 5000;' +
    'W02 0003 001C 7007;W02 0003 001F 0000;W01 0073 0001 00;' +
    { ax88179_disable_eee. }
    'W02 0003 001F 0300;W02 0003 0019 4632;W02 0003 001F 0000;';
  ResetTraceEnd =
    { mii_nway_restart. }
    'R02 0003 0000 2;W02 0003 0000 4013;';

procedure TestReset;
var
  Access: TAx88179Access;
  State: TAx88179State;
  Expected: string;
  Index: Integer;
begin
  StartModel(Access);
  FillChar(State, SizeOf(State), 0);
  for Index := 0 to 5 do
    State.Address[Index] := $42;
  Ax88179Reset(Access, State);
  Expected := ResetTrace +
    { ax88179_ethtool_get_eee, ax88179_ethtool_set_eee (nothing
      advertised). }
    Mmd(3, 20) + 'R02 0003 000E 2;' + Mmd(7, 60) + 'R02 0003 000E 2;' + Mmd(7, 61) + 'R02 0003 000E 2;' +
    Mmd(7, 60) + 'W02 0003 000E 0000;' + ResetTraceEnd;
  Check(Model.Trace = Expected, 'ax88179_reset: Linux''s requests in order');
  if Model.Trace <> Expected then
  begin
    WriteLn('  got:      ', Model.Trace);
    WriteLn('  expected: ', Expected);
  end;
  CheckNumber(State.Address[0], $00, 'the chip''s address kept');
  CheckNumber(State.Address[5], $03, 'all of it');
  CheckNumber(State.RxUrbSize, 20480, 'rx_urb_size 20 KiB');
  Check(State.WakeSupported, 'WoL supported (AX_MONITOR_MOD read)');
  Check(not State.LinkUp, 'the carrier off');
  { A chip without an address keeps usbnet's. }
  StartModel(Access);
  Model.Mac[$10] := 0;
  Model.Mac[$11] := 0;
  Model.Mac[$12] := 0;
  Model.Mac[$13] := 0;
  Model.Mac[$14] := 0;
  Model.Mac[$15] := 0;
  Ax88179Reset(Access, State);
  Check(Pos('W01 0010 0006 000EC6010203;', Model.Trace) > 0, 'no chip address: the one usbnet had written');
end;

procedure TestLinkReset;
var
  Access: TAx88179Access;
  State: TAx88179State;
begin
  StartModel(Access);
  FillChar(State, SizeOf(State), 0);
  State.RxControl := $0388;
  State.Mtu := 1500;
  Model.Mac[AxPhysicalLinkStatus] := AxUsbSuperSpeed;
  Model.Phy[GmiiPhyStatus] := GmiiPhyStatusGiga or GmiiPhyStatusFull or GmiiPhyStatusLink;
  Ax88179LinkReset(Access, State);
  Check(Model.Trace = 'W01 000B 0002 0000;W01 000B 0002 8803;R81 008C 0000 4;R01 0002 0001 1;R02 0003 0011 2;' +
    'W01 002E 0005 074F0012FF;W01 0022 0002 3B01;' +
    'R02 0003 0000 2;R02 0003 0001 2;R02 0003 0009 2;R02 0003 000A 2;R02 0003 0004 2;',
    'ax88179_link_reset at SuperSpeed, gigabit: Linux''s requests');
  Check(State.LinkUp, 'the carrier on');
  CheckNumber(State.SpeedMegabits, 1000, '1000 Mb/s');
  Check(State.FullDuplex, 'full duplex');
  CheckNumber(State.RxUrbSize, 20480, 'rx_urb_size 1024 * (12h + 2)');
  StartModel(Access);
  Model.Mac[AxPhysicalLinkStatus] := AxUsbHighSpeed;
  Model.Phy[GmiiPhyStatus] := GmiiPhyStatusGiga or GmiiPhyStatusLink;
  Ax88179LinkReset(Access, State);
  Check(Pos('W01 002E 0005 07200316FF;W01 0022 0002 3901;', Model.Trace) > 0,
    'high speed, gigabit half duplex: AX88179_BULKIN_SIZE[1]');
  CheckNumber(State.RxUrbSize, 24576, 'rx_urb_size 1024 * (16h + 2)');
  StartModel(Access);
  Model.Mac[AxPhysicalLinkStatus] := AxUsbHighSpeed;
  Model.Phy[GmiiPhyStatus] := GmiiPhyStatus100 or GmiiPhyStatusFull or GmiiPhyStatusLink;
  Ax88179LinkReset(Access, State);
  Check(Pos('W01 002E 0005 07AE0718FF;W01 0022 0002 3203;', Model.Trace) > 0,
    '100 Mb/s: AX88179_BULKIN_SIZE[2], AX_MEDIUM_PS');
  CheckNumber(State.SpeedMegabits, 100, '100 Mb/s');
  StartModel(Access);
  Model.Phy[GmiiPhyStatus] := GmiiPhyStatusGiga;
  Ax88179LinkReset(Access, State);
  Check(not State.LinkUp, 'no link in GMII_PHY_PHYSR: the carrier stays off');
  Check(Pos('W01 0022', Model.Trace) = 0, 'and the medium is not written');
  StartModel(Access);
  Model.Fifo := $40000000;
  Ax88179LinkReset(Access, State);
  Check(not State.LinkUp, 'the TX FIFO never ready: given up after HZ / 10');
  StartModel(Access);
  Ax88179Unbind(Access);
  Check(Model.Trace = 'W01 000B 0002 0000;W01 0033 0001 00;W01 0026 0002 0000;', 'ax88179_unbind');
  StartModel(Access);
  Model.Mac[AxMediumStatusMode] := $33;
  Model.Mac[AxMediumStatusMode + 1] := $01;
  Ax88179Stop(Access);
  Check(Model.Trace = 'R01 0022 0002 2;W01 0022 0002 3300;', 'ax88179_stop: receiving off');
end;

procedure Collect(Context: Pointer; Frame: PByte; Length: LongWord);
begin
  if ReceivedCount <= High(Received) then
  begin
    Received[ReceivedCount] := Length;
    ReceivedFirst[ReceivedCount] := Frame[0];
  end;
  Inc(ReceivedCount);
end;

procedure PutLe32(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

procedure TestFraming;
var
  Transfer: array[0..511] of Byte;
  Frame: array[0..63] of Byte;
  Buffer: array[0..127] of Byte;
  Errors: LongWord;
  Length: LongWord;
  Link: Boolean;
  Filter: array[0..7] of Byte;
  Addresses: array[0..11] of Byte;
  RxControl: Word;
  UseFilter: Boolean;
begin
  { Two packets of 62 and 102 bytes (2 alignment bytes each), padded to
    64 and 104, then four metadata entries (each packet's and a dummy),
    4 bytes of padding and the header: 4 entries at 168. }
  FillChar(Transfer, SizeOf(Transfer), 0);
  Transfer[2] := $11;
  Transfer[64 + 2] := $22;
  PutLe32(@Transfer[168], LongWord(62) shl 16);
  PutLe32(@Transfer[172], AxRxHeaderDropError);
  PutLe32(@Transfer[176], LongWord(102) shl 16);
  PutLe32(@Transfer[180], AxRxHeaderDropError);
  PutLe32(@Transfer[188], 4 or (LongWord(168) shl 16));
  ReceivedCount := 0;
  Errors := 0;
  Check(TakeAx88179Transfer(@Transfer[0], 192, @Collect, nil, Errors),
    'rx_fixup: the last packet ends at the metadata: 1');
  CheckNumber(ReceivedCount, 2, 'both packets delivered, the dummies skipped');
  CheckNumber(Received[0], 60, 'the first without its alignment bytes');
  CheckNumber(ReceivedFirst[0], $11, 'its data');
  CheckNumber(Received[1], 100, 'the second');
  CheckNumber(ReceivedFirst[1], $22, 'its data');
  { 8 bytes between the last packet and the metadata: delivered, but 0
    for Linux (an rx error for usbnet). }
  FillChar(Transfer[168], 24, 0);
  PutLe32(@Transfer[176], LongWord(62) shl 16);
  PutLe32(@Transfer[180], LongWord(102) shl 16);
  PutLe32(@Transfer[188], 2 or (LongWord(176) shl 16));
  ReceivedCount := 0;
  Check(not TakeAx88179Transfer(@Transfer[0], 192, @Collect, nil, Errors), 'a gap before the metadata: 0');
  CheckNumber(ReceivedCount, 2, 'two packets all the same');
  PutLe32(@Transfer[168], LongWord(62) shl 16);
  PutLe32(@Transfer[172], LongWord(102) shl 16);
  PutLe32(@Transfer[188], 2 or (LongWord(168) shl 16));
  { A CRC error dropped and counted; a runt too. }
  PutLe32(@Transfer[168], (LongWord(62) shl 16) or AxRxHeaderCrcError);
  PutLe32(@Transfer[172], LongWord(10) shl 16);
  ReceivedCount := 0;
  Errors := 0;
  TakeAx88179Transfer(@Transfer[0], 192, @Collect, nil, Errors);
  CheckNumber(ReceivedCount, 0, 'a CRC error and a runt: nothing');
  CheckNumber(Errors, 2, 'two errors');
  PutLe32(@Transfer[188], 40 or (LongWord(168) shl 16));
  Check(not TakeAx88179Transfer(@Transfer[0], 192, @Collect, nil, Errors), 'metadata past the transfer');
  Check(not TakeAx88179Transfer(@Transfer[0], 3, @Collect, nil, Errors), 'shorter than the header');
  { Transmit. }
  FillChar(Frame, SizeOf(Frame), $5A);
  Length := BuildAx88179Frame(@Frame[0], 60, 512, @Buffer[0]);
  CheckNumber(Length, 68, 'tx_fixup: 8 header bytes');
  CheckNumber(Buffer[0], 60, 'tx_hdr1 the length');
  CheckNumber(Buffer[4] or Buffer[7], 0, 'tx_hdr2 0');
  CheckNumber(Buffer[8], $5A, 'the frame behind');
  BuildAx88179Frame(@Frame[0], 56, 64, @Buffer[0]);
  CheckNumber(Buffer[5], $80, 'a packet multiple: padding enabled (80008000h)');
  CheckNumber(Buffer[7], $80, 'both halves');
  { Status. }
  FillChar(Transfer, 8, 0);
  Transfer[2] := 1;
  Check(Ax88179StatusLink(@Transfer[0], 8, Link) and Link, 'the interrupt''s link bit');
  Check(not Ax88179StatusLink(@Transfer[0], 7, Link), 'a short report ignored');
  { Multicast. }
  CheckNumber(EthernetCrc(@Ax88179TestAddress[0]) shr 26, 31, 'ether_crc(01:00:5E:00:00:01) >> 26');
  Move(Ax88179TestAddress[0], Addresses[0], 6);
  Addresses[6] := $33;
  Addresses[7] := $33;
  Addresses[8] := 0;
  Addresses[9] := 0;
  Addresses[10] := 0;
  Addresses[11] := 1;
  Ax88179MulticastFilter(False, False, @Addresses[0], 2, RxControl, UseFilter, @Filter[0]);
  Check(UseFilter, 'two addresses: the hash filter');
  CheckNumber(RxControl, $0298, 'AX_RX_CTL_START | AB | IPE | AM');
  CheckNumber(Filter[3], $80, 'bit 31');
  CheckNumber(Filter[7], $40, 'bit 62 (33:33:00:00:00:01)');
  Ax88179MulticastFilter(True, False, nil, 0, RxControl, UseFilter, @Filter[0]);
  CheckNumber(RxControl, $0289, 'promiscuous');
  Ax88179MulticastFilter(False, False, nil, 65, RxControl, UseFilter, @Filter[0]);
  CheckNumber(RxControl, $028A, 'more than 64: all multicast');
  Check(not UseFilter, 'no filter then');
  CheckNumber(Ax88179OldLedValue($FE), $9101, 'the old LED mode FEh');
  CheckNumber(Ax88179OldLedValue($12), $BDC1, 'any other: the FFh value');
end;

procedure TestAx88179;
begin
  TestReset;
  TestLinkReset;
  TestFraming;
end;

end.
