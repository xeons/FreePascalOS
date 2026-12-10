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
  Compiled built-ins shared by the realms of a runtime.

  An embedder's built-ins written in JavaScript (the web engine's
  platform scripts) are the same text in every realm, so their code is
  compiled once per runtime and run in each realm (TJsEngine.
  EvaluateSharedBuiltin). Compiled code holds nothing of the realm that
  compiled it: the functions a realm makes from it are its own objects
  with its own realm, globals are looked up in the running realm, and
  tagged templates (whose objects belong to a realm) are refused in
  shared sources (Js.ExpressionCompiler).

  What the code does keep between runs is its inline caches. Their
  shapes belong to the runtime; their holders, prototypes and globals
  belong to a realm, so every use checks them against the receiver (the
  interpreter compares the prototype it reaches, and a global entry
  only serves the realm whose global or lexical scope it names). A
  shared code does not keep those objects alive (CodeShared: TJsCode.
  Trace leaves them out); after each marking, the entries naming one
  that was not reached are cleared, so a closed frame's realm goes even
  though code it ran lives on.

  The table is the runtime's (TJsRuntime.SharedScripts), keyed by the
  identity of the source string and the file name; the entries live as
  long as the runtime.
}
unit Js.SharedScripts;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Heap,
  Js.Objects,
  Js.Runtime,
  Js.Functions;

type
  TJsSharedScripts = class
  private
    type
      TEntry = record
        Text: UnicodeString;
        FileName: string;
        Code: TJsCode;
      end;
    var
      FHeap: TJsHeap;
      FEntries: array of TEntry;
    procedure MarkRoots(Tracer: TJsTracer);
    function ClearDeadEntries(Tracer: TJsTracer; Phase: Integer): Boolean;
  public
    constructor Create(Heap: TJsHeap);
    destructor Destroy; override;
    { The code compiled from this very string (the same text object, not
      only equal text) and file name, or nil. }
    function Find(const Text: UnicodeString; const FileName: string): TJsCode;
    procedure Add(const Text: UnicodeString; const FileName: string; Code: TJsCode);
  end;

{ The runtime's table, made when first needed. }
function SharedScriptsOf(Runtime: TJsRuntime): TJsSharedScripts;

implementation

function SharedScriptsOf(Runtime: TJsRuntime): TJsSharedScripts;
begin
  if Runtime.SharedScripts = nil then
    Runtime.SharedScripts := TJsSharedScripts.Create(Runtime.Heap);
  Result := TJsSharedScripts(Runtime.SharedScripts);
end;

constructor TJsSharedScripts.Create(Heap: TJsHeap);
begin
  inherited Create;
  FHeap := Heap;
  FHeap.AddRootProvider(@MarkRoots);
  FHeap.AddWeakProcessor(@ClearDeadEntries);
end;

destructor TJsSharedScripts.Destroy;
begin
  FHeap.RemoveRootProvider(@MarkRoots);
  FHeap.RemoveWeakProcessor(@ClearDeadEntries);
  inherited Destroy;
end;

function TJsSharedScripts.Find(const Text: UnicodeString; const FileName: string): TJsCode;
var
  Index: Integer;
begin
  for Index := 0 to High(FEntries) do
    if (Pointer(FEntries[Index].Text) = Pointer(Text)) and (FEntries[Index].FileName = FileName) then
      Exit(FEntries[Index].Code);
  Result := nil;
end;

procedure TJsSharedScripts.Add(const Text: UnicodeString; const FileName: string; Code: TJsCode);
begin
  SetLength(FEntries, Length(FEntries) + 1);
  FEntries[High(FEntries)].Text := Text;
  FEntries[High(FEntries)].FileName := FileName;
  FEntries[High(FEntries)].Code := Code;
end;

procedure TJsSharedScripts.MarkRoots(Tracer: TJsTracer);
var
  Index: Integer;
begin
  for Index := 0 to High(FEntries) do
    Tracer.MarkCell(FEntries[Index].Code);
end;

function EntryIsDead(constref Entry: TJsPropertyCache): Boolean;
begin
  Result := ((Entry.Holder <> nil) and not Entry.Holder.Marked) or
    ((Entry.Prototype <> nil) and not Entry.Prototype.Marked);
end;

procedure ClearCode(Code: TJsCode);
var
  Index, Inner: Integer;
begin
  for Index := 0 to High(Code.Caches) do
  begin
    if EntryIsDead(Code.Caches[Index]) then
    begin
      Code.Caches[Index].Shape := nil;
      Code.Caches[Index].Holder := nil;
      Code.Caches[Index].HolderShape := nil;
      Code.Caches[Index].NewShape := nil;
      Code.Caches[Index].Prototype := nil;
    end;
    if Code.Caches[Index].Extra <> nil then
      for Inner := 0 to 2 do
        if EntryIsDead(Code.Caches[Index].Extra^.Entries[Inner]) then
        begin
          Code.Caches[Index].Extra^.Entries[Inner].Shape := nil;
          Code.Caches[Index].Extra^.Entries[Inner].Holder := nil;
          Code.Caches[Index].Extra^.Entries[Inner].HolderShape := nil;
          Code.Caches[Index].Extra^.Entries[Inner].NewShape := nil;
          Code.Caches[Index].Extra^.Entries[Inner].Prototype := nil;
        end;
  end;
  for Index := 0 to High(Code.Functions) do
    if Code.Functions[Index] <> nil then
      ClearCode(Code.Functions[Index]);
end;

function TJsSharedScripts.ClearDeadEntries(Tracer: TJsTracer; Phase: Integer): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Phase <> 1 then
    Exit;
  for Index := 0 to High(FEntries) do
    ClearCode(FEntries[Index].Code);
end;

end.
