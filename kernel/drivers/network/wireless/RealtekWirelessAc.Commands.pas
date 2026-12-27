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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Talking to the RTL8821C's firmware as rtw88's fw.c does:

    - H2C commands through the four mailboxes (rtw_fw_send_h2c_command:
      HMETFR's bit of the box polled 100 us apart up to 3 ms, the
      extension word, then the command word; the box after it next);
    - the register form (rtw_fw_send_h2c_command_register: the default
      port);
    - H2C packets through the H2C queue (rtw_fw_send_h2c_packet: the
      offload header, category 1, command 0xFF, the sub id, the length
      and the sequence number);
    - the commands the driver sends (media status, RA info, RSSI,
      general and PHYDM info, IQK, the calibration notice, BT recovery,
      BT info query, the coexistence TDMA type, BT/WiFi control, WL
      channel info, the BT TX power, the scan notice);
    - rtw_fw_write_data_rsvd_page: data into the reserved page (BCN head
      at the page, software beacon on, the beacon function off, the
      beacon queue download off, BCN_VALID waited for, all restored).

  Callers hold the adapter's mutex (rtwdev->mutex in Linux) or are the
  bring-up thread before the adapter is registered.
}
unit RealtekWirelessAc.Commands;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

const
  H2cPacketSize = 32;
  H2cPacketHeaderSize = 8;

procedure SendCommand(Device: PAcDevice; constref Command: array of Byte);
procedure SendCommandRegister(Device: PAcDevice; Word0, Word1: LongWord);
procedure SendPacket(Device: PAcDevice; var Packet: array of Byte);
{ rtw_h2c_pkt_set_header and SET_PKT_H2C_TOTAL_LEN. }
procedure SetPacketHeader(var Packet: array of Byte; SubId: Byte; TotalLength: Word);
{ le32p_replace_bits on 32-bit word Index of a command. }
procedure SetField(var Data: array of Byte; Index: Integer; Mask, Value: LongWord);

procedure SendGeneralInfo(Device: PAcDevice);
procedure SendPhydmInfo(Device: PAcDevice);
procedure SendIqk(Device: PAcDevice; Clear, Segment: Boolean);
procedure InformCalibrationStatus(Device: PAcDevice; Start: Boolean);
procedure SetRecoverBluetoothDevice(Device: PAcDevice);
procedure QueryBluetoothInfo(Device: PAcDevice);
procedure SendMediaStatus(Device: PAcDevice; MacId: Byte; Connect: Boolean);
procedure SendRateAdaptiveInfo(Device: PAcDevice; MacId, RateId, InitialLevel, Bandwidth: Byte; ShortGi, Ldpc, Vht,
  Reset: Boolean; RateMask: LongWord);
procedure SendRssiInfo(Device: PAcDevice; MacId, Rssi: Byte; Stbc: Boolean);
procedure SendDefaultPort(Device: PAcDevice; Port, MacId: Byte);
procedure SendCoexTdmaType(Device: PAcDevice; Byte1, Byte2, Byte3, Byte4, Byte5: Byte);
procedure SendBluetoothWifiControl(Device: PAcDevice; OpCode: Byte; constref Data: array of Byte);
procedure SendWlanChannelInfo(Device: PAcDevice; Link, Channel, Bandwidth: Byte);
procedure SendForceBluetoothPower(Device: PAcDevice; DecreaseLevel: Byte);
procedure SendScanNotify(Device: PAcDevice; Start: Boolean);
{ rtw_fw_write_data_rsvd_page. }
function WriteReservedPageData(Device: PAcDevice; PageAddress: Word; Data: PByte; Size: Integer): Boolean;

implementation

uses
  IntelWireless.Bytes,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Pci;

procedure SetField(var Data: array of Byte; Index: Integer; Mask, Value: LongWord);
var
  Word_: LongWord;
begin
  Word_ := Data[Index * 4] or (LongWord(Data[Index * 4 + 1]) shl 8) or (LongWord(Data[Index * 4 + 2]) shl 16) or
    (LongWord(Data[Index * 4 + 3]) shl 24);
  Word_ := (Word_ and not Mask) or ((Value shl LowestBit(Mask)) and Mask);
  Data[Index * 4] := Byte(Word_);
  Data[Index * 4 + 1] := Byte(Word_ shr 8);
  Data[Index * 4 + 2] := Byte(Word_ shr 16);
  Data[Index * 4 + 3] := Byte(Word_ shr 24);
end;

function WordOf(constref Data: array of Byte; Index: Integer): LongWord;
begin
  Result := Data[Index * 4] or (LongWord(Data[Index * 4 + 1]) shl 8) or (LongWord(Data[Index * 4 + 2]) shl 16) or
    (LongWord(Data[Index * 4 + 3]) shl 24);
end;

function BoxRegister(Box: Byte; Extension: Boolean): LongWord;
begin
  case Box of
    0: if Extension then Result := RegHmebox0Ex else Result := RegHmebox0;
    1: if Extension then Result := RegHmebox1Ex else Result := RegHmebox1;
    2: if Extension then Result := RegHmebox2Ex else Result := RegHmebox2;
  else
    if Extension then Result := RegHmebox3Ex else Result := RegHmebox3;
  end;
end;

{ read_poll_timeout_atomic(rtw_read8, box_state, !((box_state >> box) &
  1), 100, 3000). }
function WaitBox(Device: PAcDevice; Box: Byte): Boolean;
var
  Waited: Integer;
begin
  Waited := 0;
  repeat
    if ((Read8(Device, RegHmetfr) shr Box) and 1) = 0 then
      Exit(True);
    WaitMicroseconds(100);
    Inc(Waited, 100);
  until Waited > 3000;
  Result := ((Read8(Device, RegHmetfr) shr Box) and 1) = 0;
end;

procedure SendBox(Device: PAcDevice; Word0, Word1: LongWord);
var
  Box: Byte;
begin
  { Nothing to take it while the MAC is off (IPS). }
  if not Device^.PoweredOn then
    Exit;
  Box := Device^.H2cLastBox;
  if not WaitBox(Device, Box) then
  begin
    SayValue(Device, 'failed to send h2c command', Word0);
    Exit;
  end;
  Write32(Device, BoxRegister(Box, True), Word1);
  Write32(Device, BoxRegister(Box, False), Word0);
  Inc(Device^.H2cLastBox);
  if Device^.H2cLastBox >= 4 then
    Device^.H2cLastBox := 0;
end;

procedure SendCommand(Device: PAcDevice; constref Command: array of Byte);
begin
  SendBox(Device, WordOf(Command, 0), WordOf(Command, 1));
end;

procedure SendCommandRegister(Device: PAcDevice; Word0, Word1: LongWord);
begin
  SendBox(Device, Word0, Word1);
end;

procedure SetPacketHeader(var Packet: array of Byte; SubId: Byte; TotalLength: Word);
begin
  SetField(Packet, 0, $7F, H2cPktCategory);
  SetField(Packet, 0, $FF00, H2cPktCmdId);
  SetField(Packet, 0, $FFFF0000, SubId);
  SetField(Packet, 1, $FFFF, TotalLength);
end;

procedure SendPacket(Device: PAcDevice; var Packet: array of Byte);
begin
  SetField(Packet, 1, $FFFF0000, Device^.H2cSequence);
  if not WriteH2cPacket(Device, @Packet[0], H2cPacketSize) then
    SayLine(Device, 'failed to send h2c packet');
  Inc(Device^.H2cSequence);
end;

procedure NewCommand(out Command: array of Byte; Id: Byte);
begin
  FillChar(Command[0], Length(Command), 0);
  SetField(Command, 0, $FF, Id);
end;

procedure SendGeneralInfo(Device: PAcDevice);
var
  Packet: array[0..H2cPacketSize - 1] of Byte;
begin
  FillChar(Packet, SizeOf(Packet), 0);
  SetPacketHeader(Packet, H2cPktGeneralInfo, H2cPacketHeaderSize + 4);
  SetField(Packet, 2, $FF0000, Device^.ReservedFirmwareBufferAddress - Device^.ReservedBoundary);
  SendPacket(Device, Packet);
end;

procedure SendPhydmInfo(Device: PAcDevice);
var
  Packet: array[0..H2cPacketSize - 1] of Byte;
  FirmwareRfType: Byte;
begin
  FillChar(Packet, SizeOf(Packet), 0);
  FirmwareRfType := 0;
  if Device^.RfType = Rf1t1r then
    FirmwareRfType := FwRf1t1r
  else if Device^.RfType = Rf2t2r then
    FirmwareRfType := FwRf2t2r;
  SetPacketHeader(Packet, H2cPktPhydmInfo, H2cPacketHeaderSize + 8);
  SetField(Packet, 2, $FF, Device^.Efuse.RfeOption);
  SetField(Packet, 2, $FF00, FirmwareRfType);
  SetField(Packet, 2, $FF0000, Device^.CutVersion);
  { antenna_tx / antenna_rx: BB_PATH_A for one path. }
  SetField(Packet, 2, $0F000000, BbPathA);
  SetField(Packet, 2, $F0000000, BbPathA);
  SendPacket(Device, Packet);
end;

procedure SendIqk(Device: PAcDevice; Clear, Segment: Boolean);
var
  Packet: array[0..H2cPacketSize - 1] of Byte;
begin
  FillChar(Packet, SizeOf(Packet), 0);
  SetPacketHeader(Packet, H2cPktIqk, H2cPacketHeaderSize + 1);
  SetField(Packet, 2, 1, Ord(Clear));
  SetField(Packet, 2, 2, Ord(Segment));
  SendPacket(Device, Packet);
end;

procedure InformCalibrationStatus(Device: PAcDevice; Start: Boolean);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdWifiCalibration);
  SetField(Command, 0, $100, Ord(Start));
  SendCommand(Device, Command);
end;

procedure SetRecoverBluetoothDevice(Device: PAcDevice);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdRecoverBtDev);
  SetField(Command, 0, $100, 1);
  SendCommand(Device, Command);
end;

procedure QueryBluetoothInfo(Device: PAcDevice);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdQueryBtInfo);
  SetField(Command, 0, $100, 1);
  SendCommand(Device, Command);
end;

procedure SendMediaStatus(Device: PAcDevice; MacId: Byte; Connect: Boolean);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdMediaStatusRpt);
  SetField(Command, 0, $100, Ord(Connect));
  SetField(Command, 0, $FF0000, MacId);
  SendCommand(Device, Command);
end;

procedure SendRateAdaptiveInfo(Device: PAcDevice; MacId, RateId, InitialLevel, Bandwidth: Byte; ShortGi, Ldpc, Vht,
  Reset: Boolean; RateMask: LongWord);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdRaInfo);
  SetField(Command, 0, $FF00, MacId);
  SetField(Command, 0, $1F0000, RateId);
  SetField(Command, 0, $600000, InitialLevel);
  SetField(Command, 0, $800000, Ord(ShortGi));
  SetField(Command, 0, $3000000, Bandwidth);
  SetField(Command, 0, $4000000, Ord(Ldpc));
  SetField(Command, 0, $8000000, Ord(not Reset));
  SetField(Command, 0, $30000000, Ord(Vht));
  SetField(Command, 0, $40000000, 1);
  SetField(Command, 1, $FF, RateMask and $FF);
  SetField(Command, 1, $FF00, (RateMask shr 8) and $FF);
  SetField(Command, 1, $FF0000, (RateMask shr 16) and $FF);
  SetField(Command, 1, $FF000000, (RateMask shr 24) and $FF);
  SendCommand(Device, Command);
end;

procedure SendRssiInfo(Device: PAcDevice; MacId, Rssi: Byte; Stbc: Boolean);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdRssiMonitor);
  SetField(Command, 0, $FF00, MacId);
  SetField(Command, 0, $FF000000, Rssi);
  SetField(Command, 1, $2, Ord(Stbc));
  SendCommand(Device, Command);
end;

procedure SendDefaultPort(Device: PAcDevice; Port, MacId: Byte);
begin
  SendCommandRegister(Device, (H2cCmdDefaultPort and $FF) or (LongWord(Port) shl 8) or (LongWord(MacId) shl 16), 0);
end;

procedure SendCoexTdmaType(Device: PAcDevice; Byte1, Byte2, Byte3, Byte4, Byte5: Byte);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdCoexTdmaType);
  SetField(Command, 0, $FF00, Byte1);
  SetField(Command, 0, $FF0000, Byte2);
  SetField(Command, 0, $FF000000, Byte3);
  SetField(Command, 1, $FF, Byte4);
  SetField(Command, 1, $FF00, Byte5);
  SendCommand(Device, Command);
end;

procedure SendBluetoothWifiControl(Device: PAcDevice; OpCode: Byte; constref Data: array of Byte);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdBtWifiControl);
  SetField(Command, 0, $FF00, OpCode);
  SetField(Command, 0, $FF0000, Data[0]);
  SetField(Command, 0, $FF000000, Data[1]);
  SetField(Command, 1, $FF, Data[2]);
  SetField(Command, 1, $FF00, Data[3]);
  SetField(Command, 1, $FF0000, Data[4]);
  SendCommand(Device, Command);
end;

procedure SendWlanChannelInfo(Device: PAcDevice; Link, Channel, Bandwidth: Byte);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdWlChInfo);
  SetField(Command, 0, $FF00, Link);
  SetField(Command, 0, $FF0000, Channel);
  SetField(Command, 0, $FF000000, Bandwidth);
  SendCommand(Device, Command);
end;

procedure SendForceBluetoothPower(Device: PAcDevice; DecreaseLevel: Byte);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdForceBtTxPower);
  SetField(Command, 0, $FF00, Byte(0 - DecreaseLevel));
  SendCommand(Device, Command);
end;

procedure SendScanNotify(Device: PAcDevice; Start: Boolean);
var
  Command: array[0..7] of Byte;
begin
  NewCommand(Command, H2cCmdScan);
  SetField(Command, 0, $100, Ord(Start));
  SendCommand(Device, Command);
end;

function WriteReservedPageData(Device: PAcDevice; PageAddress: Word; Data: PByte; Size: Integer): Boolean;
var
  SavedBeacon, SavedCommand, SavedQueue: Byte;
begin
  if Size <= 0 then
    Exit(False);
  SavedBeacon := Read8(Device, RegBcnCtrl);
  Write16(Device, RegFifopageCtrl2, (PageAddress and BitMaskBcnHead1V1) or BitBcnValidV1);
  SavedCommand := Read8(Device, RegCr + 1);
  Write8(Device, RegCr + 1, SavedCommand or (BitEnswbcn shr 8));
  Write8(Device, RegBcnCtrl, (SavedBeacon and not BitEnBcnFunction) or BitDisTsfUdt);
  SavedQueue := Read8(Device, RegFwhwTxqCtrl + 2);
  Write8(Device, RegFwhwTxqCtrl + 2, SavedQueue and not (BitEnBcnqDl shr 16));
  Result := WriteReservedPage(Device, Data, Size);
  if not Result then
    SayLine(Device, 'failed to write data to rsvd page')
  else if not CheckHardwareReady(Device, RegFifopageCtrl2, BitBcnValidV1, 1) then
  begin
    SayLine(Device, 'error beacon valid');
    Result := False;
  end;
  Write16(Device, RegFifopageCtrl2, Device^.ReservedBoundary or BitBcnValidV1);
  Write8(Device, RegBcnCtrl, SavedBeacon);
  Write8(Device, RegFwhwTxqCtrl + 2, SavedQueue);
  Write8(Device, RegCr + 1, SavedCommand);
end;

end.
