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
  A list's "!#include" lines (ContentBlocking.ListIncludes) against a
  table of files instead of the network: relative and absolute names of
  the list's own host, another host refused, files that fail left out,
  nesting at most three deep.
}
unit ContentBlockingTest.Includes;

{$mode objfpc}
{$H+}

interface

procedure RunIncludeTests;

implementation

uses
  SysUtils,
  TestChecks,
  ContentBlocking.ListIncludes;

type
  TFileTable = class
  public
    Names, Texts: array of string;
    Asked: string;
    procedure Put(const Url, Text: string);
    function Fetch(const Url: string; out Text: string; out Error: string): Boolean;
  end;

procedure TFileTable.Put(const Url, Text: string);
begin
  Insert(Url, Names, Length(Names));
  Insert(Text, Texts, Length(Texts));
end;

function TFileTable.Fetch(const Url: string; out Text: string; out Error: string): Boolean;
var
  Index: Integer;
begin
  Asked := Asked + Url + ' ';
  Text := '';
  Error := 'not found';
  for Index := 0 to High(Names) do
    if Names[Index] = Url then
    begin
      Text := Texts[Index];
      Error := '';
      Exit(True);
    end;
  Result := False;
end;

procedure RunIncludeTests;
var
  Files: TFileTable;
  Resolved: string;
begin
  Files := TFileTable.Create;
  try
    Files.Put('https://lists.example/filters/part.txt', '||part.example^');
    Files.Put('https://lists.example/other.txt', '||other.example^'#10'!#include filters/part.txt');
    Files.Put('https://elsewhere.example/evil.txt', '||evil.example^');
    Files.Put('https://lists.example/deep1.txt', '||one^'#10'!#include deep2.txt');
    Files.Put('https://lists.example/deep2.txt', '||two^'#10'!#include deep3.txt');
    Files.Put('https://lists.example/deep3.txt', '||three^'#10'!#include deep4.txt');
    Files.Put('https://lists.example/deep4.txt', '||four^');

    Check(ResolveIncludes('https://lists.example/filters/main.txt', '||main^', @Files.Fetch) = '||main^',
      'includes: a list without any is left as it is');
    Resolved := ResolveIncludes('https://lists.example/filters/main.txt',
      '||main^'#10'!#include part.txt'#10'||after^', @Files.Fetch);
    Check(Pos('||part.example^', Resolved) > 0, 'includes: a relative name is put in place');
    Check((Pos('||main^', Resolved) > 0) and (Pos('||after^', Resolved) > Pos('||part.example^', Resolved)),
      'includes: in its place among the lines');
    Check(Pos('!#include', Resolved) = 0, 'includes: the directive itself goes');

    Resolved := ResolveIncludes('https://lists.example/filters/main.txt',
      '!#include https://lists.example/other.txt', @Files.Fetch);
    Check((Pos('||other.example^', Resolved) > 0) and (Pos('||part.example^', Resolved) > 0),
      'includes: an absolute name of the same host, and its own include');

    Files.Asked := '';
    Resolved := ResolveIncludes('https://lists.example/filters/main.txt',
      '||main^'#10'!#include https://elsewhere.example/evil.txt', @Files.Fetch);
    Check((Pos('||evil.example^', Resolved) = 0) and (Files.Asked = ''),
      'includes: another host is refused without asking');

    Resolved := ResolveIncludes('https://lists.example/filters/main.txt',
      '||main^'#10'!#include missing.txt'#10'||after^', @Files.Fetch);
    Check((Pos('||after^', Resolved) > 0) and (Pos('missing', Resolved) = 0),
      'includes: a file that cannot be had is left out');

    Resolved := ResolveIncludes('https://lists.example/main.txt', '!#include deep1.txt', @Files.Fetch);
    Check((Pos('||three^', Resolved) > 0) and (Pos('||four^', Resolved) = 0),
      'includes: three levels deep at most');
  finally
    Files.Free;
  end;
end;

end.
