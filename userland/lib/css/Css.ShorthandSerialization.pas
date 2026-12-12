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
  A shorthand's value written from its longhands' (CSSOM "serialize a
  CSS value" for shorthands), the same for declared and computed values:
  the parts are the longhands' serializations in ShorthandLonghands
  order. Parts equal to the longhand's initial value are left out where
  the shorthand's grammar allows it, in the order browsers write them;
  list-valued shorthands (background, mask, transition, animation) are
  written layer by layer and need as many layers in every longhand. ''
  when the longhands cannot be written as the shorthand (a border with
  different sides, a font with a variant the shorthand cannot set).
}
unit Css.ShorthandSerialization;

{$mode objfpc}
{$H+}

interface

uses
  Css.PropertyIds;

type
  TStringArray = array of string;

function SerializeShorthandParts(Id: TCssPropertyId; const Parts: array of string): string;
{ The serialization of a longhand's initial value. }
function InitialText(Id: TCssPropertyId): string;
{ Text split at the top level occurrences of Separator (not inside
  brackets, functions or strings), each piece trimmed. }
function SplitTopLevel(const Text: string; Separator: Char): TStringArray;

implementation

uses
  SysUtils, Css.Shorthands, Css.InitialValues;

var
  InitialTexts: array[TCssPropertyId] of string;
  InitialKnown: array[TCssPropertyId] of Boolean;

function InitialText(Id: TCssPropertyId): string;
begin
  if not InitialKnown[Id] then
  begin
    InitialTexts[Id] := InitialValue(Id).Serialize;
    InitialKnown[Id] := True;
  end;
  Result := InitialTexts[Id];
end;

function SplitTopLevel(const Text: string; Separator: Char): TStringArray;
var
  Index, Depth, Start, Count: Integer;
  Quote: Char;
begin
  Result := nil;
  Count := 0;
  Depth := 0;
  Quote := #0;
  Start := 1;
  Index := 1;
  while Index <= Length(Text) + 1 do
  begin
    if Index > Length(Text) then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := Trim(Copy(Text, Start, Index - Start));
      Inc(Count);
    end
    else if Quote <> #0 then
    begin
      if Text[Index] = '\' then
        Inc(Index)
      else if Text[Index] = Quote then
        Quote := #0;
    end
    else
      case Text[Index] of
        '"', '''': Quote := Text[Index];
        '(', '[', '{': Inc(Depth);
        ')', ']', '}': Dec(Depth);
      else
        if (Text[Index] = Separator) and (Depth = 0) then
        begin
          SetLength(Result, Count + 1);
          Result[Count] := Trim(Copy(Text, Start, Index - Start));
          Inc(Count);
          Start := Index + 1;
        end;
      end;
    Inc(Index);
  end;
  { Runs of spaces give empty pieces. }
  Count := 0;
  for Index := 0 to High(Result) do
    if (Result[Index] <> '') or (Separator <> ' ') then
    begin
      Result[Count] := Result[Index];
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

{ Whether a part is its longhand's initial value (transparent computes
  to rgba(0, 0, 0, 0)). }
function IsInitial(const Part: string; Id: TCssPropertyId): Boolean;
var
  Initial: string;
begin
  Initial := InitialText(Id);
  Result := (Part = Initial) or ((Initial = 'transparent') and (Part = 'rgba(0, 0, 0, 0)'));
end;

{ ---- writing helpers ---- }

procedure AddItem(var Text: string; const Item: string);
begin
  if Item = '' then
    Exit;
  if Text <> '' then
    Text := Text + ' ';
  Text := Text + Item;
end;

{ Four sides, as short as they go. }
function SidesText(const Top, Right, Bottom, Left: string): string;
begin
  if Left <> Right then
    Result := Top + ' ' + Right + ' ' + Bottom + ' ' + Left
  else if Bottom <> Top then
    Result := Top + ' ' + Right + ' ' + Bottom
  else if Right <> Top then
    Result := Top + ' ' + Right
  else
    Result := Top;
end;

function PairText(const First, Second: string): string;
begin
  if First = Second then
    Result := First
  else
    Result := First + ' ' + Second;
end;

{ A border side: width, style and color, the initial ones left out
  (the width alone when all are). }
function BorderSideText(const Width, Style, Color: string; WidthId, StyleId, ColorId: TCssPropertyId): string;
begin
  Result := '';
  if not IsInitial(Width, WidthId) then
    AddItem(Result, Width);
  if not IsInitial(Style, StyleId) then
    AddItem(Result, Style);
  if not IsInitial(Color, ColorId) then
    AddItem(Result, Color);
  if Result = '' then
    Result := Width;
end;

function IsGridLineName(const Line: string): Boolean;
begin
  Result := (Line <> '') and (Line <> 'auto') and (Pos(' ', Line) = 0) and
    not (Line[1] in ['0'..'9', '-', '+']);
end;

{ CSS Grid: an end line is left out when it is the start line's name
  repeated or auto after a start that is not a name. }
function GridEndOmitted(const Start, Finish: string): Boolean;
begin
  if IsGridLineName(Start) then
    Result := Finish = Start
  else
    Result := Finish = 'auto';
end;

function GridLinesText(const Parts: array of string): string;
var
  Count, Index: Integer;
begin
  Count := Length(Parts);
  if Count = 4 then
  begin
    { Row start, column start, row end, column end. }
    if GridEndOmitted(Parts[1], Parts[3]) then
    begin
      Count := 3;
      if GridEndOmitted(Parts[0], Parts[2]) then
      begin
        Count := 2;
        if GridEndOmitted(Parts[0], Parts[1]) then
          Count := 1;
      end;
    end;
  end
  else if GridEndOmitted(Parts[0], Parts[1]) then
    Count := 1;
  Result := Parts[0];
  for Index := 1 to Count - 1 do
    Result := Result + ' / ' + Parts[Index];
end;

{ The layers of the list-valued parts; False when their counts differ. }
function SplitLayers(const Parts: array of string; out Layers: array of TStringArray; out Count: Integer): Boolean;
var
  Index: Integer;
begin
  Count := -1;
  for Index := 0 to High(Parts) do
  begin
    Layers[Index] := SplitTopLevel(Parts[Index], ',');
    if Count < 0 then
      Count := Length(Layers[Index])
    else if Length(Layers[Index]) <> Count then
      Exit(False);
  end;
  Result := Count > 0;
end;

{ ---- the shorthands ---- }

function BorderRadiusText(const Parts: array of string): string;
var
  Widths, Heights: array[0..3] of string;
  Pieces: TStringArray;
  Index: Integer;
begin
  for Index := 0 to 3 do
  begin
    Pieces := SplitTopLevel(Parts[Index], ' ');
    if Length(Pieces) = 0 then
      Exit('');
    Widths[Index] := Pieces[0];
    Heights[Index] := Pieces[High(Pieces)];
  end;
  Result := SidesText(Widths[0], Widths[1], Widths[2], Widths[3]);
  if (Widths[0] <> Heights[0]) or (Widths[1] <> Heights[1]) or (Widths[2] <> Heights[2]) or
    (Widths[3] <> Heights[3]) then
    Result := Result + ' / ' + SidesText(Heights[0], Heights[1], Heights[2], Heights[3]);
end;

{ Source, slice / width / outset, repeat. }
function BorderImageText(const Parts: array of string): string;
var
  HasSource, HasSlice, HasWidth, HasOutset, HasRepeat: Boolean;
begin
  HasSource := not IsInitial(Parts[0], cpBorderImageSource);
  HasSlice := not IsInitial(Parts[1], cpBorderImageSlice);
  HasWidth := not IsInitial(Parts[2], cpBorderImageWidth);
  HasOutset := not IsInitial(Parts[3], cpBorderImageOutset);
  HasRepeat := not IsInitial(Parts[4], cpBorderImageRepeat);
  if not (HasSource or HasSlice or HasWidth or HasOutset or HasRepeat) then
    Exit(Parts[0]);
  Result := '';
  if HasSource then
    Result := Parts[0];
  if HasSlice or HasWidth or HasOutset then
  begin
    AddItem(Result, Parts[1]);
    if HasWidth or HasOutset then
    begin
      Result := Result + ' /';
      if HasWidth then
        Result := Result + ' ' + Parts[2];
      if HasOutset then
        Result := Result + ' / ' + Parts[3];
    end;
  end;
  if HasRepeat then
    AddItem(Result, Parts[4]);
end;

function BorderText(const Parts: array of string): string;
var
  Index: Integer;
begin
  Result := '';
  { border resets border-image: set otherwise, border cannot say so. }
  for Index := 12 to 16 do
    if not IsInitial(Parts[Index], ShorthandLonghands(cpBorder)[Index]) then
      Exit;
  for Index := 1 to 3 do
    if (Parts[Index] <> Parts[0]) or (Parts[4 + Index] <> Parts[4]) or (Parts[8 + Index] <> Parts[8]) then
      Exit;
  Result := BorderSideText(Parts[0], Parts[4], Parts[8], cpBorderTopWidth, cpBorderTopStyle, cpBorderTopColor);
end;

{ background-position and mask-position: x y per layer. }
function PositionLayersText(const Parts: array of string): string;
var
  Layers: array[0..1] of TStringArray;
  Count, Index: Integer;
begin
  Result := '';
  if not SplitLayers(Parts, Layers, Count) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + Layers[0][Index] + ' ' + Layers[1][Index];
  end;
end;

{ Color, image, position x and y, size, repeat, attachment, origin, clip. }
function BackgroundText(const Parts: array of string): string;
var
  Layers: array[0..7] of TStringArray;
  Count, Index: Integer;
  Layer, Position, Origin, Clip: string;
begin
  Result := '';
  if not SplitLayers(Parts[1..8], Layers, Count) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    Layer := '';
    if not IsInitial(Layers[0][Index], cpBackgroundImage) then
      AddItem(Layer, Layers[0][Index]);
    if (not IsInitial(Layers[1][Index], cpBackgroundPositionX)) or
      (not IsInitial(Layers[2][Index], cpBackgroundPositionY)) or
      (not IsInitial(Layers[3][Index], cpBackgroundSize)) then
    begin
      Position := Layers[1][Index] + ' ' + Layers[2][Index];
      if not IsInitial(Layers[3][Index], cpBackgroundSize) then
        Position := Position + ' / ' + Layers[3][Index];
      AddItem(Layer, Position);
    end;
    if not IsInitial(Layers[4][Index], cpBackgroundRepeat) then
      AddItem(Layer, Layers[4][Index]);
    if not IsInitial(Layers[5][Index], cpBackgroundAttachment) then
      AddItem(Layer, Layers[5][Index]);
    Origin := Layers[6][Index];
    Clip := Layers[7][Index];
    if (not IsInitial(Origin, cpBackgroundOrigin)) or (not IsInitial(Clip, cpBackgroundClip)) then
    begin
      AddItem(Layer, Origin);
      if Clip <> Origin then
        AddItem(Layer, Clip);
    end;
    if (Index = Count - 1) and (not IsInitial(Parts[0], cpBackgroundColor)) then
      AddItem(Layer, Parts[0]);
    if Layer = '' then
      Layer := Layers[0][Index];
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + Layer;
  end;
end;

{ Image, position x and y, size, repeat, origin, clip, mode, composite. }
function MaskText(const Parts: array of string): string;
var
  Layers: array[0..8] of TStringArray;
  Count, Index: Integer;
  Layer, Position, Origin, Clip: string;
  HasImage, HasPosition, HasSize, HasRepeat, HasOrigin, HasClip, HasMode, HasComposite: Boolean;
begin
  Result := '';
  if not SplitLayers(Parts, Layers, Count) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    HasImage := not IsInitial(Layers[0][Index], cpMaskImage);
    HasPosition := (not IsInitial(Layers[1][Index], cpMaskPositionX)) or
      (not IsInitial(Layers[2][Index], cpMaskPositionY));
    HasSize := not IsInitial(Layers[3][Index], cpMaskSize);
    HasRepeat := not IsInitial(Layers[4][Index], cpMaskRepeat);
    Origin := Layers[5][Index];
    Clip := Layers[6][Index];
    HasOrigin := not IsInitial(Origin, cpMaskOrigin);
    HasClip := not IsInitial(Clip, cpMaskClip);
    HasMode := not IsInitial(Layers[7][Index], cpMaskMode);
    HasComposite := not IsInitial(Layers[8][Index], cpMaskComposite);
    Layer := '';
    if HasImage then
      AddItem(Layer, Layers[0][Index]);
    if HasPosition or HasSize then
    begin
      Position := Layers[1][Index] + ' ' + Layers[2][Index];
      if HasSize then
        Position := Position + ' / ' + Layers[3][Index];
      AddItem(Layer, Position);
    end;
    if HasRepeat then
      AddItem(Layer, Layers[4][Index]);
    if HasOrigin or (HasClip and (Clip <> 'no-clip')) then
      AddItem(Layer, Origin);
    if HasClip and (Clip <> Origin) then
      AddItem(Layer, Clip);
    if HasComposite then
      AddItem(Layer, Layers[8][Index]);
    if HasMode then
      AddItem(Layer, Layers[7][Index]);
    if Layer = '' then
      Layer := Layers[0][Index];
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + Layer;
  end;
end;

function IsTimingKeyword(const Name: string): Boolean;
begin
  Result := (Name = 'ease') or (Name = 'linear') or (Name = 'ease-in') or (Name = 'ease-out') or
    (Name = 'ease-in-out') or (Name = 'step-start') or (Name = 'step-end');
end;

{ Property, duration, timing function, delay, behavior. }
function TransitionText(const Parts: array of string): string;
var
  Layers: array[0..4] of TStringArray;
  Count, Index: Integer;
  Layer: string;
  HasDuration, HasTiming, HasDelay, HasBehavior: Boolean;
begin
  Result := '';
  if not SplitLayers(Parts, Layers, Count) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    HasDuration := not IsInitial(Layers[1][Index], cpTransitionDuration);
    HasTiming := not IsInitial(Layers[2][Index], cpTransitionTimingFunction);
    HasDelay := not IsInitial(Layers[3][Index], cpTransitionDelay);
    HasBehavior := not IsInitial(Layers[4][Index], cpTransitionBehavior);
    Layer := '';
    if (Layers[0][Index] <> 'all') or not (HasDuration or HasTiming or HasDelay or HasBehavior) then
      AddItem(Layer, Layers[0][Index]);
    if HasDuration or HasDelay then
      AddItem(Layer, Layers[1][Index]);
    if HasTiming then
      AddItem(Layer, Layers[2][Index]);
    if HasDelay then
      AddItem(Layer, Layers[3][Index]);
    if HasBehavior then
      AddItem(Layer, Layers[4][Index]);
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + Layer;
  end;
end;

{ Name, duration, timing function, delay, iteration count, direction,
  fill mode, play state, composition. A keyword of another longhand
  used as the name makes that longhand written too, so the name reads
  back as the name. }
function AnimationText(const Parts: array of string): string;
var
  Layers: array[0..7] of TStringArray;
  Count, Index: Integer;
  Layer, Name, Duration: string;
  HasDuration, HasDelay: Boolean;
  Composition: TStringArray;
begin
  Result := '';
  { animation resets animation-composition but cannot set it. }
  Composition := SplitTopLevel(Parts[8], ',');
  for Index := 0 to High(Composition) do
    if not IsInitial(Composition[Index], cpAnimationComposition) then
      Exit;
  if not SplitLayers(Parts[0..7], Layers, Count) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    Name := Layers[0][Index];
    Duration := Layers[1][Index];
    HasDuration := (Duration <> 'auto') and (Duration <> '0s');
    HasDelay := not IsInitial(Layers[3][Index], cpAnimationDelay);
    Layer := '';
    if HasDuration or HasDelay then
      AddItem(Layer, Duration);
    if (not IsInitial(Layers[2][Index], cpAnimationTimingFunction)) or IsTimingKeyword(Name) then
      AddItem(Layer, Layers[2][Index]);
    if HasDelay then
      AddItem(Layer, Layers[3][Index]);
    if not IsInitial(Layers[4][Index], cpAnimationIterationCount) then
      AddItem(Layer, Layers[4][Index]);
    if (not IsInitial(Layers[5][Index], cpAnimationDirection)) or (Name = 'normal') or (Name = 'reverse') or
      (Name = 'alternate') or (Name = 'alternate-reverse') then
      AddItem(Layer, Layers[5][Index]);
    if (not IsInitial(Layers[6][Index], cpAnimationFillMode)) or (Name = 'forwards') or (Name = 'backwards') or
      (Name = 'both') then
      AddItem(Layer, Layers[6][Index]);
    if (not IsInitial(Layers[7][Index], cpAnimationPlayState)) or (Name = 'running') or (Name = 'paused') then
      AddItem(Layer, Layers[7][Index]);
    if (Name <> 'none') or (Layer = '') then
      AddItem(Layer, Name);
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + Layer;
  end;
end;

{ font-stretch percentages that have a keyword. }
function StretchKeyword(const Stretch: string): string;
const
  Percentages: array[0..8] of string = ('50%', '62.5%', '75%', '87.5%', '100%', '112.5%', '125%', '150%', '200%');
  Keywords: array[0..8] of string = ('ultra-condensed', 'extra-condensed', 'condensed', 'semi-condensed',
    'normal', 'semi-expanded', 'expanded', 'extra-expanded', 'ultra-expanded');
var
  Index: Integer;
begin
  for Index := 0 to 8 do
    if (Stretch = Percentages[Index]) or (Stretch = Keywords[Index]) then
      Exit(Keywords[Index]);
  Result := '';
end;

{ Style, variant caps, weight, stretch, size, line height, family and
  the longhands font resets, which must be initial. }
function FontText(const Parts: array of string): string;
var
  Longhands: TCssPropertyIdArray;
  Index: Integer;
  Stretch: string;
begin
  Result := '';
  Longhands := ShorthandLonghands(cpFont);
  for Index := 7 to High(Parts) do
    if not IsInitial(Parts[Index], Longhands[Index]) then
      Exit;
  if (Parts[1] <> 'normal') and (Parts[1] <> 'small-caps') then
    Exit;
  Stretch := StretchKeyword(Parts[3]);
  if Stretch = '' then
    Exit;
  if Parts[0] <> 'normal' then
    AddItem(Result, Parts[0]);
  if Parts[1] <> 'normal' then
    AddItem(Result, Parts[1]);
  if (Parts[2] <> 'normal') and (Parts[2] <> '400') then
    AddItem(Result, Parts[2]);
  if Stretch <> 'normal' then
    AddItem(Result, Stretch);
  AddItem(Result, Parts[4]);
  if Parts[5] <> 'normal' then
    Result := Result + ' / ' + Parts[5];
  AddItem(Result, Parts[6]);
end;

{ Caps, ligatures, numeric, east asian, position: written as
  ligatures, caps, numeric, east asian, position. }
function FontVariantText(const Parts: array of string): string;
var
  Normals, Index: Integer;
begin
  Normals := 0;
  for Index := 0 to High(Parts) do
    if Parts[Index] = 'normal' then
      Inc(Normals);
  if Normals = Length(Parts) then
    Exit('normal');
  if Parts[1] = 'none' then
  begin
    if Normals = Length(Parts) - 1 then
      Exit('none');
    Exit('');
  end;
  Result := '';
  if Parts[1] <> 'normal' then
    AddItem(Result, Parts[1]);
  if Parts[0] <> 'normal' then
    AddItem(Result, Parts[0]);
  for Index := 2 to High(Parts) do
    if Parts[Index] <> 'normal' then
      AddItem(Result, Parts[Index]);
end;

{ Line, style, color, thickness: written line, thickness, style, color. }
function TextDecorationText(const Parts: array of string): string;
var
  SolidStyle, CurrentColor, AutoThickness: Boolean;
begin
  SolidStyle := IsInitial(Parts[1], cpTextDecorationStyle);
  CurrentColor := IsInitial(Parts[2], cpTextDecorationColor);
  AutoThickness := IsInitial(Parts[3], cpTextDecorationThickness);
  Result := '';
  if (SolidStyle and CurrentColor and AutoThickness) or (Parts[0] <> 'none') then
    AddItem(Result, Parts[0]);
  if not AutoThickness then
    AddItem(Result, Parts[3]);
  if not SolidStyle then
    AddItem(Result, Parts[1]);
  if not CurrentColor then
    AddItem(Result, Parts[2]);
end;

{ Position, image, type. }
function ListStyleText(const Parts: array of string): string;
begin
  Result := '';
  if (not IsInitial(Parts[0], cpListStylePosition)) or (Parts[2] = 'outside') then
    AddItem(Result, Parts[0]);
  if not IsInitial(Parts[1], cpListStyleImage) then
    AddItem(Result, Parts[1]);
  if not IsInitial(Parts[2], cpListStyleType) then
    AddItem(Result, Parts[2]);
  if Result = '' then
    Result := Parts[0];
end;

{ Rows, columns, areas: the areas form only when areas are none. }
function GridTemplateText(const Rows, Columns, Areas: string): string;
begin
  Result := '';
  if Areas <> 'none' then
    Exit;
  if (Rows = 'none') and (Columns = 'none') then
    Exit('none');
  Result := Rows + ' / ' + Columns;
end;

function GridText(const Parts: array of string): string;
var
  Rows, Columns, Flow: string;
begin
  Result := '';
  { Rows, columns, areas, auto rows, auto columns, auto flow. }
  if (Parts[3] = 'auto') and (Parts[4] = 'auto') and (Parts[5] = 'row') then
    Exit(GridTemplateText(Parts[0], Parts[1], Parts[2]));
  if Parts[2] <> 'none' then
    Exit;
  Flow := Parts[5];
  if (Pos('column', Flow) > 0) and (Parts[1] <> 'none') or (Pos('column', Flow) = 0) and (Parts[0] <> 'none') then
    Exit;
  if Pos('column', Flow) > 0 then
  begin
    if Parts[3] <> 'auto' then
      Exit;
    Rows := Parts[0];
    Columns := 'auto-flow';
    if Pos('dense', Flow) > 0 then
      Columns := Columns + ' dense';
    if Parts[4] <> 'auto' then
      Columns := Columns + ' ' + Parts[4];
    Result := Rows + ' / ' + Columns;
  end
  else
  begin
    if Parts[4] <> 'auto' then
      Exit;
    Rows := 'auto-flow';
    if Pos('dense', Flow) > 0 then
      Rows := Rows + ' dense';
    if Parts[3] <> 'auto' then
      Rows := Rows + ' ' + Parts[3];
    Result := Rows + ' / ' + Parts[1];
  end;
end;

function AllPartsText(const Parts: array of string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Parts) do
    AddItem(Result, Parts[Index]);
end;

{ font-synthesis: the parts that are auto, or none. }
function FontSynthesisText(const Parts: array of string): string;
const
  Names: array[0..3] of string = ('weight', 'style', 'small-caps', 'position');
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to 3 do
    if Parts[Index] = 'auto' then
      AddItem(Result, Names[Index])
    else if Parts[Index] <> 'none' then
      Exit('');
  if Result = '' then
    Result := 'none';
end;

function SerializeShorthandParts(Id: TCssPropertyId; const Parts: array of string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Parts) do
    if Parts[Index] = '' then
      Exit;
  case Id of
    cpMargin, cpPadding, cpInset, cpBorderWidth, cpBorderStyle, cpBorderColor, cpScrollMargin, cpScrollPadding:
      Result := SidesText(Parts[0], Parts[1], Parts[2], Parts[3]);
    cpMarginBlock, cpMarginInline, cpPaddingBlock, cpPaddingInline, cpInsetBlock, cpInsetInline,
    cpBorderBlockWidth, cpBorderBlockStyle, cpBorderBlockColor, cpBorderInlineWidth, cpBorderInlineStyle,
    cpBorderInlineColor, cpGap, cpOverflow, cpPlaceContent, cpPlaceItems, cpPlaceSelf, cpScrollMarginBlock,
    cpScrollMarginInline, cpScrollPaddingBlock, cpScrollPaddingInline, cpOverscrollBehavior,
    cpContainIntrinsicSize:
      Result := PairText(Parts[0], Parts[1]);
    cpMarker:
      if (Parts[0] = Parts[1]) and (Parts[1] = Parts[2]) then
        Result := Parts[0];
    cpTextEmphasis:
      if Parts[1] = 'currentcolor' then
        Result := Parts[0]
      else if Parts[0] = 'none' then
        Result := Parts[1]
      else
        Result := Parts[0] + ' ' + Parts[1];
    cpFontSynthesis: Result := FontSynthesisText(Parts);
    cpPageBreakBefore, cpPageBreakAfter:
      if Parts[0] = 'page' then
        Result := 'always'
      else if (Parts[0] = 'auto') or (Parts[0] = 'avoid') or (Parts[0] = 'left') or (Parts[0] = 'right') then
        Result := Parts[0];
    cpPageBreakInside:
      if (Parts[0] = 'auto') or (Parts[0] = 'avoid') then
        Result := Parts[0];
    cpPositionTry:
      if Parts[0] = 'normal' then
        Result := Parts[1]
      else
        Result := Parts[0] + ' ' + Parts[1];
    cpBorderTop, cpBorderRight, cpBorderBottom, cpBorderLeft, cpBorderBlockStart, cpBorderBlockEnd,
    cpBorderInlineStart, cpBorderInlineEnd:
      Result := BorderSideText(Parts[0], Parts[1], Parts[2], cpBorderTopWidth, cpBorderTopStyle,
        cpBorderTopColor);
    cpBorderBlock, cpBorderInline:
      if (Parts[0] = Parts[1]) and (Parts[2] = Parts[3]) and (Parts[4] = Parts[5]) then
        Result := BorderSideText(Parts[0], Parts[2], Parts[4], cpBorderTopWidth, cpBorderTopStyle,
          cpBorderTopColor);
    cpBorder: Result := BorderText(Parts);
    cpBorderRadius: Result := BorderRadiusText(Parts);
    cpBorderImage: Result := BorderImageText(Parts);
    cpOutline:
      begin
        { Written color, style, width; the style alone when all are initial. }
        { auto and currentcolor both draw in the text color. }
        if (not IsInitial(Parts[2], cpOutlineColor)) and (Parts[2] <> 'currentcolor') then
          AddItem(Result, Parts[2]);
        if not IsInitial(Parts[1], cpOutlineStyle) then
          AddItem(Result, Parts[1]);
        if not IsInitial(Parts[0], cpOutlineWidth) then
          AddItem(Result, Parts[0]);
        if Result = '' then
          Result := Parts[1];
      end;
    cpBackground: Result := BackgroundText(Parts);
    cpBackgroundPosition, cpMaskPosition: Result := PositionLayersText(Parts);
    cpMask: Result := MaskText(Parts);
    cpFont: Result := FontText(Parts);
    cpFontVariant: Result := FontVariantText(Parts);
    cpFlexFlow:
      if IsInitial(Parts[1], cpFlexWrap) then
        Result := Parts[0]
      else if IsInitial(Parts[0], cpFlexDirection) then
        Result := Parts[1]
      else
        Result := Parts[0] + ' ' + Parts[1];
    cpGridRow, cpGridColumn, cpGridArea: Result := GridLinesText(Parts);
    cpGridTemplate: Result := GridTemplateText(Parts[0], Parts[1], Parts[2]);
    cpGrid: Result := GridText(Parts);
    cpListStyle: Result := ListStyleText(Parts);
    cpTextDecoration: Result := TextDecorationText(Parts);
    cpTransition: Result := TransitionText(Parts);
    cpAnimation: Result := AnimationText(Parts);
    cpColumns:
      if Parts[0] = 'auto' then
        Result := Parts[1]
      else if Parts[1] = 'auto' then
        Result := Parts[0]
      else
        Result := Parts[0] + ' ' + Parts[1];
    cpContainer:
      if Parts[1] = 'normal' then
        Result := Parts[0]
      else
        Result := Parts[0] + ' / ' + Parts[1];
    cpWhiteSpace: Result := SerializeWhiteSpace(Parts[0], Parts[1]);
    cpTextWrap: Result := SerializeTextWrap(Parts[0], Parts[1]);
  else
    Result := AllPartsText(Parts);
  end;
end;

end.
