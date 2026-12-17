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
  The engine's own timers (Atomics.waitAsync's timeouts, kept by each
  realm: Js.Platform) as tasks of the window's event loop: when a realm
  gets one, a timer task is scheduled for when it is due, which runs
  the realm's due timers and then a microtask checkpoint. Realms of no
  window (workers) keep theirs until notified.
}
unit Web.Script.EngineTimers;

{$mode objfpc}
{$H+}

interface

implementation

uses
  Js.Platform,
  Js.Objects,
  Js.Engine,
  Web.EventLoop,
  Web.EventLoop.Tasks,
  Web.Bindings.Context,
  Web.Script.ContextTasks;

type
  TEngineTimerTask = class(TWebTask)
  private
    FRealm: TJsRealm;
  public
    constructor Create(Realm: TJsRealm);
    procedure Run; override;
  end;

constructor TEngineTimerTask.Create(Realm: TJsRealm);
begin
  inherited Create;
  FRealm := Realm;
end;

procedure TEngineTimerTask.Run;
var
  Context: TBindingContext;
begin
  { The realm is looked for again: its window may have gone. }
  Context := ContextOfRealm(FRealm);
  if (Context = nil) or Context.Closed then
    Exit;
  Context.Engine.Realm.RunDueTimers;
  Context.PerformMicrotaskCheckpoint;
end;

procedure EngineTimerAdded(Realm: TObject; Due: Double);
var
  Context: TBindingContext;
  Loop: TEventLoop;
  Task: TEngineTimerTask;
begin
  Context := ContextOfRealm(TJsRealm(Realm));
  if Context = nil then
    Exit;
  Loop := ContextLoop(Context);
  if Loop = nil then
    Exit;
  Task := TEngineTimerTask.Create(TJsRealm(Realm));
  Task.Source := TaskSourceTimer;
  Loop.ScheduleTask(Task, Due - JsMonotonicTime());
end;

initialization
  JsTimerAdded := @EngineTimerAdded;
end.
