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
  The streaming JSON writer: BeginObject, Key, Value, BeginArray and the
  ends, in order, with nothing kept but the stack of open containers.
  It refuses what would not be JSON (a value where a key belongs, a key
  in an array, an end that does not match, a second top-level value)
  and writes compact or indented text, into a string or a stream.

  Value(TJsonValue) writes a whole tree from the document model, without
  recursion; it is also how values become text (Json.Serialization).
}
unit Json.Writer;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Json.Errors,
  Json.Options,
  Json.Numbers,
  Json.TextBuffers,
  Json.Values;

type
  TJsonWriter = class
  private
    FOptions: TJsonWriterOptions;
    FOutput: TStream;
    FBuffer: TJsonTextBuffer;
    { Per open container: whether it is an object, members so far. }
    FIsObject: array of Boolean;
    FMemberCount: array of Integer;
    FDepth: Integer;
    FAfterKey: Boolean;
    FTopLevelValues: Int64;
    function Pretty: Boolean; inline;
    procedure NewLineAndIndent(Level: Integer);
    procedure BeforeValue;
    procedure AfterValue;
    procedure Push(IsObject: Boolean);
    procedure Pop(IsObject: Boolean);
    procedure FlushIfLarge;
    procedure WriteNumberText(const Text: string);
    procedure WriteValueTree(Root: TJsonValue);
  public
    { Into a string (Text). }
    constructor Create; overload;
    constructor Create(const Options: TJsonWriterOptions); overload;
    { Into Output (not owned); Flush, or freeing the writer, writes out
      what is still buffered. }
    constructor Create(Output: TStream; const Options: TJsonWriterOptions); overload;
    destructor Destroy; override;
    procedure BeginObject;
    procedure BeginArray;
    procedure EndObject;
    procedure EndArray;
    { Ends whichever container is open. }
    procedure EndContainer;
    procedure Key(const Name: string);
    procedure Value(const Text: string); overload;
    procedure Value(Number: Int64); overload;
    procedure Value(Number: Double); overload;
    procedure Value(Flag: Boolean); overload;
    { A whole tree; nil writes null. }
    procedure Value(Tree: TJsonValue); overload;
    procedure UnsignedValue(Number: QWord);
    procedure NumberValue(const Number: TJsonNumberData);
    { A number given as JSON number text, written as it is (checked). }
    procedure NumberTextValue(const Text: string);
    procedure NullValue;
    procedure Flush;
    { What was written, when writing into a string. }
    function Text: string;
    { Containers open. }
    property Depth: Integer read FDepth;
    { Whether a whole top-level value has been written and nothing is
      left open. }
    function Complete: Boolean;
    property Options: TJsonWriterOptions read FOptions;
  end;

implementation

uses
  Json.Escaping;

constructor TJsonWriter.Create;
begin
  Create(DefaultJsonWriterOptions);
end;

constructor TJsonWriter.Create(const Options: TJsonWriterOptions);
begin
  inherited Create;
  FOptions := Options;
  if FOptions.LineDelimited then
    FOptions.Pretty := False;
  FBuffer.Clear;
end;

constructor TJsonWriter.Create(Output: TStream; const Options: TJsonWriterOptions);
begin
  Create(Options);
  FOutput := Output;
end;

destructor TJsonWriter.Destroy;
begin
  if FOutput <> nil then
    Flush;
  inherited Destroy;
end;

function TJsonWriter.Pretty: Boolean;
begin
  Result := FOptions.Pretty;
end;

procedure TJsonWriter.NewLineAndIndent(Level: Integer);
var
  Index: Integer;
begin
  FBuffer.AppendChar(#10);
  for Index := 1 to Level do
    FBuffer.Append(FOptions.Indent);
end;

procedure TJsonWriter.FlushIfLarge;
begin
  if (FOutput <> nil) and (FBuffer.Count >= 65536) then
    Flush;
end;

procedure TJsonWriter.Flush;
var
  Pending: string;
begin
  if (FOutput = nil) or (FBuffer.Count = 0) then
    Exit;
  Pending := FBuffer.Text;
  FBuffer.Clear;
  FOutput.WriteBuffer(Pending[1], Length(Pending));
end;

function TJsonWriter.Text: string;
begin
  Result := FBuffer.Text;
end;

function TJsonWriter.Complete: Boolean;
begin
  Result := (FDepth = 0) and (FTopLevelValues > 0);
end;

{ Where a value may go: at the top (once, unless line-delimited), in an
  array, or in an object right after its key. }
procedure TJsonWriter.BeforeValue;
begin
  if FDepth = 0 then
  begin
    if (FTopLevelValues > 0) and not FOptions.LineDelimited then
      raise EJsonWriteError.Create('a second top-level value (JSON text holds one)');
    Exit;
  end;
  if FIsObject[FDepth - 1] then
  begin
    if not FAfterKey then
      raise EJsonWriteError.Create('a value where a key is expected');
    FAfterKey := False;
    Exit;
  end;
  if FMemberCount[FDepth - 1] > 0 then
    FBuffer.AppendChar(',');
  if Pretty then
    NewLineAndIndent(FDepth);
end;

procedure TJsonWriter.AfterValue;
begin
  if FDepth = 0 then
  begin
    Inc(FTopLevelValues);
    if FOptions.LineDelimited then
      FBuffer.AppendChar(#10);
  end
  else
    Inc(FMemberCount[FDepth - 1]);
  FlushIfLarge;
end;

procedure TJsonWriter.Push(IsObject: Boolean);
begin
  if FDepth >= Length(FIsObject) then
  begin
    SetLength(FIsObject, FDepth * 2 + 16);
    SetLength(FMemberCount, FDepth * 2 + 16);
  end;
  FIsObject[FDepth] := IsObject;
  FMemberCount[FDepth] := 0;
  Inc(FDepth);
  if IsObject then
    FBuffer.AppendChar('{')
  else
    FBuffer.AppendChar('[');
end;

procedure TJsonWriter.Pop(IsObject: Boolean);
var
  Members: Integer;
begin
  if FDepth = 0 then
    raise EJsonWriteError.Create('an end with no container open');
  if FIsObject[FDepth - 1] <> IsObject then
  begin
    if IsObject then
      raise EJsonWriteError.Create('EndObject in an array')
    else
      raise EJsonWriteError.Create('EndArray in an object');
  end;
  if FAfterKey then
    raise EJsonWriteError.Create('an object ended after a key without its value');
  Members := FMemberCount[FDepth - 1];
  Dec(FDepth);
  if Pretty and (Members > 0) then
    NewLineAndIndent(FDepth);
  if IsObject then
    FBuffer.AppendChar('}')
  else
    FBuffer.AppendChar(']');
  AfterValue;
end;

procedure TJsonWriter.BeginObject;
begin
  BeforeValue;
  Push(True);
end;

procedure TJsonWriter.BeginArray;
begin
  BeforeValue;
  Push(False);
end;

procedure TJsonWriter.EndObject;
begin
  Pop(True);
end;

procedure TJsonWriter.EndArray;
begin
  Pop(False);
end;

procedure TJsonWriter.EndContainer;
begin
  if FDepth = 0 then
    raise EJsonWriteError.Create('an end with no container open');
  Pop(FIsObject[FDepth - 1]);
end;

procedure TJsonWriter.Key(const Name: string);
begin
  if (FDepth = 0) or not FIsObject[FDepth - 1] then
    raise EJsonWriteError.Create('a key outside an object');
  if FAfterKey then
    raise EJsonWriteError.Create('a key where the previous key''s value is expected');
  if FMemberCount[FDepth - 1] > 0 then
    FBuffer.AppendChar(',');
  if Pretty then
    NewLineAndIndent(FDepth);
  AppendJsonString(FBuffer, Name, FOptions);
  FBuffer.AppendChar(':');
  if Pretty then
    FBuffer.AppendChar(' ');
  FAfterKey := True;
end;

procedure TJsonWriter.Value(const Text: string);
begin
  BeforeValue;
  AppendJsonString(FBuffer, Text, FOptions);
  AfterValue;
end;

procedure TJsonWriter.Value(Number: Int64);
begin
  BeforeValue;
  FBuffer.Append(IntToStr(Number));
  AfterValue;
end;

procedure TJsonWriter.UnsignedValue(Number: QWord);
begin
  BeforeValue;
  FBuffer.Append(IntToStr(Number));
  AfterValue;
end;

procedure TJsonWriter.WriteNumberText(const Text: string);
begin
  BeforeValue;
  FBuffer.Append(Text);
  AfterValue;
end;

procedure TJsonWriter.Value(Number: Double);
begin
  NumberValue(JsonNumberFromDouble(Number));
end;

procedure TJsonWriter.NumberValue(const Number: TJsonNumberData);
begin
  if JsonNumberIsNonFinite(Number) and not FOptions.AllowNonFiniteNumbers then
    raise EJsonWriteError.CreateFmt('%s is not a JSON number', [JsonNumberText(Number)]);
  WriteNumberText(JsonNumberText(Number));
end;

procedure TJsonWriter.NumberTextValue(const Text: string);
begin
  if not IsJsonNumberText(Text, FOptions.AllowNonFiniteNumbers) then
    raise EJsonWriteError.CreateFmt('"%s" is not a JSON number', [Text]);
  WriteNumberText(Text);
end;

procedure TJsonWriter.Value(Flag: Boolean);
begin
  BeforeValue;
  if Flag then
    FBuffer.Append('true')
  else
    FBuffer.Append('false');
  AfterValue;
end;

procedure TJsonWriter.NullValue;
begin
  BeforeValue;
  FBuffer.Append('null');
  AfterValue;
end;

procedure TJsonWriter.Value(Tree: TJsonValue);
begin
  if Tree = nil then
    NullValue
  else
    WriteValueTree(Tree);
end;

type
  TMemberOrder = array of Integer;

{ The members of Target in the byte order of their keys (a stable
  merge sort over their positions). }
function SortedMemberOrder(Target: TJsonObject): TMemberOrder;
var
  Scratch: TMemberOrder;
  Width, Left, Middle, Right, Low, High, Output, Count: Integer;
begin
  Count := Target.Count;
  Result := nil;
  SetLength(Result, Count);
  for Low := 0 to Count - 1 do
    Result[Low] := Low;
  Scratch := nil;
  SetLength(Scratch, Count);
  Width := 1;
  while Width < Count do
  begin
    Left := 0;
    while Left < Count do
    begin
      Middle := Left + Width;
      if Middle > Count then
        Middle := Count;
      Right := Left + 2 * Width;
      if Right > Count then
        Right := Count;
      Low := Left;
      High := Middle;
      Output := Left;
      while (Low < Middle) or (High < Right) do
      begin
        if (High >= Right) or ((Low < Middle) and
          (CompareStr(Target.Keys[Result[Low]], Target.Keys[Result[High]]) <= 0)) then
        begin
          Scratch[Output] := Result[Low];
          Inc(Low);
        end
        else
        begin
          Scratch[Output] := Result[High];
          Inc(High);
        end;
        Inc(Output);
      end;
      Inc(Left, 2 * Width);
    end;
    for Low := 0 to Count - 1 do
      Result[Low] := Scratch[Low];
    Width := Width * 2;
  end;
end;

type
  TOpenContainer = record
    Container: TJsonValue;
    Next: Integer;
    Order: TMemberOrder;
  end;

{ The tree under Root, walked with a stack of open containers and the
  position each has reached. }
procedure TJsonWriter.WriteValueTree(Root: TJsonValue);
var
  Stack: array of TOpenContainer;
  Count, Member: Integer;
  Current: TJsonValue;

  procedure Enter(Container: TJsonValue);
  begin
    if Count >= Length(Stack) then
      SetLength(Stack, Count * 2 + 16);
    Stack[Count].Container := Container;
    Stack[Count].Next := 0;
    Stack[Count].Order := nil;
    if Container.Kind = jvkObject then
    begin
      if FOptions.SortKeys then
        Stack[Count].Order := SortedMemberOrder(TJsonObject(Container));
      BeginObject;
    end
    else
      BeginArray;
    Inc(Count);
  end;

  procedure WriteOne(Item: TJsonValue);
  begin
    case Item.Kind of
      jvkNull: NullValue;
      jvkBoolean: Value(TJsonBoolean(Item).Value);
      jvkNumber: NumberValue(TJsonNumber(Item).Data);
      jvkString: Value(TJsonString(Item).Value);
    else
      Enter(Item);
    end;
  end;

begin
  Stack := nil;
  Count := 0;
  WriteOne(Root);
  while Count > 0 do
  begin
    Current := Stack[Count - 1].Container;
    if Current.Kind = jvkArray then
    begin
      if Stack[Count - 1].Next >= TJsonArray(Current).Count then
      begin
        Dec(Count);
        EndArray;
        Continue;
      end;
      Member := Stack[Count - 1].Next;
      Inc(Stack[Count - 1].Next);
      WriteOne(TJsonArray(Current)[Member]);
    end
    else
    begin
      if Stack[Count - 1].Next >= TJsonObject(Current).Count then
      begin
        Stack[Count - 1].Order := nil;
        Dec(Count);
        EndObject;
        Continue;
      end;
      Member := Stack[Count - 1].Next;
      Inc(Stack[Count - 1].Next);
      if Stack[Count - 1].Order <> nil then
        Member := Stack[Count - 1].Order[Member];
      Key(TJsonObject(Current).Keys[Member]);
      WriteOne(TJsonObject(Current).ValueAt[Member]);
    end;
  end;
end;

end.
