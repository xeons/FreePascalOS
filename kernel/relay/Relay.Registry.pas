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
  Every relay, by its number (1 and up). Relays are made and never
  freed (a device's relay outlives every instance of its driver), so a
  pointer once found stays good.
}
unit Relay.Registry;

{$mode objfpc}

interface

uses
  Relay.Types;

{ Adds Relay and gives it its number; False if the table is full. }
function RegisterRelay(Relay: PRelay): Boolean;
function RelayById(Id: LongWord): PRelay;
function RelayCount: LongWord;
{ nil past the end. }
function RelayAt(Index: LongWord): PRelay;
{ Wakes every relay's worker (the driver service came or went). }
procedure WakeAllRelays;

implementation

uses
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel;

var
  RegistryLock: TSpinLock;
  RegistryReady: Boolean = False;
  Relays: array[0..RelayMaximumRelays - 1] of PRelay;
  Total: LongWord = 0;

function RegisterRelay(Relay: PRelay): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  if not RegistryReady then
  begin
    InitializeSpinLock(RegistryLock);
    RegistryReady := True;
  end;
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Result := Total < RelayMaximumRelays;
  if Result then
  begin
    Relays[Total] := Relay;
    Inc(Total);
    Relay^.Id := Total;
  end;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function RelayById(Id: LongWord): PRelay;
begin
  if (Id = 0) or (Id > Total) then
    Exit(nil);
  Result := Relays[Id - 1];
end;

function RelayCount: LongWord;
begin
  Result := Total;
end;

function RelayAt(Index: LongWord): PRelay;
begin
  if Index >= Total then
    Exit(nil);
  Result := Relays[Index];
end;

procedure WakeAllRelays;
var
  Index: LongWord;
begin
  Index := 0;
  while Index < Total do
  begin
    SignalEvent(Relays[Index]^.Work);
    Inc(Index);
  end;
end;

end.
