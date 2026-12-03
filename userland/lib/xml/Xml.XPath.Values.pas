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
  XPath 1.0's values: node-sets (kept in document order, without
  duplicates), booleans, numbers (IEEE doubles: NaN and the infinities
  included) and strings, and the conversions between them that the
  string(), number() and boolean() functions define: the string-value
  of each kind of node, numbers written without exponents ("NaN",
  "Infinity", integers without a point, the shortest decimal that reads
  back the same otherwise) and strings read as numbers only when they
  are XPath Number literals with optional white space and minus sign.
}
unit Xml.XPath.Values;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Math,
  Xml.Characters,
  Xml.Dom;

type
  TXPathValueKind = (xvNodeSet, xvBoolean, xvNumber, xvString);

  TXPathValue = record
    Kind: TXPathValueKind;
    Nodes: TXmlNodeArray;
    BooleanValue: Boolean;
    NumberValue: Double;
    StringValue: string;
  end;

function NodeSetValue(const Nodes: TXmlNodeArray): TXPathValue;
function BooleanXPathValue(Value: Boolean): TXPathValue;
function NumberXPathValue(Value: Double): TXPathValue;
function StringXPathValue(const Value: string): TXPathValue;

{ The string-value of Node (XPath 1.0 section 5). }
function NodeStringValue(Node: TXmlNode): string;
function XPathToString(const Value: TXPathValue): string;
function XPathToNumber(const Value: TXPathValue): Double;
function XPathToBoolean(const Value: TXPathValue): Boolean;
function XPathNumberToString(Value: Double): string;
function XPathStringToNumber(const Text: string): Double;
function XPathNaN: Double;
function XPathInfinity: Double;
{ Sorts Nodes into document order and drops duplicates. }
procedure SortDocumentOrder(var Nodes: TXmlNodeArray);
function UnionNodes(const A, B: TXmlNodeArray): TXmlNodeArray;

implementation

var
  PointFormat: TFormatSettings;

function XPathNaN: Double;
begin
  Result := NaN;
end;

function XPathInfinity: Double;
begin
  Result := Infinity;
end;

function NodeSetValue(const Nodes: TXmlNodeArray): TXPathValue;
begin
  Result.Kind := xvNodeSet;
  Result.Nodes := Nodes;
  Result.BooleanValue := False;
  Result.NumberValue := 0;
  Result.StringValue := '';
end;

function BooleanXPathValue(Value: Boolean): TXPathValue;
begin
  Result.Kind := xvBoolean;
  Result.Nodes := nil;
  Result.BooleanValue := Value;
  Result.NumberValue := 0;
  Result.StringValue := '';
end;

function NumberXPathValue(Value: Double): TXPathValue;
begin
  Result.Kind := xvNumber;
  Result.Nodes := nil;
  Result.BooleanValue := False;
  Result.NumberValue := Value;
  Result.StringValue := '';
end;

function StringXPathValue(const Value: string): TXPathValue;
begin
  Result.Kind := xvString;
  Result.Nodes := nil;
  Result.BooleanValue := False;
  Result.NumberValue := 0;
  Result.StringValue := Value;
end;

function NodeStringValue(Node: TXmlNode): string;
begin
  case Node.NodeType of
    xntDocument:
      if TXmlDocument(Node).DocumentElement <> nil then
        Result := TXmlDocument(Node).DocumentElement.TextContent
      else
        Result := '';
    xntElement, xntDocumentFragment:
      Result := Node.TextContent;
  else
    Result := Node.NodeValue;
  end;
end;

function XPathToString(const Value: TXPathValue): string;
begin
  case Value.Kind of
    xvNodeSet:
      if Value.Nodes = nil then
        Result := ''
      else
        Result := NodeStringValue(Value.Nodes[0]);
    xvBoolean:
      if Value.BooleanValue then
        Result := 'true'
      else
        Result := 'false';
    xvNumber:
      Result := XPathNumberToString(Value.NumberValue);
  else
    Result := Value.StringValue;
  end;
end;

function XPathToNumber(const Value: TXPathValue): Double;
begin
  case Value.Kind of
    xvBoolean:
      if Value.BooleanValue then
        Result := 1
      else
        Result := 0;
    xvNumber:
      Result := Value.NumberValue;
  else
    Result := XPathStringToNumber(XPathToString(Value));
  end;
end;

function XPathToBoolean(const Value: TXPathValue): Boolean;
begin
  case Value.Kind of
    xvNodeSet: Result := Value.Nodes <> nil;
    xvBoolean: Result := Value.BooleanValue;
    xvNumber: Result := not IsNan(Value.NumberValue) and (Value.NumberValue <> 0);
  else
    Result := Value.StringValue <> '';
  end;
end;

{ FloatToStrF's scientific form (d.dddE+xx) as a plain decimal. }
function PlainDecimal(const Scientific: string): string;
var
  Mantissa, Digits: string;
  ExponentAt, Exponent, PointAt, Index: Integer;
  Negative: Boolean;
begin
  Negative := (Scientific <> '') and (Scientific[1] = '-');
  ExponentAt := Pos('E', Scientific);
  Mantissa := Copy(Scientific, 1, ExponentAt - 1);
  Exponent := StrToInt(Copy(Scientific, ExponentAt + 1, MaxInt));
  if Negative then
    Delete(Mantissa, 1, 1);
  Digits := '';
  for Index := 1 to Length(Mantissa) do
    if Mantissa[Index] in ['0'..'9'] then
      Digits := Digits + Mantissa[Index];
  { Digits stand for d.ddd x 10^Exponent. }
  PointAt := 1 + Exponent;
  while (Length(Digits) > 1) and (Digits[Length(Digits)] = '0') and (Length(Digits) > PointAt) do
    Delete(Digits, Length(Digits), 1);
  if PointAt <= 0 then
    Result := '0.' + StringOfChar('0', -PointAt) + Digits
  else if PointAt >= Length(Digits) then
    Result := Digits + StringOfChar('0', PointAt - Length(Digits))
  else
    Result := Copy(Digits, 1, PointAt) + '.' + Copy(Digits, PointAt + 1, MaxInt);
  if Negative then
    Result := '-' + Result;
end;

function XPathNumberToString(Value: Double): string;
var
  Precision: Integer;
  Text: string;
  ReadBack: Double;
begin
  if IsNan(Value) then
    Exit('NaN');
  if IsInfinite(Value) then
  begin
    if Value > 0 then
      Exit('Infinity');
    Exit('-Infinity');
  end;
  if Value = 0 then
    Exit('0');
  if (Abs(Value) < 1E15) and (Frac(Value) = 0) then
    Exit(IntToStr(Trunc(Value)));
  { The shortest digits that read back as the same double. }
  Text := '';
  for Precision := 1 to 17 do
  begin
    Text := FloatToStrF(Value, ffGeneral, Precision, 0, PointFormat);
    { Rounded to a double before comparing (StrToFloat may give an
      extended). }
    ReadBack := StrToFloat(Text, PointFormat);
    if ReadBack = Value then
      Break;
  end;
  if Pos('E', Text) > 0 then
    Result := PlainDecimal(Text)
  else
    Result := Text;
end;

function XPathStringToNumber(const Text: string): Double;
var
  Trimmed: string;
  Index, Start: Integer;
  SeenDigit, SeenPoint: Boolean;
begin
  Trimmed := TrimXmlWhitespace(Text);
  if Trimmed = '' then
    Exit(NaN);
  Start := 1;
  if Trimmed[1] = '-' then
    Start := 2;
  SeenDigit := False;
  SeenPoint := False;
  for Index := Start to Length(Trimmed) do
    case Trimmed[Index] of
      '0'..'9': SeenDigit := True;
      '.':
        begin
          if SeenPoint then
            Exit(NaN);
          SeenPoint := True;
        end;
    else
      Exit(NaN);
    end;
  if not SeenDigit then
    Exit(NaN);
  if not TryStrToFloat(Trimmed, Result, PointFormat) then
    Result := NaN;
end;

procedure SortDocumentOrder(var Nodes: TXmlNodeArray);
var
  Keys: array of Int64;
  Count, Index, Kept: Integer;

  procedure Sort(Low, High: Integer);
  var
    Left, Right: Integer;
    Pivot: Int64;
    PivotNode: PtrUInt;
    SwapKey: Int64;
    SwapNode: TXmlNode;

    function Less(Index: Integer): Boolean;
    begin
      Result := (Keys[Index] < Pivot) or ((Keys[Index] = Pivot) and (PtrUInt(Nodes[Index]) < PivotNode));
    end;

    function Greater(Index: Integer): Boolean;
    begin
      Result := (Keys[Index] > Pivot) or ((Keys[Index] = Pivot) and (PtrUInt(Nodes[Index]) > PivotNode));
    end;

  begin
    while Low < High do
    begin
      Pivot := Keys[(Low + High) div 2];
      PivotNode := PtrUInt(Nodes[(Low + High) div 2]);
      Left := Low;
      Right := High;
      while Left <= Right do
      begin
        while Less(Left) do
          Inc(Left);
        while Greater(Right) do
          Dec(Right);
        if Left <= Right then
        begin
          SwapKey := Keys[Left]; Keys[Left] := Keys[Right]; Keys[Right] := SwapKey;
          SwapNode := Nodes[Left]; Nodes[Left] := Nodes[Right]; Nodes[Right] := SwapNode;
          Inc(Left);
          Dec(Right);
        end;
      end;
      { The smaller side recursively, the larger one by looping. }
      if Right - Low < High - Left then
      begin
        Sort(Low, Right);
        Low := Left;
      end
      else
      begin
        Sort(Left, High);
        High := Right;
      end;
    end;
  end;

begin
  Count := Length(Nodes);
  if Count < 2 then
    Exit;
  Keys := nil;
  SetLength(Keys, Count);
  for Index := 0 to Count - 1 do
    Keys[Index] := Nodes[Index].DocumentOrder;
  Sort(0, Count - 1);
  Kept := 1;
  for Index := 1 to Count - 1 do
    if Nodes[Index] <> Nodes[Kept - 1] then
    begin
      Nodes[Kept] := Nodes[Index];
      Inc(Kept);
    end;
  SetLength(Nodes, Kept);
end;

function UnionNodes(const A, B: TXmlNodeArray): TXmlNodeArray;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(A) + Length(B));
  for Index := 0 to High(A) do
    Result[Index] := A[Index];
  for Index := 0 to High(B) do
    Result[Length(A) + Index] := B[Index];
  SortDocumentOrder(Result);
end;

initialization
  PointFormat := DefaultFormatSettings;
  PointFormat.DecimalSeparator := '.';
  PointFormat.ThousandSeparator := #0;
end.
