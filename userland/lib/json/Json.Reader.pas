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
  The pull reader: the caller asks for the next token and decides what
  to do with it, so a large document can be read without building its
  tree. Skip passes over a whole value (an object, an array or a key's
  value), ReadValue builds just one value into a tree. Text comes from
  a string or is read from a stream a piece at a time.
}
unit Json.Reader;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Json.Errors,
  Json.Options,
  Json.Numbers,
  Json.Scanner,
  Json.Values;

type
  TJsonReader = class
  private
    FScanner: TJsonScanner;
    FInput: TStream;
    FOwnsInput: Boolean;
    FReadSize: SizeInt;
    function Refill: Boolean;
    function GetToken: TJsonTokenKind;
    function GetStringValue: string;
    function GetNumber: TJsonNumberData;
    function GetDepth: Integer;
    function GetPosition: TJsonTextPosition;
  public
    constructor Create(const Text: string); overload;
    constructor Create(const Text: string; const Options: TJsonReaderOptions); overload;
    { Reads Input as tokens are asked for; OwnsInput frees it with the
      reader. }
    constructor Create(Input: TStream; const Options: TJsonReaderOptions; OwnsInput: Boolean = False); overload;
    destructor Destroy; override;
    { The next token (jtEndOfInput at the end, then again); raises
      EJsonParseError where the text is not JSON. }
    function Next: TJsonTokenKind;
    { Passes over the value the current token starts: from the start of an array or object to
      its end, from a key past its value; a scalar is already whole.
      The current token is then the value's last. }
    procedure Skip;
    { The value the current token starts, built into a tree the caller
      owns; from a key, the key's value. }
    function ReadValue: TJsonValue;
    property Token: TJsonTokenKind read GetToken;
    { A key's or a string's text. }
    property StringValue: string read GetStringValue;
    property Number: TJsonNumberData read GetNumber;
    { Containers open after the current token. }
    property Depth: Integer read GetDepth;
    { Where the current token starts. }
    property Position: TJsonTextPosition read GetPosition;
    function BooleanValue: Boolean;
    function IsValueToken: Boolean;
  end;

implementation

uses
  Json.TreeBuilder;

const
  MinimumReadSize = 65536;

constructor TJsonReader.Create(const Text: string);
begin
  Create(Text, DefaultJsonReaderOptions);
end;

constructor TJsonReader.Create(const Text: string; const Options: TJsonReaderOptions);
begin
  inherited Create;
  FScanner := TJsonScanner.Create(Options);
  FScanner.SetText(Text);
end;

constructor TJsonReader.Create(Input: TStream; const Options: TJsonReaderOptions; OwnsInput: Boolean);
begin
  inherited Create;
  FScanner := TJsonScanner.Create(Options);
  FInput := Input;
  FOwnsInput := OwnsInput;
  FReadSize := MinimumReadSize;
end;

destructor TJsonReader.Destroy;
begin
  if FOwnsInput then
    FInput.Free;
  FScanner.Free;
  inherited Destroy;
end;

{ More of the stream; False at its end. A token cut off waits for at
  least as much again as it had, so long tokens cost linear time. }
function TJsonReader.Refill: Boolean;
var
  Piece: string;
  Count: LongInt;
  Wanted: SizeInt;
begin
  FScanner.DropScanned;
  Wanted := FScanner.UnscannedBytes;
  if Wanted < FReadSize then
    Wanted := FReadSize;
  SetLength(Piece, Wanted);
  Count := FInput.Read(Piece[1], Wanted);
  if Count <= 0 then
  begin
    FScanner.MarkFinal;
    Exit(False);
  end;
  FScanner.Append(@Piece[1], Count);
  Result := True;
end;

function TJsonReader.Next: TJsonTokenKind;
begin
  repeat
    Result := FScanner.Next;
    if Result <> jtNeedInput then
      Exit;
    if FInput = nil then
      FScanner.MarkFinal
    else
      Refill;
  until False;
end;

procedure TJsonReader.Skip;
var
  Target: Integer;
begin
  if Token = jtKey then
    Next;
  if Token in [jtBeginObject, jtBeginArray] then
  begin
    Target := Depth - 1;
    repeat
      Next;
    until (Depth = Target) and (Token in [jtEndObject, jtEndArray]);
  end;
end;

function TJsonReader.ReadValue: TJsonValue;
var
  Builder: TJsonTreeBuilder;
begin
  if Token = jtKey then
    Next;
  if not IsValueToken then
    raise EJsonError.CreateFmt('ReadValue at a token that starts no value (%s)', [JsonTokenKindName(Token)]);
  Builder := TJsonTreeBuilder.Create(FScanner.Options.DuplicateKeys);
  try
    { The builder counts its own depth from this value, so it completes
      when the value does, wherever the value sits. }
    while not Builder.Take(FScanner) do
      if Next = jtEndOfInput then
        raise EJsonError.Create('the text ended inside a value');
    Result := Builder.TakeValue;
  finally
    Builder.Free;
  end;
end;

function TJsonReader.GetToken: TJsonTokenKind;
begin
  Result := FScanner.Token;
end;

function TJsonReader.GetStringValue: string;
begin
  Result := FScanner.StringValue;
end;

function TJsonReader.GetNumber: TJsonNumberData;
begin
  Result := FScanner.Number;
end;

function TJsonReader.GetDepth: Integer;
begin
  Result := FScanner.Depth;
end;

function TJsonReader.GetPosition: TJsonTextPosition;
begin
  Result := FScanner.TokenPosition;
end;

function TJsonReader.BooleanValue: Boolean;
begin
  Result := Token = jtTrue;
end;

function TJsonReader.IsValueToken: Boolean;
begin
  Result := Token in [jtBeginObject, jtBeginArray, jtString, jtNumber, jtTrue, jtFalse, jtNull];
end;

end.
