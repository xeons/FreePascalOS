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
  User activation across a page's windows (HTML Standard "User
  activation"). Each script context is a window and keeps its state
  (TBindingContext.UserActivation, Web.UserActivation); an isolated
  world uses its page's.

  - NotifyUserActivation, the activation notification steps: a trusted
    key or button press in a window's document (Web.Dom's
    UserActivationTriggered, before the event is dispatched) activates
    that window, the windows of its ancestor frames, and the windows of
    its descendant frames whose documents are same origin with it.
  - ConsumeUserActivation: what a pop-up, fullscreen and the like do
    with the activation they were allowed by: every window of the
    top-level window's frame tree loses its transient activation (sticky
    activation stays).
  - ConsumeHistoryActionUserActivation: the same for history-action
    activation.

  Frames without scripts have no window state here: a press in one does
  not reach its ancestors.
}
unit Web.Script.UserActivation;

{$mode objfpc}
{$H+}

interface

uses
  Web.Bindings.Context;

{ The context whose state stands for Context's window. }
function ActivationWindow(Context: TBindingContext): TBindingContext;
procedure NotifyUserActivation(Context: TBindingContext);
function WindowHasStickyActivation(Context: TBindingContext): Boolean;
function WindowHasTransientActivation(Context: TBindingContext): Boolean;
function WindowHasHistoryActionActivation(Context: TBindingContext): Boolean;
procedure ConsumeUserActivation(Context: TBindingContext);
procedure ConsumeHistoryActionUserActivation(Context: TBindingContext);
{ Whether the window has transient activation, used up if so (what a
  new pop-up does). }
function ConsumeTransientActivation(Context: TBindingContext): Boolean;

implementation

uses
  Web.Origins,
  Web.UserActivation;

function ActivationWindow(Context: TBindingContext): TBindingContext;
begin
  Result := Context;
  if Result.PageWorld <> nil then
    Result := Result.PageWorld;
end;

{ Activates Context's same origin descendants (with Origin's document). }
procedure ActivateSameOriginDescendants(Context, Origin: TBindingContext);
var
  Index: Integer;
  Child: TBindingContext;
begin
  for Index := 0 to Context.FrameCount - 1 do
  begin
    Child := Context.FrameAt(Index);
    if Child = nil then
      Continue;
    if DocumentsSameOrigin(Child.Document, Origin.Document) then
      ActivateWindowState(Child.UserActivation);
    ActivateSameOriginDescendants(Child, Origin);
  end;
end;

procedure NotifyUserActivation(Context: TBindingContext);
var
  Window, Ancestor: TBindingContext;
begin
  Window := ActivationWindow(Context);
  if Window.Closed then
    Exit;
  ActivateWindowState(Window.UserActivation);
  Ancestor := Window.ParentContext;
  while Ancestor <> nil do
  begin
    ActivateWindowState(Ancestor.UserActivation);
    Ancestor := Ancestor.ParentContext;
  end;
  ActivateSameOriginDescendants(Window, Window);
end;

function WindowHasStickyActivation(Context: TBindingContext): Boolean;
begin
  Result := HasStickyActivation(ActivationWindow(Context).UserActivation);
end;

function WindowHasTransientActivation(Context: TBindingContext): Boolean;
begin
  Result := HasTransientActivation(ActivationWindow(Context).UserActivation);
end;

function WindowHasHistoryActionActivation(Context: TBindingContext): Boolean;
begin
  Result := HasHistoryActionActivation(ActivationWindow(Context).UserActivation);
end;

type
  TWindowStateChange = procedure(var State: TUserActivationState);

{ Change applied to Context's window and every window below it. }
procedure ChangeTree(Context: TBindingContext; Change: TWindowStateChange);
var
  Index: Integer;
  Child: TBindingContext;
begin
  Change(Context.UserActivation);
  for Index := 0 to Context.FrameCount - 1 do
  begin
    Child := Context.FrameAt(Index);
    if Child <> nil then
      ChangeTree(Child, Change);
  end;
end;

procedure ConsumeUserActivation(Context: TBindingContext);
var
  Window: TBindingContext;
begin
  Window := ActivationWindow(Context);
  if Window.Closed then
    Exit;
  ChangeTree(Window.TopContext, @ConsumeWindowActivation);
end;

procedure ConsumeHistoryActionUserActivation(Context: TBindingContext);
var
  Window: TBindingContext;
begin
  Window := ActivationWindow(Context);
  if Window.Closed then
    Exit;
  ChangeTree(Window.TopContext, @ConsumeWindowHistoryActionActivation);
end;

function ConsumeTransientActivation(Context: TBindingContext): Boolean;
begin
  Result := WindowHasTransientActivation(Context);
  if Result then
    ConsumeUserActivation(Context);
end;

end.
