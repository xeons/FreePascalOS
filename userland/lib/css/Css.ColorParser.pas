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
  Parsing <color> (CSS Color Level 4 and 5): hex colors, named colors,
  transparent, currentcolor, system colors, rgb()/rgba(), hsl()/hsla()
  (legacy comma and modern space syntax), hwb(), lab(), lch(), oklab(),
  oklch(), color() in every predefined space, color-mix() and
  light-dark().

  Absolute colors become color values; currentcolor and system colors
  stay keywords (resolved when styles are computed); a color-mix() of
  something that is not absolute stays a color-mix function until then,
  and light-dark() always does (it depends on the element's color
  scheme).
}
unit Css.ColorParser;

{$mode objfpc}
{$H+}

interface

uses
  Css.Tokens, Css.Colors, Css.Values;

function ParseColor(var Cursor: TCssTokenCursor): TCssValue;
function ParseColorText(const Text: string): TCssValue;
{ The absolute color of a parsed color value, given the current color
  and the color scheme. False when Value is not a color. }
function ResolveColor(Value: TCssValue; const CurrentColor: TCssColor; Dark: Boolean; out Color: TCssColor): Boolean;
{ Whether Value is a color function kept until styles are computed
  (color-mix() of something not absolute, light-dark()). }
function IsComputedColorFunction(Value: TCssValue): Boolean;

implementation

uses
  Math, Css.Atoms, Css.Keywords, Css.Units, Css.Calc, Css.Tokenizer, Css.ValueParser, Css.Serialization, SysUtils;

type
  TChannel = record
    Value: Double;
    Missing: Boolean;
    Percent: Boolean;
    IsAngle: Boolean;
  end;
  TChannels = array[0..3] of TChannel;

function HexValue(Character: Char; out Value: Integer): Boolean;
begin
  Result := True;
  case Character of
    '0'..'9': Value := Ord(Character) - Ord('0');
    'a'..'f': Value := Ord(Character) - Ord('a') + 10;
    'A'..'F': Value := Ord(Character) - Ord('A') + 10;
  else
    Result := False;
  end;
end;

function ParseHex(const Text: string; out Color: TCssColor): Boolean;
var
  Digits: array[0..7] of Integer;
  Index: Integer;
begin
  Result := False;
  if not (Length(Text) in [3, 4, 6, 8]) then
    Exit;
  for Index := 1 to Length(Text) do
    if not HexValue(Text[Index], Digits[Index - 1]) then
      Exit;
  case Length(Text) of
    3: Color := MakeRgbColor(Digits[0] * 17 / 255, Digits[1] * 17 / 255, Digits[2] * 17 / 255, 1);
    4: Color := MakeRgbColor(Digits[0] * 17 / 255, Digits[1] * 17 / 255, Digits[2] * 17 / 255, Digits[3] * 17 / 255);
    6: Color := MakeRgbColor((Digits[0] * 16 + Digits[1]) / 255, (Digits[2] * 16 + Digits[3]) / 255,
      (Digits[4] * 16 + Digits[5]) / 255, 1);
  else
    Color := MakeRgbColor((Digits[0] * 16 + Digits[1]) / 255, (Digits[2] * 16 + Digits[3]) / 255,
      (Digits[4] * 16 + Digits[5]) / 255, (Digits[6] * 16 + Digits[7]) / 255);
  end;
  Result := True;
end;

{ One channel: a number, percentage, angle, 'none', a math function, or
  (in a relative color) one of the origin color's channel keywords. }
function ParseChannel(var Cursor: TCssTokenCursor; const Keywords: TCssCalcKeywords; out Channel: TChannel): Boolean;
var
  Token: PCssToken;
  UnitValue: TCssUnit;
  Node: TCssCalcNode;
  Category: TCssUnitCategory;
  Index: Integer;
begin
  Channel := Default(TChannel);
  Result := False;
  Cursor.SkipWhitespace;
  Token := Cursor.Peek;
  case Token^.Kind of
    tkNumber: Channel.Value := Token^.Number;
    tkPercentage:
      begin
        Channel.Value := Token^.Number;
        Channel.Percent := True;
      end;
    tkDimension:
      begin
        UnitValue := UnitByName(Token^.Text);
        if UnitCategory(UnitValue) <> ucAngle then
          Exit;
        Channel.Value := Token^.Number * CanonicalFactor(UnitValue);
        Channel.IsAngle := True;
      end;
    tkIdent:
      if AsciiSameText(Token^.Text, 'none') then
        Channel.Missing := True
      else
      begin
        Index := Keywords.Count - 1;
        while (Index >= 0) and not AsciiSameText(Token^.Text, Keywords.Names[Index]) do
          Dec(Index);
        if Index < 0 then
          Exit;
        Channel.Value := Keywords.Values[Index];
      end;
    tkFunction:
      begin
        for Category in [ucNumber, ucPercent, ucAngle] do
        begin
          Node := ParseMathFunctionWithKeywords(Cursor, Category, ucPercent, Keywords);
          if Node <> nil then
          begin
            try
              Channel.Value := EvaluateCalc(Node, nil, nil);
            finally
              Node.Free;
            end;
            Channel.Percent := Category = ucPercent;
            Channel.IsAngle := Category = ucAngle;
            Exit(True);
          end;
        end;
        Exit;
      end;
  else
    Exit;
  end;
  Inc(Cursor.Position);
  Result := True;
end;

{ The channels of a color function: three (or four in legacy syntax)
  separated by commas, or three separated by spaces and an optional
  "/ alpha". Count is 3 or 4; Legacy says commas were used. }
function ParseChannels(Contents: TCssTokenCursor; AllowLegacy: Boolean; const Keywords: TCssCalcKeywords;
  out Channels: TChannels; out Count: Integer; out Legacy: Boolean): Boolean;
var
  Index: Integer;
begin
  Result := False;
  Count := 0;
  Legacy := False;
  for Index := 0 to 3 do
    Channels[Index] := Default(TChannel);
  if not ParseChannel(Contents, Keywords, Channels[0]) then
    Exit;
  Count := 1;
  Contents.SkipWhitespace;
  if Contents.PeekKind = tkComma then
  begin
    if not AllowLegacy or (Keywords.Count > 0) or Channels[0].Missing then
      Exit;
    Legacy := True;
    while Contents.PeekKind = tkComma do
    begin
      Inc(Contents.Position);
      if (Count = 4) or not ParseChannel(Contents, Keywords, Channels[Count]) or Channels[Count].Missing then
        Exit;
      Inc(Count);
      Contents.SkipWhitespace;
    end;
    Result := Contents.AtEnd and (Count >= 3);
    Exit;
  end;
  while Count < 3 do
  begin
    if not ParseChannel(Contents, Keywords, Channels[Count]) then
      Exit;
    Inc(Count);
  end;
  Contents.SkipWhitespace;
  if IsDelimToken(Contents.Peek, '/') then
  begin
    Inc(Contents.Position);
    if not ParseChannel(Contents, Keywords, Channels[3]) then
      Exit;
    Count := 4;
  end;
  Result := Contents.AtEndIgnoringWhitespace;
end;

function Clamp(Value, Low, High: Double): Double;
begin
  Result := Max(Low, Min(High, Value));
end;

{ The alpha channel (0..1); left out, it is opaque, or in a relative
  color the origin's (the fourth keyword, alpha). }
function AlphaOf(const Channels: TChannels; Count: Integer; const Keywords: TCssCalcKeywords; var Mask: Byte): Double;
begin
  if (Count < 4) and (Keywords.Count = 4) then
    Exit(Keywords.Values[3]);
  if Count < 4 then
    Exit(1);
  if Channels[3].Missing then
  begin
    Mask := Mask or 8;
    Exit(0);
  end;
  if Channels[3].Percent then
    Result := Clamp(Channels[3].Value / 100, 0, 1)
  else
    Result := Clamp(Channels[3].Value, 0, 1);
end;

function ChannelValue(const Channel: TChannel; PercentReference: Double; Index: Integer; var Mask: Byte): Double;
begin
  if Channel.Missing then
  begin
    Mask := Mask or (1 shl Index);
    Exit(0);
  end;
  if Channel.Percent then
    Result := Channel.Value * PercentReference / 100
  else
    Result := Channel.Value;
end;

function HueValue(const Channel: TChannel; Index: Integer; var Mask: Byte): Double;
begin
  if Channel.Missing then
  begin
    Mask := Mask or (1 shl Index);
    Exit(0);
  end;
  Result := Channel.Value;
  Result := Result - 360 * Floor(Result / 360);
end;

function ParseRgb(Contents: TCssTokenCursor; const Keywords: TCssCalcKeywords; out Color: TCssColor): Boolean;
var
  Channels: TChannels;
  Count, Index: Integer;
  Legacy: Boolean;
  Mask: Byte;
  Values: array[0..2] of Double;
begin
  Result := False;
  if not ParseChannels(Contents, True, Keywords, Channels, Count, Legacy) then
    Exit;
  if Legacy then
    for Index := 1 to 2 do
      if Channels[Index].Percent <> Channels[0].Percent then
        Exit;
  Mask := 0;
  for Index := 0 to 2 do
  begin
    if Channels[Index].IsAngle then
      Exit;
    Values[Index] := Clamp(ChannelValue(Channels[Index], 255, Index, Mask), 0, 255) / 255;
  end;
  Color := MakeRgbColor(Values[0], Values[1], Values[2], AlphaOf(Channels, Count, Keywords, Mask));
  Color.MissingMask := Mask;
  Result := True;
end;

function ParseHslOrHwb(Contents: TCssTokenCursor; IsHwb: Boolean; const Keywords: TCssCalcKeywords;
  out Color: TCssColor): Boolean;
var
  Channels: TChannels;
  Count: Integer;
  Legacy: Boolean;
  Mask: Byte;
  Second, Third: Double;
begin
  Result := False;
  if not ParseChannels(Contents, not IsHwb, Keywords, Channels, Count, Legacy) then
    Exit;
  if Channels[0].Percent or Channels[1].IsAngle or Channels[2].IsAngle then
    Exit;
  if Legacy and not (Channels[1].Percent and Channels[2].Percent) then
    Exit;
  Mask := 0;
  Second := Max(0, ChannelValue(Channels[1], 100, 1, Mask));
  Third := ChannelValue(Channels[2], 100, 2, Mask);
  if IsHwb then
    Third := Max(0, Third)
  else
    Third := Clamp(Third, 0, 100);
  if IsHwb then
    Color := MakeColor(csHwb, HueValue(Channels[0], 0, Mask), Second, Third, AlphaOf(Channels, Count, Keywords, Mask))
  else
    Color := MakeColor(csHsl, HueValue(Channels[0], 0, Mask), Second, Third, AlphaOf(Channels, Count, Keywords, Mask));
  Color.MissingMask := Mask;
  Color.Legacy := True;
  { The legacy forms are sRGB colors (serialized as rgb()). }
  if Mask = 0 then
  begin
    Color := ConvertColor(Color, csSrgb);
    Color.Legacy := True;
  end;
  Result := True;
end;

function ParseLabLike(Contents: TCssTokenCursor; Space: TCssColorSpace; const Keywords: TCssCalcKeywords;
  out Color: TCssColor): Boolean;
var
  Channels: TChannels;
  Count: Integer;
  Legacy: Boolean;
  Mask: Byte;
  LightnessReference, ChromaReference: Double;
  Lightness, Second, Third: Double;
begin
  Result := False;
  if not ParseChannels(Contents, False, Keywords, Channels, Count, Legacy) then
    Exit;
  if Channels[0].IsAngle or Channels[1].IsAngle then
    Exit;
  Mask := 0;
  if Space in [csLab, csLch] then
    LightnessReference := 100
  else
    LightnessReference := 1;
  case Space of
    csLab: ChromaReference := 125;
    csLch: ChromaReference := 150;
  else
    ChromaReference := 0.4;
  end;
  Lightness := Clamp(ChannelValue(Channels[0], LightnessReference, 0, Mask), 0, LightnessReference);
  Second := ChannelValue(Channels[1], ChromaReference, 1, Mask);
  if Space in [csLch, csOklch] then
  begin
    if Channels[2].Percent then
      Exit;
    Second := Max(0, Second);
    Third := HueValue(Channels[2], 2, Mask);
  end
  else
  begin
    if Channels[2].IsAngle then
      Exit;
    Third := ChannelValue(Channels[2], ChromaReference, 2, Mask);
  end;
  Color := MakeColor(Space, Lightness, Second, Third, AlphaOf(Channels, Count, Keywords, Mask));
  Color.MissingMask := Mask;
  Result := True;
end;

function ParseColorFunctionSpace(Contents: TCssTokenCursor; const Keywords: TCssCalcKeywords;
  out Color: TCssColor): Boolean;
var
  Token: PCssToken;
  Space: TCssColorSpace;
  Channels: TChannels;
  Count, Index: Integer;
  Legacy: Boolean;
  Mask: Byte;
  Values: array[0..2] of Double;
begin
  Result := False;
  Token := Contents.NextNonWhitespace;
  if (Token^.Kind <> tkIdent) or
    not ColorSpaceByKeyword(KeywordOfAtom(FindAtom(AsciiLowercase(Token^.Text))), Space) or
    (Space in [csHsl, csHwb, csLab, csLch, csOklab, csOklch]) then
    Exit;
  if not ParseChannels(Contents, False, Keywords, Channels, Count, Legacy) then
    Exit;
  Mask := 0;
  for Index := 0 to 2 do
  begin
    if Channels[Index].IsAngle then
      Exit;
    Values[Index] := ChannelValue(Channels[Index], 1, Index, Mask);
  end;
  Color := MakeColor(Space, Values[0], Values[1], Values[2], AlphaOf(Channels, Count, Keywords, Mask));
  Color.MissingMask := Mask;
  Result := True;
end;

{ ---- color-mix() ---- }

type
  TMixArguments = record
    Space: TCssColorSpace;
    Hue: THueInterpolation;
    Colors: array[0..1] of TCssValue;
    Percents: array[0..1] of Double;
    HasPercent: array[0..1] of Boolean;
  end;

procedure ReleaseMix(var Mix: TMixArguments);
begin
  ReleaseValue(Mix.Colors[0]);
  ReleaseValue(Mix.Colors[1]);
end;

{ "in <space> [<hue-method> hue]?" }
function ParseInterpolation(var Cursor: TCssTokenCursor; var Mix: TMixArguments): Boolean;
var
  Keyword: TCssKeyword;
  Token: PCssToken;
begin
  Result := False;
  Mix.Hue := hiShorter;
  Token := Cursor.NextNonWhitespace;
  if (Token^.Kind <> tkIdent) or not AsciiSameText(Token^.Text, 'in') then
    Exit;
  Token := Cursor.NextNonWhitespace;
  if Token^.Kind <> tkIdent then
    Exit;
  if not ColorSpaceByKeyword(KeywordOfAtom(FindAtom(AsciiLowercase(Token^.Text))), Mix.Space) then
    Exit;
  Keyword := PeekKeyword(Cursor);
  if KeywordIn(Keyword, [kwShorter, kwLonger, kwIncreasing, kwDecreasing]) then
  begin
    if not IsPolarSpace(Mix.Space) then
      Exit;
    Cursor.NextNonWhitespace;
    case Keyword of
      kwLonger: Mix.Hue := hiLonger;
      kwIncreasing: Mix.Hue := hiIncreasing;
      kwDecreasing: Mix.Hue := hiDecreasing;
    else
      Mix.Hue := hiShorter;
    end;
    if PeekKeyword(Cursor) <> kwHue then
      Exit;
    Cursor.NextNonWhitespace;
  end;
  Result := Cursor.AtEndIgnoringWhitespace;
end;

{ "<color> && <percentage [0,100]>?" }
function ParseMixPart(Cursor: TCssTokenCursor; var Mix: TMixArguments; Index: Integer): Boolean;
var
  Token: PCssToken;
begin
  Result := False;
  Cursor.SkipWhitespace;
  Token := Cursor.Peek;
  if Token^.Kind = tkPercentage then
  begin
    Mix.Percents[Index] := Token^.Number;
    Mix.HasPercent[Index] := True;
    Inc(Cursor.Position);
  end;
  Mix.Colors[Index] := ParseColor(Cursor);
  if Mix.Colors[Index] = nil then
    Exit;
  Cursor.SkipWhitespace;
  Token := Cursor.Peek;
  if (Token^.Kind = tkPercentage) and not Mix.HasPercent[Index] then
  begin
    Mix.Percents[Index] := Token^.Number;
    Mix.HasPercent[Index] := True;
    Inc(Cursor.Position);
  end;
  if Mix.HasPercent[Index] and ((Mix.Percents[Index] < 0) or (Mix.Percents[Index] > 100)) then
    Exit;
  Result := Cursor.AtEndIgnoringWhitespace;
end;

function ParseMixArguments(Contents: TCssTokenCursor; out Mix: TMixArguments): Boolean;
var
  Parts: array[0..2] of TCssTokenCursor;
  Count, Start: Integer;
  Finished: Boolean;
begin
  Result := False;
  Mix := Default(TMixArguments);
  Count := 0;
  Start := Contents.Position;
  repeat
    Finished := Contents.AtEnd;
    if not Finished then
      if Contents.Next^.Kind <> tkComma then
        Continue;
    if Count = 3 then
      Exit;
    if Finished then
      Parts[Count] := TCssTokenCursor.CreateRange(Contents.Tokens, Start, Contents.Stop)
    else
      Parts[Count] := TCssTokenCursor.CreateRange(Contents.Tokens, Start, Contents.Position - 1);
    Inc(Count);
    Start := Contents.Position;
  until Finished;
  if Count <> 3 then
    Exit;
  if not ParseInterpolation(Parts[0], Mix) then
    Exit;
  if not ParseMixPart(Parts[1], Mix, 0) or not ParseMixPart(Parts[2], Mix, 1) then
  begin
    ReleaseMix(Mix);
    Exit;
  end;
  { Both percentages zero is invalid. }
  if Mix.HasPercent[0] and Mix.HasPercent[1] and (Mix.Percents[0] + Mix.Percents[1] = 0) then
  begin
    ReleaseMix(Mix);
    Exit;
  end;
  Result := True;
end;

function MixResolved(const Mix: TMixArguments; const First, Second: TCssColor): TCssColor;
var
  P1, P2, Sum, Scale: Double;
begin
  if Mix.HasPercent[0] and Mix.HasPercent[1] then
  begin
    P1 := Mix.Percents[0];
    P2 := Mix.Percents[1];
  end
  else if Mix.HasPercent[0] then
  begin
    P1 := Mix.Percents[0];
    P2 := 100 - P1;
  end
  else if Mix.HasPercent[1] then
  begin
    P2 := Mix.Percents[1];
    P1 := 100 - P2;
  end
  else
  begin
    P1 := 50;
    P2 := 50;
  end;
  Sum := P1 + P2;
  Scale := 1;
  if Sum < 100 then
    Scale := Sum / 100;
  Result := MixColors(Mix.Space, Mix.Hue, First, P1 / Sum, Second, P2 / Sum, Scale);
end;

{ The unresolved form: color-mix(in <space> ..., <color> <p>?, <color> <p>?) }
function MixAsValue(const Mix: TMixArguments; Contents: TCssTokenCursor): TCssValue;
var
  Interpolation, Part: TCssValue;
  Index: Integer;
begin
  Result := NewFunction('color-mix');
  Interpolation := NewList(lsSpace);
  Interpolation.Add(NewKeyword(kwIn));
  Interpolation.Add(NewCustomIdent(ColorSpaceName(Mix.Space)));
  if Mix.Hue <> hiShorter then
  begin
    case Mix.Hue of
      hiLonger: Interpolation.Add(NewKeyword(kwLonger));
      hiIncreasing: Interpolation.Add(NewKeyword(kwIncreasing));
    else
      Interpolation.Add(NewKeyword(kwDecreasing));
    end;
    Interpolation.Add(NewKeyword(kwHue));
  end;
  Result.Add(Interpolation);
  for Index := 0 to 1 do
  begin
    Part := NewList(lsSpace);
    Part.Add(Mix.Colors[Index].AddRef);
    if Mix.HasPercent[Index] then
      Part.Add(NewPercentage(Mix.Percents[Index]));
    Result.Add(Part);
  end;
end;

function ParseColorMix(Contents: TCssTokenCursor): TCssValue;
var
  Mix: TMixArguments;
  Written: TCssValue;
begin
  Result := nil;
  if not ParseMixArguments(Contents, Mix) then
    Exit;
  try
    if (Mix.Colors[0].Kind = vkColor) and (Mix.Colors[1].Kind = vkColor) then
    begin
      Result := NewColor(MixResolved(Mix, Mix.Colors[0].Color, Mix.Colors[1].Color));
      { The declared value reads back as the function, with one
        percentage given the other is written too. }
      if Mix.HasPercent[0] <> Mix.HasPercent[1] then
      begin
        if Mix.HasPercent[0] then
          Mix.Percents[1] := 100 - Mix.Percents[0]
        else
          Mix.Percents[0] := 100 - Mix.Percents[1];
        Mix.HasPercent[0] := True;
        Mix.HasPercent[1] := True;
      end;
      Written := MixAsValue(Mix, Contents);
      Result.Text := Written.Serialize;
      Written.Release;
    end
    else
      Result := MixAsValue(Mix, Contents);
  finally
    ReleaseMix(Mix);
  end;
end;

{ light-dark(<color>, <color>): kept as a function of the two colors. }
function ParseLightDark(Contents: TCssTokenCursor): TCssValue;
var
  Light, Dark: TCssValue;
begin
  Result := nil;
  Light := ParseColor(Contents);
  if Light = nil then
    Exit;
  Dark := nil;
  if SkipComma(Contents) then
    Dark := ParseColor(Contents);
  if (Dark = nil) or not Contents.AtEndIgnoringWhitespace then
  begin
    Light.Release;
    ReleaseValue(Dark);
    Exit;
  end;
  Result := NewFunction('light-dark');
  Result.Add(Light);
  Result.Add(Dark);
end;

type
  { While a relative color with an origin known only for an element
    (currentcolor, a system color, light-dark()) is resolved: that
    element's current color and scheme. }
  TRelativeContext = record
    Active: Boolean;
    CurrentColor: TCssColor;
    Dark: Boolean;
  end;

threadvar
  RelativeContext: TRelativeContext;

function IsColorFunctionName(const LowerName: string): Boolean;
begin
  Result := (LowerName = 'rgb') or (LowerName = 'rgba') or (LowerName = 'hsl') or (LowerName = 'hsla') or
    (LowerName = 'hwb') or (LowerName = 'lab') or (LowerName = 'lch') or (LowerName = 'oklab') or
    (LowerName = 'oklch') or (LowerName = 'color');
end;

{ A relative color kept as written until the element is known: the
  function with its arguments as one identifier. }
function IsDeferredRelativeColor(Value: TCssValue): Boolean;
begin
  Result := (Value <> nil) and (Value.Kind = vkFunction) and (Value.Count = 1) and
    (Value.Items[0].Kind = vkUnparsed) and IsColorFunctionName(Value.Text);
end;

function IsComputedColorFunction(Value: TCssValue): Boolean;
begin
  Result := (Value <> nil) and (Value.Kind = vkFunction) and
    (((Value.Text = 'color-mix') and (Value.Count = 3)) or ((Value.Text = 'light-dark') and (Value.Count = 2)) or
    IsDeferredRelativeColor(Value));
end;

{ Relative color syntax (CSS Color 5): a color function whose arguments
  start with "from <color>". The origin, converted to the function's
  space, gives the channel keywords (r g b, h s l, h w b, l a b, l c h,
  x y z, and alpha) their values, and Contents is left after it. False
  when the origin is not an absolute color (currentcolor, a system color,
  light-dark(), a relative color from one of them), unless such a color
  is being resolved for an element (RelativeContext). }
function ParseRelativeOrigin(const FunctionName: string; var Contents: TCssTokenCursor;
  out Keywords: TCssCalcKeywords): Boolean;
const
  RgbNames: array[0..2] of string = ('r', 'g', 'b');
  XyzNames: array[0..2] of string = ('x', 'y', 'z');
var
  Origin: TCssValue;
  Converted: TCssColor;
  Space: TCssColorSpace;
  Names: array[0..2] of string;
  Scale: Double;
  Index: Integer;
  Token: PCssToken;
  Saved: Integer;
  OriginColor: TCssColor;
begin
  Result := False;
  Keywords := Default(TCssCalcKeywords);
  Contents.NextNonWhitespace;
  Origin := ParseColor(Contents);
  if Origin = nil then
    Exit;
  try
    if Origin.Kind = vkColor then
      OriginColor := Origin.Color
    else if not RelativeContext.Active or
      not ResolveColor(Origin, RelativeContext.CurrentColor, RelativeContext.Dark, OriginColor) then
      Exit;
    Names := RgbNames;
    Scale := 1;
    if (FunctionName = 'rgb') or (FunctionName = 'rgba') then
    begin
      Space := csSrgb;
      Scale := 255;
    end
    else if (FunctionName = 'hsl') or (FunctionName = 'hsla') then
    begin
      Space := csHsl;
      Names[0] := 'h'; Names[1] := 's'; Names[2] := 'l';
    end
    else if FunctionName = 'hwb' then
    begin
      Space := csHwb;
      Names[0] := 'h'; Names[1] := 'w'; Names[2] := 'b';
    end
    else if (FunctionName = 'lab') or (FunctionName = 'oklab') then
    begin
      if FunctionName = 'lab' then
        Space := csLab
      else
        Space := csOklab;
      Names[0] := 'l'; Names[1] := 'a'; Names[2] := 'b';
    end
    else if (FunctionName = 'lch') or (FunctionName = 'oklch') then
    begin
      if FunctionName = 'lch' then
        Space := csLch
      else
        Space := csOklch;
      Names[0] := 'l'; Names[1] := 'c'; Names[2] := 'h';
    end
    else
    begin
      { color(from <color> <space> ...): the space comes next. }
      Saved := Contents.Position;
      Token := Contents.NextNonWhitespace;
      Contents.Position := Saved;
      if (Token^.Kind <> tkIdent) or
        not ColorSpaceByKeyword(KeywordOfAtom(FindAtom(AsciiLowercase(Token^.Text))), Space) then
        Exit;
      if Space in [csXyzD50, csXyzD65] then
        Names := XyzNames;
    end;
    Converted := ConvertColor(OriginColor, Space);
    for Index := 0 to 2 do
    begin
      Keywords.Names[Index] := Names[Index];
      Keywords.Values[Index] := Converted.Components[Index] * Scale;
    end;
    Keywords.Names[3] := 'alpha';
    Keywords.Values[3] := OriginColor.Alpha;
    if (OriginColor.MissingMask and 8) <> 0 then
      Keywords.Values[3] := 0;
    Keywords.Count := 4;
    Result := True;
  finally
    Origin.Release;
  end;
end;


{ Whether a relative color's syntax holds with any origin. }
function ValidWithBlackOrigin(const Text: string): Boolean;
var
  Saved: TRelativeContext;
  Value: TCssValue;
begin
  Saved := RelativeContext;
  RelativeContext.Active := True;
  RelativeContext.CurrentColor := MakeRgbColor(0, 0, 0, 1);
  RelativeContext.Dark := False;
  try
    Value := ParseColorText(Text);
    Result := (Value <> nil) and (Value.Kind = vkColor);
    ReleaseValue(Value);
  finally
    RelativeContext := Saved;
  end;
end;

{ Whether a color function's arguments start with "from". }
function StartsWithFrom(Contents: TCssTokenCursor): Boolean;
var
  Token: PCssToken;
begin
  Token := Contents.NextNonWhitespace;
  Result := (Token^.Kind = tkIdent) and AsciiSameText(Token^.Text, 'from');
end;

function ParseColor(var Cursor: TCssTokenCursor): TCssValue;
var
  Saved: Integer;
  Token: PCssToken;
  Lower: string;
  Color: TCssColor;
  Keyword: TCssKeyword;
  Contents: TCssTokenCursor;
  Parsed, Relative: Boolean;
  Keywords: TCssCalcKeywords;
  Written: string;
begin
  Result := nil;
  Saved := Cursor.Position;
  Cursor.SkipWhitespace;
  Token := Cursor.Peek;
  case Token^.Kind of
    tkHash:
      if ParseHex(Token^.Text, Color) then
      begin
        Inc(Cursor.Position);
        Exit(NewColor(Color));
      end;
    tkIdent:
      begin
        Lower := AsciiLowercase(Token^.Text);
        { Named colors keep their name for the declared value. }
        if FindNamedColor(Lower, Color) then
        begin
          Inc(Cursor.Position);
          Result := NewColor(Color);
          Result.Text := Lower;
          Exit;
        end;
        Keyword := KeywordOfAtom(FindAtom(Lower));
        if Keyword = kwTransparent then
        begin
          Inc(Cursor.Position);
          Result := NewColor(TransparentColor);
          Result.Text := 'transparent';
          Exit;
        end;
        if (Keyword = kwCurrentcolor) or IsSystemColorKeyword(Keyword) then
        begin
          Inc(Cursor.Position);
          Exit(NewKeyword(Keyword));
        end;
      end;
    tkFunction:
      begin
        Lower := AsciiLowercase(Token^.Text);
        Cursor.Next;
        Contents := Cursor.Contents(Token);
        Parsed := False;
        Keywords := Default(TCssCalcKeywords);
        Relative := (Lower <> 'color-mix') and (Lower <> 'light-dark') and StartsWithFrom(Contents);
        Written := Lower + '(' + Trim(SerializeTokens(Contents)) + ')';
        if Relative and not ParseRelativeOrigin(Lower, Contents, Keywords) then
        begin
          { An origin known only for an element: kept as written when the
            rest is valid (checked with black as the origin). }
          if not RelativeContext.Active and ValidWithBlackOrigin(Written) then
          begin
            Result := NewFunction(Lower);
            Result.Add(NewUnparsed(TokenizeCss(Copy(Written, Length(Lower) + 2, Length(Written) - Length(Lower) - 2))));
            Exit;
          end;
          Lower := '';
        end;
        if (Lower = 'rgb') or (Lower = 'rgba') then
          Parsed := ParseRgb(Contents, Keywords, Color)
        else if (Lower = 'hsl') or (Lower = 'hsla') then
          Parsed := ParseHslOrHwb(Contents, False, Keywords, Color)
        else if Lower = 'hwb' then
          Parsed := ParseHslOrHwb(Contents, True, Keywords, Color)
        else if Lower = 'lab' then
          Parsed := ParseLabLike(Contents, csLab, Keywords, Color)
        else if Lower = 'lch' then
          Parsed := ParseLabLike(Contents, csLch, Keywords, Color)
        else if Lower = 'oklab' then
          Parsed := ParseLabLike(Contents, csOklab, Keywords, Color)
        else if Lower = 'oklch' then
          Parsed := ParseLabLike(Contents, csOklch, Keywords, Color)
        else if Lower = 'color' then
          Parsed := ParseColorFunctionSpace(Contents, Keywords, Color)
        else if Lower = 'color-mix' then
        begin
          Result := ParseColorMix(Contents);
          if Result <> nil then
            Exit;
        end
        else if Lower = 'light-dark' then
        begin
          Result := ParseLightDark(Contents);
          if Result <> nil then
            Exit;
        end;
        if Parsed then
        begin
          { A relative color is a modern one: rgb(from ...) serializes as color(srgb ...). }
          if Relative and Color.Legacy then
          begin
            if Color.Space <> csSrgb then
              Color := ConvertColor(Color, csSrgb);
            Color.Legacy := False;
          end;
          Result := NewColor(Color);
          { A relative color reads back as written. }
          if Relative then
            Result.Text := Written;
          Exit;
        end;
      end;
  end;
  Cursor.Position := Saved;
end;

function ParseColorText(const Text: string): TCssValue;
var
  Cursor: TCssTokenCursor;
begin
  Cursor := TCssTokenCursor.Create(TokenizeCss(Text));
  Result := ParseColor(Cursor);
  if (Result <> nil) and not Cursor.AtEndIgnoringWhitespace then
    ReleaseValue(Result);
end;

{ A deferred relative color, parsed again with the element's current color
  and scheme for its origin. }
function ResolveDeferredRelative(Value: TCssValue; const CurrentColor: TCssColor; Dark: Boolean;
  out Color: TCssColor): Boolean;
var
  Saved: TRelativeContext;
  Parsed: TCssValue;
begin
  Color := TransparentColor;
  Saved := RelativeContext;
  RelativeContext.Active := True;
  RelativeContext.CurrentColor := CurrentColor;
  RelativeContext.Dark := Dark;
  try
    Parsed := ParseColorText(Value.Serialize);
    Result := (Parsed <> nil) and (Parsed.Kind = vkColor);
    if Result then
      Color := Parsed.Color;
    ReleaseValue(Parsed);
  finally
    RelativeContext := Saved;
  end;
end;

function ResolveColor(Value: TCssValue; const CurrentColor: TCssColor; Dark: Boolean; out Color: TCssColor): Boolean;
var
  Mix: TMixArguments;
  First, Second: TCssColor;
  Interpolation, Part: TCssValue;
  Index, Item: Integer;
  Keyword: TCssKeyword;
  Space: TCssColorSpace;
begin
  Result := False;
  Color := TransparentColor;
  if Value = nil then
    Exit;
  case Value.Kind of
    vkColor:
      begin
        Color := Value.Color;
        Exit(True);
      end;
    vkKeyword:
      begin
        if Value.Keyword = kwCurrentcolor then
          Color := CurrentColor
        else if IsSystemColorKeyword(Value.Keyword) then
          Color := SystemColor(Value.Keyword, Dark)
        else
          Exit;
        Exit(True);
      end;
    vkFunction:
      if IsDeferredRelativeColor(Value) then
        Result := ResolveDeferredRelative(Value, CurrentColor, Dark, Color)
      else if (Value.Text = 'light-dark') and (Value.Count = 2) then
        Result := ResolveColor(Value.Items[Ord(Dark)], CurrentColor, Dark, Color)
      else if (Value.Text = 'color-mix') and (Value.Count = 3) then
      begin
        Mix := Default(TMixArguments);
        Interpolation := Value.Items[0];
        Mix.Space := csSrgb;
        Mix.Hue := hiShorter;
        for Item := 0 to Interpolation.Count - 1 do
        begin
          if Interpolation.Items[Item].Kind = vkCustomIdent then
          begin
            for Space := Low(TCssColorSpace) to High(TCssColorSpace) do
              if ColorSpaceName(Space) = Interpolation.Items[Item].Text then
                Mix.Space := Space;
          end
          else
          begin
            Keyword := Interpolation.Items[Item].Keyword;
            if Keyword = kwLonger then Mix.Hue := hiLonger
            else if Keyword = kwIncreasing then Mix.Hue := hiIncreasing
            else if Keyword = kwDecreasing then Mix.Hue := hiDecreasing;
          end;
        end;
        for Index := 0 to 1 do
        begin
          Part := Value.Items[Index + 1];
          if Part.Count >= 2 then
          begin
            Mix.HasPercent[Index] := True;
            Mix.Percents[Index] := Part.Items[1].Number;
          end;
        end;
        if not ResolveColor(Value.Items[1].Items[0], CurrentColor, Dark, First) or
          not ResolveColor(Value.Items[2].Items[0], CurrentColor, Dark, Second) then
          Exit;
        Color := MixResolved(Mix, First, Second);
        Result := True;
      end;
  end;
end;

end.
