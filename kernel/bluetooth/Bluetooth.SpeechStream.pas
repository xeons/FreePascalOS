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
  Speech over an SCO link, the host's part: mSBC frames in the H2
  header of HFP 1.7 (5.7.1: 01h, then 08h, 38h, C8h or F8h for the
  sequence numbers 0-3; 60 bytes with the 57-byte frame and a zero),
  found again in the received bytes however the packets cut them; CVSD
  links carry 16-bit linear samples at 8 kHz (the controller codes
  CVSD). What arrives is brought to the sound stack's 48 kHz stereo by
  linear interpolation.

  Pure: Bluetooth.HandsFree feeds it.
}
unit Bluetooth.SpeechStream;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.SbcFrames,
  Bluetooth.Sbc,
  Bluetooth.MsbcDecoder;

const
  MsbcPacketLength = 60;
  SpeechOutputRate = 48000;
  { Room for the 48 kHz stereo frames of one received packet. }
  MaximumSpeechFrames = 2048;

type
  TSpeechSink = procedure(Context: Pointer; Frames: PSmallInt; Count: LongWord);

  TSpeechReceiver = record
    Wideband: Boolean;
    Decoder: TMsbcDecoder;
    Pending: array[0..2 * MsbcPacketLength - 1] of Byte;
    PendingLength: LongWord;
    { The last sample, where the interpolation starts from. }
    Previous: LongInt;
    Output: array[0..MaximumSpeechFrames * 2 - 1] of SmallInt;
    Frames: QWord;
    Lost: QWord;
  end;

  TSpeechSender = record
    Wideband: Boolean;
    Sequence: Byte;
    Silence: array[0..MsbcFrameLength - 1] of Byte;
    Packet: array[0..MsbcPacketLength - 1] of Byte;
    Offset: LongWord;
  end;

function MsbcSequenceByte(Sequence: Byte): Byte;
procedure StartSpeechReceiver(out Receiver: TSpeechReceiver; Wideband: Boolean);
{ Takes an SCO packet's data; whole 48 kHz stereo frames go to Sink. }
procedure ReceiveSpeech(var Receiver: TSpeechReceiver; Data: PByte; Length: LongWord; Sink: TSpeechSink;
  Context: Pointer);
procedure StartSpeechSender(out Sender: TSpeechSender; Wideband: Boolean);
{ The next Length bytes to send (silence: what the headset hears while
  only its microphone is used). }
procedure NextSpeechPacket(var Sender: TSpeechSender; Output: PByte; Length: LongWord);
{ Linear interpolation of Count mono samples by Factor into stereo. }
function UpsampleSpeech(var Previous: LongInt; Samples: PSmallInt; Count, Factor: LongWord; Output: PSmallInt;
  Capacity: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

function MsbcSequenceByte(Sequence: Byte): Byte;
const
  Bytes: array[0..3] of Byte = ($08, $38, $C8, $F8);
begin
  Result := Bytes[Sequence and 3];
end;

function IsSequenceByte(Value: Byte): Boolean;
begin
  Result := (Value = $08) or (Value = $38) or (Value = $C8) or (Value = $F8);
end;

procedure StartSpeechReceiver(out Receiver: TSpeechReceiver; Wideband: Boolean);
begin
  ZeroMemory(@Receiver, SizeOf(Receiver));
  Receiver.Wideband := Wideband;
  StartMsbcDecoder(Receiver.Decoder);
end;

function UpsampleSpeech(var Previous: LongInt; Samples: PSmallInt; Count, Factor: LongWord; Output: PSmallInt;
  Capacity: LongWord): LongWord;
var
  Index, Step: LongWord;
  Current, Value: LongInt;
begin
  Result := 0;
  for Index := 1 to Count do
  begin
    Current := Samples[Index - 1];
    for Step := 1 to Factor do
    begin
      if Result >= Capacity then
        Exit;
      Value := Previous + ((Current - Previous) * LongInt(Step)) div LongInt(Factor);
      Output[Result * 2] := SmallInt(Value);
      Output[Result * 2 + 1] := SmallInt(Value);
      Inc(Result);
    end;
    Previous := Current;
  end;
end;

procedure ReceiveNarrowband(var Receiver: TSpeechReceiver; Data: PByte; Length: LongWord; Sink: TSpeechSink;
  Context: Pointer);
var
  Samples: array[0..127] of SmallInt;
  Index: Integer;
  Count, Made: LongWord;
begin
  while Length >= 2 do
  begin
    Count := Length div 2;
    if Count > 128 then
      Count := 128;
    for Index := 0 to Count - 1 do
      Samples[Index] := SmallInt(Data[Index * 2] or (Word(Data[Index * 2 + 1]) shl 8));
    Made := UpsampleSpeech(Receiver.Previous, @Samples[0], Count, SpeechOutputRate div 8000, @Receiver.Output[0],
      MaximumSpeechFrames);
    Inc(Receiver.Frames, Made);
    Sink(Context, @Receiver.Output[0], Made);
    Inc(Data, Count * 2);
    Dec(Length, Count * 2);
  end;
end;

procedure DecodePending(var Receiver: TSpeechReceiver; Sink: TSpeechSink; Context: Pointer);
var
  Start, Made: LongWord;
  Samples: array[0..MsbcFrameSamples - 1] of SmallInt;
begin
  while Receiver.PendingLength >= MsbcPacketLength do
  begin
    { Look for an H2 header followed by the mSBC sync word. }
    Start := 0;
    while (Start + MsbcPacketLength <= Receiver.PendingLength) and
      not ((Receiver.Pending[Start] = $01) and IsSequenceByte(Receiver.Pending[Start + 1]) and
      (Receiver.Pending[Start + 2] = MsbcSyncWord)) do
      Inc(Start);
    if Start + MsbcPacketLength > Receiver.PendingLength then
    begin
      { Keep what could still start a header. }
      Move(Receiver.Pending[Start], Receiver.Pending[0], Receiver.PendingLength - Start);
      Dec(Receiver.PendingLength, Start);
      Exit;
    end;
    if not DecodeMsbcFrame(Receiver.Decoder, @Receiver.Pending[Start + 2], MsbcFrameLength, @Samples[0]) then
      Inc(Receiver.Lost);
    Made := UpsampleSpeech(Receiver.Previous, @Samples[0], MsbcFrameSamples, SpeechOutputRate div 16000,
      @Receiver.Output[0], MaximumSpeechFrames);
    Inc(Receiver.Frames, Made);
    Sink(Context, @Receiver.Output[0], Made);
    Inc(Start, MsbcPacketLength);
    Move(Receiver.Pending[Start], Receiver.Pending[0], Receiver.PendingLength - Start);
    Dec(Receiver.PendingLength, Start);
  end;
end;

procedure ReceiveSpeech(var Receiver: TSpeechReceiver; Data: PByte; Length: LongWord; Sink: TSpeechSink;
  Context: Pointer);
var
  Part: LongWord;
begin
  if not Receiver.Wideband then
  begin
    ReceiveNarrowband(Receiver, Data, Length, Sink, Context);
    Exit;
  end;
  while Length > 0 do
  begin
    Part := SizeOf(Receiver.Pending) - Receiver.PendingLength;
    if Part > Length then
      Part := Length;
    Move(Data^, Receiver.Pending[Receiver.PendingLength], Part);
    Inc(Receiver.PendingLength, Part);
    Inc(Data, Part);
    Dec(Length, Part);
    DecodePending(Receiver, Sink, Context);
    if Receiver.PendingLength = SizeOf(Receiver.Pending) then
    begin
      { Nothing found in a whole buffer: start again. }
      Receiver.PendingLength := 0;
      Inc(Receiver.Lost);
    end;
  end;
end;

procedure StartSpeechSender(out Sender: TSpeechSender; Wideband: Boolean);
var
  Encoder: TSbcEncoder;
  Samples: array[0..MsbcFrameSamples - 1] of SmallInt;
begin
  ZeroMemory(@Sender, SizeOf(Sender));
  Sender.Wideband := Wideband;
  if Wideband then
  begin
    StartMsbcEncoder(Encoder);
    ZeroMemory(@Samples[0], SizeOf(Samples));
    EncodeSbcFrame(Encoder, @Samples[0], @Sender.Silence[0], SizeOf(Sender.Silence));
  end;
end;

procedure NextSpeechPacket(var Sender: TSpeechSender; Output: PByte; Length: LongWord);
var
  Index: Integer;
begin
  if Length = 0 then
    Exit;
  ZeroMemory(Output, Length);
  if not Sender.Wideband then
    Exit;
  { A continuous stream of 60-byte H2 packets, cut wherever the SCO
    packets end. }
  for Index := 0 to Length - 1 do
  begin
    if Sender.Offset = 0 then
    begin
      Sender.Packet[0] := $01;
      Sender.Packet[1] := MsbcSequenceByte(Sender.Sequence);
      Move(Sender.Silence[0], Sender.Packet[2], MsbcFrameLength);
      Sender.Packet[MsbcPacketLength - 1] := 0;
      Sender.Sequence := (Sender.Sequence + 1) and 3;
    end;
    Output[Index] := Sender.Packet[Sender.Offset];
    Sender.Offset := (Sender.Offset + 1) mod MsbcPacketLength;
  end;
end;

end.
