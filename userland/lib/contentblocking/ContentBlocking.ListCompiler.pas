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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  Filter lists compiled into one image. Two passes: the first finds the
  "$badfilter" filters (their keys), the second compiles every line,
  skipping the network filters a bad filter cancels and filters seen
  before in an earlier list. Trusted lists (uBO's own and the user's
  filters when allowed) may use the trusted-only scriptlets and
  options.
}
unit ContentBlocking.ListCompiler;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ContentBlocking.ImageBuilder,
  ContentBlocking.StringSets,
  ContentBlocking.Resources,
  ContentBlocking.CosmeticCompiler;

type
  TCompileStatistics = record
    Lines: Integer;
    NetworkFilters: Integer;
    CosmeticFilters: Integer;
    Duplicates: Integer;
    Invalid: Integer;
    Unsupported: Integer;
    BadFiltered: Integer;
  end;

  TFilterListCompiler = class
  private type
    TListSource = record
      Name: string;
      Text: string;
      Trusted: Boolean;
    end;
  private
    FLists: array of TListSource;
    FBadKeys: TStringSet;
    FSeen: TStringSet;
    FBuilder: TImageBuilder;
    FCosmetic: TCosmeticCompileState;
    FResources: TFilterResourceArray;
    procedure CollectBadFilters(const Text: string);
    procedure CompileList(Number: Integer);
  public
    Statistics: TCompileStatistics;
    { Messages about lines that were rejected (at most a few hundred). }
    Messages: array of string;
    { Keep every "!#if" branch (only to compare with uBO's npm build). }
    KeepAllBranches: Boolean;
    constructor Create;
    destructor Destroy; override;
    procedure AddList(const Name, Text: string; Trusted: Boolean);
    { A redirect resource or scriptlet the image carries. }
    procedure AddResource(constref Resource: TFilterResource);
    procedure AddResources(const Resources: TFilterResourceArray);
    function Compile: TBytes;
  end;

{ The whole of compiling a set of lists, for programs that just want the
  image. }
function CompileFilterLists(const Names, Texts: array of string; const Trusted: array of Boolean): TBytes;

implementation

uses
  ContentBlocking.Preprocessor,
  ContentBlocking.LineKinds,
  ContentBlocking.NetworkFilters,
  ContentBlocking.NetworkParser,
  ContentBlocking.NetworkCompiler;

const
  MaximumMessages = 500;

constructor TFilterListCompiler.Create;
begin
  inherited Create;
  FBadKeys := TStringSet.Create;
  FSeen := TStringSet.Create;
end;

destructor TFilterListCompiler.Destroy;
begin
  FBadKeys.Free;
  FSeen.Free;
  FBuilder.Free;
  inherited Destroy;
end;

procedure TFilterListCompiler.AddList(const Name, Text: string; Trusted: Boolean);
var
  Count: Integer;
begin
  Count := Length(FLists);
  SetLength(FLists, Count + 1);
  FLists[Count].Name := Name;
  FLists[Count].Text := Text;
  FLists[Count].Trusted := Trusted;
end;

procedure TFilterListCompiler.AddResource(constref Resource: TFilterResource);
begin
  SetLength(FResources, Length(FResources) + 1);
  FResources[High(FResources)] := Resource;
end;

procedure TFilterListCompiler.AddResources(const Resources: TFilterResourceArray);
var
  Index: Integer;
begin
  for Index := 0 to High(Resources) do
    AddResource(Resources[Index]);
end;

procedure TFilterListCompiler.CollectBadFilters(const Text: string);
var
  Reader: TListLineReader;
  Line: string;
  Filter: TNetworkFilter;
  AnchorStart, AnchorLength: Integer;
begin
  if Pos('badfilter', Text) = 0 then
    Exit;
  Reader.Start(Text, KeepAllBranches);
  while Reader.Next(Line) do
  begin
    if Pos('badfilter', Line) = 0 then
      Continue;
    if ClassifyLine(Line, AnchorStart, AnchorLength) <> LineNetwork then
      Continue;
    if (ParseNetworkFilter(Line, Filter) = ParsedFilter) and Filter.BadFilter then
    begin
      AddBadFilterUnits(FBadKeys, Filter);
    end;
  end;
end;

procedure TFilterListCompiler.CompileList(Number: Integer);
var
  Reader: TListLineReader;
  Line: string;
  Filter: TNetworkFilter;
  AnchorStart, AnchorLength: Integer;
  Outcome: TFilterParseResult;
  Trusted: Boolean;

  procedure Note(const Message: string);
  begin
    if Length(Messages) < MaximumMessages then
    begin
      SetLength(Messages, Length(Messages) + 1);
      Messages[High(Messages)] := FLists[Number].Name + ':' + IntToStr(Reader.LineNumber) + ': ' + Message;
    end;
  end;

begin
  Trusted := FLists[Number].Trusted;
  Reader.Start(FLists[Number].Text, KeepAllBranches);
  while Reader.Next(Line) do
  begin
    Inc(Statistics.Lines);
    case ClassifyLine(Line, AnchorStart, AnchorLength) of
      LineComment: ;
      LineExtended:
        if CompileExtendedFilter(FBuilder, FCosmetic, Line, AnchorStart, AnchorLength, Number, Trusted) then
          Inc(Statistics.CosmeticFilters)
        else
        begin
          Inc(Statistics.Invalid);
          Note('not a usable extended filter: ' + Line);
        end;
      LineNetwork:
        begin
          Outcome := ParseNetworkFilter(Line, Filter);
          case Outcome of
            ParsedFilter:
              begin
                if Filter.BadFilter then
                  Continue;
                if not FSeen.Add(Line) then
                begin
                  Inc(Statistics.Duplicates);
                  Continue;
                end;
                if CompileNetworkFilter(FBuilder, Filter, Number, Trusted, FBadKeys) then
                  Inc(Statistics.NetworkFilters)
                else
                  Inc(Statistics.BadFiltered);
              end;
            ParsedInvalid:
              begin
                Inc(Statistics.Invalid);
                Note('invalid network filter: ' + Line);
              end;
            ParsedUnsupported:
              begin
                Inc(Statistics.Unsupported);
                Note('unsupported network filter: ' + Line);
              end;
          end;
        end;
    end;
  end;
end;

function TFilterListCompiler.Compile: TBytes;
var
  Index: Integer;
begin
  Statistics := Default(TCompileStatistics);
  Messages := nil;
  FBadKeys.Clear;
  FSeen.Clear;
  FreeAndNil(FBuilder);
  FBuilder := TImageBuilder.Create;
  StartCosmeticFilters(FCosmetic);
  for Index := 0 to High(FLists) do
    CollectBadFilters(FLists[Index].Text);
  for Index := 0 to High(FLists) do
  begin
    FBuilder.AddListName(FLists[Index].Name);
    CompileList(Index);
  end;
  FSeen.Clear;
  FinishCosmeticFilters(FCosmetic);
  for Index := 0 to High(FResources) do
    FBuilder.AddResource(FResources[Index].Name, FResources[Index].Aliases, FResources[Index].MimeType,
      FResources[Index].Body, FResources[Index].Dependencies, FResources[Index].FunctionName,
      FResources[Index].Flags);
  Result := FBuilder.Finish;
  FreeAndNil(FBuilder);
end;

function CompileFilterLists(const Names, Texts: array of string; const Trusted: array of Boolean): TBytes;
var
  Compiler: TFilterListCompiler;
  Index: Integer;
begin
  Compiler := TFilterListCompiler.Create;
  try
    for Index := 0 to High(Names) do
      Compiler.AddList(Names[Index], Texts[Index], Trusted[Index]);
    Result := Compiler.Compile;
  finally
    Compiler.Free;
  end;
end;

end.
