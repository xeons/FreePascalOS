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
  The display hold: the display layer's part in a display driver's stop
  (Io.DeviceClassHolds; docs/architecture/stop-and-start.md), as Linux's
  drm_dev_unplug is the DRM core's.

  Before a node's driver stops, each display it registered is detached
  (Drivers.DisplayRecords): no call reaches the driver from then on, and
  the calls already in it are waited for (drm_dev_unplug's
  synchronize_srcu against drm_dev_enter). Then what programs mapped of
  the display - its framebuffer, its cursor image page - is pointed at a
  page of the layer's (unmap_mapping_range, and TTM's dummy page after
  an unplug): the program goes on drawing without a fault into a page
  nobody shows, and the driver may free or hand on that memory. The
  display's opener keeps its open file; the capabilities answer
  ErrorNoDevice, which is how it learns.

  The console's display (/dev/display) takes the text console with it:
  the console draws into its copy of the screen only (fbcon with no
  framebuffer, a dummy console) until the display is back, then draws
  itself again.

  The next driver started on the node registers its display as usual
  (RegisterDisplay) and takes the held one back: the same device and
  number, the adapter the new driver describes, the mode the display
  had set again, the console drawn again. For a restart or a rebind the
  display is held; for an unbind it fails (what needs a driver answers
  ErrorNoDevice); a held one no driver took back when the node settles
  fails too. It stays (its device, its opener) until a driver comes.

  When the module of the driver that registered a detached display is
  unloaded (Io.DeviceManager's driver going routine), the display hands
  the module's state back: its adapter's routines and context are
  cleared and its driver's name copied into the display, so nothing of
  the module's memory is referenced from here (drm_dev_unplug leaves
  the drm_device to its last user, the driver's code gone with the
  module). The display waits for the next driver as before.
}
unit Drivers.DisplayHolds;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceNodes,
  Drivers.DisplayDevice,
  Drivers.DisplayRecords;

{ At start, before the display drivers (Drivers.Displays). }
procedure RegisterDisplayHolds;
{ Display, detached, is driven again through Adapter (its node's new
  driver registering it), or the firmware's display is taken over by
  the driver of the device holding its framebuffer (Message says so).
  Passive level. }
procedure ReattachDisplay(Display: PDisplay; const Adapter: TDisplayAdapter; Message: PChar = nil);
{ Display was registered or taken back by the current ledger owner's
  driver: its module is noted (its state is handed back when the module
  goes). }
procedure NoteDisplayDriverModule(Display: PDisplay);

{ Linux's aperture_remove_conflicting_pci_devices, for a display driver
  started after the console step (its module loaded later) on Node: if
  the console's display is still the firmware's framebuffer and one of
  Node's memory ranges (its BARs) holds that framebuffer, the firmware's
  display is held for Node, as a restart holds a driver's (the console
  draws into its copy, programs' mappings see a stand-in page), so the
  driver's RegisterDisplay takes /dev/display back as a restarted
  driver does (ConsoleDisplayAwaitsDriver) rather than making a second
  display on the same screen. False (nothing done) otherwise. Passive
  level. }
function RemoveConflictingFirmwareDisplay(Node: PDeviceNode): Boolean;
{ aperture_remove_all_conflicting_devices: the same for a display whose
  framebuffer is in system memory, not in the device (a device tree
  display such as the Raspberry Pi's: the firmware's framebuffer is
  RAM it set aside); held whatever its address. }
function RemoveAnyFirmwareDisplay(Node: PDeviceNode): Boolean;
{ The driver Node's firmware display was held for did not take it: the
  firmware's framebuffer is the console's display again, as it was. }
procedure GiveFirmwareDisplayBack(Node: PDeviceNode);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Memory.Layout,
  Memory.PhysicalPages,
  Kernel.Clock,
  Kernel.Scheduler,
  Kernel.LedgerOwners,
  Io.ResourceLedger,
  Io.DeviceClassHolds,
  Io.TextBuffers,
  Processes.DeviceMappings,
  Debug.Output,
  Debug.FramebufferConsole,
  Io.DeviceManager,
  Drivers.DisplaySettings;

var
  { One page per display, made at its first hold and kept for good:
    what its openers' mappings show while it has no driver (only its
    opener - one program at a time - ever sees it). }
  StandInPages: array[0..MaximumDisplays - 1] of TPhysicalAddress;

function StandInPage(Display: PDisplay): TPhysicalAddress;
begin
  if StandInPages[Display^.Number] = 0 then
    StandInPages[Display^.Number] := AllocateZeroedPhysicalPage(PageUsageGeneral);
  Result := StandInPages[Display^.Number];
end;

procedure SayDisplay(Display: PDisplay; Text: PChar);
var
  Name: array[0..15] of Char;
begin
  DisplayDeviceName(Display^.Number, Name);
  DebugBeginMessage;
  DebugWriteTag('display');
  DebugWrite(@Name[0]);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ What programs mapped of Display shows the stand-in page. }
procedure RedirectMappings(Display: PDisplay);
var
  Page: TPhysicalAddress;
begin
  Page := StandInPage(Display);
  if Page = 0 then
    Exit;
  RedirectDeviceMappings(Display^.Adapter.FramebufferPhysical,
    RoundUpToPage(Display^.Adapter.FramebufferBytes), Page);
  if (Display^.Adapter.Capabilities and DisplayCapabilityHardwareCursor) <> 0 then
    RedirectDeviceMappings(Display^.Adapter.CursorImagePhysical, RoundUpToPage(DisplayCursorImageBytes), Page);
end;

function WaitForCalls(Display: PDisplay; Milliseconds: QWord): Boolean;
var
  GiveUpAt: QWord;
begin
  Result := True;
  GiveUpAt := UptimeMilliseconds + Milliseconds;
  while Display^.CallsInDriver <> 0 do
  begin
    if UptimeMilliseconds > GiveUpAt then
      Exit(False);
    SleepMilliseconds(1);
  end;
end;

function HoldDisplays(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
var
  Number: LongInt;
  Display: PDisplay;
begin
  Result := True;
  for Number := 0 to RegisteredDisplayCount - 1 do
  begin
    Display := Displays[Number];
    if (Display^.OwnerNode <> Node) or DisplayIsDetached(Display) then
      Continue;
    Display^.HeldWidth := Display^.Adapter.Width;
    Display^.HeldHeight := Display^.Adapter.Height;
    { Closed while held, it gets the mode it was opened at instead
      (CloseDisplay). }
    if Mode = ClassHoldWait then
      AtomicExchange(Display^.State, DisplayHeld)
    else
      AtomicExchange(Display^.State, DisplayFailing);
    if not WaitForCalls(Display, Milliseconds) then
      Result := False;
    if Display^.Number = 0 then
    begin
      { Between messages, so no line is half drawn as it goes. }
      DebugBeginMessage;
      SetConsoleDisplayLost(True);
      DebugEndMessage;
    end;
    RedirectMappings(Display);
    if Display^.IsOpen then
      Display^.MappingLost := True;
    Inc(Display^.Detachments);
    LedgerHandOver(DeviceLedgerDisplay, PtrUInt(Display), LedgerOwnerKernel);
    if Mode = ClassHoldWait then
      SayDisplay(Display, ': held while its driver stops')
    else
      SayDisplay(Display, ': its driver is gone; it has no picture until one is bound');
  end;
end;

procedure SettleDisplays(Node: LongWord);
var
  Number: LongInt;
begin
  for Number := 0 to RegisteredDisplayCount - 1 do
    if (Displays[Number]^.OwnerNode = Node) and (Displays[Number]^.State = DisplayHeld) then
    begin
      AtomicExchange(Displays[Number]^.State, DisplayFailing);
      SayDisplay(Displays[Number], ': no driver took it back; it has no picture until one is bound');
    end;
end;

function DescribeDisplayUsers(Node: LongWord; Users: PAbiDeviceUser; Capacity: LongInt): LongInt;
var
  Number: LongInt;
  Display: PDisplay;
  Name: array[0..15] of Char;
begin
  Result := 0;
  for Number := 0 to RegisteredDisplayCount - 1 do
  begin
    Display := Displays[Number];
    if (Display^.OwnerNode <> Node) or (Result >= Capacity) then
      Continue;
    DisplayDeviceName(Number, Name);
    ZeroMemory(@Users[Result], SizeOf(TAbiDeviceUser));
    Users[Result].Kind := DeviceUserClassDevice;
    Users[Result].Effect := DeviceUserHeld;
    Users[Result].NodeId := Node;
    Users[Result].Count := 1;
    CopyText(@Users[Result].Name[0], @Name[0], SizeOf(Users[Result].Name));
    CopyText(@Users[Result].Text[0], @Name[0], SizeOf(Users[Result].Text));
    if Display^.IsOpen then
      AppendText(@Users[Result].Text[0], SizeOf(Users[Result].Text), ': a program has it, its picture held')
    else if Number = 0 then
      AppendText(@Users[Result].Text[0], SizeOf(Users[Result].Text), ': the console, kept and drawn again')
    else
      AppendText(@Users[Result].Text[0], SizeOf(Users[Result].Text), ': not open');
    Inc(Result);
  end;
end;

procedure ForgetDisplayDriver(Driver: PDriverDescription); forward;

var
  GoingRoutineAdded: Boolean;

procedure NoteDisplayDriverModule(Display: PDisplay);
var
  Node: PDeviceNode;
begin
  Display^.DriverModule := 0;
  Display^.GoneDriverName[0] := #0;
  if CurrentLedgerOwner = LedgerOwnerKernel then
    Exit;
  { Its node is starting its driver (nodes are never freed; as
    Io.DeviceQueues finds a queue's). }
  Node := FindDeviceNode(CurrentLedgerOwner);
  if (Node <> nil) and (Node^.Driver <> nil) then
    Display^.DriverModule := Node^.Driver^.Module;
  { A module's display: told when a driver goes (the device manager is
    up by the time any driver starts). }
  if (Display^.DriverModule <> 0) and not GoingRoutineAdded then
  begin
    GoingRoutineAdded := True;
    AddDriverGoingRoutine(@ForgetDisplayDriver);
  end;
end;

{ A driver unregistered (its module going): each detached display its
  module's driver registered drops what points into the module. Its
  calls were waited for when it was detached; none can begin while it
  stays detached. }
procedure ForgetDisplayDriver(Driver: PDriverDescription);
var
  Number: LongInt;
  Display: PDisplay;
begin
  if Driver^.Module = 0 then
    Exit;
  for Number := 0 to RegisteredDisplayCount - 1 do
  begin
    Display := Displays[Number];
    if (Display^.DriverModule <> Driver^.Module) or not DisplayIsDetached(Display) then
      Continue;
    WaitForCalls(Display, 1000);
    if Display^.Adapter.DriverName <> nil then
      CopyText(@Display^.GoneDriverName[0], Display^.Adapter.DriverName, SizeOf(Display^.GoneDriverName))
    else
      CopyText(@Display^.GoneDriverName[0], 'firmware', SizeOf(Display^.GoneDriverName));
    Display^.Adapter.SetMode := nil;
    Display^.Adapter.Flush := nil;
    Display^.Adapter.UpdateCursor := nil;
    Display^.Adapter.Context := nil;
    Display^.Adapter.DriverName := @Display^.GoneDriverName[0];
    Display^.Adapter.Capabilities := Display^.Adapter.Capabilities and
      not (DisplayCapabilityNeedsFlush or DisplayCapabilityHardwareCursor);
    Display^.DriverModule := 0;
    SayDisplay(Display, ': its driver''s module went; it waits for a driver');
  end;
end;

procedure ReattachDisplay(Display: PDisplay; const Adapter: TDisplayAdapter; Message: PChar);
var
  Pitch: QWord;
begin
  Display^.Adapter := Adapter;
  Display^.OwnerNode := CurrentLedgerOwner;
  NoteDisplayDriverModule(Display);
  { The new driver's cursor starts hidden: the opener sets it again. }
  Display^.Cursor.Visible := False;
  ChoosePhysicalSize(Display);
  ListModes(Display);
  { The mode it had, if the new driver came up at another. }
  if ((Display^.HeldWidth <> Adapter.Width) or (Display^.HeldHeight <> Adapter.Height)) and
     (Adapter.SetMode <> nil) and (Display^.HeldWidth > 0) and
     DisplayModeIsAvailable(Display, Display^.HeldWidth, Display^.HeldHeight) and
     Adapter.SetMode(@Display^.Adapter, Display^.HeldWidth, Display^.HeldHeight, Pitch) then
  begin
    Display^.Adapter.Width := Display^.HeldWidth;
    Display^.Adapter.Height := Display^.HeldHeight;
    Display^.Adapter.Pitch := Pitch;
  end;
  ChooseDpi(Display);
  LedgerHandOver(DeviceLedgerDisplay, PtrUInt(Display), Display^.OwnerNode);
  Inc(Display^.Returns);
  FullMemoryBarrier;
  AtomicExchange(Display^.State, DisplayAttached);
  if Display^.Number = 0 then
  begin
    DebugBeginMessage;
    SetConsoleDisplayLost(False);
    DebugEndMessage;
  end;
  if Message = nil then
    Message := ': its driver is back';
  SayDisplay(Display, Message);
end;

var
  { The firmware's display as it was before a driver's late start held
    it, and for which node. }
  FirmwareAdapter: TDisplayAdapter;
  FirmwareHeldFor: LongWord;

function HoldFirmwareDisplay(Node: PDeviceNode; AnyAddress: Boolean): Boolean;
var
  Display: PDisplay;
  PreviousOwner: TLedgerOwner;
begin
  Result := False;
  if not FirmwareDisplayIsUntaken then
    Exit;
  Display := Displays[0];
  if not AnyAddress and not NodeHoldsAddress(Node, Display^.Adapter.FramebufferPhysical) then
    Exit;
  FirmwareAdapter := Display^.Adapter;
  FirmwareHeldFor := LongWord(Node^.Id);
  Display^.HeldWidth := Display^.Adapter.Width;
  Display^.HeldHeight := Display^.Adapter.Height;
  AtomicExchange(Display^.State, DisplayHeld);
  WaitForCalls(Display, 1000);
  DebugBeginMessage;
  SetConsoleDisplayLost(True);
  DebugEndMessage;
  RedirectMappings(Display);
  if Display^.IsOpen then
    Display^.MappingLost := True;
  Inc(Display^.Detachments);
  Display^.OwnerNode := LongWord(Node^.Id);
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  LedgerHandOver(DeviceLedgerDisplay, PtrUInt(Display), LedgerOwnerKernel);
  LeaveLedgerOwner(PreviousOwner);
  SayDisplay(Display, ': the firmware''s framebuffer, held for the driver of the device that holds it');
  Result := True;
end;

function RemoveConflictingFirmwareDisplay(Node: PDeviceNode): Boolean;
begin
  Result := HoldFirmwareDisplay(Node, False);
end;

function RemoveAnyFirmwareDisplay(Node: PDeviceNode): Boolean;
begin
  Result := HoldFirmwareDisplay(Node, True);
end;

procedure GiveFirmwareDisplayBack(Node: PDeviceNode);
var
  Display: PDisplay;
  PreviousOwner: TLedgerOwner;
begin
  if (RegisteredDisplayCount = 0) or (FirmwareHeldFor = 0) or (FirmwareHeldFor <> LongWord(Node^.Id)) then
    Exit;
  Display := Displays[0];
  FirmwareHeldFor := 0;
  if not DisplayIsDetached(Display) or (Display^.OwnerNode <> LongWord(Node^.Id)) then
    Exit;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  ReattachDisplay(Display, FirmwareAdapter, ': the firmware''s framebuffer again (its driver did not take it)');
  LeaveLedgerOwner(PreviousOwner);
end;

var
  HoldRoutines: TClassHoldRoutines;

procedure RegisterDisplayHolds;
begin
  HoldRoutines.Name := 'display';
  HoldRoutines.Hold := @HoldDisplays;
  HoldRoutines.Settle := @SettleDisplays;
  HoldRoutines.DescribeUsers := @DescribeDisplayUsers;
  RegisterClassHolds(@HoldRoutines);
end;

end.
