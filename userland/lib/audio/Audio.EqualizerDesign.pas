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
  An output's equalizer as people set it, and what the kernel is given
  for it (the mixer runs it: Io.AudioEqualizer, ControlAudioSetEqualizer).

  An equalizer is a preamp, up to AudioEqualizerMaximumBands bands and
  a limiter. A band is a peaking filter, a low or high shelf, or a low
  or high pass, with its frequency, gain and Q (for the shelves Q is
  the cookbook's shelf Q: 0.707 is the steepest shelf without a bump;
  the passes ignore the gain). DesignBiquad turns a band into its
  biquad at the mixer's 48 kHz by Robert Bristow-Johnson's Audio EQ
  Cookbook; the response at any frequency is evaluated from the
  coefficients themselves, so the curve drawn is the filter that runs.
  KernelEqualizer quantizes it all for the kernel (Q28 coefficients,
  Q24 preamp and ceiling).

  The text form (what the settings keep, what "equalizer set" takes):
  "on" or "off", the preamp in dB, "limit" if the limiter is on, then
  each band as kind:frequency:gain:Q, kind one of pk, ls, hs, lp, hp:

    on -3 limit hp:100:0:0.71 ls:250:5:0.71 pk:2500:1.5:0.67 hs:5000:5:0.71

  Only the System unit's arithmetic: libaudio carries no other runtime.
}
unit Audio.EqualizerDesign;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls;

const
  EqualizerSampleRate = 48000;
  MinimumBandFrequency = 20;
  MaximumBandFrequency = 20000;
  MaximumBandGain = 15.0;
  MinimumBandQ = 0.1;
  MaximumBandQ = 10.0;
  MaximumPreamp = 12.0;
  MinimumPreamp = -24.0;
  { Just under full scale: what the limiter holds peaks to (-0.1 dBFS). }
  DefaultLimiterCeiling = 0.98855;

type
  TEqualizerBandKind = (BandPeaking, BandLowShelf, BandHighShelf, BandLowPass, BandHighPass);

  TEqualizerBand = record
    Kind: TEqualizerBandKind;
    Frequency: Double;
    Gain: Double;
    Q: Double;
  end;

  TEqualizerSettings = record
    Enabled: Boolean;
    Preamp: Double;
    Limiter: Boolean;
    BandCount: Integer;
    Bands: array[0..AudioEqualizerMaximumBands - 1] of TEqualizerBand;
  end;

  { Normalised: A0 is 1. }
  TBiquad = record
    B0, B1, B2, A1, A2: Double;
  end;

{ Off, no bands, 0 dB: what every output has until it is changed. }
function FlatEqualizer: TEqualizerSettings;
function MakeBand(Kind: TEqualizerBandKind; Frequency, Gain, Q: Double): TEqualizerBand;
{ Adds a band (False if there are as many as there can be). }
function AddBand(var Settings: TEqualizerSettings; const Band: TEqualizerBand): Boolean;
procedure RemoveBand(var Settings: TEqualizerSettings; Index: Integer);
{ The band kept within what may be set (frequency 20 Hz - 20 kHz, gain
  +-15 dB, Q 0.1 - 10). }
function LimitedBand(const Band: TEqualizerBand): TEqualizerBand;
{ The band's biquad at Rate (the cookbook's formulas). }
function DesignBiquad(const Band: TEqualizerBand; Rate: Double): TBiquad;
{ |H| of a biquad at Frequency, in dB. }
function BiquadResponse(const Biquad: TBiquad; Frequency, Rate: Double): Double;
{ The whole equalizer's response at Frequency in dB (preamp and every
  band; 0 when it is off). }
function EqualizerResponse(const Settings: TEqualizerSettings; Frequency: Double): Double;
{ The highest response from 20 Hz to 20 kHz, in dB. }
function EqualizerPeak(const Settings: TEqualizerSettings): Double;
{ Whether it changes anything at all (on, and a band or the preamp). }
function EqualizerDoesSomething(const Settings: TEqualizerSettings): Boolean;
{ What the kernel takes for Route; False if a band cannot be expressed
  (a coefficient out of the Q28 range). }
function KernelEqualizer(const Settings: TEqualizerSettings; Route: LongWord; out Kernel: TAbiAudioEqualizer): Boolean;

function BandKindCode(Kind: TEqualizerBandKind): string;
{ A name for people: "Peaking", "Low shelf"... }
function BandKindName(Kind: TEqualizerBandKind): string;
function BandHasGain(Kind: TEqualizerBandKind): Boolean;
function EqualizerText(const Settings: TEqualizerSettings): string;
{ Reads the text form; False (Settings flat) if it is not one. }
function ParseEqualizerText(const Text: string; out Settings: TEqualizerSettings): Boolean;
{ A number as the text form writes it: at most Decimals places, no
  trailing zeros. }
function NumberText(Value: Double; Decimals: Integer): string;
{ A route's name in the settings and on the command line: main,
  speaker, headphones, lineout. }
function RouteKey(Route: LongWord): string;
function RouteFromKey(const Key: string; out Route: LongWord): Boolean;
{ For people: "Speakers", "Headphones"... }
function RouteName(Route: LongWord): string;

implementation

const
  CoefficientScale = 268435456.0; { 2^28 }
  GainScale = 16777216.0; { 2^24 }
  BandCodes: array[TEqualizerBandKind] of string = ('pk', 'ls', 'hs', 'lp', 'hp');
  BandNames: array[TEqualizerBandKind] of string = ('Peaking', 'Low shelf', 'High shelf', 'Low pass', 'High pass');

function Power10(Exponent: Double): Double;
begin
  Result := Exp(Exponent * Ln(10.0));
end;

function Log10Of(Value: Double): Double;
begin
  Result := Ln(Value) / Ln(10.0);
end;

function Within(Value, Lowest, Highest: Double): Double;
begin
  if Value < Lowest then
    Result := Lowest
  else if Value > Highest then
    Result := Highest
  else
    Result := Value;
end;

function FlatEqualizer: TEqualizerSettings;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Enabled := False;
  Result.Preamp := 0;
  Result.Limiter := False;
  Result.BandCount := 0;
end;

function MakeBand(Kind: TEqualizerBandKind; Frequency, Gain, Q: Double): TEqualizerBand;
begin
  Result.Kind := Kind;
  Result.Frequency := Frequency;
  Result.Gain := Gain;
  Result.Q := Q;
end;

function LimitedBand(const Band: TEqualizerBand): TEqualizerBand;
begin
  Result := Band;
  Result.Frequency := Within(Band.Frequency, MinimumBandFrequency, MaximumBandFrequency);
  Result.Gain := Within(Band.Gain, -MaximumBandGain, MaximumBandGain);
  Result.Q := Within(Band.Q, MinimumBandQ, MaximumBandQ);
end;

function AddBand(var Settings: TEqualizerSettings; const Band: TEqualizerBand): Boolean;
begin
  Result := Settings.BandCount < AudioEqualizerMaximumBands;
  if not Result then
    Exit;
  Settings.Bands[Settings.BandCount] := LimitedBand(Band);
  Inc(Settings.BandCount);
end;

procedure RemoveBand(var Settings: TEqualizerSettings; Index: Integer);
var
  Position: Integer;
begin
  if (Index < 0) or (Index >= Settings.BandCount) then
    Exit;
  for Position := Index to Settings.BandCount - 2 do
    Settings.Bands[Position] := Settings.Bands[Position + 1];
  Dec(Settings.BandCount);
end;

function BandHasGain(Kind: TEqualizerBandKind): Boolean;
begin
  Result := Kind in [BandPeaking, BandLowShelf, BandHighShelf];
end;

function DesignBiquad(const Band: TEqualizerBand; Rate: Double): TBiquad;
var
  A, Omega, CosOmega, Alpha, RootA: Double;
  B0, B1, B2, A0, A1, A2: Double;
  Limited: TEqualizerBand;
begin
  Limited := LimitedBand(Band);
  A := Power10(Limited.Gain / 40);
  Omega := 2 * Pi * Limited.Frequency / Rate;
  CosOmega := Cos(Omega);
  Alpha := Sin(Omega) / (2 * Limited.Q);
  RootA := Sqrt(A);
  case Limited.Kind of
    BandPeaking:
      begin
        B0 := 1 + Alpha * A;
        B1 := -2 * CosOmega;
        B2 := 1 - Alpha * A;
        A0 := 1 + Alpha / A;
        A1 := -2 * CosOmega;
        A2 := 1 - Alpha / A;
      end;
    BandLowShelf:
      begin
        B0 := A * ((A + 1) - (A - 1) * CosOmega + 2 * RootA * Alpha);
        B1 := 2 * A * ((A - 1) - (A + 1) * CosOmega);
        B2 := A * ((A + 1) - (A - 1) * CosOmega - 2 * RootA * Alpha);
        A0 := (A + 1) + (A - 1) * CosOmega + 2 * RootA * Alpha;
        A1 := -2 * ((A - 1) + (A + 1) * CosOmega);
        A2 := (A + 1) + (A - 1) * CosOmega - 2 * RootA * Alpha;
      end;
    BandHighShelf:
      begin
        B0 := A * ((A + 1) + (A - 1) * CosOmega + 2 * RootA * Alpha);
        B1 := -2 * A * ((A - 1) + (A + 1) * CosOmega);
        B2 := A * ((A + 1) + (A - 1) * CosOmega - 2 * RootA * Alpha);
        A0 := (A + 1) - (A - 1) * CosOmega + 2 * RootA * Alpha;
        A1 := 2 * ((A - 1) - (A + 1) * CosOmega);
        A2 := (A + 1) - (A - 1) * CosOmega - 2 * RootA * Alpha;
      end;
    BandLowPass:
      begin
        B0 := (1 - CosOmega) / 2;
        B1 := 1 - CosOmega;
        B2 := (1 - CosOmega) / 2;
        A0 := 1 + Alpha;
        A1 := -2 * CosOmega;
        A2 := 1 - Alpha;
      end;
  else
    begin
      B0 := (1 + CosOmega) / 2;
      B1 := -(1 + CosOmega);
      B2 := (1 + CosOmega) / 2;
      A0 := 1 + Alpha;
      A1 := -2 * CosOmega;
      A2 := 1 - Alpha;
    end;
  end;
  Result.B0 := B0 / A0;
  Result.B1 := B1 / A0;
  Result.B2 := B2 / A0;
  Result.A1 := A1 / A0;
  Result.A2 := A2 / A0;
end;

function BiquadResponse(const Biquad: TBiquad; Frequency, Rate: Double): Double;
var
  Omega: Double;
  C1, S1, C2, S2: Double;
  NumeratorReal, NumeratorImaginary, DenominatorReal, DenominatorImaginary: Double;
  Numerator, Denominator: Double;
begin
  Omega := 2 * Pi * Frequency / Rate;
  C1 := Cos(Omega);
  S1 := Sin(Omega);
  C2 := Cos(2 * Omega);
  S2 := Sin(2 * Omega);
  { H(z) at z = e^jw: (b0 + b1 e^-jw + b2 e^-2jw) / (1 + a1 e^-jw + a2 e^-2jw). }
  NumeratorReal := Biquad.B0 + Biquad.B1 * C1 + Biquad.B2 * C2;
  NumeratorImaginary := -(Biquad.B1 * S1 + Biquad.B2 * S2);
  DenominatorReal := 1 + Biquad.A1 * C1 + Biquad.A2 * C2;
  DenominatorImaginary := -(Biquad.A1 * S1 + Biquad.A2 * S2);
  Numerator := NumeratorReal * NumeratorReal + NumeratorImaginary * NumeratorImaginary;
  Denominator := DenominatorReal * DenominatorReal + DenominatorImaginary * DenominatorImaginary;
  if (Numerator <= 1E-30) or (Denominator <= 1E-30) then
    Exit(-150);
  Result := 10 * Log10Of(Numerator / Denominator);
end;

function EqualizerResponse(const Settings: TEqualizerSettings; Frequency: Double): Double;
var
  Index: Integer;
begin
  Result := 0;
  if not Settings.Enabled then
    Exit;
  Result := Settings.Preamp;
  for Index := 0 to Settings.BandCount - 1 do
    Result := Result + BiquadResponse(DesignBiquad(Settings.Bands[Index], EqualizerSampleRate), Frequency,
      EqualizerSampleRate);
end;

function EqualizerPeak(const Settings: TEqualizerSettings): Double;
var
  Step: Integer;
  Frequency, Response: Double;
begin
  Result := EqualizerResponse(Settings, MinimumBandFrequency);
  { 200 points a decade over three decades. }
  for Step := 1 to 600 do
  begin
    Frequency := MinimumBandFrequency * Power10(Step / 200);
    Response := EqualizerResponse(Settings, Frequency);
    if Response > Result then
      Result := Response;
  end;
end;

function EqualizerDoesSomething(const Settings: TEqualizerSettings): Boolean;
begin
  Result := Settings.Enabled and ((Settings.BandCount > 0) or (Abs(Settings.Preamp) > 0.001) or Settings.Limiter);
end;

function Quantized(Value: Double; out Fixed: LongInt): Boolean;
var
  Scaled: Double;
begin
  Scaled := Value * CoefficientScale;
  Result := (Scaled < 2147483647.0) and (Scaled > -2147483647.0);
  if Result then
    Fixed := Round(Scaled)
  else
    Fixed := 0;
end;

function KernelEqualizer(const Settings: TEqualizerSettings; Route: LongWord; out Kernel: TAbiAudioEqualizer): Boolean;
var
  Index: Integer;
  Biquad: TBiquad;
begin
  FillChar(Kernel, SizeOf(Kernel), 0);
  Kernel.Route := Route;
  Kernel.Preamp := Round(Power10(Within(Settings.Preamp, MinimumPreamp, MaximumPreamp) / 20) * GainScale);
  Kernel.LimiterCeiling := Round(DefaultLimiterCeiling * GainScale);
  Result := True;
  if not EqualizerDoesSomething(Settings) then
  begin
    Kernel.Preamp := Round(GainScale);
    Exit;
  end;
  Kernel.Flags := AudioEqualizerEnabled;
  if Settings.Limiter then
    Kernel.Flags := Kernel.Flags or AudioEqualizerLimiter;
  Kernel.BandCount := Settings.BandCount;
  for Index := 0 to Settings.BandCount - 1 do
  begin
    Biquad := DesignBiquad(Settings.Bands[Index], EqualizerSampleRate);
    if not (Quantized(Biquad.B0, Kernel.Bands[Index].B0) and Quantized(Biquad.B1, Kernel.Bands[Index].B1) and
            Quantized(Biquad.B2, Kernel.Bands[Index].B2) and Quantized(Biquad.A1, Kernel.Bands[Index].A1) and
            Quantized(Biquad.A2, Kernel.Bands[Index].A2)) then
      Result := False;
  end;
end;

function BandKindCode(Kind: TEqualizerBandKind): string;
begin
  Result := BandCodes[Kind];
end;

function BandKindName(Kind: TEqualizerBandKind): string;
begin
  Result := BandNames[Kind];
end;

function NumberText(Value: Double; Decimals: Integer): string;
var
  Scaled: Int64;
  Factor: Int64;
  Whole, Fraction: Int64;
  Negative: Boolean;
  Digits: string;
  Index: Integer;
begin
  Factor := 1;
  for Index := 1 to Decimals do
    Factor := Factor * 10;
  Scaled := Round(Value * Factor);
  Negative := Scaled < 0;
  if Negative then
    Scaled := -Scaled;
  Whole := Scaled div Factor;
  Fraction := Scaled mod Factor;
  Str(Whole, Result);
  if Fraction <> 0 then
  begin
    Str(Fraction, Digits);
    while Length(Digits) < Decimals do
      Digits := '0' + Digits;
    while (Length(Digits) > 0) and (Digits[Length(Digits)] = '0') do
      Delete(Digits, Length(Digits), 1);
    Result := Result + '.' + Digits;
  end;
  if Negative then
    Result := '-' + Result;
end;

function EqualizerText(const Settings: TEqualizerSettings): string;
var
  Index: Integer;
  Band: TEqualizerBand;
begin
  if Settings.Enabled then
    Result := 'on'
  else
    Result := 'off';
  Result := Result + ' ' + NumberText(Settings.Preamp, 1);
  if Settings.Limiter then
    Result := Result + ' limit';
  for Index := 0 to Settings.BandCount - 1 do
  begin
    Band := Settings.Bands[Index];
    Result := Result + ' ' + BandCodes[Band.Kind] + ':' + NumberText(Band.Frequency, 0) + ':' +
      NumberText(Band.Gain, 1) + ':' + NumberText(Band.Q, 2);
  end;
end;

function NextWord(const Text: string; var Position: Integer): string;
var
  Start: Integer;
begin
  while (Position <= Length(Text)) and (Text[Position] in [' ', #9]) do
    Inc(Position);
  Start := Position;
  while (Position <= Length(Text)) and not (Text[Position] in [' ', #9]) do
    Inc(Position);
  Result := Copy(Text, Start, Position - Start);
end;

function ReadNumber(const Text: string; out Value: Double): Boolean;
var
  Code: Integer;
begin
  Val(Text, Value, Code);
  Result := (Text <> '') and (Code = 0);
end;

function ParseBand(const Word: string; out Band: TEqualizerBand): Boolean;
var
  Parts: array[0..3] of string;
  Count, Index: Integer;
  Kind: TEqualizerBandKind;
  Found: Boolean;
begin
  Result := False;
  Count := 0;
  Parts[0] := '';
  for Index := 1 to Length(Word) do
    if Word[Index] = ':' then
    begin
      Inc(Count);
      if Count > 3 then
        Exit;
      Parts[Count] := '';
    end
    else
      Parts[Count] := Parts[Count] + Word[Index];
  if Count <> 3 then
    Exit;
  Found := False;
  for Kind := Low(TEqualizerBandKind) to High(TEqualizerBandKind) do
    if BandCodes[Kind] = Parts[0] then
    begin
      Band.Kind := Kind;
      Found := True;
    end;
  if not Found then
    Exit;
  Result := ReadNumber(Parts[1], Band.Frequency) and ReadNumber(Parts[2], Band.Gain) and
    ReadNumber(Parts[3], Band.Q);
  if Result then
    Band := LimitedBand(Band);
end;

function ParseEqualizerText(const Text: string; out Settings: TEqualizerSettings): Boolean;
var
  Position: Integer;
  Word: string;
  Band: TEqualizerBand;
begin
  Settings := FlatEqualizer;
  Result := False;
  Position := 1;
  Word := NextWord(Text, Position);
  if Word = 'on' then
    Settings.Enabled := True
  else if Word <> 'off' then
    Exit;
  Word := NextWord(Text, Position);
  if not ReadNumber(Word, Settings.Preamp) then
  begin
    Settings := FlatEqualizer;
    Exit;
  end;
  Settings.Preamp := Within(Settings.Preamp, MinimumPreamp, MaximumPreamp);
  repeat
    Word := NextWord(Text, Position);
    if Word = '' then
      Break;
    if Word = 'limit' then
      Settings.Limiter := True
    else if not ParseBand(Word, Band) or not AddBand(Settings, Band) then
    begin
      Settings := FlatEqualizer;
      Exit;
    end;
  until False;
  Result := True;
end;

function RouteKey(Route: LongWord): string;
begin
  case Route of
    AudioRouteSpeaker: Result := 'speaker';
    AudioRouteHeadphones: Result := 'headphones';
    AudioRouteLineOut: Result := 'lineout';
  else
    Result := 'main';
  end;
end;

function RouteFromKey(const Key: string; out Route: LongWord): Boolean;
begin
  Result := True;
  if Key = 'main' then
    Route := AudioRouteMain
  else if (Key = 'speaker') or (Key = 'speakers') then
    Route := AudioRouteSpeaker
  else if Key = 'headphones' then
    Route := AudioRouteHeadphones
  else if Key = 'lineout' then
    Route := AudioRouteLineOut
  else
  begin
    Route := AudioRouteMain;
    Result := False;
  end;
end;

function RouteName(Route: LongWord): string;
begin
  case Route of
    AudioRouteSpeaker: Result := 'Speakers';
    AudioRouteHeadphones: Result := 'Headphones';
    AudioRouteLineOut: Result := 'Line out';
  else
    Result := 'Output';
  end;
end;

end.
