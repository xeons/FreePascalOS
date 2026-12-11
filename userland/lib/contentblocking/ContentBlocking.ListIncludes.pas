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

  The behaviour follows uBlock Origin (https://github.com/gorhill/uBlock,
  src/js/assets.js: "!#include"), Copyright (C) 2014-present Raymond
  Hill, under the GNU General Public License version 3.
}

{
  A filter list's "!#include file" lines, replaced by the files they
  name, as uBO does: only files of the list's own host, relative names
  taken from the list's address, at most three levels deep; a file that
  cannot be had is left out.
}
unit ContentBlocking.ListIncludes;

{$mode objfpc}
{$H+}

interface

type
  { A file's text (False with Error when it cannot be had). }
  TFetchText = function(const Url: string; out Text: string; out Error: string): Boolean of object;

function ResolveIncludes(const Url, Text: string; Fetch: TFetchText; Depth: Integer = 0): string;

implementation

uses
  SysUtils,
  Classes,
  Url.Records,
  Url.Parser;

const
  MaximumIncludeDepth = 3;

function HostOf(const Url: string): string;
var
  Parsed: TUrlRecord;
begin
  Result := '';
  if ParseUrl(Url, Parsed) then
    Result := SerializeHost(Parsed.Host);
end;

function ResolveIncludes(const Url, Text: string; Fetch: TFetchText; Depth: Integer): string;
var
  Lines: TStringList;
  Index: Integer;
  Line, Name, Included, IncludedText, Error: string;
  Base, Target: TUrlRecord;
begin
  if Pos('!#include ', Text) = 0 then
    Exit(Text);
  Result := '';
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    ParseUrl(Url, Base);
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Lines[Index];
      if Copy(Line, 1, 10) <> '!#include ' then
      begin
        Result := Result + Line + #10;
        Continue;
      end;
      Name := Trim(Copy(Line, 11, Length(Line)));
      { Only files of the list's own host, as uBO allows. }
      if (Depth >= MaximumIncludeDepth) or not ParseUrl(Name, Base, Target) or
         (SerializeHost(Target.Host) <> HostOf(Url)) then
        Continue;
      Included := SerializeUrl(Target);
      if Fetch(Included, IncludedText, Error) then
        Result := Result + ResolveIncludes(Included, IncludedText, Fetch, Depth + 1) + #10;
    end;
  finally
    Lines.Free;
  end;
end;

end.
