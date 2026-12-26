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

{ Voice links: RFCOMM frames, the hands-free AT dialogue, Linux's eSCO
  parameter tables and commands, btusb's alternate settings, SCO
  reassembly and transmit frames, mSBC and the speech stream. Expected
  values come from the specifications and Linux's tables. }
unit BluetoothTest.Sco;

{$mode objfpc}
{$H+}

interface

procedure TestVoiceLinks;

implementation

uses
  SysUtils,
  Math,
  TestChecks,
  Bluetooth.RfcommFrames,
  Bluetooth.HandsFreeAt,
  Bluetooth.ScoRules,
  Bluetooth.SbcFrames,
  Bluetooth.Sbc,
  Bluetooth.MsbcDecoder,
  Bluetooth.SpeechStream,
  Bluetooth.SdpElements,
  Bluetooth.SdpServer,
  Drivers.BluetoothUsbIsochronous;

function OutputText(const Output: TAtOutput): string;
begin
  SetString(Result, PChar(@Output.Text[0]), Output.Length);
end;

procedure TestRfcomm;
var
  Data: TByteArray;
  Frame: array[0..63] of Byte;
  Length: LongWord;
  Parsed: TRfcommFrame;
  Parameters: TRfcommParameters;
  Command: TRfcommCommand;
  Payload: array[0..15] of Byte;
begin
  Data := HexToBytes('033f01');
  Check(RfcommFcs(@Data[0], 3) = $1C, 'FCS of SABM on DLCI 0 is 1Ch (TS 07.10 example)');
  Data := HexToBytes('037301');
  Check(RfcommFcs(@Data[0], 3) = $D7, 'FCS of UA on DLCI 0 is D7h');
  Length := BuildRfcommFrame(@Frame[0], 0, True, RfcommSabm, True, False, 0, nil, 0);
  CheckBytes(@Frame[0], Length, '033f011c', 'SABM on DLCI 0');
  Check((RfcommDlci(1, True) = 2) and (RfcommDlci(1, False) = 3), 'DLCI direction bit (__dlci)');
  Data := HexToBytes('4142');
  Length := BuildRfcommFrame(@Frame[0], 2, True, RfcommUih, True, True, 5, @Data[0], 2);
  CheckBytes(@Frame[0], Length - 1, '0bff05054142', 'UIH with credits: address, control with P/F, length, credits');
  Check(Frame[Length - 1] = RfcommFcs(@Frame[0], 2), 'UIH FCS over address and control only');
  Check(ParseRfcommFrame(@Frame[0], Length, True, Parsed) and (Parsed.Dlci = 2) and (Parsed.Credits = 5) and
    (Parsed.Length = 2) and (Parsed.Data[0] = $41), 'UIH with credits parses');
  Frame[Length - 1] := Frame[Length - 1] xor 1;
  Check(not ParseRfcommFrame(@Frame[0], Length, True, Parsed), 'a wrong FCS is refused');
  Parameters.Dlci := 2;
  Parameters.FlowControl := RfcommCreditsRequest;
  Parameters.Priority := 7;
  Parameters.MaximumFrame := 667;
  Parameters.Credits := 7;
  BuildRfcommParameters(Parameters, @Payload[0]);
  Length := BuildRfcommCommand(@Frame[0], RfcommParameterNegotiation, True, @Payload[0], 8);
  CheckBytes(@Frame[0], Length, '8311' + '02f007009b020007', 'PN command (type 83h, length 8)');
  Check(ParseRfcommCommand(@Frame[0], Length, Command) and (Command.CommandType = RfcommParameterNegotiation) and
    Command.IsCommand and ParseRfcommParameters(Command.Data, Command.Length, Parameters) and
    (Parameters.MaximumFrame = 667) and (Parameters.Credits = 7), 'PN parses back');
end;

procedure SendLine(var State: TAgState; const Line: string; out Output: TAtOutput);
begin
  HandleAtLine(State, PChar(Line), System.Length(Line), Output);
end;

procedure TestAtDialogue;
var
  State: TAgState;
  Output: TAtOutput;
begin
  StartAgState(State, True);
  SendLine(State, 'AT+BRSF=959', Output);
  Check(OutputText(Output) = #13#10'+BRSF: 512'#13#10#13#10'OK'#13#10, 'AT+BRSF: our features (codec negotiation)');
  Check(CodecNegotiationUsed(State), 'both sides negotiate codecs');
  SendLine(State, 'AT+BAC=1,2', Output);
  Check(OutputText(Output) = #13#10'OK'#13#10, 'AT+BAC answered OK');
  SendLine(State, 'AT+CIND=?', Output);
  Check(Pos('("service",(0,1)),("call",(0,1)),("callsetup",(0-3))', OutputText(Output)) > 0,
    'AT+CIND=? lists the indicators in HFP order');
  SendLine(State, 'AT+CIND?', Output);
  Check(Pos('+CIND: 1,0,0,0,5,0,5', OutputText(Output)) > 0, 'AT+CIND? values');
  SendLine(State, 'AT+CMER=3,0,0,1', Output);
  Check(((Output.Actions and AtActionServiceLevelUp) <> 0) and State.IndicatorsOn,
    'AT+CMER: service level connection up');
  Check(PreferredCodec(State) = CodecMsbc, 'mSBC chosen when both have it');
  ProposeCodec(State, CodecMsbc, Output);
  Check(OutputText(Output) = #13#10'+BCS: 2'#13#10, '+BCS: 2 proposed');
  SendLine(State, 'AT+BCS=2', Output);
  Check(((Output.Actions and AtActionCodecConfirmed) <> 0) and (State.SelectedCodec = CodecMsbc),
    'AT+BCS=2 confirms mSBC');
  SendLine(State, 'AT+NREC=0', Output);
  Check(OutputText(Output) = #13#10'ERROR'#13#10, 'AT+NREC refused (no echo cancelling)');
  SendLine(State, 'AT+VGM=9', Output);
  Check(State.MicrophoneGain = 9, 'AT+VGM taken');
  StartAgState(State, False);
  SendLine(State, 'AT+BRSF=959', Output);
  Check(Pos('+BRSF: 0', OutputText(Output)) > 0, 'without wideband speech no codec negotiation');
  SendLine(State, 'AT+BAC=1,2', Output);
  Check(PreferredCodec(State) = CodecCvsd, 'CVSD then');
end;

function ParametersText(Attempt: TScoAttempt): string;
var
  Parameters: TScoParameters;
begin
  Result := '';
  while NextScoParameters(Attempt, Parameters) do
    Result := Result + IntToHex(Parameters.PacketType, 3) + '/' + IntToHex(Parameters.MaximumLatency, 4) + '/' +
      IntToHex(Parameters.Retransmission, 2) + ' ';
  Result := Trim(Result);
end;

procedure TestScoRules;
var
  Features, Remote: TByteArray;
  Attempt: TScoAttempt;
  Parameters: TScoParameters;
  Command: array[0..63] of Byte;
  Address: TByteArray;
begin
  Features := HexToBytes('bffe0ffedbff7b87');
  Check(LocalEscoTypes(@Features[0]) = $03FF, 'esco_type of an AX210-like controller');
  Remote := HexToBytes('bffe8ffed8bf7b87');
  StartScoAttempt(Attempt, ScoCodecCvsd, @Remote[0]);
  Check(ParametersText(Attempt) = '380/000A/01 380/0007/01 3C8/0007/01 3C4/FFFF/01 3C1/FFFF/01',
    'CVSD with an EDR eSCO remote: S3, S2, S1, D1, D0');
  Remote[5] := Remote[5] and not $20;
  StartScoAttempt(Attempt, ScoCodecCvsd, @Remote[0]);
  Check(ParametersText(Attempt) = '3C8/0007/01 3C4/FFFF/01 3C1/FFFF/01', 'no 2-EV3: S3 and S2 skipped');
  Remote[3] := Remote[3] and not $80;
  StartScoAttempt(Attempt, ScoCodecCvsd, @Remote[0]);
  Check(ParametersText(Attempt) = '3C4/FFFF/FF 3C1/FFFF/FF', 'no eSCO: SCO D1, D0');
  Remote := HexToBytes('bffe8ffed8bf7b87');
  StartScoAttempt(Attempt, ScoCodecTransparent, @Remote[0]);
  Check(ParametersText(Attempt) = '380/000D/02 3C8/0008/02', 'mSBC: T2, T1');
  Remote[5] := Remote[5] and not $20;
  StartScoAttempt(Attempt, ScoCodecTransparent, @Remote[0]);
  Check(ParametersText(Attempt) = '3C8/0008/02', 'mSBC without 2-EV3: T1');
  Check(IsScoRetryStatus($1A) and IsScoRetryStatus($10) and not IsScoRetryStatus($05),
    'retried after Unsupported Remote Feature, not after an authentication failure');
  Remote := HexToBytes('bffe8ffed8bf7b87');
  StartScoAttempt(Attempt, ScoCodecCvsd, @Remote[0]);
  NextScoParameters(Attempt, Parameters);
  BuildSetupSynchronous($0001, VoiceSettingCvsd, Parameters, @Command[0]);
  CheckBytes(@Command[0], SetupSynchronousLength, '0100401f0000401f00000a0060000180' + '03',
    'Setup Synchronous Connection, CVSD S3');
  StartScoAttempt(Attempt, ScoCodecTransparent, @Remote[0]);
  NextScoParameters(Attempt, Parameters);
  BuildEnhancedSetupSynchronous($0001, ScoCodecTransparent, Parameters, @Command[0]);
  CheckBytes(@Command[0], EnhancedSetupSynchronousLength,
    '0100401f0000401f0000' + '0300000000' + '0300000000' + '3c003c00' + '401f0000401f0000' + '0300000000' +
    '0300000000' + '10001000' + '0202' + '0000' + '0000' + '0101' + '0d00' + '8003' + '02',
    'Enhanced Setup, transparent T2');
  BuildEnhancedSetupSynchronous($0001, ScoCodecCvsd, Parameters, @Command[0]);
  CheckBytes(@Command[10], 5, '0200000000', 'Enhanced Setup, CVSD in the air');
  CheckBytes(@Command[24], 4, '803e0000', 'CVSD host bandwidth 16000');
  CheckBytes(@Command[32], 5, '0400000000', 'linear PCM to the host');
  Check((Command[52] = 16) and (Command[53] = 16), 'transport unit 16 bits');
  Check(IncomingPacketType(LinkTypeEsco, @Features[0]) = $003F, 'eSCO request accepted with esco_type & ~EDR');
  Check(IncomingPacketType(LinkTypeSco, @Features[0]) = $03C7, 'SCO request: SCO and EDR bits of esco_type');
  Address := HexToBytes('112233445566');
  BuildAcceptSynchronous(@Address[0], $003F, VoiceSettingCvsd, @Command[0]);
  CheckBytes(@Command[0], AcceptSynchronousLength, '112233445566401f0000401f0000ffff6000ff3f00',
    'Accept Synchronous Connection, CVSD');
  BuildAcceptSynchronous(@Address[0], $003F, VoiceSettingTransparent, @Command[0]);
  CheckBytes(@Command[14], 5, '0d00030002', 'accept transparent: latency 0Dh without the 2-EV3 bit, retransmit 2');
end;

function MakeConfiguration: TByteArray;
var
  Hex: string;
  Alternate: Integer;
const
  Sizes: array[0..6] of Integer = (0, 9, 17, 25, 33, 49, 63);
begin
  Hex := '09022000020100a032' + '090400000300e00101' + '07058103100001' + '07058202400000' + '07050202400000';
  for Alternate := 0 to 6 do
    Hex := Hex + '090401' + IntToHex(Alternate, 2) + '0200e00101' + '070583' + '01' +
      LowerCase(IntToHex(Sizes[Alternate], 2)) + '0001' + '070503' + '01' + LowerCase(IntToHex(Sizes[Alternate], 2)) +
      '0001';
  Result := HexToBytes(Hex);
end;

var
  Delivered: string;

procedure Deliver(Context: Pointer; Packet: PByte; Length: LongWord);
begin
  Delivered := Delivered + IntToStr(Length) + ' ';
end;

procedure TestUsbIsochronous;
var
  Configuration, Stream: TByteArray;
  Endpoints: TScoEndpoints;
  Toggle: Boolean;
  Frames: TScoFrames;
  Reassembly: TScoReassembly;
  Handles: TScoHandles;
  Index: Integer;
  Text: string;
begin
  Check(ScoAlternateFor(1, AirModeCvsd, $0060, True, True, 64, False) = 2, 'one CVSD link, 16-bit: alternate 2');
  Check(ScoAlternateFor(2, AirModeCvsd, $0060, True, True, 64, False) = 4, 'two: alternate 4');
  Check(ScoAlternateFor(4, AirModeCvsd, $0060, True, True, 64, False) = 5, 'three or more: alternate 5');
  Check(ScoAlternateFor(1, AirModeCvsd, $0040, True, True, 64, False) = 1, '8-bit samples: the link count');
  Check(ScoAlternateFor(1, AirModeTransparent, $0003, True, True, 64, False) = 6, 'transparent: alternate 6');
  Check(ScoAlternateFor(1, AirModeTransparent, $0003, False, True, 72, False) = 1,
    'no alternate 6: 1 (alternate 3 only for Realtek)');
  Check(ScoAlternateFor(1, AirModeTransparent, $0003, False, True, 72, True) = 3, 'alternate 3 with the flag');
  Check(ScoAlternateFor(1, 0, $0060, True, True, 64, False) = 0, 'a link left after another went: alternate 0');
  Check(ScoAlternateFor(0, AirModeCvsd, $0060, True, True, 64, False) = 0, 'no links: alternate 0');
  Configuration := MakeConfiguration;
  Check(HasScoAlternate(@Configuration[0], Length(Configuration), 1, 6) and
    not HasScoAlternate(@Configuration[0], Length(Configuration), 1, 7), 'alternate 6 found, 7 not');
  Check(FindScoEndpoints(@Configuration[0], Length(Configuration), 1, 2, Endpoints) and
    (Endpoints.InAddress = $83) and (Endpoints.InRawPacket = 17) and (Endpoints.OutAddress = $03) and
    (Endpoints.OutRawPacket = 17) and (Endpoints.InInterval = 1), 'alternate 2: 83h and 03h of 17 bytes');
  Toggle := False;
  PlanScoFrames(True, Toggle, 63, 63, Frames);
  Check((Frames.Count = 7) and (Frames.Lengths[5] = 0) and (Frames.Lengths[6] = 63) and Toggle,
    'alternate 6: six empty frames, then the packet');
  PlanScoFrames(True, Toggle, 63, 63, Frames);
  Check((Frames.Count = 8) and (Frames.Lengths[7] = 63) and not Toggle, 'then seven');
  PlanScoFrames(False, Toggle, 51, 17, Frames);
  Check((Frames.Count = 3) and (Frames.Lengths[2] = 17), 'CVSD: three frames of 17');
  PlanScoFrames(False, Toggle, 52, 17, Frames);
  Check((Frames.Count = 4) and (Frames.Lengths[3] = 1), 'and the rest in a fourth');
  ResetScoReassembly(Reassembly);
  Handles.Count := 1;
  Handles.Handles[0] := $0002;
  SetLength(Stream, 51);
  Stream[0] := $02;
  Stream[1] := $30;
  Stream[2] := 48;
  Delivered := '';
  for Index := 0 to 2 do
    FeedScoReassembly(Reassembly, Handles, @Stream[Index * 17], 17, @Deliver, nil);
  Check(Delivered = '51 ', 'a packet from three frames (status flags in the handle ignored)');
  Stream[0] := $05;
  Delivered := '';
  Check(not FeedScoReassembly(Reassembly, Handles, @Stream[0], 17, @Deliver, nil) and (Delivered = ''),
    'a header of no link is dropped');
  Stream[0] := $02;
  FeedScoReassembly(Reassembly, Handles, @Stream[0], 17, @Deliver, nil);
  FeedScoReassembly(Reassembly, Handles, @Stream[17], 17, @Deliver, nil);
  FeedScoReassembly(Reassembly, Handles, @Stream[34], 17, @Deliver, nil);
  Text := Delivered;
  Check(Text = '51 ', 'and the next good packet comes through');
end;

procedure TestMsbc;
var
  Encoder: TSbcEncoder;
  Decoder: TMsbcDecoder;
  Input, Output: array of SmallInt;
  Frame: array[0..63] of Byte;
  FrameCount, Index, Delay, BestDelay: Integer;
  Length: LongWord;
  Signal, Noise, Best, Correlation: Double;
  AllDecoded: Boolean;
begin
  FrameCount := 40;
  SetLength(Input, FrameCount * MsbcFrameSamples);
  SetLength(Output, FrameCount * MsbcFrameSamples);
  for Index := 0 to High(Input) do
    Input[Index] := Round(8000 * Sin(2 * Pi * 1000 * Index / 16000) + 3000 * Sin(2 * Pi * 2700 * Index / 16000));
  StartMsbcEncoder(Encoder);
  StartMsbcDecoder(Decoder);
  AllDecoded := True;
  for Index := 0 to FrameCount - 1 do
  begin
    Length := EncodeSbcFrame(Encoder, @Input[Index * MsbcFrameSamples], @Frame[0], SizeOf(Frame));
    if Index = 0 then
    begin
      Check(Length = MsbcFrameLength, 'mSBC frames are 57 bytes');
      Check((Frame[0] = $AD) and (Frame[1] = 0) and (Frame[2] = 0), 'mSBC header AD 00 00');
    end;
    AllDecoded := AllDecoded and DecodeMsbcFrame(Decoder, @Frame[0], Length, @Output[Index * MsbcFrameSamples]);
  end;
  Check(AllDecoded, 'every mSBC frame decodes (CRC over the reserved bytes)');
  BestDelay := 0;
  Best := -1;
  for Delay := 0 to 200 do
  begin
    Correlation := 0;
    for Index := 600 to 4000 do
      Correlation := Correlation + Input[Index] * Double(Output[Index + Delay]);
    if Correlation > Best then
    begin
      Best := Correlation;
      BestDelay := Delay;
    end;
  end;
  Signal := 0;
  Noise := 0;
  for Index := 600 to 4000 do
  begin
    Signal := Signal + Sqr(Double(Input[Index]));
    Noise := Noise + Sqr(Double(Input[Index]) - Output[Index + BestDelay]);
  end;
  Check(10 * Log10(Signal / Max(Noise, 1)) > 25, Format('mSBC round trip: %.1f dB SNR at delay %d',
    [10 * Log10(Signal / Max(Noise, 1)), BestDelay]));
  Frame[5] := Frame[5] xor $10;
  Check(not DecodeMsbcFrame(Decoder, @Frame[0], MsbcFrameLength, @Output[0]), 'a damaged scale factor fails the CRC');
end;

var
  SinkFrames: LongWord;

procedure CountFrames(Context: Pointer; Frames: PSmallInt; Count: LongWord);
begin
  Inc(SinkFrames, Count);
end;

procedure TestSpeechStream;
var
  Sender: TSpeechSender;
  Receiver: TSpeechReceiver;
  Stream: array[0..4 * MsbcPacketLength - 1] of Byte;
  Samples: array[0..1] of SmallInt;
  Output: array[0..23] of SmallInt;
  Previous: LongInt;
  Index: Integer;
begin
  StartSpeechSender(Sender, True);
  NextSpeechPacket(Sender, @Stream[0], 24);
  NextSpeechPacket(Sender, @Stream[24], SizeOf(Stream) - 24);
  Check((Stream[0] = $01) and (Stream[1] = $08) and (Stream[2] = $AD) and (Stream[60] = $01) and
    (Stream[61] = $38) and (Stream[121] = $C8) and (Stream[181] = $F8), 'H2 headers 08, 38, C8, F8 across cuts');
  StartSpeechReceiver(Receiver, True);
  SinkFrames := 0;
  for Index := 0 to 9 do
    ReceiveSpeech(Receiver, @Stream[Index * 24], 24, @CountFrames, nil);
  Check(SinkFrames = 4 * MsbcFrameSamples * 3, 'four mSBC packets in 24-byte pieces: 1440 frames at 48 kHz');
  StartSpeechReceiver(Receiver, False);
  SinkFrames := 0;
  ReceiveSpeech(Receiver, @Stream[0], 48, @CountFrames, nil);
  Check(SinkFrames = 24 * 6, 'CVSD: 24 samples at 8 kHz, 144 frames at 48 kHz');
  Samples[0] := 0;
  Samples[1] := 600;
  Previous := 0;
  Check(UpsampleSpeech(Previous, @Samples[0], 2, 6, @Output[0], 12) = 12, 'twelve frames');
  Check((Output[10] = 0) and (Output[12] = 100) and (Output[22] = 600) and (Output[23] = 600),
    'linear steps from the last sample, both channels');
end;

procedure TestGatewayRecord;
var
  Request: TByteArray;
  Answer: array[0..1023] of Byte;
  AnswerLength: LongWord;
  Transaction: Word;
  Lists, Continuation: PByte;
  ListsLength: LongWord;
  ContinuationLength: Byte;
  Channel: Byte;
  Features: Word;
begin
  SetSdpGatewayFeatures(GatewayFeatureWidebandSpeech);
  Request := HexToBytes('06 0001 000f 3503 19 111f 0400 3505 0a 0000ffff 00');
  AnswerLength := AnswerSdpRequest(@Request[0], Length(Request), @Answer[0], SizeOf(Answer));
  Check(ParseSdpSearchAttributeResponse(@Answer[0], AnswerLength, Transaction, Lists, ListsLength, Continuation,
    ContinuationLength) and FindSdpRfcommChannel(Lists, ListsLength, Channel, Features) and
    (Channel = HandsFreeGatewayChannel) and (Features = $0020), 'our gateway record: RFCOMM channel 1, wideband speech');
  Check(Pos('090009' + '360009' + '360006' + '19111e' + '090107', BytesToHex(Lists, ListsLength)) > 0,
    'our gateway record: HFP 1.7');
  Check(Pos('090001' + '360006' + '19111f' + '191203', BytesToHex(Lists, ListsLength)) > 0,
    'our gateway record: classes 111Fh and 1203h');
  Request := HexToBytes('02 0002 0008 3503 19 1002 0005 00');
  AnswerLength := AnswerSdpRequest(@Request[0], Length(Request), @Answer[0], SizeOf(Answer));
  CheckBytes(@Answer[0], AnswerLength, '03 0002 0011 0003 0003 00010001 00010002 00010003 00',
    'a browse search finds the three records (source, gateway, remote control target)');
end;

procedure TestVoiceLinks;
begin
  TestGatewayRecord;
  TestRfcomm;
  TestAtDialogue;
  TestScoRules;
  TestUsbIsochronous;
  TestMsbc;
  TestSpeechStream;
end;

end.
