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
  The text of a printed page's header and footer, with codes for what
  changes from page to page, as XP's Notepad and web browser take them:

    &f  the file's name            &w  the window's (document's) title
    &u  the page's address         &p  the page's number
    &P  the number of pages        &d  the date (2026-12-16)
    &D  the long date (Wednesday, 16 December 2026)
    &t  the time (3:05 PM)         &T  the time on a 24-hour clock (15:05)
    &l  what follows goes left     &c  ... in the centre
    &r  ... on the right           &b  as the browser has it: one &b
                                       puts what follows on the right;
                                       two make the middle part centred
    &&  an ampersand

  So Notepad's "&f" is the file's name in the centre (its default place)
  and "Page &p" the page's number; the browser's "&w&bPage &p of &P" is
  the title at the left and "Page 1 of 3" on the right. An unknown code
  is printed as it is. No files or windows here, so the host checks it
  (tools/SettingsTest, SettingsTest.Printing).
}
unit Configuration.PageHeaders;

{$mode objfpc}
{$H+}

interface

type
  THeaderPlace = (PlaceLeft, PlaceCentre, PlaceRight);

  { What the codes stand for on a page. }
  TPageHeaderValues = record
    FileName: string;
    Title: string;
    Url: string;
    PageNumber: LongInt;
    PageCount: LongInt;
    { Local time. }
    When: TDateTime;
  end;

  { A header or footer as printed: the text of each place. }
  TPageHeaderText = array[THeaderPlace] of string;

const
  { What the Page Setup dialog says about the codes. }
  PageHeaderCodesHelp = '&f file name, &w title, &u address, &p page, &P pages, &d date, &D long date, ' +
    '&t time, &T 24-hour time, &l left, &c centre, &r right, &b next place, && ampersand';

function MakePageHeaderValues(const FileName, Title, Url: string; PageNumber, PageCount: LongInt;
  When: TDateTime): TPageHeaderValues;
{ Text with its codes replaced, split into its places; text before any
  place code goes to DefaultPlace. }
function ExpandPageHeader(const Text: string; constref Values: TPageHeaderValues;
  DefaultPlace: THeaderPlace = PlaceCentre): TPageHeaderText;
{ Whether the expanded text is empty in every place. }
function PageHeaderIsEmpty(constref Header: TPageHeaderText): Boolean;

implementation

uses
  SysUtils;

function MakePageHeaderValues(const FileName, Title, Url: string; PageNumber, PageCount: LongInt;
  When: TDateTime): TPageHeaderValues;
begin
  Result.FileName := FileName;
  Result.Title := Title;
  Result.Url := Url;
  Result.PageNumber := PageNumber;
  Result.PageCount := PageCount;
  Result.When := When;
end;

function CodeText(Code: Char; constref Values: TPageHeaderValues; out Text: string): Boolean;
begin
  Result := True;
  case Code of
    'f': Text := Values.FileName;
    'w': Text := Values.Title;
    'u': Text := Values.Url;
    'p': Text := IntToStr(Values.PageNumber);
    'P': Text := IntToStr(Values.PageCount);
    'd': Text := FormatDateTime('yyyy-mm-dd', Values.When);
    'D': Text := FormatDateTime('dddd, d mmmm yyyy', Values.When);
    't': Text := FormatDateTime('h:nn AM/PM', Values.When);
    'T': Text := FormatDateTime('hh:nn', Values.When);
    '&': Text := '&';
  else
    Result := False;
  end;
end;

{ How many &b codes Text has (an "&&" is no code). }
function SeparatorCount(const Text: string): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  Index := 1;
  while Index < Length(Text) do
    if Text[Index] = '&' then
    begin
      if Text[Index + 1] in ['b', 'B'] then
        Inc(Result);
      Inc(Index, 2);
    end
    else
      Inc(Index);
end;

function ExpandPageHeader(const Text: string; constref Values: TPageHeaderValues;
  DefaultPlace: THeaderPlace): TPageHeaderText;
var
  OneSeparator: Boolean;
  Place: THeaderPlace;
  Index: LongInt;
  Code: Char;
  Expanded: string;
begin
  for Place := Low(THeaderPlace) to High(THeaderPlace) do
    Result[Place] := '';
  Place := DefaultPlace;
  OneSeparator := SeparatorCount(Text) = 1;
  Index := 1;
  while Index <= Length(Text) do
  begin
    if (Text[Index] <> '&') or (Index = Length(Text)) then
    begin
      Result[Place] := Result[Place] + Text[Index];
      Inc(Index);
      Continue;
    end;
    Code := Text[Index + 1];
    Inc(Index, 2);
    case Code of
      'l', 'L': Place := PlaceLeft;
      'c', 'C': Place := PlaceCentre;
      'r', 'R': Place := PlaceRight;
      'b', 'B':
        if (Place = PlaceLeft) and not OneSeparator then
          Place := PlaceCentre
        else
          Place := PlaceRight;
    else
      if CodeText(Code, Values, Expanded) then
        Result[Place] := Result[Place] + Expanded
      else
        Result[Place] := Result[Place] + '&' + Code;
    end;
  end;
end;

function PageHeaderIsEmpty(constref Header: TPageHeaderText): Boolean;
var
  Place: THeaderPlace;
begin
  Result := True;
  for Place := Low(THeaderPlace) to High(THeaderPlace) do
    if Trim(Header[Place]) <> '' then
      Exit(False);
end;

end.
