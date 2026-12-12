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
  Explicit resource management: a list of disposable resources (the
  specification's DisposeCapability), shared by using and await using
  declarations (the interpreter's opDispose* instructions) and by
  DisposableStack and AsyncDisposableStack.

  Disposal (DisposeResources) goes through the list from the last
  resource added, a step at a time: DisposeStep calls dispose methods
  until one gives a value to await (an async-dispose method's result,
  or the await an await using of null still owes) and returns it, or
  the list is done. The caller awaits the value and steps again; a
  rejection is recorded with RecordDisposalError. Errors are kept in
  the list: the first one thrown, later ones as SuppressedErrors
  wrapping what was thrown before.
}
unit Js.Disposal;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Values,
  Js.Heap,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations;

type
  TJsDisposeHint = (dhSync, dhAsync);

  { How a resource's method is called. }
  TJsDisposeCall = (
    { Method called with the value as this. }
    dcMethod,
    { An await using of a value with only Symbol.dispose: called with the
      value as this, its result ignored, then awaited as undefined. }
    dcSyncAsAsync,
    { DisposableStack.prototype.adopt: Method(Value), this undefined. }
    dcAdopt);

  TJsDisposableResource = record
    Value: TJsValue;
    Method: TJsValue;
    Hint: TJsDisposeHint;
    Call: TJsDisposeCall;
  end;

  TJsDisposableResources = class(TJsObject)
  public
    Resources: array of TJsDisposableResource;
    Count: Integer;
    { The next resource to dispose plus one, while disposing. }
    Position: Integer;
    Disposing: Boolean;
    NeedsAwait: Boolean;
    HasAwaited: Boolean;
    { The completion so far: an error thrown (by the code the resources
      were used in, or by a dispose method). }
    HasError: Boolean;
    Error: TJsValue;
    procedure Trace(Tracer: TJsTracer); override;
    procedure Append(const Value, Method: TJsValue; Hint: TJsDisposeHint; Call: TJsDisposeCall);
    { Hands the resources over to Target (DisposableStack.prototype.move)
      and empties this list. }
    procedure MoveTo(Target: TJsDisposableResources);
  end;

function NewDisposableResources(R: TJsRealm): TJsDisposableResources;
{ AddDisposableResource(V, hint) of a using declaration or use(): null
  and undefined are skipped by using (an await using still owes an
  await), any other value needs its dispose method. False: thrown. }
function AddDisposableResource(R: TJsRealm; List: TJsDisposableResources; Value: TJsValue;
  Hint: TJsDisposeHint): Boolean;
{ The completion the resources are disposed with is a throw. }
procedure RecordDisposalError(R: TJsRealm; List: TJsDisposableResources; Error: TJsValue);
{ Starts disposing (the list is emptied when done). }
procedure BeginDisposal(List: TJsDisposableResources);
{ True: AwaitValue must be awaited before the next step (a rejection
  goes to RecordDisposalError). False: every resource is disposed. }
function DisposeStep(R: TJsRealm; List: TJsDisposableResources; out AwaitValue: TJsValue): Boolean;
{ After the last step: throws the error the disposal ends with (False),
  or True when there is none. }
function FinishDisposal(R: TJsRealm; List: TJsDisposableResources): Boolean;

implementation

procedure TJsDisposableResources.Trace(Tracer: TJsTracer);
var
  Index: Integer;
begin
  inherited Trace(Tracer);
  for Index := 0 to Count - 1 do
  begin
    Tracer.MarkValue(Resources[Index].Value);
    Tracer.MarkValue(Resources[Index].Method);
  end;
  Tracer.MarkValue(Error);
end;

procedure TJsDisposableResources.Append(const Value, Method: TJsValue; Hint: TJsDisposeHint;
  Call: TJsDisposeCall);
begin
  if Count >= System.Length(Resources) then
    SetLength(Resources, Count * 2 + 4);
  Resources[Count].Value := Value;
  Resources[Count].Method := Method;
  Resources[Count].Hint := Hint;
  Resources[Count].Call := Call;
  Inc(Count);
end;

procedure TJsDisposableResources.MoveTo(Target: TJsDisposableResources);
begin
  Target.Resources := Resources;
  Target.Count := Count;
  Resources := nil;
  Count := 0;
end;

function NewDisposableResources(R: TJsRealm): TJsDisposableResources;
begin
  Result := TJsDisposableResources(R.NewObjectOfClass(TJsDisposableResources, nil, ocObject));
  Result.Error := JsUndefined;
end;

{ GetDisposeMethod: Symbol.asyncDispose for an async hint, falling back
  on Symbol.dispose. Method is undefined when there is none. }
function GetDisposeMethod(R: TJsRealm; Value: TJsValue; Hint: TJsDisposeHint; out Method: TJsValue;
  out Call: TJsDisposeCall): Boolean;
begin
  Call := dcMethod;
  if Hint = dhAsync then
  begin
    Method := GetMethod(R, Value, R.Runtime.SymbolValue(wsAsyncDispose));
    if Method = JsException then
      Exit(False);
    if Method <> JsUndefined then
      Exit(True);
    Call := dcSyncAsAsync;
  end;
  Method := GetMethod(R, Value, R.Runtime.SymbolValue(wsDispose));
  Result := Method <> JsException;
end;

function AddDisposableResource(R: TJsRealm; List: TJsDisposableResources; Value: TJsValue;
  Hint: TJsDisposeHint): Boolean;
var
  Method: TJsValue;
  Call: TJsDisposeCall;
begin
  if JsIsNullish(Value) then
  begin
    if Hint = dhAsync then
      List.Append(JsUndefined, JsUndefined, Hint, dcMethod);
    Exit(True);
  end;
  if not JsIsObject(Value) then
  begin
    R.ThrowTypeError(ValueToPascal(R, Value) + ' is not an object: it cannot be disposed');
    Exit(False);
  end;
  if not GetDisposeMethod(R, Value, Hint, Method, Call) then
    Exit(False);
  if Method = JsUndefined then
  begin
    if Hint = dhAsync then
      R.ThrowTypeError('The object has neither a Symbol.asyncDispose nor a Symbol.dispose method')
    else
      R.ThrowTypeError('The object has no Symbol.dispose method');
    Exit(False);
  end;
  List.Append(Value, Method, Hint, Call);
  Result := True;
end;

procedure RecordDisposalError(R: TJsRealm; List: TJsDisposableResources; Error: TJsValue);
var
  Suppressed: TJsObject;
begin
  if List.HasError then
  begin
    Suppressed := R.NewError(ekSuppressed, '');
    Suppressed.DefineData(R, R.Intern('error'), Error, PropertyHidden);
    Suppressed.DefineData(R, R.Intern('suppressed'), List.Error, PropertyHidden);
    Error := JsObjectValue(Suppressed);
  end;
  List.Error := Error;
  List.HasError := True;
end;

procedure BeginDisposal(List: TJsDisposableResources);
begin
  List.Disposing := True;
  List.Position := List.Count;
  List.NeedsAwait := False;
  List.HasAwaited := False;
end;

function DisposeStep(R: TJsRealm; List: TJsDisposableResources; out AwaitValue: TJsValue): Boolean;
var
  Resource: TJsDisposableResource;
  Outcome: TJsValue;
begin
  AwaitValue := JsUndefined;
  while List.Position > 0 do
  begin
    Resource := List.Resources[List.Position - 1];
    if (Resource.Hint = dhSync) and List.NeedsAwait and not List.HasAwaited then
    begin
      List.NeedsAwait := False;
      Exit(True);
    end;
    Dec(List.Position);
    if Resource.Method = JsUndefined then
    begin
      List.NeedsAwait := True;
      Continue;
    end;
    if Resource.Call = dcAdopt then
      Outcome := R.Call(Resource.Method, JsUndefined, @Resource.Value, 1)
    else
      Outcome := R.Call(Resource.Method, Resource.Value, nil, 0);
    if Outcome = JsException then
    begin
      if R.Runtime.Terminating then
        Exit(False);
      RecordDisposalError(R, List, R.Runtime.TakeException);
      { The wrapper of a sync method returns a rejected promise. }
      if Resource.Call = dcSyncAsAsync then
      begin
        List.HasAwaited := True;
        Exit(True);
      end;
      Continue;
    end;
    if Resource.Hint = dhAsync then
    begin
      List.HasAwaited := True;
      if Resource.Call <> dcSyncAsAsync then
        AwaitValue := Outcome;
      Exit(True);
    end;
  end;
  if List.NeedsAwait and not List.HasAwaited then
  begin
    List.NeedsAwait := False;
    List.HasAwaited := True;
    Exit(True);
  end;
  List.Resources := nil;
  List.Count := 0;
  List.Disposing := False;
  Result := False;
end;

function FinishDisposal(R: TJsRealm; List: TJsDisposableResources): Boolean;
var
  Error: TJsValue;
begin
  if not List.HasError then
    Exit(True);
  Error := List.Error;
  List.HasError := False;
  List.Error := JsUndefined;
  R.Throw(Error);
  Result := False;
end;

end.
