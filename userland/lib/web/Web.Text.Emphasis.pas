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
  Emphasis marks (CSS Text Decoration 3, 3).

  The mark a style draws (text-emphasis-style: a shape filled or open,
  or the first character of a string), on which side (over, or under
  with text-emphasis-position), and where: in half the text's font size,
  its em box against the text's em box (the em boxes centred in the
  content areas, as for ruby annotations). Inline layout gives an inline
  box the leading the marks need beyond its own (Web.Layout.Inline), and
  painting draws one mark centred over each character that is not a
  space, control or punctuation (Web.Paint.Builder).
}
unit Web.Text.Emphasis;

{$mode objfpc}
{$H+}

interface

uses
  Css.ComputedStyle, Web.Dom, Web.Text.FontInstances;

const
  { The marks' size against the text's. }
  EmphasisScale = 0.5;

{ The mark Style draws (UTF-8); '' for none. }
function EmphasisMarkOf(Style: TCssComputedStyle): string;
{ The marks go under the text of Node (a text node or element) styled
  Style (else over): text-emphasis-position, whose auto is under for
  Chinese. }
function EmphasisUnder(Style: TCssComputedStyle; Node: TNode): Boolean;
{ The marks' font. }
function EmphasisFontOf(Style: TCssComputedStyle): TTextFont;
{ The leading the marks need on their side of a box of Style's font,
  beyond its content area; 0 without marks. }
function EmphasisLeading(Style: TCssComputedStyle): Single;
{ The marks' baseline against the text's (negative: above). }
function EmphasisBaselineOffset(Style: TCssComputedStyle; Node: TNode): Single;
{ Whether a character gets a mark: not spaces, controls or punctuation. }
function TakesEmphasisMark(CodePoint: LongWord): Boolean;

implementation

uses
  SysUtils, Character, Css.ComputedValues, Css.Keywords, Css.PropertyIds, Css.Values;

function ShapeMark(Shape: TCssKeyword; Open: Boolean): string;
begin
  case Shape of
    kwDot:
      if Open then
        Result := #$E2#$97#$A6
      else
        Result := #$E2#$80#$A2;
    kwDoubleCircle:
      if Open then
        Result := #$E2#$97#$8E
      else
        Result := #$E2#$97#$89;
    kwTriangle:
      if Open then
        Result := #$E2#$96#$B3
      else
        Result := #$E2#$96#$B2;
    kwSesame:
      if Open then
        Result := #$EF#$B9#$86
      else
        Result := #$EF#$B9#$85;
  else
    if Open then
      Result := #$E2#$97#$8B
    else
      Result := #$E2#$97#$8F;
  end;
end;

{ The first character of a UTF-8 string. }
function FirstCharacter(const Text: string): string;
var
  Size: Integer;
begin
  if Text = '' then
    Exit('');
  case Ord(Text[1]) of
    $C0..$DF: Size := 2;
    $E0..$EF: Size := 3;
    $F0..$F7: Size := 4;
  else
    Size := 1;
  end;
  Result := Copy(Text, 1, Size);
end;

function EmphasisMarkOf(Style: TCssComputedStyle): string;
var
  Value: PCssComputedValue;
  Data: TCssValue;
  Open: Boolean;
  Shape: TCssKeyword;
  Index: Integer;
begin
  Result := '';
  Value := Style.Value(cpTextEmphasisStyle);
  Open := False;
  Shape := kwCircle;
  if Value^.Kind = cvKeyword then
  begin
    case TCssKeyword(Value^.Keyword) of
      kwNone: Exit;
      kwOpen: Open := True;
      kwFilled: ;
    else
      Shape := TCssKeyword(Value^.Keyword);
    end;
    Exit(ShapeMark(Shape, Open));
  end;
  if (Value^.Kind <> cvValue) or (Value^.Data = nil) then
    Exit;
  Data := Value^.Data;
  case Data.Kind of
    vkString: Exit(FirstCharacter(Data.Text));
    vkKeyword:
      begin
        if Data.Keyword = kwNone then
          Exit;
        if Data.Keyword = kwOpen then
          Open := True
        else if Data.Keyword <> kwFilled then
          Shape := Data.Keyword;
      end;
    vkList:
      for Index := 0 to Data.Count - 1 do
        if Data.Items[Index].IsKeyword(kwOpen) then
          Open := True
        else if (Data.Items[Index].Kind = vkKeyword) and not Data.Items[Index].IsKeyword(kwFilled) then
          Shape := Data.Items[Index].Keyword;
  end;
  Result := ShapeMark(Shape, Open);
end;

{ The language of Node's element (its lang attribute or an ancestor's). }
function LanguageOf(Node: TNode): string;
var
  Element: TElement;
begin
  Result := '';
  if (Node <> nil) and not Node.IsElement then
    Node := Node.ParentNode;
  if (Node = nil) or not Node.IsElement then
    Exit;
  Element := TElement(Node);
  while Element <> nil do
  begin
    if Element.HasAttribute('lang') then
      Exit(LowerCase(Element.GetAttribute('lang')));
    Element := Element.ParentElement;
  end;
end;

function EmphasisUnder(Style: TCssComputedStyle; Node: TNode): Boolean;
var
  Value: PCssComputedValue;
  Index: Integer;
  Language: string;
begin
  Value := Style.Value(cpTextEmphasisPosition);
  if Value^.Kind = cvKeyword then
  begin
    if TCssKeyword(Value^.Keyword) = kwAuto then
    begin
      Language := LanguageOf(Node);
      Exit((Language = 'zh') or (Copy(Language, 1, 3) = 'zh-'));
    end;
    Exit(TCssKeyword(Value^.Keyword) = kwUnder);
  end;
  Result := False;
  if (Value^.Kind = cvValue) and (Value^.Data <> nil) then
  begin
    if Value^.Data.IsKeyword(kwUnder) then
      Exit(True);
    for Index := 0 to Value^.Data.Count - 1 do
      if Value^.Data.Items[Index].IsKeyword(kwUnder) then
        Exit(True);
  end;
end;

function EmphasisFontOf(Style: TCssComputedStyle): TTextFont;
begin
  Result := ScaledTextFontOf(Style, EmphasisScale);
end;

{ How far a font's content area reaches beyond its em box on each side
  (the em box centred in it). }
function EmOverhang(Font: TTextFont): Single;
begin
  Result := (Font.Ascent + Font.Descent - Font.Size) / 2;
end;

function EmphasisLeading(Style: TCssComputedStyle): Single;
begin
  Result := 0;
  if EmphasisMarkOf(Style) = '' then
    Exit;
  { The marks' em box sits on the text's: what it needs beyond the
    text's content area. }
  Result := Style.FontSize * EmphasisScale - EmOverhang(TextFontOf(Style));
  if Result < 0 then
    Result := 0;
end;

function EmphasisBaselineOffset(Style: TCssComputedStyle; Node: TNode): Single;
var
  Font, Mark: TTextFont;
begin
  Font := TextFontOf(Style);
  Mark := EmphasisFontOf(Style);
  if EmphasisUnder(Style, Node) then
    { The marks' em top on the text's em bottom. }
    Result := Font.Descent - EmOverhang(Font) + Mark.Ascent - EmOverhang(Mark)
  else
    { The marks' em bottom on the text's em top. }
    Result := -(Font.Ascent - EmOverhang(Font)) - (Mark.Descent - EmOverhang(Mark));
end;

function TakesEmphasisMark(CodePoint: LongWord): Boolean;
begin
  { Noncharacters (unassigned) take none, in any plane. }
  if ((CodePoint and $FFFE) = $FFFE) or ((CodePoint >= $FDD0) and (CodePoint <= $FDEF)) then
    Exit(False);
  if CodePoint > $FFFF then
    case CodePoint of
      { the format characters there, and the tags plane }
      $110BD, $110CD, $13430..$1343F, $1BCA0..$1BCA3, $1D173..$1D17A, $E0000..$EFFFF:
        Exit(False);
    else
      Exit(True);
    end;
  Result := not (TCharacter.GetUnicodeCategory(WideChar(CodePoint)) in [TUnicodeCategory.ucSpaceSeparator,
    TUnicodeCategory.ucLineSeparator, TUnicodeCategory.ucParagraphSeparator, TUnicodeCategory.ucControl,
    TUnicodeCategory.ucFormat, TUnicodeCategory.ucUnassigned, TUnicodeCategory.ucSurrogate,
    TUnicodeCategory.ucConnectPunctuation, TUnicodeCategory.ucDashPunctuation, TUnicodeCategory.ucOpenPunctuation,
    TUnicodeCategory.ucClosePunctuation, TUnicodeCategory.ucInitialPunctuation, TUnicodeCategory.ucFinalPunctuation,
    TUnicodeCategory.ucOtherPunctuation]);
end;

end.
