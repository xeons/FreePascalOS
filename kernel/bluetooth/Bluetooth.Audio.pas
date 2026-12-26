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
  A2DP source: headphones and speakers as a sound output, the media
  side of it. As Linux keeps the transport in the kernel and BlueZ the
  signalling in bluetoothd, here the signalling is the Bluetooth
  service's and the encoding stays with the mixer, so no period
  crosses into a process.

  The output (kind Bluetooth, Io.AudioOutput) is registered when the
  controller is found, so the mixer knows it from the start; with no
  headphones streaming it plays into nothing, at the pace of the clock.

  The Bluetooth service does AVDTP (Discover, Get Capabilities, Set
  Configuration, Open; profiles/audio/avdtp.c and a2dp.c), opens the
  media channel through /dev/l2cap and hands it here with the SBC
  configuration it agreed (ControlL2capHandToA2dp). While the output
  plays and the service has said the stream started (AVDTP Start
  accepted: SetMediaStreaming), the controller's thread takes the
  ring's frames as the clock goes, encodes them in SBC (Bluetooth.Sbc)
  and sends them in media packets on that channel. The mixer starting
  or stopping the output is told to the service
  (BluetoothEventMediaWanted) so it sends Start or Suspend; told again
  every 2 s while the two differ, so a restarted service catches up.
  The channel outlives the service: a crash does not stop the sound.

    [bluetooth] A2DP 'WH-1000XM4': SBC 48 kHz joint stereo, 16 blocks, 8 subbands, bitpool 53, 119-byte frames, 7 a packet
}
unit Bluetooth.Audio;

{$mode objfpc}
{$pointermath on}

interface

uses
  PendingBluetoothAbi,
  Bluetooth.Connections,
  Bluetooth.L2cap;

type
  { The media channel closed (the sink or the link went). }
  TMediaGone = procedure(Context: Pointer);

procedure StartBluetoothAudio;
{ The service hands an opened AVDTP media channel over with the SBC
  configuration agreed; False if one plays already or it is not
  usable. }
function TakeMediaChannel(Channel: PL2capChannel; const Configuration: TAbiA2dpConfiguration; Gone: TMediaGone;
  Context: Pointer): Boolean;
{ The service closes the stream: the channel is its own again. }
procedure ReleaseMediaChannel(Channel: PL2capChannel);
{ AVDTP Start accepted (True) or Suspend (False). }
procedure SetMediaStreaming(Channel: PL2capChannel; Streaming: Boolean);
function MediaChannelStreaming(Channel: PL2capChannel): Boolean;
function GetMediaConfiguration(Channel: PL2capChannel; out Configuration: TAbiA2dpConfiguration): Boolean;
procedure StopAudioOnConnection(Connection: PConnection);
{ The thread, lock held: encodes and sends what the clock says is due;
  True while the output plays (the thread then comes back soon). }
function ServiceBluetoothAudio: Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Clock,
  Io.AudioOutput,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.Devices,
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
  { How often the service is told again that the mixer and the stream
    differ. }
  WantedRepeatMilliseconds = 2000;

type
  PAudioLink = ^TAudioLink;
  TAudioLink = record
    Connection: PConnection;
    Media: PL2capChannel;
    Streaming: Boolean;
    Agreed: TAbiA2dpConfiguration;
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
    { What may wait to be sent, and the bitpool (Bluetooth.MediaPacing). }
    Pacing: TMediaPacing;
    { The bitpool the configuration chose (each start begins there). }
    NegotiatedBitpool: LongInt;
    Gone: TMediaGone;
    GoneContext: Pointer;
    { When the service was last told what the mixer wants. }
    WantedToldAt: QWord;
    WantedTold: Boolean;
  end;

var
  Output: PAudioOutput;
  { Set on the mixer's thread, read on ours. }
  Playing: Boolean;
  PlayStart: QWord;
  PlayedFrames: QWord;
  Link: TAudioLink;
  LinkInUse: Boolean;
  MediaHandlers: TChannelHandlers;
  Samples: array[0..2 * 16 * 8 - 1] of SmallInt;
  { Times the clock was moved on because the thread was held up. }
  ClockResets: QWord;

{ --- The output ------------------------------------------------------------------- }

procedure OutputStart(Context: Pointer);
begin
  PlayedFrames := 0;
  PlayStart := UptimeMilliseconds;
  Playing := True;
  if BluetoothController <> nil then
    WakeController(BluetoothController);
end;

procedure OutputStop(Context: Pointer);
begin
  Playing := False;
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

{ --- The media channel ------------------------------------------------------------ }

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
  if Link.Configuration.FrequencyIndex = 3 then
    DebugWrite(''': SBC 48 kHz ')
  else
    DebugWrite(''': SBC 44.1 kHz ');
  case Link.Configuration.ChannelMode of
    SbcModeJointStereo: DebugWrite('joint stereo');
    SbcModeStereo: DebugWrite('stereo');
    SbcModeDualChannel: DebugWrite('dual channel');
    SbcModeMono: DebugWrite('mono');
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

{ The agreed values as the encoder's configuration; False for values
  SBC does not have, or a rate the mixer does not play (48 kHz, there is
  no resampling here). }
function ConfigurationOf(const Agreed: TAbiA2dpConfiguration; out Configuration: TSbcConfiguration): Boolean;
begin
  ZeroMemory(@Configuration, SizeOf(Configuration));
  if Agreed.SamplingFrequency <> AudioOutputRate then
    Exit(False);
  Configuration.FrequencyIndex := 3;
  Result := (Agreed.ChannelMode <= SbcModeJointStereo) and (Agreed.Blocks in [4, 8, 12, 16]) and
    (Agreed.Subbands in [4, 8]) and (Agreed.Allocation <= SbcAllocationSnr) and (Agreed.Bitpool >= 2) and
    (Agreed.Bitpool <= Agreed.MaximumBitpool) and (Agreed.MinimumBitpool <= Agreed.Bitpool);
  Configuration.ChannelMode := Agreed.ChannelMode;
  Configuration.Blocks := Agreed.Blocks;
  Configuration.Subbands := Agreed.Subbands;
  Configuration.Allocation := Agreed.Allocation;
  Configuration.Bitpool := Agreed.Bitpool;
end;

procedure PrepareEncoder;
begin
  StartSbcEncoder(Link.Encoder, Link.Configuration);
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
  Link.Streaming := True;
  Link.Configuration.Bitpool := Link.NegotiatedBitpool;
  PrepareEncoder;
  FitFramesInPacket;
  Link.Sequence := 0;
  Link.PacketsSent := 0;
  ClockResets := 0;
  StartMediaPacing(Link.Pacing, Link.Agreed.MinimumBitpool, Link.Configuration.Bitpool, UptimeMilliseconds);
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

procedure SetAudioActive(Active: Boolean);
var
  Device: PKnownDevice;
begin
  if Link.Connection = nil then
    Exit;
  Device := Link.Connection^.Device;
  if Device = nil then
    Exit;
  if Active then
    Device^.Flags := Device^.Flags or BluetoothDeviceAudioActive or BluetoothDeviceIsAudio
  else
    Device^.Flags := Device^.Flags and not BluetoothDeviceAudioActive;
  PostBluetoothEvent(BluetoothEventProfiles, Device^.Address, Device^.AddressType, 0, Device^.Flags, 0,
    @Device^.Name[0]);
end;

procedure ForgetLink(TellOwner: Boolean);
var
  Gone: TMediaGone;
  Context: Pointer;
begin
  if not LinkInUse then
    Exit;
  SetAudioActive(False);
  if Link.Connection <> nil then
    Link.Connection^.Audio := nil;
  Gone := Link.Gone;
  Context := Link.GoneContext;
  LinkInUse := False;
  Link.Media := nil;
  Link.Connection := nil;
  Link.Streaming := False;
  if TellOwner and Assigned(Gone) then
    Gone(Context);
end;

procedure MediaOpened(Channel: PL2capChannel);
begin
end;

{ A sink sends nothing on the media channel (delay reports go on the
  signalling channel). }
procedure MediaReceived(Channel: PL2capChannel; Data: PByte; Length: LongWord);
begin
end;

procedure MediaClosed(Channel: PL2capChannel);
begin
  if LinkInUse and (Channel = Link.Media) then
    ForgetLink(True);
end;

function TakeMediaChannel(Channel: PL2capChannel; const Configuration: TAbiA2dpConfiguration; Gone: TMediaGone;
  Context: Pointer): Boolean;
var
  Sbc: TSbcConfiguration;
begin
  Result := False;
  if LinkInUse or not ChannelIsOpen(Channel) or not ConfigurationOf(Configuration, Sbc) then
    Exit;
  ZeroMemory(@Link, SizeOf(Link));
  LinkInUse := True;
  Link.Connection := Channel^.Connection;
  Link.Connection^.Audio := @Link;
  Link.Media := Channel;
  Link.Agreed := Configuration;
  Link.Agreed.Streaming := 0;
  Link.Configuration := Sbc;
  Link.NegotiatedBitpool := Sbc.Bitpool;
  Link.Gone := Gone;
  Link.GoneContext := Context;
  Channel^.Handlers := @MediaHandlers;
  Channel^.Context := @Link;
  PrepareEncoder;
  FitFramesInPacket;
  WriteStreamInfo;
  SetAudioActive(True);
  Result := True;
end;

procedure ReleaseMediaChannel(Channel: PL2capChannel);
begin
  if LinkInUse and (Channel = Link.Media) then
    ForgetLink(False);
end;

function MediaChannelStreaming(Channel: PL2capChannel): Boolean;
begin
  Result := LinkInUse and (Channel = Link.Media) and Link.Streaming;
end;

function GetMediaConfiguration(Channel: PL2capChannel; out Configuration: TAbiA2dpConfiguration): Boolean;
begin
  ZeroMemory(@Configuration, SizeOf(Configuration));
  Result := LinkInUse and (Channel = Link.Media);
  if not Result then
    Exit;
  Configuration := Link.Agreed;
  Configuration.Streaming := Ord(Link.Streaming);
  Configuration.Bitpool := Link.Configuration.Bitpool;
  Configuration.PacketsSent := LongWord(Link.PacketsSent);
  Configuration.PacketsDropped := LongWord(Link.Pacing.Dropped);
end;

procedure StopAudioOnConnection(Connection: PConnection);
begin
  if LinkInUse and (Link.Connection = Connection) then
    ForgetLink(True);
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
    Inc(Link.PacketsSent);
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

{ Tells the service what the mixer wants of the stream (Start or
  Suspend), once, and again every 2 s while the two differ. }
procedure DriveSignalling;
var
  Device: PKnownDevice;
  Now: QWord;
begin
  if not LinkInUse or (Link.Media = nil) then
    Exit;
  if Playing = Link.Streaming then
  begin
    Link.WantedTold := False;
    Exit;
  end;
  Now := UptimeMilliseconds;
  if Link.WantedTold and (Now - Link.WantedToldAt < WantedRepeatMilliseconds) then
    Exit;
  Link.WantedTold := True;
  Link.WantedToldAt := Now;
  Device := Link.Connection^.Device;
  if Device <> nil then
    PostBluetoothEvent(BluetoothEventMediaWanted, Device^.Address, Device^.AddressType, 0, Ord(Playing), 0,
      @Device^.Name[0]);
end;

procedure SetMediaStreaming(Channel: PL2capChannel; Streaming: Boolean);
begin
  if not LinkInUse or (Channel <> Link.Media) or (Streaming = Link.Streaming) then
    Exit;
  if Streaming then
    StreamStarted
  else
  begin
    FlushPacket;
    WriteStreamSummary;
    Link.Streaming := False;
  end;
  Link.WantedTold := False;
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
  Streaming := LinkInUse and Link.Streaming and (Link.Media <> nil) and (Link.FrameSamples > 0);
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
  MediaHandlers.Opened := @MediaOpened;
  MediaHandlers.Received := @MediaReceived;
  MediaHandlers.Closed := @MediaClosed;
end;

end.
