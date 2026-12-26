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
  The hands-free and headset profiles' voice side (as Linux's sco.c
  keeps the links in the kernel and the AT commands are user space's,
  PipeWire's backend-native.c): the Bluetooth service runs the RFCOMM
  AT dialogue (the service level connection, +BCS's codec connection)
  and binds its state here (BindVoice); this unit makes the headset's
  microphone a sound input. While something records from it, the
  service is told (BluetoothEventVoiceWanted), does the codec
  connection and asks for the voice link (ConnectVoice); what the
  headset sends is decoded and put into the input's ring at 48 kHz.
  The headset's own voice link is accepted with the bound codec.
  - Each SCO packet received is answered with one of the same length
    (silence, as mSBC or CVSD), which keeps the headset's side paced as
    a phone's would be.
  - The link's coming, failing (the service tries CVSD after mSBC, HFP
    1.7 5.7.6) and going are told (BluetoothEventVoiceState).
}
unit Bluetooth.HandsFree;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  PendingBluetoothAbi,
  Bluetooth.Connections;

procedure StartHandsFree;
{ /dev/bluetooth's requests (stack's lock held). }
function BindVoice(const Voice: TAbiBluetoothVoice): LongInt;
function ConnectVoice(const Voice: TAbiBluetoothVoice): LongInt;
function DisconnectVoice(const Voice: TAbiBluetoothVoice): LongInt;
{ BluetoothVoiceCodec* bits the controller can carry. }
function VoiceCodecs: LongWord;
procedure StopHandsFreeOnConnection(Connection: PConnection);
{ The thread, lock held: tells the service when recording starts and
  stops. }
procedure ServiceHandsFree;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Io.AudioOutput,
  Io.AudioInput,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.ScoRules,
  Bluetooth.Sco,
  Bluetooth.SbcFrames,
  Bluetooth.SpeechStream,
  Bluetooth.UserEvents,
  Debug.Output;

const
  RingBytes = AudioPeriodCount * AudioPeriodBytes;
  WantedRepeatMilliseconds = 2000;

type
  PGateway = ^TGateway;
  TGateway = record
    Connection: PConnection;
    { The service's binding: BluetoothVoice* flags, the codec chosen. }
    Flags: LongWord;
    Codec: LongWord;
    { The voice link: being set up, and up. }
    AudioPending: Boolean;
    Link: PScoLink;
    { The service was told the input's state (and when). }
    WantedTold: Boolean;
    WantedToldAt: QWord;
    Receiver: TSpeechReceiver;
    Sender: TSpeechSender;
    Answer: array[0..255] of Byte;
  end;

var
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
  if (Gateway^.Flags and BluetoothVoiceHeadset) <> 0 then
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
  Index: Integer;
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

function GatewayFor(const Address: TAbiBluetoothAddress): PGateway;
var
  Index: Integer;
  Wanted: TBluetoothAddress;
begin
  Move(Address[0], Wanted[0], 6);
  for Index := 0 to MaximumConnections - 1 do
    if Connections[Index].InUse and not Connections[Index].IsLe and
       SameBluetoothAddress(Connections[Index].Address, Wanted) then
      Exit(GatewayOf(@Connections[Index]));
  Result := nil;
end;

function ConnectionFor(const Address: TAbiBluetoothAddress): PConnection;
var
  Index: Integer;
  Wanted: TBluetoothAddress;
begin
  Move(Address[0], Wanted[0], 6);
  for Index := 0 to MaximumConnections - 1 do
    if Connections[Index].InUse and not Connections[Index].IsLe and
       SameBluetoothAddress(Connections[Index].Address, Wanted) then
      Exit(@Connections[Index]);
  Result := nil;
end;

procedure PostVoiceState(Gateway: PGateway; Status, Value: LongWord);
begin
  PostBluetoothEvent(BluetoothEventVoiceState, Gateway^.Connection^.Address, Gateway^.Connection^.AddressType,
    Status, Value, 0, nil);
end;

function ScoCodecOf(Codec: LongWord): TScoCodec;
begin
  if Codec = BluetoothVoiceCodecMsbc then
    Result := ScoCodecTransparent
  else
    Result := ScoCodecCvsd;
end;

function ScoAccept(Connection: PConnection; out Codec: TScoCodec): Boolean;
var
  Gateway: PGateway;
begin
  Codec := ScoCodecCvsd;
  Gateway := GatewayOf(Connection);
  Result := (Gateway <> nil) and ((Gateway^.Flags and BluetoothVoiceServiceLevel) <> 0);
  if Result then
    Codec := ScoCodecOf(Gateway^.Codec);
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
  begin
    WriteGateway(Gateway, 'microphone on, mSBC (16 kHz)');
    PostVoiceState(Gateway, 0, BluetoothVoiceCodecMsbc);
  end
  else
  begin
    WriteGateway(Gateway, 'microphone on, CVSD (8 kHz)');
    PostVoiceState(Gateway, 0, BluetoothVoiceCodecCvsd);
  end;
end;

{ The service tries again (with CVSD after mSBC, HFP 1.7 5.7.6). }
procedure ScoFailed(Connection: PConnection; Status: Byte);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Connection);
  if Gateway = nil then
    Exit;
  Gateway^.AudioPending := False;
  WriteGateway(Gateway, 'the voice link could not be set up');
  if Status = 0 then
    Status := $FF;
  PostVoiceState(Gateway, Status, 0);
end;

procedure ScoClosed(Link: PScoLink; Reason: Byte);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Link^.Connection);
  if (Gateway = nil) or (Gateway^.Link <> Link) then
    Exit;
  Gateway^.Link := nil;
  WriteGateway(Gateway, 'microphone off');
  PostVoiceState(Gateway, 0, 0);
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

{ --- The service's requests ------------------------------------------------------- }

procedure FreeGateway(Gateway: PGateway);
begin
  if Gateway^.Link <> nil then
    DisconnectSco(Gateway^.Link);
  Gateway^.Connection^.HandsFree := nil;
  FreeKernelMemory(Gateway);
end;

function BindVoice(const Voice: TAbiBluetoothVoice): LongInt;
var
  Connection: PConnection;
  Gateway: PGateway;
begin
  Connection := ConnectionFor(Voice.Address);
  if Connection = nil then
    Exit(ErrorNotFound);
  Gateway := GatewayOf(Connection);
  if Voice.Flags = 0 then
  begin
    if Gateway <> nil then
    begin
      WriteGateway(Gateway, 'unbound by the Bluetooth service');
      FreeGateway(Gateway);
    end;
    Exit(ErrorNone);
  end;
  if (Voice.Codec <> BluetoothVoiceCodecCvsd) and (Voice.Codec <> BluetoothVoiceCodecMsbc) then
    Exit(ErrorInvalidArgument);
  if (Voice.Codec = BluetoothVoiceCodecMsbc) and not WidebandSpeechAvailable then
    Exit(ErrorUnsupported);
  if Gateway = nil then
  begin
    Gateway := PGateway(AllocateZeroedKernelMemory(SizeOf(TGateway)));
    if Gateway = nil then
      Exit(ErrorOutOfMemory);
    Gateway^.Connection := Connection;
    Connection^.HandsFree := Gateway;
  end;
  if (Gateway^.Flags <> Voice.Flags) or (Gateway^.Codec <> Voice.Codec) then
  begin
    Gateway^.Flags := Voice.Flags;
    Gateway^.Codec := Voice.Codec;
    if (Voice.Flags and BluetoothVoiceHeadset) <> 0 then
      WriteGateway(Gateway, 'service level connection up (headset profile), CVSD')
    else if Voice.Codec = BluetoothVoiceCodecMsbc then
      WriteGateway(Gateway, 'service level connection up, mSBC chosen')
    else
      WriteGateway(Gateway, 'service level connection up, CVSD');
  end;
  { What the input wants is told again to a gateway bound late. }
  Gateway^.WantedTold := False;
  Result := ErrorNone;
end;

function ConnectVoice(const Voice: TAbiBluetoothVoice): LongInt;
var
  Gateway: PGateway;
begin
  Gateway := GatewayFor(Voice.Address);
  if (Gateway = nil) or ((Gateway^.Flags and BluetoothVoiceServiceLevel) = 0) then
    Exit(ErrorNotFound);
  if Gateway^.Link <> nil then
    Exit(ErrorNone);
  if Gateway^.AudioPending then
    Exit(ErrorBusy);
  if (Voice.Codec = BluetoothVoiceCodecCvsd) or (Voice.Codec = BluetoothVoiceCodecMsbc) then
    Gateway^.Codec := Voice.Codec;
  Gateway^.AudioPending := True;
  if not ConnectSco(Gateway^.Connection, ScoCodecOf(Gateway^.Codec)) then
  begin
    Gateway^.AudioPending := False;
    Exit(ErrorBusy);
  end;
  Result := ErrorNone;
end;

function DisconnectVoice(const Voice: TAbiBluetoothVoice): LongInt;
var
  Gateway: PGateway;
begin
  Gateway := GatewayFor(Voice.Address);
  if Gateway = nil then
    Exit(ErrorNotFound);
  if Gateway^.Link <> nil then
    DisconnectSco(Gateway^.Link);
  Result := ErrorNone;
end;

function VoiceCodecs: LongWord;
begin
  Result := BluetoothVoiceCodecCvsd;
  if WidebandSpeechAvailable then
    Result := Result or BluetoothVoiceCodecMsbc;
end;

procedure StopHandsFreeOnConnection(Connection: PConnection);
var
  Gateway: PGateway;
begin
  Gateway := GatewayOf(Connection);
  if Gateway = nil then
    Exit;
  { Its links go with the connection. }
  Gateway^.Link := nil;
  FreeGateway(Gateway);
end;

{ The input started or stopped: the gateway that serves it (the first
  bound) tells the service, which does the codec connection and asks
  for the link, or closes it; again every 2 s while they differ. }
procedure ServiceHandsFree;
var
  Index: Integer;
  Gateway: PGateway;
  Now: QWord;
  LinkUp: Boolean;
begin
  for Index := 0 to MaximumConnections - 1 do
  begin
    if not Connections[Index].InUse then
      Continue;
    Gateway := GatewayOf(@Connections[Index]);
    if (Gateway = nil) or ((Gateway^.Flags and BluetoothVoiceServiceLevel) = 0) then
      Continue;
    LinkUp := (Gateway^.Link <> nil) or Gateway^.AudioPending;
    if Capturing = LinkUp then
      Gateway^.WantedTold := False
    else
    begin
      Now := UptimeMilliseconds;
      if not Gateway^.WantedTold or (Now - Gateway^.WantedToldAt >= WantedRepeatMilliseconds) then
      begin
        Gateway^.WantedTold := True;
        Gateway^.WantedToldAt := Now;
        PostBluetoothEvent(BluetoothEventVoiceWanted, Gateway^.Connection^.Address,
          Gateway^.Connection^.AddressType, 0, Ord(Capturing), 0, nil);
      end;
    end;
    { The first gateway serves the input. }
    Break;
  end;
end;

procedure StartHandsFree;
var
  Sco: TScoHandlers;
  Routines: TAudioInputRoutines;
begin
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
    Input := RegisterAudioInput(Routines, nil, AudioInputRankHeadset);
end;

end.
