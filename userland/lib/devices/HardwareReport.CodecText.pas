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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  An HD Audio codec dump (HardwareDataHdAudioCodec: the commands the
  kernel sent and the codec's answers) laid out as Linux's
  /proc/asound/card*/codec#* is, so a codec's dump from here reads like
  one from alsa-info: the codec's ids, the function group's default PCM
  and amplifiers, its power state and GPIOs, then node by node the
  widget's type and capabilities, amplifier capabilities and values,
  converter stream and format, PCM rates, pin capabilities and default
  configuration, pin control, EAPD, sense and an HDMI pin's ELD, power
  states, connections (the selected one starred), and a Realtek codec's
  processing coefficients. Plain text work over the dump's bytes,
  checked by the host tests.
}
unit HardwareReport.CodecText;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils;

{ The dump's text, a line each; False (with a line saying why) if the
  bytes are not a dump. }
function DescribeCodecDump(const Dump: TBytes; Lines: TStrings): Boolean;
{ "Realtek ALC295 (10ec0295)": the codec's vendor and id, from a dump. }
function CodecDumpTitle(const Dump: TBytes): string;

implementation

uses
  Abi.SystemCalls;

type
  TAnswers = record
    Address: LongWord;
    Commands: array of LongWord;
    Responses: array of LongWord;
    Answered: array of Boolean;
  end;

function LongAt(const Data: TBytes; Offset: Integer): LongWord;
begin
  if Offset + 4 > Length(Data) then
    Exit(0);
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function Load(const Dump: TBytes; out Answers: TAnswers): Boolean;
var
  Count: LongWord;
  Index: Integer;
  Offset: Integer;
begin
  Answers := Default(TAnswers);
  Result := Length(Dump) >= SizeOf(TAbiHdAudioCodecDump);
  if not Result then
    Exit;
  Answers.Address := LongAt(Dump, 16);
  Count := LongAt(Dump, 20);
  if Count > (Length(Dump) - SizeOf(TAbiHdAudioCodecDump)) div SizeOf(TAbiHdAudioVerbAnswer) then
    Count := (Length(Dump) - SizeOf(TAbiHdAudioCodecDump)) div SizeOf(TAbiHdAudioVerbAnswer);
  SetLength(Answers.Commands, Count);
  SetLength(Answers.Responses, Count);
  SetLength(Answers.Answered, Count);
  for Index := 0 to Integer(Count) - 1 do
  begin
    Offset := SizeOf(TAbiHdAudioCodecDump) + Index * SizeOf(TAbiHdAudioVerbAnswer);
    Answers.Commands[Index] := LongAt(Dump, Offset);
    Answers.Responses[Index] := LongAt(Dump, Offset + 4);
    Answers.Answered[Index] := LongAt(Dump, Offset + 8) <> 0;
  end;
end;

{ The answer to the twelve-bit verb Verb with Payload, or the four-bit
  verb (Verb < $10) with a sixteen-bit Payload, sent to Node. }
function Find(constref Answers: TAnswers; Node, Verb, Payload: LongWord; out Response: LongWord): Boolean;
var
  Wanted: LongWord;
  Index: Integer;
begin
  if Verb < $10 then
    Wanted := (Verb shl 16) or (Payload and $FFFF)
  else
    Wanted := (Verb shl 8) or (Payload and $FF);
  Wanted := Wanted or ((Node and $FF) shl 20);
  for Index := 0 to High(Answers.Commands) do
    if (Answers.Commands[Index] and $0FFFFFFF) = Wanted then
    begin
      Response := Answers.Responses[Index];
      Exit(Answers.Answered[Index]);
    end;
  Response := 0;
  Result := False;
end;

function Parameter(constref Answers: TAnswers; Node, Which: LongWord): LongWord;
begin
  if not Find(Answers, Node, $F00, Which, Result) then
    Result := 0;
end;

function Has(constref Answers: TAnswers; Node, Verb, Payload: LongWord; out Response: LongWord): Boolean;
begin
  Result := Find(Answers, Node, Verb, Payload, Response);
end;

function H(Value: LongWord; Digits: Integer): string;
begin
  Result := '0x' + LowerCase(IntToHex(Value, Digits));
end;

function VendorName(Vendor: Word): string;
begin
  case Vendor of
    $10EC: Result := 'Realtek';
    $8086: Result := 'Intel';
    $1002: Result := 'ATI/AMD';
    $1022: Result := 'AMD';
    $10DE: Result := 'Nvidia';
    $14F1: Result := 'Conexant';
    $111D: Result := 'IDT';
    $11D4: Result := 'Analog Devices';
    $1106: Result := 'VIA';
    $1013: Result := 'Cirrus Logic';
    $13F6: Result := 'C-Media';
    $15AD: Result := 'VMware';
    $1AF4: Result := 'QEMU';
    $17E8: Result := 'Chrontel';
    $1102: Result := 'Creative';
    $8384: Result := 'SigmaTel';
  else
    Result := 'vendor ' + LowerCase(IntToHex(Vendor, 4));
  end;
end;

function WidgetTypeName(Kind: LongWord): string;
begin
  case Kind of
    0: Result := 'Audio Output';
    1: Result := 'Audio Input';
    2: Result := 'Audio Mixer';
    3: Result := 'Audio Selector';
    4: Result := 'Pin Complex';
    5: Result := 'Power Widget';
    6: Result := 'Volume Knob Widget';
    7: Result := 'Beep Generator Widget';
    $F: Result := 'Vendor Defined Widget';
  else
    Result := 'Unknown Widget';
  end;
end;

function CapabilityWords(Capabilities: LongWord): string;
begin
  Result := '';
  if (Capabilities and 1) <> 0 then
    Result := Result + ' Stereo'
  else
    Result := Result + ' Mono';
  if (Capabilities and $200) <> 0 then
    Result := Result + ' Digital';
  if (Capabilities and 2) <> 0 then
    Result := Result + ' Amp-In';
  if (Capabilities and 4) <> 0 then
    Result := Result + ' Amp-Out';
  if (Capabilities and $40) <> 0 then
    Result := Result + ' Proc';
  if (Capabilities and $800) <> 0 then
    Result := Result + ' R/L';
  if (Capabilities and $1000) <> 0 then
    Result := Result + ' CP';
end;

function AmplifierCaps(Caps: LongWord): string;
begin
  Result := Format('ofs=%s, nsteps=%s, stepsize=%s, mute=%d', [H(Caps and $7F, 2), H((Caps shr 8) and $7F, 2),
    H((Caps shr 16) and $7F, 2), (Caps shr 31) and 1]);
end;

function PcmText(Rates: LongWord): string;
const
  RateNames: array[0..11] of string = ('8000', '11025', '16000', '22050', '32000', '44100', '48000', '88200',
    '96000', '176400', '192000', '384000');
  BitNames: array[0..4] of string = ('8', '16', '20', '24', '32');
var
  Index: Integer;
  Text: string;
begin
  Text := '';
  for Index := 0 to 11 do
    if (Rates and (LongWord(1) shl Index)) <> 0 then
      Text := Text + ' ' + RateNames[Index];
  Result := Format('rates [%s]:%s', [H(Rates and $FFF, 3), Text]);
  Text := '';
  for Index := 0 to 4 do
    if (Rates and (LongWord(1) shl (16 + Index))) <> 0 then
      Text := Text + ' ' + BitNames[Index];
  Result := Result + Format('; bits [%s]:%s', [H((Rates shr 16) and $1F, 2), Text]);
end;

function FormatsText(Formats: LongWord): string;
begin
  Result := Format('formats [%s]:', [H(Formats, 1)]);
  if (Formats and 1) <> 0 then
    Result := Result + ' PCM';
  if (Formats and 2) <> 0 then
    Result := Result + ' FLOAT';
  if (Formats and 4) <> 0 then
    Result := Result + ' AC3';
end;

function PowerStatesText(States: LongWord): string;
const
  Names: array[0..4] of string = ('D0', 'D1', 'D2', 'D3', 'D3cold');
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to 4 do
    if (States and (LongWord(1) shl Index)) <> 0 then
      Result := Result + ' ' + Names[Index];
  if (States and (LongWord(1) shl 29)) <> 0 then
    Result := Result + ' S3D3cold';
  if (States and (LongWord(1) shl 30)) <> 0 then
    Result := Result + ' CLKSTOP';
  if (States and (LongWord(1) shl 31)) <> 0 then
    Result := Result + ' EPSS';
end;

function PowerText(State: LongWord): string;
const
  Names: array[0..4] of string = ('D0', 'D1', 'D2', 'D3', 'D3cold');

  function Name(Value: LongWord): string;
  begin
    if Value <= 4 then
      Result := Names[Value]
    else
      Result := IntToStr(Value);
  end;

begin
  Result := Format('setting=%s, actual=%s', [Name(State and $F), Name((State shr 4) and $F)]);
  if (State and $100) <> 0 then
    Result := Result + ', Error';
  if (State and $200) <> 0 then
    Result := Result + ', Clock-stop-OK';
  if (State and $400) <> 0 then
    Result := Result + ', Setting-reset';
end;

function PinCapsText(Caps: LongWord): string;
begin
  Result := '';
  if (Caps and 1) <> 0 then
    Result := Result + ' ImpedanceSense';
  if (Caps and 2) <> 0 then
    Result := Result + ' Trigger';
  if (Caps and $20) <> 0 then
    Result := Result + ' IN';
  if (Caps and $10) <> 0 then
    Result := Result + ' OUT';
  if (Caps and 8) <> 0 then
    Result := Result + ' HP';
  if (Caps and $10000) <> 0 then
    Result := Result + ' EAPD';
  if (Caps and 4) <> 0 then
    Result := Result + ' Detect';
  if (Caps and $40) <> 0 then
    Result := Result + ' Balanced';
  if (Caps and $80) <> 0 then
    Result := Result + ' HDMI';
  if (Caps and $1000000) <> 0 then
    Result := Result + ' DP';
  if (Caps and $8000000) <> 0 then
    Result := Result + ' HBR';
  if ((Caps shr 8) and $FF) <> 0 then
    Result := Result + Format(' Vref caps %s', [H((Caps shr 8) and $FF, 2)]);
end;

procedure DescribePinDefault(Configuration: LongWord; Lines: TStrings);
const
  Ports: array[0..3] of string = ('Jack', 'N/A', 'Fixed', 'Both');
  Devices: array[0..15] of string = ('Line Out', 'Speaker', 'HP Out', 'CD', 'SPDIF Out', 'Digital Out',
    'Modem Line', 'Modem Hand', 'Line In', 'Aux', 'Mic', 'Telephony', 'SPDIF In', 'Digital In', 'Reserved', 'Other');
  Gross: array[0..3] of string = ('Ext', 'Int', 'Sep', 'Oth');
  Places: array[0..15] of string = ('N/A', 'Rear', 'Front', 'Left', 'Right', 'Top', 'Bottom', 'Special',
    'Special', 'Special', '0xa', '0xb', '0xc', '0xd', '0xe', '0xf');
  Connections: array[0..15] of string = ('Unknown', '1/8', '1/4', 'ATAPI', 'RCA', 'Optical', 'Digital', 'Analog',
    'DIN', 'XLR', 'RJ11', 'Comb', '0xc', '0xd', '0xe', 'Other');
  Colors: array[0..15] of string = ('Unknown', 'Black', 'Grey', 'Blue', 'Green', 'Red', 'Orange', 'Yellow',
    'Purple', 'Pink', '0xa', '0xb', '0xc', '0xd', 'White', 'Other');
begin
  Lines.Add(Format('  Pin Default %s: [%s] %s at %s %s', [H(Configuration, 8), Ports[Configuration shr 30],
    Devices[(Configuration shr 20) and $F], Gross[(Configuration shr 28) and 3],
    Places[(Configuration shr 24) and $F]]));
  Lines.Add(Format('    Conn = %s, Color = %s', [Connections[(Configuration shr 16) and $F],
    Colors[(Configuration shr 12) and $F]]));
  Lines.Add(Format('    DefAssociation = %s, Sequence = %s', [H((Configuration shr 4) and $F, 1),
    H(Configuration and $F, 1)]));
  if ((Configuration shr 8) and 1) <> 0 then
    Lines.Add('    Misc = NO_PRESENCE');
end;

procedure DescribeAmplifierValues(constref Answers: TAnswers; Node: LongWord; Output: Boolean; Inputs: Integer;
  Lines: TStrings);
var
  Text: string;
  Index: Integer;
  Left: LongWord;
  Right: LongWord;
  Base: LongWord;
begin
  Text := '';
  if Output then
    Base := $8000
  else
    Base := 0;
  if Inputs < 1 then
    Inputs := 1;
  for Index := 0 to Inputs - 1 do
  begin
    if not Has(Answers, Node, $B, Base or $2000 or LongWord(Index), Left) then
      Break;
    Has(Answers, Node, $B, Base or LongWord(Index), Right);
    Text := Text + Format(' [%s %s]', [H(Left and $FF, 2), H(Right and $FF, 2)]);
  end;
  if Text = '' then
    Exit;
  if Output then
    Lines.Add('  Amp-Out vals:' + Text)
  else
    Lines.Add('  Amp-In vals:' + Text);
end;

function ConnectionEntries(constref Answers: TAnswers; Node, ListLength: LongWord): TStringList;
var
  Count: LongWord;
  Long: Boolean;
  Index: LongWord;
  Response: LongWord;
  Entry: LongWord;
begin
  Result := TStringList.Create;
  Count := ListLength and $7F;
  Long := (ListLength and $80) <> 0;
  Index := 0;
  while Index < Count do
  begin
    if not Has(Answers, Node, $F02, Index, Response) then
      Break;
    if Long then
      Entry := (Response shr ((Index and 1) * 16)) and $FFFF
    else
      Entry := (Response shr ((Index and 3) * 8)) and $FF;
    Result.Add(H(Entry and $7FFF, 2));
    Inc(Index);
  end;
end;

procedure DescribeEld(constref Answers: TAnswers; Node: LongWord; Lines: TStrings);
var
  Size: LongWord;
  Sense: LongWord;
  Index: LongWord;
  Response: LongWord;
  Bytes: TBytes;
  Text: string;
  NameLength: Integer;
  Name: string;
  Position: Integer;
begin
  if not Has(Answers, Node, $F2E, 8, Size) then
    Exit;
  Has(Answers, Node, $F09, 0, Sense);
  Lines.Add(Format('  ELD buffer size %d, monitor present=%d, eld_valid=%d', [Size and $FF, (Sense shr 31) and 1,
    (Sense shr 30) and 1]));
  Bytes := nil;
  Index := 0;
  while Has(Answers, Node, $F2F, Index, Response) do
  begin
    SetLength(Bytes, Length(Bytes) + 1);
    Bytes[High(Bytes)] := Byte(Response);
    Inc(Index);
    if Index > 255 then
      Break;
  end;
  if Length(Bytes) = 0 then
    Exit;
  if Length(Bytes) > 20 then
  begin
    NameLength := Bytes[4] and $1F;
    Name := '';
    for Position := 20 to 20 + NameLength - 1 do
      if (Position < Length(Bytes)) and (Bytes[Position] >= 32) and (Bytes[Position] < 127) then
        Name := Name + Chr(Bytes[Position]);
    Lines.Add(Format('    ELD version %d, monitor name "%s", %d short audio descriptors', [Bytes[0] shr 3, Name,
      Bytes[5] shr 4]));
  end;
  Text := '';
  for Position := 0 to High(Bytes) do
  begin
    Text := Text + LowerCase(IntToHex(Bytes[Position], 2)) + ' ';
    if (Position mod 16 = 15) or (Position = High(Bytes)) then
    begin
      Lines.Add('    ' + TrimRight(Text));
      Text := '';
    end;
  end;
end;

procedure DescribeWidget(constref Answers: TAnswers; Node: LongWord; Lines: TStrings);
var
  Capabilities: LongWord;
  Kind: LongWord;
  Value: LongWord;
  ListLength: LongWord;
  Entries: TStringList;
  Selected: LongWord;
  HasSelected: Boolean;
  Index: Integer;
  Text: string;
  Inputs: Integer;
begin
  Capabilities := Parameter(Answers, Node, $09);
  Kind := (Capabilities shr 20) and $F;
  Lines.Add(Format('Node %s [%s] wcaps %s:%s', [H(Node, 2), WidgetTypeName(Kind), H(Capabilities, 6),
    CapabilityWords(Capabilities)]));
  ListLength := 0;
  if (Capabilities and $100) <> 0 then
    ListLength := Parameter(Answers, Node, $0E);
  if (Capabilities and 2) <> 0 then
  begin
    if (Capabilities and 8) <> 0 then
      Lines.Add('  Amp-In caps: ' + AmplifierCaps(Parameter(Answers, Node, $0D)))
    else
      Lines.Add('  Amp-In caps: N/A (the function group''s)');
    Inputs := 1;
    if Kind in [1, 2, 3] then
      Inputs := ListLength and $7F;
    DescribeAmplifierValues(Answers, Node, False, Inputs, Lines);
  end;
  if (Capabilities and 4) <> 0 then
  begin
    if (Capabilities and 8) <> 0 then
      Lines.Add('  Amp-Out caps: ' + AmplifierCaps(Parameter(Answers, Node, $12)))
    else
      Lines.Add('  Amp-Out caps: N/A (the function group''s)');
    DescribeAmplifierValues(Answers, Node, True, 1, Lines);
  end;
  case Kind of
    0, 1:
      begin
        if Has(Answers, Node, $F06, 0, Value) then
          Lines.Add(Format('  Converter: stream=%d, channel=%d', [(Value shr 4) and $F, Value and $F]));
        if Has(Answers, Node, $A, 0, Value) then
          Lines.Add('  Format: ' + H(Value and $FFFF, 4));
        if Has(Answers, Node, $F0D, 0, Value) then
          Lines.Add(Format('  Digital: %s, category %s', [H(Value and $FF, 2), H((Value shr 8) and $7F, 2)]));
        if (Capabilities and $10) <> 0 then
        begin
          Lines.Add('  PCM:');
          Lines.Add('    ' + PcmText(Parameter(Answers, Node, $0A)));
          Lines.Add('    ' + FormatsText(Parameter(Answers, Node, $0B)));
        end;
      end;
    4:
      begin
        Value := Parameter(Answers, Node, $0C);
        Lines.Add(Format('  Pincap %s:%s', [H(Value, 8), PinCapsText(Value)]));
        if Has(Answers, Node, $F0C, 0, Value) then
          Lines.Add(Format('  EAPD %s:%s%s', [H(Value and 7, 1), BoolToStr((Value and 2) <> 0, ' EAPD', ''),
            BoolToStr((Value and 1) <> 0, ' BTL', '')]));
        if Has(Answers, Node, $F1C, 0, Value) then
          DescribePinDefault(Value, Lines);
        if Has(Answers, Node, $F07, 0, Value) then
          Lines.Add(Format('  Pin-ctls: %s:%s%s%s VREF %d', [H(Value and $FF, 2), BoolToStr((Value and $20) <> 0,
            ' IN', ''), BoolToStr((Value and $40) <> 0, ' OUT', ''), BoolToStr((Value and $80) <> 0, ' HP', ''),
            Value and 7]));
        if (Parameter(Answers, Node, $0C) and ($80 or $1000000)) <> 0 then
          DescribeEld(Answers, Node, Lines)
        else if Has(Answers, Node, $F09, 0, Value) then
          Lines.Add(Format('  Pin sense: %s (presence=%d)', [H(Value, 8), (Value shr 31) and 1]));
      end;
    6:
      if Has(Answers, Node, $F0F, 0, Value) then
        Lines.Add(Format('  Volume-Knob: delta=%d, steps=%d, direct=%d, val=%d', [(Parameter(Answers, Node, $13) shr 7) and 1,
          Parameter(Answers, Node, $13) and $7F, (Value shr 7) and 1, Value and $7F]));
  end;
  if Has(Answers, Node, $F08, 0, Value) then
    Lines.Add(Format('  Unsolicited: tag=%s, enabled=%d', [H(Value and $3F, 2), (Value shr 7) and 1]));
  if (Capabilities and $40) <> 0 then
    Lines.Add(Format('  Processing caps: benign=%d, ncoeff=%d', [Parameter(Answers, Node, $10) and 1,
      (Parameter(Answers, Node, $10) shr 8) and $FF]));
  if (Capabilities and $400) <> 0 then
  begin
    Lines.Add('  Power states: ' + PowerStatesText(Parameter(Answers, Node, $0F)));
    if Has(Answers, Node, $F05, 0, Value) then
      Lines.Add('  Power: ' + PowerText(Value));
  end;
  if ListLength <> 0 then
  begin
    Entries := ConnectionEntries(Answers, Node, ListLength);
    try
      HasSelected := Has(Answers, Node, $F01, 0, Selected);
      Text := '';
      for Index := 0 to Entries.Count - 1 do
      begin
        Text := Text + ' ' + Entries[Index];
        if HasSelected and (LongWord(Index) = (Selected and $FF)) and (Entries.Count > 1) then
          Text := Text + '*';
      end;
      Lines.Add(Format('  Connection: %d', [ListLength and $7F]));
      Lines.Add('    ' + Trim(Text));
    finally
      Entries.Free;
    end;
  end;
end;

procedure DescribeGroup(constref Answers: TAnswers; Group: LongWord; Lines: TStrings);
var
  Value: LongWord;
  Gpios: LongWord;
  Data, Mask, Direction, Wake, Unsolicited, Sticky: LongWord;
  Index: Integer;
  Nodes: LongWord;
  First: LongWord;
  Count: LongWord;
  Step: LongWord;
begin
  Value := Parameter(Answers, Group, $05) and $FF;
  case Value of
    1: Lines.Add(Format('Function group %s: Audio', [H(Group, 2)]));
    2: Lines.Add(Format('Function group %s: Modem', [H(Group, 2)]));
  else
    Lines.Add(Format('Function group %s: type %d', [H(Group, 2), Value]));
  end;
  if Has(Answers, Group, $F20, 0, Value) then
    Lines.Add('Subsystem Id: ' + H(Value, 8));
  Lines.Add('Default PCM:');
  Lines.Add('    ' + PcmText(Parameter(Answers, Group, $0A)));
  Lines.Add('    ' + FormatsText(Parameter(Answers, Group, $0B)));
  Lines.Add('Default Amp-In caps: ' + AmplifierCaps(Parameter(Answers, Group, $0D)));
  Lines.Add('Default Amp-Out caps: ' + AmplifierCaps(Parameter(Answers, Group, $12)));
  Lines.Add(Format('State of AFG node %s:', [H(Group, 2)]));
  Lines.Add('  Power states: ' + PowerStatesText(Parameter(Answers, Group, $0F)));
  if Has(Answers, Group, $F05, 0, Value) then
    Lines.Add('  Power: ' + PowerText(Value));
  Gpios := Parameter(Answers, Group, $11);
  Lines.Add(Format('GPIO: io=%d, o=%d, i=%d, unsolicited=%d, wake=%d', [Gpios and $FF, (Gpios shr 8) and $FF,
    (Gpios shr 16) and $FF, (Gpios shr 30) and 1, (Gpios shr 31) and 1]));
  if (Gpios and $FF) <> 0 then
  begin
    Has(Answers, Group, $F15, 0, Data);
    Has(Answers, Group, $F16, 0, Mask);
    Has(Answers, Group, $F17, 0, Direction);
    Has(Answers, Group, $F18, 0, Wake);
    Has(Answers, Group, $F19, 0, Unsolicited);
    Has(Answers, Group, $F1A, 0, Sticky);
    for Index := 0 to Integer(Gpios and $FF) - 1 do
      if Index < 8 then
        Lines.Add(Format('  IO[%d]: enable=%d, dir=%d, wake=%d, sticky=%d, data=%d, unsol=%d', [Index,
          (Mask shr Index) and 1, (Direction shr Index) and 1, (Wake shr Index) and 1, (Sticky shr Index) and 1,
          (Data shr Index) and 1, (Unsolicited shr Index) and 1]));
  end;
  Nodes := Parameter(Answers, Group, $04);
  First := (Nodes shr 16) and $FF;
  Count := Nodes and $FF;
  if First + Count > 256 then
    Count := 256 - First;
  for Step := 1 to Count do
    DescribeWidget(Answers, First + Step - 1, Lines);
end;

procedure DescribeCoefficients(constref Answers: TAnswers; Lines: TStrings);
var
  Index: LongWord;
  Value: LongWord;
  Text: string;
  Count: Integer;
begin
  Count := 0;
  Text := '';
  for Index := 0 to $7F do
    if Has(Answers, $20, $C, Index, Value) then
    begin
      if Count = 0 then
        Lines.Add('Processing coefficients (vendor widget 0x20, index: value):');
      Inc(Count);
      Text := Text + Format('  %s: %s', [H(Index, 2), H(Value and $FFFF, 4)]);
      if Count mod 6 = 0 then
      begin
        Lines.Add(Text);
        Text := '';
      end;
    end;
  if Text <> '' then
    Lines.Add(Text);
end;

function CodecDumpTitle(const Dump: TBytes): string;
var
  Answers: TAnswers;
  Vendor: LongWord;
begin
  if not Load(Dump, Answers) then
    Exit('(not a codec dump)');
  Vendor := Parameter(Answers, 0, $00);
  Result := Format('%s %s', [VendorName(Vendor shr 16), LowerCase(IntToHex(Vendor, 8))]);
end;

function DescribeCodecDump(const Dump: TBytes; Lines: TStrings): Boolean;
var
  Answers: TAnswers;
  Vendor: LongWord;
  Groups: LongWord;
  Step: LongWord;
  Count: LongWord;
begin
  Result := Load(Dump, Answers);
  if not Result then
  begin
    Lines.Add('(not a codec dump: too short)');
    Exit;
  end;
  Vendor := Parameter(Answers, 0, $00);
  Lines.Add(Format('Codec: %s %s', [VendorName(Vendor shr 16), H(Vendor and $FFFF, 4)]));
  Lines.Add(Format('Controller: PCI %.4x:%.2x:%.2x.%d', [LongAt(Dump, 0), LongAt(Dump, 4), LongAt(Dump, 8),
    LongAt(Dump, 12)]));
  Lines.Add(Format('Address: %d', [Answers.Address]));
  Lines.Add('Vendor Id: ' + H(Vendor, 8));
  Lines.Add('Revision Id: ' + H(Parameter(Answers, 0, $02), 6));
  if (LongAt(Dump, 24) and HdAudioCodecDumpTruncated) <> 0 then
    Lines.Add('(the dump was cut short: the codec has more than a dump holds)');
  Groups := Parameter(Answers, 0, $04);
  Count := Groups and $FF;
  for Step := 1 to Count do
    DescribeGroup(Answers, ((Groups shr 16) and $FF) + Step - 1, Lines);
  DescribeCoefficients(Answers, Lines);
end;

end.
