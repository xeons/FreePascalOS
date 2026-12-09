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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The connac2 MCU message format of mt76 (mt76_connac_mcu.h,
  mt76_connac_mcu.c mt76_connac2_mcu_fill_message, mt7921/mcu.c
  mt7921_mcu_parse_response and mt7921_mcu_rx_event):

    - a command word as mt76 writes it: the command id (bits 7-0), the
      extended id (15-8), query (16), unified (17), CE "offload" (18),
      for the WA processor (19);
    - commands go out with a 32-byte hardware TXD (packet format CMD,
      queue MCU port RX Q0, long format, header format CMD) followed by
      the MCU header - 32 bytes for the classic commands (length, PQ
      id, command, packet type 0xA0, set/query, sequence, extended
      command, S2D index, ext-ack), 16 for the unified ones (length,
      command, sequence, S2D, option "ack, unified, set") - and the
      payload; FW_SCATTER (the firmware's bytes) goes without either;
    - events and answers come back with a 36-byte RXD: the hardware's
      packet type in word 0 (7: an event), the length, the event id, the
      sequence it answers (0 for unsolicited events), the option
      (bit 2: unsolicited unified event), the extended event id;
    - the status an answer carries, as mt7921_mcu_parse_response reads
      it per command.

  Pure: the host test checks the headers against mt76's own layouts.
}
unit MediatekWireless.Messages;

{$mode objfpc}
{$pointermath on}

interface

const
  { The command word's fields (__MCU_CMD_FIELD_*). }
  McuFieldIdMask = $FF;
  McuFieldExtShift = 8;
  McuFieldQuery = $10000;
  McuFieldUnified = $20000;
  McuFieldOffload = $40000;
  McuFieldWa = $80000;

  { MCU_CMD_* (classic, firmware download). }
  McuTargetAddressLength = $01;
  McuFirmwareStart = $02;
  McuNicPowerControl = $04;
  McuPatchStart = $05;
  McuPatchFinish = $07;
  McuPatchSemaphore = $10;
  McuExtended = $ED;
  McuFirmwareScatter = $EE;

  { MCU_EXT_CMD_* (sent as McuExtended with the id in bits 15-8). }
  McuExtEfuseAccess = $01;
  McuExtRadioOnOff = $05;
  McuExtPmStateControl = $07;
  McuExtEfuseBufferMode = $21;
  McuExtStationRecord = $25;
  McuExtBssInfo = $26;
  McuExtDeviceInfo = $2A;
  McuExtWfRfPinControl = $BD;

  { MCU_UNI_CMD_*. }
  McuUniDeviceInfo = $01;
  McuUniBssInfo = $02;
  McuUniStationRecord = $03;
  McuUniSuspend = $05;
  McuUniOffload = $06;
  McuUniHifControl = $07;
  McuUniPowerControl = $0F;
  McuUniRoc = $27;

  { MCU_CE_CMD_* (offload commands). }
  McuCeTestControl = $01;
  McuCeStartScan = $03;
  McuCeSetPsProfile = $05;
  McuCeSetRxFilter = $0A;
  McuCeSetChannelDomain = $0F;
  McuCeSetBssConnected = $16;
  McuCeSetBssAbort = $17;
  McuCeCancelScan = $1B;
  McuCeSetRoc = $1C;
  McuCeSetEdca = $1D;
  McuCeSetP2pOppPs = $33;
  McuCeSetClc = $5C;
  McuCeSetRateTxPower = $5D;
  McuCeGetNicCapability = $8A;
  McuCeRegisterRead = $C0;
  McuCeChipConfig = $CA;
  McuCeFirmwareLog = $C5;

  { Events (eid). }
  McuEventGeneric = $01;
  McuEventPatchSemaphore = $04;
  McuEventAccessRegister = $06;
  McuEventLowPowerInfo = $07;
  McuEventScanDone = $0D;
  McuEventTransmitDone = $0F;
  McuEventRoc = $10;
  McuEventBssAbsence = $11;
  McuEventBeaconLoss = $13;
  McuEventChannelPrivilege = $18;
  McuEventScheduledScanDone = $23;
  McuEventDebugMessage = $27;
  McuEventRssiNotify = $96;
  McuEventExtended = $ED;
  McuEventRestartDownload = $EF;
  McuEventCoreDump = $F0;
  McuExtEventRateReport = $87;
  { Unified events. }
  McuUniEventRoc = $27;
  { TMcuEvent.Option. }
  McuOptionUnsolicitedUnified = $04;

  { mt76_connac2_mcu_txd / _uni_txd / _rxd. }
  HardwareTxdBytes = 32;
  McuTxdBytes = 64;
  McuUniTxdBytes = 48;
  McuRxdBytes = 36;
  McuPacketId = $A0;
  McuPortRxQ0 = $20;
  McuS2dHostToN9 = 0;
  McuS2dHostToCr4 = 2;
  McuSetQueryQuery = 0;
  McuSetQuerySet = 1;
  McuSetQueryNone = 3;
  McuUniOptionAck = $01;
  McuUniOptionUnified = $02;
  McuUniOptionSet = $04;

  { RXD word 0: the packet type (rx_pkt_type). }
  PacketTypeTransmitStatus = 0;
  PacketTypeNormal = 2;
  PacketTypeTransmitFree = 6;
  PacketTypeEvent = 7;
  PacketTypeNormalMcu = 8;

  { mt76_connac2_load_patch: the semaphore's answers. }
  PatchNotDownloadedSemaphoreFail = 0;
  PatchIsDownloaded = 1;
  PatchNotDownloadedSemaphoreSuccess = 2;
  PatchReleasedSemaphore = 3;

  { The firmware's start options (FW_START_*). }
  FirmwareStartOverride = $01;
  FirmwareStartWorkingPdaCr4 = $04;

  { Where a ROM patch is loaded (MCU_PATCH_ADDRESS), and the other
    connac2 patch address: both are sent with PATCH_START_REQ. }
  McuPatchAddress = $200000;
  McuPatchAddressConnac2 = $900000;
  { __mt76_mcu_send_firmware: FW_SCATTER chunks over PCIe. }
  FirmwareChunkBytes = 4096;

type
  { An event or answer from the MCU, as mt76_connac2_mcu_rxd has it. }
  TMcuEvent = record
    PacketType: Byte;
    PacketFlag: Byte;
    EventId: Byte;
    Sequence: Byte;
    Option: Byte;
    ExtEventId: Byte;
    { The RXD's length field and the bytes after the 36-byte header. }
    Length: Word;
    Payload: PByte;
    PayloadLength: Integer;
  end;

function McuExtCommand(ExtId: Byte): LongWord;
function McuExtQuery(ExtId: Byte): LongWord;
function McuUniCommand(Id: Byte): LongWord;
function McuCeCommand(Id: Byte): LongWord;
function McuCeQuery(Id: Byte): LongWord;

{ The bytes before the payload: 0 for FW_SCATTER, 48 for unified
  commands, else 64. }
function McuHeaderBytes(Command: LongWord): Integer;
{ mt76_connac2_mcu_fill_message: Header (McuHeaderBytes(Command) bytes,
  zeroed by the caller) for PayloadLength bytes after it. }
procedure WriteMcuHeader(Command: LongWord; Header: PByte; PayloadLength: Integer; Sequence: Byte);
{ The next sequence number (1-15; 0 is for unsolicited events). }
function NextMcuSequence(var Counter: Byte): Byte;

{ Reads the RXD of a buffer from an MCU ring; False if too short. }
function ReadMcuEvent(Data: PByte; Length: Integer; out Event: TMcuEvent): Boolean;
{ mt7921_mcu_rx_event: an answer to a command (it goes to whoever waits
  for its sequence) rather than an event to handle. }
function IsMcuAnswer(const Event: TMcuEvent): Boolean;
{ mt7921_mcu_parse_response's status for Command: the semaphore's and
  patch finish's byte, the unified commands' status (0 is success; a
  unified answer for another command gives False: skip it), else 0. }
function McuAnswerStatus(Command: LongWord; const Event: TMcuEvent; out Status: LongInt): Boolean;
{ Whether a firmware region at Address is started with PATCH_START_REQ
  (else TARGET_ADDRESS_LEN_REQ), for the connac2 chips. }
function DownloadStartCommand(Address: LongWord): LongWord;

{ Little-endian access for the request builders. }
procedure PutWord(Data: PByte; Offset: Integer; Value: Word);
procedure PutLong(Data: PByte; Offset: Integer; Value: LongWord);
function GetWord(Data: PByte; Offset: Integer): Word;
function GetLong(Data: PByte; Offset: Integer): LongWord;

implementation

uses
  IntelWireless.Bytes;

function McuExtCommand(ExtId: Byte): LongWord;
begin
  Result := McuExtended or (LongWord(ExtId) shl McuFieldExtShift);
end;

function McuExtQuery(ExtId: Byte): LongWord;
begin
  Result := McuExtCommand(ExtId) or McuFieldQuery;
end;

function McuUniCommand(Id: Byte): LongWord;
begin
  Result := McuFieldUnified or Id;
end;

function McuCeCommand(Id: Byte): LongWord;
begin
  Result := McuFieldOffload or Id;
end;

function McuCeQuery(Id: Byte): LongWord;
begin
  Result := McuFieldOffload or McuFieldQuery or Id;
end;

procedure PutWord(Data: PByte; Offset: Integer; Value: Word);
begin
  Data[Offset] := Value and $FF;
  Data[Offset + 1] := Value shr 8;
end;

procedure PutLong(Data: PByte; Offset: Integer; Value: LongWord);
begin
  Data[Offset] := Value and $FF;
  Data[Offset + 1] := (Value shr 8) and $FF;
  Data[Offset + 2] := (Value shr 16) and $FF;
  Data[Offset + 3] := Value shr 24;
end;

function GetWord(Data: PByte; Offset: Integer): Word;
begin
  Result := Data[Offset] or (Word(Data[Offset + 1]) shl 8);
end;

function GetLong(Data: PByte; Offset: Integer): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function McuHeaderBytes(Command: LongWord): Integer;
begin
  if Command = McuFirmwareScatter then
    Result := 0
  else if (Command and McuFieldUnified) <> 0 then
    Result := McuUniTxdBytes
  else
    Result := McuTxdBytes;
end;

procedure WriteMcuHeader(Command: LongWord; Header: PByte; PayloadLength: Integer; Sequence: Byte);
var
  Total: Integer;
  ExtId: Byte;
begin
  if Command = McuFirmwareScatter then
    Exit;
  Total := McuHeaderBytes(Command) + PayloadLength;
  { txd[0]: TX_BYTES, PKT_FMT = CMD, Q_IDX = MCU port RX Q0. }
  PutLong(Header, 0, LongWord(Total and $FFFF) or (LongWord(2) shl 23) or (LongWord(McuPortRxQ0) shl 25));
  { txd[1]: long format, header format CMD. }
  PutLong(Header, 4, $80000000 or (LongWord(1) shl 16));
  PutWord(Header, 32, Total - HardwareTxdBytes);
  if (Command and McuFieldUnified) <> 0 then
  begin
    PutWord(Header, 34, Command and McuFieldIdMask);
    Header[37] := McuPacketId;
    Header[39] := Sequence;
    Header[42] := McuS2dHostToN9;
    Header[43] := McuUniOptionAck or McuUniOptionUnified or McuUniOptionSet;
    Exit;
  end;
  { pq_id: MCU_PQ_ID(MT_TX_PORT_IDX_MCU, MT_TX_MCU_PORT_RX_Q0). }
  PutWord(Header, 34, (1 shl 15) or (McuPortRxQ0 shl 10));
  Header[36] := Command and McuFieldIdMask;
  Header[37] := McuPacketId;
  Header[39] := Sequence;
  ExtId := (Command shr McuFieldExtShift) and $FF;
  Header[41] := ExtId;
  if (ExtId <> 0) or ((Command and McuFieldOffload) <> 0) then
  begin
    if (Command and McuFieldQuery) <> 0 then
      Header[38] := McuSetQueryQuery
    else
      Header[38] := McuSetQuerySet;
    if ExtId <> 0 then
      Header[43] := 1;
  end
  else
    Header[38] := McuSetQueryNone;
  if (Command and McuFieldWa) <> 0 then
    Header[42] := McuS2dHostToCr4
  else
    Header[42] := McuS2dHostToN9;
end;

function NextMcuSequence(var Counter: Byte): Byte;
begin
  Counter := Byte(Counter + 1);
  Result := Counter and $0F;
  if Result = 0 then
  begin
    Counter := Byte(Counter + 1);
    Result := Counter and $0F;
  end;
end;

function ReadMcuEvent(Data: PByte; Length: Integer; out Event: TMcuEvent): Boolean;
var
  Word0: LongWord;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Length >= McuRxdBytes;
  if not Result then
    Exit;
  Word0 := GetLong(Data, 0);
  Event.PacketType := Word0 shr 27;
  Event.PacketFlag := (Word0 shr 16) and $0F;
  Event.Length := GetWord(Data, 24);
  Event.EventId := Data[28];
  Event.Sequence := Data[29];
  Event.Option := Data[30];
  Event.ExtEventId := Data[32];
  Event.Payload := Data + McuRxdBytes;
  Event.PayloadLength := Length - McuRxdBytes;
end;

function IsMcuAnswer(const Event: TMcuEvent): Boolean;
begin
  if (Event.Option and McuOptionUnsolicitedUnified) <> 0 then
    Exit(False);
  if Event.EventId = McuEventAccessRegister then
    Exit(True);
  case Event.EventId of
    McuEventBeaconLoss, McuEventScheduledScanDone, McuEventRssiNotify, McuEventScanDone, McuEventTransmitDone,
    McuEventDebugMessage, McuEventCoreDump, McuEventLowPowerInfo:
      Exit(False);
  end;
  Result := (Event.ExtEventId <> McuExtEventRateReport) and (Event.Sequence <> 0);
end;

function McuAnswerStatus(Command: LongWord; const Event: TMcuEvent; out Status: LongInt): Boolean;
var
  Id: LongWord;
begin
  Status := 0;
  Result := True;
  Id := Command and McuFieldIdMask;
  if (Command = McuPatchSemaphore) or (Command = McuPatchFinish) then
    { skb_pull(sizeof(*rxd) - 4): the byte at 32. }
    Status := Event.ExtEventId
  else if ((Command and McuFieldUnified) <> 0) and (Id in [McuUniDeviceInfo, McuUniBssInfo, McuUniStationRecord,
    McuUniHifControl, McuUniOffload, McuUniSuspend]) then
  begin
    if Event.PayloadLength < 8 then
      Exit(False);
    { mt76_connac_mcu_uni_event: cid, pad, status. }
    if Event.Payload[0] <> Id then
      Exit(False);
    Status := LongInt(GetLong(Event.Payload, 4));
  end;
end;

function DownloadStartCommand(Address: LongWord): LongWord;
begin
  if (Address = McuPatchAddress) or (Address = McuPatchAddressConnac2) then
    Result := McuPatchStart
  else
    Result := McuTargetAddressLength;
end;

end.
