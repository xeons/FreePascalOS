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

{ L2CAP signalling, SDP, advertising data and A2DP's codec choice. }
unit BluetoothTest.Protocols;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestProtocols;

implementation

uses
  SysUtils,
  TestChecks,
  Bluetooth.Packets,
  Bluetooth.L2capSignals,
  Bluetooth.SdpElements,
  Bluetooth.SdpServer,
  Bluetooth.AdvertisingData,
  Bluetooth.SbcFrames,
  Bluetooth.A2dpCodec;

procedure TestSignals;
var
  Buffer: array[0..127] of Byte;
  Writer: TPacketWriter;
  Reader: TPacketReader;
  Signal: TSignal;
  Options: TConfigureOptions;
  Data: TByteArray;
  Count: Integer;
  Code: Byte;
  SignalLength: Word;
begin
  StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
  PutConnectionRequest(Writer, 1, $0011, $0040);
  PutConfigureRequest(Writer, 2, $0041, 1024);
  CheckBytes(@Buffer[0], Writer.Length, '02 01 0400 1100 4000 04 02 0800 4100 0000 01 02 0004',
    'L2CAP connection and configure requests');
  StartReader(Reader, @Buffer[0], Writer.Length);
  Count := 0;
  Code := 0;
  SignalLength := 0;
  while TakeSignal(Reader, Signal) do
  begin
    Inc(Count);
    Code := Signal.Code;
    SignalLength := Signal.Length;
  end;
  Check((Count = 2) and (Code = SignalConfigureRequest) and (SignalLength = 8),
    'two commands in one signalling frame');
  StartReader(Reader, @Buffer[0], Writer.Length - 1);
  TakeSignal(Reader, Signal);
  Check(not TakeSignal(Reader, Signal), 'a command cut short is not taken');

  { MTU 672, flush timeout, an unknown hint (ignored). }
  Data := HexToBytes('01 02 a002  02 02 ffff  85 01 00');
  ParseConfigureOptions(@Data[0], Length(Data), Options);
  Check(Options.WellFormed and Options.HasMtu and (Options.Mtu = 672) and not Options.HasUnknown,
    'configure options: MTU, flush timeout, a hint');
  Data := HexToBytes('01 02 a002  07 01 00');
  ParseConfigureOptions(@Data[0], Length(Data), Options);
  Check(Options.HasUnknown and (Options.UnknownType = 7), 'an unknown option that is not a hint is refused');
  Data := HexToBytes('04 09 03 00 00 00 00 00 00 00 00');
  ParseConfigureOptions(@Data[0], Length(Data), Options);
  Check(Options.HasRetransmission and (Options.Mode = 3), 'enhanced retransmission mode is seen');
  Data := HexToBytes('01 04 a002');
  ParseConfigureOptions(@Data[0], Length(Data), Options);
  Check(not Options.WellFormed, 'an option running past the end');

  StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
  PutInformationResponse(Writer, 7, InformationFixedChannels);
  CheckBytes(@Buffer[0], Writer.Length, '0b 07 0c00 0300 0000 0200000000000000', 'fixed channels answer');
  StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
  PutConnectionResponse(Writer, 3, $0042, $0071, ConnectionPending, ConnectionStatusAuthentication);
  CheckBytes(@Buffer[0], Writer.Length, '03 03 0800 4200 7100 0100 0100', 'pending connection response');
end;

procedure TestSdp;
var
  Buffer: array[0..1023] of Byte;
  Answer: array[0..1023] of Byte;
  Whole: array[0..1023] of Byte;
  Writer: TPacketWriter;
  Data: TByteArray;
  Transaction: Word;
  Lists, Continuation, Descriptor: PByte;
  ListsLength, DescriptorLength, AnswerLength, WholeLength: LongWord;
  ContinuationLength: Byte;
  Parts: Integer;
  Saved: array[0..15] of Byte;
  Text: string;
begin
  StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
  BuildSdpSearchAttributeRequest(Writer, 1, UuidHumanInterface, $0200, $0210, 1000, nil, 0);
  CheckBytes(@Buffer[0], Writer.Length, '06 0001 0011 360003 19 1124 03e8 360005 0a 0200 0210 00',
    'SDP search attribute request for HID');

  { A HID record with a 7-byte report descriptor. }
  Data := HexToBytes('07 0001 0019 0016 3514 3512 090206 350d 350b 0822 2507 05010902a101c0 00');
  Check(ParseSdpSearchAttributeResponse(@Data[0], Length(Data), Transaction, Lists, ListsLength, Continuation,
    ContinuationLength) and (ListsLength = 22) and (ContinuationLength = 0), 'SDP response parsed');
  Check(SdpListsHaveRecord(Lists, ListsLength), 'the response has a record');
  Check(FindSdpHidDescriptor(Lists, ListsLength, Descriptor, DescriptorLength) and (DescriptorLength = 7) and
    (Descriptor[0] = $05) and (Descriptor[6] = $C0), 'HID descriptor found in the record');
  Data := HexToBytes('07 0001 0019 0016 3514 3512 090206 350d 350b 0822 2507 05010902a1');
  Check(not ParseSdpSearchAttributeResponse(@Data[0], Length(Data), Transaction, Lists, ListsLength, Continuation,
    ContinuationLength), 'a cut-short response is refused');

  { Our A2DP source record, all attributes. }
  Data := HexToBytes('06 0002 000f 3503 19 110a 0400 3505 0a 0000ffff 00');
  AnswerLength := AnswerSdpRequest(@Data[0], Length(Data), @Answer[0], SizeOf(Answer));
  Check(ParseSdpSearchAttributeResponse(@Answer[0], AnswerLength, Transaction, Lists, ListsLength, Continuation,
    ContinuationLength) and (Transaction = 2) and (ContinuationLength = 0), 'our server answers a search');
  Text := BytesToHex(Lists, ListsLength);
  Check(Pos('09000136000319110a', Text) > 0, 'our record: audio source class');
  Check(Pos('090004', Text) > 0, 'our record: protocols (L2CAP, AVDTP)');
  Check(Pos('360006190019090103', Text) > 0, 'our record: AVDTP 1.3');
  Check(Pos('360006' + '19110d' + '090103', Text) > 0, 'our record: A2DP 1.3');
  WholeLength := ListsLength;
  Move(Lists^, Whole[0], ListsLength);

  { The same in parts of at most 16 bytes, with continuation states. }
  Parts := 0;
  FillChar(Saved, SizeOf(Saved), 0);
  ContinuationLength := 0;
  ListsLength := 0;
  Writer.Length := 0;
  repeat
    Data := HexToBytes('06 0003 0000 3503 19 110a 0010 3505 0a 0000ffff');
    SetLength(Data, Length(Data) + 1 + ContinuationLength);
    Data[Length(Data) - 1 - ContinuationLength] := ContinuationLength;
    if ContinuationLength > 0 then
      Move(Saved[0], Data[Length(Data) - ContinuationLength], ContinuationLength);
    Data[3] := 0;
    Data[4] := Length(Data) - 5;
    AnswerLength := AnswerSdpRequest(@Data[0], Length(Data), @Answer[0], SizeOf(Answer));
    if not ParseSdpSearchAttributeResponse(@Answer[0], AnswerLength, Transaction, Lists, ListsLength, Continuation,
      ContinuationLength) or (ListsLength > 16) then
      Break;
    Move(Lists^, Buffer[Writer.Length], ListsLength);
    Inc(Writer.Length, ListsLength);
    if ContinuationLength > 0 then
      Move(Continuation^, Saved[0], ContinuationLength);
    Inc(Parts);
  until (ContinuationLength = 0) or (Parts > 64);
  Check((Writer.Length = WholeLength) and CompareMem(@Buffer[0], @Whole[0], WholeLength) and (Parts > 2),
    Format('the record in %d parts of 16 bytes is the same', [Parts]));

  Data := HexToBytes('06 0004 000f 3503 19 1124 0400 3505 0a 0000ffff 00');
  AnswerLength := AnswerSdpRequest(@Data[0], Length(Data), @Answer[0], SizeOf(Answer));
  Check(ParseSdpSearchAttributeResponse(@Answer[0], AnswerLength, Transaction, Lists, ListsLength, Continuation,
    ContinuationLength) and not SdpListsHaveRecord(Lists, ListsLength), 'no record for a HID search');
  Data := HexToBytes('02 0005 0008 3503 19 110a 0005 00');
  AnswerLength := AnswerSdpRequest(@Data[0], Length(Data), @Answer[0], SizeOf(Answer));
  CheckBytes(@Answer[0], AnswerLength, '03 0005 0009 0001 0001 00010001 00', 'service search finds our record');
end;

procedure TestAdvertising;
var
  Data: TByteArray;
  Info: TAdvertisedInfo;
begin
  { Flags, the HID service, appearance mouse (03C2h), a complete name. }
  Data := HexToBytes('020106 03031218 0319c203 0c094d58204d61737465722033');
  ParseAdvertisingData(@Data[0], Length(Data), Info);
  Check(Info.HasFlags and (Info.Flags = 6) and Info.OffersHid and Info.HasAppearance and (Info.Appearance = $03C2) and
    Info.CompleteName and (StrPas(@Info.Name[0]) = 'MX Master 3'), 'LE advertising: mouse ''MX Master 3''');
  { EIR: a short name, class of device headphones, A2DP sink. }
  Data := HexToBytes('0408574831 040d040424 03030b11 00');
  ParseAdvertisingData(@Data[0], Length(Data), Info);
  Check(Info.HasName and not Info.CompleteName and (StrPas(@Info.Name[0]) = 'WH1') and Info.HasClassOfDevice and
    (Info.ClassOfDevice = $240404) and Info.OffersAudio, 'EIR: headphones ''WH1''');
  Data := HexToBytes('0409414243 ff09');
  ParseAdvertisingData(@Data[0], Length(Data), Info);
  Check(Info.HasName and (StrPas(@Info.Name[0]) = 'ABC'), 'an entry running past the end ends the list');
  Data := HexToBytes('0109');
  ParseAdvertisingData(@Data[0], Length(Data), Info);
  Check(not Info.HasName, 'an empty name');
end;

procedure TestA2dp;
var
  Capability, Chosen: TSbcCodecBytes;
  Configuration: TSbcConfiguration;
  Data: TByteArray;
  Points: array[0..7] of TStreamEndPoint;
  Count: Integer;
  Buffer: array[0..63] of Byte;
  Writer: TPacketWriter;
begin
  Data := HexToBytes('0408 0808 0e04');
  Count := ParseStreamEndPoints(@Data[0], Length(Data), Points);
  Check((Count = 3) and (Points[0].Identifier = 1) and Points[0].IsSink and not Points[0].InUse and
    (Points[1].Identifier = 2) and (Points[2].Identifier = 3) and Points[2].InUse and not Points[2].IsSink,
    'AVDTP stream end points');
  Data := HexToBytes('0100 0806 00 07 00 00 00 00 0706 0000 ffff0235');
  Check(FindSbcCapability(@Data[0], Length(Data), Capability) and (Capability[0] = $FF) and (Capability[3] = $35),
    'SBC capability found after others');
  Check(ChooseSbcConfiguration(Capability, Configuration, Chosen) and (Chosen[0] = $11) and (Chosen[1] = $15) and
    (Chosen[2] = 2) and (Chosen[3] = 53) and (Configuration.Bitpool = 53) and (Configuration.Blocks = 16) and
    (Configuration.Subbands = 8) and (Configuration.ChannelMode = SbcModeJointStereo),
    Format('SBC choice for a full sink: %s', [BytesToHex(@Chosen[0], 4)]));
  Capability[0] := $2F;
  Check(not ChooseSbcConfiguration(Capability, Configuration, Chosen), 'a sink without 48 kHz is refused');
  Capability[0] := $12;
  Capability[1] := $FF;
  Capability[2] := 2;
  Capability[3] := 250;
  Check(ChooseSbcConfiguration(Capability, Configuration, Chosen) and (Chosen[0] = $12) and
    (Configuration.Bitpool = 53), 'stereo when there is no joint stereo; bitpool kept at 53');
  Capability[0] := $14;
  Capability[3] := 64;
  Check(ChooseSbcConfiguration(Capability, Configuration, Chosen) and (Configuration.Bitpool <= 64) and
    SbcConfigurationValid(Configuration), Format('dual channel bitpool %d', [Configuration.Bitpool]));
  Chosen[0] := $11;
  Chosen[1] := $15;
  Chosen[2] := 2;
  Chosen[3] := 35;
  Check(ReadSbcConfiguration(Chosen, Configuration) and (Configuration.Bitpool = 35), 'a sink''s configuration');
  Chosen[0] := $21;
  Check(not ReadSbcConfiguration(Chosen, Configuration), 'a 44.1 kHz configuration is refused');
  Check(FramesPerPacket(895, 119) = 7, 'seven 119-byte frames in an 895-byte MTU');
  Check(FramesPerPacket(4096, 119) = 15, 'at most 15 frames a packet');
  StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
  PutMediaHeader(Writer, $1234, 896, 7);
  CheckBytes(@Buffer[0], Writer.Length, '80 60 1234 00000380 00000001 07', 'RTP and SBC media headers');
end;

procedure TestProtocols;
begin
  TestSignals;
  TestSdp;
  TestAdvertising;
  TestA2dp;
end;

end.
