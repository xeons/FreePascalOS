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
  A2DP source: headphones and speakers as a sound output.

  The output (kind Bluetooth, Io.AudioOutput) is registered when the
  controller is found, so the mixer knows it from the start; with no
  headphones streaming it plays into nothing, at the pace of the clock.
  While it plays, the controller's thread takes the ring's frames as the
  clock goes (48 kHz), encodes them in SBC (Bluetooth.Sbc) and sends
  them in media packets on the stream's media channel.

  The stream (AVDTP over L2CAP PSM 19h): as initiator, after the
  headphones paired or connected, Discover their stream end points, Get
  Capabilities of a sink with SBC, Set Configuration
  (Bluetooth.A2dpCodec chooses), Open, and open the media channel. As
  acceptor, headphones that connect by themselves do the same to our
  source end point. Start goes when the mixer starts the output (or the
  headphones ask), Suspend when it stops.

  No absolute volume (AVRCP): the mixer scales the samples. One stream
  at a time.

    [bluetooth] A2DP 'WH-1000XM4': SBC 48 kHz joint stereo, 16 blocks, 8 subbands, bitpool 53, 119-byte frames, 7 a packet
}
unit Bluetooth.Audio;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Connections;

procedure StartBluetoothAudio;
procedure ConnectAudio(Connection: PConnection);
procedure StopAudioOnConnection(Connection: PConnection);
{ The thread, lock held: encodes and sends what the clock says is due;
  True while the output plays (the thread then comes back soon). }
function ServiceBluetoothAudio: Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Io.AudioOutput,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.L2cap,
  Bluetooth.SbcFrames,
  Bluetooth.Sbc,
  Bluetooth.A2dpCodec,
  Bluetooth.MediaPacing,
  Bluetooth.UserEvents,
  Debug.Output;

const
  RingFrames = AudioPeriodCount * AudioPeriodFrames;
  MaximumPacket = 1024;
  { ACL slots left free for everything else. }
  ReservedSlots = 8;

type
  TStreamState = (
    StreamIdle,
    StreamDiscovering,
    StreamGettingCapabilities,
    StreamConfiguring,
    StreamOpening,
    { Open: the media channel is being opened (by us or them). }
    StreamWaitMedia,
    StreamOpen,
    StreamStarting,
    StreamStreaming,
    StreamSuspending);

  PAudioLink = ^TAudioLink;
  TAudioLink = record
    Connection: PConnection;
    Signalling: PL2capChannel;
    Media: PL2capChannel;
    State: TStreamState;
    Label_: Byte;
    PendingSignal: Byte;
    Points: array[0..7] of TStreamEndPoint;
    PointCount: Integer;
    PointIndex: Integer;
    RemotePoint: Byte;
    Codec: TSbcCodecBytes;
    Configuration: TSbcConfiguration;
    Encoder: TSbcEncoder;
    FrameSamples: LongWord;
    FrameLength: LongWord;
    FramesPerPacket: LongWord;
    Sequence: Word;
    Timestamp: LongWord;
    Packet: array[0..MaximumPacket - 1] of Byte;
    PacketFrames: LongWord;
    PacketLength: LongWord;
    PacketsSent: QWord;
    PacketsDropped: QWord;
    { What may wait to be sent, and the bitpool (Bluetooth.MediaPacing). }
    Pacing: TMediaPacing;
    { The bitpool the configuration chose (each start begins there). }
    NegotiatedBitpool: LongInt;
  end;

var
  Output: PAudioOutput;
  { Set on the mixer's thread, read on ours. }
  Playing: Boolean;
  WantsStart: Boolean;
  PlayStart: QWord;
  PlayedFrames: QWord;
  Link: TAudioLink;
  LinkInUse: Boolean;
  SignallingHandlers: TChannelHandlers;
  MediaHandlers: TChannelHandlers;
  Samples: array[0..2 * 16 * 8 - 1] of SmallInt;
  { Times the clock was moved on because the thread was held up. }
  ClockResets: QWord;
  SignalBuffer: array[0..63] of Byte;

{ --- The output ------------------------------------------------------------------- }

procedure OutputStart(Context: Pointer);
begin
  PlayedFrames := 0;
  PlayStart := UptimeMilliseconds;
  Playing := True;
  WantsStart := True;
  if BluetoothController <> nil then
    WakeController(BluetoothController);
end;

procedure OutputStop(Context: Pointer);
begin
  Playing := False;
  WantsStart := False;
  if BluetoothController <> nil then
    WakeController(BluetoothController);
end;

function OutputPosition(Context: Pointer): LongWord;
begin
  Result := LongWord((PlayedFrames mod RingFrames) * 4);
end;

procedure StartAudioHandlers; forward;

procedure StartBluetoothAudio;
var
  Routines: TAudioDriverRoutines;
begin
  StartAudioHandlers;
  ZeroMemory(@Routines, SizeOf(Routines));
  Routines.Start := @OutputStart;
  Routines.Stop := @OutputStop;
  Routines.Position := @OutputPosition;
  Routines.SetVolume := nil;
  Routines.Kind := AudioOutputKindBluetooth;
  Routines.PeriodWritten := nil;
  if Output = nil then
    Output := RegisterAudioOutput(Routines, nil);
end;

{ --- Signalling -------------------------------------------------------------------- }

procedure SendSignal(Data: PByte; Length: LongWord);
begin
  SendOnChannel(Link.Signalling, Data, Length);
end;

function NewLabel: Byte;
begin
  Link.Label_ := (Link.Label_ + 1) and $0F;
  Result := Link.Label_;
end;

{ A command with one stream end point parameter (and Extra after it). }
procedure SendCommand(Signal: Byte; Point: Byte);
var
  Packet: array[0..2] of Byte;
begin
  Packet[0] := NewLabel shl 4;
  Packet[1] := Signal;
  Packet[2] := Point shl 2;
  Link.PendingSignal := Signal;
  if Signal = AvdtpDiscover then
    SendSignal(@Packet[0], 2)
  else
    SendSignal(@Packet[0], 3);
end;

procedure SendSetConfiguration;
var
  Writer: TPacketWriter;
begin
  StartWriter(Writer, @SignalBuffer[0], SizeOf(SignalBuffer));
  PutByte(Writer, NewLabel shl 4);
  PutByte(Writer, AvdtpSetConfiguration);
  PutByte(Writer, Link.RemotePoint shl 2);
  PutByte(Writer, OurStreamEndPoint shl 2);
  PutStreamCapabilities(Writer, Link.Codec, False);
  Link.PendingSignal := AvdtpSetConfiguration;
  SendSignal(@SignalBuffer[0], Writer.Length);
end;

procedure Answer(TransactionLabel, Signal, MessageType: Byte; Data: PByte; Length: LongWord);
var
  Packet: array[0..31] of Byte;
begin
  Packet[0] := (TransactionLabel shl 4) or MessageType;
  Packet[1] := Signal;
  if Length > 30 then
    Length := 30;
  if Length > 0 then
    CopyMemory(@Packet[2], Data, Length);
  SendSignal(@Packet[0], 2 + Length);
end;

procedure WriteStreamInfo;
var
  Device: PKnownDevice;
begin
  Device := Link.Connection^.Device;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('A2DP ''');
  if Device <> nil then
    DebugWrite(@Device^.Name[0]);
  DebugWrite(''': SBC 48 kHz ');
  case Link.Configuration.ChannelMode of
    SbcModeJointStereo: DebugWrite('joint stereo');
    SbcModeStereo: DebugWrite('stereo');
    SbcModeDualChannel: DebugWrite('dual channel');
  end;
  DebugWrite(', ');
  DebugWriteDecimal(Link.Configuration.Blocks);
  DebugWrite(' blocks, ');
  DebugWriteDecimal(Link.Configuration.Subbands);
  DebugWrite(' subbands, bitpool ');
  DebugWriteDecimal(Link.Configuration.Bitpool);
  DebugWrite(', ');
  DebugWriteDecimal(Link.FrameLength);
  DebugWrite('-byte frames, ');
  DebugWriteDecimal(Link.FramesPerPacket);
  DebugWriteLine(' a packet');
  DebugEndMessage;
end;

function PrepareEncoder: Boolean;
begin
  if Link.State < StreamOpen then
    Link.NegotiatedBitpool := Link.Configuration.Bitpool;
  Result := StartSbcEncoder(Link.Encoder, Link.Configuration);
  Link.FrameSamples := SbcFrameSamples(Link.Configuration);
  Link.FrameLength := SbcFrameLength(Link.Configuration);
  Link.PacketFrames := 0;
  Link.PacketLength := 0;
end;

{ The frames a media packet holds at the frame length now. }
procedure FitFramesInPacket;
begin
  if Link.Media = nil then
    Exit;
  Link.FramesPerPacket := FramesPerPacket(Link.Media^.RemoteMtu, Link.FrameLength);
  if Link.FramesPerPacket * Link.FrameLength + MediaHeaderLength > MaximumPacket then
    Link.FramesPerPacket := (MaximumPacket - MediaHeaderLength) div Link.FrameLength;
end;

{ The stream (re)starts, as PipeWire's media sink starts a transport:
  the encoder afresh at the negotiated bitpool, a new sequence from 0;
  the timestamp goes on counting samples, as it does there. }
procedure StreamStarted;
begin
  Link.State := StreamStreaming;
  Link.Configuration.Bitpool := Link.NegotiatedBitpool;
  PrepareEncoder;
  FitFramesInPacket;
  Link.Sequence := 0;
  Link.PacketsSent := 0;
  Link.PacketsDropped := 0;
  ClockResets := 0;
  StartMediaPacing(Link.Pacing, Link.Codec[2], Link.Configuration.Bitpool, UptimeMilliseconds);
end;

{ The pacing changed the bitpool: from the next frame on (a packet
  boundary: none is half filled). }
procedure FollowBitpool;
begin
  Link.Configuration.Bitpool := Link.Pacing.Bitpool;
  Link.Encoder.Configuration.Bitpool := Link.Pacing.Bitpool;
  Link.FrameLength := SbcFrameLength(Link.Configuration);
  FitFramesInPacket;
end;

procedure MediaReady;
var
  Device: PKnownDevice;
begin
  Link.State := StreamOpen;
  FitFramesInPacket;
  WriteStreamInfo;
  Device := Link.Connection^.Device;
  if Device <> nil then
  begin
    Device^.Flags := Device^.Flags or BluetoothDeviceAudioActive or BluetoothDeviceIsAudio;
    PostBluetoothEvent(BluetoothEventProfiles, Device^.Address, Device^.AddressType, 0, Device^.Flags, 0,
      @Device^.Name[0]);
  end;
  if Playing then
    WantsStart := True;
end;

procedure NextCapabilities;
begin
  while Link.PointIndex < Link.PointCount do
  begin
    if Link.Points[Link.PointIndex].IsSink and not Link.Points[Link.PointIndex].InUse and
       (Link.Points[Link.PointIndex].MediaType = MediaTypeAudio) then
    begin
      Link.State := StreamGettingCapabilities;
      SendCommand(AvdtpGetCapabilities, Link.Points[Link.PointIndex].Identifier);
      Exit;
    end;
    Inc(Link.PointIndex);
  end;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWriteLine('A2DP: the device has no free audio sink that takes SBC at 48 kHz');
  DebugEndMessage;
  Link.State := StreamIdle;
end;

procedure HandleResponse(Signal, MessageType: Byte; Data: PByte; Length: LongWord);
var
  Capability: TSbcCodecBytes;
begin
  if MessageType <> AvdtpAccept then
  begin
    if Link.State = StreamGettingCapabilities then
    begin
      Inc(Link.PointIndex);
      NextCapabilities;
      Exit;
    end;
    if Link.State = StreamStarting then
      Link.State := StreamOpen
    else if Link.State = StreamSuspending then
      Link.State := StreamStreaming
    else
      Link.State := StreamIdle;
    Exit;
  end;
  case Signal of
    AvdtpDiscover:
      if Link.State = StreamDiscovering then
      begin
        Link.PointCount := ParseStreamEndPoints(Data, Length, Link.Points);
        Link.PointIndex := 0;
        NextCapabilities;
      end;
    AvdtpGetCapabilities, AvdtpGetAllCapabilities:
      if Link.State = StreamGettingCapabilities then
      begin
        if FindSbcCapability(Data, Length, Capability) and
           ChooseSbcConfiguration(Capability, Link.Configuration, Link.Codec) then
        begin
          Link.RemotePoint := Link.Points[Link.PointIndex].Identifier;
          Link.State := StreamConfiguring;
          SendSetConfiguration;
        end
        else
        begin
          Inc(Link.PointIndex);
          NextCapabilities;
        end;
      end;
    AvdtpSetConfiguration:
      if Link.State = StreamConfiguring then
      begin
        PrepareEncoder;
        Link.State := StreamOpening;
        SendCommand(AvdtpOpen, Link.RemotePoint);
      end;
    AvdtpOpen:
      if Link.State = StreamOpening then
      begin
        Link.State := StreamWaitMedia;
        Link.Media := OpenL2capChannel(Link.Connection, PsmAvdtp, @MediaHandlers, nil);
      end;
    AvdtpStart:
      if Link.State = StreamStarting then
        StreamStarted;
    AvdtpSuspend:
      if Link.State = StreamSuspending then
        Link.State := StreamOpen;
  end;
end;

procedure HandleCommand(TransactionLabel, Signal: Byte; Data: PByte; Length: LongWord);
var
  Reply: array[0..23] of Byte;
  Writer: TPacketWriter;
  Codec: TSbcCodecBytes;
  Configuration: TSbcConfiguration;
begin
  case Signal of
    AvdtpDiscover:
      begin
        Reply[0] := (OurStreamEndPoint shl 2) or (Ord(Link.State >= StreamConfiguring) shl 1);
        { Audio, source. }
        Reply[1] := MediaTypeAudio shl 4;
        Answer(TransactionLabel, Signal, AvdtpAccept, @Reply[0], 2);
      end;
    AvdtpGetCapabilities, AvdtpGetAllCapabilities:
      begin
        OurSbcCapability(Codec);
        StartWriter(Writer, @Reply[0], SizeOf(Reply));
        PutStreamCapabilities(Writer, Codec, False);
        Answer(TransactionLabel, Signal, AvdtpAccept, @Reply[0], Writer.Length);
      end;
    AvdtpSetConfiguration:
      begin
        if (Length >= 2) and FindSbcCapability(Data + 2, Length - 2, Codec) and
           ReadSbcConfiguration(Codec, Configuration) and (Link.State in [StreamIdle, StreamDiscovering,
           StreamGettingCapabilities]) then
        begin
          Link.RemotePoint := Data[1] shr 2;
          Link.Codec := Codec;
          Link.Configuration := Configuration;
          PrepareEncoder;
          Link.State := StreamOpening;
          Answer(TransactionLabel, Signal, AvdtpAccept, nil, 0);
        end
        else
        begin
          { Category media codec, "unsupported configuration". }
          Reply[0] := CapabilityMediaCodec;
          Reply[1] := $29;
          Answer(TransactionLabel, Signal, AvdtpReject, @Reply[0], 2);
        end;
      end;
    AvdtpGetConfiguration:
      begin
        StartWriter(Writer, @Reply[0], SizeOf(Reply));
        PutStreamCapabilities(Writer, Link.Codec, False);
        Answer(TransactionLabel, Signal, AvdtpAccept, @Reply[0], Writer.Length);
      end;
    AvdtpOpen:
      begin
        Link.State := StreamWaitMedia;
        Answer(TransactionLabel, Signal, AvdtpAccept, nil, 0);
      end;
    AvdtpStart:
      begin
        if Link.State in [StreamOpen, StreamStarting] then
          StreamStarted;
        Answer(TransactionLabel, Signal, AvdtpAccept, nil, 0);
      end;
    AvdtpSuspend:
      begin
        if Link.State in [StreamStreaming, StreamSuspending] then
          Link.State := StreamOpen;
        Answer(TransactionLabel, Signal, AvdtpAccept, nil, 0);
      end;
    AvdtpClose, AvdtpAbort:
      begin
        Answer(TransactionLabel, Signal, AvdtpAccept, nil, 0);
        if Link.Media <> nil then
          CloseL2capChannel(Link.Media);
        Link.Media := nil;
        Link.State := StreamIdle;
      end;
    AvdtpDelayReport:
      Answer(TransactionLabel, Signal, AvdtpAccept, nil, 0);
  else
    Answer(TransactionLabel, Signal, AvdtpGeneralReject, nil, 0);
  end;
end;

procedure SignallingReceived(Channel: PL2capChannel; Data: PByte; Length: LongWord);
var
  TransactionLabel, PacketType, MessageType, Signal: Byte;
begin
  if (Length < 2) or (Channel <> Link.Signalling) then
    Exit;
  TransactionLabel := Data[0] shr 4;
  PacketType := (Data[0] shr 2) and 3;
  MessageType := Data[0] and 3;
  { Only single packets. }
  if PacketType <> 0 then
    Exit;
  Signal := Data[1] and $3F;
  if MessageType = AvdtpCommand then
    HandleCommand(TransactionLabel, Signal, Data + 2, Length - 2)
  else if Signal = Link.PendingSignal then
    HandleResponse(Signal, MessageType, Data + 2, Length - 2);
end;

procedure SignallingOpened(Channel: PL2capChannel);
begin
  if (Channel = Link.Signalling) and Channel^.Outgoing then
  begin
    Link.State := StreamDiscovering;
    SendCommand(AvdtpDiscover, 0);
  end;
end;

procedure ForgetLink;
var
  Device: PKnownDevice;
begin
  if not LinkInUse then
    Exit;
  Device := nil;
  if Link.Connection <> nil then
  begin
    Device := Link.Connection^.Device;
    Link.Connection^.Audio := nil;
  end;
  if Device <> nil then
    Device^.Flags := Device^.Flags and not BluetoothDeviceAudioActive;
  LinkInUse := False;
  Link.State := StreamIdle;
  Link.Connection := nil;
end;

procedure SignallingClosed(Channel: PL2capChannel);
begin
  if Channel <> Link.Signalling then
    Exit;
  Link.Signalling := nil;
  if Link.Media <> nil then
    CloseL2capChannel(Link.Media);
  Link.Media := nil;
  ForgetLink;
end;

procedure MediaOpened(Channel: PL2capChannel);
begin
  if Channel = Link.Media then
    MediaReady;
end;

procedure MediaClosed(Channel: PL2capChannel);
begin
  if Channel <> Link.Media then
    Exit;
  Link.Media := nil;
  if Link.State >= StreamWaitMedia then
    Link.State := StreamIdle;
end;

procedure MediaReceived(Channel: PL2capChannel; Data: PByte; Length: LongWord);
begin
end;

function AcceptAvdtp(Channel: PL2capChannel): Boolean;
begin
  Result := False;
  if not IsPaired(Channel^.Connection^.Device) then
    Exit;
  if not LinkInUse then
  begin
    ZeroMemory(@Link, SizeOf(Link));
    LinkInUse := True;
    Link.Connection := Channel^.Connection;
    Link.Connection^.Audio := @Link;
    Link.Signalling := Channel;
    Channel^.Handlers := @SignallingHandlers;
    Result := True;
  end
  else if (Link.Connection = Channel^.Connection) and (Link.Media = nil) and (Link.Signalling <> nil) then
  begin
    { The second channel is the media one. }
    Link.Media := Channel;
    Channel^.Handlers := @MediaHandlers;
    Result := True;
  end;
end;

procedure ConnectAudio(Connection: PConnection);
begin
  if LinkInUse or Connection^.IsLe then
    Exit;
  ZeroMemory(@Link, SizeOf(Link));
  LinkInUse := True;
  Link.Connection := Connection;
  Connection^.Audio := @Link;
  Link.Signalling := OpenL2capChannel(Connection, PsmAvdtp, @SignallingHandlers, nil);
  if Link.Signalling = nil then
    ForgetLink;
end;

procedure StopAudioOnConnection(Connection: PConnection);
begin
  if LinkInUse and (Link.Connection = Connection) then
  begin
    Link.Signalling := nil;
    Link.Media := nil;
    ForgetLink;
  end;
end;

{ --- Streaming ------------------------------------------------------------------- }

procedure ReadRing(Start: QWord; Count: LongWord; Destination: PSmallInt);
var
  Frame, Period, Offset: LongWord;
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
  begin
    Frame := LongWord((Start + Index) mod RingFrames);
    Period := Frame div AudioPeriodFrames;
    Offset := (Frame mod AudioPeriodFrames) * 4;
    Destination[Index * 2] := PSmallInt(Output^.Periods[Period] + Offset)^;
    Destination[Index * 2 + 1] := PSmallInt(Output^.Periods[Period] + Offset + 2)^;
  end;
end;

{ Media packets of ours waiting in the ACL queue. }
function QueuedMediaPackets: LongWord;
var
  Fragments: LongWord;
begin
  { A packet is this many fragments (with L2CAP's 4-byte header). }
  Fragments := (Link.PacketLength + 4 + AclFragmentLimit(False) - 1) div AclFragmentLimit(False);
  if Fragments = 0 then
    Fragments := 1;
  Result := QueuedAclFragments(Link.Connection^.Handle) div Fragments;
end;

procedure FlushPacket;
var
  Writer: TPacketWriter;
  BitpoolChanged: Boolean;
begin
  if Link.PacketFrames = 0 then
    Exit;
  StartWriter(Writer, @Link.Packet[0], MediaHeaderLength);
  PutMediaHeader(Writer, Link.Sequence, Link.Timestamp, Link.PacketFrames);
  { A packet that would wait behind several others is not sent (the
    radio is not keeping up); the bitpool follows. }
  if MediaPacketGoes(Link.Pacing, QueuedMediaPackets, UptimeMilliseconds, BitpoolChanged) and
     (FreeAclSlots > ReservedSlots) and SendOnChannel(Link.Media, @Link.Packet[0], Link.PacketLength) then
    Inc(Link.PacketsSent)
  else
    Inc(Link.PacketsDropped);
  Inc(Link.Sequence);
  Inc(Link.Timestamp, Link.PacketFrames * Link.FrameSamples);
  Link.PacketFrames := 0;
  Link.PacketLength := 0;
  if BitpoolChanged then
    FollowBitpool;
end;

procedure EncodeFrame;
var
  Length: LongWord;
begin
  if Link.PacketLength = 0 then
    Link.PacketLength := MediaHeaderLength;
  Length := EncodeSbcFrame(Link.Encoder, @Samples[0], @Link.Packet[Link.PacketLength],
    MaximumPacket - Link.PacketLength);
  if Length = 0 then
    Exit;
  Inc(Link.PacketLength, Length);
  Inc(Link.PacketFrames);
  if Link.PacketFrames >= Link.FramesPerPacket then
    FlushPacket;
end;

{ What the stream that ends went through, for a report on its sound:
    [bluetooth] A2DP stream suspended: 812 packets, 3 not sent, bitpool 51 (lowered 1, raised 0), clock moved on 0 times }
procedure WriteStreamSummary;
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('A2DP stream suspended: ');
  DebugWriteDecimal(Link.PacketsSent);
  DebugWrite(' packets, ');
  DebugWriteDecimal(Link.Pacing.Dropped);
  DebugWrite(' not sent, bitpool ');
  DebugWriteDecimal(Link.Pacing.Bitpool);
  DebugWrite(' (lowered ');
  DebugWriteDecimal(Link.Pacing.Lowered);
  DebugWrite(', raised ');
  DebugWriteDecimal(Link.Pacing.Raised);
  DebugWrite('), clock moved on ');
  DebugWriteDecimal(ClockResets);
  DebugWriteLine(' times');
  DebugEndMessage;
end;

procedure DriveSignalling;
begin
  if not LinkInUse or (Link.Signalling = nil) then
    Exit;
  if Playing and WantsStart and (Link.State = StreamOpen) then
  begin
    WantsStart := False;
    Link.State := StreamStarting;
    SendCommand(AvdtpStart, Link.RemotePoint);
  end
  else if not Playing and (Link.State = StreamStreaming) then
  begin
    FlushPacket;
    WriteStreamSummary;
    Link.State := StreamSuspending;
    SendCommand(AvdtpSuspend, Link.RemotePoint);
  end;
end;

function ServiceBluetoothAudio: Boolean;
var
  Now: QWord;
  Due: QWord;
  Readable: QWord;
  Chunk: LongWord;
  PeriodBefore: QWord;
  Streaming: Boolean;
begin
  DriveSignalling;
  Result := Playing;
  if not Playing or (Output = nil) then
    Exit;
  Now := UptimeMilliseconds;
  Due := (Now - PlayStart) * (AudioOutputRate div 1000);
  { Held up for long (the thread, or the mixer): the time is lost, the
    sound goes on from where it was rather than jump ahead into periods
    the mixer has not written. }
  if Due > PlayedFrames + AudioOutputRate div 4 then
  begin
    PlayStart := Now - PlayedFrames div (AudioOutputRate div 1000);
    Due := PlayedFrames;
    Inc(ClockResets);
  end;
  { Only what the mixer has written. }
  Readable := ReadableFrames(PlayedFrames, Due, AudioFramesMixed(Output));
  Streaming := LinkInUse and (Link.State = StreamStreaming) and (Link.Media <> nil) and (Link.FrameSamples > 0);
  if Streaming then
    Chunk := Link.FrameSamples
  else
    Chunk := 128;
  while PlayedFrames + Chunk <= Readable do
  begin
    if Streaming then
    begin
      ReadRing(PlayedFrames, Chunk, @Samples[0]);
      EncodeFrame;
    end;
    PeriodBefore := PlayedFrames div AudioPeriodFrames;
    Inc(PlayedFrames, Chunk);
    if PlayedFrames div AudioPeriodFrames <> PeriodBefore then
      AudioPeriodsElapsed(Output);
  end;
end;

procedure StartAudioHandlers;
begin
  SignallingHandlers.Opened := @SignallingOpened;
  SignallingHandlers.Received := @SignallingReceived;
  SignallingHandlers.Closed := @SignallingClosed;
  MediaHandlers.Opened := @MediaOpened;
  MediaHandlers.Received := @MediaReceived;
  MediaHandlers.Closed := @MediaClosed;
  RegisterL2capServer(PsmAvdtp, @AcceptAvdtp);
end;

end.
