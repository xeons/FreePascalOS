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
  TXmlNameMap: names to objects, in a hash table with open addressing.
  The DTD's declarations, the IDs of a document and the attributes of
  a start tag with many of them are looked up through it, so that a
  hostile document with a hundred thousand declarations or attributes
  costs linear time, not quadratic. Keys are any strings (no length
  limit, unlike TFPHashList's short strings); the map never owns the
  objects.
}
unit Xml.NameMaps;

{$mode objfpc}
{$H+}

interface

type
  TXmlNameMap = class
  private
    FKeys: array of string;
    FValues: array of TObject;
    FUsed: array of Boolean;
    FCount: Integer;
    function FindSlot(const Key: string): Integer;
    procedure Grow;
  public
    constructor Create;
    { False when Key was there already (its value is kept). }
    function Add(const Key: string; Value: TObject): Boolean;
    { Sets or replaces. }
    procedure Put(const Key: string; Value: TObject);
    function Find(const Key: string): TObject;
    function Contains(const Key: string): Boolean;
    procedure Clear;
    property Count: Integer read FCount;
  end;

function HashXmlName(const Key: string): LongWord;

implementation

{$push}{$R-}{$Q-}
function HashXmlName(const Key: string): LongWord;
var
  Index: Integer;
begin
  { FNV-1a. }
  Result := 2166136261;
  for Index := 1 to Length(Key) do
    Result := (Result xor Ord(Key[Index])) * 16777619;
end;
{$pop}

constructor TXmlNameMap.Create;
begin
  inherited Create;
  SetLength(FKeys, 16);
  SetLength(FValues, 16);
  SetLength(FUsed, 16);
end;

function TXmlNameMap.FindSlot(const Key: string): Integer;
var
  Mask: LongWord;
begin
  Mask := LongWord(Length(FKeys) - 1);
  Result := Integer(HashXmlName(Key) and Mask);
  while FUsed[Result] and (FKeys[Result] <> Key) do
    Result := Integer((LongWord(Result) + 1) and Mask);
end;

procedure TXmlNameMap.Grow;
var
  OldKeys: array of string;
  OldValues: array of TObject;
  OldUsed: array of Boolean;
  Index, Slot: Integer;
begin
  OldKeys := FKeys;
  OldValues := FValues;
  OldUsed := FUsed;
  FKeys := nil;
  FValues := nil;
  FUsed := nil;
  SetLength(FKeys, Length(OldKeys) * 2);
  SetLength(FValues, Length(OldKeys) * 2);
  SetLength(FUsed, Length(OldKeys) * 2);
  for Index := 0 to High(OldKeys) do
    if OldUsed[Index] then
    begin
      Slot := FindSlot(OldKeys[Index]);
      FUsed[Slot] := True;
      FKeys[Slot] := OldKeys[Index];
      FValues[Slot] := OldValues[Index];
    end;
end;

function TXmlNameMap.Add(const Key: string; Value: TObject): Boolean;
var
  Slot: Integer;
begin
  if (FCount + 1) * 2 > Length(FKeys) then
    Grow;
  Slot := FindSlot(Key);
  if FUsed[Slot] then
    Exit(False);
  FUsed[Slot] := True;
  FKeys[Slot] := Key;
  FValues[Slot] := Value;
  Inc(FCount);
  Result := True;
end;

procedure TXmlNameMap.Put(const Key: string; Value: TObject);
var
  Slot: Integer;
begin
  if not Add(Key, Value) then
  begin
    Slot := FindSlot(Key);
    FValues[Slot] := Value;
  end;
end;

function TXmlNameMap.Find(const Key: string): TObject;
var
  Slot: Integer;
begin
  Slot := FindSlot(Key);
  if FUsed[Slot] then
    Result := FValues[Slot]
  else
    Result := nil;
end;

function TXmlNameMap.Contains(const Key: string): Boolean;
begin
  Result := FUsed[FindSlot(Key)];
end;

procedure TXmlNameMap.Clear;
begin
  FKeys := nil;
  FValues := nil;
  FUsed := nil;
  SetLength(FKeys, 16);
  SetLength(FValues, 16);
  SetLength(FUsed, 16);
  FCount := 0;
end;

end.
