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
  Content streams (ISO 32000-1, 7.8.2): operands followed by an
  operator, read one operation at a time.

  Inline images (8.9.7) come back as the operator BI with the image
  dictionary as the only operand and the bytes between ID and EI in
  InlineData. The end of the data is the first "EI" that is followed by
  white space or the end and preceded by white space, unless the
  dictionary gives /L (or /Length) and that fits.

  Operands are kept at most MaximumOperands per operation (the oldest
  are dropped); an unknown keyword is still reported, so the
  interpreter can skip it.
}
unit Pdf.ContentParser;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.Objects,
  Pdf.Lexer,
  Pdf.Parser;

const
  MaximumOperands = 64;

type
  TContentParser = class
  private
    FData: TBytes;
    FParser: TPdfParser;
    FOperands: array[0..MaximumOperands - 1] of TPdfObject;
    FOperandCount: LongInt;
    FOperator: string;
    FInlineData: TBytes;
    procedure ClearOperands;
    procedure AddOperand(Value: TPdfObject);
    function ReadInlineImage: Boolean;
    function GetOperand(Index: LongInt): TPdfObject;
  public
    constructor Create(const Data: TBytes);
    destructor Destroy; override;
    { The next operation; False at the end. }
    function Next: Boolean;
    function Number(Index: LongInt; Default: Double = 0): Double;
    function Name(Index: LongInt): string;
    property OperatorName: string read FOperator;
    property OperandCount: LongInt read FOperandCount;
    property Operands[Index: LongInt]: TPdfObject read GetOperand;
    property InlineData: TBytes read FInlineData;
    property Position: Int64 read FParser.Lexer.Position;
  end;

implementation

constructor TContentParser.Create(const Data: TBytes);
begin
  inherited Create;
  FData := Data;
  StartParser(FParser, PByte(FData), Length(FData));
end;

destructor TContentParser.Destroy;
begin
  ClearOperands;
  inherited Destroy;
end;

procedure TContentParser.ClearOperands;
var
  Index: LongInt;
begin
  for Index := 0 to FOperandCount - 1 do
    FreeAndNil(FOperands[Index]);
  FOperandCount := 0;
end;

procedure TContentParser.AddOperand(Value: TPdfObject);
begin
  if FOperandCount = MaximumOperands then
  begin
    FOperands[0].Free;
    Move(FOperands[1], FOperands[0], (MaximumOperands - 1) * SizeOf(TPdfObject));
    Dec(FOperandCount);
  end;
  FOperands[FOperandCount] := Value;
  Inc(FOperandCount);
end;

function TContentParser.GetOperand(Index: LongInt): TPdfObject;
begin
  if (Index >= 0) and (Index < FOperandCount) then
    Result := FOperands[Index]
  else
    Result := nil;
end;

function TContentParser.Number(Index: LongInt; Default: Double): Double;
var
  Value: TPdfObject;
begin
  Value := GetOperand(Index);
  if (Value <> nil) and (Value.Kind = PdfNumber) then
    Result := Value.NumberValue
  else
    Result := Default;
end;

function TContentParser.Name(Index: LongInt): string;
var
  Value: TPdfObject;
begin
  Value := GetOperand(Index);
  if (Value <> nil) and (Value.Kind = PdfName) then
    Result := Value.Text
  else
    Result := '';
end;

function TContentParser.ReadInlineImage: Boolean;
var
  Dictionary, Value, LengthObject: TPdfObject;
  Token: TPdfToken;
  Start, Finish, Scan, Count: Int64;
  Found: Boolean;
begin
  Result := False;
  Dictionary := TPdfObject.Create(PdfDictionary);
  AddOperand(Dictionary);
  { Key value pairs up to ID. }
  while True do
  begin
    if not ParserToken(FParser, Token) then
      Exit;
    if (Token.Kind = TokenKeyword) and (Token.Text = 'ID') then
      Break;
    if Token.Kind <> TokenName then
      Continue;
    Value := ParseObject(FParser, 0);
    if Value = nil then
      Exit;
    if (Value.Kind = PdfReference) then
    begin
      Value.Free;
      Continue;
    end;
    Dictionary.SetValue(Token.Text, Value);
  end;
  { One white-space byte follows ID. }
  Start := FParser.Lexer.Position;
  if (Start < Length(FData)) and IsWhiteSpace(FData[Start]) then
    Inc(Start);
  Finish := -1;
  LengthObject := Dictionary.Find('L');
  if LengthObject = nil then
    LengthObject := Dictionary.Find('Length');
  if (LengthObject <> nil) and (LengthObject.Kind = PdfNumber) and (LengthObject.NumberValue >= 0) then
  begin
    Count := Trunc(LengthObject.NumberValue);
    Scan := Start + Count;
    while (Scan < Length(FData)) and IsWhiteSpace(FData[Scan]) do
      Inc(Scan);
    if (Scan + 1 < Length(FData)) and (FData[Scan] = Ord('E')) and (FData[Scan + 1] = Ord('I')) then
    begin
      Finish := Start + Count;
      FParser.Lexer.Position := Scan + 2;
    end;
  end;
  if Finish < 0 then
  begin
    Scan := Start;
    Found := False;
    while Scan + 1 < Length(FData) do
    begin
      if (FData[Scan] = Ord('E')) and (FData[Scan + 1] = Ord('I')) and ((Scan = Start) or IsWhiteSpace(FData[Scan - 1]))
        and ((Scan + 2 >= Length(FData)) or IsWhiteSpace(FData[Scan + 2]) or IsDelimiter(FData[Scan + 2])) then
      begin
        Found := True;
        Break;
      end;
      Inc(Scan);
    end;
    if not Found then
      Scan := Length(FData);
    Finish := Scan;
    if (Finish > Start) and IsWhiteSpace(FData[Finish - 1]) then
      Dec(Finish);
    FParser.Lexer.Position := Scan + 2;
    if FParser.Lexer.Position > Length(FData) then
      FParser.Lexer.Position := Length(FData);
  end;
  if Finish < Start then
    Finish := Start;
  SetLength(FInlineData, Finish - Start);
  if Finish > Start then
    Move(FData[Start], FInlineData[0], Finish - Start);
  { Any tokens pushed back are stale now. }
  FParser.PendingCount := 0;
  Result := True;
end;

function TContentParser.Next: Boolean;
var
  Token: TPdfToken;
  Value: TPdfObject;
begin
  ClearOperands;
  FInlineData := nil;
  FOperator := '';
  while ParserToken(FParser, Token) do
  begin
    case Token.Kind of
      TokenKeyword:
        begin
          if Token.Text = 'BI' then
          begin
            FOperator := 'BI';
            ClearOperands;
            if not ReadInlineImage then
            begin
              ClearOperands;
              FOperator := '';
              Exit(False);
            end;
            Exit(True);
          end;
          if (Token.Text = 'true') or (Token.Text = 'false') or (Token.Text = 'null') then
          begin
            PushBackToken(FParser, Token);
            Value := ParseObject(FParser, 0);
            if Value <> nil then
              AddOperand(Value);
            Continue;
          end;
          FOperator := Token.Text;
          Exit(True);
        end;
      TokenArrayClose, TokenDictionaryClose, TokenBraceOpen, TokenBraceClose:
        Continue;
    else
      begin
        PushBackToken(FParser, Token);
        Value := ParseObject(FParser, 0);
        if Value = nil then
        begin
          { Never stall on a token the parser gives back. }
          if (FParser.PendingCount > 0) and (FParser.Pending[FParser.PendingCount - 1].Position = Token.Position)
            and (FParser.Pending[FParser.PendingCount - 1].Kind = Token.Kind) then
            ParserToken(FParser, Token);
          Continue;
        end;
        if Value.Kind = PdfReference then
          Value.Free
        else
          AddOperand(Value);
      end;
    end;
  end;
  Result := False;
end;

end.
