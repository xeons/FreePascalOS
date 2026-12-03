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
  Objects to and from JSON through RTTI, in the spirit of fpjson's
  streamer: an object's published properties become an object's
  members, by name. Integers, Int64 and QWord, floats, booleans,
  characters, every kind of string, enumerations (by name), sets (an
  array of names), TDateTime (ISO 8601 text), dynamic arrays of any of
  these (and of arrays and objects), and objects inside objects: other
  objects with published properties, TStrings (an array of strings)
  and TCollection (an array of its items).

  Reading fills the object that is there: members it has no property
  for are passed over, and a property the JSON does not name keeps its
  value. An object property that is nil is made when its class
  descends from TJsonSerializable (whose constructor is virtual), as
  are the objects of a dynamic array of such a class; the object they
  are set on owns them then, as its setter decides. Records cannot be
  mapped: Free Pascal 3.2 keeps no names for their fields.
}
unit Json.ObjectMapping;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  TypInfo,
  Json.Errors,
  Json.Options,
  Json.Values;

type
  { A base for classes that reading may create. }
  TJsonSerializable = class(TPersistent)
  public
    constructor Create; virtual;
  end;

  TJsonSerializableClass = class of TJsonSerializable;

{ Instance's published properties as an object (a TStrings or a
  TCollection as an array); the caller owns the value. }
function ObjectToJson(Instance: TObject): TJsonValue;
function ObjectToJsonText(Instance: TObject; const Options: TJsonWriterOptions): string; overload;
function ObjectToJsonText(Instance: TObject): string; overload;
{ Source's members set on Instance's published properties;
  EJsonMappingError when a member's value does not fit its property. }
procedure JsonToObject(Source: TJsonValue; Instance: TObject);
procedure JsonTextToObject(const Text: string; Instance: TObject);

{ One value of the type TypeInfo describes, at Data, as JSON and back
  (as a dynamic array's elements are read and written). }
function DataToJson(TypeInfo: PTypeInfo; Data: Pointer): TJsonValue;
procedure JsonToData(Source: TJsonValue; TypeInfo: PTypeInfo; Data: Pointer);

implementation

uses
  Json.Numbers,
  Json.Parsing,
  Json.Serialization;

const
  { Objects inside objects deeper than this are taken for a cycle. }
  MostNestedObjects = 64;

type
  PObjectReference = ^TObject;

threadvar
  NestedObjects: Integer;

constructor TJsonSerializable.Create;
begin
  inherited Create;
end;

procedure MappingError(const Message: string; const Arguments: array of const);
begin
  raise EJsonMappingError.CreateFmt(Message, Arguments);
end;

{ Dates and times }

function DateTimeToJsonText(Value: TDateTime): string;
begin
  Result := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss"."zzz', Value);
end;

function TryEncodeDateAndTime(Year, Month, Day, Hour, Minute, Second, Millisecond: Word; out Value: TDateTime): Boolean;
var
  DatePart, TimePart: TDateTime;
begin
  Result := TryEncodeDate(Year, Month, Day, DatePart) and TryEncodeTime(Hour, Minute, Second, Millisecond, TimePart);
  if Result then
  begin
    if DatePart >= 0 then
      Value := DatePart + TimePart
    else
      Value := DatePart - TimePart;
  end;
end;

{ YYYY-MM-DD, then THH:MM, :SS and .fff as far as they go (a space for
  the T, a Z or an offset at the end are taken and ignored). }
function JsonTextToDateTime(const Text: string): TDateTime;
var
  Year, Month, Day, Hour, Minute, Second, Millisecond: Word;
  Position: Integer;

  function Digits(Count: Integer): Word;
  var
    Index: Integer;
  begin
    Result := 0;
    for Index := 1 to Count do
    begin
      if (Position > Length(Text)) or not (Text[Position] in ['0'..'9']) then
        MappingError('"%s" is not an ISO 8601 date', [Text]);
      Result := Result * 10 + Word(Ord(Text[Position]) - Ord('0'));
      Inc(Position);
    end;
  end;

  procedure Expect(Character: Char);
  begin
    if (Position > Length(Text)) or (Text[Position] <> Character) then
      MappingError('"%s" is not an ISO 8601 date', [Text]);
    Inc(Position);
  end;

begin
  Position := 1;
  Year := Digits(4);
  Expect('-');
  Month := Digits(2);
  Expect('-');
  Day := Digits(2);
  Hour := 0;
  Minute := 0;
  Second := 0;
  Millisecond := 0;
  if (Position <= Length(Text)) and (Text[Position] in ['T', 't', ' ']) then
  begin
    Inc(Position);
    Hour := Digits(2);
    Expect(':');
    Minute := Digits(2);
    if (Position <= Length(Text)) and (Text[Position] = ':') then
    begin
      Inc(Position);
      Second := Digits(2);
      if (Position <= Length(Text)) and (Text[Position] = '.') then
      begin
        Inc(Position);
        Millisecond := Digits(1) * 100;
        if (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) then
          Inc(Millisecond, Digits(1) * 10);
        if (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) then
          Inc(Millisecond, Digits(1));
        while (Position <= Length(Text)) and (Text[Position] in ['0'..'9']) do
          Inc(Position);
      end;
    end;
  end;
  if not TryEncodeDateAndTime(Year, Month, Day, Hour, Minute, Second, Millisecond, Result) then
    MappingError('"%s" is not a valid date', [Text]);
end;

{ Ordinals: integers, characters, booleans, enumerations, sets }

function OrdinalToJson(TypeInfo: PTypeInfo; Value: Int64): TJsonValue;
var
  Data: PTypeData;
  Names: TJsonArray;
  Element: Integer;
  ElementType: PTypeInfo;
begin
  Data := GetTypeData(TypeInfo);
  case TypeInfo^.Kind of
    tkBool:
      Result := TJsonBoolean.Create(Value <> 0);
    tkEnumeration:
      Result := TJsonString.Create(GetEnumName(TypeInfo, Value));
    tkChar:
      Result := TJsonString.Create(UTF8Encode(WideString(WideChar(Value and $FF))));
    tkWChar:
      Result := TJsonString.Create(UTF8Encode(WideString(WideChar(Value and $FFFF))));
    tkSet:
      begin
        ElementType := Data^.CompType;
        Names := TJsonArray.Create;
        for Element := GetTypeData(ElementType)^.MinValue to GetTypeData(ElementType)^.MaxValue do
          if (Element < 64) and (((Value shr Element) and 1) <> 0) then
            Names.Add(OrdinalToJson(ElementType, Element));
        Result := Names;
      end;
  else
    Result := TJsonNumber.CreateInteger(Value);
  end;
end;

function JsonToOrdinal(Source: TJsonValue; TypeInfo: PTypeInfo): Int64;
var
  Data: PTypeData;
  ElementType: PTypeInfo;
  Index: Integer;
  Element, Lowest, Highest: Int64;
  Text: WideString;
begin
  Data := GetTypeData(TypeInfo);
  case TypeInfo^.Kind of
    tkBool:
      begin
        if not Source.IsBoolean then
          MappingError('%s is not a boolean', [Source.ToJson]);
        Exit(Ord(Source.AsBoolean));
      end;
    tkEnumeration:
      begin
        if Source.IsString then
        begin
          Result := GetEnumValue(TypeInfo, Source.AsString);
          if Result < 0 then
            MappingError('"%s" is not a value of %s', [Source.AsString, TypeInfo^.Name]);
          Exit;
        end;
        if not Source.IsNumber then
          MappingError('%s is not a value of %s', [Source.ToJson, TypeInfo^.Name]);
        Result := Source.AsInt64;
      end;
    tkChar, tkWChar:
      begin
        if not Source.IsString then
          MappingError('%s is not a character', [Source.ToJson]);
        Text := UTF8Decode(Source.AsString);
        if Length(Text) <> 1 then
          MappingError('"%s" is not one character', [Source.AsString]);
        Result := Ord(Text[1]);
        if (TypeInfo^.Kind = tkChar) and (Result > 255) then
          MappingError('"%s" is not a one-byte character', [Source.AsString]);
        Exit;
      end;
    tkSet:
      begin
        if not Source.IsArray then
          MappingError('%s is not an array of the names of %s', [Source.ToJson, TypeInfo^.Name]);
        ElementType := Data^.CompType;
        Result := 0;
        for Index := 0 to TJsonArray(Source).Count - 1 do
        begin
          Element := JsonToOrdinal(TJsonArray(Source)[Index], ElementType);
          if (Element < 0) or (Element >= 32) then
            MappingError('a set of %s cannot be mapped (elements past 31)', [TypeInfo^.Name]);
          Result := Result or (Int64(1) shl Element);
        end;
        Exit;
      end;
  else
    begin
      if not Source.IsNumber then
        MappingError('%s is not an integer', [Source.ToJson]);
      try
        Result := Source.AsInt64;
      except
        on Error: EJsonValueError do
          MappingError('%s', [Error.Message]);
      end;
    end;
  end;
  { MinValue and MaxValue are LongInts: an unsigned 32-bit type keeps
    its bounds as their bit patterns. }
  if Data^.OrdType = otULong then
  begin
    Lowest := LongWord(Data^.MinValue);
    Highest := LongWord(Data^.MaxValue);
  end
  else
  begin
    Lowest := Data^.MinValue;
    Highest := Data^.MaxValue;
  end;
  if (Data^.OrdType in [otSByte, otUByte, otSWord, otUWord, otSLong, otULong]) and
    ((Result < Lowest) or (Result > Highest)) then
    MappingError('%d is outside the range of %s', [Result, TypeInfo^.Name]);
end;

{ Ordinal storage of each size }

function ReadOrdinal(TypeInfo: PTypeInfo; Data: Pointer): Int64;
begin
  case GetTypeData(TypeInfo)^.OrdType of
    otSByte: Result := PShortInt(Data)^;
    otUByte: Result := PByte(Data)^;
    otSWord: Result := PSmallInt(Data)^;
    otUWord: Result := PWord(Data)^;
    otSLong: Result := PLongInt(Data)^;
    otULong: Result := PLongWord(Data)^;
  else
    Result := PInt64(Data)^;
  end;
end;

procedure WriteOrdinal(TypeInfo: PTypeInfo; Data: Pointer; Value: Int64);
begin
  case GetTypeData(TypeInfo)^.OrdType of
    otSByte: PShortInt(Data)^ := ShortInt(Value);
    otUByte: PByte(Data)^ := Byte(Value);
    otSWord: PSmallInt(Data)^ := SmallInt(Value);
    otUWord: PWord(Data)^ := Word(Value);
    otSLong: PLongInt(Data)^ := LongInt(Value);
    otULong: PLongWord(Data)^ := LongWord(Value);
  else
    PInt64(Data)^ := Value;
  end;
end;

function IsDateTime(TypeInfo: PTypeInfo): Boolean;
begin
  Result := (TypeInfo = System.TypeInfo(TDateTime)) or (TypeInfo = System.TypeInfo(TDate)) or
    (TypeInfo = System.TypeInfo(TTime));
end;

function FloatToJson(TypeInfo: PTypeInfo; Value: Double): TJsonValue;
begin
  if IsDateTime(TypeInfo) then
    Result := TJsonString.Create(DateTimeToJsonText(Value))
  else
    Result := TJsonNumber.CreateFloat(Value);
end;

function JsonToFloat(Source: TJsonValue; TypeInfo: PTypeInfo): Double;
begin
  if IsDateTime(TypeInfo) and Source.IsString then
    Exit(JsonTextToDateTime(Source.AsString));
  if not Source.IsNumber then
    MappingError('%s is not a number', [Source.ToJson]);
  Result := Source.AsDouble;
end;

function ReadFloat(TypeInfo: PTypeInfo; Data: Pointer): Double;
begin
  case GetTypeData(TypeInfo)^.FloatType of
    ftSingle: Result := PSingle(Data)^;
    ftDouble: Result := PDouble(Data)^;
    ftExtended: Result := PExtended(Data)^;
    ftComp: Result := PComp(Data)^;
  else
    Result := PCurrency(Data)^;
  end;
end;

procedure WriteFloat(TypeInfo: PTypeInfo; Data: Pointer; Value: Double);
begin
  case GetTypeData(TypeInfo)^.FloatType of
    ftSingle: PSingle(Data)^ := Value;
    ftDouble: PDouble(Data)^ := Value;
    ftExtended: PExtended(Data)^ := Value;
    ftComp: PComp(Data)^ := Round(Value);
  else
    PCurrency(Data)^ := Value;
  end;
end;

function JsonToText(Source: TJsonValue): string;
begin
  if not Source.IsString then
    MappingError('%s is not a string', [Source.ToJson]);
  Result := Source.AsString;
end;

{ Objects }

function PublishedObjectToJson(Instance: TObject): TJsonObject; forward;
procedure JsonToPublishedObject(Source: TJsonObject; Instance: TObject); forward;

function ObjectValueToJson(Instance: TObject): TJsonValue;
var
  Index: Integer;
  Items: TJsonArray;
begin
  if Instance = nil then
    Exit(TJsonNull.Create);
  if NestedObjects >= MostNestedObjects then
    MappingError('objects nested deeper than %d (a cycle?)', [MostNestedObjects]);
  Inc(NestedObjects);
  try
    if Instance is TStrings then
    begin
      Items := TJsonArray.Create;
      for Index := 0 to TStrings(Instance).Count - 1 do
        Items.AddString(TStrings(Instance)[Index]);
      Result := Items;
    end
    else if Instance is TCollection then
    begin
      Items := TJsonArray.Create;
      try
        for Index := 0 to TCollection(Instance).Count - 1 do
          Items.Add(PublishedObjectToJson(TCollection(Instance).Items[Index]));
      except
        Items.Free;
        raise;
      end;
      Result := Items;
    end
    else
      Result := PublishedObjectToJson(Instance);
  finally
    Dec(NestedObjects);
  end;
end;

{ Source into an object that is there. }
procedure JsonToObjectValue(Source: TJsonValue; Instance: TObject);
var
  Index: Integer;
  Collection: TCollection;
begin
  if NestedObjects >= MostNestedObjects then
    MappingError('objects nested deeper than %d', [MostNestedObjects]);
  Inc(NestedObjects);
  try
    if Instance is TStrings then
    begin
      if not Source.IsArray then
        MappingError('%s is not an array of strings', [Source.ToJson]);
      TStrings(Instance).BeginUpdate;
      try
        TStrings(Instance).Clear;
        for Index := 0 to TJsonArray(Source).Count - 1 do
          TStrings(Instance).Add(JsonToText(TJsonArray(Source)[Index]));
      finally
        TStrings(Instance).EndUpdate;
      end;
    end
    else if Instance is TCollection then
    begin
      if not Source.IsArray then
        MappingError('%s is not an array of objects', [Source.ToJson]);
      Collection := TCollection(Instance);
      Collection.BeginUpdate;
      try
        Collection.Clear;
        for Index := 0 to TJsonArray(Source).Count - 1 do
        begin
          if not TJsonArray(Source)[Index].IsObject then
            MappingError('%s is not an object', [TJsonArray(Source)[Index].ToJson]);
          JsonToPublishedObject(TJsonObject(TJsonArray(Source)[Index]), Collection.Add);
        end;
      finally
        Collection.EndUpdate;
      end;
    end
    else
    begin
      if not Source.IsObject then
        MappingError('%s is not an object', [Source.ToJson]);
      JsonToPublishedObject(TJsonObject(Source), Instance);
    end;
  finally
    Dec(NestedObjects);
  end;
end;

{ A new object of a class reading may make, filled from Source. }
function CreateObjectFromJson(Source: TJsonValue; ObjectClass: TClass): TObject;
begin
  if not ObjectClass.InheritsFrom(TJsonSerializable) then
    MappingError('%s cannot be made from JSON (it does not descend from TJsonSerializable)', [ObjectClass.ClassName]);
  Result := TJsonSerializableClass(ObjectClass).Create;
  try
    JsonToObjectValue(Source, Result);
  except
    Result.Free;
    raise;
  end;
end;

{ Dynamic arrays }

function DynamicArrayToJson(TypeInfo: PTypeInfo; ArrayData: Pointer): TJsonArray;
var
  ElementType: PTypeInfo;
  ElementSize: PtrUInt;
  Index, Count: SizeInt;
begin
  ElementType := GetTypeData(TypeInfo)^.ElType2;
  ElementSize := GetTypeData(TypeInfo)^.elSize;
  Result := TJsonArray.Create;
  try
    Count := DynArraySize(ArrayData);
    for Index := 0 to Count - 1 do
      Result.Add(DataToJson(ElementType, PByte(ArrayData) + PtrUInt(Index) * ElementSize));
  except
    Result.Free;
    raise;
  end;
end;

{ A new dynamic array (one reference, the caller's) made from Source. }
function JsonToDynamicArray(Source: TJsonValue; TypeInfo: PTypeInfo): Pointer;
var
  ElementType: PTypeInfo;
  ElementSize: PtrUInt;
  Index, Count: SizeInt;
begin
  if not Source.IsArray then
    MappingError('%s is not an array', [Source.ToJson]);
  ElementType := GetTypeData(TypeInfo)^.ElType2;
  ElementSize := GetTypeData(TypeInfo)^.elSize;
  Result := nil;
  Count := TJsonArray(Source).Count;
  DynArraySetLength(Result, TypeInfo, 1, @Count);
  try
    for Index := 0 to Count - 1 do
      JsonToData(TJsonArray(Source)[Index], ElementType, PByte(Result) + PtrUInt(Index) * ElementSize);
  except
    DynArrayClear(Result, TypeInfo);
    raise;
  end;
end;

{ Values at an address }

function DataToJson(TypeInfo: PTypeInfo; Data: Pointer): TJsonValue;
begin
  case TypeInfo^.Kind of
    tkInteger, tkChar, tkWChar, tkEnumeration, tkBool, tkSet:
      Result := OrdinalToJson(TypeInfo, ReadOrdinal(TypeInfo, Data));
    tkInt64:
      Result := TJsonNumber.CreateInteger(PInt64(Data)^);
    tkQWord:
      Result := TJsonNumber.CreateUnsigned(PQWord(Data)^);
    tkFloat:
      Result := FloatToJson(TypeInfo, ReadFloat(TypeInfo, Data));
    tkSString:
      Result := TJsonString.Create(PShortString(Data)^);
    tkAString, tkLString:
      Result := TJsonString.Create(PAnsiString(Data)^);
    tkUString:
      Result := TJsonString.Create(UTF8Encode(PUnicodeString(Data)^));
    tkWString:
      Result := TJsonString.Create(UTF8Encode(PWideString(Data)^));
    tkClass:
      Result := ObjectValueToJson(PObjectReference(Data)^);
    tkDynArray:
      Result := DynamicArrayToJson(TypeInfo, PPointer(Data)^);
  else
    MappingError('values of %s cannot be mapped', [TypeInfo^.Name]);
    Result := nil;
  end;
end;

procedure JsonToData(Source: TJsonValue; TypeInfo: PTypeInfo; Data: Pointer);
var
  NewArray: Pointer;
  Unsigned: QWord;
begin
  case TypeInfo^.Kind of
    tkInteger, tkChar, tkWChar, tkEnumeration, tkBool, tkSet:
      WriteOrdinal(TypeInfo, Data, JsonToOrdinal(Source, TypeInfo));
    tkInt64:
      begin
        if not Source.IsNumber then
          MappingError('%s is not an integer', [Source.ToJson]);
        PInt64(Data)^ := Source.AsInt64;
      end;
    tkQWord:
      begin
        if not Source.IsNumber then
          MappingError('%s is not an integer', [Source.ToJson]);
        Unsigned := Source.AsUInt64;
        PQWord(Data)^ := Unsigned;
      end;
    tkFloat:
      WriteFloat(TypeInfo, Data, JsonToFloat(Source, TypeInfo));
    tkSString:
      PShortString(Data)^ := JsonToText(Source);
    tkAString, tkLString:
      PAnsiString(Data)^ := JsonToText(Source);
    tkUString:
      PUnicodeString(Data)^ := UTF8Decode(JsonToText(Source));
    tkWString:
      PWideString(Data)^ := UTF8Decode(JsonToText(Source));
    tkClass:
      if Source.IsNull then
      begin
        if PObjectReference(Data)^ <> nil then
          MappingError('null for an object that is there', []);
      end
      else if PObjectReference(Data)^ <> nil then
        JsonToObjectValue(Source, PObjectReference(Data)^)
      else
        PObjectReference(Data)^ := CreateObjectFromJson(Source, GetTypeData(TypeInfo)^.ClassType);
    tkDynArray:
      begin
        NewArray := JsonToDynamicArray(Source, TypeInfo);
        DynArrayClear(PPointer(Data)^, TypeInfo);
        PPointer(Data)^ := NewArray;
      end;
  else
    MappingError('values of %s cannot be mapped', [TypeInfo^.Name]);
  end;
end;

{ Published properties }

function PropertyToJson(Instance: TObject; PropInfo: PPropInfo): TJsonValue;
var
  PropType: PTypeInfo;
begin
  PropType := PropInfo^.PropType;
  case PropType^.Kind of
    tkInteger, tkChar, tkWChar, tkEnumeration, tkBool, tkSet:
      Result := OrdinalToJson(PropType, GetOrdProp(Instance, PropInfo));
    tkInt64:
      Result := TJsonNumber.CreateInteger(GetInt64Prop(Instance, PropInfo));
    tkQWord:
      Result := TJsonNumber.CreateUnsigned(QWord(GetInt64Prop(Instance, PropInfo)));
    tkFloat:
      Result := FloatToJson(PropType, GetFloatProp(Instance, PropInfo));
    tkSString, tkAString, tkLString:
      Result := TJsonString.Create(GetStrProp(Instance, PropInfo));
    tkUString, tkWString:
      Result := TJsonString.Create(UTF8Encode(GetUnicodeStrProp(Instance, PropInfo)));
    tkClass:
      Result := ObjectValueToJson(GetObjectProp(Instance, PropInfo));
    tkDynArray:
      Result := DynamicArrayToJson(PropType, GetDynArrayProp(Instance, PropInfo));
  else
    Result := nil;
  end;
end;

procedure JsonToProperty(Source: TJsonValue; Instance: TObject; PropInfo: PPropInfo);
var
  PropType: PTypeInfo;
  Current: TObject;
  NewArray: Pointer;
  Writable: Boolean;
begin
  PropType := PropInfo^.PropType;
  Writable := PropInfo^.SetProc <> nil;
  if PropType^.Kind = tkClass then
  begin
    Current := GetObjectProp(Instance, PropInfo);
    if Source.IsNull then
    begin
      if Current <> nil then
        MappingError('%s: null for an object that is there', [PropInfo^.Name]);
    end
    else if Current <> nil then
      JsonToObjectValue(Source, Current)
    else if Writable then
      SetObjectProp(Instance, PropInfo, CreateObjectFromJson(Source, GetTypeData(PropType)^.ClassType))
    else
      MappingError('%s is nil and cannot be set', [PropInfo^.Name]);
    Exit;
  end;
  if not Writable then
    Exit;
  case PropType^.Kind of
    tkInteger, tkChar, tkWChar, tkEnumeration, tkBool, tkSet:
      SetOrdProp(Instance, PropInfo, JsonToOrdinal(Source, PropType));
    tkInt64:
      begin
        if not Source.IsNumber then
          MappingError('%s is not an integer', [Source.ToJson]);
        SetInt64Prop(Instance, PropInfo, Source.AsInt64);
      end;
    tkQWord:
      begin
        if not Source.IsNumber then
          MappingError('%s is not an integer', [Source.ToJson]);
        SetInt64Prop(Instance, PropInfo, Int64(Source.AsUInt64));
      end;
    tkFloat:
      SetFloatProp(Instance, PropInfo, JsonToFloat(Source, PropType));
    tkSString, tkAString, tkLString:
      SetStrProp(Instance, PropInfo, JsonToText(Source));
    tkUString, tkWString:
      SetUnicodeStrProp(Instance, PropInfo, UTF8Decode(JsonToText(Source)));
    tkDynArray:
      begin
        NewArray := JsonToDynamicArray(Source, PropType);
        try
          SetDynArrayProp(Instance, PropInfo, NewArray);
        finally
          DynArrayClear(NewArray, PropType);
        end;
      end;
  end;
end;

function PublishedObjectToJson(Instance: TObject): TJsonObject;
var
  Properties: PPropList;
  Count, Index: Integer;
  Member: TJsonValue;
begin
  Result := TJsonObject.Create;
  try
    Count := GetPropList(Instance, Properties);
    try
      for Index := 0 to Count - 1 do
      begin
        if Properties^[Index]^.GetProc = nil then
          Continue;
        Member := PropertyToJson(Instance, Properties^[Index]);
        if Member <> nil then
          Result.Put(Properties^[Index]^.Name, Member);
      end;
    finally
      FreeMem(Properties);
    end;
  except
    Result.Free;
    raise;
  end;
end;

{ The member for a property: its name as it is, or else in any case. }
function MemberForProperty(Source: TJsonObject; const Name: string): TJsonValue;
var
  Index: Integer;
begin
  Result := Source.Values[Name];
  if Result <> nil then
    Exit;
  for Index := 0 to Source.Count - 1 do
    if SameText(Source.Keys[Index], Name) then
      Exit(Source.ValueAt[Index]);
end;

procedure JsonToPublishedObject(Source: TJsonObject; Instance: TObject);
var
  Properties: PPropList;
  Count, Index: Integer;
  Member: TJsonValue;
begin
  Count := GetPropList(Instance, Properties);
  try
    for Index := 0 to Count - 1 do
    begin
      Member := MemberForProperty(Source, Properties^[Index]^.Name);
      if Member = nil then
        Continue;
      try
        JsonToProperty(Member, Instance, Properties^[Index]);
      except
        on Error: EJsonMappingError do
          raise EJsonMappingError.CreateFmt('%s.%s: %s', [Instance.ClassName, Properties^[Index]^.Name, Error.Message]);
        on Error: EJsonValueError do
          raise EJsonMappingError.CreateFmt('%s.%s: %s', [Instance.ClassName, Properties^[Index]^.Name, Error.Message]);
      end;
    end;
  finally
    FreeMem(Properties);
  end;
end;

{ The entry points }

function ObjectToJson(Instance: TObject): TJsonValue;
begin
  NestedObjects := 0;
  Result := ObjectValueToJson(Instance);
end;

function ObjectToJsonText(Instance: TObject; const Options: TJsonWriterOptions): string;
var
  Value: TJsonValue;
begin
  Value := ObjectToJson(Instance);
  try
    Result := JsonValueToText(Value, Options);
  finally
    Value.Free;
  end;
end;

function ObjectToJsonText(Instance: TObject): string;
begin
  Result := ObjectToJsonText(Instance, DefaultJsonWriterOptions);
end;

procedure JsonToObject(Source: TJsonValue; Instance: TObject);
begin
  if Instance = nil then
    MappingError('no object to read into', []);
  NestedObjects := 0;
  JsonToObjectValue(Source, Instance);
end;

procedure JsonTextToObject(const Text: string; Instance: TObject);
var
  Value: TJsonValue;
begin
  Value := ParseJson(Text);
  try
    JsonToObject(Value, Instance);
  finally
    Value.Free;
  end;
end;

end.
