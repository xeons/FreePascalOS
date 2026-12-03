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
  JSON Patch (RFC 6902): a list of operations (add, remove, replace,
  move, copy, test), each naming its place by a JSON Pointer, applied in
  order. The operations run on a copy, so a patch applies whole or not
  at all: when one fails the caller's document is as it was.
}
unit Json.Patch;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Json.Errors,
  Json.Values;

{ Document with Patch (an array of operation objects) applied: a new
  value the caller owns; Document and Patch are not changed.
  EJsonPatchError when the patch is malformed or an operation fails. }
function ApplyJsonPatch(Document, Patch: TJsonValue): TJsonValue;
{ The same, Document replaced by the result only when all of it
  applied. }
procedure ApplyJsonPatchInPlace(var Document: TJsonValue; Patch: TJsonValue);

implementation

uses
  Json.Pointer;

type
  { The document being patched; Root may be replaced as a whole. }
  TPatchTarget = record
    Root: TJsonValue;
  end;

function PointerTokens(const Pointer, What: string): TJsonPointerTokens;
begin
  try
    Result := ParseJsonPointer(Pointer);
  except
    on Error: EJsonPointerError do
      raise EJsonPatchError.CreateFmt('%s "%s": %s', [What, Pointer, Error.Message]);
  end;
end;

{ The container that holds the place Tokens name (all but the last
  token resolved), which must be there. }
function ParentOf(var Target: TPatchTarget; const Tokens: TJsonPointerTokens; const Pointer: string): TJsonValue;
begin
  Result := ResolveJsonPointerTokens(Target.Root, Tokens, Length(Tokens) - 1);
  if (Result = nil) or not Result.IsContainer then
    raise EJsonPatchError.CreateFmt('the path "%s" has no container to hold it', [Pointer]);
end;

{ The index the last token names in Parent: an element, or one past
  the end when AllowEnd ('-' or Count). }
function ElementIndex(Parent: TJsonArray; const Token, Pointer: string; AllowEnd: Boolean): Integer;
begin
  if AllowEnd and (Token = '-') then
    Exit(Parent.Count);
  if not TryJsonArrayIndex(Token, Result) then
    raise EJsonPatchError.CreateFmt('"%s" in "%s" is not an array index', [Token, Pointer]);
  if (Result > Parent.Count) or ((Result = Parent.Count) and not AllowEnd) then
    raise EJsonPatchError.CreateFmt('the index %d in "%s" is past the end of the array', [Result, Pointer]);
end;

{ Value (taken over) put at Pointer: a member set, an element inserted,
  or the whole document replaced. }
procedure AddValue(var Target: TPatchTarget; const Pointer: string; Value: TJsonValue);
var
  Tokens: TJsonPointerTokens;
  Parent: TJsonValue;
  Last: string;
begin
  try
    Tokens := PointerTokens(Pointer, 'path');
    if Length(Tokens) = 0 then
    begin
      Target.Root.Free;
      Target.Root := Value;
      Exit;
    end;
    Parent := ParentOf(Target, Tokens, Pointer);
    Last := Tokens[High(Tokens)];
    if Parent.Kind = jvkObject then
      TJsonObject(Parent).Put(Last, Value)
    else
      TJsonArray(Parent).Insert(ElementIndex(TJsonArray(Parent), Last, Pointer, True), Value);
  except
    Value.Free;
    raise;
  end;
end;

{ The value at Pointer taken out of the document; the caller owns it. }
function TakeValue(var Target: TPatchTarget; const Pointer: string): TJsonValue;
var
  Tokens: TJsonPointerTokens;
  Parent: TJsonValue;
  Last: string;
begin
  Tokens := PointerTokens(Pointer, 'path');
  if Length(Tokens) = 0 then
    raise EJsonPatchError.Create('the whole document cannot be removed');
  Parent := ParentOf(Target, Tokens, Pointer);
  Last := Tokens[High(Tokens)];
  if Parent.Kind = jvkObject then
  begin
    Result := TJsonObject(Parent).Extract(Last);
    if Result = nil then
      raise EJsonPatchError.CreateFmt('nothing at "%s" to remove', [Pointer]);
  end
  else
    Result := TJsonArray(Parent).Extract(ElementIndex(TJsonArray(Parent), Last, Pointer, False));
end;

{ The value at Pointer, which must be there, replaced by Value (taken
  over) in its place. }
procedure ReplaceValue(var Target: TPatchTarget; const Pointer: string; Value: TJsonValue);
var
  Tokens: TJsonPointerTokens;
  Parent: TJsonValue;
  Last: string;
  Position: Integer;
begin
  try
    Tokens := PointerTokens(Pointer, 'path');
    if Length(Tokens) = 0 then
    begin
      Target.Root.Free;
      Target.Root := Value;
      Exit;
    end;
    Parent := ParentOf(Target, Tokens, Pointer);
    Last := Tokens[High(Tokens)];
    if Parent.Kind = jvkObject then
    begin
      Position := TJsonObject(Parent).IndexOfKey(Last);
      if Position < 0 then
        raise EJsonPatchError.CreateFmt('nothing at "%s" to replace', [Pointer]);
      TJsonObject(Parent).ReplaceAt(Position, Value);
    end
    else
      TJsonArray(Parent).Replace(ElementIndex(TJsonArray(Parent), Last, Pointer, False), Value);
  except
    Value.Free;
    raise;
  end;
end;

function ValueAt(var Target: TPatchTarget; const Pointer, What: string): TJsonValue;
var
  Tokens: TJsonPointerTokens;
begin
  Tokens := PointerTokens(Pointer, What);
  Result := ResolveJsonPointerTokens(Target.Root, Tokens, Length(Tokens));
  if Result = nil then
    raise EJsonPatchError.CreateFmt('nothing at "%s"', [Pointer]);
end;

function MemberText(Operation: TJsonObject; const Name: string): string;
var
  Member: TJsonValue;
begin
  Member := Operation.Values[Name];
  if (Member = nil) or not Member.IsString then
    raise EJsonPatchError.CreateFmt('an operation without a "%s" string', [Name]);
  Result := TJsonString(Member).Value;
end;

function MemberValue(Operation: TJsonObject): TJsonValue;
begin
  Result := Operation.Values['value'];
  if Result = nil then
    raise EJsonPatchError.Create('an operation without a "value"');
end;

{ Whether Inner names a place inside the one Outer names. }
function IsInside(const Inner, Outer: TJsonPointerTokens): Boolean;
var
  Index: Integer;
begin
  if Length(Inner) <= Length(Outer) then
    Exit(False);
  for Index := 0 to High(Outer) do
    if Inner[Index] <> Outer[Index] then
      Exit(False);
  Result := True;
end;

procedure ApplyOperation(var Target: TPatchTarget; Operation: TJsonObject);
var
  Kind, Path, From: string;
  Moved, Expected, Actual: TJsonValue;
begin
  Kind := MemberText(Operation, 'op');
  Path := MemberText(Operation, 'path');
  if Kind = 'add' then
    AddValue(Target, Path, MemberValue(Operation).Clone)
  else if Kind = 'remove' then
    TakeValue(Target, Path).Free
  else if Kind = 'replace' then
  begin
    ReplaceValue(Target, Path, MemberValue(Operation).Clone);
  end
  else if Kind = 'move' then
  begin
    From := MemberText(Operation, 'from');
    if From = Path then
    begin
      ValueAt(Target, From, 'from');
      Exit;
    end;
    if IsInside(PointerTokens(Path, 'path'), PointerTokens(From, 'from')) then
      raise EJsonPatchError.CreateFmt('"%s" cannot move into itself ("%s")', [From, Path]);
    Moved := TakeValue(Target, From);
    AddValue(Target, Path, Moved);
  end
  else if Kind = 'copy' then
    AddValue(Target, Path, ValueAt(Target, MemberText(Operation, 'from'), 'from').Clone)
  else if Kind = 'test' then
  begin
    Expected := MemberValue(Operation);
    Actual := ValueAt(Target, Path, 'path');
    if not Actual.SameValueAs(Expected) then
      raise EJsonPatchError.CreateFmt('the test of "%s" failed: %s is not %s', [Path, Actual.ToJson, Expected.ToJson]);
  end
  else
    raise EJsonPatchError.CreateFmt('an unknown operation "%s"', [Kind]);
end;

function ApplyJsonPatch(Document, Patch: TJsonValue): TJsonValue;
var
  Target: TPatchTarget;
  Index: Integer;
  Operations: TJsonArray;
begin
  if (Patch = nil) or not Patch.IsArray then
    raise EJsonPatchError.Create('a JSON Patch is an array of operations');
  Operations := TJsonArray(Patch);
  if Document = nil then
    Target.Root := TJsonNull.Create
  else
    Target.Root := Document.Clone;
  try
    for Index := 0 to Operations.Count - 1 do
    begin
      if not Operations[Index].IsObject then
        raise EJsonPatchError.CreateFmt('operation %d is not an object', [Index]);
      ApplyOperation(Target, TJsonObject(Operations[Index]));
    end;
  except
    Target.Root.Free;
    raise;
  end;
  Result := Target.Root;
end;

procedure ApplyJsonPatchInPlace(var Document: TJsonValue; Patch: TJsonValue);
var
  Patched: TJsonValue;
begin
  Patched := ApplyJsonPatch(Document, Patch);
  Document.Free;
  Document := Patched;
end;

end.
