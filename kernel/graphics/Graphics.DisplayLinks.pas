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
  A display driver tells the audio driver of the same HDMI port that the
  port's link changed: a mode set (its TMDS rate, HDMI or DVI, the
  packet RAM cleared and refilled) or the port going dark. On the
  Raspberry Pi 5 the display (vc4, Drivers.Vc4Kms) and the HDMI audio
  (hdmi-audio, Drivers.HdmiAudio) are separate drivers of the same
  registers, where Linux's vc4_hdmi does both: after each of vc4's mode
  sets the audio side sets its N and CTS, its MAI and its audio
  InfoFrame again, as vc4_hdmi's audio does for the new mode.

  A port is named by its device tree node (the hdmi0 or hdmi1 node).
  The listener runs at passive level on the display driver's thread,
  with the listeners' lock held: it must not register or unregister.
}
unit Graphics.DisplayLinks;

{$mode objfpc}

interface

type
  { Up: the port shows a mode now (its link set up again); False: the
    port went dark. }
  TDisplayLinkRoutine = procedure(Context: Pointer; Up: Boolean);

{ Listens to the port of device tree node PortNode; False when there is
  no room (eight listeners). }
function RegisterDisplayLinkListener(PortNode: LongInt; Routine: TDisplayLinkRoutine; Context: Pointer): Boolean;
{ Every listener with Context goes; none is called after this returns. }
procedure UnregisterDisplayLinkListener(Context: Pointer);
{ Calls the listeners of PortNode. }
procedure NotifyDisplayLinkChanged(PortNode: LongInt; Up: Boolean);

implementation

uses
  Kernel.Mutex;

const
  MaximumListeners = 8;

type
  TListener = record
    PortNode: LongInt;
    Routine: TDisplayLinkRoutine;
    Context: Pointer;
  end;

var
  Lock: TMutex;
  LockReady: Boolean = False;
  Listeners: array[0..MaximumListeners - 1] of TListener;

procedure MakeLock;
begin
  { The first caller is a driver's start, before any other thread can
    call here for the same port. }
  if not LockReady then
  begin
    InitializeMutex(Lock);
    LockReady := True;
  end;
end;

function RegisterDisplayLinkListener(PortNode: LongInt; Routine: TDisplayLinkRoutine; Context: Pointer): Boolean;
var
  Index: LongInt;
begin
  MakeLock;
  Result := False;
  AcquireMutex(Lock);
  for Index := 0 to MaximumListeners - 1 do
    if not Assigned(Listeners[Index].Routine) then
    begin
      Listeners[Index].PortNode := PortNode;
      Listeners[Index].Routine := Routine;
      Listeners[Index].Context := Context;
      Result := True;
      Break;
    end;
  ReleaseMutex(Lock);
end;

procedure UnregisterDisplayLinkListener(Context: Pointer);
var
  Index: LongInt;
begin
  MakeLock;
  AcquireMutex(Lock);
  for Index := 0 to MaximumListeners - 1 do
    if Assigned(Listeners[Index].Routine) and (Listeners[Index].Context = Context) then
    begin
      Listeners[Index].Routine := nil;
      Listeners[Index].Context := nil;
      Listeners[Index].PortNode := -1;
    end;
  ReleaseMutex(Lock);
end;

procedure NotifyDisplayLinkChanged(PortNode: LongInt; Up: Boolean);
var
  Index: LongInt;
begin
  MakeLock;
  AcquireMutex(Lock);
  for Index := 0 to MaximumListeners - 1 do
    if Assigned(Listeners[Index].Routine) and (Listeners[Index].PortNode = PortNode) then
      Listeners[Index].Routine(Listeners[Index].Context, Up);
  ReleaseMutex(Lock);
end;

end.
