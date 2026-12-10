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
  The legacy WebKit gradients pages still use (Compatibility Standard,
  the gradient sections), rewritten as the standard ones:

    -webkit-linear-gradient(<side or angle>?, stops)   the side is where
      it starts (top = to bottom); angles turn the other way (0deg is to
      the right, 90deg up)
    -webkit-radial-gradient(<position>?, <shape size>?, stops)
      (contain = closest-side, cover = farthest-corner)
    -webkit-repeating-linear-gradient, -webkit-repeating-radial-gradient
    -webkit-gradient(linear, <point>, <point>, from(), to(), color-stop())
    -webkit-gradient(radial, <point>, <radius>, <point>, <radius>, ...)
}
unit Css.LegacyGradients;

{$mode objfpc}
{$H+}

interface

uses
  Css.Tokens;

{ Whether a function name is a legacy gradient. }
function IsLegacyGradientFunction(const LowerName: string): Boolean;
{ The standard gradient's function name and contents for a legacy one;
  False when it is not valid. }
function TranslateLegacyGradient(const LowerName: string; Contents: TCssTokenCursor; out StandardName,
  StandardContents: string): Boolean;

implementation

uses
  SysUtils, Math, Css.Atoms, Css.Keywords, Css.Values, Css.Units, Css.ValueParser, Css.Serialization, Css.Images;

function IsLegacyGradientFunction(const LowerName: string): Boolean;
begin
  Result := (LowerName = '-webkit-linear-gradient') or (LowerName = '-webkit-repeating-linear-gradient') or
    (LowerName = '-webkit-radial-gradient') or (LowerName = '-webkit-repeating-radial-gradient') or
    (LowerName = '-webkit-gradient');
end;

function PieceText(Piece: TCssTokenCursor): string;
begin
  Result := Trim(SerializeTokens(Piece));
end;

function OppositeSide(Keyword: TCssKeyword): string;
begin
  case Keyword of
    kwTop: Result := 'bottom';
    kwBottom: Result := 'top';
    kwLeft: Result := 'right';
    kwRight: Result := 'left';
  else
    Result := '';
  end;
end;

{ The legacy first argument of a linear gradient as the standard one ('' when
  the piece is a color stop, not a direction). }
function LinearDirection(Piece: TCssTokenCursor; out Direction: string): Boolean;
var
  Angle: TCssValue;
  Keyword: TCssKeyword;
  Sides: string;
  Count: Integer;
  Degrees: Double;
begin
  Direction := '';
  Angle := ParseAngle(Piece, True);
  if Angle <> nil then
  begin
    Result := Piece.AtEndIgnoringWhitespace and (Angle.Kind <> vkCalc);
    if Result then
    begin
      Degrees := Angle.Number;
      case Angle.UnitValue of
        cuRad: Degrees := RadToDeg(Degrees);
        cuGrad: Degrees := Degrees * 0.9;
        cuTurn: Degrees := Degrees * 360;
      end;
      Direction := SerializeNumber(90 - Degrees) + 'deg';
    end;
    Angle.Release;
    Exit;
  end;
  Sides := '';
  Count := 0;
  repeat
    Keyword := PeekKeyword(Piece);
    if not KeywordIn(Keyword, [kwTop, kwBottom, kwLeft, kwRight, kwCenter]) then
      Break;
    Piece.NextNonWhitespace;
    Inc(Count);
    if OppositeSide(Keyword) <> '' then
      Sides := Trim(Sides + ' ' + OppositeSide(Keyword));
  until Count = 2;
  Result := (Count > 0) and Piece.AtEndIgnoringWhitespace;
  if Result and (Sides <> '') then
    Direction := 'to ' + Sides;
end;

function TranslatePrefixed(const LowerName: string; Contents: TCssTokenCursor; out StandardContents: string): Boolean;
var
  Pieces: TCssTokenCursorArray;
  First, Index: Integer;
  Direction, Shape, Position, Word: string;
  Saved: TCssTokenCursor;
  Value: TCssValue;
  Keyword: TCssKeyword;
  Radial: Boolean;
begin
  Result := False;
  StandardContents := '';
  Pieces := SplitAtCommas(Contents);
  if Length(Pieces) < 2 then
    Exit;
  Radial := Pos('radial', LowerName) > 0;
  First := 0;
  Direction := '';
  if not Radial then
  begin
    if LinearDirection(Pieces[0], Direction) then
      First := 1;
  end
  else
  begin
    Position := '';
    Shape := '';
    Saved := Pieces[0];
    Value := ParsePosition(Saved);
    if (Value <> nil) and Saved.AtEndIgnoringWhitespace then
    begin
      Position := 'at ' + Value.Serialize;
      First := 1;
    end;
    ReleaseValue(Value);
    if First < High(Pieces) then
    begin
      Saved := Pieces[First];
      Word := '';
      while not Saved.AtEndIgnoringWhitespace do
      begin
        Keyword := PeekKeyword(Saved);
        if KeywordIn(Keyword, [kwCircle, kwEllipse, kwClosestSide, kwClosestCorner, kwFarthestSide,
          kwFarthestCorner]) then
          Word := Word + ' ' + KeywordName(Keyword)
        else if Keyword = kwContain then
          Word := Word + ' closest-side'
        else if Keyword = kwCover then
          Word := Word + ' farthest-corner'
        else
        begin
          Value := ParseLengthPercentage(Saved, True);
          if Value = nil then
          begin
            Word := '';
            Break;
          end;
          Word := Word + ' ' + Value.Serialize;
          Value.Release;
          Continue;
        end;
        Saved.NextNonWhitespace;
      end;
      if Word <> '' then
      begin
        Shape := Trim(Word);
        Inc(First);
      end;
    end;
    Direction := Trim(Shape + ' ' + Position);
  end;
  if Direction <> '' then
    StandardContents := Direction;
  for Index := First to High(Pieces) do
  begin
    if StandardContents <> '' then
      StandardContents := StandardContents + ', ';
    StandardContents := StandardContents + PieceText(Pieces[Index]);
  end;
  Result := True;
end;

{ A -webkit-gradient() point: x and y as fractions of the box (keywords or
  percentages; numbers, in pixels, count as their share of 100 pixels). }
function ParsePoint(Piece: TCssTokenCursor; out X, Y: Double; out Text: string): Boolean;
var
  Index: Integer;
  Part: Double;
  Keyword: TCssKeyword;
  Token: PCssToken;
  Parts: array[0..1] of Double;
  Texts: array[0..1] of string;
begin
  Result := False;
  for Index := 0 to 1 do
  begin
    Piece.SkipWhitespace;
    if Piece.AtEnd then
      Exit;
    Token := Piece.Peek;
    Keyword := PeekKeyword(Piece);
    case Token^.Kind of
      tkIdent:
        begin
          case Keyword of
            kwLeft, kwTop: Part := 0;
            kwCenter: Part := 0.5;
            kwRight, kwBottom: Part := 1;
          else
            Exit;
          end;
          Texts[Index] := SerializeNumber(Part * 100) + '%';
        end;
      tkPercentage:
        begin
          Part := Token^.Number / 100;
          Texts[Index] := SerializeNumber(Token^.Number) + '%';
        end;
      tkNumber:
        begin
          Part := Token^.Number / 100;
          Texts[Index] := SerializeNumber(Token^.Number) + 'px';
        end;
    else
      Exit;
    end;
    Parts[Index] := Part;
    Piece.Next;
  end;
  X := Parts[0];
  Y := Parts[1];
  Text := Texts[0] + ' ' + Texts[1];
  Result := Piece.AtEndIgnoringWhitespace;
end;

{ from(c), to(c), color-stop(p, c) as a standard color stop. }
function StopText(Piece: TCssTokenCursor; out Text: string): Boolean;
var
  Token: PCssToken;
  Lower: string;
  Parts: TCssTokenCursorArray;
  Offset: string;
  Inner: TCssTokenCursor;
begin
  Result := False;
  Text := '';
  Piece.SkipWhitespace;
  if Piece.AtEnd then
    Exit;
  Token := Piece.Next;
  if Token^.Kind <> tkFunction then
    Exit;
  Lower := AsciiLowercase(Token^.Text);
  Inner := Piece.Contents(Token);
  if not Piece.AtEndIgnoringWhitespace then
    Exit;
  if Lower = 'from' then
    Text := PieceText(Inner) + ' 0%'
  else if Lower = 'to' then
    Text := PieceText(Inner) + ' 100%'
  else if Lower = 'color-stop' then
  begin
    Parts := SplitAtCommas(Inner);
    if Length(Parts) <> 2 then
      Exit;
    Parts[0].SkipWhitespace;
    Token := Parts[0].Peek;
    if Token^.Kind = tkNumber then
      Offset := SerializeNumber(Token^.Number * 100) + '%'
    else if Token^.Kind = tkPercentage then
      Offset := SerializeNumber(Token^.Number) + '%'
    else
      Exit;
    Text := PieceText(Parts[1]) + ' ' + Offset;
  end
  else
    Exit;
  Result := True;
end;

function TranslateWebkitGradient(Contents: TCssTokenCursor; out StandardName, StandardContents: string): Boolean;
var
  Pieces: TCssTokenCursorArray;
  Kind: TCssKeyword;
  X1, Y1, X2, Y2, Angle: Double;
  Text1, Text2, Stop, Radius: string;
  First, Index: Integer;
begin
  Result := False;
  Pieces := SplitAtCommas(Contents);
  if Length(Pieces) < 3 then
    Exit;
  Kind := PeekKeyword(Pieces[0]);
  if Kind = kwLinear then
  begin
    if not ParsePoint(Pieces[1], X1, Y1, Text1) or not ParsePoint(Pieces[2], X2, Y2, Text2) then
      Exit;
    StandardName := 'linear-gradient';
    if (X1 = X2) and (Y1 = Y2) then
      StandardContents := '180deg'
    else
    begin
      { The angle of the line from the first point to the second (taken in a
        square box), clockwise from up. }
      Angle := RadToDeg(ArcTan2(X2 - X1, -(Y2 - Y1)));
      if Angle < 0 then
        Angle := Angle + 360;
      StandardContents := SerializeNumber(Angle) + 'deg';
    end;
    First := 3;
  end
  else if Kind = kwRadial then
  begin
    if Length(Pieces) < 5 then
      Exit;
    if not ParsePoint(Pieces[3], X2, Y2, Text2) then
      Exit;
    Pieces[4].SkipWhitespace;
    if Pieces[4].PeekKind <> tkNumber then
      Exit;
    Radius := SerializeNumber(Pieces[4].Peek^.Number) + 'px';
    StandardName := 'radial-gradient';
    StandardContents := 'circle ' + Radius + ' at ' + Text2;
    First := 5;
  end
  else
    Exit;
  for Index := First to High(Pieces) do
  begin
    if not StopText(Pieces[Index], Stop) then
      Exit;
    StandardContents := StandardContents + ', ' + Stop;
  end;
  Result := True;
end;

function TranslateLegacyGradient(const LowerName: string; Contents: TCssTokenCursor; out StandardName,
  StandardContents: string): Boolean;
begin
  StandardName := '';
  StandardContents := '';
  if LowerName = '-webkit-gradient' then
    Exit(TranslateWebkitGradient(Contents, StandardName, StandardContents));
  StandardName := Copy(LowerName, Length('-webkit-') + 1, MaxInt);
  Result := TranslatePrefixed(LowerName, Contents, StandardContents);
end;

end.
