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
  The hands-free audio gateway's AT side (HFP 1.7, and HSP 1.2), as
  BlueZ's and PipeWire's backends keep it in user mode: the service
  level connection on an RFCOMM channel (Bluetooth.HandsFreeAt answers
  each line), then the voice link's codec: with codec negotiation
  +BCS proposes mSBC (if both sides can) and the headset confirms with
  AT+BCS; a refused mSBC falls back to CVSD once. The kernel keeps the
  SCO link and the audio; this session binds it to the service level
  connection (OnBind: TAbiBluetoothVoice flags and codec, which the
  kernel's ControlBluetoothBindVoice takes) and asks for it
  (OnConnectVoice) when the kernel says something records from the
  headset (VoiceWanted) or the headset asks (AT+BCC, the headset
  button of HSP).
}
unit BluetoothService.HandsFree;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  PendingBluetoothAbi,
  Bluetooth.HandsFreeAt,
  BluetoothService.Links;

const
  LineCapacity = 256;

type
  TVoiceRequest = procedure(Flags, Codec: LongWord) of object;
  TVoiceAction = procedure of object;

  THandsFreeGateway = class
  private
    FLine: string;
    FAudioPending: Boolean;
    FTriedNarrowband: Boolean;
    FAsked: Boolean;
    procedure SendOutput(const Output: TAtOutput);
    procedure TakeActions(Actions: LongWord);
    procedure OpenAudio;
    procedure Bind;
  public
    Channel: TBluetoothChannel;
    IsHeadset: Boolean;
    At: TAgState;
    VoiceUp: Boolean;
    Wanted: Boolean;
    OnBind: TVoiceRequest;
    OnConnectVoice: TVoiceRequest;
    OnDisconnectVoice: TVoiceAction;
    constructor Create(RfcommChannel: TBluetoothChannel; Headset, WidebandSpeech: Boolean);
    { The RFCOMM channel came open (HSP: no negotiation, up at once). }
    procedure Opened;
    procedure Received(Data: PByte; Length: LongWord);
    { VoiceWanted: something records (True) or stopped. }
    procedure WantVoice(Value: Boolean);
    { VoiceState: the link came up (Codec), failed or went (0). }
    procedure VoiceState(Status, Codec: LongWord);
    function ServiceLevelUp: Boolean;
    { The voice codec (BluetoothVoiceCodec*) the link uses. }
    function VoiceCodec: LongWord;
  end;

implementation

constructor THandsFreeGateway.Create(RfcommChannel: TBluetoothChannel; Headset, WidebandSpeech: Boolean);
begin
  inherited Create;
  Channel := RfcommChannel;
  IsHeadset := Headset;
  StartAgState(At, WidebandSpeech and not Headset);
end;

function THandsFreeGateway.ServiceLevelUp: Boolean;
begin
  Result := At.ServiceLevelUp;
end;

function THandsFreeGateway.VoiceCodec: LongWord;
begin
  if At.SelectedCodec = CodecMsbc then
    Result := BluetoothVoiceCodecMsbc
  else
    Result := BluetoothVoiceCodecCvsd;
end;

procedure THandsFreeGateway.SendOutput(const Output: TAtOutput);
begin
  if Output.Length > 0 then
    Channel.Send(PByte(@Output.Text[0]), Output.Length);
end;

procedure THandsFreeGateway.Bind;
var
  Flags: LongWord;
begin
  Flags := BluetoothVoiceServiceLevel;
  if IsHeadset then
    Flags := Flags or BluetoothVoiceHeadset;
  if Assigned(OnBind) then
    OnBind(Flags, VoiceCodec);
end;

{ The voice link is wanted: the codec connection first when codecs are
  negotiated, else the link itself (CVSD). }
procedure THandsFreeGateway.OpenAudio;
var
  Output: TAtOutput;
  Codec: Byte;
begin
  if VoiceUp or FAudioPending or not At.ServiceLevelUp then
    Exit;
  FAudioPending := True;
  if not IsHeadset and CodecNegotiationUsed(At) then
  begin
    Codec := PreferredCodec(At);
    if FTriedNarrowband then
      Codec := CodecCvsd;
    ProposeCodec(At, Codec, Output);
    SendOutput(Output);
    Exit;
  end;
  At.SelectedCodec := CodecCvsd;
  Bind;
  if Assigned(OnConnectVoice) then
    OnConnectVoice(BluetoothVoiceServiceLevel, BluetoothVoiceCodecCvsd);
end;

procedure THandsFreeGateway.TakeActions(Actions: LongWord);
begin
  if (Actions and AtActionServiceLevelUp) <> 0 then
  begin
    Bind;
    if Wanted then
      OpenAudio;
  end;
  if (Actions and AtActionCodecConfirmed) <> 0 then
  begin
    Bind;
    if Assigned(OnConnectVoice) then
      OnConnectVoice(BluetoothVoiceServiceLevel, VoiceCodec);
  end;
  if ((Actions and AtActionCodecRefused) <> 0) and FAudioPending then
  begin
    FAudioPending := False;
    if not FTriedNarrowband then
    begin
      FTriedNarrowband := True;
      OpenAudio;
    end;
  end;
  if (Actions and AtActionAudioWanted) <> 0 then
  begin
    FAsked := True;
    OpenAudio;
  end;
  if (Actions and AtActionHeadsetButton) <> 0 then
    if VoiceUp then
    begin
      FAsked := False;
      if Assigned(OnDisconnectVoice) then
        OnDisconnectVoice();
    end
    else
    begin
      FAsked := True;
      OpenAudio;
    end;
end;

procedure THandsFreeGateway.Opened;
begin
  if IsHeadset then
  begin
    { The headset profile has no service level negotiation. }
    At.ServiceLevelUp := True;
    At.SelectedCodec := CodecCvsd;
    Bind;
    if Wanted then
      OpenAudio;
  end;
end;

procedure THandsFreeGateway.Received(Data: PByte; Length: LongWord);
var
  Index: LongWord;
  Output: TAtOutput;
  Line: string;
begin
  if Length = 0 then
    Exit;
  for Index := 0 to Length - 1 do
    if Char(Data[Index]) = #13 then
    begin
      Line := FLine;
      FLine := '';
      if Line = '' then
        Continue;
      HandleAtLine(At, PChar(Line), System.Length(Line), Output);
      SendOutput(Output);
      TakeActions(Output.Actions);
    end
    else if (Char(Data[Index]) <> #10) and (System.Length(FLine) < LineCapacity) then
      FLine := FLine + Char(Data[Index]);
end;

procedure THandsFreeGateway.WantVoice(Value: Boolean);
begin
  Wanted := Value;
  if Value then
    OpenAudio
  else if VoiceUp and not FAsked and Assigned(OnDisconnectVoice) then
    OnDisconnectVoice();
end;

procedure THandsFreeGateway.VoiceState(Status, Codec: LongWord);
begin
  FAudioPending := False;
  if Status <> 0 then
  begin
    VoiceUp := False;
    { mSBC failed on the air: CVSD next (HFP 1.7 5.7.6's fallback). }
    if (At.SelectedCodec = CodecMsbc) and not FTriedNarrowband then
    begin
      FTriedNarrowband := True;
      if Wanted or FAsked then
        OpenAudio;
    end;
    Exit;
  end;
  VoiceUp := Codec <> 0;
  if not VoiceUp then
    FAsked := False;
end;

end.
