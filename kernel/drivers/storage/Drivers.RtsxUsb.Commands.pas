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
  The pure parts of Realtek's USB card reader protocol (Linux's
  drivers/misc/cardreader/rtsx_usb.c and include/linux/rtsx_usb.h,
  with the SD and Memory Stick hosts' tables), host tested
  (tools/RtsxUsbTest):

  - the command buffer that goes on bulk OUT: "RTCR", the packet type
    (BATCH_CMD, SEQ_READ, SEQ_WRITE), the command count (big-endian),
    the stage flag (what follows: R a response on bulk IN, DI/DO data
    in or out), then four bytes a command: its kind (read, write,
    check) and the top six address bits, the low address byte, the mask
    and the value;
  - the register access by vendor request on endpoint 0 (the address
    with its operation in the top two bits, byte swapped, as wValue;
    mask and value as wIndex);
  - the card status word (CARD_EXIST's detect bits, OCPSTAT's);
  - the SSC clock settings for a card clock (rtsx_usb_switch_clock);
  - the SD and MS pull control tables, per package (QFN24, LQFP48);
  - an SD response out of the response bytes (sd_send_cmd_get_rsp);
  - the tuning's phase choice (sd_search_final_phase).
}
unit Drivers.RtsxUsb.Commands;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.RtsxUsb.Registers;

const
  { The command kinds (READ_REG_CMD, WRITE_REG_CMD, CHECK_REG_CMD). }
  CommandRead = 0;
  CommandWrite = 1;
  CommandCheck = 2;

  { Header offsets (PACKET_TYPE, CNT_H, CNT_L, STAGE_FLAG, CMD_OFFSET,
    SEQ_WRITE_DATA_OFFSET). }
  OffsetPacketType = 4;
  OffsetCountHigh = 5;
  OffsetCountLow = 6;
  OffsetStageFlag = 7;
  OffsetCommands = 8;
  OffsetSequenceData = 12;

  { Packet types. }
  PacketBatch = 0;
  PacketSequenceRead = 1;
  PacketSequenceWrite = 2;

  { Stage flags (STAGE_* and MODE_*). }
  StageResponse = $01;
  StageDataIn = $02;
  StageDataOut = $04;
  StageMsStatus = $08;
  ModeCommands = $00;
  ModeCommandsResponse = StageResponse;
  ModeCommandsDataInResponse = StageResponse or StageDataIn;
  ModeCommandsDataOutResponse = StageResponse or StageDataOut;

  { (IOBUF_SIZE - CMD_OFFSET) / 4. }
  MaximumCommands = (IoBufferSize - OffsetCommands) div 4;

  { The endpoint 0 operations (EP0_READ_REG_CMD, EP0_WRITE_REG_CMD). }
  Ep0OperationShift = 14;
  Ep0ReadRegister = 2;
  Ep0WriteRegister = 3;

  { The packages (QFN24, LQFP48). }
  PackageQfn24 = 0;
  PackageLqfp48 = 1;

  { sd_search_final_phase: no phase passed. }
  NoPhase = $FF;

type
  TRtsxCommandBuffer = record
    Bytes: array[0..IoBufferSize - 1] of Byte;
    Count: LongWord;
  end;

  TPullControlTable = array[0..5] of Byte;

  { What rtsx_usb_switch_clock programs for a clock. }
  TSscClockSettings = record
    { SD_CFG1's divider: 128 in the initial mode (about 234 kHz from
      30 MHz), else none. }
    SdClockDivider: Byte;
    { The SSC's output in MHz (twice the card's with double_clk): the
      chip's cur_clk. }
    InternalMegahertz: LongWord;
    DivN: Byte;
    Divider: Byte;
    McuCount: Byte;
    SscDepth: Byte;
  end;

  TSdResponseResult = (SdResponseOk, SdResponseTransferError, SdResponseBadStartBits, SdResponseCrc7Error);

{ rtsx_usb_init_cmd: "RTCR", a batch, no commands. }
procedure InitializeCommands(var Buffer: TRtsxCommandBuffer);
{ rtsx_usb_add_cmd: dropped once the buffer is full. }
procedure AddCommand(var Buffer: TRtsxCommandBuffer; Kind: Byte; Address: Word; Mask, Value: Byte);
{ rtsx_usb_send_cmd's header: the count and stage flag; the bytes to
  send. }
function FinishCommands(var Buffer: TRtsxCommandBuffer; StageFlag: Byte): LongWord;
{ rtsx_usb_seq_cmd_hdr: a sequential read or write of Length bytes from
  Address. }
procedure SetSequenceHeader(var Buffer: TRtsxCommandBuffer; Address, Length: Word; SequenceType: Byte);
{ ALIGN(SEQ_WRITE_DATA_OFFSET + Length, 4). }
function SequenceWriteBytes(Length: Word): LongWord;
{ ALIGN(Length, 4): what a response of Length bytes is read as. }
function ResponseBytes(Length: LongWord): LongWord;

{ wValue of the endpoint 0 register request: swab16(addr | op << 14). }
function Ep0RegisterValue(Address: Word; Operation: Byte): Word;
{ wIndex of the endpoint 0 register write: mask | data << 8. }
function Ep0WriteIndex(Mask, Value: Byte): Word;

{ rtsx_usb_get_status_with_bulk: CARD_EXIST and OCPSTAT as read. Bits 0-3
  the detect and write protect bits (StatusSdCard...), bits 4-5 MS_OCP_EVER
  and MS_OCP_NOW. }
function DecodeCardStatus(CardExist, OcpStatus: Byte): Word;

{ rtsx_usb_switch_clock's settings for CardHertz (non zero) and
  SscDepth; False where it gives -EINVAL (an SSC clock of 2 MHz or
  less, or a DivN above MAX_DIV_N). }
function ComputeSscClock(CardHertz: LongWord; SscDepth: Byte; InitialMode, DoubleClock: Boolean;
  out Settings: TSscClockSettings): Boolean;
{ double_ssc_depth and revise_ssc_depth. }
function DoubleSscDepth(Depth: Byte): Byte;
function ReviseSscDepth(Depth, Divider: Byte): Byte;

{ sd_pull_ctl_enable_* / sd_pull_ctl_disable_*, ms_pull_ctl_*: CARD_PULL_CTL1
  to CARD_PULL_CTL6. }
function SdPullControl(Package: Integer; Enable: Boolean): TPullControlTable;
function MsPullControl(Package: Integer; Enable: Boolean): TPullControlTable;

{ SD_STAT1's place in sd_send_cmd_get_rsp's response: after the check
  byte and 16 (R2, the ping-pong buffer) or 5 (SD_CMD0-4) bytes. }
function SdStatusIndex(ResponseType: Byte): Integer;
{ How many bytes sd_send_cmd_get_rsp reads back. }
function SdResponseLength(ResponseType: Byte): Integer;
{ sd_send_cmd_get_rsp's checks of Bytes (the response as read: check
  byte first); Words the response as the mmc core keeps it (R2 bits
  127-8 in four words, bit 8 at bit 0 of Words[0]; else bits 39-8 in
  Words[0]). }
function ParseSdResponse(Bytes: PByte; ResponseType: Byte; out Words: array of LongWord): TSdResponseResult;

{ get_phase_len and sd_search_final_phase over a 16-bit phase map. }
function PhaseRunLength(PhaseMap: LongWord; Start: LongWord): Integer;
function SearchFinalPhase(PhaseMap: LongWord): Byte;

{ get_unaligned_be32. }
function BigEndian32(Bytes: PByte): LongWord;

implementation

procedure InitializeCommands(var Buffer: TRtsxCommandBuffer);
begin
  Buffer.Bytes[0] := Ord('R');
  Buffer.Bytes[1] := Ord('T');
  Buffer.Bytes[2] := Ord('C');
  Buffer.Bytes[3] := Ord('R');
  Buffer.Count := 0;
  Buffer.Bytes[OffsetPacketType] := PacketBatch;
end;

procedure AddCommand(var Buffer: TRtsxCommandBuffer; Kind: Byte; Address: Word; Mask, Value: Byte);
var
  Index: LongWord;
begin
  if Buffer.Count >= MaximumCommands then
    Exit;
  Index := OffsetCommands + Buffer.Count * 4;
  Buffer.Bytes[Index] := Byte(((Kind and $03) shl 6) or ((Address shr 8) and $3F));
  Buffer.Bytes[Index + 1] := Byte(Address);
  Buffer.Bytes[Index + 2] := Mask;
  Buffer.Bytes[Index + 3] := Value;
  Inc(Buffer.Count);
end;

function FinishCommands(var Buffer: TRtsxCommandBuffer; StageFlag: Byte): LongWord;
begin
  Buffer.Bytes[OffsetCountHigh] := Byte(Buffer.Count shr 8);
  Buffer.Bytes[OffsetCountLow] := Byte(Buffer.Count);
  Buffer.Bytes[OffsetStageFlag] := StageFlag;
  Result := Buffer.Count * 4 + OffsetCommands;
end;

procedure SetSequenceHeader(var Buffer: TRtsxCommandBuffer; Address, Length: Word; SequenceType: Byte);
begin
  Buffer.Bytes[0] := Ord('R');
  Buffer.Bytes[1] := Ord('T');
  Buffer.Bytes[2] := Ord('C');
  Buffer.Bytes[3] := Ord('R');
  Buffer.Bytes[OffsetPacketType] := SequenceType;
  Buffer.Bytes[5] := Byte(Length shr 8);
  Buffer.Bytes[6] := Byte(Length);
  Buffer.Bytes[8] := Byte(Address shr 8);
  Buffer.Bytes[9] := Byte(Address);
  if SequenceType = PacketSequenceWrite then
    Buffer.Bytes[OffsetStageFlag] := 0
  else
    Buffer.Bytes[OffsetStageFlag] := StageResponse;
end;

function SequenceWriteBytes(Length: Word): LongWord;
begin
  Result := (OffsetSequenceData + LongWord(Length) + 3) and not LongWord(3);
end;

function ResponseBytes(Length: LongWord): LongWord;
begin
  Result := (Length + 3) and not LongWord(3);
end;

function Ep0RegisterValue(Address: Word; Operation: Byte): Word;
var
  Raw: Word;
begin
  Raw := Address or Word(Word(Operation) shl Ep0OperationShift);
  Result := Word((Raw shr 8) or (Raw shl 8));
end;

function Ep0WriteIndex(Mask, Value: Byte): Word;
begin
  Result := Word(Mask) or Word(Word(Value) shl 8);
end;

function DecodeCardStatus(CardExist, OcpStatus: Byte): Word;
begin
  Result := ((CardExist shr 2) and $0F) or ((OcpStatus and $03) shl 4);
end;

function DoubleSscDepth(Depth: Byte): Byte;
begin
  if Depth > 1 then
    Result := Depth - 1
  else
    Result := Depth;
end;

function ReviseSscDepth(Depth, Divider: Byte): Byte;
begin
  Result := Depth;
  if Divider > ClockDivide1 then
  begin
    if Depth > Divider - 1 then
      Result := Depth - (Divider - 1)
    else
      Result := SscDepth2M;
  end;
end;

function ComputeSscClock(CardHertz: LongWord; SscDepth: Byte; InitialMode, DoubleClock: Boolean;
  out Settings: TSscClockSettings): Boolean;
var
  Megahertz: LongWord;
  McuCount: LongWord;
begin
  Settings.SdClockDivider := 0;
  Settings.InternalMegahertz := 0;
  Settings.DivN := 0;
  Settings.Divider := 0;
  Settings.McuCount := 0;
  Settings.SscDepth := 0;
  if InitialMode then
  begin
    { About 250 kHz in the initial stage. }
    Settings.SdClockDivider := SdClockDivide128;
    CardHertz := 30000000;
  end
  else
    Settings.SdClockDivider := SdClockDivide0;
  Megahertz := CardHertz div 1000000;
  if not InitialMode and DoubleClock then
    Megahertz := Megahertz * 2;
  Settings.InternalMegahertz := Megahertz;
  if Megahertz <= 2 then
    Exit(False);
  { n is a u8 in Linux. }
  Settings.DivN := Byte(Megahertz - 2);
  if Settings.DivN > MaximumDivN then
    Exit(False);
  McuCount := 60 div Megahertz + 3;
  if McuCount > 15 then
    McuCount := 15;
  Settings.McuCount := McuCount;
  { The SSC's DivN no less than MIN_DIV_N. }
  Settings.Divider := ClockDivide1;
  while (Settings.DivN < MinimumDivN) and (Settings.Divider < ClockDivide4) do
  begin
    Settings.DivN := Byte((Settings.DivN + 2) * 2 - 2);
    Inc(Settings.Divider);
  end;
  if DoubleClock then
    SscDepth := DoubleSscDepth(SscDepth);
  Settings.SscDepth := ReviseSscDepth(SscDepth, Settings.Divider);
  Result := True;
end;

const
  SdPullEnableLqfp48: TPullControlTable = ($AA, $AA, $A9, $55, $55, $A5);
  SdPullEnableQfn24: TPullControlTable = ($A5, $9A, $A5, $9A, $65, $5A);
  SdPullDisableLqfp48: TPullControlTable = ($55, $55, $95, $55, $55, $A5);
  SdPullDisableQfn24: TPullControlTable = ($65, $55, $95, $55, $56, $59);
  MsPullEnableLqfp48: TPullControlTable = ($55, $55, $95, $55, $55, $A5);
  MsPullEnableQfn24: TPullControlTable = ($65, $55, $95, $55, $55, $59);
  MsPullDisableLqfp48: TPullControlTable = ($55, $55, $95, $55, $55, $A5);
  MsPullDisableQfn24: TPullControlTable = ($65, $55, $95, $55, $56, $59);

function SdPullControl(Package: Integer; Enable: Boolean): TPullControlTable;
begin
  if Package = PackageLqfp48 then
  begin
    if Enable then
      Result := SdPullEnableLqfp48
    else
      Result := SdPullDisableLqfp48;
  end
  else if Enable then
    Result := SdPullEnableQfn24
  else
    Result := SdPullDisableQfn24;
end;

function MsPullControl(Package: Integer; Enable: Boolean): TPullControlTable;
begin
  if Package = PackageLqfp48 then
  begin
    if Enable then
      Result := MsPullEnableLqfp48
    else
      Result := MsPullDisableLqfp48;
  end
  else if Enable then
    Result := MsPullEnableQfn24
  else
    Result := MsPullDisableQfn24;
end;

function SdStatusIndex(ResponseType: Byte): Integer;
begin
  if ResponseType = SdResponseTypeR2 then
    Result := 16
  else if ResponseType <> SdResponseTypeR0 then
    Result := 5
  else
    Result := 0;
end;

function SdResponseLength(ResponseType: Byte): Integer;
begin
  Result := 2 + SdStatusIndex(ResponseType);
end;

function BigEndian32(Bytes: PByte): LongWord;
begin
  Result := (LongWord(Bytes[0]) shl 24) or (LongWord(Bytes[1]) shl 16) or (LongWord(Bytes[2]) shl 8) or
    LongWord(Bytes[3]);
end;

function ParseSdResponse(Bytes: PByte; ResponseType: Byte; out Words: array of LongWord): TSdResponseResult;
var
  Response: PByte;
  StatusIndex: Integer;
  Index: Integer;
  Bits: array[0..15] of Byte;
begin
  for Index := 0 to High(Words) do
    Words[Index] := 0;
  if (Bytes[0] and SdTransferError) <> 0 then
    Exit(SdResponseTransferError);
  if ResponseType = SdResponseTypeR0 then
    Exit(SdResponseOk);
  { The check command's byte skipped. }
  Response := Bytes + 1;
  StatusIndex := SdStatusIndex(ResponseType);
  { The start and transmission bits. }
  if (Response[0] and $C0) <> 0 then
    Exit(SdResponseBadStartBits);
  if ((ResponseType and SdNoCheckCrc7) = 0) and ((Response[StatusIndex] and SdCrc7Error) <> 0) then
    Exit(SdResponseCrc7Error);
  if ResponseType = SdResponseTypeR2 then
  begin
    { Response[1..15] are bits 127-8, most significant first; the
      controller keeps the CRC byte to itself. }
    for Index := 0 to 14 do
      Bits[Index] := Response[15 - Index];
    Bits[15] := 0;
    for Index := 0 to 3 do
      if Index <= High(Words) then
        Words[Index] := LongWord(Bits[Index * 4]) or (LongWord(Bits[Index * 4 + 1]) shl 8) or
          (LongWord(Bits[Index * 4 + 2]) shl 16) or (LongWord(Bits[Index * 4 + 3]) shl 24);
  end
  else
    Words[0] := BigEndian32(Response + 1);
  Result := SdResponseOk;
end;

function PhaseRunLength(PhaseMap: LongWord; Start: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to MaximumPhase do
    if (PhaseMap and (LongWord(1) shl ((Start + LongWord(Index)) and MaximumPhase))) = 0 then
      Exit(Index);
  Result := MaximumPhase + 1;
end;

function SearchFinalPhase(PhaseMap: LongWord): Byte;
var
  Start: Integer;
  Length: Integer;
  StartFinal: Integer;
  LengthFinal: Integer;
begin
  if PhaseMap = 0 then
    Exit(NoPhase);
  Start := 0;
  StartFinal := 0;
  LengthFinal := 0;
  while Start < MaximumPhase + 1 do
  begin
    Length := PhaseRunLength(PhaseMap, Start);
    if LengthFinal < Length then
    begin
      StartFinal := Start;
      LengthFinal := Length;
    end;
    if Length <> 0 then
      Inc(Start, Length)
    else
      Inc(Start);
  end;
  Result := Byte((StartFinal + LengthFinal div 2) and MaximumPhase);
end;

end.
