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
  The text the parser reads, as a stack of frames: the document at the
  bottom, above it the internal subset of the document type
  declaration, the external subset and the replacement text of each
  entity being expanded. Every frame is UTF-8 text with a position;
  the document's frame grows as push parsing feeds it (Complete says
  that nothing more will come) and drops what was read once that is
  much (Compact), so a long stream needs memory for its unread part
  only.

  Each frame counts lines as the position moves forward and works out
  columns (in characters) from the start of the line, remembering the
  last answer so that a document on one long line costs linear time.
  Errors are placed where the reader of a message can find them: in
  the nearest frame that is a real text (the document, the internal
  subset, an external entity), so an error inside an internal entity's
  replacement text is reported at the reference.
}
unit Xml.Input;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Xml.Errors,
  Xml.Encodings;

type
  TXmlFrameKind = (fkDocument, fkInternalSubset, fkExternalSubset, fkGeneralEntity, fkParameterEntity);

  TXmlInputFrame = class
  private
    FLine, FLineStart, FLineColumnOffset: Integer;
    FColumnCachePosition, FColumnCacheValue, FColumnCacheLineStart: Integer;
  public
    Text: string;
    { The next byte to read, from 1. }
    Position: Integer;
    { No more text will be appended. }
    Complete: Boolean;
    Kind: TXmlFrameKind;
    { Text from an external resource (the document, the external
      subset, an external entity). }
    IsExternal: Boolean;
    EntityName: string;
    SystemId, BaseUri: string;
    { The entity this frame expands (Xml.Dtd's TXmlEntity), nil for
      the others. }
    Entity: TObject;
    { The parser's element depth when an entity's frame opened. }
    StartDepth: Integer;
    { Unique for each frame pushed (a freed frame's address may come
      back for the next one, its serial never does). }
    Serial: Int64;
    { A parameter entity's frame opened between declarations (its text
      must hold whole declarations). }
    BetweenDeclarations: Boolean;
    { Bytes from the start of the stream that were dropped (Compact). }
    Dropped: Int64;
    { The decoder feeding a growing frame (owned), nil for the others. }
    Decoder: TXmlByteDecoder;
    constructor Create(AKind: TXmlFrameKind; const AText: string; AComplete: Boolean);
    destructor Destroy; override;
    { Placed at Line and Column of an enclosing text (the internal
      subset inside the document). }
    procedure SetOrigin(Line, Column: Integer);
    procedure Advance(Count: Integer);
    procedure MoveTo(NewPosition: Integer);
    function AtEnd: Boolean; inline;
    function Remaining: Integer; inline;
    function Line: Integer;
    function Column: Integer;
    procedure AppendText(const More: string);
    { Drops the text before the position when it has become large. }
    procedure Compact;
  end;

  TXmlInputStack = class
  private
    FFrames: array of TXmlInputFrame;
    FCount: Integer;
    FNextSerial: Int64;
    function GetFrame(Index: Integer): TXmlInputFrame;
    function GetTop: TXmlInputFrame;
  public
    destructor Destroy; override;
    procedure Push(Frame: TXmlInputFrame);
    { Frees the top frame. }
    procedure Pop;
    procedure Clear;
    { The frame errors are placed in (see above). }
    function PositionFrame: TXmlInputFrame;
    procedure GetPosition(out Line, Column: Integer; out SystemId: string);
    procedure Fail(Kind: TXmlErrorKind; const Reason: string);
    { The top frame, or one below it up to Floor, is external. }
    function InExternalText(Floor: Integer): Boolean;
    { The frame with Serial is still open. }
    function HasFrame(Serial: Int64): Boolean;
    property Count: Integer read FCount;
    property Frames[Index: Integer]: TXmlInputFrame read GetFrame; default;
    property Top: TXmlInputFrame read GetTop;
  end;

implementation

const
  CompactThreshold = 64 * 1024;

constructor TXmlInputFrame.Create(AKind: TXmlFrameKind; const AText: string; AComplete: Boolean);
begin
  inherited Create;
  Kind := AKind;
  Text := AText;
  Complete := AComplete;
  Position := 1;
  FLine := 1;
  FLineStart := 1;
  FColumnCachePosition := 1;
  FColumnCacheValue := 1;
  FColumnCacheLineStart := 1;
end;

destructor TXmlInputFrame.Destroy;
begin
  Decoder.Free;
  inherited Destroy;
end;

procedure TXmlInputFrame.SetOrigin(Line, Column: Integer);
begin
  FLine := Line;
  FLineColumnOffset := Column - 1;
  FColumnCacheValue := Column;
end;

function TXmlInputFrame.AtEnd: Boolean;
begin
  Result := Position > Length(Text);
end;

function TXmlInputFrame.Remaining: Integer;
begin
  Result := Length(Text) - Position + 1;
end;

procedure TXmlInputFrame.MoveTo(NewPosition: Integer);
var
  Index, Limit: Integer;
begin
  Limit := NewPosition - 1;
  if Limit > Length(Text) then
    Limit := Length(Text);
  for Index := Position to Limit do
    if Text[Index] = #10 then
    begin
      Inc(FLine);
      FLineStart := Index + 1;
      FLineColumnOffset := 0;
    end;
  Position := NewPosition;
end;

procedure TXmlInputFrame.Advance(Count: Integer);
begin
  MoveTo(Position + Count);
end;

function TXmlInputFrame.Line: Integer;
begin
  Result := FLine;
end;

function TXmlInputFrame.Column: Integer;
var
  From, Index, Limit: Integer;
  Value: Integer;
begin
  if (FColumnCacheLineStart = FLineStart) and (FColumnCachePosition <= Position) and
    (FColumnCachePosition >= FLineStart) then
  begin
    From := FColumnCachePosition;
    Value := FColumnCacheValue;
  end
  else
  begin
    From := FLineStart;
    Value := 1 + FLineColumnOffset;
  end;
  Limit := Position - 1;
  if Limit > Length(Text) then
    Limit := Length(Text);
  for Index := From to Limit do
    if (Ord(Text[Index]) and $C0) <> $80 then
      Inc(Value);
  FColumnCacheLineStart := FLineStart;
  FColumnCachePosition := Position;
  FColumnCacheValue := Value;
  Result := Value;
end;

procedure TXmlInputFrame.AppendText(const More: string);
begin
  if More <> '' then
    Text := Text + More;
end;

procedure TXmlInputFrame.Compact;
var
  Cut, ColumnAtCut: Integer;
begin
  if (Position <= CompactThreshold) or (Position <= Length(Text) div 2) then
    Exit;
  Cut := Position - 1;
  ColumnAtCut := Column;
  Delete(Text, 1, Cut);
  Inc(Dropped, Cut);
  Position := 1;
  FLineStart := 1;
  FLineColumnOffset := ColumnAtCut - 1;
  FColumnCachePosition := 1;
  FColumnCacheValue := ColumnAtCut;
  FColumnCacheLineStart := 1;
end;

destructor TXmlInputStack.Destroy;
begin
  Clear;
  inherited Destroy;
end;

function TXmlInputStack.GetFrame(Index: Integer): TXmlInputFrame;
begin
  Result := FFrames[Index];
end;

function TXmlInputStack.GetTop: TXmlInputFrame;
begin
  if FCount = 0 then
    Result := nil
  else
    Result := FFrames[FCount - 1];
end;

procedure TXmlInputStack.Push(Frame: TXmlInputFrame);
begin
  if FCount = Length(FFrames) then
    SetLength(FFrames, FCount * 2 + 4);
  FFrames[FCount] := Frame;
  Inc(FCount);
  Inc(FNextSerial);
  Frame.Serial := FNextSerial;
end;

function TXmlInputStack.HasFrame(Serial: Int64): Boolean;
var
  Index: Integer;
begin
  for Index := FCount - 1 downto 0 do
    if FFrames[Index].Serial = Serial then
      Exit(True);
  Result := False;
end;

procedure TXmlInputStack.Pop;
begin
  if FCount = 0 then
    Exit;
  Dec(FCount);
  FFrames[FCount].Free;
  FFrames[FCount] := nil;
end;

procedure TXmlInputStack.Clear;
begin
  while FCount > 0 do
    Pop;
end;

function TXmlInputStack.PositionFrame: TXmlInputFrame;
var
  Index: Integer;
begin
  for Index := FCount - 1 downto 0 do
    if FFrames[Index].IsExternal or (FFrames[Index].Kind in [fkDocument, fkInternalSubset, fkExternalSubset]) then
      Exit(FFrames[Index]);
  Result := Top;
end;

procedure TXmlInputStack.GetPosition(out Line, Column: Integer; out SystemId: string);
var
  Frame: TXmlInputFrame;
begin
  Frame := PositionFrame;
  if Frame = nil then
  begin
    Line := 0;
    Column := 0;
    SystemId := '';
    Exit;
  end;
  Line := Frame.Line;
  Column := Frame.Column;
  if Frame.Kind in [fkDocument, fkInternalSubset] then
    SystemId := ''
  else
    SystemId := Frame.SystemId;
end;

procedure TXmlInputStack.Fail(Kind: TXmlErrorKind; const Reason: string);
var
  Line, Column: Integer;
  SystemId: string;
begin
  GetPosition(Line, Column, SystemId);
  raise EXmlError.CreateAt(Kind, Reason, Line, Column, SystemId);
end;

function TXmlInputStack.InExternalText(Floor: Integer): Boolean;
var
  Index: Integer;
begin
  for Index := FCount - 1 downto Floor do
    if FFrames[Index].IsExternal and (FFrames[Index].Kind <> fkDocument) then
      Exit(True);
  Result := False;
end;

end.
