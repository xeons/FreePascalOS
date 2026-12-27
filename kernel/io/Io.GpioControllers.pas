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
  time), to disconnect it, to mask and unmask it and to read the pin. A
  device driver asks for the interrupt of one of its GpioInt resources
  (ConnectGpioInterrupt): the resource's controller path is looked up
  (Io.PlatformConnections) and the controller registered for that
  platform device connects the pin.

  A level-triggered line would keep interrupting while the device holds
  it: the controller masks it before the handler runs, the handler hands
  the work to a thread, and the thread unmasks it (UnmaskGpioLine) once
  the device let go (GpioLineIsAsserted false).

  Each connected line is its consumer's (docs/architecture/stop-and-start.md):
  recorded here with the device and the ledger owner that connected it,
  a handler entry in the resource ledger (so a removal that forgot to
  disconnect shows it), and the consumer's interrupt link to the
  controller's node marked in use (Io.DeviceManager.MarkDeviceLinkInUse),
  so a stop of the controller stops the consumer first, as Linux's
  gpiochip_remove comes after its consumers let their lines go. The
  consumer disconnects its line (DisconnectGpioInterrupt: the pin
  masked and its interrupt disabled, its handler forgotten once no
  interrupt is running it). A controller unregisters only with no line
  connected (UnregisterGpioController).
}
unit Io.GpioControllers;

{$mode objfpc}

interface

uses
  Firmware.AcpiConnections,
  Io.PlatformDevices;

const
  MaximumGpioControllers = 4;
  MaximumGpioLines = 32;

type
  { Called at interrupt time: no waiting, no allocation. }
  TGpioInterruptHandler = procedure(Context: Pointer);

  PGpioController = ^TGpioController;

  TGpioConnectRoutine = function(Controller: PGpioController; Pin: LongWord;
    constref Connection: TAcpiGpioConnection; Handler: TGpioInterruptHandler; Context: Pointer): Boolean;
  { The pin masked, its interrupt disabled and its handler forgotten;
    returns once no interrupt of the controller's runs the handler. }
  TGpioDisconnectRoutine = procedure(Controller: PGpioController; Pin: LongWord);
  TGpioMaskRoutine = procedure(Controller: PGpioController; Pin: LongWord; Masked: Boolean);
  TGpioReadRoutine = function(Controller: PGpioController; Pin: LongWord): Boolean;
  { A GpioIo line's output level, and its direction (an output's level
    with it); False if the pin cannot be driven (not in GPIO mode,
    locked, another agent's). Passive level. }
  TGpioWriteRoutine = procedure(Controller: PGpioController; Pin: LongWord; High: Boolean);
  TGpioDirectionRoutine = function(Controller: PGpioController; Pin: LongWord; Output, High: Boolean): Boolean;

  TGpioController = record
    Name: PChar;
    Device: PPlatformDevice;
    PinCount: LongWord;
    Connect: TGpioConnectRoutine;
    Disconnect: TGpioDisconnectRoutine;
    SetMasked: TGpioMaskRoutine;
    ReadPin: TGpioReadRoutine;
    { nil: the controller's lines are inputs only here. }
    WritePin: TGpioWriteRoutine;
    SetDirection: TGpioDirectionRoutine;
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
{ Takes the controller off the list (its driver stops); False, and it
  stays, while a line of it is connected. }
function UnregisterGpioController(Controller: PGpioController): Boolean;
{ How many lines of Controller are connected. }
function GpioControllerLineCount(Controller: PGpioController): Integer;
{ Why Controller cannot stop now, nil if it can: a line connected by a
  device with no device node, which no stop plan can stop first. }
function GpioControllerStopRefusal(Controller: PGpioController): PChar;
{ The controller registered for Device's GpioInt Source, or nil. }
function FindGpioController(Device: PPlatformDevice; Source: PChar): PGpioController;
{ Connects the interrupt of Device's GpioIndex-th GPIO resource (counting
  interrupts only) to Handler; False (Line.Controller nil) if it has no
  such resource, its controller has no driver or the pin is refused.
  The line is the current ledger owner's. Passive level. }
function ConnectGpioInterrupt(Device: PPlatformDevice; GpioIndex: Integer; Handler: TGpioInterruptHandler;
  Context: Pointer; out Line: TGpioLine): Boolean;
{ Linux's gpiod_get_index on an ACPI device then gpiod_to_irq, as
  gpio-keys uses a GPIO: the ResourceIndex-th GPIO resource counting
  GpioInt and GpioIo alike (the ACPI GPIO index), its first pin's
  interrupt connected on both edges (IRQF_TRIGGER_RISING |
  IRQF_TRIGGER_FALLING) with DebounceHundredths of a millisecond of
  debounce asked of the controller (0: the resource's). The line reads
  its raw level (ActiveLow false). False as ConnectGpioInterrupt.
  Passive level. }
function ConnectGpioResourceEdges(Device: PPlatformDevice; ResourceIndex: Integer; DebounceHundredths: Word;
  Handler: TGpioInterruptHandler; Context: Pointer; out Line: TGpioLine): Boolean;
{ Gives a connected line back (Line.Controller nil after; nothing for
  a line not connected). Passive level. }
procedure DisconnectGpioInterrupt(var Line: TGpioLine);
procedure MaskGpioLine(constref Line: TGpioLine);
procedure UnmaskGpioLine(constref Line: TGpioLine);
{ The device holds the line at its active level. }
function GpioLineIsAsserted(constref Line: TGpioLine): Boolean;
{ The GpioIndex-th interrupt resource of Device, or nil. }
function GpioInterruptResource(Device: PPlatformDevice; GpioIndex: Integer): PAcpiGpioConnection;
{ The I/O lines (GpioIo, Linux's gpiod_get on an ACPI device): the
  IoIndex-th of Device's GpioIo resources (counting those only), its
  controller and first pin; False if there is none or its controller
  has no driver. Lines are not connected: reading, writing and the
  direction go to the controller as asked (the caller keeps to the
  resource's IoRestriction). Passive level. }
function FindGpioIoLine(Device: PPlatformDevice; IoIndex: Integer; out Line: TGpioLine): Boolean;
function GpioIoResource(Device: PPlatformDevice; IoIndex: Integer): PAcpiGpioConnection;
function ReadGpioIoLine(constref Line: TGpioLine): Boolean;
{ False if the controller cannot drive its lines. }
function WriteGpioIoLine(constref Line: TGpioLine; High: Boolean): Boolean;
function SetGpioIoDirection(constref Line: TGpioLine; Output, High: Boolean): Boolean;
{ A device tree GPIO (gpiod_get on a device tree node, of_find_gpio):
  the Index-th entry of Node's property Name ("shutdown-gpios", "gpio",
  "reset-gpios"), its controller (the node its phandle names, which a
  controller driver registered) and pin; ActiveLow from its flags
  (GPIO_ACTIVE_LOW, bit 0). False if there is no such entry or its
  controller has no driver (yet). }
function FindDeviceTreeGpioLine(TreeNode: LongInt; Name: PChar; Index: Integer; out Line: TGpioLine): Boolean;
{ gpiod_set_value: the line at its active level (Active) or not, made an
  output. }
function SetDeviceTreeGpioLine(constref Line: TGpioLine; Active: Boolean): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.ResourceLedger,
  Io.PlatformConnections,
  DeviceTree.Blob,
  Firmware.DeviceTree;

type
  TConnectedLine = record
    Controller: PGpioController;
    Pin: LongWord;
    Consumer: PPlatformDevice;
    Owner: LongWord;
  end;

var
  Controllers: array[0..MaximumGpioControllers - 1] of PGpioController;
  ControllerCount: Integer;
  Lines: array[0..MaximumGpioLines - 1] of TConnectedLine;
  LinesLock: TMutex;
  LinesLockReady: Boolean;
  RefusalText: array[0..95] of Char;

procedure EnsureLock;
begin
  if not LinesLockReady then
  begin
    InitializeMutex(LinesLock);
    LinesLockReady := True;
  end;
end;

procedure RegisterGpioController(Controller: PGpioController);
var
  Index: Integer;
begin
  EnsureLock;
  for Index := 0 to ControllerCount - 1 do
    if Controllers[Index] = Controller then
      Exit;
  if ControllerCount < MaximumGpioControllers then
  begin
    Controllers[ControllerCount] := Controller;
    Inc(ControllerCount);
  end;
end;

function GpioControllerLineCount(Controller: PGpioController): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Lines) do
    if Lines[Index].Controller = Controller then
      Inc(Result);
end;

function UnregisterGpioController(Controller: PGpioController): Boolean;
var
  Index: Integer;
  Found: Integer;
begin
  EnsureLock;
  AcquireMutex(LinesLock);
  Result := GpioControllerLineCount(Controller) = 0;
  if Result then
  begin
    Found := -1;
    for Index := 0 to ControllerCount - 1 do
      if Controllers[Index] = Controller then
        Found := Index;
    if Found >= 0 then
    begin
      for Index := Found to ControllerCount - 2 do
        Controllers[Index] := Controllers[Index + 1];
      Dec(ControllerCount);
      Controllers[ControllerCount] := nil;
    end;
  end;
  ReleaseMutex(LinesLock);
end;

function GpioControllerStopRefusal(Controller: PGpioController): PChar;
var
  Index: Integer;
begin
  Result := nil;
  EnsureLock;
  AcquireMutex(LinesLock);
  for Index := 0 to High(Lines) do
    if (Lines[Index].Controller = Controller) and (Lines[Index].Consumer^.DeviceNode = nil) then
    begin
      CopyText(@RefusalText[0], 'a line of it is connected by ', SizeOf(RefusalText));
      AppendText(@RefusalText[0], SizeOf(RefusalText), @Lines[Index].Consumer^.Path[0]);
      AppendText(@RefusalText[0], SizeOf(RefusalText), ', which has no device node to stop first');
      Result := @RefusalText[0];
      Break;
    end;
  ReleaseMutex(LinesLock);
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

function FindDeviceTreeGpioLine(TreeNode: LongInt; Name: PChar; Index: Integer; out Line: TGpioLine): Boolean;
var
  Tree: PDeviceTree;
  Prop: TDeviceTreeProperty;
  Cell: LongWord;
  Entry: Integer;
  ControllerNode: LongInt;
  Cells: LongWord;
  Slot: Integer;
begin
  Result := False;
  Line.Controller := nil;
  Line.Pin := 0;
  Line.ActiveLow := False;
  Line.LevelTriggered := False;
  Tree := SystemDeviceTree;
  if (Tree = nil) or (TreeNode = NoDeviceTreeNode) or not FindProperty(Tree^, TreeNode, Name, Prop) then
    Exit;
  Cell := 0;
  Entry := 0;
  while Cell < PropertyCellCount(Prop) do
  begin
    ControllerNode := FindNodeByPhandle(Tree^, PropertyCell(Prop, Cell));
    if (ControllerNode = NoNode) or not ReadCellProperty(Tree^, ControllerNode, '#gpio-cells', Cells) then
      Exit;
    if Cell + Cells >= PropertyCellCount(Prop) then
      Exit;
    if Entry = Index then
    begin
      Line.Pin := PropertyCell(Prop, Cell + 1);
      if Cells >= 2 then
        Line.ActiveLow := (PropertyCell(Prop, Cell + 2) and 1) <> 0;
      for Slot := 0 to ControllerCount - 1 do
        if (Controllers[Slot]^.Device <> nil) and (Controllers[Slot]^.Device^.DeviceTreeNode = ControllerNode) then
        begin
          Line.Controller := Controllers[Slot];
          Exit(Line.Pin < Line.Controller^.PinCount);
        end;
      Exit;
    end;
    Cell := Cell + 1 + Cells;
    Inc(Entry);
  end;
end;

function SetDeviceTreeGpioLine(constref Line: TGpioLine; Active: Boolean): Boolean;
begin
  Result := SetGpioIoDirection(Line, True, Active <> Line.ActiveLow);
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

function GpioIoResource(Device: PPlatformDevice; IoIndex: Integer): PAcpiGpioConnection;
var
  Index: Integer;
  Seen: Integer;
begin
  Seen := 0;
  for Index := 0 to Device^.Resources.GpioCount - 1 do
    if not Device^.Resources.Gpios[Index].IsInterrupt then
    begin
      if Seen = IoIndex then
        Exit(@Device^.Resources.Gpios[Index]);
      Inc(Seen);
    end;
  Result := nil;
end;

function FindGpioIoLine(Device: PPlatformDevice; IoIndex: Integer; out Line: TGpioLine): Boolean;
var
  Connection: PAcpiGpioConnection;
  Controller: PGpioController;
begin
  ZeroMemory(@Line, SizeOf(Line));
  Result := False;
  EnsureLock;
  Connection := GpioIoResource(Device, IoIndex);
  if Connection = nil then
    Exit;
  AcquireMutex(LinesLock);
  Controller := FindGpioController(Device, @Connection^.Source[0]);
  ReleaseMutex(LinesLock);
  if (Controller = nil) or (Connection^.Pins[0] >= Controller^.PinCount) then
    Exit;
  Line.Controller := Controller;
  Line.Pin := Connection^.Pins[0];
  Line.ActiveLow := Connection^.Polarity = GpioActiveLow;
  Result := True;
end;

function ReadGpioIoLine(constref Line: TGpioLine): Boolean;
begin
  Result := (Line.Controller <> nil) and Line.Controller^.ReadPin(Line.Controller, Line.Pin);
end;

function WriteGpioIoLine(constref Line: TGpioLine; High: Boolean): Boolean;
begin
  Result := (Line.Controller <> nil) and Assigned(Line.Controller^.WritePin);
  if Result then
    Line.Controller^.WritePin(Line.Controller, Line.Pin, High);
end;

function SetGpioIoDirection(constref Line: TGpioLine; Output, High: Boolean): Boolean;
begin
  Result := (Line.Controller <> nil) and Assigned(Line.Controller^.SetDirection) and
    Line.Controller^.SetDirection(Line.Controller, Line.Pin, Output, High);
end;

{ The ledger's key of a line: a controller's place and the pin. }
function LineKey(Controller: PGpioController; Pin: LongWord): QWord;
begin
  Result := (QWord($6770) shl 48) or (QWord(PtrUInt(Controller) and $FFFFFFFFFF) shl 8) xor Pin;
end;

function FindLine(Controller: PGpioController; Pin: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Lines) do
    if (Lines[Index].Controller = Controller) and (Lines[Index].Pin = Pin) then
      Exit(Index);
  Result := -1;
end;

{ The consumer's interrupt link to the controller's node. }
procedure NoteLinkUse(Consumer: PPlatformDevice; Controller: PGpioController; InUse: Boolean);
begin
  if (Consumer^.DeviceNode <> nil) and (Controller^.Device <> nil) and (Controller^.Device^.DeviceNode <> nil) then
    MarkDeviceLinkInUse(PDeviceNode(Consumer^.DeviceNode), PDeviceNode(Controller^.Device^.DeviceNode),
      DeviceLinkInterrupt, InUse);
end;

function ConnectConnection(Device: PPlatformDevice; Connection: PAcpiGpioConnection;
  Handler: TGpioInterruptHandler; Context: Pointer; out Line: TGpioLine): Boolean;
var
  Controller: PGpioController;
  Slot: Integer;
  Name: array[0..DeviceLedgerTextLength - 1] of Char;
begin
  ZeroMemory(@Line, SizeOf(Line));
  Result := False;
  EnsureLock;
  if Connection = nil then
    Exit;
  AcquireMutex(LinesLock);
  Controller := FindGpioController(Device, @Connection^.Source[0]);
  Slot := FindLine(nil, 0);
  if (Controller = nil) or (Connection^.Pins[0] >= Controller^.PinCount) or (Slot < 0) or
     (FindLine(Controller, Connection^.Pins[0]) >= 0) or
     not Controller^.Connect(Controller, Connection^.Pins[0], Connection^, Handler, Context) then
  begin
    ReleaseMutex(LinesLock);
    Exit;
  end;
  Lines[Slot].Controller := Controller;
  Lines[Slot].Pin := Connection^.Pins[0];
  Lines[Slot].Consumer := Device;
  Lines[Slot].Owner := CurrentLedgerOwner;
  ReleaseMutex(LinesLock);
  CopyText(@Name[0], Controller^.Name, SizeOf(Name));
  AppendText(@Name[0], SizeOf(Name), ' pin');
  LedgerTake(DeviceLedgerHandler, LineKey(Controller, Connection^.Pins[0]), 0, @Name[0]);
  NoteLinkUse(Device, Controller, True);
  Line.Controller := Controller;
  Line.Pin := Connection^.Pins[0];
  Line.ActiveLow := Connection^.Polarity = GpioActiveLow;
  Line.LevelTriggered := Connection^.LevelTriggered;
  Result := True;
end;

function ConnectGpioInterrupt(Device: PPlatformDevice; GpioIndex: Integer; Handler: TGpioInterruptHandler;
  Context: Pointer; out Line: TGpioLine): Boolean;
begin
  Result := ConnectConnection(Device, GpioInterruptResource(Device, GpioIndex), Handler, Context, Line);
end;

function ConnectGpioResourceEdges(Device: PPlatformDevice; ResourceIndex: Integer; DebounceHundredths: Word;
  Handler: TGpioInterruptHandler; Context: Pointer; out Line: TGpioLine): Boolean;
var
  Edges: TAcpiGpioConnection;
begin
  ZeroMemory(@Line, SizeOf(Line));
  if (ResourceIndex < 0) or (ResourceIndex >= Device^.Resources.GpioCount) then
    Exit(False);
  Edges := Device^.Resources.Gpios[ResourceIndex];
  Edges.IsInterrupt := True;
  Edges.LevelTriggered := False;
  Edges.Polarity := GpioActiveBoth;
  if DebounceHundredths <> 0 then
    Edges.DebounceTimeout := DebounceHundredths;
  Result := ConnectConnection(Device, @Edges, Handler, Context, Line);
  { The raw level: gpio-keys requests the line by number, without the
    ACPI resource's polarity. }
  Line.ActiveLow := False;
end;

function GpioLinesOfConsumer(Consumer: PPlatformDevice; Controller: PGpioController): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Lines) do
    if (Lines[Index].Consumer = Consumer) and (Lines[Index].Controller = Controller) then
      Inc(Result);
end;

procedure DisconnectGpioInterrupt(var Line: TGpioLine);
var
  Slot: Integer;
  Consumer: PPlatformDevice;
  Controller: PGpioController;
begin
  Controller := Line.Controller;
  if Controller = nil then
    Exit;
  EnsureLock;
  AcquireMutex(LinesLock);
  Slot := FindLine(Controller, Line.Pin);
  Consumer := nil;
  if Slot >= 0 then
  begin
    Consumer := Lines[Slot].Consumer;
    if Assigned(Controller^.Disconnect) then
      Controller^.Disconnect(Controller, Line.Pin);
    ZeroMemory(@Lines[Slot], SizeOf(Lines[Slot]));
  end;
  ReleaseMutex(LinesLock);
  if Slot >= 0 then
  begin
    LedgerGive(DeviceLedgerHandler, LineKey(Controller, Line.Pin));
    { Another line of the same consumer may still come through it. }
    if GpioLinesOfConsumer(Consumer, Controller) = 0 then
      NoteLinkUse(Consumer, Controller, False);
  end;
  Line.Controller := nil;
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
