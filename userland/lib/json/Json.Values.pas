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
  The JSON document model: a tree of values (null, boolean, number,
  string, array, object). Objects keep their members in the order they
  were added and find a key through a hash index.

  Ownership is one rule: a container owns what is in it. Adding a value
  to an array or an object hands it over; freeing the root frees the
  tree; Delete and Replace free what they take out, Extract hands it
  back to the caller. A value belongs to one container at a time (add a
  Clone to have it in two), and freeing a value that is still inside a
  container takes it out first. Values found through getters are
  borrowed: they live as long as their container keeps them.

  Nothing here recurses per level: freeing, copying, comparing and
  writing walk the tree with lists of their own, so a tree of any depth
  is safe whatever built it.
}
unit Json.Values;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Json.Errors,
  Json.Options,
  Json.Numbers,
  Json.KeyIndex;

type
  TJsonValueKind = (jvkNull, jvkBoolean, jvkNumber, jvkString, jvkArray, jvkObject);

  TJsonArray = class;
  TJsonObject = class;

  TJsonValue = class
  private
    FParent: TJsonValue;
    function KindError(const Wanted: string): EJsonValueError;
  protected
    function GetKind: TJsonValueKind; virtual; abstract;
  public
    destructor Destroy; override;
    property Kind: TJsonValueKind read GetKind;
    { The container this value is in, or nil. }
    property Parent: TJsonValue read FParent;
    function IsNull: Boolean;
    function IsBoolean: Boolean;
    function IsNumber: Boolean;
    function IsString: Boolean;
    function IsArray: Boolean;
    function IsObject: Boolean;
    function IsContainer: Boolean;

    { The value as a kind; EJsonValueError when it is another kind (or a
      number out of the range asked for). }
    function AsBoolean: Boolean;
    function AsString: string;
    function AsInt64: Int64;
    function AsUInt64: QWord;
    function AsDouble: Double;
    function AsArray: TJsonArray;
    function AsObject: TJsonObject;

    { The value at Path, or nil. A path is a JSON Pointer when it starts
      with '/' (or is a '#' fragment), else names joined by dots with
      [N] for array elements: 'servers[0].ports[1]', 'a.b'. '' is this
      value. }
    function FindPath(const Path: string): TJsonValue;
    { The value at Path as a kind, or Default when it is missing or of
      another kind. GetInteger takes a number with no fraction in
      range; GetDouble any number. }
    function GetString(const Path: string; const Default: string = ''): string;
    function GetInteger(const Path: string; Default: Int64 = 0): Int64;
    function GetDouble(const Path: string; Default: Double = 0): Double;
    function GetBoolean(const Path: string; Default: Boolean = False): Boolean;
    { The array or object at Path, or nil. }
    function GetArray(const Path: string): TJsonArray;
    function GetObject(const Path: string): TJsonObject;

    { A deep copy, owned by the caller. }
    function Clone: TJsonValue;
    { Deep equality: same kinds, equal numbers by value, arrays in order,
      objects with the same keys and equal values in any order. }
    function SameValueAs(Other: TJsonValue): Boolean;
    function Equals(Other: TObject): Boolean; override;

    { The value as JSON text. }
    function ToJson: string; overload;
    function ToJson(const Options: TJsonWriterOptions): string; overload;
    { Indented by two spaces. }
    function ToPrettyJson: string;
    function ToString: string; override;
  end;

  TJsonValueClass = class of TJsonValue;

  TJsonNull = class(TJsonValue)
  protected
    function GetKind: TJsonValueKind; override;
  end;

  TJsonBoolean = class(TJsonValue)
  private
    FValue: Boolean;
  protected
    function GetKind: TJsonValueKind; override;
  public
    constructor Create(AValue: Boolean);
    property Value: Boolean read FValue write FValue;
  end;

  TJsonNumber = class(TJsonValue)
  private
    FData: TJsonNumberData;
  protected
    function GetKind: TJsonValueKind; override;
  public
    constructor Create(const AData: TJsonNumberData);
    constructor CreateInteger(AValue: Int64);
    constructor CreateUnsigned(AValue: QWord);
    constructor CreateFloat(AValue: Double);
    { From JSON number text, kept for writing back; EJsonValueError when
      it is not one. }
    constructor CreateFromText(const Text: string);
    property Data: TJsonNumberData read FData write FData;
    function NumberKind: TJsonNumberKind;
    { The text this number is written as. }
    function Text: string;
  end;

  TJsonString = class(TJsonValue)
  private
    FValue: string;
  protected
    function GetKind: TJsonValueKind; override;
  public
    constructor Create(const AValue: string);
    { UTF-8. }
    property Value: string read FValue write FValue;
  end;

  TJsonArray = class(TJsonValue)
  private
    FItems: array of TJsonValue;
    FCount: Integer;
    function GetItem(Index: Integer): TJsonValue;
    procedure CheckIndex(Index: Integer);
    procedure Adopt(Value: TJsonValue);
    procedure MakeRoom(Index: Integer);
  protected
    function GetKind: TJsonValueKind; override;
  public
    destructor Destroy; override;
    property Count: Integer read FCount;
    property Items[Index: Integer]: TJsonValue read GetItem; default;
    { Appends Value (taken over); its index. }
    function Add(Value: TJsonValue): Integer;
    function AddString(const Value: string): Integer;
    function AddInteger(Value: Int64): Integer;
    function AddFloat(Value: Double): Integer;
    function AddBoolean(Value: Boolean): Integer;
    function AddNull: Integer;
    { A new empty array or object appended, to fill. }
    function AddArray: TJsonArray;
    function AddObject: TJsonObject;
    { Value at Index (0..Count), the elements from there moving up. }
    procedure Insert(Index: Integer; Value: TJsonValue);
    { Frees the element at Index. }
    procedure Delete(Index: Integer);
    { Takes the element at Index out; the caller owns it. }
    function Extract(Index: Integer): TJsonValue;
    { Value in place of the element at Index, which is freed. }
    procedure Replace(Index: Integer; Value: TJsonValue);
    procedure Clear;
    { The index of this very value, or -1. }
    function IndexOf(Value: TJsonValue): Integer;
  end;

  TJsonObject = class(TJsonValue)
  private
    FKeys: TJsonKeyArray;
    FValues: array of TJsonValue;
    FCount: Integer;
    FIndex: TJsonKeyIndex;
    { The index needs making again before it is used: members moved. }
    FIndexStale: Boolean;
    function GetKey(Index: Integer): string;
    function GetValueAt(Index: Integer): TJsonValue;
    function GetValue(const Key: string): TJsonValue;
    procedure CheckIndex(Index: Integer);
    procedure Adopt(Value: TJsonValue);
    procedure InsertMember(Index: Integer; const Key: string; Value: TJsonValue);
  protected
    function GetKind: TJsonValueKind; override;
  public
    destructor Destroy; override;
    property Count: Integer read FCount;
    property Keys[Index: Integer]: string read GetKey;
    property ValueAt[Index: Integer]: TJsonValue read GetValueAt;
    { The value of Key, or nil. }
    property Values[const Key: string]: TJsonValue read GetValue; default;
    function IndexOfKey(const Key: string): Integer;
    function Contains(const Key: string): Boolean;
    { Key set to Value (taken over): a member that had the key keeps its
      place and its old value is freed, else Value is appended. }
    procedure Put(const Key: string; Value: TJsonValue);
    procedure PutString(const Key, Value: string);
    procedure PutInteger(const Key: string; Value: Int64);
    procedure PutFloat(const Key: string; Value: Double);
    procedure PutBoolean(const Key: string; Value: Boolean);
    procedure PutNull(const Key: string);
    { A new empty array or object put under Key, to fill. }
    function PutArray(const Key: string): TJsonArray;
    function PutObject(const Key: string): TJsonObject;
    { A new member appended; EJsonValueError when Key is there already. }
    procedure Add(const Key: string; Value: TJsonValue);
    { A new member at Index (0..Count); EJsonValueError when Key is there. }
    procedure Insert(Index: Integer; const Key: string; Value: TJsonValue);
    { Frees the member with Key; False when there is none. }
    function Delete(const Key: string): Boolean;
    procedure DeleteAt(Index: Integer);
    { Takes the value of Key out (the member goes); nil when there is none. }
    function Extract(const Key: string): TJsonValue;
    function ExtractAt(Index: Integer): TJsonValue;
    { Value in place of the value at Index, which is freed. }
    procedure ReplaceAt(Index: Integer; Value: TJsonValue);
    procedure Clear;
    { The position of this very value, or -1. }
    function IndexOfValue(Value: TJsonValue): Integer;
  end;

{ New values, for adding to containers. }
function JsonNull: TJsonNull;
function JsonBoolean(Value: Boolean): TJsonBoolean;
function JsonInteger(Value: Int64): TJsonNumber;
function JsonFloat(Value: Double): TJsonNumber;
function JsonString(const Value: string): TJsonString;

function JsonValueKindName(Kind: TJsonValueKind): string;

implementation

uses
  Json.ValueTrees,
  Json.ValuePaths,
  Json.Serialization;

type
  TJsonValueList = array of TJsonValue;

{ Frees values taken out of their container (their parent already nil)
  and everything in them, without recursing: a container's children
  join the list before the container, now empty, is freed. }
procedure ReleaseValues(var List: TJsonValueList; Count: Integer);
var
  Value: TJsonValue;
  Position: Integer;

  procedure Push(Child: TJsonValue);
  begin
    if Count >= Length(List) then
      SetLength(List, Length(List) * 2 + 16);
    Child.FParent := nil;
    List[Count] := Child;
    Inc(Count);
  end;

begin
  while Count > 0 do
  begin
    Dec(Count);
    Value := List[Count];
    List[Count] := nil;
    if Value is TJsonArray then
    begin
      for Position := 0 to TJsonArray(Value).FCount - 1 do
        Push(TJsonArray(Value).FItems[Position]);
      TJsonArray(Value).FItems := nil;
      TJsonArray(Value).FCount := 0;
    end
    else if Value is TJsonObject then
    begin
      for Position := 0 to TJsonObject(Value).FCount - 1 do
        Push(TJsonObject(Value).FValues[Position]);
      TJsonObject(Value).FKeys := nil;
      TJsonObject(Value).FValues := nil;
      TJsonObject(Value).FCount := 0;
      TJsonObject(Value).FIndex.Clear;
    end;
    Value.Free;
  end;
end;

function JsonValueKindName(Kind: TJsonValueKind): string;
begin
  case Kind of
    jvkNull: Result := 'null';
    jvkBoolean: Result := 'a boolean';
    jvkNumber: Result := 'a number';
    jvkString: Result := 'a string';
    jvkArray: Result := 'an array';
  else
    Result := 'an object';
  end;
end;

function JsonNull: TJsonNull;
begin
  Result := TJsonNull.Create;
end;

function JsonBoolean(Value: Boolean): TJsonBoolean;
begin
  Result := TJsonBoolean.Create(Value);
end;

function JsonInteger(Value: Int64): TJsonNumber;
begin
  Result := TJsonNumber.CreateInteger(Value);
end;

function JsonFloat(Value: Double): TJsonNumber;
begin
  Result := TJsonNumber.CreateFloat(Value);
end;

function JsonString(const Value: string): TJsonString;
begin
  Result := TJsonString.Create(Value);
end;

{ A value about to go into Container: it must be free, and not the
  container or one of the containers holding it. }
procedure CheckAdoptable(Container, Value: TJsonValue);
var
  Ancestor: TJsonValue;
begin
  if Value = nil then
    raise EJsonValueError.Create('nil is not a JSON value (use JsonNull)');
  if Value.FParent <> nil then
    raise EJsonValueError.Create('the value is in a container already (Extract or Clone it)');
  if Value = Container then
    raise EJsonValueError.Create('a container cannot hold itself');
  { Only a container with something in it can hold Container somewhere
    below; the walk up is skipped for the rest, which is what builders
    add (empty containers, then their contents), so that deep trees are
    built in linear time. }
  if not (((Value is TJsonArray) and (TJsonArray(Value).FCount > 0)) or
    ((Value is TJsonObject) and (TJsonObject(Value).FCount > 0))) then
    Exit;
  Ancestor := Container;
  while Ancestor <> nil do
  begin
    if Ancestor = Value then
      raise EJsonValueError.Create('a container cannot hold itself');
    Ancestor := Ancestor.FParent;
  end;
end;

{ TJsonValue }

destructor TJsonValue.Destroy;
var
  Position: Integer;
begin
  if FParent <> nil then
  begin
    if FParent is TJsonArray then
    begin
      Position := TJsonArray(FParent).IndexOf(Self);
      if Position >= 0 then
        TJsonArray(FParent).Extract(Position);
    end
    else if FParent is TJsonObject then
    begin
      Position := TJsonObject(FParent).IndexOfValue(Self);
      if Position >= 0 then
        TJsonObject(FParent).ExtractAt(Position);
    end;
    FParent := nil;
  end;
  inherited Destroy;
end;

function TJsonValue.KindError(const Wanted: string): EJsonValueError;
begin
  Result := EJsonValueError.CreateFmt('%s is not %s', [JsonValueKindName(Kind), Wanted]);
end;

function TJsonValue.IsNull: Boolean;
begin
  Result := Kind = jvkNull;
end;

function TJsonValue.IsBoolean: Boolean;
begin
  Result := Kind = jvkBoolean;
end;

function TJsonValue.IsNumber: Boolean;
begin
  Result := Kind = jvkNumber;
end;

function TJsonValue.IsString: Boolean;
begin
  Result := Kind = jvkString;
end;

function TJsonValue.IsArray: Boolean;
begin
  Result := Kind = jvkArray;
end;

function TJsonValue.IsObject: Boolean;
begin
  Result := Kind = jvkObject;
end;

function TJsonValue.IsContainer: Boolean;
begin
  Result := Kind in [jvkArray, jvkObject];
end;

function TJsonValue.AsBoolean: Boolean;
begin
  if Kind <> jvkBoolean then
    raise KindError('a boolean');
  Result := TJsonBoolean(Self).Value;
end;

function TJsonValue.AsString: string;
begin
  if Kind <> jvkString then
    raise KindError('a string');
  Result := TJsonString(Self).Value;
end;

function TJsonValue.AsInt64: Int64;
begin
  if Kind <> jvkNumber then
    raise KindError('a number');
  if not JsonNumberAsInt64(TJsonNumber(Self).Data, Result) then
    raise EJsonValueError.CreateFmt('%s is not an integer in Int64''s range', [TJsonNumber(Self).Text]);
end;

function TJsonValue.AsUInt64: QWord;
begin
  if Kind <> jvkNumber then
    raise KindError('a number');
  if not JsonNumberAsUInt64(TJsonNumber(Self).Data, Result) then
    raise EJsonValueError.CreateFmt('%s is not an integer in UInt64''s range', [TJsonNumber(Self).Text]);
end;

function TJsonValue.AsDouble: Double;
begin
  if Kind <> jvkNumber then
    raise KindError('a number');
  Result := JsonNumberAsDouble(TJsonNumber(Self).Data);
end;

function TJsonValue.AsArray: TJsonArray;
begin
  if Kind <> jvkArray then
    raise KindError('an array');
  Result := TJsonArray(Self);
end;

function TJsonValue.AsObject: TJsonObject;
begin
  if Kind <> jvkObject then
    raise KindError('an object');
  Result := TJsonObject(Self);
end;

function TJsonValue.FindPath(const Path: string): TJsonValue;
begin
  Result := FindValueAtPath(Self, Path);
end;

function TJsonValue.GetString(const Path: string; const Default: string): string;
var
  Found: TJsonValue;
begin
  Found := FindPath(Path);
  if (Found <> nil) and (Found.Kind = jvkString) then
    Result := TJsonString(Found).Value
  else
    Result := Default;
end;

function TJsonValue.GetInteger(const Path: string; Default: Int64): Int64;
var
  Found: TJsonValue;
begin
  Found := FindPath(Path);
  if (Found = nil) or (Found.Kind <> jvkNumber) or not JsonNumberAsInt64(TJsonNumber(Found).Data, Result) then
    Result := Default;
end;

function TJsonValue.GetDouble(const Path: string; Default: Double): Double;
var
  Found: TJsonValue;
begin
  Found := FindPath(Path);
  if (Found <> nil) and (Found.Kind = jvkNumber) then
    Result := JsonNumberAsDouble(TJsonNumber(Found).Data)
  else
    Result := Default;
end;

function TJsonValue.GetBoolean(const Path: string; Default: Boolean): Boolean;
var
  Found: TJsonValue;
begin
  Found := FindPath(Path);
  if (Found <> nil) and (Found.Kind = jvkBoolean) then
    Result := TJsonBoolean(Found).Value
  else
    Result := Default;
end;

function TJsonValue.GetArray(const Path: string): TJsonArray;
var
  Found: TJsonValue;
begin
  Found := FindPath(Path);
  if (Found <> nil) and (Found.Kind = jvkArray) then
    Result := TJsonArray(Found)
  else
    Result := nil;
end;

function TJsonValue.GetObject(const Path: string): TJsonObject;
var
  Found: TJsonValue;
begin
  Found := FindPath(Path);
  if (Found <> nil) and (Found.Kind = jvkObject) then
    Result := TJsonObject(Found)
  else
    Result := nil;
end;

function TJsonValue.Clone: TJsonValue;
begin
  Result := CloneValueTree(Self);
end;

function TJsonValue.SameValueAs(Other: TJsonValue): Boolean;
begin
  Result := ValueTreesEqual(Self, Other);
end;

function TJsonValue.Equals(Other: TObject): Boolean;
begin
  if not (Other is TJsonValue) then
    Exit(False);
  Result := SameValueAs(TJsonValue(Other));
end;

function TJsonValue.ToJson: string;
begin
  Result := JsonValueToText(Self, DefaultJsonWriterOptions);
end;

function TJsonValue.ToJson(const Options: TJsonWriterOptions): string;
begin
  Result := JsonValueToText(Self, Options);
end;

function TJsonValue.ToPrettyJson: string;
begin
  Result := JsonValueToText(Self, PrettyJsonWriterOptions);
end;

function TJsonValue.ToString: string;
begin
  Result := ToJson;
end;

{ TJsonNull }

function TJsonNull.GetKind: TJsonValueKind;
begin
  Result := jvkNull;
end;

{ TJsonBoolean }

constructor TJsonBoolean.Create(AValue: Boolean);
begin
  inherited Create;
  FValue := AValue;
end;

function TJsonBoolean.GetKind: TJsonValueKind;
begin
  Result := jvkBoolean;
end;

{ TJsonNumber }

constructor TJsonNumber.Create(const AData: TJsonNumberData);
begin
  inherited Create;
  FData := AData;
end;

constructor TJsonNumber.CreateInteger(AValue: Int64);
begin
  Create(JsonNumberFromInt64(AValue));
end;

constructor TJsonNumber.CreateUnsigned(AValue: QWord);
begin
  Create(JsonNumberFromUInt64(AValue));
end;

constructor TJsonNumber.CreateFloat(AValue: Double);
begin
  Create(JsonNumberFromDouble(AValue));
end;

constructor TJsonNumber.CreateFromText(const Text: string);
var
  Parsed: TJsonNumberData;
begin
  if not IsJsonNumberText(Text, True) or not JsonNumberFromText(Text, Parsed) then
    raise EJsonValueError.CreateFmt('"%s" is not a JSON number', [Text]);
  Create(Parsed);
end;

function TJsonNumber.GetKind: TJsonValueKind;
begin
  Result := jvkNumber;
end;

function TJsonNumber.NumberKind: TJsonNumberKind;
begin
  Result := FData.Kind;
end;

function TJsonNumber.Text: string;
begin
  Result := JsonNumberText(FData);
end;

{ TJsonString }

constructor TJsonString.Create(const AValue: string);
begin
  inherited Create;
  FValue := AValue;
end;

function TJsonString.GetKind: TJsonValueKind;
begin
  Result := jvkString;
end;

{ TJsonArray }

destructor TJsonArray.Destroy;
begin
  Clear;
  inherited Destroy;
end;

function TJsonArray.GetKind: TJsonValueKind;
begin
  Result := jvkArray;
end;

procedure TJsonArray.CheckIndex(Index: Integer);
begin
  if (Index < 0) or (Index >= FCount) then
    raise EJsonValueError.CreateFmt('index %d is outside the array (%d elements)', [Index, FCount]);
end;

function TJsonArray.GetItem(Index: Integer): TJsonValue;
begin
  CheckIndex(Index);
  Result := FItems[Index];
end;

procedure TJsonArray.Adopt(Value: TJsonValue);
begin
  CheckAdoptable(Self, Value);
  Value.FParent := Self;
end;

procedure TJsonArray.MakeRoom(Index: Integer);
var
  Position: Integer;
begin
  if FCount >= Length(FItems) then
  begin
    if Length(FItems) < 4 then
      SetLength(FItems, 4)
    else
      SetLength(FItems, Length(FItems) * 2);
  end;
  Position := FCount;
  while Position > Index do
  begin
    FItems[Position] := FItems[Position - 1];
    Dec(Position);
  end;
  Inc(FCount);
end;

function TJsonArray.Add(Value: TJsonValue): Integer;
begin
  Adopt(Value);
  MakeRoom(FCount);
  FItems[FCount - 1] := Value;
  Result := FCount - 1;
end;

function TJsonArray.AddString(const Value: string): Integer;
begin
  Result := Add(TJsonString.Create(Value));
end;

function TJsonArray.AddInteger(Value: Int64): Integer;
begin
  Result := Add(TJsonNumber.CreateInteger(Value));
end;

function TJsonArray.AddFloat(Value: Double): Integer;
begin
  Result := Add(TJsonNumber.CreateFloat(Value));
end;

function TJsonArray.AddBoolean(Value: Boolean): Integer;
begin
  Result := Add(TJsonBoolean.Create(Value));
end;

function TJsonArray.AddNull: Integer;
begin
  Result := Add(TJsonNull.Create);
end;

function TJsonArray.AddArray: TJsonArray;
begin
  Result := TJsonArray.Create;
  Add(Result);
end;

function TJsonArray.AddObject: TJsonObject;
begin
  Result := TJsonObject.Create;
  Add(Result);
end;

procedure TJsonArray.Insert(Index: Integer; Value: TJsonValue);
begin
  if (Index < 0) or (Index > FCount) then
    raise EJsonValueError.CreateFmt('index %d is outside the array (%d elements)', [Index, FCount]);
  Adopt(Value);
  MakeRoom(Index);
  FItems[Index] := Value;
end;

procedure TJsonArray.Delete(Index: Integer);
begin
  Extract(Index).Free;
end;

function TJsonArray.Extract(Index: Integer): TJsonValue;
var
  Position: Integer;
begin
  CheckIndex(Index);
  Result := FItems[Index];
  for Position := Index to FCount - 2 do
    FItems[Position] := FItems[Position + 1];
  Dec(FCount);
  FItems[FCount] := nil;
  Result.FParent := nil;
end;

procedure TJsonArray.Replace(Index: Integer; Value: TJsonValue);
var
  Old: TJsonValue;
begin
  CheckIndex(Index);
  if FItems[Index] = Value then
    Exit;
  Adopt(Value);
  Old := FItems[Index];
  FItems[Index] := Value;
  Old.FParent := nil;
  Old.Free;
end;

procedure TJsonArray.Clear;
var
  Children: TJsonValueList;
  Position, Total: Integer;
begin
  Children := nil;
  Total := FCount;
  SetLength(Children, Total);
  for Position := 0 to Total - 1 do
  begin
    Children[Position] := FItems[Position];
    Children[Position].FParent := nil;
  end;
  FItems := nil;
  FCount := 0;
  ReleaseValues(Children, Total);
end;

function TJsonArray.IndexOf(Value: TJsonValue): Integer;
var
  Position: Integer;
begin
  for Position := 0 to FCount - 1 do
    if FItems[Position] = Value then
      Exit(Position);
  Result := -1;
end;

{ TJsonObject }

destructor TJsonObject.Destroy;
begin
  Clear;
  inherited Destroy;
end;

function TJsonObject.GetKind: TJsonValueKind;
begin
  Result := jvkObject;
end;

procedure TJsonObject.CheckIndex(Index: Integer);
begin
  if (Index < 0) or (Index >= FCount) then
    raise EJsonValueError.CreateFmt('member %d is outside the object (%d members)', [Index, FCount]);
end;

function TJsonObject.GetKey(Index: Integer): string;
begin
  CheckIndex(Index);
  Result := FKeys[Index];
end;

function TJsonObject.GetValueAt(Index: Integer): TJsonValue;
begin
  CheckIndex(Index);
  Result := FValues[Index];
end;

function TJsonObject.IndexOfKey(const Key: string): Integer;
begin
  if FIndexStale then
  begin
    FIndex.Rebuild(FKeys, FCount);
    FIndexStale := False;
  end;
  Result := FIndex.Find(FKeys, FCount, Key);
end;

function TJsonObject.GetValue(const Key: string): TJsonValue;
var
  Position: Integer;
begin
  Position := IndexOfKey(Key);
  if Position < 0 then
    Result := nil
  else
    Result := FValues[Position];
end;

function TJsonObject.Contains(const Key: string): Boolean;
begin
  Result := IndexOfKey(Key) >= 0;
end;

procedure TJsonObject.Adopt(Value: TJsonValue);
begin
  CheckAdoptable(Self, Value);
  Value.FParent := Self;
end;

procedure TJsonObject.InsertMember(Index: Integer; const Key: string; Value: TJsonValue);
var
  Position: Integer;
begin
  if FCount >= Length(FKeys) then
  begin
    if Length(FKeys) < 4 then
      Position := 4
    else
      Position := Length(FKeys) * 2;
    SetLength(FKeys, Position);
    SetLength(FValues, Position);
  end;
  Position := FCount;
  while Position > Index do
  begin
    FKeys[Position] := FKeys[Position - 1];
    FValues[Position] := FValues[Position - 1];
    Dec(Position);
  end;
  FKeys[Index] := Key;
  FValues[Index] := Value;
  Inc(FCount);
  if (Index = FCount - 1) and not FIndexStale then
    FIndex.Added(FKeys, Index, FCount)
  else
    FIndexStale := True;
end;

procedure TJsonObject.Put(const Key: string; Value: TJsonValue);
var
  Position: Integer;
begin
  Position := IndexOfKey(Key);
  if Position >= 0 then
    ReplaceAt(Position, Value)
  else
  begin
    Adopt(Value);
    InsertMember(FCount, Key, Value);
  end;
end;

procedure TJsonObject.PutString(const Key, Value: string);
begin
  Put(Key, TJsonString.Create(Value));
end;

procedure TJsonObject.PutInteger(const Key: string; Value: Int64);
begin
  Put(Key, TJsonNumber.CreateInteger(Value));
end;

procedure TJsonObject.PutFloat(const Key: string; Value: Double);
begin
  Put(Key, TJsonNumber.CreateFloat(Value));
end;

procedure TJsonObject.PutBoolean(const Key: string; Value: Boolean);
begin
  Put(Key, TJsonBoolean.Create(Value));
end;

procedure TJsonObject.PutNull(const Key: string);
begin
  Put(Key, TJsonNull.Create);
end;

function TJsonObject.PutArray(const Key: string): TJsonArray;
begin
  Result := TJsonArray.Create;
  Put(Key, Result);
end;

function TJsonObject.PutObject(const Key: string): TJsonObject;
begin
  Result := TJsonObject.Create;
  Put(Key, Result);
end;

procedure TJsonObject.Add(const Key: string; Value: TJsonValue);
begin
  Insert(FCount, Key, Value);
end;

procedure TJsonObject.Insert(Index: Integer; const Key: string; Value: TJsonValue);
begin
  if (Index < 0) or (Index > FCount) then
    raise EJsonValueError.CreateFmt('member %d is outside the object (%d members)', [Index, FCount]);
  if IndexOfKey(Key) >= 0 then
    raise EJsonValueError.CreateFmt('the object has the key "%s" already', [Key]);
  Adopt(Value);
  InsertMember(Index, Key, Value);
end;

function TJsonObject.Delete(const Key: string): Boolean;
var
  Position: Integer;
begin
  Position := IndexOfKey(Key);
  Result := Position >= 0;
  if Result then
    DeleteAt(Position);
end;

procedure TJsonObject.DeleteAt(Index: Integer);
begin
  ExtractAt(Index).Free;
end;

function TJsonObject.Extract(const Key: string): TJsonValue;
var
  Position: Integer;
begin
  Position := IndexOfKey(Key);
  if Position < 0 then
    Result := nil
  else
    Result := ExtractAt(Position);
end;

function TJsonObject.ExtractAt(Index: Integer): TJsonValue;
var
  Position: Integer;
begin
  CheckIndex(Index);
  Result := FValues[Index];
  for Position := Index to FCount - 2 do
  begin
    FKeys[Position] := FKeys[Position + 1];
    FValues[Position] := FValues[Position + 1];
  end;
  Dec(FCount);
  FKeys[FCount] := '';
  FValues[FCount] := nil;
  FIndexStale := True;
  Result.FParent := nil;
end;

procedure TJsonObject.ReplaceAt(Index: Integer; Value: TJsonValue);
var
  Old: TJsonValue;
begin
  CheckIndex(Index);
  if FValues[Index] = Value then
    Exit;
  Adopt(Value);
  Old := FValues[Index];
  FValues[Index] := Value;
  Old.FParent := nil;
  Old.Free;
end;

procedure TJsonObject.Clear;
var
  Children: TJsonValueList;
  Position, Total: Integer;
begin
  Children := nil;
  Total := FCount;
  SetLength(Children, Total);
  for Position := 0 to Total - 1 do
  begin
    Children[Position] := FValues[Position];
    Children[Position].FParent := nil;
  end;
  FKeys := nil;
  FValues := nil;
  FCount := 0;
  FIndex.Clear;
  FIndexStale := False;
  ReleaseValues(Children, Total);
end;

function TJsonObject.IndexOfValue(Value: TJsonValue): Integer;
var
  Position: Integer;
begin
  for Position := 0 to FCount - 1 do
    if FValues[Position] = Value then
      Exit(Position);
  Result := -1;
end;

end.
