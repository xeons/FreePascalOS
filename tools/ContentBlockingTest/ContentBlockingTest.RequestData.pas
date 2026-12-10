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
  uBO's request data test (platform/npm/tests/request-data.js): the
  lists of its test bundle (uBO's, EasyList, EasyPrivacy, Peter Lowe's,
  URLhaus, as of August 2021) and the 249134 requests of the
  scaling-palm-tree data set, each expected to come out as uBO decided
  it (results.json). Both are downloaded into ~/Downloads/sources and
  never into the repository; without them the test is skipped. It also
  measures compiling the lists and matching every request.
}
unit ContentBlockingTest.RequestData;

{$mode objfpc}
{$H+}

interface

{ Directory holds test-bundle/ (uBO's bundle.tgz unpacked) and
  scaling-palm-tree/requests.json. }
procedure RunRequestDataTest(const Directory: string);

implementation

uses
  SysUtils,
  DateUtils,
  TestChecks,
  Http.PublicSuffixes,
  ContentBlocking.RequestTypes,
  ContentBlocking.RequestDetails,
  ContentBlocking.Images,
  ContentBlocking.NetworkMatcher,
  ContentBlocking.ListCompiler,
  ContentBlockingTest.Engine;

type
  TTestRequest = record
    FrameUrl, Url, Kind: string;
  end;

{ The value of "Key":"..." from Start on in Text (JSON escapes of the
  data set are only \/ and \"). }
function NextValue(const Text, Key: string; var Position: Integer; out Value: string): Boolean;
var
  Start, Finish: Integer;
begin
  Start := Pos('"' + Key + '":"', Text, Position);
  if Start = 0 then
    Exit(False);
  Inc(Start, Length(Key) + 4);
  Finish := Start;
  while (Finish <= Length(Text)) and (Text[Finish] <> '"') do
  begin
    if Text[Finish] = '\' then
      Inc(Finish);
    Inc(Finish);
  end;
  Value := Copy(Text, Start, Finish - Start);
  if Pos('\', Value) > 0 then
    Value := StringReplace(StringReplace(Value, '\/', '/', [rfReplaceAll]), '\"', '"', [rfReplaceAll]);
  Position := Finish + 1;
  Result := True;
end;

function LoadRequests(const FileName: string): specialize TArray<TTestRequest>;
var
  Text: string;
  Position, Count, ObjectStart: Integer;
  Request: TTestRequest;
  FramePosition, UrlPosition, KindPosition: Integer;
begin
  Result := nil;
  Text := ReadTextFile(FileName);
  SetLength(Result, 260000);
  Count := 0;
  Position := 1;
  while True do
  begin
    ObjectStart := Pos('{', Text, Position);
    if ObjectStart = 0 then
      Break;
    FramePosition := ObjectStart;
    UrlPosition := ObjectStart;
    KindPosition := ObjectStart;
    if not NextValue(Text, 'frameUrl', FramePosition, Request.FrameUrl) or
       not NextValue(Text, 'url', UrlPosition, Request.Url) or
       not NextValue(Text, 'cpt', KindPosition, Request.Kind) then
      Break;
    Position := Pos('}', Text, KindPosition);
    if Position = 0 then
      Break;
    if Count = Length(Result) then
      SetLength(Result, Count * 2);
    Result[Count] := Request;
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function LoadResults(const FileName: string): specialize TArray<Integer>;
var
  Text: string;
  Index, Count: Integer;
begin
  Result := nil;
  Text := ReadTextFile(FileName);
  SetLength(Result, Length(Text) div 2 + 1);
  Count := 0;
  for Index := 1 to Length(Text) do
    if Text[Index] in ['0'..'9'] then
    begin
      Result[Count] := Ord(Text[Index]) - Ord('0');
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

function TypeFromDataSet(const Kind: string): TRequestType;
begin
  case Kind of
    'document': Result := RequestSubFrame;
    'stylesheet': Result := RequestStylesheet;
    'image': Result := RequestImage;
    'media': Result := RequestMedia;
    'font': Result := RequestFont;
    'script': Result := RequestScript;
    'xhr', 'fetch': Result := RequestXhr;
    'websocket': Result := RequestWebSocket;
    'ping': Result := RequestPing;
  else
    Result := RequestOther;
  end;
end;

procedure RunRequestDataTest(const Directory: string);
const
  ListFiles: array[0..10] of string = ('ublock/badware.txt', 'ublock/filters.txt', 'ublock/filters-2020.txt',
    'ublock/filters-2021.txt', 'ublock/privacy.txt', 'ublock/resource-abuse.txt', 'ublock/unbreak.txt',
    'thirdparties/easylist-downloads.adblockplus.org/easylist.txt',
    'thirdparties/easylist-downloads.adblockplus.org/easyprivacy.txt', 'thirdparties/pgl.yoyo.org/as/serverlist',
    'thirdparties/urlhaus-filter/urlhaus-filter-online.txt');
var
  Bundle: string;
  Compiler: TFilterListCompiler;
  Bytes: TBytes;
  Image: TFilterImage;
  Matcher: TNetworkMatcher;
  Requests: specialize TArray<TTestRequest>;
  Results: specialize TArray<Integer>;
  Details: TRequestDetails;
  Index, Mismatches, Blocked, Actual: Integer;
  Started: TDateTime;
  CompileMilliseconds, MatchMilliseconds, LoadMilliseconds: Int64;
begin
  Bundle := IncludeTrailingPathDelimiter(Directory) + 'test-bundle/assets/';
  if not FileExists(Bundle + ListFiles[1]) or
     not FileExists(IncludeTrailingPathDelimiter(Directory) + 'scaling-palm-tree/requests.json') then
  begin
    WriteLn('request data: skipped (no uBO test bundle in ', Directory, ')');
    Exit;
  end;
  WriteLn('request data');
  LoadPublicSuffixFile(Bundle + 'thirdparties/publicsuffix.org/list/effective_tld_names.dat');
  Compiler := TFilterListCompiler.Create;
  try
    { uBO's npm build, which made results.json, ignores "!#if". }
    Compiler.KeepAllBranches := True;
    for Index := 0 to High(ListFiles) do
      Compiler.AddList(ListFiles[Index], ReadTextFile(Bundle + ListFiles[Index]), Index < 7);
    Started := Now;
    Bytes := Compiler.Compile;
    CompileMilliseconds := MilliSecondsBetween(Now, Started);
    WriteLn(Format('  compiled %d network and %d extended filters (%d duplicates, %d bad-filtered, %d invalid, ' +
      '%d unsupported) into %d bytes in %d ms', [Compiler.Statistics.NetworkFilters,
      Compiler.Statistics.CosmeticFilters, Compiler.Statistics.Duplicates, Compiler.Statistics.BadFiltered,
      Compiler.Statistics.Invalid, Compiler.Statistics.Unsupported, Length(Bytes), CompileMilliseconds]));
    for Index := 0 to High(Compiler.Messages) do
      WriteLn('    ', Compiler.Messages[Index]);
  finally
    Compiler.Free;
  end;
  Started := Now;
  Image := TFilterImage.FromBytes(Bytes);
  Matcher := TNetworkMatcher.Create(Image);
  LoadMilliseconds := MilliSecondsBetween(Now, Started);
  Requests := LoadRequests(IncludeTrailingPathDelimiter(Directory) + 'scaling-palm-tree/requests.json');
  Results := LoadResults(IncludeTrailingPathDelimiter(Directory) + 'test-bundle/results.json');
  Check(Length(Requests) = Length(Results), 'request data: as many results as requests');
  Mismatches := 0;
  Blocked := 0;
  Details := Default(TRequestDetails);
  Started := Now;
  for Index := 0 to High(Requests) do
  begin
    Details.Prepare(Requests[Index].Url, Requests[Index].FrameUrl, TypeFromDataSet(Requests[Index].Kind), 'GET');
    Actual := Ord(Matcher.MatchRequest(Details));
    if Actual = 1 then
      Inc(Blocked);
    if (Index < Length(Results)) and (Actual <> Results[Index]) then
    begin
      Inc(Mismatches);
      if Mismatches <= 40 then
        WriteLn(Format('  #%d %s %s from %s: got %d expected %d (%s)', [Index, Requests[Index].Kind,
          Requests[Index].Url, Requests[Index].FrameUrl, Actual, Results[Index],
          Image.Text(Image.Filter(Matcher.LastFilter)^.Raw)]));
    end;
  end;
  MatchMilliseconds := MilliSecondsBetween(Now, Started);
  Started := Now;
  for Index := 0 to High(Requests) do
    Details.Prepare(Requests[Index].Url, Requests[Index].FrameUrl, TypeFromDataSet(Requests[Index].Kind), 'GET');
  WriteLn(Format('  of which preparing the requests (hostnames, sites, tokens): %d ms',
    [MilliSecondsBetween(Now, Started)]));
  WriteLn(Format('  %d requests, %d blocked, %d differ from uBO; image opened in %d ms; matched in %d ms ' +
    '(%.2f us per request)', [Length(Requests), Blocked, Mismatches, LoadMilliseconds, MatchMilliseconds,
    MatchMilliseconds * 1000.0 / Length(Requests)]));
  Check(Mismatches * 1000 < Length(Requests), 'request data: fewer than 0.1% of requests differ from uBO');
  Matcher.Free;
  Image.Free;
end;

end.
