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
  JSON Merge Patch (RFC 7396): a patch shaped like the document, whose
  members replace the document's, null removing one and an object
  merging into the member's object. Anything but an object replaces
  the document whole. Applied with a list of objects still to merge,
  not recursion; CreateJsonMergePatch makes the patch between two
  documents.
}
unit Json.MergePatch;

{$mode objfpc}
{$H+}

interface

uses
  Json.Values;

{ Target with Patch merged in: a new value the caller owns; neither is
  changed. }
function ApplyJsonMergePatch(Target, Patch: TJsonValue): TJsonValue;
procedure ApplyJsonMergePatchInPlace(var Target: TJsonValue; Patch: TJsonValue);
{ A merge patch that makes Source into Destination (members of objects
  compared; anything else that differs replaced whole). A null inside
  Destination cannot be said by a merge patch and is left out. }
function CreateJsonMergePatch(Source, Destination: TJsonValue): TJsonValue;

implementation

type
  TMergeStep = record
    Target: TJsonObject;
    Patch: TJsonObject;
  end;

function ApplyJsonMergePatch(Target, Patch: TJsonValue): TJsonValue;
var
  Pending: array of TMergeStep;
  Count, Position: Integer;
  Step: TMergeStep;
  Name: string;
  Member, Existing: TJsonValue;
  Child: TJsonObject;

  procedure Push(ATarget, APatch: TJsonObject);
  begin
    if Count >= Length(Pending) then
      SetLength(Pending, Count * 2 + 16);
    Pending[Count].Target := ATarget;
    Pending[Count].Patch := APatch;
    Inc(Count);
  end;

begin
  if (Patch = nil) or not Patch.IsObject then
  begin
    if Patch = nil then
      Exit(TJsonNull.Create);
    Exit(Patch.Clone);
  end;
  if (Target <> nil) and Target.IsObject then
    Result := Target.Clone
  else
    Result := TJsonObject.Create;
  Pending := nil;
  Count := 0;
  Push(TJsonObject(Result), TJsonObject(Patch));
  while Count > 0 do
  begin
    Dec(Count);
    Step := Pending[Count];
    for Position := 0 to Step.Patch.Count - 1 do
    begin
      Name := Step.Patch.Keys[Position];
      Member := Step.Patch.ValueAt[Position];
      if Member.IsNull then
        Step.Target.Delete(Name)
      else if Member.IsObject then
      begin
        Existing := Step.Target.Values[Name];
        if (Existing <> nil) and Existing.IsObject then
          Child := TJsonObject(Existing)
        else
          Child := Step.Target.PutObject(Name);
        Push(Child, TJsonObject(Member));
      end
      else
        Step.Target.Put(Name, Member.Clone);
    end;
  end;
end;

procedure ApplyJsonMergePatchInPlace(var Target: TJsonValue; Patch: TJsonValue);
var
  Merged: TJsonValue;
begin
  Merged := ApplyJsonMergePatch(Target, Patch);
  Target.Free;
  Target := Merged;
end;

type
  TDifferenceStep = record
    Source, Destination, Patch: TJsonObject;
  end;

function CreateJsonMergePatch(Source, Destination: TJsonValue): TJsonValue;
var
  Pending: array of TDifferenceStep;
  Count, Position: Integer;
  Step: TDifferenceStep;
  Name: string;
  Before, After: TJsonValue;
  Child: TJsonObject;

  procedure Push(ASource, ADestination, APatch: TJsonObject);
  begin
    if Count >= Length(Pending) then
      SetLength(Pending, Count * 2 + 16);
    Pending[Count].Source := ASource;
    Pending[Count].Destination := ADestination;
    Pending[Count].Patch := APatch;
    Inc(Count);
  end;

begin
  if (Destination = nil) or not Destination.IsObject or (Source = nil) or not Source.IsObject then
  begin
    if Destination = nil then
      Exit(TJsonNull.Create);
    Exit(Destination.Clone);
  end;
  Result := TJsonObject.Create;
  Pending := nil;
  Count := 0;
  Push(TJsonObject(Source), TJsonObject(Destination), TJsonObject(Result));
  while Count > 0 do
  begin
    Dec(Count);
    Step := Pending[Count];
    for Position := 0 to Step.Source.Count - 1 do
      if not Step.Destination.Contains(Step.Source.Keys[Position]) then
        Step.Patch.PutNull(Step.Source.Keys[Position]);
    for Position := 0 to Step.Destination.Count - 1 do
    begin
      Name := Step.Destination.Keys[Position];
      After := Step.Destination.ValueAt[Position];
      Before := Step.Source.Values[Name];
      if After.IsNull then
        Continue;
      if (Before <> nil) and Before.SameValueAs(After) then
        Continue;
      if (Before <> nil) and Before.IsObject and After.IsObject then
      begin
        Child := Step.Patch.PutObject(Name);
        Push(TJsonObject(Before), TJsonObject(After), Child);
      end
      else
        Step.Patch.Put(Name, After.Clone);
    end;
  end;
end;

end.
