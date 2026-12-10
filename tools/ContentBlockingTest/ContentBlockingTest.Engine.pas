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
  Helpers for the content blocking tests: an image compiled from list
  text, and a request matched against it in one call.
}
unit ContentBlockingTest.Engine;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ContentBlocking.RequestTypes,
  ContentBlocking.Images,
  ContentBlocking.Resources,
  ContentBlocking.RequestDetails,
  ContentBlocking.NetworkMatcher;

type
  TTestEngine = class
  public
    Image: TFilterImage;
    Matcher: TNetworkMatcher;
    constructor Create(const ListText: string);
    { From an untrusted list (Trusted False), with Resources. }
    constructor CreateWith(const ListText: string; Trusted: Boolean; const Resources: TFilterResourceArray);
    { A prepared request. }
    procedure Prepare(out Details: TRequestDetails; const Url, DocumentUrl, TypeName: string);
    destructor Destroy; override;
    { 0 none, 1 block, 2 allow, as uBO's matchRequest. }
    function Match(const Url, DocumentUrl, TypeName: string; const Method: string = 'GET'): Integer;
    function LastFilterText: string;
  end;

function ReadTextFile(const FileName: string): string;
{ Checks that Actual is Expected, showing both when not. }
procedure CheckEquals(const Expected, Actual, Name: string);

implementation

uses
  Classes,
  TestChecks,
  ContentBlocking.ListCompiler;

procedure CheckEquals(const Expected, Actual, Name: string);
begin
  if Expected <> Actual then
    WriteLn('  ', Name, ': got [', Actual, '] expected [', Expected, ']');
  Check(Expected = Actual, Name);
end;

function ReadTextFile(const FileName: string): string;
var
  Stream: TFileStream;
begin
  Result := '';
  Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then
      Stream.ReadBuffer(Result[1], Length(Result));
  finally
    Stream.Free;
  end;
end;

constructor TTestEngine.Create(const ListText: string);
begin
  inherited Create;
  Image := TFilterImage.FromBytes(CompileFilterLists(['test'], [ListText], [True]));
  Matcher := TNetworkMatcher.Create(Image);
end;

constructor TTestEngine.CreateWith(const ListText: string; Trusted: Boolean; const Resources: TFilterResourceArray);
var
  Compiler: TFilterListCompiler;
begin
  inherited Create;
  Compiler := TFilterListCompiler.Create;
  try
    Compiler.AddList('test', ListText, Trusted);
    Compiler.AddResources(Resources);
    Image := TFilterImage.FromBytes(Compiler.Compile);
  finally
    Compiler.Free;
  end;
  Matcher := TNetworkMatcher.Create(Image);
end;

procedure TTestEngine.Prepare(out Details: TRequestDetails; const Url, DocumentUrl, TypeName: string);
var
  Kind: TRequestType;
begin
  RequestTypeFromName(TypeName, Kind);
  Details := Default(TRequestDetails);
  if (DocumentUrl = '') and (Kind = RequestMainFrame) then
    Details.Prepare(Url, Url, Kind, 'GET')
  else
    Details.Prepare(Url, DocumentUrl, Kind, 'GET');
end;

destructor TTestEngine.Destroy;
begin
  Matcher.Free;
  Image.Free;
  inherited Destroy;
end;

function TTestEngine.Match(const Url, DocumentUrl, TypeName: string; const Method: string): Integer;
var
  Details: TRequestDetails;
  Kind: TRequestType;
begin
  RequestTypeFromName(TypeName, Kind);
  Details := Default(TRequestDetails);
  if (DocumentUrl = '') and (Kind = RequestMainFrame) then
    Details.Prepare(Url, Url, Kind, Method)
  else
    Details.Prepare(Url, DocumentUrl, Kind, Method);
  Result := Ord(Matcher.MatchRequest(Details));
end;

function TTestEngine.LastFilterText: string;
begin
  if not Matcher.LastFound then
    Exit('');
  Result := Matcher.LastFilterText;
end;

end.
