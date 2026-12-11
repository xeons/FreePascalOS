{
  Isolated worlds, as browsers give extensions' content scripts: a
  script context over a page's document and window whose globals,
  built-ins and DOM wrappers are its own. It is a realm in the page's
  engine (one heap, so the collector sees both), made with
  TScriptContext.CreateIsolatedWorld:

  - the same nodes get other wrapper objects (the world keeps them in a
    map of its own), so what the page puts on Element.prototype or on a
    node's wrapper is not seen there, and the other way round; changes
    to the DOM itself are seen by both;
  - listeners either world adds are called for the same events, each
    in its own realm with its own event object;
  - its timers and mutation observers work; it runs no script elements,
    fires no slotchange or selectionchange of its own, compiles no
    event handler attributes, and gets no style sheet objects or canvas
    rendering contexts (those keep one wrapper, the page's);
  - requestAnimationFrame callbacks of the world do not run.

  A page gets at most one isolated world, made on first use; the page's
  context frees it after its own engine (the world's wrappers are cells
  of the page's heap), as it frees its frames.
}
unit Web.Script.IsolatedWorlds;

{$mode objfpc}
{$H+}

interface

uses
  Web.Bindings.Context,
  Web.Script.Context;

{ Page's isolated world, made when Create and there is none (nil when
  not). }
function IsolatedWorldOf(Page: TBindingContext; Create: Boolean = True): TScriptContext;
{ Runs Code in Page's isolated world; False with ErrorText when it threw. }
function RunInIsolatedWorld(Page: TBindingContext; const Code, Url: string; out ErrorText: string): Boolean;

implementation

uses
  Classes,
  Js.Values;

var
  Pages: TList;
  Worlds: TList;
  HookInstalled: Boolean;

{ The page context frees its world (after its engine); here the pair is
  only forgotten when either goes. }
procedure ContextGoing(Context: TBindingContext);
var
  Index: Integer;
begin
  Index := Pages.IndexOf(Context);
  if Index < 0 then
    Index := Worlds.IndexOf(Context);
  if Index >= 0 then
  begin
    Pages.Delete(Index);
    Worlds.Delete(Index);
  end;
end;

function IsolatedWorldOf(Page: TBindingContext; Create: Boolean): TScriptContext;
var
  Index: Integer;
begin
  Result := nil;
  Index := Pages.IndexOf(Page);
  if Index >= 0 then
    Exit(TScriptContext(Worlds[Index]));
  if not Create or (Page = nil) or Page.IsolatedWorld then
    Exit;
  if not HookInstalled then
  begin
    AddContextGoingHook(@ContextGoing);
    HookInstalled := True;
  end;
  Result := TScriptContext.CreateIsolatedWorld(Page);
  if Page is TScriptContext then
    Result.OnConsoleMessage := TScriptContext(Page).OnConsoleMessage;
  Pages.Add(Page);
  Worlds.Add(Result);
end;

function RunInIsolatedWorld(Page: TBindingContext; const Code, Url: string; out ErrorText: string): Boolean;
var
  World: TScriptContext;
  Value: TJsValue;
begin
  ErrorText := '';
  World := IsolatedWorldOf(Page);
  if World = nil then
    Exit(False);
  World.EnterScript;
  try
    Result := World.Engine.TryEvaluate(Code, Url, Value, ErrorText);
  finally
    World.LeaveScript;
  end;
end;

initialization
  Pages := TList.Create;
  Worlds := TList.Create;
finalization
  Pages.Free;
  Worlds.Free;
end.
