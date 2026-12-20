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
  The Hands-Free Profile 1.7's audio gateway (and the Headset
  Profile's), so a headset's microphone is a sound input: while
  something records from it (the input this unit registers), the
  headset's voice link is open and what it sends is decoded and put
  into the input's ring at 48 kHz.

  - The headset's hands-free record is looked up (SDP, service class
    111Eh; the headset profile's 1108h if it has none) and an RFCOMM
    channel opened to it, or the headset opens one to our gateway
    record's channel (Bluetooth.SdpServer).
  - The AT dialogue (Bluetooth.HandsFreeAt) sets up the service level
    connection; then, when audio is wanted, the codec connection
    (+BCS: mSBC when both sides have it, else CVSD) and the voice link
    (Bluetooth.Sco). A link set up with mSBC that fails is tried again
    with CVSD.
  - Each SCO packet received is answered with one of the same length
    (silence, as mSBC or CVSD), which keeps the headset's side paced as
    a phone's would be.
}
unit Bluetooth.HandsFree;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Connections;

procedure StartHandsFree;
{ The user connected an audio device: its hands-free unit too. }
procedure ConnectHandsFree(Connection: PConnection);
procedure StopHandsFreeOnConnection(Connection: PConnection);
{ The thread, lock held: opens or closes the voice link as recording
  starts and stops. }
procedure ServiceHandsFree;
{ Wideband speech on this controller (the WBS quirk, the setting and
  transparent SCO in its features). }
function WidebandSpeechAvailable: Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Io.AudioOutput,
  Io.AudioInput,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.Sdp,
  Bluetooth.SdpElements,
  Bluetooth.SdpServer,
  Bluetooth.Rfcomm,
  Bluetooth.ScoRules,
  Bluetooth.Sco,
  Bluetooth.HandsFreeAt,
  Bluetooth.SbcFrames,
  Bluetooth.SpeechStream,
  Debug.Output;

const
  LineCapacity = 256;
  RingBytes = AudioPeriodCount * AudioPeriodBytes;

type
  PGateway = ^TGateway;
  TGateway = record
    Connection: PConnection;
    Channel: PRfcommChannel;
    At: TAgState;
    Line: array[0..LineCapacity - 1] of Char;
    LineLength: LongWord;
    { The headset profile (no service level negotiation, CVSD). }
    IsHeadset: Boolean;
    { The voice link: being set up, and up. }
    AudioPending: Boolean;
    Link: PScoLink;
    { The headset asked for audio (AT+BCC, the HSP button). }
    AudioAsked: Boolean;
    TriedNarrowband: Boolean;
    Receiver: TSpeechReceiver;
    Sender: TSpeechSender;
    Answer: array[0..255] of Byte;
  end;

var
  RfcommHandlers: TRfcommHandlers;
  Input: PAudioInput;
  { Set by the capture side, acted on by our thread. }
  Capturing: Boolean;
  { Bytes written into the input's ring since it started. }
  Written: QWord;
  Gain: LongWord = 80;

function GatewayOf(Connection: PConnection): PGateway;
begin
  Result := PGateway(Connection^.HandsFree);
end;

procedure WriteGateway(Gateway: PGateway; Text: PChar);
var
  Device: PKnownDevice;
begin
  Device := Gateway^.Connection^.Device;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  if Gateway^.IsHeadset then
    DebugWrite('headset')
  else
    DebugWrite('hands-free');
  if (Device <> nil) and (Device^.Name[0] <> #0) then
  begin
    DebugWrite(' ''');
    DebugWrite(@Device^.Name[0]);
    DebugWrite('''');
  end;
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function WidebandSpeechAvailable: Boolean;
var
  Controller: PBluetoothController;
begin
  Controller := BluetoothController;
  Result := (Controller <> nil) and ((Controller^.Quirks and BluetoothQuirkWidebandSpeech) <> 0) and
    Controller^.Init.WidebandSpeechEnabled and ((Controller^.Init.Features[0, 2] and $08) <> 0);
end;

{ --- The input --------------------------------------------------------------- }

procedure InputStart(Context: Pointer);
begin
  Written := 0;
  Capturing := True;
  if BluetoothController <> nil then
    WakeController(BluetoothController);
end;

procedure InputStop(Context: Pointer);
begin
  Capturing := False;
  if BluetoothController <> nil then
    WakeController(BluetoothController);
end;

function InputPosition(Context: Pointer): LongWord;
begin
  Result := LongWord(Written mod RingBytes);
end;

procedure InputSetGain(Context: Pointer; Percent: LongWord);
begin
  Gain := Percent;
end;

{ 48 kHz stereo frames into the ring; a period filled is told. }
procedure WriteFrames(Context: Pointer; Frames: PSmallInt; Count: LongWord);
var
  Index: LongWord;
  Position: LongWord;
  Target: PSmallInt;
  Value: LongInt;
  Before: QWord;
begin
  if (Input = nil) or not Capturing or (Count = 0) then
    Exit;
  Before := Written div AudioPeriodBytes;
  for Index := 0 to Count * 2 - 1 do
  begin
    Position := LongWord(Written mod RingBytes);
    Target := PSmallInt(Input^.Periods[Position div AudioPeriodBytes] + Position mod AudioPeriodBytes);
    { The default gain (80 percent) passes the samples as they are. }
    Value := (LongInt(Frames[Index]) * LongInt(Gain)) div 80;
    if Value > 32767 then
      Value := 32767
    else if Value < -32768 then
      Value := -32768;
    Target^ := SmallInt(Value);
    Inc(Written, 2);
  end;
  if Written div AudioPeriodBytes <> Before then
    AudioInputPeriodsElapsed(Input);
end;

{ --- The voice link ----------------------------------------------------------- }

procedure SendAt(Gateway: PGateway; const Output: TAtOutput);
begin
  if (Output.Length > 0) and (Gateway^.Channel <> nil) then
    SendRfcomm(Gateway^.Channel, PByte(@Output.Text[0]), Output.Length);
end;

{ The audio link is wanted: the codec connection first when codecs are
  negotiated, else the link itself (CVSD). }
procedure OpenAudio(Gateway: PGateway);
var
  Output: TAtOutput;
  Codec: Byte;
begin
  if (Gateway^.Link <> nil) or Gateway^.AudioPending or not Gateway^.At.ServiceLevelUp then
    Exit;
  Gateway^.AudioPending := True;
  if not Gateway^.IsHeadset and CodecNegotiationUsed(Gateway^.At) then
  begin
    Codec := PreferredCodec(Gateway^.At);
    if Gateway^.TriedNarrowband then
      Codec := CodecCvsd;
    ProposeCodec(Gateway^.At, Codec, Output);
    SendAt(Gateway, Output);
    Exit;
  end;
  Gateway^.At.SelectedCodec := CodecCvsd;
  if not ConnectSco(Gateway^.Connection, ScoCodecCvsd) then
    Gateway^.AudioPending := False;
end;

procedure CloseAudio(Gateway: PGateway);
begin
  Gateway^.AudioAsked := False;
  if Gateway^.Link <> nil then
    DisconnectSco(Gateway^.Link);
end;

procedure CodecConfirmed(Gateway: PGateway);
var
  Codec: TScoCodec;
begin
  if Gateway^.At.SelectedCodec = CodecMsbc then
    Codec := ScoCodecTransparent
  else
    Codec := ScoCodecCvsd;
  if not ConnectSco(Gateway^.Connection, Codec) then
    Gateway^.AudioPending := False;
end;

function ScoAccept(Connection: PConnection; out Codec: TScoCodec): Boolean;
var
  Gateway: PGateway;
begin
  Codec := ScoCodecCvsd;
  Gateway := GatewayOf(Connection);
  Result := (Gateway <> nil) and Gateway^.At.ServiceLevelUp;
  if Result and (Gateway^.At.SelectedCodec = CodecMsbc) then
    Codec := ScoCodecTransparent;
end;

procedure ScoOpened(Link: PScoLink);
var
  Gateway: PGateway;
  Wideband: Boolean;
begin
  Gateway := GatewayOf(Link^.Connection);
  if Gateway = nil then
  begin
    DisconnectSco(Link);
    Exit;
  end;
  Gateway^.Link := Link;
  Gateway^.AudioPending := False;
  Wideband := Link^.Codec = ScoCodecTransparent;
  StartSpeechReceiver(Gateway^.Receiver, Wideband);
  StartSpeechSender(Gateway^.Sender, Wideband);
  if Wideband then
    WriteGateway(Gateway, 'microphone on, mSBC (16 kHz)')
  else
    WriteGateway(Gateway, 'microphone on, CVSD (8 kHz)');
end;

procedure ScoFailed(Connection: PConnection; Status: Byte);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Connection);
  if Gateway = nil then
    Exit;
  Gateway^.AudioPending := False;
  { mSBC refused: CVSD next time round (HFP 1.7, 5.7.6). }
  if (Gateway^.At.SelectedCodec = CodecMsbc) and not Gateway^.TriedNarrowband then
  begin
    Gateway^.TriedNarrowband := True;
    if Capturing or Gateway^.AudioAsked then
      OpenAudio(Gateway);
    Exit;
  end;
  WriteGateway(Gateway, 'the voice link could not be set up');
end;

procedure ScoClosed(Link: PScoLink; Reason: Byte);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Link^.Connection);
  if (Gateway = nil) or (Gateway^.Link <> Link) then
    Exit;
  Gateway^.Link := nil;
  Gateway^.AudioAsked := False;
  WriteGateway(Gateway, 'microphone off');
end;

procedure ScoReceived(Link: PScoLink; Data: PByte; Length: LongWord);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Link^.Connection);
  if (Gateway = nil) or (Gateway^.Link <> Link) or (Length > SizeOf(Gateway^.Answer)) then
    Exit;
  ReceiveSpeech(Gateway^.Receiver, Data, Length, @WriteFrames, nil);
  NextSpeechPacket(Gateway^.Sender, @Gateway^.Answer[0], Length);
  SendScoData(Link, @Gateway^.Answer[0], Length);
end;

{ --- The AT dialogue ------------------------------------------------------------ }

procedure TakeActions(Gateway: PGateway; Actions: LongWord);
begin
  if (Actions and AtActionServiceLevelUp) <> 0 then
  begin
    if CodecNegotiationUsed(Gateway^.At) and (PreferredCodec(Gateway^.At) = CodecMsbc) then
      WriteGateway(Gateway, 'service level connection up, CVSD and mSBC')
    else
      WriteGateway(Gateway, 'service level connection up, CVSD');
    if Capturing then
      OpenAudio(Gateway);
  end;
  if (Actions and AtActionCodecConfirmed) <> 0 then
    CodecConfirmed(Gateway);
  if ((Actions and AtActionCodecRefused) <> 0) and Gateway^.AudioPending then
  begin
    Gateway^.AudioPending := False;
    if not Gateway^.TriedNarrowband then
    begin
      Gateway^.TriedNarrowband := True;
      OpenAudio(Gateway);
    end;
  end;
  if (Actions and AtActionAudioWanted) <> 0 then
  begin
    Gateway^.AudioAsked := True;
    OpenAudio(Gateway);
  end;
  if (Actions and AtActionHeadsetButton) <> 0 then
  begin
    if Gateway^.Link <> nil then
      CloseAudio(Gateway)
    else
    begin
      Gateway^.AudioAsked := True;
      OpenAudio(Gateway);
    end;
  end;
end;

procedure ChannelReceived(Channel: PRfcommChannel; Data: PByte; Length: LongWord);
var
  Gateway: PGateway;
  Index: LongWord;
  Output: TAtOutput;
begin
  Gateway := PGateway(Channel^.Context);
  if Gateway = nil then
    Exit;
  for Index := 1 to Length do
  begin
    if Char(Data[Index - 1]) = #13 then
    begin
      HandleAtLine(Gateway^.At, @Gateway^.Line[0], Gateway^.LineLength, Output);
      Gateway^.LineLength := 0;
      SendAt(Gateway, Output);
      TakeActions(Gateway, Output.Actions);
    end
    else if Gateway^.LineLength < LineCapacity then
    begin
      Gateway^.Line[Gateway^.LineLength] := Char(Data[Index - 1]);
      Inc(Gateway^.LineLength);
    end;
  end;
end;

procedure ChannelOpened(Channel: PRfcommChannel);
var
  Gateway: PGateway;
begin
  Gateway := PGateway(Channel^.Context);
  if Gateway = nil then
    Exit;
  if Gateway^.IsHeadset then
  begin
    { The headset profile has no service level negotiation. }
    Gateway^.At.ServiceLevelUp := True;
    WriteGateway(Gateway, 'connected (headset profile), CVSD');
    if Capturing then
      OpenAudio(Gateway);
  end;
end;

procedure FreeGateway(Gateway: PGateway);
begin
  if Gateway^.Link <> nil then
    DisconnectSco(Gateway^.Link);
  Gateway^.Connection^.HandsFree := nil;
  FreeKernelMemory(Gateway);
end;

procedure ChannelClosed(Channel: PRfcommChannel);
var
  Gateway: PGateway;
begin
  Gateway := PGateway(Channel^.Context);
  if (Gateway = nil) or (Gateway^.Channel <> Channel) then
    Exit;
  Gateway^.Channel := nil;
  WriteGateway(Gateway, 'disconnected');
  FreeGateway(Gateway);
end;

function NewGateway(Connection: PConnection): PGateway;
begin
  Result := PGateway(AllocateZeroedKernelMemory(SizeOf(TGateway)));
  if Result = nil then
    Exit;
  Result^.Connection := Connection;
  StartAgState(Result^.At, WidebandSpeechAvailable);
  Connection^.HandsFree := Result;
end;

{ A hands-free unit (or headset) opened a channel to our gateway. }
function AcceptGateway(Channel: PRfcommChannel): Boolean;
var
  Gateway: PGateway;
  Pending: PRfcommChannel;
begin
  Result := False;
  Gateway := GatewayOf(Channel^.Connection);
  if Gateway = nil then
  begin
    Gateway := NewGateway(Channel^.Connection);
    if Gateway = nil then
      Exit;
  end
  else
  begin
    if (Gateway^.Channel <> nil) and (Gateway^.Channel^.State = RfcommChannelOpen) then
      Exit;
    { Ours was still on its way: theirs is taken instead. }
    Pending := Gateway^.Channel;
    Gateway^.Channel := nil;
    if Pending <> nil then
    begin
      Pending^.Context := nil;
      CloseRfcommChannel(Pending);
    end;
  end;
  Gateway^.Channel := Channel;
  Channel^.Handlers := @RfcommHandlers;
  Channel^.Context := Gateway;
  Result := True;
end;

procedure ServiceFound(Connection: PConnection; Found: Boolean; Channel: Byte; Features: Word); forward;

procedure HeadsetFound(Connection: PConnection; Found: Boolean; Channel: Byte; Features: Word);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Connection);
  if (Gateway = nil) or (Gateway^.Channel <> nil) then
    Exit;
  if not Found then
  begin
    FreeGateway(Gateway);
    Exit;
  end;
  Gateway^.IsHeadset := True;
  Gateway^.Channel := OpenRfcommChannel(Connection, Channel, @RfcommHandlers, Gateway);
  if Gateway^.Channel = nil then
    FreeGateway(Gateway);
end;

procedure ServiceFound(Connection: PConnection; Found: Boolean; Channel: Byte; Features: Word);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Connection);
  if (Gateway = nil) or (Gateway^.Channel <> nil) then
    Exit;
  if not Found then
  begin
    { No hands-free record: perhaps the headset profile. }
    if not QueryRfcommService(Connection, UuidHeadset, @HeadsetFound) then
      FreeGateway(Gateway);
    Exit;
  end;
  Gateway^.Channel := OpenRfcommChannel(Connection, Channel, @RfcommHandlers, Gateway);
  if Gateway^.Channel = nil then
    FreeGateway(Gateway);
end;

procedure ConnectHandsFree(Connection: PConnection);
var
  Gateway: PGateway;
begin
  if Connection^.IsLe or (GatewayOf(Connection) <> nil) then
    Exit;
  Gateway := NewGateway(Connection);
  if Gateway = nil then
    Exit;
  if not QueryRfcommService(Connection, UuidHandsFree, @ServiceFound) then
    FreeGateway(Gateway);
end;

procedure StopHandsFreeOnConnection(Connection: PConnection);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Connection);
  if Gateway = nil then
    Exit;
  if Gateway^.Channel <> nil then
    Gateway^.Channel^.Context := nil;
  { Its links go with the connection. }
  Gateway^.Link := nil;
  FreeGateway(Gateway);
end;

procedure ServiceHandsFree;
var
  Index: Integer;
  Gateway: PGateway;
begin
  for Index := 0 to MaximumConnections - 1 do
  begin
    if not Connections[Index].InUse then
      Continue;
    Gateway := GatewayOf(@Connections[Index]);
    if (Gateway = nil) or not Gateway^.At.ServiceLevelUp then
      Continue;
    if Capturing and (Gateway^.Link = nil) and not Gateway^.AudioPending then
      OpenAudio(Gateway)
    else if not Capturing and not Gateway^.AudioAsked and (Gateway^.Link <> nil) and
      (Gateway^.Link^.State = ScoLinkOpen) then
      CloseAudio(Gateway);
    { The first gateway serves the input. }
    Break;
  end;
end;

procedure StartHandsFree;
var
  Sco: TScoHandlers;
  Routines: TAudioInputRoutines;
begin
  RfcommHandlers.Opened := @ChannelOpened;
  RfcommHandlers.Received := @ChannelReceived;
  RfcommHandlers.Closed := @ChannelClosed;
  RegisterRfcommServer(HandsFreeGatewayChannel, @AcceptGateway);
  Sco.Accept := @ScoAccept;
  Sco.Opened := @ScoOpened;
  Sco.Failed := @ScoFailed;
  Sco.Closed := @ScoClosed;
  Sco.Received := @ScoReceived;
  SetScoHandlers(Sco);
  Routines.Start := @InputStart;
  Routines.Stop := @InputStop;
  Routines.Position := @InputPosition;
  Routines.SetGain := @InputSetGain;
  if Input = nil then
    Input := RegisterAudioInput(Routines, nil);
end;

end.
