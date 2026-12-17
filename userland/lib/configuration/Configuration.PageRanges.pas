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
  The pages a print asks for, as the print dialog's Pages box takes
  them: page numbers and ranges separated by commas, "1-3, 5, 8-"; a
  range open at its end goes on to the last page. And the order pages
  are printed in for several copies: collated (1 2 3, 1 2 3) or not
  (1 1, 2 2, 3 3).

  No files or windows here, so the host checks it (tools/SettingsTest, SettingsTest.Printing).
}
unit Configuration.PageRanges;

{$mode objfpc}
{$H+}

interface

type
  TPageRange = record
    First: LongInt;
    { 0: to the last page. }
    Last: LongInt;
  end;
  TPageRanges = array of TPageRange;
  TPageNumbers = array of LongInt;

const
  { The print dialog's message for a Pages box it cannot read. }
  PageRangesHelp = 'Enter page numbers and/or page ranges separated by commas. For example, 1,3,5-12';

{ Text's ranges; False (and nil) if it is not a list of them: empty, a
  page 0, a range going backwards, anything but digits, '-', ',' and
  spaces. }
function ParsePageRanges(const Text: string; out Ranges: TPageRanges): Boolean;
{ Ranges as the Pages box shows them: "1-3,5,8-". }
function PageRangesText(const Ranges: TPageRanges): string;
{ Whether page Number is in Ranges (nil: every page). }
function PageInRanges(const Ranges: TPageRanges; Number: LongInt): Boolean;
{ The pages of a document of PageCount pages that Ranges asks for, in
  their order and each once (nil Ranges: all of them). }
function PagesInRanges(const Ranges: TPageRanges; PageCount: LongInt): TPageNumbers;
{ The order of the pages printed: Pages Copies times, each copy whole
  (Collate) or each page Copies times over. }
function PrintedPageOrder(const Pages: TPageNumbers; Copies: LongInt; Collate: Boolean): TPageNumbers;

implementation

uses
  SysUtils;

function ParseNumber(const Text: string; out Value: LongInt): Boolean;
begin
  Result := (Text <> '') and TryStrToInt(Text, Value) and (Value > 0);
end;

function ParsePart(const Part: string; out Range: TPageRange): Boolean;
var
  Dash: LongInt;
  FirstText, LastText: string;
begin
  Dash := Pos('-', Part);
  if Dash = 0 then
  begin
    Result := ParseNumber(Trim(Part), Range.First);
    Range.Last := Range.First;
    Exit;
  end;
  FirstText := Trim(Copy(Part, 1, Dash - 1));
  LastText := Trim(Copy(Part, Dash + 1, MaxInt));
  Result := ParseNumber(FirstText, Range.First);
  if not Result then
    Exit;
  if LastText = '' then
    Range.Last := 0
  else
    Result := ParseNumber(LastText, Range.Last) and (Range.Last >= Range.First);
end;

function ParsePageRanges(const Text: string; out Ranges: TPageRanges): Boolean;
var
  Parts: TStringArray;
  Index: LongInt;
  Character: Char;
begin
  Ranges := nil;
  Result := False;
  if Trim(Text) = '' then
    Exit;
  for Character in Text do
    if not (Character in ['0'..'9', '-', ',', ' ']) then
      Exit;
  Parts := Text.Split([',']);
  SetLength(Ranges, Length(Parts));
  for Index := 0 to High(Parts) do
    if not ParsePart(Parts[Index], Ranges[Index]) then
    begin
      Ranges := nil;
      Exit;
    end;
  Result := True;
end;

function PageRangesText(const Ranges: TPageRanges): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Ranges) do
  begin
    if Result <> '' then
      Result := Result + ',';
    Result := Result + IntToStr(Ranges[Index].First);
    if Ranges[Index].Last = 0 then
      Result := Result + '-'
    else if Ranges[Index].Last <> Ranges[Index].First then
      Result := Result + '-' + IntToStr(Ranges[Index].Last);
  end;
end;

function PageInRanges(const Ranges: TPageRanges; Number: LongInt): Boolean;
var
  Index: LongInt;
begin
  if Ranges = nil then
    Exit(Number > 0);
  for Index := 0 to High(Ranges) do
    if (Number >= Ranges[Index].First) and ((Ranges[Index].Last = 0) or (Number <= Ranges[Index].Last)) then
      Exit(True);
  Result := False;
end;

function PagesInRanges(const Ranges: TPageRanges; PageCount: LongInt): TPageNumbers;
var
  Number: LongInt;
  Count: LongInt;
begin
  Result := nil;
  SetLength(Result, PageCount);
  Count := 0;
  for Number := 1 to PageCount do
    if PageInRanges(Ranges, Number) then
    begin
      Result[Count] := Number;
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

function PrintedPageOrder(const Pages: TPageNumbers; Copies: LongInt; Collate: Boolean): TPageNumbers;
var
  Copy, Index, Count: LongInt;
begin
  Result := nil;
  if Copies < 1 then
    Copies := 1;
  SetLength(Result, Length(Pages) * Copies);
  Count := 0;
  if Collate then
    for Copy := 1 to Copies do
      for Index := 0 to High(Pages) do
      begin
        Result[Count] := Pages[Index];
        Inc(Count);
      end
  else
    for Index := 0 to High(Pages) do
      for Copy := 1 to Copies do
      begin
        Result[Count] := Pages[Index];
        Inc(Count);
      end;
end;

end.
