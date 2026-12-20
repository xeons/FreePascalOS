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
  The keyboard backlight: every light that drivers register (a QMK
  keyboard module's over VIA, Drivers.QmkKeyboardBacklight; the
  Framework embedded controller's PWM, Drivers.FrameworkUsbPorts), set
  together in percent (0-100).

  A level set is kept as the one wanted: a light registered later (a
  keyboard module put in) gets it at once. The keyboards' own keys
  (Fn+Space on the Framework Laptop 16) change their level without
  telling: RefreshKeyboardBacklight (the platform thread, every few
  seconds) reads them back. The first light's level is the one shown.

  Lights call in and out from their drivers' threads; everything here
  is at passive level under one mutex (held across a light's routine,
  so a light is not removed while it runs).
}
unit Io.KeyboardBacklight;

{$mode objfpc}

interface

const
  KeyboardBacklightNameLength = 48;

type
  { Sets the light (0-100); False if it failed. }
  TKeyboardLightSetter = function(Context: Pointer; Percent: LongWord): Boolean;
  { Reads it back; False if it could not. }
  TKeyboardLightGetter = function(Context: Pointer; out Percent: LongWord): Boolean;

{ Logged. Percent: the level it has now. }
procedure RegisterKeyboardLight(Name: PChar; Setter: TKeyboardLightSetter; Getter: TKeyboardLightGetter;
  Context: Pointer; Percent: LongWord);
procedure RemoveKeyboardLight(Context: Pointer);
{ The light may have lost the level set (its device was reset): the
  next refresh gives it the wanted level again. Any thread; no wait. }
procedure KeyboardLightLostLevel(Context: Pointer);
function KeyboardBacklightIsPresent: Boolean;
{ Every light; 0 or an Error* code. }
function SetKeyboardBacklightPercent(Percent: LongWord): LongInt;
procedure RefreshKeyboardBacklight;
{ The first light's level and name, and how many there are. }
function GetKeyboardBacklight(out Percent: LongWord; Name: PChar; Capacity: Integer): Integer;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Mutex,
  Io.PowerManagement,
  Debug.Output;

const
  MaximumLights = 6;
  NoLevelWanted = High(LongWord);

type
  TKeyboardLight = record
    Name: array[0..KeyboardBacklightNameLength - 1] of Char;
    Setter: TKeyboardLightSetter;
    Getter: TKeyboardLightGetter;
    Context: Pointer;
    Percent: LongWord;
    LostLevel: Boolean;
  end;

var
  Lock: TMutex;
  { 0: not set up, 1: being set up, 2: ready. }
  LockState: PtrUInt = 0;
  Lights: array[0..MaximumLights - 1] of TKeyboardLight;
  LightCount: Integer = 0;
  Wanted: LongWord = NoLevelWanted;

procedure TakeLock;
begin
  if AtomicLoad(LockState) <> 2 then
  begin
    if AtomicCompareExchange(LockState, 1, 0) = 0 then
    begin
      InitializeMutex(Lock);
      AtomicExchange(LockState, 2);
    end
    else
      while AtomicLoad(LockState) <> 2 do
        CpuRelax;
  end;
  AcquireMutex(Lock);
end;

procedure WriteLevel(Name: PChar; Text: PChar; Percent: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('kbd-light');
  DebugWrite(Name);
  DebugWrite(Text);
  DebugWriteDecimal(Percent);
  DebugWriteLine('%');
  DebugEndMessage;
end;

procedure RegisterKeyboardLight(Name: PChar; Setter: TKeyboardLightSetter; Getter: TKeyboardLightGetter;
  Context: Pointer; Percent: LongWord);
var
  Light: ^TKeyboardLight;
begin
  TakeLock;
  if LightCount = MaximumLights then
  begin
    ReleaseMutex(Lock);
    WriteLevel(Name, ': too many keyboard lights, not used; at ', Percent);
    Exit;
  end;
  Light := @Lights[LightCount];
  CopyText(@Light^.Name[0], Name, KeyboardBacklightNameLength);
  Light^.Setter := Setter;
  Light^.Getter := Getter;
  Light^.Context := Context;
  Light^.Percent := Percent;
  Inc(LightCount);
  if (Wanted <> NoLevelWanted) and Setter(Context, Wanted) then
    Light^.Percent := Wanted;
  ReleaseMutex(Lock);
  WriteLevel(Name, ': keyboard backlight, at ', Light^.Percent);
end;

procedure RemoveKeyboardLight(Context: Pointer);
var
  Index: Integer;
  Last: Integer;
begin
  TakeLock;
  for Index := LightCount - 1 downto 0 do
    if Lights[Index].Context = Context then
    begin
      for Last := Index to LightCount - 2 do
        Lights[Last] := Lights[Last + 1];
      Dec(LightCount);
    end;
  ReleaseMutex(Lock);
end;

procedure KeyboardLightLostLevel(Context: Pointer);
var
  Index: Integer;
begin
  for Index := 0 to LightCount - 1 do
    if Lights[Index].Context = Context then
      Lights[Index].LostLevel := True;
end;

function KeyboardBacklightIsPresent: Boolean;
begin
  Result := LightCount > 0;
end;

function SetKeyboardBacklightPercent(Percent: LongWord): LongInt;
var
  Index: Integer;
  Failed: Integer;
begin
  if Percent > 100 then
    Exit(ErrorInvalidArgument);
  if DevicesAreSuspended then
    Exit(ErrorBusy);
  TakeLock;
  Wanted := Percent;
  Failed := 0;
  for Index := 0 to LightCount - 1 do
    if Lights[Index].Setter(Lights[Index].Context, Percent) then
      Lights[Index].Percent := Percent
    else
      Inc(Failed);
  Index := LightCount;
  ReleaseMutex(Lock);
  if Index = 0 then
    Exit(ErrorNotFound);
  if Failed = Index then
    Exit(ErrorIo);
  Result := ErrorNone;
end;

procedure RefreshKeyboardBacklight;
var
  Index: Integer;
  Percent: LongWord;
begin
  if (LightCount = 0) or DevicesAreSuspended then
    Exit;
  TakeLock;
  for Index := 0 to LightCount - 1 do
  begin
    if Lights[Index].LostLevel and (Wanted <> NoLevelWanted) then
    begin
      Lights[Index].LostLevel := False;
      if Lights[Index].Setter(Lights[Index].Context, Wanted) then
        Lights[Index].Percent := Wanted;
    end
    else if Assigned(Lights[Index].Getter) and Lights[Index].Getter(Lights[Index].Context, Percent) then
      Lights[Index].Percent := Percent;
  end;
  ReleaseMutex(Lock);
end;

function GetKeyboardBacklight(out Percent: LongWord; Name: PChar; Capacity: Integer): Integer;
begin
  Percent := 0;
  if Capacity > 0 then
    Name[0] := #0;
  if LightCount = 0 then
    Exit(0);
  TakeLock;
  Result := LightCount;
  if LightCount > 0 then
  begin
    Percent := Lights[0].Percent;
    CopyText(Name, @Lights[0].Name[0], Capacity);
  end;
  ReleaseMutex(Lock);
end;

end.
