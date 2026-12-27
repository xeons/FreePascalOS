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
  TPM 2.0 command buffers and what their answers say (Linux 7.3.7's
  tpm2-cmd.c, tpm-buf.c and include/linux/tpm_command.h): a command is
  a big-endian header (tag, length, command code) and its parameters;
  an answer has the same header with the response code in place of the
  command code.

  - The commands the driver sends without sessions: TPM2_Startup(CLEAR),
    TPM2_SelfTest(full), TPM2_Shutdown(CLEAR or STATE),
    TPM2_GetCapability for one TPM property, the PCR banks and the
    command attributes, TPM2_PCR_Read of one PCR in one bank and
    TPM2_GetRandom (with Linux's HMAC sessions off: the tag
    TPM2_ST_NO_SESSIONS).
  - The duration Linux allows each command (tpm2_ordinal_duration_map,
    TPM2_DURATION_DEFAULT for the rest).
  - The answers parsed as Linux does: tpm2_get_tpm_pt's property,
    tpm2_get_pcr_allocation's banks (only those with a PCR selected;
    the digest sizes of SHA-1, SHA-256, SHA-384, SHA-512 and SM3-256
    from tpm2_hash_map, others by reading PCR 0), the command
    attributes (TPM2_CC_ContextSave and FlushContext given one handle),
    tpm2_pcr_read's digest and tpm2_get_random's bytes.

  Plain Pascal: the TPM host test runs it.
}
unit Firmware.TpmCommands;

{$mode objfpc}
{$pointermath on}

interface

const
  TpmBufferSize = 4096;
  TpmHeaderSize = 10;
  TpmMaximumRandomBytes = 128;
  TpmMaximumPcrBanks = 8;
  TpmPlatformPcrs = 24;
  TpmPcrSelectMinimum = (TpmPlatformPcrs + 7) div 8;
  TpmMaximumDigestBytes = 64;

  TpmTagNoSessions = $8001;
  TpmTagSessions = $8002;

  TpmResponseSuccess = $0000;
  TpmResponseInitialize = $0100;
  TpmResponseFailure = $0101;
  TpmResponseUpgrade = $012D;
  TpmResponseTesting = $090A;
  TpmResponseRetry = $0922;
  { TPM 1.2's TPM_ERR_DISABLED and TPM_ERR_DEACTIVATED, which
    tpm_transmit_cmd does not log. }
  TpmResponseDisabled = $7;
  TpmResponseDeactivated = $6;

  TpmCommandFirst = $011F;
  TpmCommandHierarchyControl = $0121;
  TpmCommandHierarchyChangeAuth = $0129;
  TpmCommandCreatePrimary = $0131;
  TpmCommandSequenceComplete = $013E;
  TpmCommandSelfTest = $0143;
  TpmCommandStartup = $0144;
  TpmCommandShutdown = $0145;
  TpmCommandNvRead = $014E;
  TpmCommandCreate = $0153;
  TpmCommandSequenceUpdate = $015C;
  TpmCommandContextSave = $0162;
  TpmCommandFlushContext = $0165;
  TpmCommandVerifySignature = $0177;
  TpmCommandGetCapability = $017A;
  TpmCommandGetRandom = $017B;
  TpmCommandPcrRead = $017E;
  TpmCommandPcrExtend = $0182;
  TpmCommandEventSequenceComplete = $0185;
  TpmCommandHashSequenceStart = $0186;
  TpmCommandCreateLoaded = $0191;

  TpmCapabilityCommands = 2;
  TpmCapabilityPcrs = 5;
  TpmCapabilityProperties = 6;

  TpmPropertyManufacturer = $105;
  TpmPropertyFirmwareVersion1 = $10B;
  TpmPropertyFirmwareVersion2 = $10C;
  TpmPropertyTotalCommands = $129;

  TpmStartupClear = 0;
  TpmStartupState = 1;

  TpmAlgorithmSha1 = $0004;
  TpmAlgorithmSha256 = $000B;
  TpmAlgorithmSha384 = $000C;
  TpmAlgorithmSha512 = $000D;
  TpmAlgorithmSm3 = $0012;

  { The command attributes' cHandles field (bits 25-27). }
  TpmCommandAttributeHandlesShift = 25;

  TpmTimeoutA = 750;
  TpmTimeoutB = 4000;
  TpmTimeoutC = 200;
  TpmTimeoutD = 30;
  TpmDurationShort = 20;
  TpmDurationLong = 2000;
  TpmDurationDefault = 120000;

  { Errors of the parsers and the transport, Linux's errno values. }
  TpmErrorIo = -5;
  TpmErrorNoMemory = -12;
  TpmErrorFault = -14;
  TpmErrorNoDevice = -19;
  TpmErrorInvalid = -22;
  TpmErrorNoData = -61;
  TpmErrorTimedOut = -62;
  TpmErrorTooBig = -7;
  TpmErrorCanceled = -125;
  TpmErrorBrokenPipe = -32;
  TpmErrorBusy = -16;
  TpmErrorTryAgain = -11;

type
  TTpmBuffer = record
    Length: LongWord;
    Data: array[0..TpmBufferSize - 1] of Byte;
  end;
  PTpmBuffer = ^TTpmBuffer;

  TTpmBank = record
    Algorithm: Word;
    DigestBytes: Word;
    { Known to tpm2_hash_map (else read from PCR 0). }
    Known: Boolean;
  end;

  TTpmBanks = record
    Count: Integer;
    Banks: array[0..TpmMaximumPcrBanks - 1] of TTpmBank;
  end;

function ReadBigEndian16(Data: PByte): Word;
function ReadBigEndian32(Data: PByte): LongWord;
procedure WriteBigEndian16(Data: PByte; Value: Word);
procedure WriteBigEndian32(Data: PByte; Value: LongWord);

{ tpm_buf_reset: a header of Tag and Command, length 10. }
procedure TpmResetBuffer(var Buffer: TTpmBuffer; Tag: Word; Command: LongWord);
procedure TpmAppendByte(var Buffer: TTpmBuffer; Value: Byte);
procedure TpmAppendWord(var Buffer: TTpmBuffer; Value: Word);
procedure TpmAppendLongWord(var Buffer: TTpmBuffer; Value: LongWord);
procedure TpmAppendBytes(var Buffer: TTpmBuffer; Data: PByte; Count: LongWord);
{ The header's fields. }
function TpmBufferTag(constref Buffer: TTpmBuffer): Word;
function TpmBufferLength(constref Buffer: TTpmBuffer): LongWord;
{ The command code of a command, the response code of an answer. }
function TpmBufferCode(constref Buffer: TTpmBuffer): LongWord;

{ tpm2_calc_ordinal_duration, in milliseconds. }
function TpmCommandDuration(Command: LongWord): LongWord;

procedure TpmBuildStartup(var Buffer: TTpmBuffer; StartupType: Word);
procedure TpmBuildShutdown(var Buffer: TTpmBuffer; ShutdownType: Word);
procedure TpmBuildSelfTest(var Buffer: TTpmBuffer; Full: Boolean);
procedure TpmBuildGetProperty(var Buffer: TTpmBuffer; Property_: LongWord);
procedure TpmBuildGetPcrAllocation(var Buffer: TTpmBuffer);
procedure TpmBuildGetCommandAttributes(var Buffer: TTpmBuffer; Count: LongWord);
procedure TpmBuildPcrRead(var Buffer: TTpmBuffer; Pcr: LongWord; Algorithm: Word);
procedure TpmBuildGetRandom(var Buffer: TTpmBuffer; Count: Word);

{ tpm2_get_tpm_pt's answer: 0, or TpmErrorNoData without a property. }
function TpmParseProperty(constref Buffer: TTpmBuffer; out Value: LongWord): LongInt;
{ tpm2_get_pcr_allocation's answer (at least 9 bytes of body, checked
  by the caller): 0 or an error. }
function TpmParsePcrAllocation(constref Buffer: TTpmBuffer; out Banks: TTpmBanks): LongInt;
{ tpm2_get_cc_attrs_tbl's answer of Count attributes into Attributes. }
function TpmParseCommandAttributes(constref Buffer: TTpmBuffer; Count: LongWord; Attributes: PLongWord): LongInt;
{ tpm2_pcr_read's answer: the digest (ExpectedBytes 0: any size up to
  TpmMaximumDigestBytes). }
function TpmParsePcrRead(constref Buffer: TTpmBuffer; ExpectedBytes: Word; Digest: PByte;
  out DigestBytes: Word): LongInt;
{ tpm2_get_random's answer: up to Wanted bytes copied to Destination;
  how many, or TpmErrorFault for a short answer. }
function TpmParseRandom(constref Buffer: TTpmBuffer; Wanted: LongWord; Destination: PByte): LongInt;

implementation

function ReadBigEndian16(Data: PByte): Word;
begin
  Result := (Word(Data[0]) shl 8) or Data[1];
end;

function ReadBigEndian32(Data: PByte): LongWord;
begin
  Result := (LongWord(Data[0]) shl 24) or (LongWord(Data[1]) shl 16) or (LongWord(Data[2]) shl 8) or Data[3];
end;

procedure WriteBigEndian16(Data: PByte; Value: Word);
begin
  Data[0] := Byte(Value shr 8);
  Data[1] := Byte(Value);
end;

procedure WriteBigEndian32(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value shr 24);
  Data[1] := Byte(Value shr 16);
  Data[2] := Byte(Value shr 8);
  Data[3] := Byte(Value);
end;

procedure TpmResetBuffer(var Buffer: TTpmBuffer; Tag: Word; Command: LongWord);
begin
  WriteBigEndian16(@Buffer.Data[0], Tag);
  WriteBigEndian32(@Buffer.Data[2], TpmHeaderSize);
  WriteBigEndian32(@Buffer.Data[6], Command);
  Buffer.Length := TpmHeaderSize;
end;

{ tpm_buf_append: past the buffer's end nothing is added (Linux marks
  the buffer overflowed and warns). }
procedure TpmAppendBytes(var Buffer: TTpmBuffer; Data: PByte; Count: LongWord);
var
  Index: LongWord;
begin
  if Buffer.Length + Count > TpmBufferSize then
    Exit;
  Index := 0;
  while Index < Count do
  begin
    Buffer.Data[Buffer.Length + Index] := Data[Index];
    Inc(Index);
  end;
  Inc(Buffer.Length, Count);
  WriteBigEndian32(@Buffer.Data[2], Buffer.Length);
end;

procedure TpmAppendByte(var Buffer: TTpmBuffer; Value: Byte);
begin
  TpmAppendBytes(Buffer, @Value, 1);
end;

procedure TpmAppendWord(var Buffer: TTpmBuffer; Value: Word);
var
  Bytes: array[0..1] of Byte;
begin
  WriteBigEndian16(@Bytes[0], Value);
  TpmAppendBytes(Buffer, @Bytes[0], 2);
end;

procedure TpmAppendLongWord(var Buffer: TTpmBuffer; Value: LongWord);
var
  Bytes: array[0..3] of Byte;
begin
  WriteBigEndian32(@Bytes[0], Value);
  TpmAppendBytes(Buffer, @Bytes[0], 4);
end;

function TpmBufferTag(constref Buffer: TTpmBuffer): Word;
begin
  Result := ReadBigEndian16(@Buffer.Data[0]);
end;

function TpmBufferLength(constref Buffer: TTpmBuffer): LongWord;
begin
  Result := ReadBigEndian32(@Buffer.Data[2]);
end;

function TpmBufferCode(constref Buffer: TTpmBuffer): LongWord;
begin
  Result := ReadBigEndian32(@Buffer.Data[6]);
end;

type
  TCommandDuration = record
    Command: LongWord;
    Milliseconds: LongWord;
  end;

const
  CommandDurations: array[0..15] of TCommandDuration = (
    (Command: TpmCommandStartup; Milliseconds: 750),
    (Command: TpmCommandSelfTest; Milliseconds: 3000),
    (Command: TpmCommandGetRandom; Milliseconds: 2000),
    (Command: TpmCommandSequenceUpdate; Milliseconds: 750),
    (Command: TpmCommandSequenceComplete; Milliseconds: 750),
    (Command: TpmCommandEventSequenceComplete; Milliseconds: 750),
    (Command: TpmCommandHashSequenceStart; Milliseconds: 750),
    (Command: TpmCommandVerifySignature; Milliseconds: 30000),
    (Command: TpmCommandPcrExtend; Milliseconds: 750),
    (Command: TpmCommandHierarchyControl; Milliseconds: 2000),
    (Command: TpmCommandHierarchyChangeAuth; Milliseconds: 2000),
    (Command: TpmCommandGetCapability; Milliseconds: 750),
    (Command: TpmCommandNvRead; Milliseconds: 2000),
    (Command: TpmCommandCreatePrimary; Milliseconds: 300000),
    (Command: TpmCommandCreate; Milliseconds: 300000),
    (Command: TpmCommandCreateLoaded; Milliseconds: 300000));

function TpmCommandDuration(Command: LongWord): LongWord;
var
  Index: Integer;
begin
  for Index := Low(CommandDurations) to High(CommandDurations) do
    if CommandDurations[Index].Command = Command then
      Exit(CommandDurations[Index].Milliseconds);
  Result := TpmDurationDefault;
end;

procedure TpmBuildStartup(var Buffer: TTpmBuffer; StartupType: Word);
begin
  TpmResetBuffer(Buffer, TpmTagNoSessions, TpmCommandStartup);
  TpmAppendWord(Buffer, StartupType);
end;

procedure TpmBuildShutdown(var Buffer: TTpmBuffer; ShutdownType: Word);
begin
  TpmResetBuffer(Buffer, TpmTagNoSessions, TpmCommandShutdown);
  TpmAppendWord(Buffer, ShutdownType);
end;

procedure TpmBuildSelfTest(var Buffer: TTpmBuffer; Full: Boolean);
begin
  TpmResetBuffer(Buffer, TpmTagNoSessions, TpmCommandSelfTest);
  TpmAppendByte(Buffer, Ord(Full));
end;

procedure TpmBuildGetProperty(var Buffer: TTpmBuffer; Property_: LongWord);
begin
  TpmResetBuffer(Buffer, TpmTagNoSessions, TpmCommandGetCapability);
  TpmAppendLongWord(Buffer, TpmCapabilityProperties);
  TpmAppendLongWord(Buffer, Property_);
  TpmAppendLongWord(Buffer, 1);
end;

procedure TpmBuildGetPcrAllocation(var Buffer: TTpmBuffer);
begin
  TpmResetBuffer(Buffer, TpmTagNoSessions, TpmCommandGetCapability);
  TpmAppendLongWord(Buffer, TpmCapabilityPcrs);
  TpmAppendLongWord(Buffer, 0);
  TpmAppendLongWord(Buffer, 1);
end;

procedure TpmBuildGetCommandAttributes(var Buffer: TTpmBuffer; Count: LongWord);
begin
  TpmResetBuffer(Buffer, TpmTagNoSessions, TpmCommandGetCapability);
  TpmAppendLongWord(Buffer, TpmCapabilityCommands);
  TpmAppendLongWord(Buffer, TpmCommandFirst);
  TpmAppendLongWord(Buffer, Count);
end;

procedure TpmBuildPcrRead(var Buffer: TTpmBuffer; Pcr: LongWord; Algorithm: Word);
var
  Select: array[0..TpmPcrSelectMinimum - 1] of Byte;
  Index: Integer;
begin
  for Index := Low(Select) to High(Select) do
    Select[Index] := 0;
  if Pcr < TpmPlatformPcrs then
    Select[Pcr shr 3] := Byte(1 shl (Pcr and 7));
  TpmResetBuffer(Buffer, TpmTagNoSessions, TpmCommandPcrRead);
  TpmAppendLongWord(Buffer, 1);
  TpmAppendWord(Buffer, Algorithm);
  TpmAppendByte(Buffer, TpmPcrSelectMinimum);
  TpmAppendBytes(Buffer, @Select[0], SizeOf(Select));
end;

procedure TpmBuildGetRandom(var Buffer: TTpmBuffer; Count: Word);
begin
  { tpm2_get_random without an HMAC session: the tag turns to
    TPM2_ST_NO_SESSIONS when nothing follows the handles. }
  TpmResetBuffer(Buffer, TpmTagNoSessions, TpmCommandGetRandom);
  TpmAppendWord(Buffer, Count);
end;

function TpmParseProperty(constref Buffer: TTpmBuffer; out Value: LongWord): LongInt;
var
  Body: PByte;
begin
  Value := 0;
  { more_data (1), subcap_id (4), property_cnt (4), property_id (4),
    value (4). Linux reads them without checking the length; past an
    answer this short the fields read as zero here. }
  if Buffer.Length < TpmHeaderSize + 17 then
    Exit(TpmErrorNoData);
  Body := @Buffer.Data[TpmHeaderSize];
  if ReadBigEndian32(Body + 5) = 0 then
    Exit(TpmErrorNoData);
  Value := ReadBigEndian32(Body + 13);
  Result := 0;
end;

function KnownDigestBytes(Algorithm: Word): Word;
begin
  case Algorithm of
    TpmAlgorithmSha1: Result := 20;
    TpmAlgorithmSha256: Result := 32;
    TpmAlgorithmSha384: Result := 48;
    TpmAlgorithmSha512: Result := 64;
    TpmAlgorithmSm3: Result := 32;
  else
    Result := 0;
  end;
end;

function TpmParsePcrAllocation(constref Buffer: TTpmBuffer; out Banks: TTpmBanks): LongInt;
var
  Possible, Index, Offset, Ending, SelectBytes, Byte_: LongWord;
  Algorithm: Word;
  Selected: Boolean;
begin
  Banks.Count := 0;
  for Index := Low(Banks.Banks) to High(Banks.Banks) do
  begin
    Banks.Banks[Index].Algorithm := 0;
    Banks.Banks[Index].DigestBytes := 0;
    Banks.Banks[Index].Known := False;
  end;
  if Buffer.Length < TpmHeaderSize + 9 then
    Exit(TpmErrorFault);
  Possible := ReadBigEndian32(@Buffer.Data[TpmHeaderSize + 5]);
  if Possible > TpmMaximumPcrBanks then
    Exit(TpmErrorNoMemory);
  Offset := TpmHeaderSize + 9;
  Ending := TpmBufferLength(Buffer);
  if Ending > Buffer.Length then
    Ending := Buffer.Length;
  Result := 0;
  Index := 0;
  while Index < Possible do
  begin
    { The selection's size_of_select must be inside the answer. }
    if Offset + 2 >= Ending then
      Exit(TpmErrorFault);
    Algorithm := ReadBigEndian16(@Buffer.Data[Offset]);
    SelectBytes := Buffer.Data[Offset + 2];
    Selected := False;
    Byte_ := 0;
    while (Byte_ < SelectBytes) and (Offset + 3 + Byte_ < Ending) do
    begin
      if Buffer.Data[Offset + 3 + Byte_] <> 0 then
        Selected := True;
      Inc(Byte_);
    end;
    if Selected then
    begin
      Banks.Banks[Banks.Count].Algorithm := Algorithm;
      Banks.Banks[Banks.Count].DigestBytes := KnownDigestBytes(Algorithm);
      Banks.Banks[Banks.Count].Known := Banks.Banks[Banks.Count].DigestBytes <> 0;
      Inc(Banks.Count);
    end;
    Offset := Offset + 3 + SelectBytes;
    Inc(Index);
  end;
end;

function TpmParseCommandAttributes(constref Buffer: TTpmBuffer; Count: LongWord; Attributes: PLongWord): LongInt;
var
  Index, Command: LongWord;
begin
  if Buffer.Length < TpmHeaderSize + 9 + 4 * Count then
    Exit(TpmErrorFault);
  if ReadBigEndian32(@Buffer.Data[TpmHeaderSize + 5]) <> Count then
    Exit(TpmErrorFault);
  Index := 0;
  while Index < Count do
  begin
    Attributes[Index] := ReadBigEndian32(@Buffer.Data[TpmHeaderSize + 9 + 4 * Index]);
    Command := Attributes[Index] and $FFFF;
    if (Command = TpmCommandContextSave) or (Command = TpmCommandFlushContext) then
    begin
      Attributes[Index] := Attributes[Index] and not (LongWord(7) shl TpmCommandAttributeHandlesShift);
      Attributes[Index] := Attributes[Index] or (LongWord(1) shl TpmCommandAttributeHandlesShift);
    end;
    Inc(Index);
  end;
  Result := 0;
end;

function TpmParsePcrRead(constref Buffer: TTpmBuffer; ExpectedBytes: Word; Digest: PByte;
  out DigestBytes: Word): LongInt;
const
  { update_cnt, pcr_selects_cnt, hash_alg, pcr_select_size,
    pcr_select[3], digests_cnt: the digest's size after them. }
  DigestSizeOffset = TpmHeaderSize + 4 + 4 + 2 + 1 + TpmPcrSelectMinimum + 4;
var
  Index: LongWord;
begin
  DigestBytes := 0;
  if Buffer.Length < DigestSizeOffset + 2 then
    Exit(TpmErrorInvalid);
  DigestBytes := ReadBigEndian16(@Buffer.Data[DigestSizeOffset]);
  if (DigestBytes > TpmMaximumDigestBytes) or ((ExpectedBytes <> 0) and (DigestBytes <> ExpectedBytes)) or
     (Buffer.Length < DigestSizeOffset + 2 + DigestBytes) then
    Exit(TpmErrorInvalid);
  Index := 0;
  while Index < DigestBytes do
  begin
    Digest[Index] := Buffer.Data[DigestSizeOffset + 2 + Index];
    Inc(Index);
  end;
  Result := 0;
end;

function TpmParseRandom(constref Buffer: TTpmBuffer; Wanted: LongWord; Destination: PByte): LongInt;
var
  Offset, Received, Index: LongWord;
begin
  Offset := TpmHeaderSize;
  if TpmBufferTag(Buffer) = TpmTagSessions then
    Inc(Offset, 4);
  if Buffer.Length < Offset + 2 then
    Exit(TpmErrorFault);
  Received := ReadBigEndian16(@Buffer.Data[Offset]);
  if Received > Wanted then
    Received := Wanted;
  if Buffer.Length < Offset + 2 + Received then
    Exit(TpmErrorFault);
  Index := 0;
  while Index < Received do
  begin
    Destination[Index] := Buffer.Data[Offset + 2 + Index];
    Inc(Index);
  end;
  Result := LongInt(Received);
end;

end.
