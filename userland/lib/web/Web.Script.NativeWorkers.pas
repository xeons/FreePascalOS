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
  The natives behind dedicated workers (platform/65-workers.js): a
  worker's global scope is a bare realm of the window's runtime (its
  own built-ins, no DOM), on the window's thread - its scripts run in
  tasks between the page's, its jobs at the window's microtask
  checkpoints (TBindingContext.WorkerEngines).

    natives.workerRealm()                  the new realm's global object
    natives.workerEvaluate(global, source, url)
                                           runs a script there: undefined,
                                           or the uncaught error's text
    natives.workerClose(global)            the realm stops (terminate())
    natives.workerEvaluateModule(global, source, url)
                                           runs a module script there (a
                                           module worker): the promise of
                                           its evaluation, or the syntax
                                           error's text
    natives.workerModuleFetched(id, source)
                                           the answer to the platform's
                                           onWorkerModuleFetch(global, url,
                                           id): the module's text, or null
                                           when it could not be fetched

  A worker realm resolves module specifiers (static imports and
  import(), in module and classic workers) against the importing
  module's URL - URL-like ones only: workers have no import maps - and
  asks the platform to fetch each module (fetch(), CORS, as the worker
  script itself).
}
unit Web.Script.NativeWorkers;

{$mode objfpc}
{$H+}

interface

uses
  Js.Objects,
  Web.Bindings.Context;

procedure DefineWorkerNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Classes,
  Url.Records,
  Url.Parser,
  Js.Values,
  Js.Functions,
  Js.Engine,
  Web.Script.ImportMaps,
  Web.Script.ContextTasks;

type
  { The module resolver and fetcher of one worker realm. }
  TWorkerModules = class
  public
    Context: TBindingContext;
    Engine: TJsEngine;
    function Resolve(const Specifier, ReferrerKey: string; out Key: string): Boolean;
    procedure Fetch(Request: TJsModuleFetch);
  end;

  TPendingModuleFetch = record
    Id: Integer;
    Context: TBindingContext;
    Engine: TJsEngine;
    Request: TJsModuleFetch;
  end;

  { A pending fetch's id, and its answer (Failed or Source). }
  TModuleFetchNote = class
  public
    Id: Integer;
    Failed: Boolean;
    Source: string;
  end;

var
  WorkerModules: TList;
  PendingModuleFetches: array of TPendingModuleFetch;
  NextModuleFetchId: Integer;

function TWorkerModules.Resolve(const Specifier, ReferrerKey: string; out Key: string): Boolean;
var
  Base, Target: TUrlRecord;
begin
  Key := '';
  Result := ParseUrl(ReferrerKey, Base) and ParseUrlLike(Specifier, Base, Target);
  if Result then
    Key := SerializeUrl(Target);
end;

function PendingIndexOf(Context: TBindingContext; Id: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(PendingModuleFetches) do
    if (PendingModuleFetches[Index].Id = Id) and (PendingModuleFetches[Index].Context = Context) then
      Exit(Index);
  Result := -1;
end;

function TakePending(Index: Integer): TJsModuleFetch;
begin
  Result := PendingModuleFetches[Index].Request;
  PendingModuleFetches[Index] := PendingModuleFetches[High(PendingModuleFetches)];
  SetLength(PendingModuleFetches, Length(PendingModuleFetches) - 1);
end;

{ In a task of the window (never inside the worker realm's code that
  asked): the platform fetches the module. }
procedure AskForModule(Context: TBindingContext; Data: TObject);
var
  Index: Integer;
begin
  Index := PendingIndexOf(Context, TModuleFetchNote(Data).Id);
  if Index < 0 then
    Exit;
  if not Context.CallPlatform('onWorkerModuleFetch', [JsObjectValue(PendingModuleFetches[Index].Engine.GlobalObject),
    Context.TextValue(PendingModuleFetches[Index].Request.Key), JsInteger(TModuleFetchNote(Data).Id)]) then
  begin
    Index := PendingIndexOf(Context, TModuleFetchNote(Data).Id);
    if Index >= 0 then
      TakePending(Index).Fail('cannot load');
  end;
end;

{ In a task of the window: the module's text to its loader, whose jobs
  then run. }
procedure AnswerModule(Context: TBindingContext; Data: TObject);
var
  Index: Integer;
  Request: TJsModuleFetch;
  Note: TModuleFetchNote;
begin
  Note := TModuleFetchNote(Data);
  Index := PendingIndexOf(Context, Note.Id);
  if Index < 0 then
    Exit;
  Request := TakePending(Index);
  if Note.Failed then
    Request.Fail('cannot load ' + Request.Key)
  else
    Request.Succeed(Note.Source);
  Context.PerformMicrotaskCheckpoint;
end;

procedure TWorkerModules.Fetch(Request: TJsModuleFetch);
var
  Count: Integer;
  Note: TModuleFetchNote;
begin
  Inc(NextModuleFetchId);
  Count := Length(PendingModuleFetches);
  SetLength(PendingModuleFetches, Count + 1);
  PendingModuleFetches[Count].Id := NextModuleFetchId;
  PendingModuleFetches[Count].Context := Context;
  PendingModuleFetches[Count].Engine := Engine;
  PendingModuleFetches[Count].Request := Request;
  Note := TModuleFetchNote.Create;
  Note.Id := NextModuleFetchId;
  if not PostToContext(Context, @AskForModule, Note) then
    TakePending(Count).Fail('cannot load ' + Request.Key);
end;

function ModulesOf(Context: TBindingContext; Engine: TJsEngine): TWorkerModules;
var
  Index: Integer;
begin
  for Index := 0 to WorkerModules.Count - 1 do
    if TWorkerModules(WorkerModules[Index]).Engine = Engine then
      Exit(TWorkerModules(WorkerModules[Index]));
  Result := TWorkerModules.Create;
  Result.Context := Context;
  Result.Engine := Engine;
  WorkerModules.Add(Result);
  Engine.ModuleResolver := @Result.Resolve;
  Engine.ModuleFetcher := @Result.Fetch;
end;

const
  { At most this many worker realms per window (each costs its built-ins). }
  MaximumWorkers = 32;
  WorkerStackCapacity = 64 * 1024;
  WorkerMaximumFrames = 2000;

function Arg(Args: PJsValueArray; Count, Index: Integer): TJsValue; inline;
begin
  if Index < Count then
    Result := Args^[Index]
  else
    Result := JsUndefined;
end;

function WorkerIndexOf(Context: TBindingContext; Global: TJsValue): Integer;
var
  Index: Integer;
begin
  if JsIsObject(Global) then
    for Index := 0 to High(Context.WorkerEngines) do
      if JsObjectValue(Context.WorkerEngines[Index].GlobalObject) = Global then
        Exit(Index);
  Result := -1;
end;

function NativeWorkerRealm(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Options: TJsEngineOptions;
  Engine: TJsEngine;
begin
  Context := ContextOfRealm(R);
  if Length(Context.WorkerEngines) >= MaximumWorkers then
    Exit(Context.ThrowDomException('QuotaExceededError', 'Too many workers'));
  Options := TJsEngine.DefaultOptions;
  Options.StackCapacity := WorkerStackCapacity;
  Options.MaximumFrames := WorkerMaximumFrames;
  Engine := TJsEngine.CreateSharing(Context.Engine, Options);
  SetLength(Context.WorkerEngines, Length(Context.WorkerEngines) + 1);
  Context.WorkerEngines[High(Context.WorkerEngines)] := Engine;
  ModulesOf(Context, Engine);
  Result := JsObjectValue(Engine.GlobalObject);
end;

function NativeWorkerEvaluate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Index: Integer;
  Value: TJsValue;
  ErrorText: string;
begin
  Context := ContextOfRealm(R);
  Index := WorkerIndexOf(Context, Arg(Args, ArgCount, 0));
  if Index < 0 then
    Exit(Context.TextValue('not a worker'));
  if Context.WorkerEngines[Index].TryEvaluate(Context.Engine.ToText(Arg(Args, ArgCount, 1)),
     Context.Engine.ToText(Arg(Args, ArgCount, 2)), Value, ErrorText) then
    Result := JsUndefined
  else
    Result := Context.TextValue(ErrorText);
end;

function NativeWorkerClose(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Index: Integer;
begin
  Context := ContextOfRealm(R);
  Result := JsUndefined;
  Index := WorkerIndexOf(Context, Arg(Args, ArgCount, 0));
  if Index < 0 then
    Exit;
  { Its roots stop; the engine goes with the window (what script kept of
    it still works). }
  Context.WorkerEngines[Index].Detach;
end;

function NativeWorkerEvaluateModule(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Index: Integer;
begin
  Context := ContextOfRealm(R);
  Index := WorkerIndexOf(Context, Arg(Args, ArgCount, 0));
  if Index < 0 then
    Exit(Context.TextValue('not a worker'));
  try
    Result := Context.WorkerEngines[Index].EvaluateModule(Context.Engine.ToText(Arg(Args, ArgCount, 1)),
      Context.Engine.ToText(Arg(Args, ArgCount, 2)));
  except
    on Error: EJsError do
      Result := Context.TextValue(Error.Message);
  end;
end;

function NativeWorkerModuleFetched(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Note: TModuleFetchNote;
  Source: TJsValue;
begin
  Context := ContextOfRealm(R);
  Result := JsUndefined;
  Note := TModuleFetchNote.Create;
  Note.Id := Trunc(Context.Engine.ToNumber(Arg(Args, ArgCount, 0)));
  Source := Arg(Args, ArgCount, 1);
  Note.Failed := (Source = JsNull) or (Source = JsUndefined);
  if not Note.Failed then
    Note.Source := Context.Engine.ToText(Source);
  PostToContext(Context, @AnswerModule, Note);
end;

{ A context going: its worker realms' module state goes with it. }
procedure ContextGoing(Context: TBindingContext);
var
  Index: Integer;
begin
  for Index := High(PendingModuleFetches) downto 0 do
    if PendingModuleFetches[Index].Context = Context then
    begin
      PendingModuleFetches[Index] := PendingModuleFetches[High(PendingModuleFetches)];
      SetLength(PendingModuleFetches, Length(PendingModuleFetches) - 1);
    end;
  for Index := WorkerModules.Count - 1 downto 0 do
    if TWorkerModules(WorkerModules[Index]).Context = Context then
    begin
      TWorkerModules(WorkerModules[Index]).Free;
      WorkerModules.Delete(Index);
    end;
end;

procedure DefineWorkerNatives(Context: TBindingContext; Natives: TJsObject);
begin
  Context.Engine.DefineFunction(Natives, 'workerEvaluateModule', @NativeWorkerEvaluateModule, 3);
  Context.Engine.DefineFunction(Natives, 'workerModuleFetched', @NativeWorkerModuleFetched, 2);
  Context.Engine.DefineFunction(Natives, 'workerRealm', @NativeWorkerRealm, 0);
  Context.Engine.DefineFunction(Natives, 'workerEvaluate', @NativeWorkerEvaluate, 3);
  Context.Engine.DefineFunction(Natives, 'workerClose', @NativeWorkerClose, 1);
end;

initialization
  WorkerModules := TList.Create;
  AddContextGoingHook(@ContextGoing);
finalization
  FreeAndNil(WorkerModules);
end.
