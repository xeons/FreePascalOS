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
  The Bluetooth service's profiles against a modelled remote: each
  profile sends on a TModelChannel (what it sent is kept, frame by
  frame) and the test plays the headset, keyboard or mouse: SDP (our
  records answered, a HID descriptor and an RFCOMM channel found in a
  remote's answer cut in two by continuation), AVDTP as initiator
  (discover, get capabilities, set configuration, open, the media
  channel handed off, start and suspend) and as acceptor, AVRCP (unit
  info, pass through to consumer usages, capabilities, notifications),
  the hands-free AT sequence to a bound mSBC voice link and the CVSD
  fallback, the headset profile, GATT discovery and HOGP's report map
  to the input device, numbered input reports, the keyboard lights
  written back, the battery level; and the service's restart: a
  stream restored from the kernel's configuration goes on.
}
unit BluetoothTest.Profiles;

{$mode objfpc}
{$H+}

interface

procedure TestServiceProfiles;

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  PendingBluetoothAbi,
  Bluetooth.Packets,
  Bluetooth.SbcFrames,
  Bluetooth.A2dpCodec,
  Bluetooth.SdpElements,
  Bluetooth.SdpServer,
  Bluetooth.HandsFreeAt,
  BluetoothService.Links,
  BluetoothService.Sdp,
  BluetoothService.Avdtp,
  BluetoothService.Avrcp,
  BluetoothService.HandsFree,
  BluetoothService.Gatt;

type
  PBytes = ^TBytes;

  TModelChannel = class(TBluetoothChannel)
  public
    Sent: TList;
    constructor Create;
    destructor Destroy; override;
    function Send(Data: PByte; Length: LongWord): Boolean; override;
    function Count: Integer;
    function Frame(Index: Integer): TBytes;
    function Last: TBytes;
    function LastText: string;
    procedure Clear;
  end;

  TModelHid = class(THidSink)
  public
    Made: Boolean;
    Name: string;
    Bus: Word;
    Vendor, Product: LongWord;
    Descriptor: TBytes;
    Reports: TStringList;
    constructor Create;
    destructor Destroy; override;
    function Make(const DeviceName: string; DeviceBus: Word; DeviceVendor, DeviceProduct, Version: LongWord;
      const Map: TBytes): LongInt; override;
    function Input(Data: PByte; Length: LongWord): Boolean; override;
  end;

  { What the profiles ask of the kernel. }
  TKernelModel = class
  public
    OpenMediaAsked: Integer;
    Handed: Boolean;
    HandedConfiguration: TAbiA2dpConfiguration;
    Streaming: Boolean;
    StreamingCalls: Integer;
    BoundFlags, BoundCodec: LongWord;
    VoiceAsked: Integer;
    VoiceCodec: LongWord;
    VoiceDropped: Integer;
    Battery: Integer;
    procedure OpenMedia;
    procedure MediaReady(const Configuration: TAbiA2dpConfiguration);
    procedure StreamingChanged(Value: Boolean);
    procedure Bind(Flags, Codec: LongWord);
    procedure ConnectVoice(Flags, Codec: LongWord);
    procedure DropVoice;
    procedure BatteryChanged(Level: Byte);
  end;

function HexOf(const Data: TBytes): string;
begin
  if Length(Data) = 0 then
    Exit('');
  Result := UpperCase(BytesToHex(@Data[0], Length(Data)));
end;

procedure CheckHex(const Actual, Expected, Name: string);
begin
  Check(Actual = Expected, Name);
  if Actual <> Expected then
    WriteLn('     got ', Actual, ', wanted ', Expected);
end;

function Bytes(const Values: array of Byte): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Values));
  for Index := 0 to High(Values) do
    Result[Index] := Values[Index];
end;

constructor TModelChannel.Create;
begin
  inherited Create;
  Sent := TList.Create;
  SendMtu := 672;
end;

destructor TModelChannel.Destroy;
begin
  Clear;
  Sent.Free;
  inherited Destroy;
end;

function TModelChannel.Send(Data: PByte; Length: LongWord): Boolean;
var
  Copy: PBytes;
begin
  New(Copy);
  SetLength(Copy^, Length);
  if Length > 0 then
    Move(Data^, Copy^[0], Length);
  Sent.Add(Copy);
  Result := True;
end;

function TModelChannel.Count: Integer;
begin
  Result := Sent.Count;
end;

function TModelChannel.Frame(Index: Integer): TBytes;
begin
  Result := PBytes(Sent[Index])^;
end;

function TModelChannel.Last: TBytes;
begin
  if Sent.Count = 0 then
    Exit(nil);
  Result := Frame(Sent.Count - 1);
end;

function TModelChannel.LastText: string;
var
  Data: TBytes;
begin
  Data := Last;
  SetString(Result, PChar(@Data[0]), Length(Data));
end;

procedure TModelChannel.Clear;
var
  Index: Integer;
begin
  for Index := 0 to Sent.Count - 1 do
    Dispose(PBytes(Sent[Index]));
  Sent.Clear;
end;

constructor TModelHid.Create;
begin
  inherited Create;
  Reports := TStringList.Create;
end;

destructor TModelHid.Destroy;
begin
  Reports.Free;
  inherited Destroy;
end;

function TModelHid.Make(const DeviceName: string; DeviceBus: Word; DeviceVendor, DeviceProduct, Version: LongWord;
  const Map: TBytes): LongInt;
begin
  Made := True;
  Name := DeviceName;
  Bus := DeviceBus;
  Vendor := DeviceVendor;
  Product := DeviceProduct;
  Descriptor := Copy(Map);
  Result := 0;
end;

function TModelHid.Input(Data: PByte; Length: LongWord): Boolean;
begin
  Reports.Add(UpperCase(BytesToHex(Data, Length)));
  Result := True;
end;

procedure TKernelModel.OpenMedia;
begin
  Inc(OpenMediaAsked);
end;

procedure TKernelModel.MediaReady(const Configuration: TAbiA2dpConfiguration);
begin
  Handed := True;
  HandedConfiguration := Configuration;
end;

procedure TKernelModel.StreamingChanged(Value: Boolean);
begin
  Streaming := Value;
  Inc(StreamingCalls);
end;

procedure TKernelModel.Bind(Flags, Codec: LongWord);
begin
  BoundFlags := Flags;
  BoundCodec := Codec;
end;

procedure TKernelModel.ConnectVoice(Flags, Codec: LongWord);
begin
  Inc(VoiceAsked);
  VoiceCodec := Codec;
end;

procedure TKernelModel.DropVoice;
begin
  Inc(VoiceDropped);
end;

procedure TKernelModel.BatteryChanged(Level: Byte);
begin
  Battery := Level;
end;

{ --- SDP ------------------------------------------------------------------ }

procedure TestSdp;
var
  Request, Answer, Part1, Part2: TBytes;
  Writer: TPacketWriter;
  Buffer: array[0..127] of Byte;
  Remote: TModelChannel;
  Client: TSdpClient;
  Lists: TBytes;
  Descriptor: TBytes;
  Channel: Byte;
  Features: Word;
  Sequence, Inner, RecordStart, Outer: LongWord;
  ListWriter: TPacketWriter;
  ListBuffer: array[0..255] of Byte;
  Half: Integer;
  Text: string;
begin
  { Our server: a search for the AVRCP target (110Ch), all attributes. }
  StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
  BuildSdpSearchAttributeRequest(Writer, 7, $110C, $0000, $FFFF, 1000, nil, 0);
  SetLength(Request, Writer.Length);
  Move(Buffer[0], Request[0], Writer.Length);
  Answer := AnswerSdp(@Request[0], Length(Request), 672);
  Check((Length(Answer) > 7) and (Answer[0] = SdpServiceSearchAttributeResponse) and (Answer[2] = 7),
    'our SDP server answers a search for the AVRCP target');
  Text := HexOf(Answer);
  Check(Pos('360006190017090104', Text) > 0, 'the target record: AVCTP 1.4 on its protocol list');
  Check(Pos('360006190100090017', Text) > 0, 'the target record: L2CAP PSM 23');
  Check(Pos('19110E090106', Text) > 0, 'the target record: AVRCP 1.6 in the profile list');
  Check(Pos('0903110' + '9001F', Text) > 0, 'the target record: categories 1 to 4 and player settings (001Fh)');
  Check(Pos('2541565243502054', Text) = 0, 'no stray bytes');
  StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
  BuildSdpSearchAttributeRequest(Writer, 8, $110A, $0000, $FFFF, 1000, nil, 0);
  Answer := AnswerSdp(@Buffer[0], Writer.Length, 672);
  Check(Pos('190019' + '0901' + '03', HexOf(Answer)) > 0, 'the A2DP source record: AVDTP 1.3 on PSM 25');

  { A remote's HID record with a 9-byte descriptor, its answer cut in
    two by a continuation state. }
  StartWriter(ListWriter, @ListBuffer[0], SizeOf(ListBuffer));
  Outer := BeginSdpSequence(ListWriter);
  RecordStart := BeginSdpSequence(ListWriter);
  PutSdpUnsigned16(ListWriter, AttributeHidDescriptorList);
  Sequence := BeginSdpSequence(ListWriter);
  Inner := BeginSdpSequence(ListWriter);
  PutSdpUnsigned8(ListWriter, $22);
  PutByte(ListWriter, $25);
  PutByte(ListWriter, 9);
  PutByte(ListWriter, $05); PutByte(ListWriter, $01); PutByte(ListWriter, $09); PutByte(ListWriter, $06);
  PutByte(ListWriter, $A1); PutByte(ListWriter, $01); PutByte(ListWriter, $05); PutByte(ListWriter, $07);
  PutByte(ListWriter, $C0);
  EndSdpSequence(ListWriter, Inner);
  EndSdpSequence(ListWriter, Sequence);
  EndSdpSequence(ListWriter, RecordStart);
  EndSdpSequence(ListWriter, Outer);
  SetLength(Lists, ListWriter.Length);
  Move(ListBuffer[0], Lists[0], ListWriter.Length);
  Half := Length(Lists) div 2;

  Remote := TModelChannel.Create;
  Client := TSdpClient.Create(Remote, UuidHumanInterface, AttributeHidDescriptorList, AttributeHidDescriptorList);
  Client.Opened;
  Check((Remote.Count = 1) and (Remote.Last[0] = SdpServiceSearchAttributeRequest), 'the client asks');
  { Part one: byte count, the bytes, a 1-byte continuation state. }
  SetLength(Part1, 5 + 2 + Half + 2);
  Part1[0] := SdpServiceSearchAttributeResponse;
  Part1[1] := 0;
  Part1[2] := 1;
  Part1[3] := 0;
  Part1[4] := 2 + Half + 2;
  Part1[5] := 0;
  Part1[6] := Half;
  Move(Lists[0], Part1[7], Half);
  Part1[7 + Half] := 1;
  Part1[8 + Half] := $AB;
  Client.Received(@Part1[0], Length(Part1));
  Check((Remote.Count = 2) and (Remote.Last[High(Remote.Last)] = $AB) and (Remote.Last[High(Remote.Last) - 1] = 1),
    'a continuation state: asked again with it');
  SetLength(Part2, 5 + 2 + Length(Lists) - Half + 1);
  Part2[0] := SdpServiceSearchAttributeResponse;
  Part2[1] := 0;
  Part2[2] := 2;
  Part2[3] := 0;
  Part2[4] := 2 + Length(Lists) - Half + 1;
  Part2[5] := 0;
  Part2[6] := Length(Lists) - Half;
  Move(Lists[Half], Part2[7], Length(Lists) - Half);
  Part2[High(Part2)] := 0;
  Client.Received(@Part2[0], Length(Part2));
  Check(Client.Finished and Client.Found, 'the second part ends the query: a record');
  Check(Client.HidDescriptor(Descriptor) and (HexOf(Descriptor) = '05010906A1010507C0'),
    'the HID descriptor out of the record (9 bytes)');
  Client.Free;
  Remote.Free;

  { The hands-free unit's record: RFCOMM channel 3, features 0x003F. }
  StartWriter(ListWriter, @ListBuffer[0], SizeOf(ListBuffer));
  Outer := BeginSdpSequence(ListWriter);
  RecordStart := BeginSdpSequence(ListWriter);
  PutSdpUnsigned16(ListWriter, AttributeProtocolDescriptorList);
  Sequence := BeginSdpSequence(ListWriter);
  Inner := BeginSdpSequence(ListWriter);
  PutSdpUuid16(ListWriter, $0100);
  EndSdpSequence(ListWriter, Inner);
  Inner := BeginSdpSequence(ListWriter);
  PutSdpUuid16(ListWriter, UuidRfcomm);
  PutSdpUnsigned8(ListWriter, 3);
  EndSdpSequence(ListWriter, Inner);
  EndSdpSequence(ListWriter, Sequence);
  PutSdpUnsigned16(ListWriter, AttributeSupportedFeatures);
  PutSdpUnsigned16(ListWriter, $003F);
  EndSdpSequence(ListWriter, RecordStart);
  EndSdpSequence(ListWriter, Outer);
  Remote := TModelChannel.Create;
  Client := TSdpClient.Create(Remote, UuidHandsFree, $0000, $FFFF);
  Client.Opened;
  SetLength(Part1, 5 + 2 + ListWriter.Length + 1);
  Part1[0] := SdpServiceSearchAttributeResponse;
  Part1[1] := 0;
  Part1[2] := 1;
  Part1[3] := 0;
  Part1[4] := 2 + ListWriter.Length + 1;
  Part1[5] := 0;
  Part1[6] := ListWriter.Length;
  Move(ListBuffer[0], Part1[7], ListWriter.Length);
  Part1[High(Part1)] := 0;
  Client.Received(@Part1[0], Length(Part1));
  Check(Client.Found and Client.RfcommChannel(Channel, Features) and (Channel = 3) and (Features = $003F),
    'the hands-free unit''s RFCOMM channel 3 and features 003Fh');
  Client.Free;
  Remote.Free;
end;

{ --- AVDTP ---------------------------------------------------------------- }

procedure TestAvdtp;
var
  Signalling: TModelChannel;
  Source: TAvdtpSource;
  Kernel: TKernelModel;
  Frame: TBytes;
  Answer: TBytes;
  Agreed: TAbiA2dpConfiguration;

  function LabelOf: Byte;
  begin
    Result := Signalling.Last[0] shr 4;
  end;

  procedure Reply(const Parameters: array of Byte; Signal: Byte);
  var
    Data: TBytes;
    Index: Integer;
  begin
    SetLength(Data, 2 + Length(Parameters));
    Data[0] := (LabelOf shl 4) or AvdtpAccept;
    Data[1] := Signal;
    for Index := 0 to High(Parameters) do
      Data[2 + Index] := Parameters[Index];
    Source.Received(@Data[0], Length(Data), 100);
  end;

  procedure Command(TransactionLabel, Signal: Byte; const Parameters: array of Byte);
  var
    Data: TBytes;
    Index: Integer;
  begin
    SetLength(Data, 2 + Length(Parameters));
    Data[0] := TransactionLabel shl 4;
    Data[1] := Signal;
    for Index := 0 to High(Parameters) do
      Data[2 + Index] := Parameters[Index];
    Source.Received(@Data[0], Length(Data), 100);
  end;

begin
  Signalling := TModelChannel.Create;
  Kernel := TKernelModel.Create;
  Source := TAvdtpSource.Create(Signalling);
  Source.OnOpenMedia := @Kernel.OpenMedia;
  Source.OnMediaReady := @Kernel.MediaReady;
  Source.OnStreaming := @Kernel.StreamingChanged;

  { Initiator: the headset has a sink (SEID 2, audio) and a source in use. }
  Source.Connect(0);
  Frame := Signalling.Last;
  Check((Length(Frame) = 2) and (Frame[0] and $0F = 0) and (Frame[1] = AvdtpDiscover), 'Discover sent');
  Reply([2 shl 2, (MediaTypeAudio shl 4) or $08, (3 shl 2) or $02, MediaTypeAudio shl 4], AvdtpDiscover);
  Frame := Signalling.Last;
  Check((Frame[1] = AvdtpGetCapabilities) and (Frame[2] = 2 shl 2), 'Get Capabilities of the free sink');
  { Media transport; SBC: 44.1 and 48 kHz, all modes, every block, both
    subbands and allocations, bitpool 2..53. }
  Reply([CapabilityMediaTransport, 0, CapabilityMediaCodec, 6, MediaTypeAudio shl 4, CodecSbc, $3F, $FF, 2, 53],
    AvdtpGetCapabilities);
  Frame := Signalling.Last;
  Check((Frame[1] = AvdtpSetConfiguration) and (Frame[2] = 2 shl 2) and (Frame[3] = OurStreamEndPoint shl 2),
    'Set Configuration: their sink, our source');
  Check(Pos('0700' + '0600', HexOf(Frame)) = 0, 'the configuration names one value per field');
  Check((Frame[Length(Frame) - 4] and $F0) = $10, 'the configuration is 48 kHz');
  Reply([], AvdtpSetConfiguration);
  Frame := Signalling.Last;
  Check((Frame[1] = AvdtpOpen) and (Frame[2] = 2 shl 2), 'Open');
  Reply([], AvdtpOpen);
  Check((Source.State = StreamWaitMedia) and (Kernel.OpenMediaAsked = 1), 'Open accepted: the media channel asked for');
  Source.MediaOpened;
  Check(Kernel.Handed and (Kernel.HandedConfiguration.SamplingFrequency = 48000) and
    (Kernel.HandedConfiguration.RemoteEndPoint = 2) and (Kernel.HandedConfiguration.LocalEndPoint = 1) and
    (Kernel.HandedConfiguration.MaximumBitpool = 53), 'the media channel handed to the kernel with the configuration');
  Check(Source.State = StreamOpen, 'the stream is open');

  { The mixer starts: Start; accepted: streaming told to the kernel. }
  Source.WantStreaming(True, 200);
  Frame := Signalling.Last;
  Check((Frame[1] = AvdtpStart) and (Frame[2] = 2 shl 2) and (Source.State = StreamStarting), 'Start sent');
  Reply([], AvdtpStart);
  Check((Source.State = StreamStreaming) and Kernel.Streaming, 'Start accepted: the kernel streams');
  Source.WantStreaming(False, 300);
  Check(Signalling.Last[1] = AvdtpSuspend, 'the mixer stopped: Suspend');
  Reply([], AvdtpSuspend);
  Check((Source.State = StreamOpen) and not Kernel.Streaming, 'Suspend accepted: the kernel stops');

  { The headset suspends and starts on its own. }
  Source.WantStreaming(True, 400);
  Reply([], AvdtpStart);
  Command(5, AvdtpSuspend, [OurStreamEndPoint shl 2]);
  Answer := Signalling.Last;
  Check((Answer[0] = (5 shl 4) or AvdtpAccept) and (Answer[1] = AvdtpSuspend) and not Kernel.Streaming,
    'a Suspend from the headset accepted, the kernel told');
  Command(6, AvdtpStart, [OurStreamEndPoint shl 2]);
  Check((Signalling.Last[0] = (6 shl 4) or AvdtpAccept) and Kernel.Streaming, 'its Start too');
  Command(7, AvdtpGetConfiguration, [OurStreamEndPoint shl 2]);
  Check((Signalling.Last[0] and 3 = AvdtpAccept) and (Signalling.Last[4] = CapabilityMediaCodec),
    'Get Configuration answered with the codec');
  Command(8, AvdtpStart, [5 shl 2]);
  Check((Signalling.Last[0] and 3 = AvdtpReject) and (Signalling.Last[2] = AvdtpErrorBadAcceptorEndPoint),
    'a command for another end point: BAD_ACP_SEID');
  Command(9, $3F, []);
  Check(Signalling.Last[0] and 3 = AvdtpGeneralReject, 'an unknown signal: general reject');
  Command(10, AvdtpClose, [OurStreamEndPoint shl 2]);
  Check((Signalling.Last[0] and 3 = AvdtpAccept) and not Kernel.Streaming and (Source.State = StreamClosing),
    'Close from the headset: accepted, streaming ends');
  Source.Free;

  { Acceptor: the headset configures us. }
  Signalling.Clear;
  Source := TAvdtpSource.Create(Signalling);
  Source.OnMediaReady := @Kernel.MediaReady;
  Source.OnStreaming := @Kernel.StreamingChanged;
  Kernel.Handed := False;
  Command(1, AvdtpDiscover, []);
  CheckHex(HexOf(Signalling.Last), '120104' + '00', 'Discover answered: SEID 1, free, audio source');
  Command(2, AvdtpGetAllCapabilities, [OurStreamEndPoint shl 2]);
  Check(Pos('0100' + '0706' + '0000' + '17FF0235', HexOf(Signalling.Last)) > 0,
    'Get All Capabilities: media transport, SBC 48 kHz, bitpool 2..53');
  { 48 kHz joint stereo, 16 blocks, 8 subbands, loudness, bitpool 2..51. }
  Command(3, AvdtpSetConfiguration, [OurStreamEndPoint shl 2, 2 shl 2, CapabilityMediaTransport, 0,
    CapabilityMediaCodec, 6, 0, CodecSbc, $11, $15, 2, 51]);
  Check((Signalling.Last[0] and 3 = AvdtpAccept) and (Source.State = StreamConfigured) and (Source.RemotePoint = 2),
    'Set Configuration from the headset accepted');
  Command(4, AvdtpSetConfiguration, [OurStreamEndPoint shl 2, 2 shl 2, CapabilityMediaTransport, 0,
    CapabilityMediaCodec, 6, 0, CodecSbc, $11, $15, 2, 51]);
  Check((Signalling.Last[0] and 3 = AvdtpReject) and (Signalling.Last[3] = AvdtpErrorEndPointInUse),
    'a second configuration: SEP_IN_USE');
  Command(5, AvdtpOpen, [OurStreamEndPoint shl 2]);
  Check(Source.WaitsForMedia, 'Open: waiting for the headset''s media channel');
  Source.MediaOpened;
  Check(Kernel.Handed and (Kernel.HandedConfiguration.Bitpool = 51) and (Kernel.HandedConfiguration.Blocks = 16) and
    (Kernel.HandedConfiguration.Subbands = 8) and (Kernel.HandedConfiguration.ChannelMode = SbcModeJointStereo),
    'its media channel handed off with its configuration (bitpool 51)');
  Source.Free;

  { 48 kHz only: a 44.1 kHz configuration is refused. }
  Signalling.Clear;
  Source := TAvdtpSource.Create(Signalling);
  Command(1, AvdtpSetConfiguration, [OurStreamEndPoint shl 2, 2 shl 2, CapabilityMediaTransport, 0,
    CapabilityMediaCodec, 6, 0, CodecSbc, $21, $15, 2, 51]);
  Check((Signalling.Last[0] and 3 = AvdtpReject) and (Signalling.Last[3] = AvdtpErrorUnsupportedConfiguration),
    '44.1 kHz: UNSUPPORTED_CONFIGURATION');
  Source.Free;

  { No answer in 6 s: aborted (avdtp.c's REQ_TIMEOUT). }
  Signalling.Clear;
  Source := TAvdtpSource.Create(Signalling);
  Source.Connect(1000);
  Source.Tick(6999);
  Check(Source.State = StreamDiscovering, 'still waiting at 5.999 s');
  Source.Tick(7000);
  Check((Source.State = StreamIdle) and (Source.Failure <> ''), 'no answer in 6 s: the stream given up');
  Source.Free;

  { The service restarted: the kernel's configuration restores the
    stream, and the mixer's Suspend goes on the kept signalling. }
  Signalling.Clear;
  Source := TAvdtpSource.Create(Signalling);
  Source.OnStreaming := @Kernel.StreamingChanged;
  FillChar(Agreed, SizeOf(Agreed), 0);
  Agreed.SamplingFrequency := 48000;
  Agreed.ChannelMode := SbcModeJointStereo;
  Agreed.Blocks := 16;
  Agreed.Subbands := 8;
  Agreed.Allocation := SbcAllocationLoudness;
  Agreed.MinimumBitpool := 2;
  Agreed.MaximumBitpool := 53;
  Agreed.Bitpool := 53;
  Agreed.RemoteEndPoint := 4;
  Agreed.LocalEndPoint := 1;
  Agreed.Streaming := 1;
  Source.Restore(Agreed);
  Check(Source.State = StreamStreaming, 'restored: streaming as the kernel left it');
  Check((Source.Codec[0] = $11) and (Source.Codec[1] = $15) and (Source.Codec[3] = 53),
    'the codec bytes rebuilt (48 kHz joint stereo, 16 blocks, 8 subbands, loudness)');
  Command(1, AvdtpGetConfiguration, [OurStreamEndPoint shl 2]);
  Check(Pos('000011150235', HexOf(Signalling.Last)) > 0, 'Get Configuration after the restart: the same codec');
  Source.WantStreaming(False, 0);
  Check((Signalling.Last[1] = AvdtpSuspend) and (Signalling.Last[2] = 4 shl 2), 'the mixer stopped: Suspend to SEID 4');
  Source.Free;
  Kernel.Free;
  Signalling.Free;
end;

{ --- AVRCP ---------------------------------------------------------------- }

procedure TestAvrcp;
var
  Control: TModelChannel;
  Hid: TModelHid;
  Target: TAvrcpTarget;
  Frame: TBytes;

  procedure Send(TransactionLabel: Byte; const Body: array of Byte; ProfileId: Word = AvRemoteProfileId);
  var
    Data: TBytes;
    Index: Integer;
  begin
    SetLength(Data, 3 + Length(Body));
    Data[0] := TransactionLabel shl 4;
    Data[1] := ProfileId shr 8;
    Data[2] := ProfileId and $FF;
    for Index := 0 to High(Body) do
      Data[3 + Index] := Body[Index];
    Target.Received(@Data[0], Length(Data));
  end;

begin
  Control := TModelChannel.Create;
  Hid := TModelHid.Create;
  Target := TAvrcpTarget.Create(Control, Hid);
  Send(1, [AvcStatus, $FF, AvcOperationUnitInfo, $FF, $FF, $FF, $FF, $FF]);
  CheckHex(HexOf(Control.Last), '12110E' + '0CFF30' + '0748FFFFFF', 'UNIT INFO: stable, 07h, panel');
  Send(2, [AvcStatus, $FF, AvcOperationSubunitInfo, $07, $FF, $FF, $FF, $FF]);
  CheckHex(HexOf(Control.Last), '22110E' + '0CFF31' + '0748FFFFFF', 'SUBUNIT INFO: a panel subunit');
  Send(3, [AvcControl, AvcSubunitPanel shl 3, AvcOperationPassThrough, AvcPlay, 0]);
  Check((Control.Last[3] = AvcAccepted) and Hid.Made and (Hid.Reports[0] = 'B000'),
    'Play pressed: accepted, consumer usage B0h on the input device');
  Check(HexOf(Hid.Descriptor) = HexOf(AvrcpHidDescriptor), 'the input device is a consumer control');
  Send(4, [AvcControl, AvcSubunitPanel shl 3, AvcOperationPassThrough, AvcPlay or $80, 0]);
  Check(Hid.Reports[1] = '0000', 'released: the usage let go');
  Send(5, [AvcControl, AvcSubunitPanel shl 3, AvcOperationPassThrough, AvcForward, 0]);
  Check(Hid.Reports[2] = 'B500', 'Forward: next track (B5h)');
  Send(6, [AvcControl, AvcSubunitPanel shl 3, AvcOperationPassThrough, AvcVolumeUp, 0]);
  Check(Hid.Reports[3] = 'E900', 'Volume up (E9h)');
  Send(7, [AvcControl, AvcSubunitPanel shl 3, AvcOperationPassThrough, $7E, 0]);
  Check(Control.Last[3] = AvcNotImplemented, 'an operation we have no key for: NOT IMPLEMENTED');
  Send(8, [AvcStatus, AvcSubunitPanel shl 3, AvcOperationPassThrough, AvcPlay, 0]);
  Check(Control.Last[3] = AvcRejected, 'pass through not as a control command: REJECTED');
  Send(9, [AvcStatus, AvcSubunitPanel shl 3, AvcOperationVendorDependent, $00, $19, $58, AvrcpGetCapabilities, 0,
    0, 1, CapabilityEventsSupported]);
  Frame := Control.Last;
  CheckHex(HexOf(Frame), '92110E' + '0C4800' + '001958' + '10000004' + '03020102', 'Get Capabilities: two events');
  Send(10, [AvcStatus, AvcSubunitPanel shl 3, AvcOperationVendorDependent, $00, $19, $58, AvrcpGetCapabilities, 0,
    0, 1, CapabilityCompanyId]);
  Check(Pos('0201001958', HexOf(Control.Last)) > 0, 'Get Capabilities: the Bluetooth SIG company');
  Send(11, [AvcNotify, AvcSubunitPanel shl 3, AvcOperationVendorDependent, $00, $19, $58, AvrcpRegisterNotification,
    0, 0, 5, AvrcpEventStatusChanged, 0, 0, 0, 0]);
  Check((Control.Last[3] = AvcInterim) and (HexOf(Control.Last) = 'B2110E' + '0F4800' + '001958' + '31000002' + '0100'),
    'Register Notification (status): interim, stopped');
  Target.SetPlaying(True);
  Check(HexOf(Control.Last) = 'B2110E' + '0D4800' + '001958' + '31000002' + '0101',
    'the stream started: CHANGED on the same transaction, playing');
  Send(12, [AvcStatus, AvcSubunitPanel shl 3, AvcOperationVendorDependent, $00, $19, $58, AvrcpGetElementAttributes,
    0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  CheckHex(HexOf(Control.Last), 'C2110E' + '0C4800' + '001958' + '20000001' + '00', 'Get Element Attributes: none');
  Send(13, [AvcStatus, AvcSubunitPanel shl 3, AvcOperationVendorDependent, $00, $19, $58, AvrcpGetPlayStatus, 0,
    0, 0]);
  Check(Pos('30000009' + 'FFFFFFFFFFFFFFFF01', HexOf(Control.Last)) > 0, 'Get Play Status: unknown length, playing');
  Send(15, [AvcStatus, AvcSubunitPanel shl 3, AvcOperationVendorDependent, $00, $12, $34, AvrcpGetPlayStatus, 0,
    0, 0]);
  CheckHex(HexOf(Control.Last), 'F2110E' + '084800', 'another company: NOT IMPLEMENTED, no operands (avrcp.c)');
  Send(1, [AvcStatus, AvcSubunitPanel shl 3, AvcOperationVendorDependent, $00, $19, $58, AvrcpGetCapabilities, 0,
    0, 2, CapabilityEventsSupported]);
  CheckHex(HexOf(Control.Last), '12110E' + '0A4800' + '001958' + '10000001' + '02',
    'a parameter length that does not match: PARAM_NOT_FOUND');
  Send(2, [AvcControl, AvcSubunitPanel shl 3, AvcOperationVendorDependent, $00, $19, $58, AvrcpGetPlayStatus, 0,
    0, 0]);
  CheckHex(HexOf(Control.Last), '22110E' + '0A4800' + '001958' + '30000001' + '00',
    'Get Play Status as a control command: INVALID_COMMAND');
  Send(14, [AvcStatus, $FF, AvcOperationUnitInfo, $FF, $FF, $FF, $FF, $FF], $1234);
  CheckHex(HexOf(Control.Last), 'E31234', 'another profile id: the IPID bit');
  Target.Free;
  Hid.Free;
  Control.Free;
end;

{ --- Hands-free ----------------------------------------------------------- }

procedure TestHandsFree;
var
  Rfcomm: TModelChannel;
  Kernel: TKernelModel;
  Gateway: THandsFreeGateway;

  procedure Say(const Line: string);
  var
    Text: string;
  begin
    Text := Line + #13;
    Gateway.Received(PByte(PChar(Text)), Length(Text));
  end;

begin
  Rfcomm := TModelChannel.Create;
  Kernel := TKernelModel.Create;
  Gateway := THandsFreeGateway.Create(Rfcomm, False, True);
  Gateway.OnBind := @Kernel.Bind;
  Gateway.OnConnectVoice := @Kernel.ConnectVoice;
  Gateway.OnDisconnectVoice := @Kernel.DropVoice;
  Say('AT+BRSF=191');
  Check(Pos('+BRSF:', Rfcomm.LastText) > 0, 'AT+BRSF answered with our features');
  Say('AT+BAC=1,2');
  Check(Pos('OK', Rfcomm.LastText) > 0, 'AT+BAC: OK');
  Say('AT+CIND=?');
  Say('AT+CIND?');
  Check(not Gateway.ServiceLevelUp, 'not up before AT+CMER');
  Say('AT+CMER=3,0,0,1');
  Check(Gateway.ServiceLevelUp and (Kernel.BoundFlags = BluetoothVoiceServiceLevel),
    'AT+CMER: the service level connection up, bound in the kernel');
  { Something records: +BCS proposes mSBC; AT+BCS=2 confirms. }
  Gateway.WantVoice(True);
  Check(Pos('+BCS: 2', Rfcomm.LastText) > 0, 'voice wanted: +BCS: 2 (mSBC)');
  Say('AT+BCS=2');
  Check((Kernel.VoiceAsked = 1) and (Kernel.VoiceCodec = BluetoothVoiceCodecMsbc) and
    (Kernel.BoundCodec = BluetoothVoiceCodecMsbc), 'AT+BCS=2: the voice link asked for, mSBC');
  { mSBC fails on the air: CVSD next. }
  Gateway.VoiceState(13, 0);
  Check(Pos('+BCS: 1', Rfcomm.LastText) > 0, 'mSBC failed: +BCS: 1 (CVSD)');
  Say('AT+BCS=1');
  Check((Kernel.VoiceAsked = 2) and (Kernel.VoiceCodec = BluetoothVoiceCodecCvsd), 'and CVSD asked for');
  Gateway.VoiceState(0, BluetoothVoiceCodecCvsd);
  Check(Gateway.VoiceUp, 'the voice link up');
  Gateway.WantVoice(False);
  Check(Kernel.VoiceDropped = 1, 'recording stopped: the voice link dropped');
  Gateway.Free;

  { The headset profile: up at once, CVSD, the button toggles. }
  Rfcomm.Clear;
  Gateway := THandsFreeGateway.Create(Rfcomm, True, True);
  Gateway.OnBind := @Kernel.Bind;
  Gateway.OnConnectVoice := @Kernel.ConnectVoice;
  Gateway.OnDisconnectVoice := @Kernel.DropVoice;
  Gateway.Opened;
  Check(Gateway.ServiceLevelUp and (Kernel.BoundFlags = BluetoothVoiceServiceLevel or BluetoothVoiceHeadset),
    'HSP: up at once, bound as a headset');
  Say('AT+CKPD=200');
  Check((Kernel.VoiceAsked = 3) and (Kernel.VoiceCodec = BluetoothVoiceCodecCvsd) and
    (Pos('OK', Rfcomm.LastText) > 0), 'the headset button: OK and a CVSD voice link');
  Gateway.VoiceState(0, BluetoothVoiceCodecCvsd);
  Say('AT+CKPD=200');
  Check(Kernel.VoiceDropped = 2, 'pressed again: dropped');
  Gateway.Free;
  Kernel.Free;
  Rfcomm.Free;
end;

{ --- GATT and HOGP -------------------------------------------------------- }

procedure TestGatt;
const
  { A keyboard's report map with report id 1. }
  Map: array[0..24] of Byte = ($05, $01, $09, $06, $A1, $01, $85, $01, $05, $07, $19, $E0, $29, $E7, $15, $00,
    $25, $01, $75, $01, $95, $08, $81, $02, $C0);
var
  Att: TModelChannel;
  Hid: TModelHid;
  Kernel: TKernelModel;
  Client: TGattClient;
  Sent: TBytes;
  Report: TBytes;

  procedure Answer(const Data: array of Byte);
  var
    Copy: TBytes;
    Index: Integer;
  begin
    SetLength(Copy, Length(Data));
    for Index := 0 to High(Data) do
      Copy[Index] := Data[Index];
    Client.Received(@Copy[0], Length(Copy));
  end;

begin
  Att := TModelChannel.Create;
  Hid := TModelHid.Create;
  Kernel := TKernelModel.Create;
  Client := TGattClient.Create(Att, Hid, 'Model Keyboard');
  Client.OnBattery := @Kernel.BatteryChanged;
  Client.Start;
  CheckHex(HexOf(Att.Last), '02B900', 'Exchange MTU: 185');
  Answer([AttExchangeMtuResponse, 23, 0]);
  CheckHex(HexOf(Att.Last), '1001' + '00FFFF0028', 'Read By Group Type: primary services from 1');
  { Services: GAP 1..7 (skipped), DIS 8..10, HID 16..31, battery 32..36. }
  Answer([AttReadByGroupTypeResponse, 6, 1, 0, 7, 0, $00, $18, 8, 0, 10, 0, $0A, $18, 16, 0, 31, 0, $12, $18]);
  CheckHex(HexOf(Att.Last), '1020' + '00FFFF0028', 'more services after 31');
  Answer([AttReadByGroupTypeResponse, 6, 32, 0, 35, 0, $0F, $18]);
  CheckHex(HexOf(Att.Last), '1024' + '00FFFF0028', 'and after 35');
  Answer([AttErrorResponse, AttReadByGroupTypeRequest, 36, 0, AttErrorAttributeNotFound]);
  Check(Length(Client.Services) = 3, 'three services kept (DIS, HID, battery)');
  CheckHex(HexOf(Att.Last), '080800' + '0A000328', 'Read By Type: DIS''s characteristics');
  Answer([AttReadByTypeResponse, 7, 9, 0, $02, 10, 0, $50, $2A]);
  CheckHex(HexOf(Att.Last), '080A00' + '0A000328', 'the rest of DIS after the declaration at 9');
  Answer([AttErrorResponse, AttReadByTypeRequest, 10, 0, AttErrorAttributeNotFound]);
  CheckHex(HexOf(Att.Last), '081000' + '1F000328', 'then HID''s');
  { Report map at 18, input report at 20 (CCC 21, reference 22),
    output report at 24 (reference 25). }
  Answer([AttReadByTypeResponse, 7, 17, 0, $02, 18, 0, $4B, $2A, 19, 0, $1A, 20, 0, $4D, $2A, 23, 0, $0E, 24, 0,
    $4D, $2A]);
  CheckHex(HexOf(Att.Last), '081800' + '1F000328', 'the HID characteristics go on after 23');
  Answer([AttErrorResponse, AttReadByTypeRequest, 24, 0, AttErrorAttributeNotFound]);
  CheckHex(HexOf(Att.Last), '082000' + '23000328', 'not found: the battery''s');
  Answer([AttReadByTypeResponse, 7, 33, 0, $12, 34, 0, $19, $2A]);
  CheckHex(HexOf(Att.Last), '082200' + '23000328', 'the rest of the battery service');
  Answer([AttErrorResponse, AttReadByTypeRequest, 34, 0, AttErrorAttributeNotFound]);
  Check(Length(Client.Characteristics) = 5, 'five characteristics');
  CheckHex(HexOf(Att.Last), '04' + '1500' + '1600', 'Find Information after the input report (21..22)');
  Answer([AttFindInformationResponse, 1, 21, 0, $02, $29, 22, 0, $08, $29]);
  CheckHex(HexOf(Att.Last), '04' + '1900' + '1F00', 'after the output report (25..31)');
  Answer([AttFindInformationResponse, 1, 25, 0, $08, $29]);
  CheckHex(HexOf(Att.Last), '04' + '1A00' + '1F00', 'and on to the service''s end');
  Answer([AttErrorResponse, AttFindInformationRequest, 26, 0, AttErrorAttributeNotFound]);
  CheckHex(HexOf(Att.Last), '04' + '2300' + '2300', 'the battery level''s descriptors (35)');
  Answer([AttFindInformationResponse, 1, 35, 0, $02, $29]);
  CheckHex(HexOf(Att.Last), '0A' + '0A00', 'Read the PnP ID');
  Answer([AttReadResponse, 2, $6D, $04, $34, $12, $01, $00]);
  Check((Client.Vendor = $046D) and (Client.Product = $1234), 'vendor 046Dh, product 1234h');
  CheckHex(HexOf(Att.Last), '0A' + '1600', 'Read the input report''s reference');
  Answer([AttReadResponse, 1, HogReportInput]);
  CheckHex(HexOf(Att.Last), '0A' + '1900', 'and the output report''s');
  Answer([AttReadResponse, 1, HogReportOutput]);
  CheckHex(HexOf(Att.Last), '0A' + '1200', 'Read the report map');
  { 22 bytes (MTU 23 - 1): a Read Blob for the rest. }
  SetLength(Sent, 23);
  Sent[0] := AttReadResponse;
  Move(Map[0], Sent[1], 22);
  Client.Received(@Sent[0], 23);
  CheckHex(HexOf(Att.Last), '0C' + '1200' + '1600', 'a full part: Read Blob at 22');
  Answer([AttReadBlobResponse, Map[22], Map[23], Map[24]]);
  Check(Length(Client.ReportMap) = 25, 'the 25-byte report map');
  CheckHex(HexOf(Att.Last), '0A' + '2200', 'Read the battery level');
  Answer([AttReadResponse, 87]);
  Check(Kernel.Battery = 87, 'battery 87%');
  Check(Hid.Made and (Hid.Bus = $05) and (Hid.Vendor = $046D) and (HexOf(Hid.Descriptor) = UpperCase(BytesToHex(@Map[0], 25))),
    'HOGP: the input device made from the report map, bus Bluetooth');
  CheckHex(HexOf(Att.Last), '12' + '1500' + '0100', 'notifications on for the input report');
  Answer([AttWriteResponse]);
  CheckHex(HexOf(Att.Last), '12' + '2300' + '0100', 'and the battery level');
  Answer([AttWriteResponse]);
  Check(Client.Step = GattRunning, 'running');
  { The device starts with numbered input and output reports. }
  Client.HidStarted(UserHidNumberedInputReports or UserHidNumberedOutputReports);
  Answer([AttHandleValueNotification, 20, 0, $02, 0, $04, 0, 0, 0, 0, 0]);
  Check(Hid.Reports[0] = '010200040000000000', 'an input report notified: its id put first (bt_uhid_input)');
  Report := Bytes([1, $02]);
  Check(Client.SendReport(UserHidOutputReport, Report) and (HexOf(Att.Last) = '12' + '1800' + '02'),
    'the keyboard lights: a Write Request to the output report (it takes writes), the id taken off');
  Client.Characteristics[3].Properties := $06;
  Check(Client.SendReport(UserHidOutputReport, Report) and (HexOf(Att.Last) = '52' + '1800' + '02'),
    'one that takes only writes without response: Write Command (forward_report)');
  Answer([AttWriteResponse]);
  Answer([AttHandleValueNotification, 34, 0, 55]);
  Check(Kernel.Battery = 55, 'a battery notification: 55%');
  Answer([AttHandleValueIndication, 34, 0, 54]);
  CheckHex(HexOf(Att.Last), '1E', 'an indication confirmed');
  Answer([AttReadRequest, 1, 0]);
  CheckHex(HexOf(Att.Last), '010A0100' + '06', 'a request to our server: not supported');
  Answer([AttReadByGroupTypeRequest, 1, 0, $FF, $FF, 0, $28]);
  CheckHex(HexOf(Att.Last), '01100100' + '0A', 'our services: none (attribute not found)');
  Client.Free;
  Kernel.Free;
  Hid.Free;
  Att.Free;
end;

procedure TestServiceProfiles;
begin
  TestSdp;
  TestAvdtp;
  TestAvrcp;
  TestHandsFree;
  TestGatt;
end;

end.
