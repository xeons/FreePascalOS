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
  Text to values in one call: a string, a stream or a file parsed into a
  tree, strictly unless the options say otherwise. Line-delimited text
  gives an array of its values.
}
unit Json.Parsing;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Json.Errors,
  Json.Options,
  Json.Values;

type
  { Why TryParseJson refused the text. }
  TJsonParseFailure = record
    Reason: string;
    Message: string;
    Position: TJsonTextPosition;
  end;

{ The value Text holds, owned by the caller; EJsonParseError when Text
  is not JSON (or breaks a limit). With LineDelimited, an array of the
  lines' values. }
function ParseJson(const Text: string): TJsonValue; overload;
function ParseJson(const Text: string; const Options: TJsonReaderOptions): TJsonValue; overload;
{ As ParseJson, with False and why instead of an exception. }
function TryParseJson(const Text: string; out Value: TJsonValue): Boolean; overload;
function TryParseJson(const Text: string; const Options: TJsonReaderOptions; out Value: TJsonValue;
  out Failure: TJsonParseFailure): Boolean; overload;
{ Whether Text is JSON under Options, nothing built. }
function IsValidJson(const Text: string): Boolean; overload;
function IsValidJson(const Text: string; const Options: TJsonReaderOptions): Boolean; overload;
{ Newline-delimited JSON: the values of the lines, in an array. }
function ParseJsonLines(const Text: string): TJsonArray; overload;
function ParseJsonLines(const Text: string; const Options: TJsonReaderOptions): TJsonArray; overload;
{ Input read to its end in pieces. }
function ParseJsonStream(Input: TStream; const Options: TJsonReaderOptions): TJsonValue;
function LoadJsonFile(const FileName: string): TJsonValue; overload;
function LoadJsonFile(const FileName: string; const Options: TJsonReaderOptions): TJsonValue; overload;

implementation

uses
  Json.Scanner,
  Json.TreeBuilder,
  Json.PushParser;

function ParseJson(const Text: string): TJsonValue;
begin
  Result := ParseJson(Text, DefaultJsonReaderOptions);
end;

function ParseJson(const Text: string; const Options: TJsonReaderOptions): TJsonValue;
var
  Scanner: TJsonScanner;
  Builder: TJsonTreeBuilder;
  Lines: TJsonArray;
begin
  Result := nil;
  Lines := nil;
  Scanner := TJsonScanner.Create(Options);
  Builder := TJsonTreeBuilder.Create(Options.DuplicateKeys);
  try
    try
      Scanner.SetText(Text);
      if Options.LineDelimited then
        Lines := TJsonArray.Create;
      while Scanner.Next <> jtEndOfInput do
        if Builder.Take(Scanner) then
        begin
          if Lines <> nil then
            Lines.Add(Builder.TakeValue)
          else
            Result := Builder.TakeValue;
        end;
      if Lines <> nil then
        Result := Lines;
    except
      Lines.Free;
      Result.Free;
      raise;
    end;
  finally
    Builder.Free;
    Scanner.Free;
  end;
end;

function TryParseJson(const Text: string; out Value: TJsonValue): Boolean;
var
  Failure: TJsonParseFailure;
begin
  Result := TryParseJson(Text, DefaultJsonReaderOptions, Value, Failure);
end;

function TryParseJson(const Text: string; const Options: TJsonReaderOptions; out Value: TJsonValue;
  out Failure: TJsonParseFailure): Boolean;
begin
  Value := nil;
  Failure.Reason := '';
  Failure.Message := '';
  Failure.Position := JsonTextPosition(0, 0, 0);
  try
    Value := ParseJson(Text, Options);
    Result := True;
  except
    on Error: EJsonParseError do
    begin
      Failure.Reason := Error.Reason;
      Failure.Message := Error.Message;
      Failure.Position := Error.Position;
      Result := False;
    end;
  end;
end;

function IsValidJson(const Text: string): Boolean;
begin
  Result := IsValidJson(Text, DefaultJsonReaderOptions);
end;

function IsValidJson(const Text: string; const Options: TJsonReaderOptions): Boolean;
var
  Value: TJsonValue;
  Failure: TJsonParseFailure;
begin
  Result := TryParseJson(Text, Options, Value, Failure);
  Value.Free;
end;

function ParseJsonLines(const Text: string): TJsonArray;
begin
  Result := ParseJsonLines(Text, DefaultJsonReaderOptions);
end;

function ParseJsonLines(const Text: string; const Options: TJsonReaderOptions): TJsonArray;
var
  LineOptions: TJsonReaderOptions;
begin
  LineOptions := Options;
  LineOptions.LineDelimited := True;
  Result := TJsonArray(ParseJson(Text, LineOptions));
end;

function ParseJsonStream(Input: TStream; const Options: TJsonReaderOptions): TJsonValue;
var
  Parser: TJsonPushParser;
  Piece: array[0..65535] of Byte;
  Count: LongInt;
  Lines: TJsonArray;
  Document: TJsonValue;
begin
  Parser := TJsonPushParser.Create(Options);
  try
    repeat
      Count := Input.Read(Piece[0], SizeOf(Piece));
      if Count > 0 then
        Parser.Feed(@Piece[0], Count);
    until Count <= 0;
    Parser.Finish;
    if not Options.LineDelimited then
      Exit(Parser.TakeDocument);
    Lines := TJsonArray.Create;
    repeat
      Document := Parser.TakeDocument;
      if Document <> nil then
        Lines.Add(Document);
    until Document = nil;
    Result := Lines;
  finally
    Parser.Free;
  end;
end;

function LoadJsonFile(const FileName: string): TJsonValue;
begin
  Result := LoadJsonFile(FileName, DefaultJsonReaderOptions);
end;

function LoadJsonFile(const FileName: string; const Options: TJsonReaderOptions): TJsonValue;
var
  Input: TFileStream;
begin
  Input := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    Result := ParseJsonStream(Input, Options);
  finally
    Input.Free;
  end;
end;

end.
