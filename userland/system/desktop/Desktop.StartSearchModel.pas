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
  What the Start menu's search box finds, matched and grouped: the
  candidates (programs, Control Panel pages, the user's files, recent
  items) are scored against what was typed and put in groups in a fixed
  order - Programs, Control Panel, Documents, Pictures, Music, Videos,
  Files - each sorted by score (then by the candidate's own weight: how
  often a program is used), at most PerGroup in each and Total in all.
  The top hit, which Enter opens, is the first of the first group.

  A candidate matches when every word typed starts a word of its
  caption or of its keywords (case ignored), or the whole of what was
  typed is inside its caption. The caption starting with it scores
  highest, then a word of the caption, then all words starting words,
  then a part of a word, then the keywords alone. Files are grouped by
  their extension (GroupOfFileName).

  Plain values, checked on the host (tools/ShellTest).
}
unit Desktop.StartSearchModel;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TSearchGroup = (GroupPrograms, GroupControlPanel, GroupDocuments, GroupPictures, GroupMusic, GroupVideos,
    GroupFiles);

  TSearchCandidate = record
    Group: TSearchGroup;
    Caption: string;
    { What opening it opens: a program's command, a page's name, a path. }
    Target: string;
    { More words it is found by (a program's description and keywords). }
    Keywords: string;
    { Breaks ties within a group: higher first (a program's use). }
    Weight: LongInt;
    IconName: string;
  end;
  TSearchCandidates = array of TSearchCandidate;

  TSearchResult = record
    Candidate: TSearchCandidate;
    Score: LongInt;
  end;
  TSearchResults = array of TSearchResult;

const
  GroupCaptions: array[TSearchGroup] of string = ('Programs', 'Control Panel', 'Documents', 'Pictures', 'Music',
    'Videos', 'Files');

  ScoreCaptionStarts = 500;
  ScoreWordStarts = 400;
  ScoreAllWordsStart = 300;
  ScoreInside = 200;
  ScoreKeywords = 100;

{ How well Caption (and Keywords) match Query; 0: not at all. }
function MatchScore(const Query, Caption, Keywords: string): LongInt;
{ The group a file named Name falls in, by its extension. }
function GroupOfFileName(const Name: string): TSearchGroup;
{ The matches of Candidates in the groups' order, at most PerGroup in a
  group and Total in all. }
function SearchCandidates(const Candidates: TSearchCandidates; const Query: string; PerGroup,
  Total: LongInt): TSearchResults;
{ How many of Results are in Group. }
function CountInGroup(const Results: TSearchResults; Group: TSearchGroup): LongInt;
{ Where Results' top hit is: 0, or -1 when there are none. }
function TopHitIndex(const Results: TSearchResults): LongInt;

implementation

{ The words of Text in lower case, split at anything not a letter or a
  digit (bytes of UTF-8 sequences count as letters). }
function WordsOf(const Text: string): TStringArray;
var
  Index: LongInt;
  Current: string;
begin
  Result := nil;
  Current := '';
  for Index := 1 to Length(Text) + 1 do
    if (Index <= Length(Text)) and ((Text[Index] in ['A'..'Z', 'a'..'z', '0'..'9']) or (Ord(Text[Index]) >= 128)) then
      Current := Current + LowerCase(Text[Index])
    else if Current <> '' then
    begin
      Insert(Current, Result, Length(Result));
      Current := '';
    end;
end;

function SomeWordStartsWith(const Words: TStringArray; const Prefix: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Words) do
    if Copy(Words[Index], 1, Length(Prefix)) = Prefix then
      Exit(True);
  Result := False;
end;

function AllWordsStart(const QueryWords, Words: TStringArray): Boolean;
var
  Index: LongInt;
begin
  if Length(QueryWords) = 0 then
    Exit(False);
  for Index := 0 to High(QueryWords) do
    if not SomeWordStartsWith(Words, QueryWords[Index]) then
      Exit(False);
  Result := True;
end;

function MatchScore(const Query, Caption, Keywords: string): LongInt;
var
  Wanted: string;
  Lower: string;
  QueryWords: TStringArray;
  CaptionWords: TStringArray;
begin
  Wanted := LowerCase(Trim(Query));
  if Wanted = '' then
    Exit(0);
  Lower := LowerCase(Caption);
  QueryWords := WordsOf(Wanted);
  CaptionWords := WordsOf(Caption);
  if Copy(Lower, 1, Length(Wanted)) = Wanted then
    Exit(ScoreCaptionStarts);
  if (Length(QueryWords) = 1) and SomeWordStartsWith(CaptionWords, QueryWords[0]) then
    Exit(ScoreWordStarts);
  if AllWordsStart(QueryWords, CaptionWords) then
    Exit(ScoreAllWordsStart);
  if Pos(Wanted, Lower) > 0 then
    Exit(ScoreInside);
  if AllWordsStart(QueryWords, WordsOf(Caption + ' ' + Keywords)) then
    Exit(ScoreKeywords);
  Result := 0;
end;

function GroupOfFileName(const Name: string): TSearchGroup;
var
  Extension: string;
begin
  Extension := LowerCase(ExtractFileExt(Name));
  if Extension <> '' then
    Delete(Extension, 1, 1);
  case Extension of
    'txt', 'md', 'pdf', 'doc', 'docx', 'odt', 'rtf', 'html', 'htm', 'csv', 'xls', 'xlsx', 'ods', 'ppt', 'pptx',
    'odp', 'tex', 'log', 'pas', 'pp', 'inc', 'c', 'h', 'py', 'json', 'xml', 'ini', 'conf':
      Result := GroupDocuments;
    'png', 'jpg', 'jpeg', 'gif', 'bmp', 'svg', 'webp', 'ico', 'tga', 'qoi', 'ppm', 'tif', 'tiff':
      Result := GroupPictures;
    'wav', 'mp3', 'ogg', 'oga', 'flac', 'opus', 'm4a', 'aac', 'mid', 'midi':
      Result := GroupMusic;
    'mp4', 'mkv', 'webm', 'avi', 'mov', 'ogv', 'm4v', 'ivf':
      Result := GroupVideos;
  else
    Result := GroupFiles;
  end;
end;

{ Whether First goes before Second: by group, then score, then weight,
  then caption. }
function ComesBefore(const First, Second: TSearchResult): Boolean;
begin
  if First.Candidate.Group <> Second.Candidate.Group then
    Exit(First.Candidate.Group < Second.Candidate.Group);
  if First.Score <> Second.Score then
    Exit(First.Score > Second.Score);
  if First.Candidate.Weight <> Second.Candidate.Weight then
    Exit(First.Candidate.Weight > Second.Candidate.Weight);
  Result := CompareText(First.Candidate.Caption, Second.Candidate.Caption) < 0;
end;

function SearchCandidates(const Candidates: TSearchCandidates; const Query: string; PerGroup,
  Total: LongInt): TSearchResults;
var
  Matches: TSearchResults;
  Found: TSearchResult;
  Index: LongInt;
  Place: LongInt;
  InGroup: array[TSearchGroup] of LongInt;
  Group: TSearchGroup;
begin
  Matches := nil;
  for Index := 0 to High(Candidates) do
  begin
    Found.Score := MatchScore(Query, Candidates[Index].Caption, Candidates[Index].Keywords);
    if Found.Score = 0 then
      Continue;
    Found.Candidate := Candidates[Index];
    Place := Length(Matches);
    Insert(Found, Matches, Place);
    while (Place > 0) and ComesBefore(Matches[Place], Matches[Place - 1]) do
    begin
      Found := Matches[Place - 1];
      Matches[Place - 1] := Matches[Place];
      Matches[Place] := Found;
      Dec(Place);
    end;
  end;
  for Group := Low(TSearchGroup) to High(TSearchGroup) do
    InGroup[Group] := 0;
  Result := nil;
  for Index := 0 to High(Matches) do
  begin
    if Length(Result) >= Total then
      Break;
    Group := Matches[Index].Candidate.Group;
    if InGroup[Group] >= PerGroup then
      Continue;
    Inc(InGroup[Group]);
    Insert(Matches[Index], Result, Length(Result));
  end;
end;

function CountInGroup(const Results: TSearchResults; Group: TSearchGroup): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(Results) do
    if Results[Index].Candidate.Group = Group then
      Inc(Result);
end;

function TopHitIndex(const Results: TSearchResults): LongInt;
begin
  if Length(Results) = 0 then
    Result := -1
  else
    Result := 0;
end;

end.
