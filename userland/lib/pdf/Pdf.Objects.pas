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
  PDF objects (ISO 32000-1, 7.3): null, booleans, numbers, strings,
  names, arrays, dictionaries, streams and references to indirect
  objects.

  One class holds every kind; Kind says which fields mean something. An
  array or dictionary owns its items: freeing it frees them. A
  dictionary keeps its keys in the order read and is searched linearly
  (real dictionaries are small); a key given twice keeps the last value.
  A stream is a dictionary with data: where it lies in the file
  (StreamOffset, StreamLength) or bytes of its own (StreamBytes: inline
  images, objects made in memory), and the object number it came from,
  which decryption needs.

  Names are kept decoded (#xx escapes resolved), without the slash.
  Strings are bytes (RawByteString); Pdf.TextStrings turns text strings
  into UTF-8.
}
unit Pdf.Objects;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TPdfObjectKind = (PdfNull, PdfBoolean, PdfNumber, PdfString, PdfName, PdfArray, PdfDictionary, PdfStream,
    PdfReference);

  TPdfObject = class
  private
    FItems: array of TPdfObject;
    FKeys: array of string;
    FCount: LongInt;
    function GetItem(Index: LongInt): TPdfObject;
    function GetKey(Index: LongInt): string;
    procedure Grow;
  public
    Kind: TPdfObjectKind;
    BooleanValue: Boolean;
    NumberValue: Double;
    IsInteger: Boolean;
    { A string's bytes, or a name without its slash. }
    Text: RawByteString;
    { A string written in hexadecimal (<...>). }
    IsHexString: Boolean;
    ReferenceNumber: LongInt;
    ReferenceGeneration: LongInt;
    { Streams: the data's place in the file, or bytes of its own. }
    StreamOffset: Int64;
    StreamLength: Int64;
    StreamBytes: TBytes;
    HasOwnBytes: Boolean;
    { The indirect object a stream (or any object) was read as; 0 if none
      or if it came from an object stream (not encrypted on its own). }
    ObjectNumber: LongInt;
    ObjectGeneration: LongInt;
    constructor Create(ObjectKind: TPdfObjectKind);
    destructor Destroy; override;
    { Arrays. }
    procedure Add(Item: TPdfObject);
    { Dictionaries (and streams): sets Key, freeing a value it had. }
    procedure SetValue(const Key: string; Value: TPdfObject);
    { The value of Key as it is (perhaps a reference); nil if absent. }
    function Find(const Key: string): TPdfObject;
    function Has(const Key: string): Boolean;
    { Takes the value of Key out without freeing it. }
    function Extract(const Key: string): TPdfObject;
    { Items of an array, values of a dictionary. }
    property Count: LongInt read FCount;
    property Items[Index: LongInt]: TPdfObject read GetItem; default;
    property Keys[Index: LongInt]: string read GetKey;
    function IsDictionaryLike: Boolean; inline;
    function IsNumber: Boolean; inline;
    function IsName(const Name: string): Boolean; inline;
    function IntegerValue: Int64;
    { A deep copy (streams keep their place in the file). }
    function Clone: TPdfObject;
  end;

function MakeNull: TPdfObject;
function MakeBoolean(Value: Boolean): TPdfObject;
function MakeInteger(Value: Int64): TPdfObject;
function MakeReal(Value: Double): TPdfObject;
function MakeName(const Name: string): TPdfObject;
function MakeString(const Bytes: RawByteString): TPdfObject;
function MakeReference(Number, Generation: LongInt): TPdfObject;

implementation

constructor TPdfObject.Create(ObjectKind: TPdfObjectKind);
begin
  inherited Create;
  Kind := ObjectKind;
end;

destructor TPdfObject.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FCount - 1 do
    FItems[Index].Free;
  inherited Destroy;
end;

function TPdfObject.GetItem(Index: LongInt): TPdfObject;
begin
  if (Index >= 0) and (Index < FCount) then
    Result := FItems[Index]
  else
    Result := nil;
end;

function TPdfObject.GetKey(Index: LongInt): string;
begin
  if (Index >= 0) and (Index < FCount) and (Index < Length(FKeys)) then
    Result := FKeys[Index]
  else
    Result := '';
end;

procedure TPdfObject.Grow;
var
  NewSize: LongInt;
begin
  if FCount < Length(FItems) then
    Exit;
  NewSize := Length(FItems) * 2;
  if NewSize < 4 then
    NewSize := 4;
  SetLength(FItems, NewSize);
  if Kind in [PdfDictionary, PdfStream] then
    SetLength(FKeys, NewSize);
end;

procedure TPdfObject.Add(Item: TPdfObject);
begin
  if Item = nil then
    Item := MakeNull;
  Grow;
  FItems[FCount] := Item;
  Inc(FCount);
end;

procedure TPdfObject.SetValue(const Key: string; Value: TPdfObject);
var
  Index: LongInt;
begin
  if Value = nil then
    Value := MakeNull;
  for Index := 0 to FCount - 1 do
    if FKeys[Index] = Key then
    begin
      if FItems[Index] <> Value then
        FItems[Index].Free;
      FItems[Index] := Value;
      Exit;
    end;
  Grow;
  FItems[FCount] := Value;
  FKeys[FCount] := Key;
  Inc(FCount);
end;

function TPdfObject.Find(const Key: string): TPdfObject;
var
  Index: LongInt;
begin
  Result := nil;
  if not (Kind in [PdfDictionary, PdfStream]) then
    Exit;
  for Index := 0 to FCount - 1 do
    if FKeys[Index] = Key then
      Exit(FItems[Index]);
end;

function TPdfObject.Has(const Key: string): Boolean;
begin
  Result := Find(Key) <> nil;
end;

function TPdfObject.Extract(const Key: string): TPdfObject;
var
  Index, Later: LongInt;
begin
  Result := nil;
  if not (Kind in [PdfDictionary, PdfStream]) then
    Exit;
  for Index := 0 to FCount - 1 do
    if FKeys[Index] = Key then
    begin
      Result := FItems[Index];
      for Later := Index to FCount - 2 do
      begin
        FItems[Later] := FItems[Later + 1];
        FKeys[Later] := FKeys[Later + 1];
      end;
      Dec(FCount);
      Exit;
    end;
end;

function TPdfObject.IsDictionaryLike: Boolean;
begin
  Result := Kind in [PdfDictionary, PdfStream];
end;

function TPdfObject.IsNumber: Boolean;
begin
  Result := Kind = PdfNumber;
end;

function TPdfObject.IsName(const Name: string): Boolean;
begin
  Result := (Kind = PdfName) and (Text = Name);
end;

function TPdfObject.IntegerValue: Int64;
begin
  if Kind <> PdfNumber then
    Exit(0);
  if NumberValue > 9.0e18 then
    Result := High(Int64) div 2
  else if NumberValue < -9.0e18 then
    Result := -(High(Int64) div 2)
  else
    Result := Trunc(NumberValue);
end;

function TPdfObject.Clone: TPdfObject;
var
  Index: LongInt;
begin
  Result := TPdfObject.Create(Kind);
  Result.BooleanValue := BooleanValue;
  Result.NumberValue := NumberValue;
  Result.IsInteger := IsInteger;
  Result.Text := Text;
  Result.IsHexString := IsHexString;
  Result.ReferenceNumber := ReferenceNumber;
  Result.ReferenceGeneration := ReferenceGeneration;
  Result.StreamOffset := StreamOffset;
  Result.StreamLength := StreamLength;
  Result.StreamBytes := Copy(StreamBytes);
  Result.HasOwnBytes := HasOwnBytes;
  Result.ObjectNumber := ObjectNumber;
  Result.ObjectGeneration := ObjectGeneration;
  for Index := 0 to FCount - 1 do
    if Kind in [PdfDictionary, PdfStream] then
      Result.SetValue(FKeys[Index], FItems[Index].Clone)
    else
      Result.Add(FItems[Index].Clone);
end;

function MakeNull: TPdfObject;
begin
  Result := TPdfObject.Create(PdfNull);
end;

function MakeBoolean(Value: Boolean): TPdfObject;
begin
  Result := TPdfObject.Create(PdfBoolean);
  Result.BooleanValue := Value;
end;

function MakeInteger(Value: Int64): TPdfObject;
begin
  Result := TPdfObject.Create(PdfNumber);
  Result.NumberValue := Value;
  Result.IsInteger := True;
end;

function MakeReal(Value: Double): TPdfObject;
begin
  Result := TPdfObject.Create(PdfNumber);
  Result.NumberValue := Value;
end;

function MakeName(const Name: string): TPdfObject;
begin
  Result := TPdfObject.Create(PdfName);
  Result.Text := Name;
end;

function MakeString(const Bytes: RawByteString): TPdfObject;
begin
  Result := TPdfObject.Create(PdfString);
  Result.Text := Bytes;
end;

function MakeReference(Number, Generation: LongInt): TPdfObject;
begin
  Result := TPdfObject.Create(PdfReference);
  Result.ReferenceNumber := Number;
  Result.ReferenceGeneration := Generation;
end;

end.
