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
  Whole trees of values copied and compared, each with a list of the
  containers still to do instead of recursion, so that depth costs heap
  rather than stack.
}
unit Json.ValueTrees;

{$mode objfpc}
{$H+}

interface

uses
  Json.Values;

{ A deep copy of Source, owned by the caller. }
function CloneValueTree(Source: TJsonValue): TJsonValue;
{ Deep equality (objects in any order, numbers by value). }
function ValueTreesEqual(A, B: TJsonValue): Boolean;

implementation

uses
  Json.Numbers;

type
  TValuePair = record
    Left, Right: TJsonValue;
  end;

  TValuePairStack = record
    Items: array of TValuePair;
    Count: Integer;
  end;

procedure PushPair(var Stack: TValuePairStack; Left, Right: TJsonValue);
begin
  if Stack.Count >= Length(Stack.Items) then
    SetLength(Stack.Items, Length(Stack.Items) * 2 + 16);
  Stack.Items[Stack.Count].Left := Left;
  Stack.Items[Stack.Count].Right := Right;
  Inc(Stack.Count);
end;

function PopPair(var Stack: TValuePairStack): TValuePair;
begin
  Dec(Stack.Count);
  Result := Stack.Items[Stack.Count];
end;

{ The value alone: a container comes back empty. }
function CopyAlone(Source: TJsonValue): TJsonValue;
begin
  case Source.Kind of
    jvkNull: Result := TJsonNull.Create;
    jvkBoolean: Result := TJsonBoolean.Create(TJsonBoolean(Source).Value);
    jvkNumber: Result := TJsonNumber.Create(TJsonNumber(Source).Data);
    jvkString: Result := TJsonString.Create(TJsonString(Source).Value);
    jvkArray: Result := TJsonArray.Create;
  else
    Result := TJsonObject.Create;
  end;
end;

function CloneValueTree(Source: TJsonValue): TJsonValue;
var
  Pending: TValuePairStack;
  Pair: TValuePair;
  Position: Integer;
  Child: TJsonValue;
  SourceArray, TargetArray: TJsonArray;
  SourceObject, TargetObject: TJsonObject;
begin
  if Source = nil then
    Exit(nil);
  Result := CopyAlone(Source);
  Pending.Items := nil;
  Pending.Count := 0;
  try
    if Source.IsContainer then
      PushPair(Pending, Source, Result);
    while Pending.Count > 0 do
    begin
      Pair := PopPair(Pending);
      if Pair.Left.Kind = jvkArray then
      begin
        SourceArray := TJsonArray(Pair.Left);
        TargetArray := TJsonArray(Pair.Right);
        for Position := 0 to SourceArray.Count - 1 do
        begin
          Child := CopyAlone(SourceArray[Position]);
          TargetArray.Add(Child);
          if Child.IsContainer then
            PushPair(Pending, SourceArray[Position], Child);
        end;
      end
      else
      begin
        SourceObject := TJsonObject(Pair.Left);
        TargetObject := TJsonObject(Pair.Right);
        for Position := 0 to SourceObject.Count - 1 do
        begin
          Child := CopyAlone(SourceObject.ValueAt[Position]);
          TargetObject.Add(SourceObject.Keys[Position], Child);
          if Child.IsContainer then
            PushPair(Pending, SourceObject.ValueAt[Position], Child);
        end;
      end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function ScalarsEqual(A, B: TJsonValue): Boolean;
begin
  case A.Kind of
    jvkNull: Result := True;
    jvkBoolean: Result := TJsonBoolean(A).Value = TJsonBoolean(B).Value;
    jvkNumber: Result := JsonNumbersEqual(TJsonNumber(A).Data, TJsonNumber(B).Data);
    jvkString: Result := TJsonString(A).Value = TJsonString(B).Value;
  else
    Result := True;
  end;
end;

function ValueTreesEqual(A, B: TJsonValue): Boolean;
var
  Pending: TValuePairStack;
  Pair: TValuePair;
  Position: Integer;
  LeftObject, RightObject: TJsonObject;
  Match: TJsonValue;
begin
  if (A = nil) or (B = nil) then
    Exit(A = B);
  Pending.Items := nil;
  Pending.Count := 0;
  PushPair(Pending, A, B);
  while Pending.Count > 0 do
  begin
    Pair := PopPair(Pending);
    if Pair.Left = Pair.Right then
      Continue;
    if Pair.Left.Kind <> Pair.Right.Kind then
      Exit(False);
    case Pair.Left.Kind of
      jvkArray:
        begin
          if TJsonArray(Pair.Left).Count <> TJsonArray(Pair.Right).Count then
            Exit(False);
          for Position := 0 to TJsonArray(Pair.Left).Count - 1 do
            PushPair(Pending, TJsonArray(Pair.Left)[Position], TJsonArray(Pair.Right)[Position]);
        end;
      jvkObject:
        begin
          LeftObject := TJsonObject(Pair.Left);
          RightObject := TJsonObject(Pair.Right);
          if LeftObject.Count <> RightObject.Count then
            Exit(False);
          for Position := 0 to LeftObject.Count - 1 do
          begin
            Match := RightObject.Values[LeftObject.Keys[Position]];
            if Match = nil then
              Exit(False);
            PushPair(Pending, LeftObject.ValueAt[Position], Match);
          end;
        end;
    else
      if not ScalarsEqual(Pair.Left, Pair.Right) then
        Exit(False);
    end;
  end;
  Result := True;
end;

end.
