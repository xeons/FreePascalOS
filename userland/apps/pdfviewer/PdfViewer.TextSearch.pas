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
  The document's text, page by page, and finding in it.

  A page's text (Pdf.TextExtraction) is read when first wanted and kept
  until the document closes; selection and the find highlights use it.

  Finding ignores case. The matches of a page are worked out when first
  needed and kept until the query changes. Going to the next (or
  previous) match looks in the current page first, then in the pages
  after (before) it, round to where it began; it works for at most a
  given time before saying it is not done yet (SearchPending), so a
  long document is searched a little at a time between the window's
  events (Resume carries on).
}
unit PdfViewer.TextSearch;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.Document,
  Pdf.Fonts,
  Pdf.TextExtraction;

type
  TSearchOutcome = (SearchFound, SearchNotFound, SearchPending);

  TDocumentTexts = class
  private
    FDocument: TPdfDocument;
    FFonts: TPdfFontCache;
    FTexts: array of TPdfPageText;
    FRead: array of Boolean;
    FQuery: string;
    FMatches: array of TTextMatches;
    FMatched: array of Boolean;
    FCurrentPage: LongInt;
    FCurrentIndex: LongInt;
    { A search under way. }
    FForward: Boolean;
    FNextPage: LongInt;
    FPagesLeft: LongInt;
    FStartIndex: LongInt;
    procedure SetQuery(const Value: string);
    function LookInPage(Page: LongInt; First: Boolean): Boolean;
  public
    constructor Create(Document: TPdfDocument; Fonts: TPdfFontCache);
    destructor Destroy; override;
    { The page's text, read now if need be (nil if it cannot be read). }
    function TextOf(PageIndex: LongInt): TPdfPageText;
    { The page's matches of the query (none when it is empty). }
    function MatchesOf(PageIndex: LongInt): TTextMatches;
    { Whether the page's matches are known without reading anything. }
    function MatchesKnown(PageIndex: LongInt): Boolean;
    { Starts looking for the next (previous) match from the current one,
      or from page FromPage when there is none. }
    function StartSearch(Forward: Boolean; FromPage: LongInt; Budget: QWord): TSearchOutcome;
    function Resume(Budget: QWord): TSearchOutcome;
    { Every match counted so far in the pages read. }
    function KnownMatchCount: LongInt;
    procedure ForgetCurrent;
    property Query: string read FQuery write SetQuery;
    property CurrentPage: LongInt read FCurrentPage;
    property CurrentIndex: LongInt read FCurrentIndex;
  end;

implementation

constructor TDocumentTexts.Create(Document: TPdfDocument; Fonts: TPdfFontCache);
begin
  inherited Create;
  FDocument := Document;
  FFonts := Fonts;
  SetLength(FTexts, Document.PageCount);
  SetLength(FRead, Document.PageCount);
  SetLength(FMatches, Document.PageCount);
  SetLength(FMatched, Document.PageCount);
  FCurrentPage := -1;
  FCurrentIndex := -1;
end;

destructor TDocumentTexts.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to High(FTexts) do
    FTexts[Index].Free;
  inherited Destroy;
end;

function TDocumentTexts.TextOf(PageIndex: LongInt): TPdfPageText;
var
  Page: TPdfPage;
begin
  if (PageIndex < 0) or (PageIndex > High(FTexts)) then
    Exit(nil);
  if not FRead[PageIndex] then
  begin
    FRead[PageIndex] := True;
    try
      Page := FDocument.Pages[PageIndex];
      if Page <> nil then
        FTexts[PageIndex] := ExtractPageText(FDocument, Page, FFonts);
    except
      on Exception do
        FreeAndNil(FTexts[PageIndex]);
    end;
  end;
  Result := FTexts[PageIndex];
end;

procedure TDocumentTexts.SetQuery(const Value: string);
var
  Index: LongInt;
begin
  if Value = FQuery then
    Exit;
  FQuery := Value;
  for Index := 0 to High(FMatched) do
  begin
    FMatched[Index] := False;
    FMatches[Index] := nil;
  end;
  ForgetCurrent;
end;

procedure TDocumentTexts.ForgetCurrent;
begin
  FCurrentPage := -1;
  FCurrentIndex := -1;
  FPagesLeft := 0;
end;

function TDocumentTexts.MatchesKnown(PageIndex: LongInt): Boolean;
begin
  Result := (PageIndex >= 0) and (PageIndex <= High(FMatched)) and (FMatched[PageIndex] or (FQuery = ''));
end;

function TDocumentTexts.MatchesOf(PageIndex: LongInt): TTextMatches;
var
  Text: TPdfPageText;
begin
  Result := nil;
  if (FQuery = '') or (PageIndex < 0) or (PageIndex > High(FMatched)) then
    Exit;
  if not FMatched[PageIndex] then
  begin
    FMatched[PageIndex] := True;
    Text := TextOf(PageIndex);
    if Text <> nil then
      try
        FMatches[PageIndex] := Text.Find(FQuery, False);
      except
        on Exception do
          FMatches[PageIndex] := nil;
      end;
  end;
  Result := FMatches[PageIndex];
end;

function TDocumentTexts.KnownMatchCount: LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(FMatched) do
    if FMatched[Index] then
      Inc(Result, Length(FMatches[Index]));
end;

{ Looks for the next (previous) match in Page; First: the first page of
  the search, which starts after (before) FStartIndex. }
function TDocumentTexts.LookInPage(Page: LongInt; First: Boolean): Boolean;
var
  Matches: TTextMatches;
  Index: LongInt;
begin
  Result := False;
  Matches := MatchesOf(Page);
  if Length(Matches) = 0 then
    Exit;
  if FForward then
  begin
    Index := 0;
    if First then
      Index := FStartIndex + 1;
    if Index <= High(Matches) then
    begin
      FCurrentPage := Page;
      FCurrentIndex := Index;
      Exit(True);
    end;
  end
  else
  begin
    Index := High(Matches);
    if First and (FStartIndex - 1 < Index) then
      Index := FStartIndex - 1;
    if Index >= 0 then
    begin
      FCurrentPage := Page;
      FCurrentIndex := Index;
      Exit(True);
    end;
  end;
end;

function TDocumentTexts.StartSearch(Forward: Boolean; FromPage: LongInt; Budget: QWord): TSearchOutcome;
var
  Count: LongInt;
begin
  Count := Length(FTexts);
  if (FQuery = '') or (Count = 0) then
    Exit(SearchNotFound);
  FForward := Forward;
  if FCurrentPage >= 0 then
  begin
    FNextPage := FCurrentPage;
    FStartIndex := FCurrentIndex;
  end
  else
  begin
    if FromPage < 0 then
      FromPage := 0;
    if FromPage >= Count then
      FromPage := Count - 1;
    FNextPage := FromPage;
    if Forward then
      FStartIndex := -1
    else
      FStartIndex := High(LongInt);
  end;
  { Every page once, and the first page again for what lies before
    (after) the start in it. }
  FPagesLeft := Count + 1;
  Result := Resume(Budget);
end;

function TDocumentTexts.Resume(Budget: QWord): TSearchOutcome;
var
  Started: QWord;
  Count: LongInt;
  First: Boolean;
begin
  Count := Length(FTexts);
  Started := GetTickCount64;
  while FPagesLeft > 0 do
  begin
    First := FPagesLeft = Count + 1;
    Dec(FPagesLeft);
    if LookInPage(FNextPage, First) then
    begin
      FPagesLeft := 0;
      Exit(SearchFound);
    end;
    if FForward then
      FNextPage := (FNextPage + 1) mod Count
    else
      FNextPage := (FNextPage - 1 + Count) mod Count;
    if (FPagesLeft > 0) and (GetTickCount64 - Started >= Budget) then
      Exit(SearchPending);
  end;
  Result := SearchNotFound;
end;

end.
