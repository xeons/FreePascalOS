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
  Push parsing: text fed in pieces as it arrives (from a socket, say),
  each token handed on as soon as it is whole. A piece may end anywhere,
  inside a string, a number or a UTF-8 sequence; the scanner stops
  there and goes on when the next piece comes.

  Tokens go to OnToken, where the handler reads Token, StringValue,
  Number and Depth. Unless BuildTrees is off, the parser also builds
  each top-level value into a tree and hands it to OnDocument (the
  handler owns it), or keeps it for TakeDocument when there is no
  handler. With LineDelimited set that is one document per line, as
  newline-delimited JSON streams send them.

  A token cut off is scanned again from its start when more comes, but
  only once the text waiting has doubled since the last try, so that a
  long string fed a byte at a time still costs linear time.
}
unit Json.PushParser;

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
  Json.Values,
  Json.TreeBuilder;

type
  TJsonPushParser = class;

  TJsonTokenEvent = procedure(Sender: TJsonPushParser) of object;
  { Document is the handler's to keep or free. }
  TJsonDocumentEvent = procedure(Sender: TJsonPushParser; Document: TJsonValue) of object;

  TJsonPushParser = class
  private
    FScanner: TJsonScanner;
    FBuilder: TJsonTreeBuilder;
    FBuildTrees: Boolean;
    FOnToken: TJsonTokenEvent;
    FOnDocument: TJsonDocumentEvent;
    FDocuments: TList;
    FDocumentCount: Int64;
    FWaitingFor: SizeInt;
    FFailed: Boolean;
    FFinished: Boolean;
    procedure Pump;
    procedure CheckUsable;
    function GetToken: TJsonTokenKind;
    function GetStringValue: string;
    function GetNumber: TJsonNumberData;
    function GetDepth: Integer;
    function GetTokenPosition: TJsonTextPosition;
  public
    constructor Create; overload;
    constructor Create(const Options: TJsonReaderOptions); overload;
    destructor Destroy; override;
    { More text; tokens and documents are handed on before it returns.
      EJsonParseError when the text so far is not JSON; the parser is
      of no further use then. }
    procedure Feed(Data: Pointer; Count: SizeInt); overload;
    procedure Feed(const Chunk: string); overload;
    { The end of the text: what is left must complete. }
    procedure Finish;
    { The oldest document not taken (when there is no OnDocument), or
      nil; the caller owns it. }
    function TakeDocument: TJsonValue;
    property BuildTrees: Boolean read FBuildTrees write FBuildTrees;
    property OnToken: TJsonTokenEvent read FOnToken write FOnToken;
    property OnDocument: TJsonDocumentEvent read FOnDocument write FOnDocument;
    { The token being handed to OnToken. }
    property Token: TJsonTokenKind read GetToken;
    property StringValue: string read GetStringValue;
    property Number: TJsonNumberData read GetNumber;
    property Depth: Integer read GetDepth;
    property TokenPosition: TJsonTextPosition read GetTokenPosition;
    { Top-level values completed so far. }
    property DocumentCount: Int64 read FDocumentCount;
    property Finished: Boolean read FFinished;
  end;

implementation

const
  { Below this a cut-off token is simply scanned again. }
  SmallPending = 4096;

constructor TJsonPushParser.Create;
begin
  Create(DefaultJsonReaderOptions);
end;

constructor TJsonPushParser.Create(const Options: TJsonReaderOptions);
begin
  inherited Create;
  FScanner := TJsonScanner.Create(Options);
  FBuilder := TJsonTreeBuilder.Create(Options.DuplicateKeys);
  FDocuments := TList.Create;
  FBuildTrees := True;
end;

destructor TJsonPushParser.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FDocuments.Count - 1 do
    TJsonValue(FDocuments[Index]).Free;
  FDocuments.Free;
  FBuilder.Free;
  FScanner.Free;
  inherited Destroy;
end;

procedure TJsonPushParser.CheckUsable;
begin
  if FFailed then
    raise EJsonError.Create('the push parser stopped at an error');
  if FFinished then
    raise EJsonError.Create('the push parser was fed after Finish');
end;

procedure TJsonPushParser.Pump;
var
  Kind: TJsonTokenKind;
  Document: TJsonValue;
begin
  try
    while True do
    begin
      Kind := FScanner.Next;
      if Kind = jtNeedInput then
      begin
        FWaitingFor := FScanner.UnscannedBytes;
        Exit;
      end;
      FWaitingFor := 0;
      if Kind = jtEndOfInput then
        Exit;
      if Assigned(FOnToken) then
        FOnToken(Self);
      if FBuildTrees and FBuilder.Take(FScanner) then
      begin
        Inc(FDocumentCount);
        Document := FBuilder.TakeValue;
        if Assigned(FOnDocument) then
          FOnDocument(Self, Document)
        else
          FDocuments.Add(Document);
      end
      else if not FBuildTrees and (FScanner.Depth = 0) and
        (Kind in [jtEndObject, jtEndArray, jtString, jtNumber, jtTrue, jtFalse, jtNull]) then
        Inc(FDocumentCount);
    end;
  except
    FFailed := True;
    FBuilder.Reset;
    raise;
  end;
end;

procedure TJsonPushParser.Feed(Data: Pointer; Count: SizeInt);
begin
  CheckUsable;
  if Count <= 0 then
    Exit;
  FScanner.DropScanned;
  try
    FScanner.Append(Data, Count);
  except
    FFailed := True;
    raise;
  end;
  if (FWaitingFor >= SmallPending) and (FScanner.UnscannedBytes < 2 * FWaitingFor) then
    Exit;
  Pump;
end;

procedure TJsonPushParser.Feed(const Chunk: string);
begin
  if Chunk <> '' then
    Feed(@Chunk[1], Length(Chunk));
end;

procedure TJsonPushParser.Finish;
begin
  CheckUsable;
  FScanner.MarkFinal;
  Pump;
  FFinished := True;
end;

function TJsonPushParser.TakeDocument: TJsonValue;
begin
  if FDocuments.Count = 0 then
    Exit(nil);
  Result := TJsonValue(FDocuments[0]);
  FDocuments.Delete(0);
end;

function TJsonPushParser.GetToken: TJsonTokenKind;
begin
  Result := FScanner.Token;
end;

function TJsonPushParser.GetStringValue: string;
begin
  Result := FScanner.StringValue;
end;

function TJsonPushParser.GetNumber: TJsonNumberData;
begin
  Result := FScanner.Number;
end;

function TJsonPushParser.GetDepth: Integer;
begin
  Result := FScanner.Depth;
end;

function TJsonPushParser.GetTokenPosition: TJsonTextPosition;
begin
  Result := FScanner.TokenPosition;
end;

end.
