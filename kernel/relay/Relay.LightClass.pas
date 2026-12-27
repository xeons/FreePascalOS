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
  A keyboard light published by a user-mode driver (a QMK keyboard's,
  over VIA): registered with Io.KeyboardBacklight when the driver
  publishes it (DriverClassEventLightPublished, with its name and level).

  Io.KeyboardBacklight calls the light's routines with its mutex held,
  from whatever thread sets the backlight; they never wait for the
  driver host. Setting notes the level wanted and wakes the worker,
  which sends DriverControlLightSet (one at a time; a newer level
  replaces a waiting one) and says True; reading answers the level the
  driver last reported and asks for a fresh one (DriverControlLightGet),
  so the platform thread's refresh sees a level changed on the keyboard
  one refresh later.

  After a restart the level last set is sent again ("lights: the last
  values set are applied again by the relay"); the driver publishing
  the light again changes nothing else. After a removal the light is
  taken back.
}
unit Relay.LightClass;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Relay.Types;

function InitializeLightClass(Relay: PRelay): Boolean;
procedure TakeLightEvent(Relay: PRelay; const Event: TAbiDriverClassEvent);
procedure LightInstanceRunning(Relay: PRelay);
procedure ServeLightClass(Relay: PRelay);
procedure WithdrawLightClass(Relay: PRelay);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Io.Manager,
  Io.KeyboardBacklight,
  Relay.Requests;

type
  PLightState = ^TLightState;
  TLightState = record
    Relay: PRelay;
    Lock: TSpinLock;
    Registered: Boolean;
    Name: array[0..KeyboardBacklightNameLength - 1] of Char;
    { Guarded by Lock: the level wanted (-1 none yet), whether it still
      has to be sent, the level the driver last said, whether a read is
      wanted. }
    Wanted: LongInt;
    WantedOwed: Boolean;
    Known: LongWord;
    ReadOwed: Boolean;
    SetRequest: TIoRequest;
    SetInFlight: Boolean;
    GetRequest: TIoRequest;
    GetInFlight: Boolean;
  end;

function LightOf(Relay: PRelay): PLightState;
begin
  Result := PLightState(Relay^.ClassPart);
end;

function InitializeLightClass(Relay: PRelay): Boolean;
var
  Light: PLightState;
begin
  if Relay^.ClassPart = nil then
    Relay^.ClassPart := AllocateZeroedKernelMemory(SizeOf(TLightState))
  else
    FillMemory(Relay^.ClassPart, SizeOf(TLightState), 0);
  Light := LightOf(Relay);
  if Light = nil then
    Exit(False);
  Light^.Relay := Relay;
  InitializeSpinLock(Light^.Lock);
  Light^.Wanted := -1;
  Result := True;
end;

{ --- Io.KeyboardBacklight's routines (its mutex held; no wait) ------------ }

function SetLight(Context: Pointer; Percent: LongWord): Boolean;
var
  Light: PLightState;
  PreviousLevel: TPriorityLevel;
begin
  Light := PLightState(Context);
  PreviousLevel := AcquireSpinLock(Light^.Lock);
  Light^.Wanted := LongInt(Percent);
  Light^.WantedOwed := True;
  ReleaseSpinLock(Light^.Lock, PreviousLevel);
  SignalEvent(Light^.Relay^.Work);
  Result := True;
end;

function GetLight(Context: Pointer; out Percent: LongWord): Boolean;
var
  Light: PLightState;
  PreviousLevel: TPriorityLevel;
begin
  Light := PLightState(Context);
  PreviousLevel := AcquireSpinLock(Light^.Lock);
  Percent := Light^.Known;
  Light^.ReadOwed := True;
  ReleaseSpinLock(Light^.Lock, PreviousLevel);
  SignalEvent(Light^.Relay^.Work);
  Result := True;
end;

{ --- Completions (the worker) -------------------------------------------- }

procedure SetDone(Request: PIoRequest);
var
  Light: PLightState;
begin
  Light := PLightState(Request^.CompletionContext);
  Light^.SetInFlight := False;
  { Not taken (the instance ended first): sent again by the next one. }
  if (Request^.Status <> ErrorNone) and (Request^.Status <> ErrorNoDevice) then
    Light^.WantedOwed := True;
  SignalEvent(Light^.Relay^.Work);
end;

procedure GetDone(Request: PIoRequest);
var
  Light: PLightState;
begin
  Light := PLightState(Request^.CompletionContext);
  Light^.GetInFlight := False;
  if (Request^.Status = ErrorNone) and (Request^.Information >= 0) and (Request^.Information <= 100) then
    Light^.Known := LongWord(Request^.Information);
end;

procedure Send(Light: PLightState; var Request: TIoRequest; Code: QWord; Argument: QWord;
  Done: TCompletionRoutine; var InFlight: Boolean);
begin
  FillMemory(@Request, SizeOf(TIoRequest), 0);
  Request.Operation := IoFunctionControl;
  Request.Device := Light^.Relay^.ClassDevice;
  Request.ControlCode := Code;
  Request.ControlArgument := Argument;
  Request.Status := StatusPending;
  Request.CompletionRoutine := Done;
  Request.CompletionContext := Light;
  InFlight := True;
  if SendRelayRequest(Light^.Relay, Request) <> StatusPending then
    InFlight := False;
end;

procedure ServeLightClass(Relay: PRelay);
var
  Light: PLightState;
  PreviousLevel: TPriorityLevel;
  Level: LongInt;
  ReadWanted: Boolean;
begin
  Light := LightOf(Relay);
  if Light = nil then
    Exit;
  Level := -1;
  ReadWanted := False;
  PreviousLevel := AcquireSpinLock(Light^.Lock);
  if Light^.WantedOwed and not Light^.SetInFlight and (Light^.Wanted >= 0) then
  begin
    Light^.WantedOwed := False;
    Level := Light^.Wanted;
  end;
  if Light^.ReadOwed and not Light^.GetInFlight then
  begin
    Light^.ReadOwed := False;
    ReadWanted := True;
  end;
  ReleaseSpinLock(Light^.Lock, PreviousLevel);
  if Level >= 0 then
  begin
    Light^.Known := LongWord(Level);
    Send(Light, Light^.SetRequest, DriverControlLightSet, QWord(Level), @SetDone, Light^.SetInFlight);
  end;
  if ReadWanted then
    Send(Light, Light^.GetRequest, DriverControlLightGet, 0, @GetDone, Light^.GetInFlight);
end;

procedure TakeLightEvent(Relay: PRelay; const Event: TAbiDriverClassEvent);
var
  Light: PLightState;
  Percent: LongWord;
begin
  Light := LightOf(Relay);
  if Light = nil then
    Exit;
  case Event.Kind of
    DriverClassEventLightPublished:
      begin
        Percent := Event.Percent;
        if Percent > 100 then
          Percent := 100;
        Light^.Known := Percent;
        if not Light^.Registered then
        begin
          CopyText(@Light^.Name[0], @Event.Name[0], KeyboardBacklightNameLength);
          Light^.Name[KeyboardBacklightNameLength - 1] := #0;
          Light^.Registered := True;
          RegisterKeyboardLight(@Light^.Name[0], @SetLight, @GetLight, Light, Percent);
        end;
      end;
    DriverClassEventLightLostLevel:
      if Light^.Registered then
        KeyboardLightLostLevel(Light);
  end;
end;

procedure LightInstanceRunning(Relay: PRelay);
var
  Light: PLightState;
  PreviousLevel: TPriorityLevel;
begin
  Light := LightOf(Relay);
  if Light = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Light^.Lock);
  if Light^.Wanted >= 0 then
    Light^.WantedOwed := True;
  ReleaseSpinLock(Light^.Lock, PreviousLevel);
end;

procedure WithdrawLightClass(Relay: PRelay);
var
  Light: PLightState;
begin
  Light := LightOf(Relay);
  if (Light = nil) or not Light^.Registered then
    Exit;
  Light^.Registered := False;
  RemoveKeyboardLight(Light);
end;

end.
