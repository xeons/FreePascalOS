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
}

{
  Reading without the whole text: the pull reader (tokens, depths, Skip,
  ReadValue, from a string and from a stream that gives a byte at a
  time) and the push parser (fed a byte at a time and in random pieces,
  line-delimited documents, errors, a long string fed slowly), and
  random damage to documents, which must only ever be refused.
}
unit JsonTest.Streaming;

{$mode objfpc}
{$H+}

interface

procedure RunStreamingTests;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Json.Errors,
  Json.Options,
  Json.Scanner,
  Json.Values,
  Json.Reader,
  Json.PushParser,
  Json.Parsing;

type
  { A stream that hands out one byte per read. }
  TTrickleStream = class(TStream)
  private
    FText: string;
    FPosition: Integer;
  public
    constructor Create(const Text: string);
    function Read(var Buffer; Count: LongInt): LongInt; override;
  end;

  TDocumentCollector = class
  public
    Documents: TStringList;
    Tokens: TStringList;
    constructor Create;
    destructor Destroy; override;
    procedure DocumentArrived(Sender: TJsonPushParser; Document: TJsonValue);
    procedure TokenArrived(Sender: TJsonPushParser);
  end;

constructor TTrickleStream.Create(const Text: string);
begin
  inherited Create;
  FText := Text;
end;

function TTrickleStream.Read(var Buffer; Count: LongInt): LongInt;
begin
  if (Count <= 0) or (FPosition >= Length(FText)) then
    Exit(0);
  Inc(FPosition);
  PChar(@Buffer)^ := FText[FPosition];
  Result := 1;
end;

constructor TDocumentCollector.Create;
begin
  Documents := TStringList.Create;
  Tokens := TStringList.Create;
end;

destructor TDocumentCollector.Destroy;
begin
  Documents.Free;
  Tokens.Free;
  inherited Destroy;
end;

procedure TDocumentCollector.DocumentArrived(Sender: TJsonPushParser; Document: TJsonValue);
begin
  Documents.Add(Document.ToJson);
  Document.Free;
end;

procedure TDocumentCollector.TokenArrived(Sender: TJsonPushParser);
begin
  Tokens.Add(Format('%s:%d', [JsonTokenKindName(Sender.Token), Sender.Depth]));
end;

const
  SampleDocument = '{"name":"x\u00e9\ud83d\ude00","list":[1,-2.5e-3,true,false,null,"a\nb"],' +
    '"nested":{"deep":[[[]],{}],"n":18446744073709551615},"text":"' + #$E2#$82#$AC + 'end"}';

function ReaderTrace(Reader: TJsonReader): string;
begin
  Result := '';
  while Reader.Next <> jtEndOfInput do
  begin
    Result := Result + JsonTokenKindName(Reader.Token) + IntToStr(Reader.Depth);
    if Reader.Token in [jtKey, jtString] then
      Result := Result + '=' + Reader.StringValue;
    Result := Result + ' ';
  end;
end;

procedure TestPullReader;
var
  Reader: TJsonReader;
  Value: TJsonValue;
  Stream: TStream;
  Whole, Trickled: string;
begin
  Reader := TJsonReader.Create('{"a":[1,true,null],"b":{"c":"d"}}');
  try
    Check(ReaderTrace(Reader) = 'begin object1 key1=a begin array2 number2 true2 null2 end array1 key1=b begin object2 key2=c string2=d end object1 end object0 ',
      'the pull reader''s tokens and depths');
  finally
    Reader.Free;
  end;
  Reader := TJsonReader.Create('{"skip":[1,[2,{"x":3}]],"keep":5,"obj":{"y":[1]},"after":true}');
  try
    Reader.Next;
    Reader.Next;
    Check((Reader.Token = jtKey) and (Reader.StringValue = 'skip'), 'at the first key');
    Reader.Skip;
    Check((Reader.Token = jtEndArray) and (Reader.Depth = 1), 'Skip from a key passes its whole value');
    Reader.Next;
    Check((Reader.Token = jtKey) and (Reader.StringValue = 'keep'), 'the next key after Skip');
    Reader.Next;
    Check((Reader.Token = jtNumber) and (Reader.Number.Signed = 5), 'a number token''s value');
    Reader.Next;
    Value := Reader.ReadValue;
    try
      Check(Value.ToJson = '{"y":[1]}', 'ReadValue from a key builds just that value');
    finally
      Value.Free;
    end;
    Reader.Next;
    Reader.Next;
    Check(Reader.BooleanValue and (Reader.Depth = 1), 'reading goes on after ReadValue');
    Reader.Next;
    Check((Reader.Token = jtEndObject) and (Reader.Next = jtEndOfInput) and (Reader.Next = jtEndOfInput),
      'the end, then the end again');
  finally
    Reader.Free;
  end;
  Reader := TJsonReader.Create('[1,[2,3],4]');
  try
    Reader.Next;
    Reader.Next;
    Reader.Next;
    Reader.Skip;
    Reader.Next;
    Check((Reader.Token = jtNumber) and (Reader.Number.Signed = 4), 'Skip from an inner array''s start');
  finally
    Reader.Free;
  end;

  Reader := TJsonReader.Create(SampleDocument);
  try
    Whole := ReaderTrace(Reader);
  finally
    Reader.Free;
  end;
  Stream := TTrickleStream.Create(SampleDocument);
  Reader := TJsonReader.Create(Stream, DefaultJsonReaderOptions, True);
  try
    Trickled := ReaderTrace(Reader);
  finally
    Reader.Free;
  end;
  Check((Whole <> '') and (Trickled = Whole), 'the pull reader over a stream giving a byte at a time');

  Reader := TJsonReader.Create('[1,2');
  try
    Reader.Next;
    Reader.Next;
    Reader.Next;
    try
      Reader.Next;
      Check(False, 'the pull reader refuses a cut document');
    except
      on Error: EJsonParseError do
        Check(Error.Offset = 4, 'the pull reader refuses a cut document');
    end;
  finally
    Reader.Free;
  end;
end;

{ Text fed to a push parser in pieces of the given sizes (0: random). }
function PushParsed(const Text: string; PieceSize: Integer; const Options: TJsonReaderOptions): string;
var
  Parser: TJsonPushParser;
  Position, Size: Integer;
  Document: TJsonValue;
begin
  Parser := TJsonPushParser.Create(Options);
  try
    try
      Position := 1;
      while Position <= Length(Text) do
      begin
        Size := PieceSize;
        if Size = 0 then
          Size := 1 + Random(7);
        Parser.Feed(Copy(Text, Position, Size));
        Inc(Position, Size);
      end;
      Parser.Finish;
      Result := '';
      repeat
        Document := Parser.TakeDocument;
        if Document <> nil then
        begin
          Result := Result + Document.ToJson + ';';
          Document.Free;
        end;
      until Document = nil;
    except
      on Error: EJsonParseError do
        Result := 'error';
    end;
  finally
    Parser.Free;
  end;
end;

function WholeParsed(const Text: string; const Options: TJsonReaderOptions): string;
var
  Value: TJsonValue;
  Failure: TJsonParseFailure;
begin
  if not TryParseJson(Text, Options, Value, Failure) then
    Exit('error');
  try
    Result := Value.ToJson + ';';
  finally
    Value.Free;
  end;
end;

procedure TestPushParser;
var
  Options: TJsonReaderOptions;
  Collector: TDocumentCollector;
  Parser: TJsonPushParser;
  Long: string;
  Position: Integer;
  Document: TJsonValue;
  Started: QWord;
  Refused: Boolean;
begin
  Options := DefaultJsonReaderOptions;
  Check(PushParsed(SampleDocument, 1, Options) = WholeParsed(SampleDocument, Options),
    'pushed a byte at a time, the same as parsed whole');
  RandSeed := 7;
  Check(PushParsed(SampleDocument, 0, Options) = WholeParsed(SampleDocument, Options), 'pushed in random pieces');
  Check(PushParsed('  123  ', 1, Options) = '123;', 'a number alone, pushed a byte at a time');
  Check(PushParsed(#$EF#$BB#$BF'[1]', 1, Options) = '[1];', 'a byte order mark cut into pieces');
  Check(PushParsed('[1,]', 1, Options) = 'error', 'a trailing comma refused when pushed');
  Check(PushParsed('[1,2', 1, Options) = 'error', 'a cut document refused at Finish');
  Check(PushParsed('"'#$E2#$82, 1, Options) = 'error', 'a cut UTF-8 sequence refused at Finish');
  Check(PushParsed('', 1, Options) = 'error', 'nothing pushed is no document');
  Check(PushParsed('"\ud83d\ude00"', 1, Options) = '"'#$F0#$9F#$98#$80'";', 'a surrogate pair cut between its halves');
  Check(PushParsed('-12.5e+3', 1, Options) = '-12.5e+3;', 'a number cut everywhere');

  Options := JsoncReaderOptions;
  Check(PushParsed('/* a */ [1, // b'#10' 2,] // c', 1, Options) = '[1,2];', 'comments cut into pieces');

  Options := DefaultJsonReaderOptions;
  Options.LineDelimited := True;
  Collector := TDocumentCollector.Create;
  Parser := TJsonPushParser.Create(Options);
  try
    Parser.OnDocument := @Collector.DocumentArrived;
    Parser.OnToken := @Collector.TokenArrived;
    Parser.Feed('{"n":1}'#10'{"n"');
    Check(Collector.Documents.Count = 1, 'line-delimited: the first document handed on before the second is whole');
    Parser.Feed(':2}'#10'[3');
    Check(Collector.Documents.Count = 2, 'line-delimited: the second as soon as it closes');
    Parser.Feed(']');
    Parser.Feed(#10);
    Parser.Finish;
    Check((Collector.Documents.CommaText = '"{""n"":1}","{""n"":2}",[3]') and (Parser.DocumentCount = 3),
      'line-delimited: three documents through OnDocument');
    Check((Collector.Tokens.Count = 11) and (Collector.Tokens[0] = 'begin object:1') and (Collector.Tokens[2] = 'number:1'),
      'tokens through OnToken with their depths');
  finally
    Parser.Free;
    Collector.Free;
  end;

  Parser := TJsonPushParser.Create;
  try
    Refused := False;
    try
      Parser.Feed('[1,');
      Parser.Feed(']');
    except
      on EJsonParseError do
        Refused := True;
    end;
    Check(Refused, 'an error raised from Feed');
    Refused := False;
    try
      Parser.Feed('1');
    except
      on EJsonError do
        Refused := True;
    end;
    Check(Refused, 'no feeding after an error');
  finally
    Parser.Free;
  end;

  { A long string fed a byte at a time: scanned again only as the text
    waiting doubles, so this stays quick. }
  Long := '"' + StringOfChar('x', 300000) + '"';
  Parser := TJsonPushParser.Create;
  try
    Started := GetTickCount64;
    for Position := 1 to Length(Long) do
      Parser.Feed(@Long[Position], 1);
    Parser.Finish;
    Document := Parser.TakeDocument;
    try
      Check((Document <> nil) and (Length(Document.AsString) = 300000), 'a 300 KB string fed a byte at a time');
    finally
      Document.Free;
    end;
    Check(GetTickCount64 - Started < 5000, 'feeding it took linear time');
  finally
    Parser.Free;
  end;
end;

{ Documents damaged at random: each is taken or refused with
  EJsonParseError (nothing else), and the push parser fed it in random
  pieces agrees. }
procedure TestDamage;
const
  Seeds: array[0..3] of string = (
    SampleDocument,
    '[1,{"a":"\u0041\ud83d\ude00"},[[],{}],-0.5e10,true,null,"'#$C3#$A9'"]',
    '{"k":[1,2,3],"s":"x\\y\"z","n":{"m":{"o":[false]}}}',
    '"\t\u00ff'#$F0#$9F#$98#$80'"');
var
  Round, Changes, Change, Position, Disagreements, Crashes: Integer;
  Text, Whole, Pushed: string;
  Options: TJsonReaderOptions;
begin
  RandSeed := 12345;
  Disagreements := 0;
  Crashes := 0;
  for Round := 1 to 4000 do
  begin
    Text := Seeds[Round mod Length(Seeds)];
    Changes := 1 + Random(4);
    for Change := 1 to Changes do
    begin
      Position := 1 + Random(Length(Text));
      case Random(4) of
        0: Text[Position] := Chr(Random(256));
        1: Delete(Text, Position, 1 + Random(3));
        2: Insert(Chr(Random(128)), Text, Position);
      else
        Insert(Copy(Text, 1 + Random(Length(Text)), 1 + Random(8)), Text, Position);
      end;
      if Text = '' then
        Text := '[';
    end;
    if Round mod 2 = 0 then
      Options := DefaultJsonReaderOptions
    else
      Options := JsoncReaderOptions;
    Options.AllowNonFiniteNumbers := Round mod 3 = 0;
    Options.ReplaceLoneSurrogates := Round mod 5 = 0;
    try
      Whole := WholeParsed(Text, Options);
      Pushed := PushParsed(Text, 0, Options);
      if Whole <> Pushed then
      begin
        if Disagreements < 3 then
          WriteLn('     whole and pushed disagree on ', StringReplace(Text, #10, '\n', [rfReplaceAll]));
        Inc(Disagreements);
      end;
    except
      on Error: Exception do
      begin
        if Crashes < 3 then
          WriteLn('     ', Error.ClassName, ': ', Error.Message);
        Inc(Crashes);
      end;
    end;
  end;
  Check(Crashes = 0, 'four thousand damaged documents only ever refused cleanly');
  Check(Disagreements = 0, 'the push parser agrees with whole parsing on every one');
end;

procedure RunStreamingTests;
begin
  TestPullReader;
  TestPushParser;
  TestDamage;
end;

end.
