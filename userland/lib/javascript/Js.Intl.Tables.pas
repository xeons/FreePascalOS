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
  Lookups in the generated Intl tables (Js.IntlData.*): sorted arrays of
  "key=value" (or bare "key") strings, binary searched in place, so the
  tables need no setting up and are shared by every thread.
}
unit Js.Intl.Tables;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

{ The value of Key in a table sorted by the bytes of its keys. }
function FindTableValue(const Table: array of PChar; const Key: string; out Value: string): Boolean;
{ The same in a table sorted by the upper case of its keys, Key matched
  ignoring ASCII case; Name is the key as the table spells it. }
function FindTableValueIgnoringCase(const Table: array of PChar; const Key: string; out Name, Value: string): Boolean;
{ Whether a table of bare keys (sorted) holds Key. }
function TableHolds(const Table: array of PChar; const Key: string): Boolean;
{ The key and value of a table entry. }
procedure SplitEntry(Entry: PChar; out Key, Value: string);
{ The keys of the entries whose keys start with Prefix, without it. }
function TableKeysWithPrefix(const Table: array of PChar; const Prefix: string): TStringArray;

implementation

procedure SplitEntry(Entry: PChar; out Key, Value: string);
var
  Text: string;
  Split: Integer;
begin
  Text := Entry;
  Split := Pos('=', Text);
  if Split = 0 then
  begin
    Key := Text;
    Value := '';
  end
  else
  begin
    Key := Copy(Text, 1, Split - 1);
    Value := Copy(Text, Split + 1, MaxInt);
  end;
end;

{ Key against the key of Entry, as bytes: <0, 0 or >0. }
function CompareKey(const Key: string; Entry: PChar; IgnoreCase: Boolean): Integer;
var
  Index: Integer;
  A, B: Char;
begin
  Index := 1;
  while True do
  begin
    if (Entry^ = #0) or (Entry^ = '=') then
    begin
      if Index > Length(Key) then
        Exit(0);
      Exit(1);
    end;
    if Index > Length(Key) then
      Exit(-1);
    A := Key[Index];
    B := Entry^;
    if IgnoreCase then
    begin
      A := UpCase(A);
      B := UpCase(B);
    end;
    if A <> B then
      Exit(Ord(A) - Ord(B));
    Inc(Index);
    Inc(Entry);
  end;
end;

function SearchTable(const Table: array of PChar; const Key: string; IgnoreCase: Boolean): Integer;
var
  Low_, High_, Middle, Order: Integer;
begin
  Low_ := 0;
  High_ := High(Table);
  while Low_ <= High_ do
  begin
    Middle := (Low_ + High_) div 2;
    Order := CompareKey(Key, Table[Middle], IgnoreCase);
    if Order = 0 then
      Exit(Middle);
    if Order < 0 then
      High_ := Middle - 1
    else
      Low_ := Middle + 1;
  end;
  Result := -1;
end;

function FindTableValue(const Table: array of PChar; const Key: string; out Value: string): Boolean;
var
  Index: Integer;
  Name: string;
begin
  Value := '';
  Index := SearchTable(Table, Key, False);
  Result := Index >= 0;
  if Result then
    SplitEntry(Table[Index], Name, Value);
end;

function FindTableValueIgnoringCase(const Table: array of PChar; const Key: string; out Name, Value: string): Boolean;
var
  Index: Integer;
begin
  Name := '';
  Value := '';
  Index := SearchTable(Table, Key, True);
  Result := Index >= 0;
  if Result then
    SplitEntry(Table[Index], Name, Value);
end;

function TableHolds(const Table: array of PChar; const Key: string): Boolean;
begin
  Result := SearchTable(Table, Key, False) >= 0;
end;

{ The first entry whose key is not below Key. }
function LowerBound(const Table: array of PChar; const Key: string): Integer;
var
  Low_, High_, Middle: Integer;
begin
  Low_ := 0;
  High_ := Length(Table);
  while Low_ < High_ do
  begin
    Middle := (Low_ + High_) div 2;
    if CompareKey(Key, Table[Middle], False) > 0 then
      Low_ := Middle + 1
    else
      High_ := Middle;
  end;
  Result := Low_;
end;

function TableKeysWithPrefix(const Table: array of PChar; const Prefix: string): TStringArray;
var
  Index: Integer;
  Key, Value: string;
begin
  Result := nil;
  Index := LowerBound(Table, Prefix);
  while Index <= High(Table) do
  begin
    SplitEntry(Table[Index], Key, Value);
    if Copy(Key, 1, Length(Prefix)) <> Prefix then
      Break;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Copy(Key, Length(Prefix) + 1, MaxInt);
    Inc(Index);
  end;
end;

end.
