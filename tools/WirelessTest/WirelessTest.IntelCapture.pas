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
  The Intel driver's capture (IntelWireless.Capture): packets kept and
  written out as `wifi capture save` writes them, and a capture replayed
  through the receive path's checks (IntelWireless.MpduChecks, the code
  the driver runs) and the TX status and block-ack decoders. The sample
  (captures/intel-sample.bin, make-intel-capture-sample.py) is built
  from the layouts of Linux's iwlwifi headers; a capture saved on the
  hardware replays the same way (ReplayCaptureFile).
}
unit WirelessTest.IntelCapture;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

type
  TReplaySummary = record
    Records: Integer;
    ReceivedMpdus: Integer;
    Accepted: Integer;
    BadCrc: Integer;
    Malformed: Integer;
    BadMic: Integer;
    UnknownSecurity: Integer;
    Duplicates: Integer;
    Decrypted: Integer;
    TransmitResponses: Integer;
    TransmitAcknowledged: Integer;
    TransmitFailed: Integer;
    BlockAcks: Integer;
    Other: Integer;
    { The first accepted protected frame as the layer gets it. }
    FirstProtected: array[0..63] of Byte;
    FirstProtectedLength: Integer;
  end;

{ Replays a capture file; False when it is not one. Bssid: the access
  point whose duplicates are tracked. }
function ReplayCaptureFile(const Path: string; const Bssid: array of Byte; out Summary: TReplaySummary): Boolean;
procedure TestIntelCapture(const SamplePath: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Wireless.Definitions,
  Wireless.Adapters,
  IntelWireless.Commands,
  IntelWireless.ReceiveChecks,
  IntelWireless.MpduChecks,
  IntelWireless.Notifications,
  IntelWireless.FirmwareEvents,
  IntelWireless.Capture;

{$i WirelessTest.IntelLayouts.inc}

function ReplayCapture(Data: PByte; Size: Integer; Bssid: PByte; out Summary: TReplaySummary): Boolean;
var
  Count: LongWord;
  Offset, Kept: Integer;
  Item: TCaptureRecord;
  Duplicates: TDuplicateState;
  Output: array[0..MaximumWirelessFrameBytes + 63] of Byte;
  Checked: TMpduResult;
  Response: TTransmitResponse;
  Ba: TCompressedBa;
  Payload: array of Byte;
begin
  FillChar(Summary, SizeOf(Summary), 0);
  Result := CaptureFileRecords(Data, Size, Count);
  if not Result then
    Exit;
  ResetDuplicateState(Duplicates);
  Offset := 0;
  while NextCaptureRecord(Data, Size, Offset, Item) do
  begin
    Inc(Summary.Records);
    { A copy: the checks change the frame (the A-MSDU bit). }
    Kept := Item.Kept;
    SetLength(Payload, Kept + 1);
    Move(Item.Bytes^, Payload[0], Kept);
    if Item.Group > 1 then
    begin
      Inc(Summary.Other);
      Continue;
    end;
    case Item.Command of
      CommandRxMpdu:
        begin
          Inc(Summary.ReceivedMpdus);
          case CheckReceivedMpdu(@Payload[0], Kept, Duplicates, Bssid, True, @Output[0], Checked) of
            MpduAccepted:
              begin
                Inc(Summary.Accepted);
                if (Checked.Flags and ReceiveDecrypted) <> 0 then
                begin
                  Inc(Summary.Decrypted);
                  if Summary.FirstProtectedLength = 0 then
                  begin
                    Summary.FirstProtectedLength := Checked.FrameLength;
                    if Summary.FirstProtectedLength > SizeOf(Summary.FirstProtected) then
                      Summary.FirstProtectedLength := SizeOf(Summary.FirstProtected);
                    Move(Checked.Frame^, Summary.FirstProtected[0], Summary.FirstProtectedLength);
                  end;
                end;
              end;
            MpduBadCrc: Inc(Summary.BadCrc);
            MpduMalformed: Inc(Summary.Malformed);
            MpduBadMic: Inc(Summary.BadMic);
            MpduUnknownSecurity: Inc(Summary.UnknownSecurity);
            MpduDuplicate: Inc(Summary.Duplicates);
          end;
        end;
      CommandTransmit:
        if DecodeTransmitResponse(@Payload[0], Kept, Response) then
        begin
          Inc(Summary.TransmitResponses);
          if (Response.Status and TransmitStatusMask) in [TransmitStatusSuccess, TransmitStatusDirectDone] then
            Inc(Summary.TransmitAcknowledged)
          else
            Inc(Summary.TransmitFailed);
        end;
      CommandBaNotification:
        if DecodeCompressedBa(@Payload[0], Kept, Ba) then
          Inc(Summary.BlockAcks);
    else
      Inc(Summary.Other);
    end;
  end;
end;

function ReplayCaptureFile(const Path: string; const Bssid: array of Byte; out Summary: TReplaySummary): Boolean;
var
  Stream: TMemoryStream;
begin
  FillChar(Summary, SizeOf(Summary), 0);
  Result := False;
  if not FileExists(Path) or (Length(Bssid) < 6) then
    Exit;
  Stream := TMemoryStream.Create;
  try
    Stream.LoadFromFile(Path);
    Result := ReplayCapture(Stream.Memory, Stream.Size, @Bssid[0], Summary);
  finally
    Stream.Free;
  end;
end;

procedure TestCaptureBuffer;
var
  Buffer: ^TCaptureBuffer;
  Packet: array[0..299] of Byte;
  Output: array of Byte;
  Written, Offset, Index: Integer;
  Count: LongWord;
  Item: TCaptureRecord;
begin
  New(Buffer);
  try
    FillChar(Buffer^, SizeOf(Buffer^), 0);
    for Index := 0 to High(Packet) do
      Packet[Index] := Byte(Index);
    Check(not CapturePacket(Buffer^, 5, 0, CommandRxMpdu, 0, @Packet[0], 300, 128), 'nothing is kept before the start');
    StartCapture(Buffer^);
    Check(CaptureKeepBytes(0, CommandRxMpdu, 300, ReceiveDescriptorBytes) = ReceiveDescriptorBytes + 64,
      'an RX MPDU: its descriptor and 64 bytes of the frame');
    Check(CaptureKeepBytes(0, CommandRxMpdu, 80, ReceiveDescriptorBytes) = 80, 'a short one whole');
    Check((CaptureKeepBytes(1, CommandTransmit, 300, ReceiveDescriptorBytes) = 128) and
      (CaptureKeepBytes(0, CommandBaNotification, 60, ReceiveDescriptorBytes) = 60),
      'TX responses and block-ack notifications: their first 128 bytes');
    Check((CaptureKeepBytes(0, $F0, 60, ReceiveDescriptorBytes) = 0) and
      (CaptureKeepBytes(3, CommandRxMpdu, 60, ReceiveDescriptorBytes) = 0), 'other packets are not kept');
    Check(CapturePacket(Buffer^, 70000, 0, CommandRxMpdu, $1234, @Packet[0], 300, 128), 'a packet kept');
    Check(CapturePacket(Buffer^, 70001, 1, CommandTransmit, $0501, @Packet[10], 50, 50), 'another');
    SetLength(Output, 4096);
    Written := WriteCaptureFile(Buffer^, @Output[0], Length(Output));
    Check(Written = CaptureFileHeaderBytes + 2 * CaptureRecordHeaderBytes + 128 + 50, 'the file''s length');
    Check(CaptureFileRecords(@Output[0], Written, Count) and (Count = 2), 'its header: two records');
    Offset := 0;
    Check(NextCaptureRecord(@Output[0], Written, Offset, Item) and (Item.Command = CommandRxMpdu) and
      (Item.Sequence = $1234) and (Item.PacketLength = 300) and (Item.Uptime = 70000) and (Item.Kept = 128) and
      (Item.Bytes[127] = 127), 'the first record');
    Check(NextCaptureRecord(@Output[0], Written, Offset, Item) and (Item.Group = 1) and (Item.Kept = 50) and
      (Item.Bytes[0] = 10), 'the second record');
    Check(not NextCaptureRecord(@Output[0], Written, Offset, Item), 'then the end');
    { Full: the rest is counted, not kept. }
    while CapturePacket(Buffer^, 1, 0, CommandRxMpdu, 0, @Packet[0], 300, 128) do
      ;
    Check(Buffer^.Missed = 1, 'a full buffer counts what it could not keep');
    StopCapture(Buffer^);
    Check(not CapturePacket(Buffer^, 1, 0, CommandBaNotification, 0, @Packet[0], 20, 20), 'nothing after the stop');
    Written := WriteCaptureFile(Buffer^, @Output[0], 1000);
    Check(CaptureFileRecords(@Output[0], Written, Count) and (Count = 7) and (Written <= 1000),
      'a smaller buffer gets whole records only');
  finally
    Dispose(Buffer);
  end;
end;

procedure TestReplay(const SamplePath: string);
const
  AccessPoint: array[0..5] of Byte = ($02, $11, $22, $33, $44, $55);
var
  Summary: TReplaySummary;
begin
  Check((CommandRxMpdu = IwlValue_REPLY_RX_MPDU_CMD) and (CommandTransmit = IwlValue_TX_CMD) and
    (CommandBaNotification = IwlValue_BA_NOTIF), 'the commands a capture keeps');
  Check(ReplayCaptureFile(SamplePath, AccessPoint, Summary), 'the sample capture reads (' + SamplePath + ')');
  Check((Summary.Records = 8) and (Summary.ReceivedMpdus = 5), 'the sample: 8 records, 5 RX MPDUs');
  Check(Summary.Accepted = 2, 'the beacon and the first data frame are taken');
  Check(Summary.Decrypted = 1, 'the data frame: decrypted (CCM, MIC OK)');
  Check(Summary.Duplicates = 1, 'its retry is a duplicate');
  Check(Summary.BadCrc = 1, 'the bad CRC is dropped');
  Check(Summary.BadMic = 1, 'the MIC failure is dropped');
  { iwl_mvm_create_skb: the padding the firmware put after the 26-byte
    header and the CCMP header is gone; the CCMP header follows the
    header whole, the data the CCMP header. }
  Check((Summary.FirstProtectedLength = 26 + 8 + 8) and (Summary.FirstProtected[26] = $05) and
    (Summary.FirstProtected[29] = $20) and (Summary.FirstProtected[34] = $AA) and
    (Summary.FirstProtected[41] = $06), 'the frame the layer gets: header, CCMP header (PN 5), data, no padding');
  Check((Summary.TransmitResponses = 2) and (Summary.TransmitAcknowledged = 1) and (Summary.TransmitFailed = 1),
    'two TX responses: one acknowledged, one failed (short limit)');
  Check(Summary.BlockAcks = 1, 'the block-ack notification decodes');
end;

procedure TestIntelCapture(const SamplePath: string);
begin
  TestCaptureBuffer;
  TestReplay(SamplePath);
end;

end.
