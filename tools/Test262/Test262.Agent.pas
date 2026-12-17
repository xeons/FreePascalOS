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
}

{
  $262.agent for the one agent there is: setTimeout (the host's timers,
  also a global), monotonicNow and sleep. What needs other agents (start, broadcast,
  getReport, receiveBroadcast, report, leaving) throws; the runner skips
  the tests that use it.

  The event loop runs the realms' jobs, then the timers due (the host's
  and the engine's own, Atomics.waitAsync's timeouts), sleeping until
  the next is due, until none is left or the time given is up.
}
unit Test262.Agent;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Objects,
  Js.Engine;

{ Defines $262.agent on Host (the $262 object of Engine). }
procedure InstallAgent(Engine: TJsEngine; Host: TJsObject);
{ Runs the jobs and timers of Engines (sharing one runtime); False when
  one threw (the exception is left pending). }
function RunEventLoop(const Engines: array of TJsEngine; TimeLimitMilliseconds: Double): Boolean;

implementation

uses
  SysUtils,
  Js.Platform,
  Js.Functions,
  Js.Operations,
  Js.Conversions;

type
  THostTimer = record
    Due: Double;
    { The callback, protected in OwnerEngine. }
    Handle: Integer;
    OwnerEngine: TJsEngine;
    Realm: TJsRealm;
  end;

var
  Timers: array of THostTimer;
  { The engine each realm defining $262.agent belongs to. }
  AgentEngines: array of TJsEngine;

function EngineOfRealm(R: TJsRealm): TJsEngine;
var
  Index: Integer;
begin
  for Index := 0 to High(AgentEngines) do
    if AgentEngines[Index].Realm = R then
      Exit(AgentEngines[Index]);
  Result := nil;
end;

{ $262.agent.setTimeout(callback, delay) }
function AgentSetTimeout(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Callback: TJsValue;
  Delay: Double;
  Position: Integer;
  Timer: THostTimer;
begin
  Callback := Arg(Args, ArgCount, 0);
  if not JsIsCallable(Callback) then
    Exit(R.ThrowTypeError('setTimeout needs a function'));
  if not ToDouble(R, Arg(Args, ArgCount, 1), Delay) then
    Exit(JsException);
  if IsNaNDouble(Delay) or (Delay < 0) then
    Delay := 0;
  Timer.Due := JsMonotonicTime() + Delay;
  Timer.OwnerEngine := EngineOfRealm(R);
  Timer.Handle := Timer.OwnerEngine.Protect(Callback);
  Timer.Realm := R;
  { In the order due; equal ones in the order set. }
  SetLength(Timers, Length(Timers) + 1);
  Position := High(Timers);
  while (Position > 0) and (Timers[Position - 1].Due > Timer.Due) do
  begin
    Timers[Position] := Timers[Position - 1];
    Dec(Position);
  end;
  Timers[Position] := Timer;
  Result := JsUndefined;
end;

function AgentMonotonicNow(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsNumber(JsMonotonicTime());
end;

function AgentSleep(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Delay: Double;
begin
  if not ToDouble(R, Arg(Args, ArgCount, 0), Delay) then
    Exit(JsException);
  if Delay > 0 then
    Sleep(Trunc(Delay));
  Result := JsUndefined;
end;

function AgentWithoutOthers(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := R.ThrowTypeError('$262.agent: there are no other agents');
end;

procedure InstallAgent(Engine: TJsEngine; Host: TJsObject);
const
  OthersOnly: array[0..5] of string = ('start', 'broadcast', 'getReport', 'receiveBroadcast', 'report',
    'leaving');
var
  Agent: TJsObject;
  Index: Integer;
begin
  SetLength(AgentEngines, Length(AgentEngines) + 1);
  AgentEngines[High(AgentEngines)] := Engine;
  Agent := Engine.NewObject;
  Engine.DefineFunction(Agent, 'setTimeout', @AgentSetTimeout, 2);
  Engine.DefineFunction(Agent, 'monotonicNow', @AgentMonotonicNow, 0);
  Engine.DefineFunction(Agent, 'sleep', @AgentSleep, 1);
  for Index := 0 to High(OthersOnly) do
    Engine.DefineFunction(Agent, OthersOnly[Index], @AgentWithoutOthers, 0);
  Engine.DefineValue(Host, 'agent', JsObjectValue(Agent));
  { A global setTimeout as well: atomicsHelper.js would otherwise make
    one out of promise jobs (which keeps the job queue from emptying). }
  Engine.DefineFunction(Engine.GlobalObject, 'setTimeout', @AgentSetTimeout, 2);
end;

function RunEventLoop(const Engines: array of TJsEngine; TimeLimitMilliseconds: Double): Boolean;
var
  Start, Next, Now: Double;
  Index: Integer;
  Timer: THostTimer;
  Callback: TJsValue;
begin
  Start := JsMonotonicTime();
  repeat
    for Index := 0 to High(Engines) do
      if not Engines[Index].Realm.RunJobs then
        Exit(False);
    Next := BitsDouble(JsPositiveInfinityBits);
    if Length(Timers) > 0 then
      Next := Timers[0].Due;
    for Index := 0 to High(Engines) do
      if Engines[Index].Realm.NextTimerDue < Next then
        Next := Engines[Index].Realm.NextTimerDue;
    if not IsFiniteDouble(Next) or (Next - Start > TimeLimitMilliseconds) then
      Exit(True);
    Now := JsMonotonicTime();
    if Next > Now then
      Sleep(Trunc(Next - Now) + 1);
    { One host timer a turn: one it sets runs on a later turn, after
      the engine's timers due by then. }
    Now := JsMonotonicTime();
    for Index := 0 to High(Engines) do
      Engines[Index].Realm.RunDueTimers;
    if (Length(Timers) > 0) and (Timers[0].Due <= Now) then
    begin
      Timer := Timers[0];
      Delete(Timers, 0, 1);
      Callback := Timer.OwnerEngine.Protected(Timer.Handle);
      Timer.OwnerEngine.Unprotect(Timer.Handle);
      if Timer.Realm.Call(Callback, JsUndefined, nil, 0) = JsException then
        Exit(False);
      { Its jobs run before the next timer. }
      if not Timer.Realm.RunJobs then
        Exit(False);
    end;
  until False;
end;

end.
