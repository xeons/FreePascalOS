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
  The audio gateway's side of the Hands-Free Profile 1.7's AT commands
  (and the Headset Profile's AT+CKPD): what the hands-free unit sends,
  one line at a time, and what we answer. The service level connection
  is AT+BRSF (features both ways), AT+BAC (its codecs, when both do
  codec negotiation), AT+CIND=? and AT+CIND? (our indicators: service,
  call, callsetup, callheld, signal, roam, battchg), AT+CMER (indicator
  reporting) and, when it asks, AT+CHLD=? and the HF indicators
  (AT+BIND). Then the codec connection: we send +BCS:<codec>, it
  answers AT+BCS=<codec>, after which the audio link is set up with
  that codec. There are no calls: the audio link carries the headset's
  microphone (and our silence) while something records.

  Pure: the actions say what Bluetooth.HandsFree has to do.
}
unit Bluetooth.HandsFreeAt;

{$mode objfpc}
{$pointermath on}

interface

const
  { Our AG features (AT+BRSF): codec negotiation only. }
  AgFeatureCodecNegotiation = $0200;
  { The hands-free unit's (AT+BRSF=): codec negotiation is bit 7. }
  HfFeatureCodecNegotiation = $0080;
  CodecCvsd = 1;
  CodecMsbc = 2;
  AtOutputCapacity = 256;

  { What the line asked for. }
  AtActionServiceLevelUp = $01;
  AtActionCodecConfirmed = $02;
  AtActionCodecRefused = $04;
  AtActionAudioWanted = $08;
  AtActionGainChanged = $10;
  AtActionHeadsetButton = $20;

type
  TAgState = record
    { Wideband speech possible on our side (mSBC). }
    WidebandSpeech: Boolean;
    HfFeatures: LongWord;
    { Codecs the HF named in AT+BAC, a bit for each (1 shl id). }
    HfCodecs: LongWord;
    IndicatorsOn: Boolean;
    ServiceLevelUp: Boolean;
    { The codec of the +BCS sent and not yet answered, 0 if none. }
    ProposedCodec: Byte;
    SelectedCodec: Byte;
    SpeakerGain: Byte;
    MicrophoneGain: Byte;
  end;

  TAtOutput = record
    Text: array[0..AtOutputCapacity - 1] of Char;
    Length: LongWord;
    Actions: LongWord;
  end;

procedure StartAgState(out State: TAgState; WidebandSpeech: Boolean);
function AgFeatures(const State: TAgState): LongWord;
{ Both sides do codec negotiation. }
function CodecNegotiationUsed(const State: TAgState): Boolean;
{ The codec to propose: mSBC if both can, else CVSD. }
function PreferredCodec(const State: TAgState): Byte;
{ Answers one line (without its CR). }
procedure HandleAtLine(var State: TAgState; Line: PChar; Length: LongWord; out Output: TAtOutput);
{ The +BCS that starts a codec connection. }
procedure ProposeCodec(var State: TAgState; Codec: Byte; out Output: TAtOutput);
{ Our speaker gain (+VGS) to the headset. }
procedure ReportSpeakerGain(Gain: Byte; out Output: TAtOutput);

implementation

procedure StartAgState(out State: TAgState; WidebandSpeech: Boolean);
begin
  State.WidebandSpeech := WidebandSpeech;
  State.HfFeatures := 0;
  State.HfCodecs := 1 shl CodecCvsd;
  State.IndicatorsOn := False;
  State.ServiceLevelUp := False;
  State.ProposedCodec := 0;
  State.SelectedCodec := CodecCvsd;
  State.SpeakerGain := 15;
  State.MicrophoneGain := 15;
end;

function AgFeatures(const State: TAgState): LongWord;
begin
  Result := 0;
  if State.WidebandSpeech then
    Result := AgFeatureCodecNegotiation;
end;

function CodecNegotiationUsed(const State: TAgState): Boolean;
begin
  Result := ((AgFeatures(State) and AgFeatureCodecNegotiation) <> 0) and
    ((State.HfFeatures and HfFeatureCodecNegotiation) <> 0);
end;

function PreferredCodec(const State: TAgState): Byte;
begin
  if CodecNegotiationUsed(State) and ((State.HfCodecs and (1 shl CodecMsbc)) <> 0) then
    Result := CodecMsbc
  else
    Result := CodecCvsd;
end;

procedure Append(var Output: TAtOutput; Text: PChar);
begin
  while (Text^ <> #0) and (Output.Length < AtOutputCapacity) do
  begin
    Output.Text[Output.Length] := Text^;
    Inc(Output.Length);
    Inc(Text);
  end;
end;

procedure AppendNumber(var Output: TAtOutput; Value: LongWord);
var
  Digits: array[0..11] of Char;
  Count: Integer;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while Count > 0 do
  begin
    Dec(Count);
    if Output.Length < AtOutputCapacity then
    begin
      Output.Text[Output.Length] := Digits[Count];
      Inc(Output.Length);
    end;
  end;
end;

{ A result code line: CR LF text CR LF. }
procedure AppendResult(var Output: TAtOutput; Text: PChar);
begin
  Append(Output, #13#10);
  Append(Output, Text);
  Append(Output, #13#10);
end;

procedure AppendOk(var Output: TAtOutput);
begin
  AppendResult(Output, 'OK');
end;

procedure AppendError(var Output: TAtOutput);
begin
  AppendResult(Output, 'ERROR');
end;

function UpperChar(Character: Char): Char;
begin
  if (Character >= 'a') and (Character <= 'z') then
    Result := Char(Ord(Character) - 32)
  else
    Result := Character;
end;

{ Line starts with Prefix (case ignored); Rest is what follows. }
function StartsWith(Line: PChar; Length: LongWord; Prefix: PChar; out Rest: LongWord): Boolean;
var
  Index: LongWord;
begin
  Result := False;
  Index := 0;
  while Prefix[Index] <> #0 do
  begin
    if (Index >= Length) or (UpperChar(Line[Index]) <> Prefix[Index]) then
      Exit;
    Inc(Index);
  end;
  Rest := Index;
  Result := True;
end;

function IsExactly(Line: PChar; Length: LongWord; Text: PChar): Boolean;
var
  Rest: LongWord;
begin
  Result := StartsWith(Line, Length, Text, Rest) and (Rest = Length);
end;

{ The decimal number at Line[Position], moving past it; False if none. }
function TakeNumber(Line: PChar; Length: LongWord; var Position: LongWord; out Value: LongWord): Boolean;
begin
  Value := 0;
  Result := False;
  while (Position < Length) and (Line[Position] = ' ') do
    Inc(Position);
  while (Position < Length) and (Line[Position] >= '0') and (Line[Position] <= '9') do
  begin
    if Value < 100000000 then
      Value := Value * 10 + LongWord(Ord(Line[Position]) - Ord('0'));
    Inc(Position);
    Result := True;
  end;
end;

procedure TakeCodecList(var State: TAgState; Line: PChar; Length, Position: LongWord);
var
  Value: LongWord;
  Codecs: LongWord;
begin
  Codecs := 0;
  while Position <= Length do
  begin
    if not TakeNumber(Line, Length, Position, Value) then
      Break;
    if Value < 32 then
      Codecs := Codecs or (LongWord(1) shl Value);
    if (Position >= Length) or (Line[Position] <> ',') then
      Break;
    Inc(Position);
  end;
  { CVSD is always there (HFP 1.7, 4.11.4). }
  State.HfCodecs := Codecs or (1 shl CodecCvsd);
end;

procedure HandleAtLine(var State: TAgState; Line: PChar; Length: LongWord; out Output: TAtOutput);
var
  Rest, Position, Value: LongWord;
begin
  Output.Length := 0;
  Output.Actions := 0;
  while (Length > 0) and ((Line[Length - 1] = ' ') or (Line[Length - 1] = #10)) do
    Dec(Length);
  while (Length > 0) and ((Line[0] = ' ') or (Line[0] = #10)) do
  begin
    Inc(Line);
    Dec(Length);
  end;
  if Length = 0 then
    Exit;
  if StartsWith(Line, Length, 'AT+BRSF=', Rest) then
  begin
    Position := Rest;
    if TakeNumber(Line, Length, Position, Value) then
      State.HfFeatures := Value;
    Append(Output, #13#10'+BRSF: ');
    AppendNumber(Output, AgFeatures(State));
    Append(Output, #13#10);
    AppendOk(Output);
  end
  else if StartsWith(Line, Length, 'AT+BAC=', Rest) then
  begin
    TakeCodecList(State, Line, Length, Rest);
    AppendOk(Output);
    { A new list while a codec was proposed: propose again (4.11.3). }
    if State.ProposedCodec <> 0 then
      Output.Actions := Output.Actions or AtActionCodecRefused;
  end
  else if IsExactly(Line, Length, 'AT+CIND=?') then
  begin
    AppendResult(Output, '+CIND: ("service",(0,1)),("call",(0,1)),("callsetup",(0-3)),("callheld",(0-2)),' +
      '("signal",(0-5)),("roam",(0,1)),("battchg",(0-5))');
    AppendOk(Output);
  end
  else if IsExactly(Line, Length, 'AT+CIND?') then
  begin
    AppendResult(Output, '+CIND: 1,0,0,0,5,0,5');
    AppendOk(Output);
  end
  else if StartsWith(Line, Length, 'AT+CMER=', Rest) then
  begin
    { 3,0,0,<ind>: the fourth value turns reporting on or off. }
    Position := Rest;
    Value := 0;
    while (Position < Length) and (Value < 3) do
    begin
      if Line[Position] = ',' then
        Inc(Value);
      Inc(Position);
    end;
    State.IndicatorsOn := (Value = 3) and TakeNumber(Line, Length, Position, Rest) and (Rest = 1);
    AppendOk(Output);
    { No three-way calling on our side: the service level connection
      is up after AT+CMER (HFP 1.7, 4.2.1.6). }
    if not State.ServiceLevelUp then
    begin
      State.ServiceLevelUp := True;
      Output.Actions := Output.Actions or AtActionServiceLevelUp;
    end;
  end
  else if IsExactly(Line, Length, 'AT+CHLD=?') then
  begin
    AppendResult(Output, '+CHLD: (0,1,2,3)');
    AppendOk(Output);
  end
  else if IsExactly(Line, Length, 'AT+BIND=?') then
  begin
    AppendResult(Output, '+BIND: (1,2)');
    AppendOk(Output);
  end
  else if IsExactly(Line, Length, 'AT+BIND?') then
  begin
    AppendResult(Output, '+BIND: 1,0');
    AppendResult(Output, '+BIND: 2,0');
    AppendOk(Output);
  end
  else if StartsWith(Line, Length, 'AT+BCS=', Rest) then
  begin
    Position := Rest;
    if TakeNumber(Line, Length, Position, Value) and (State.ProposedCodec <> 0) and (Value = State.ProposedCodec) then
    begin
      AppendOk(Output);
      State.SelectedCodec := State.ProposedCodec;
      State.ProposedCodec := 0;
      Output.Actions := Output.Actions or AtActionCodecConfirmed;
    end
    else
    begin
      AppendError(Output);
      State.ProposedCodec := 0;
      Output.Actions := Output.Actions or AtActionCodecRefused;
    end;
  end
  else if IsExactly(Line, Length, 'AT+BCC') then
  begin
    AppendOk(Output);
    Output.Actions := Output.Actions or AtActionAudioWanted;
  end
  else if StartsWith(Line, Length, 'AT+VGS=', Rest) then
  begin
    Position := Rest;
    if TakeNumber(Line, Length, Position, Value) and (Value <= 15) then
    begin
      State.SpeakerGain := Value;
      Output.Actions := Output.Actions or AtActionGainChanged;
    end;
    AppendOk(Output);
  end
  else if StartsWith(Line, Length, 'AT+VGM=', Rest) then
  begin
    Position := Rest;
    if TakeNumber(Line, Length, Position, Value) and (Value <= 15) then
    begin
      State.MicrophoneGain := Value;
      Output.Actions := Output.Actions or AtActionGainChanged;
    end;
    AppendOk(Output);
  end
  else if StartsWith(Line, Length, 'AT+CKPD=', Rest) then
  begin
    { The headset profile's button. }
    AppendOk(Output);
    Output.Actions := Output.Actions or AtActionHeadsetButton;
  end
  else if IsExactly(Line, Length, 'AT+COPS?') then
  begin
    AppendResult(Output, '+COPS: 0,0,""');
    AppendOk(Output);
  end
  else if StartsWith(Line, Length, 'AT+CMEE=', Rest) or StartsWith(Line, Length, 'AT+CLIP=', Rest) or
    StartsWith(Line, Length, 'AT+CCWA=', Rest) or StartsWith(Line, Length, 'AT+BIA=', Rest) or
    StartsWith(Line, Length, 'AT+COPS=', Rest) or StartsWith(Line, Length, 'AT+BIEV=', Rest) or
    StartsWith(Line, Length, 'AT+BIND=', Rest) or StartsWith(Line, Length, 'AT+XAPL=', Rest) or
    StartsWith(Line, Length, 'AT+IPHONEACCEV=', Rest) or StartsWith(Line, Length, 'AT+XEVENT=', Rest) or
    IsExactly(Line, Length, 'AT+CLCC') or IsExactly(Line, Length, 'AT+CNUM') or
    IsExactly(Line, Length, 'AT+BTRH?') then
    AppendOk(Output)
  else
    { AT+NREC (no echo cancelling here), calls (ATA, ATD, AT+CHUP,
      AT+BLDN), voice recognition and anything else. }
    AppendError(Output);
end;

procedure ProposeCodec(var State: TAgState; Codec: Byte; out Output: TAtOutput);
begin
  Output.Length := 0;
  Output.Actions := 0;
  State.ProposedCodec := Codec;
  Append(Output, #13#10'+BCS: ');
  AppendNumber(Output, Codec);
  Append(Output, #13#10);
end;

procedure ReportSpeakerGain(Gain: Byte; out Output: TAtOutput);
begin
  Output.Length := 0;
  Output.Actions := 0;
  Append(Output, #13#10'+VGS: ');
  AppendNumber(Output, Gain);
  Append(Output, #13#10);
end;

end.
