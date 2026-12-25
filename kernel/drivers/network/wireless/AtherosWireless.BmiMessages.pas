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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The bootloader's messages (bmi.c's struct bmi_cmd), and
  ath10k_bmi_fast_download's (without
  bmi_large_size_download, which no PCI chip has): BMI_LZ_STREAM_START
  at the address; the data rounded down to whole words in BMI_LZ_DATA
  messages of BMI_MAX_DATA_SIZE bytes with their header
  (ath10k_bmi_lz_data); the last 1 to 3 bytes in one word padded with
  zeros; BMI_LZ_STREAM_START at 0, which closes the stream and flushes
  the target's caches. Pure: the host test builds them from the real
  OTP image.
}
unit AtherosWireless.BmiMessages;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Registers;

const
  { sizeof(cmd.id) + sizeof(cmd.lz_data). }
  BmiLzDataHeaderBytes = 8;
  BmiLzDataLimit = BmiMaximumDataSize - BmiLzDataHeaderBytes;
  { The room a message needs. }
  BmiMessageCapacity = BmiMaximumDataSize;
  BmiWriteMemoryHeaderBytes = 12;

type
  TFastDownloadStage = (FastDownloadStart, FastDownloadHead, FastDownloadTrailer, FastDownloadClose,
    FastDownloadDone);

  TFastDownload = record
    Address: LongWord;
    Data: PByte;
    HeadLength, TrailerLength, Sent: LongWord;
    Trailer: array[0..3] of Byte;
    Stage: TFastDownloadStage;
  end;

{ The other commands (bmi.c's struct bmi_cmd): the message's length.
  BMI_WRITE_MEMORY's header only: its data follows at
  BmiWriteMemoryHeaderBytes. }
function BuildDoneMessage(Message: PByte): LongWord;
function BuildGetTargetInfoMessage(Message: PByte): LongWord;
function BuildReadMemoryMessage(Message: PByte; Address, Length: LongWord): LongWord;
function BuildWriteMemoryHeader(Message: PByte; Address, Length: LongWord): LongWord;
function BuildExecuteMessage(Message: PByte; Address, Parameter: LongWord): LongWord;
function BuildSetAppStartMessage(Message: PByte; Address: LongWord): LongWord;
function BuildReadSocRegisterMessage(Message: PByte; Address: LongWord): LongWord;
function BuildWriteSocRegisterMessage(Message: PByte; Address, Value: LongWord): LongWord;

procedure StartFastDownload(out Download: TFastDownload; Address: LongWord; Data: PByte; Length: LongWord);
{ The next message into Message (BmiMessageCapacity bytes): its length,
  0 once the stream is closed. }
function NextFastDownloadMessage(var Download: TFastDownload; Message: PByte): LongWord;

implementation

procedure PutLe32(Data: PByte; Value: LongWord); inline;
begin
  Data[0] := Value and $FF;
  Data[1] := (Value shr 8) and $FF;
  Data[2] := (Value shr 16) and $FF;
  Data[3] := Value shr 24;
end;

function BuildDoneMessage(Message: PByte): LongWord;
begin
  PutLe32(Message, BmiCommandDone);
  Result := 4;
end;

function BuildGetTargetInfoMessage(Message: PByte): LongWord;
begin
  PutLe32(Message, BmiCommandGetTargetInfo);
  Result := 4;
end;

function BuildReadMemoryMessage(Message: PByte; Address, Length: LongWord): LongWord;
begin
  PutLe32(Message, BmiCommandReadMemory);
  PutLe32(Message + 4, Address);
  PutLe32(Message + 8, Length);
  Result := 12;
end;

function BuildWriteMemoryHeader(Message: PByte; Address, Length: LongWord): LongWord;
begin
  PutLe32(Message, BmiCommandWriteMemory);
  PutLe32(Message + 4, Address);
  PutLe32(Message + 8, Length);
  Result := BmiWriteMemoryHeaderBytes;
end;

function BuildExecuteMessage(Message: PByte; Address, Parameter: LongWord): LongWord;
begin
  PutLe32(Message, BmiCommandExecute);
  PutLe32(Message + 4, Address);
  PutLe32(Message + 8, Parameter);
  Result := 12;
end;

function BuildSetAppStartMessage(Message: PByte; Address: LongWord): LongWord;
begin
  PutLe32(Message, BmiCommandSetAppStart);
  PutLe32(Message + 4, Address);
  Result := 8;
end;

function BuildReadSocRegisterMessage(Message: PByte; Address: LongWord): LongWord;
begin
  PutLe32(Message, BmiCommandReadSocRegister);
  PutLe32(Message + 4, Address);
  Result := 8;
end;

function BuildWriteSocRegisterMessage(Message: PByte; Address, Value: LongWord): LongWord;
begin
  PutLe32(Message, BmiCommandWriteSocRegister);
  PutLe32(Message + 4, Address);
  PutLe32(Message + 8, Value);
  Result := 12;
end;

procedure StartFastDownload(out Download: TFastDownload; Address: LongWord; Data: PByte; Length: LongWord);
var
  Index: LongWord;
begin
  Download.Address := Address;
  Download.Data := Data;
  Download.HeadLength := Length and not LongWord(3);
  Download.TrailerLength := Length - Download.HeadLength;
  Download.Sent := 0;
  for Index := 0 to 3 do
    Download.Trailer[Index] := 0;
  for Index := 1 to Download.TrailerLength do
    Download.Trailer[Index - 1] := Data[Download.HeadLength + Index - 1];
  Download.Stage := FastDownloadStart;
end;

function LzStreamStart(Message: PByte; Address: LongWord): LongWord;
begin
  PutLe32(Message, BmiCommandLzStreamStart);
  PutLe32(Message + 4, Address);
  Result := 8;
end;

function LzData(Message: PByte; Data: PByte; Length: LongWord): LongWord;
var
  Index: LongWord;
begin
  PutLe32(Message, BmiCommandLzData);
  PutLe32(Message + 4, Length);
  for Index := 1 to Length do
    Message[BmiLzDataHeaderBytes + Index - 1] := Data[Index - 1];
  Result := BmiLzDataHeaderBytes + Length;
end;

function NextFastDownloadMessage(var Download: TFastDownload; Message: PByte): LongWord;
var
  Chunk: LongWord;
begin
  Result := 0;
  if Download.Stage = FastDownloadStart then
  begin
    if Download.HeadLength > 0 then
      Download.Stage := FastDownloadHead
    else if Download.TrailerLength > 0 then
      Download.Stage := FastDownloadTrailer
    else
      Download.Stage := FastDownloadClose;
    Exit(LzStreamStart(Message, Download.Address));
  end;
  if Download.Stage = FastDownloadHead then
  begin
    Chunk := Download.HeadLength - Download.Sent;
    if Chunk > BmiLzDataLimit then
      Chunk := BmiLzDataLimit;
    Result := LzData(Message, Download.Data + Download.Sent, Chunk);
    Inc(Download.Sent, Chunk);
    if Download.Sent = Download.HeadLength then
      if Download.TrailerLength > 0 then
        Download.Stage := FastDownloadTrailer
      else
        Download.Stage := FastDownloadClose;
    Exit;
  end;
  if Download.Stage = FastDownloadTrailer then
  begin
    Download.Stage := FastDownloadClose;
    Exit(LzData(Message, @Download.Trailer[0], 4));
  end;
  if Download.Stage = FastDownloadClose then
  begin
    Download.Stage := FastDownloadDone;
    Exit(LzStreamStart(Message, 0));
  end;
end;

end.
