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
  A capture of the Intel data path for debugging, off unless asked for
  (iwl.capture=on on the kernel command line, or wifi capture on): the
  first packets of the data path the firmware hands over - RX MPDU
  notifications (the descriptor and at most the first 64 bytes of the
  frame), TX responses, block-ack notifications, frame releases, BAR
  releases and command errors (their first 128 bytes) - as they came,
  until the buffer is full. wifi capture save writes it to a file
  (FreePascalOS/logs on the boot volume) and the host test replays such
  a file through the receive checks (WirelessTest.IntelCapture).

  The file: a 16-byte header ("IWLCAP01", the version 1, the record
  count), then the records, each a 16-byte header (its whole length, the
  group, the command, the sequence, the packet's own length, the uptime
  in milliseconds, 4 bytes reserved) and the bytes kept, all little
  endian. Pure, but for the lock the driver holds around it.
}
unit IntelWireless.Capture;

{$mode objfpc}
{$pointermath on}

interface

const
  CaptureVersion = 1;
  CaptureFileHeaderBytes = 16;
  CaptureRecordHeaderBytes = 16;
  { The frame bytes kept after an RX MPDU descriptor; the bytes of other
    packets. }
  CaptureFrameBytes = 64;
  CaptureOtherBytes = 128;
  CaptureBufferBytes = 96 * 1024;

type
  TCaptureBuffer = record
    Active: Boolean;
    Count: LongWord;
    Used: Integer;
    { Packets not kept for want of room. }
    Missed: LongWord;
    Data: array[0..CaptureBufferBytes - 1] of Byte;
  end;
  PCaptureBuffer = ^TCaptureBuffer;

  TCaptureRecord = record
    Group: Byte;
    Command: Byte;
    Sequence: Word;
    PacketLength: Integer;
    Uptime: LongWord;
    Bytes: PByte;
    Kept: Integer;
  end;

{ Empties the buffer and starts (or stops) taking packets. }
procedure StartCapture(var Buffer: TCaptureBuffer);
procedure StopCapture(var Buffer: TCaptureBuffer);
{ Whether a packet is one the capture keeps, and how many of its bytes:
  an RX MPDU's descriptor (DescriptorBytes) and the start of its frame;
  0 for packets it does not keep. }
function CaptureKeepBytes(Group, Command: Byte; Length, DescriptorBytes: Integer): Integer;
{ Adds a packet; False when it is full (counted in Missed). }
function CapturePacket(var Buffer: TCaptureBuffer; Uptime: QWord; Group, Command: Byte; Sequence: Word;
  Payload: PByte; Length, Keep: Integer): Boolean;
{ The file: its header and the records; the bytes written to Output
  (at most Capacity). }
function WriteCaptureFile(const Buffer: TCaptureBuffer; Output: PByte; Capacity: Integer): Integer;
{ Reading a file: the record count, then each record from Offset on
  (advanced past it); False at the end or on a record that does not add
  up. }
function CaptureFileRecords(Data: PByte; Size: Integer; out Count: LongWord): Boolean;
function NextCaptureRecord(Data: PByte; Size: Integer; var Offset: Integer; out CaptureRecord: TCaptureRecord): Boolean;

implementation

const
  { The groups and commands kept (fw/api/commands.h): the legacy and
    long groups' REPLY_ERROR, TX_CMD, REPLY_RX_MPDU_CMD,
    BAR_FRAME_RELEASE, FRAME_RELEASE, BA_NOTIF. }
  GroupLongLimit = 1;
  CommandReplyError = $02;
  CommandTransmitResponse = $1C;
  CommandRxMpdu = $C1;
  CommandBarFrameRelease = $C2;
  CommandFrameRelease = $C3;
  CommandBaNotification = $C5;
  Magic: array[0..7] of Char = ('I', 'W', 'L', 'C', 'A', 'P', '0', '1');

procedure PutWordAt(Data: PByte; Offset: Integer; Value: Word);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
end;

procedure PutLongAt(Data: PByte; Offset: Integer; Value: LongWord);
begin
  PutWordAt(Data, Offset, Word(Value and $FFFF));
  PutWordAt(Data, Offset + 2, Word(Value shr 16));
end;

function WordAt(Data: PByte; Offset: Integer): Word;
begin
  Result := Data[Offset] or (Word(Data[Offset + 1]) shl 8);
end;

function LongAt(Data: PByte; Offset: Integer): LongWord;
begin
  Result := WordAt(Data, Offset) or (LongWord(WordAt(Data, Offset + 2)) shl 16);
end;

procedure StartCapture(var Buffer: TCaptureBuffer);
begin
  Buffer.Count := 0;
  Buffer.Used := 0;
  Buffer.Missed := 0;
  Buffer.Active := True;
end;

procedure StopCapture(var Buffer: TCaptureBuffer);
begin
  Buffer.Active := False;
end;

function CaptureKeepBytes(Group, Command: Byte; Length, DescriptorBytes: Integer): Integer;
begin
  Result := 0;
  if (Group > GroupLongLimit) or (Length <= 0) then
    Exit;
  case Command of
    CommandRxMpdu: Result := DescriptorBytes + CaptureFrameBytes;
    CommandReplyError, CommandTransmitResponse, CommandBarFrameRelease, CommandFrameRelease,
      CommandBaNotification: Result := CaptureOtherBytes;
  else
    Exit;
  end;
  if Result > Length then
    Result := Length;
end;

function CapturePacket(var Buffer: TCaptureBuffer; Uptime: QWord; Group, Command: Byte; Sequence: Word;
  Payload: PByte; Length, Keep: Integer): Boolean;
var
  Room: PByte;
  RecordBytes: Integer;
begin
  Result := False;
  if not Buffer.Active or (Keep <= 0) then
    Exit;
  RecordBytes := CaptureRecordHeaderBytes + Keep;
  if Buffer.Used + RecordBytes > CaptureBufferBytes then
  begin
    if Buffer.Missed < High(LongWord) then
      Inc(Buffer.Missed);
    Exit;
  end;
  Room := @Buffer.Data[Buffer.Used];
  PutWordAt(Room, 0, Word(RecordBytes));
  Room[2] := Group;
  Room[3] := Command;
  PutWordAt(Room, 4, Sequence);
  PutWordAt(Room, 6, Word(Length and $FFFF));
  PutLongAt(Room, 8, LongWord(Uptime and $FFFFFFFF));
  PutLongAt(Room, 12, 0);
  Move(Payload^, Room[CaptureRecordHeaderBytes], Keep);
  Inc(Buffer.Used, RecordBytes);
  Inc(Buffer.Count);
  Result := True;
end;

function WriteCaptureFile(const Buffer: TCaptureBuffer; Output: PByte; Capacity: Integer): Integer;
var
  Index, Offset, RecordBytes, Count: Integer;
begin
  Result := 0;
  if Capacity < CaptureFileHeaderBytes then
    Exit;
  for Index := 0 to 7 do
    Output[Index] := Byte(Magic[Index]);
  PutLongAt(Output, 8, CaptureVersion);
  { Whole records only. }
  Offset := 0;
  Count := 0;
  while Offset + CaptureRecordHeaderBytes <= Buffer.Used do
  begin
    RecordBytes := WordAt(@Buffer.Data[0], Offset);
    if CaptureFileHeaderBytes + Offset + RecordBytes > Capacity then
      Break;
    Inc(Offset, RecordBytes);
    Inc(Count);
  end;
  PutLongAt(Output, 12, LongWord(Count));
  Move(Buffer.Data[0], Output[CaptureFileHeaderBytes], Offset);
  Result := CaptureFileHeaderBytes + Offset;
end;

function CaptureFileRecords(Data: PByte; Size: Integer; out Count: LongWord): Boolean;
var
  Index: Integer;
begin
  Count := 0;
  Result := False;
  if Size < CaptureFileHeaderBytes then
    Exit;
  for Index := 0 to 7 do
    if Data[Index] <> Byte(Magic[Index]) then
      Exit;
  if LongAt(Data, 8) <> CaptureVersion then
    Exit;
  Count := LongAt(Data, 12);
  Result := True;
end;

function NextCaptureRecord(Data: PByte; Size: Integer; var Offset: Integer; out CaptureRecord: TCaptureRecord): Boolean;
var
  RecordBytes: Integer;
begin
  CaptureRecord.Group := 0;
  CaptureRecord.Command := 0;
  CaptureRecord.Sequence := 0;
  CaptureRecord.PacketLength := 0;
  CaptureRecord.Uptime := 0;
  CaptureRecord.Bytes := nil;
  CaptureRecord.Kept := 0;
  if Offset < CaptureFileHeaderBytes then
    Offset := CaptureFileHeaderBytes;
  Result := False;
  if Offset + CaptureRecordHeaderBytes > Size then
    Exit;
  RecordBytes := WordAt(Data, Offset);
  if (RecordBytes < CaptureRecordHeaderBytes) or (Offset + RecordBytes > Size) then
    Exit;
  CaptureRecord.Group := Data[Offset + 2];
  CaptureRecord.Command := Data[Offset + 3];
  CaptureRecord.Sequence := WordAt(Data, Offset + 4);
  CaptureRecord.PacketLength := WordAt(Data, Offset + 6);
  CaptureRecord.Uptime := LongAt(Data, Offset + 8);
  CaptureRecord.Bytes := Data + Offset + CaptureRecordHeaderBytes;
  CaptureRecord.Kept := RecordBytes - CaptureRecordHeaderBytes;
  Inc(Offset, RecordBytes);
  Result := True;
end;

end.
