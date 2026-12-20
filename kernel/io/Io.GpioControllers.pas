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
  GPIO controllers and the lines devices take from them.

  A GPIO controller driver (Drivers.AmdGpio, Drivers.IntelGpio) registers its controller
  with routines to connect a pin's interrupt (triggered and polarized as
  the device's GpioInt says, debounced, a handler called at interrupt
  time), to mask and unmask it and to read the pin. A device driver asks
  for the interrupt of one of its GpioInt resources
  (ConnectGpioInterrupt): the resource's controller path is looked up
  (Io.PlatformConnections) and the controller registered for that
  platform device connects the pin.

  A level-triggered line would keep interrupting while the device holds
  it: the controller masks it before the handler runs, the handler hands
  the work to a thread, and the thread unmasks it (UnmaskGpioLine) once
  the device let go (GpioLineIsAsserted false).
}
unit Io.GpioControllers;

{$mode objfpc}

interface

uses
  Firmware.AcpiConnections,
  Io.PlatformDevices;

const
  MaximumGpioControllers = 4;

type
  { Called at interrupt time: no waiting, no allocation. }
  TGpioInterruptHandler = procedure(Context: Pointer);

  PGpioController = ^TGpioController;

  TGpioConnectRoutine = function(Controller: PGpioController; Pin: LongWord;
    constref Connection: TAcpiGpioConnection; Handler: TGpioInterruptHandler; Context: Pointer): Boolean;
  TGpioMaskRoutine = procedure(Controller: PGpioController; Pin: LongWord; Masked: Boolean);
  TGpioReadRoutine = function(Controller: PGpioController; Pin: LongWord): Boolean;

  TGpioController = record
    Name: PChar;
    Device: PPlatformDevice;
    PinCount: LongWord;
    Connect: TGpioConnectRoutine;
    SetMasked: TGpioMaskRoutine;
    ReadPin: TGpioReadRoutine;
    { The driver's own. }
    Context: Pointer;
  end;

  { A connected interrupt line. }
  TGpioLine = record
    Controller: PGpioController;
    Pin: LongWord;
    ActiveLow: Boolean;
    LevelTriggered: Boolean;
  end;

procedure RegisterGpioController(Controller: PGpioController);
{ The controller registered for Device's GpioInt Source, or nil. }
function FindGpioController(Device: PPlatformDevice; Source: PChar): PGpioController;
{ Connects the interrupt of Device's GpioIndex-th GPIO resource (counting
  interrupts only) to Handler; False (Line.Controller nil) if it has no
  such resource, its controller has no driver or the pin is refused. }
function ConnectGpioInterrupt(Device: PPlatformDevice; GpioIndex: Integer; Handler: TGpioInterruptHandler;
  Context: Pointer; out Line: TGpioLine): Boolean;
procedure MaskGpioLine(constref Line: TGpioLine);
procedure UnmaskGpioLine(constref Line: TGpioLine);
{ The device holds the line at its active level. }
function GpioLineIsAsserted(constref Line: TGpioLine): Boolean;
{ The GpioIndex-th interrupt resource of Device, or nil. }
function GpioInterruptResource(Device: PPlatformDevice; GpioIndex: Integer): PAcpiGpioConnection;

implementation

uses
  Runtime.Memory,
  Io.PlatformConnections;

var
  Controllers: array[0..MaximumGpioControllers - 1] of PGpioController;
  ControllerCount: Integer;

procedure RegisterGpioController(Controller: PGpioController);
begin
  if ControllerCount < MaximumGpioControllers then
  begin
    Controllers[ControllerCount] := Controller;
    Inc(ControllerCount);
  end;
end;

function FindGpioController(Device: PPlatformDevice; Source: PChar): PGpioController;
var
  Target: PPlatformDevice;
  Index: Integer;
begin
  Result := nil;
  Target := FindConnectedPlatformDevice(Device, Source);
  if Target = nil then
    Exit;
  for Index := 0 to ControllerCount - 1 do
    if Controllers[Index]^.Device = Target then
      Exit(Controllers[Index]);
end;

function GpioInterruptResource(Device: PPlatformDevice; GpioIndex: Integer): PAcpiGpioConnection;
var
  Index: Integer;
  Seen: Integer;
begin
  Seen := 0;
  for Index := 0 to Device^.Resources.GpioCount - 1 do
    if Device^.Resources.Gpios[Index].IsInterrupt then
    begin
      if Seen = GpioIndex then
        Exit(@Device^.Resources.Gpios[Index]);
      Inc(Seen);
    end;
  Result := nil;
end;

function ConnectGpioInterrupt(Device: PPlatformDevice; GpioIndex: Integer; Handler: TGpioInterruptHandler;
  Context: Pointer; out Line: TGpioLine): Boolean;
var
  Connection: PAcpiGpioConnection;
  Controller: PGpioController;
begin
  ZeroMemory(@Line, SizeOf(Line));
  Result := False;
  Connection := GpioInterruptResource(Device, GpioIndex);
  if Connection = nil then
    Exit;
  Controller := FindGpioController(Device, @Connection^.Source[0]);
  if (Controller = nil) or (Connection^.Pins[0] >= Controller^.PinCount) then
    Exit;
  if not Controller^.Connect(Controller, Connection^.Pins[0], Connection^, Handler, Context) then
    Exit;
  Line.Controller := Controller;
  Line.Pin := Connection^.Pins[0];
  Line.ActiveLow := Connection^.Polarity = GpioActiveLow;
  Line.LevelTriggered := Connection^.LevelTriggered;
  Result := True;
end;

procedure MaskGpioLine(constref Line: TGpioLine);
begin
  if Line.Controller <> nil then
    Line.Controller^.SetMasked(Line.Controller, Line.Pin, True);
end;

procedure UnmaskGpioLine(constref Line: TGpioLine);
begin
  if Line.Controller <> nil then
    Line.Controller^.SetMasked(Line.Controller, Line.Pin, False);
end;

function GpioLineIsAsserted(constref Line: TGpioLine): Boolean;
begin
  if Line.Controller = nil then
    Exit(False);
  Result := Line.Controller^.ReadPin(Line.Controller, Line.Pin) <> Line.ActiveLow;
end;

end.
