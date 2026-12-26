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
  AVDTP signalling for the A2DP source, as BlueZ's avdtp.c and a2dp.c
  do it in bluetoothd: one stream end point (an audio source taking
  SBC, OurStreamEndPoint); as initiator Discover, Get (All)
  Capabilities of each free audio sink, Set Configuration with the SBC
  configuration chosen (Bluetooth.A2dpCodec, 48 kHz as the mixer
  runs), Open, then the media channel (the second L2CAP channel on PSM
  25); as acceptor the same commands answered. Once the media channel
  is open the session hands it to the kernel's A2DP source
  (OnMediaReady with TAbiA2dpConfiguration), which encodes the mixer's
  sound there; Start and Suspend follow what the kernel says the mixer
  wants (WantStreaming), and OnStreaming tells the kernel what was
  agreed.

  Transactions: one command of ours outstanding at a time, labels
  0..15, REQ_TIMEOUT (6 s) for an answer, after which the stream is
  aborted (avdtp.c's request_timeout). Fragmented signalling packets
  (start, continue, end) are not taken: no command of this profile
  needs them at the signalling MTU of 672.
}
unit BluetoothService.Avdtp;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  PendingBluetoothAbi,
  Bluetooth.Packets,
  Bluetooth.SbcFrames,
  Bluetooth.A2dpCodec,
  BluetoothService.Links;

const
  { avdtp.c. }
  AvdtpRequestTimeout = 6000;
  { avdtp.h's error codes. }
  AvdtpErrorBadLength = $11;
  AvdtpErrorBadAcceptorEndPoint = $12;
  AvdtpErrorEndPointInUse = $13;
  AvdtpErrorNotSupportedCommand = $19;
  AvdtpErrorUnsupportedConfiguration = $29;
  AvdtpErrorBadState = $31;
  AvdtpPacketSingle = 0;
  { A2DP's sampling frequency of the configuration (the mixer's). }
  A2dpSamplingFrequency = 48000;

type
  TAvdtpState = (
    StreamIdle,
    StreamDiscovering,
    StreamGettingCapabilities,
    StreamConfiguring,
    StreamConfigured,
    StreamOpening,
    { Open accepted: the media channel is being opened (by us or them). }
    StreamWaitMedia,
    StreamOpen,
    StreamStarting,
    StreamStreaming,
    StreamSuspending,
    StreamClosing,
    StreamAborted);

  TAvdtpMediaReady = procedure(const Configuration: TAbiA2dpConfiguration) of object;
  TAvdtpStreaming = procedure(Streaming: Boolean) of object;
  TAvdtpNotify = procedure of object;

  TAvdtpSource = class
  private
    FLabel: Byte;
    FPendingLabel: Byte;
    FPendingSignal: Byte;
    FPendingSince: QWord;
    FPoints: array[0..7] of TStreamEndPoint;
    FPointCount: Integer;
    FPointIndex: Integer;
    FWanted: Boolean;
    procedure SendCommand(Signal: Byte; const Parameters: array of Byte);
    procedure Answer(TransactionLabel, Signal, MessageType: Byte; const Parameters: array of Byte);
    procedure AnswerWriter(TransactionLabel, Signal: Byte; const Writer: TPacketWriter);
    procedure NextCapabilities;
    procedure SendSetConfiguration;
    procedure HandleResponse(Signal, MessageType: Byte; Data: PByte; Length: LongWord);
    procedure HandleCommand(TransactionLabel, Signal: Byte; Data: PByte; Length: LongWord);
    procedure FollowWanted;
    procedure SetStreamingState(Streaming: Boolean);
  public
    Signalling: TBluetoothChannel;
    State: TAvdtpState;
    RemotePoint: Byte;
    Codec: TSbcCodecBytes;
    Configuration: TSbcConfiguration;
    { Why the stream went (a text for the log), empty while it lives. }
    Failure: string;
    OnOpenMedia: TAvdtpNotify;
    OnMediaReady: TAvdtpMediaReady;
    OnStreaming: TAvdtpStreaming;
    constructor Create(Channel: TBluetoothChannel);
    { As initiator: Discover. }
    procedure Connect(Now: QWord);
    procedure Received(Data: PByte; Length: LongWord; Now: QWord);
    { The media transport channel came open. }
    procedure MediaOpened;
    procedure MediaClosed;
    { What the kernel says the mixer wants: Start (True) or Suspend. }
    procedure WantStreaming(Wanted: Boolean; Now: QWord);
    { A stream that lived through the service's restart (the kernel's
      ControlL2capGetA2dp). }
    procedure Restore(const Agreed: TAbiA2dpConfiguration);
    procedure Close(Now: QWord);
    procedure Tick(Now: QWord);
    function A2dpConfiguration: TAbiA2dpConfiguration;
    function WaitsForMedia: Boolean;
  end;

{ The TAbiA2dpConfiguration of an SBC configuration and its codec
  bytes (min and max bitpool in bytes 2 and 3). }
function A2dpConfigurationOf(const Configuration: TSbcConfiguration; const Codec: TSbcCodecBytes;
  LocalPoint, RemotePoint: Byte): TAbiA2dpConfiguration;

implementation

function A2dpConfigurationOf(const Configuration: TSbcConfiguration; const Codec: TSbcCodecBytes;
  LocalPoint, RemotePoint: Byte): TAbiA2dpConfiguration;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.SamplingFrequency := A2dpSamplingFrequency;
  Result.ChannelMode := Configuration.ChannelMode;
  Result.Blocks := Configuration.Blocks;
  Result.Subbands := Configuration.Subbands;
  Result.Allocation := Configuration.Allocation;
  Result.MinimumBitpool := Codec[2];
  Result.MaximumBitpool := Codec[3];
  Result.Bitpool := Configuration.Bitpool;
  Result.LocalEndPoint := LocalPoint;
  Result.RemoteEndPoint := RemotePoint;
end;

constructor TAvdtpSource.Create(Channel: TBluetoothChannel);
begin
  inherited Create;
  Signalling := Channel;
  State := StreamIdle;
end;

procedure TAvdtpSource.SendCommand(Signal: Byte; const Parameters: array of Byte);
var
  Packet: array[0..63] of Byte;
  Index: Integer;
begin
  FLabel := (FLabel + 1) and $0F;
  Packet[0] := (FLabel shl 4) or (AvdtpPacketSingle shl 2) or AvdtpCommand;
  Packet[1] := Signal;
  for Index := 0 to High(Parameters) do
    Packet[2 + Index] := Parameters[Index];
  FPendingLabel := FLabel;
  FPendingSignal := Signal;
  Signalling.Send(@Packet[0], 2 + Length(Parameters));
end;

procedure TAvdtpSource.Answer(TransactionLabel, Signal, MessageType: Byte; const Parameters: array of Byte);
var
  Packet: array[0..63] of Byte;
  Index: Integer;
begin
  Packet[0] := (TransactionLabel shl 4) or (AvdtpPacketSingle shl 2) or MessageType;
  Packet[1] := Signal;
  for Index := 0 to High(Parameters) do
    Packet[2 + Index] := Parameters[Index];
  Signalling.Send(@Packet[0], 2 + Length(Parameters));
end;

procedure TAvdtpSource.AnswerWriter(TransactionLabel, Signal: Byte; const Writer: TPacketWriter);
var
  Parameters: array of Byte;
begin
  SetLength(Parameters, Writer.Length);
  if Writer.Length > 0 then
    Move(Writer.Data^, Parameters[0], Writer.Length);
  Answer(TransactionLabel, Signal, AvdtpAccept, Parameters);
end;

procedure TAvdtpSource.Connect(Now: QWord);
begin
  if State <> StreamIdle then
    Exit;
  Failure := '';
  State := StreamDiscovering;
  FPendingSince := Now;
  SendCommand(AvdtpDiscover, []);
end;

procedure TAvdtpSource.NextCapabilities;
var
  Signal: Byte;
begin
  while FPointIndex < FPointCount do
  begin
    if FPoints[FPointIndex].IsSink and not FPoints[FPointIndex].InUse and
       (FPoints[FPointIndex].MediaType = MediaTypeAudio) then
    begin
      State := StreamGettingCapabilities;
      { a2dp.c asks Get All Capabilities of an AVDTP 1.3 device; the
        answer of Get Capabilities is the same for SBC. }
      Signal := AvdtpGetCapabilities;
      SendCommand(Signal, [FPoints[FPointIndex].Identifier shl 2]);
      Exit;
    end;
    Inc(FPointIndex);
  end;
  Failure := 'the device has no free audio sink that takes SBC at 48 kHz';
  State := StreamIdle;
end;

procedure TAvdtpSource.SendSetConfiguration;
var
  Writer: TPacketWriter;
  Buffer: array[0..31] of Byte;
  Parameters: array of Byte;
begin
  StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
  PutByte(Writer, RemotePoint shl 2);
  PutByte(Writer, OurStreamEndPoint shl 2);
  PutStreamCapabilities(Writer, Codec, False);
  SetLength(Parameters, Writer.Length);
  Move(Buffer[0], Parameters[0], Writer.Length);
  SendCommand(AvdtpSetConfiguration, Parameters);
end;

procedure TAvdtpSource.SetStreamingState(Streaming: Boolean);
begin
  if Streaming then
    State := StreamStreaming
  else
    State := StreamOpen;
  if Assigned(OnStreaming) then
    OnStreaming(Streaming);
end;

procedure TAvdtpSource.HandleResponse(Signal, MessageType: Byte; Data: PByte; Length: LongWord);
var
  Capability: TSbcCodecBytes;
begin
  FPendingSignal := 0;
  if MessageType <> AvdtpAccept then
  begin
    case State of
      StreamGettingCapabilities:
        begin
          Inc(FPointIndex);
          NextCapabilities;
        end;
      StreamStarting:
        State := StreamOpen;
      StreamSuspending:
        State := StreamStreaming;
    else
      begin
        Failure := Format('signal %d refused', [Signal]);
        State := StreamIdle;
      end;
    end;
    Exit;
  end;
  case Signal of
    AvdtpDiscover:
      if State = StreamDiscovering then
      begin
        FPointCount := ParseStreamEndPoints(Data, Length, FPoints);
        FPointIndex := 0;
        NextCapabilities;
      end;
    AvdtpGetCapabilities, AvdtpGetAllCapabilities:
      if State = StreamGettingCapabilities then
      begin
        if FindSbcCapability(Data, Length, Capability) and
           ChooseSbcConfiguration(Capability, Configuration, Codec) then
        begin
          RemotePoint := FPoints[FPointIndex].Identifier;
          State := StreamConfiguring;
          SendSetConfiguration;
        end
        else
        begin
          Inc(FPointIndex);
          NextCapabilities;
        end;
      end;
    AvdtpSetConfiguration:
      if State = StreamConfiguring then
      begin
        State := StreamOpening;
        SendCommand(AvdtpOpen, [RemotePoint shl 2]);
      end;
    AvdtpOpen:
      if State = StreamOpening then
      begin
        { The initiator of Open opens the media channel (AVDTP 6.11). }
        State := StreamWaitMedia;
        if Assigned(OnOpenMedia) then
          OnOpenMedia();
      end;
    AvdtpStart:
      if State = StreamStarting then
      begin
        SetStreamingState(True);
        FollowWanted;
      end;
    AvdtpSuspend:
      if State = StreamSuspending then
      begin
        SetStreamingState(False);
        FollowWanted;
      end;
    AvdtpClose, AvdtpAbort:
      State := StreamIdle;
  end;
end;

procedure TAvdtpSource.HandleCommand(TransactionLabel, Signal: Byte; Data: PByte; Length: LongWord);
var
  Buffer: array[0..31] of Byte;
  Writer: TPacketWriter;
  Offered: TSbcCodecBytes;
  Chosen: TSbcConfiguration;
  Point: Byte;
begin
  { Every command but Discover names a stream end point: ours. }
  Point := 0;
  if Length >= 1 then
    Point := Data[0] shr 2;
  if (Signal <> AvdtpDiscover) and (Signal <> AvdtpDelayReport) and (Signal <= AvdtpDelayReport) then
  begin
    if Length < 1 then
    begin
      Answer(TransactionLabel, Signal, AvdtpReject, [AvdtpErrorBadLength]);
      Exit;
    end;
    if Point <> OurStreamEndPoint then
    begin
      if Signal = AvdtpSetConfiguration then
        Answer(TransactionLabel, Signal, AvdtpReject, [0, AvdtpErrorBadAcceptorEndPoint])
      else
        Answer(TransactionLabel, Signal, AvdtpReject, [AvdtpErrorBadAcceptorEndPoint]);
      Exit;
    end;
  end;
  case Signal of
    AvdtpDiscover:
      { Ours: in use once configured; audio, source (SEP type 0). }
      Answer(TransactionLabel, Signal, AvdtpAccept,
        [(OurStreamEndPoint shl 2) or (Ord(State >= StreamConfigured) shl 1), MediaTypeAudio shl 4]);
    AvdtpGetCapabilities, AvdtpGetAllCapabilities:
      begin
        OurSbcCapability(Offered);
        StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
        PutStreamCapabilities(Writer, Offered, False);
        AnswerWriter(TransactionLabel, Signal, Writer);
      end;
    AvdtpSetConfiguration:
      if not (State in [StreamIdle, StreamDiscovering, StreamGettingCapabilities]) then
        Answer(TransactionLabel, Signal, AvdtpReject, [0, AvdtpErrorEndPointInUse])
      else if (Length >= 2) and FindSbcCapability(Data + 2, Length - 2, Offered) and
        ReadSbcConfiguration(Offered, Chosen) and (Chosen.FrequencyIndex = 3) then
      begin
        { The sink's own initiative ends ours (a2dp.c: the remote's
          configuration wins a collision). }
        FPendingSignal := 0;
        RemotePoint := Data[1] shr 2;
        Codec := Offered;
        Configuration := Chosen;
        State := StreamConfigured;
        Answer(TransactionLabel, Signal, AvdtpAccept, []);
      end
      else
        Answer(TransactionLabel, Signal, AvdtpReject, [CapabilityMediaCodec, AvdtpErrorUnsupportedConfiguration]);
    AvdtpGetConfiguration:
      if State < StreamConfigured then
        Answer(TransactionLabel, Signal, AvdtpReject, [AvdtpErrorBadState])
      else
      begin
        StartWriter(Writer, @Buffer[0], SizeOf(Buffer));
        PutStreamCapabilities(Writer, Codec, False);
        AnswerWriter(TransactionLabel, Signal, Writer);
      end;
    AvdtpReconfigure:
      { Only SBC at 48 kHz: nothing to change to (a2dp.c refuses a
        reconfiguration of an open stream it can't follow). }
      Answer(TransactionLabel, Signal, AvdtpReject, [CapabilityMediaCodec, AvdtpErrorUnsupportedConfiguration]);
    AvdtpOpen:
      if State <> StreamConfigured then
        Answer(TransactionLabel, Signal, AvdtpReject, [AvdtpErrorBadState])
      else
      begin
        State := StreamWaitMedia;
        Answer(TransactionLabel, Signal, AvdtpAccept, []);
      end;
    AvdtpStart:
      { A Start command carries the first SEID that failed when refused. }
      if not (State in [StreamOpen, StreamStarting, StreamStreaming]) then
        Answer(TransactionLabel, Signal, AvdtpReject, [OurStreamEndPoint shl 2, AvdtpErrorBadState])
      else
      begin
        Answer(TransactionLabel, Signal, AvdtpAccept, []);
        if State <> StreamStreaming then
        begin
          FPendingSignal := 0;
          SetStreamingState(True);
        end;
      end;
    AvdtpSuspend:
      if not (State in [StreamStreaming, StreamSuspending]) then
        Answer(TransactionLabel, Signal, AvdtpReject, [OurStreamEndPoint shl 2, AvdtpErrorBadState])
      else
      begin
        Answer(TransactionLabel, Signal, AvdtpAccept, []);
        FPendingSignal := 0;
        SetStreamingState(False);
      end;
    AvdtpClose:
      if State < StreamWaitMedia then
        Answer(TransactionLabel, Signal, AvdtpReject, [AvdtpErrorBadState])
      else
      begin
        Answer(TransactionLabel, Signal, AvdtpAccept, []);
        if State = StreamStreaming then
          SetStreamingState(False);
        State := StreamClosing;
      end;
    AvdtpAbort:
      begin
        Answer(TransactionLabel, Signal, AvdtpAccept, []);
        if State = StreamStreaming then
          SetStreamingState(False);
        State := StreamAborted;
      end;
    AvdtpDelayReport:
      Answer(TransactionLabel, Signal, AvdtpAccept, []);
    AvdtpSecurityControl:
      Answer(TransactionLabel, Signal, AvdtpReject, [AvdtpErrorNotSupportedCommand]);
  else
    Answer(TransactionLabel, Signal, AvdtpGeneralReject, []);
  end;
end;

procedure TAvdtpSource.Received(Data: PByte; Length: LongWord; Now: QWord);
var
  TransactionLabel, PacketType, MessageType, Signal: Byte;
begin
  if Length < 2 then
    Exit;
  TransactionLabel := Data[0] shr 4;
  PacketType := (Data[0] shr 2) and 3;
  MessageType := Data[0] and 3;
  if PacketType <> AvdtpPacketSingle then
    Exit;
  Signal := Data[1] and $3F;
  if MessageType = AvdtpCommand then
    HandleCommand(TransactionLabel, Signal, Data + 2, Length - 2)
  else if (FPendingSignal <> 0) and (Signal = FPendingSignal) and (TransactionLabel = FPendingLabel) then
  begin
    FPendingSince := Now;
    HandleResponse(Signal, MessageType, Data + 2, Length - 2);
  end;
end;

function TAvdtpSource.A2dpConfiguration: TAbiA2dpConfiguration;
begin
  Result := A2dpConfigurationOf(Configuration, Codec, OurStreamEndPoint, RemotePoint);
end;

function TAvdtpSource.WaitsForMedia: Boolean;
begin
  Result := State = StreamWaitMedia;
end;

procedure TAvdtpSource.MediaOpened;
begin
  if State <> StreamWaitMedia then
    Exit;
  State := StreamOpen;
  if Assigned(OnMediaReady) then
    OnMediaReady(A2dpConfiguration);
  FollowWanted;
end;

procedure TAvdtpSource.MediaClosed;
begin
  if State = StreamStreaming then
    SetStreamingState(False);
  if State >= StreamWaitMedia then
    State := StreamIdle;
end;

procedure TAvdtpSource.FollowWanted;
begin
  if FPendingSignal <> 0 then
    Exit;
  if FWanted and (State = StreamOpen) then
  begin
    State := StreamStarting;
    SendCommand(AvdtpStart, [RemotePoint shl 2]);
  end
  else if not FWanted and (State = StreamStreaming) then
  begin
    State := StreamSuspending;
    SendCommand(AvdtpSuspend, [RemotePoint shl 2]);
  end;
end;

procedure TAvdtpSource.WantStreaming(Wanted: Boolean; Now: QWord);
begin
  FWanted := Wanted;
  if FPendingSignal = 0 then
    FPendingSince := Now;
  FollowWanted;
end;

procedure TAvdtpSource.Restore(const Agreed: TAbiA2dpConfiguration);
begin
  RemotePoint := Agreed.RemoteEndPoint;
  FillChar(Configuration, SizeOf(Configuration), 0);
  Configuration.FrequencyIndex := 3;
  Configuration.ChannelMode := Agreed.ChannelMode;
  Configuration.Blocks := Agreed.Blocks;
  Configuration.Subbands := Agreed.Subbands;
  Configuration.Allocation := Agreed.Allocation;
  Configuration.Bitpool := Agreed.Bitpool;
  { The codec bytes as A2DP 4.3.2 puts them: 48 kHz is bit 4 of the
    frequency nibble; modes, blocks, subbands and allocation one bit
    each. }
  Codec[0] := $10 or (1 shl (3 - Agreed.ChannelMode));
  Codec[1] := (1 shl (7 - (Agreed.Blocks div 4 - 1))) or (Ord(Agreed.Subbands = 4) shl 3) or
    (Ord(Agreed.Subbands = 8) shl 2) or (Ord(Agreed.Allocation = SbcAllocationSnr) shl 1) or
    Ord(Agreed.Allocation = SbcAllocationLoudness);
  Codec[2] := Agreed.MinimumBitpool;
  Codec[3] := Agreed.MaximumBitpool;
  if Agreed.Streaming <> 0 then
    State := StreamStreaming
  else
    State := StreamOpen;
  FWanted := Agreed.Streaming <> 0;
end;

procedure TAvdtpSource.Close(Now: QWord);
begin
  if State in [StreamIdle, StreamClosing, StreamAborted] then
    Exit;
  FPendingSince := Now;
  if State >= StreamWaitMedia then
  begin
    State := StreamClosing;
    SendCommand(AvdtpClose, [RemotePoint shl 2]);
  end
  else
  begin
    State := StreamAborted;
    SendCommand(AvdtpAbort, [RemotePoint shl 2]);
  end;
end;

procedure TAvdtpSource.Tick(Now: QWord);
begin
  if (FPendingSignal = 0) or (Now < FPendingSince + AvdtpRequestTimeout) then
    Exit;
  { avdtp.c's request_timeout: no answer, the stream is aborted. }
  Failure := Format('no answer to signal %d', [FPendingSignal]);
  FPendingSignal := 0;
  if State = StreamStreaming then
    SetStreamingState(False);
  case State of
    StreamStarting:
      State := StreamOpen;
    StreamSuspending:
      State := StreamStreaming;
    StreamClosing, StreamAborted:
      State := StreamIdle;
  else
    begin
      State := StreamAborted;
      SendCommand(AvdtpAbort, [RemotePoint shl 2]);
      FPendingSignal := 0;
      State := StreamIdle;
    end;
  end;
end;

end.
