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
  The GPIO controller of Intel's PCHs since Tiger Lake (ACPI INT34C5 and
  INTC1055: Tiger Lake-LP, Alder Lake-P, Raptor Lake-P; INTC105E and
  INTC1083: Meteor Lake-P): the pads an Intel laptop's touchpad says it
  has input through, all behind the controller's one shared interrupt
  (its _CRS Interrupt; 14 on Alder Lake-P). And the Broxton class SoCs'
  (INT3452: Apollo Lake, INT34D1: Broxton, INT3453: Gemini Lake), where
  each community is an ACPI device of its own, its _UID saying which
  (Linux's intel_pinctrl_probe_by_uid): each is a controller here, with
  one community, its pins numbered as the community's pads; several
  share one interrupt (GSI 14 on the ASUS VivoBook E210MA's Gemini
  Lake).

  Its _CRS lists one memory range per community, in the order of the
  layout (Drivers.IntelGpioLayout); each community's revision register
  says how far apart its pads' configuration registers are and its
  PADBAR where they start. At binding every group's interrupt enable is
  cleared and its status with it (as Linux does): nothing interrupts
  until a driver connects a pad.

  Connecting (Io.GpioControllers): the GpioInt's pin is an ACPI GPIO
  number, found in its group (GPIO 332: GPP_E pad 12). The pad must be
  the host's (PAD_OWN) and in GPIO driver mode (HOSTSW_OWN; in ACPI mode
  its status never sets, so it is refused, as Linux refuses it). Its
  PADCFG0 is made an interrupt line - a GPIO, input on, output off, no
  direct routes, level or edge, RXINV for an active-low line
  (Drivers.IntelGpioPads) - unless the firmware locked it (then it is
  used as it is, and said if it does not match). Its status is cleared
  and its enable bit set.

  The interrupt: every group's status and enable are read; each pending
  enabled pad of a connected line has its status cleared (written as 1)
  and, if level triggered, its enable cleared until its driver has
  served the device (UnmaskGpioLine: the status cleared, then enabled,
  as Linux unmasks); a pending pad nobody connected is disabled and
  counted. The connected lines' handlers run after the lock is let go.

  Stopping (docs/architecture/stop-and-start.md): the devices whose
  lines come through it stop first; a line given back has its enable
  bit cleared and its status with it (Linux's intel_gpio_irq_mask) once
  no interrupt runs its handler. The stop takes the controller off the
  list (only with no line connected) and disconnects its interrupt; the
  removal unmaps the communities and frees the record. The pads stay
  as they are; started again, it is probed as at boot (every group's
  interrupts quieted).

  Behaviour after Linux's pinctrl-intel (read for how the hardware
  behaves, not translated).
}
unit Drivers.IntelGpio;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of the controllers' ACPI nodes (Io.BuiltinDrivers), bound once
  the I/O system runs (Io.AcpiPlatformDrivers). }
procedure RegisterIntelGpioDriver;

implementation

uses
  Abi.SystemCalls,
  Io.DeviceNodes,
  Io.AcpiPlatformDrivers,
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Interrupts,
  Kernel.SpinLock,
  Kernel.Arch.Cpu,
  Kernel.Arch.TrapFrame,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Firmware.AcpiConnections,
  Io.PlatformDevices,
  Io.GpioControllers,
  Drivers.IntelGpioLayout,
  Drivers.IntelGpioPads,
  Drivers.IntelGpioReports,
  Debug.Output;

const
  MaximumGpioNumbers = 512;
  MaximumReadyLines = 16;
  AllOnes = $FFFFFFFF;

type
  TIntelGpioLine = record
    Handler: TGpioInterruptHandler;
    Context: Pointer;
    LevelTriggered: Boolean;
    Fired: QWord;
  end;

  PIntelGpio = ^TIntelGpio;
  TIntelGpio = record
    Controller: TGpioController;
    Soc: PIntelGpioSoc;
    Communities: TIntelCommunityWindows;
    Lock: TSpinLock;
    InterruptConnected: Boolean;
    Lines: array[0..MaximumGpioNumbers - 1] of TIntelGpioLine;
    Interrupts: QWord;
    { Pads that interrupted with nobody connected: disabled. }
    StrayPads: QWord;
    { The interrupt handler is running lines' handlers (outside the
      lock): a disconnect waits for it. }
    Calling: Int64;
  end;

function ReadCommunity(Gpio: PIntelGpio; Community: Integer; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Gpio^.Communities[Community].Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteCommunity(Gpio: PIntelGpio; Community: Integer; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Gpio^.Communities[Community].Registers + Offset)^ := Value;
end;

function PadConfigOffsetOf(Gpio: PIntelGpio; constref Location: TIntelPadLocation): LongWord;
begin
  Result := IntelPadConfigOffset(Location, Gpio^.Communities[Location.Community].PadBase,
    Gpio^.Communities[Location.Community].Stride);
end;

function LockGpio(Gpio: PIntelGpio): Boolean;
begin
  Result := SaveAndDisableInterrupts;
  AcquireSpinLockAtCurrentLevel(Gpio^.Lock);
end;

procedure UnlockGpio(Gpio: PIntelGpio; WereEnabled: Boolean);
begin
  ReleaseSpinLockAtCurrentLevel(Gpio^.Lock);
  RestoreInterrupts(WereEnabled);
end;

{ --- The interrupt -------------------------------------------------------------- }

{ Group's pending pads taken: statuses cleared, level and unclaimed ones
  disabled; the connected ones added to Ready. Lock held. }
procedure TakePendingGroup(Gpio: PIntelGpio; Community, Group: Integer; var Ready: array of LongWord;
  var ReadyCount: Integer);
var
  Location: TIntelPadLocation;
  Bit: Integer;
  Status, Enabled, Pending: LongWord;
  Entry: PIntelPadGroup;
  Number: LongInt;
begin
  Entry := IntelGpioGroup(Gpio^.Soc, Group);
  if (Entry = nil) or (Entry^.PadCount = 0) or not LocateIntelPad(Gpio^.Soc, Group, 0, Location) then
    Exit;
  Status := ReadCommunity(Gpio, Community, Location.InterruptStatusOffset);
  Enabled := ReadCommunity(Gpio, Community, Location.InterruptEnableOffset);
  Pending := Status and Enabled;
  if Pending = 0 then
    Exit;
  for Bit := 0 to LongWord(Entry^.PadCount) - 1 do
  begin
    if (Pending and GroupBit(Bit)) = 0 then
      Continue;
    Number := -1;
    if Entry^.GpioBase <> IntelGpioNoNumbers then
      Number := Entry^.GpioBase + LongInt(Bit);
    if (Number >= 0) and (Number < MaximumGpioNumbers) and Assigned(Gpio^.Lines[Number].Handler) then
    begin
      Inc(Gpio^.Lines[Number].Fired);
      if Gpio^.Lines[Number].LevelTriggered then
        Enabled := Enabled and not GroupBit(Bit);
      if ReadyCount <= High(Ready) then
      begin
        Ready[ReadyCount] := LongWord(Number);
        Inc(ReadyCount);
      end;
    end
    else
    begin
      Enabled := Enabled and not GroupBit(Bit);
      Inc(Gpio^.StrayPads);
    end;
  end;
  WriteCommunity(Gpio, Community, Location.InterruptEnableOffset, Enabled);
  WriteCommunity(Gpio, Community, Location.InterruptStatusOffset, Pending);
end;

procedure HandleIntelGpioInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Gpio: PIntelGpio;
  Community: Integer;
  Group: Integer;
  Entry: PIntelCommunity;
  WereEnabled: Boolean;
  Ready: array[0..MaximumReadyLines - 1] of LongWord;
  ReadyCount: Integer;
  Index: Integer;
begin
  Gpio := PIntelGpio(Context);
  ReadyCount := 0;
  WereEnabled := LockGpio(Gpio);
  Inc(Gpio^.Interrupts);
  for Community := 0 to Gpio^.Soc^.CommunityCount - 1 do
  begin
    Entry := IntelGpioCommunity(Gpio^.Soc, Community);
    for Group := Entry^.FirstGroup to Entry^.FirstGroup + Entry^.GroupCount - 1 do
      TakePendingGroup(Gpio, Community, Group, Ready, ReadyCount);
  end;
  if ReadyCount > 0 then
    AtomicIncrement(Gpio^.Calling);
  UnlockGpio(Gpio, WereEnabled);
  { Outside the lock: a handler may mask or unmask lines. }
  for Index := 0 to ReadyCount - 1 do
    Gpio^.Lines[Ready[Index]].Handler(Gpio^.Lines[Ready[Index]].Context);
  if ReadyCount > 0 then
    AtomicDecrement(Gpio^.Calling);
end;

{ --- The controller's routines ------------------------------------------------------ }

function ReadPad(Gpio: PIntelGpio; constref Location: TIntelPadLocation): TIntelPadState;
begin
  ZeroMemory(@Result, SizeOf(Result));
  Result.Config0 := ReadCommunity(Gpio, Location.Community, PadConfigOffsetOf(Gpio, Location) + PadConfig0);
  Result.Config1 := ReadCommunity(Gpio, Location.Community, PadConfigOffsetOf(Gpio, Location) + PadConfig1);
  Result.Owner := PadOwner(ReadCommunity(Gpio, Location.Community, Location.PadOwnershipOffset),
    Location.PadOwnershipShift);
  Result.DriverMode := (ReadCommunity(Gpio, Location.Community, Location.HostOwnershipOffset) and
    GroupBit(Location.BitInGroup)) <> 0;
  Result.Locked := (ReadCommunity(Gpio, Location.Community, Location.LockOffset) and
    GroupBit(Location.BitInGroup)) <> 0;
  Result.TransmitLocked := (ReadCommunity(Gpio, Location.Community, Location.TransmitLockOffset) and
    GroupBit(Location.BitInGroup)) <> 0;
end;

function ConnectIntelPad(Controller: PGpioController; Pin: LongWord; constref Connection: TAcpiGpioConnection;
  Handler: TGpioInterruptHandler; Context: Pointer): Boolean;
var
  Gpio: PIntelGpio;
  Location: TIntelPadLocation;
  Before, After: TIntelPadState;
  Desired: LongWord;
  Outcome: TIntelPadOutcome;
  ActiveLow, BothEdges: Boolean;
  Enabled: LongWord;
  WereEnabled: Boolean;
begin
  Gpio := PIntelGpio(Controller^.Context);
  Result := False;
  if (Pin >= MaximumGpioNumbers) or Assigned(Gpio^.Lines[Pin].Handler) then
    Exit;
  if not LocateIntelGpio(Gpio^.Soc, Pin, Location) then
  begin
    ReportUnknownGpio(Gpio^.Controller.Device, Pin);
    Exit;
  end;
  ActiveLow := Connection.Polarity = GpioActiveLow;
  BothEdges := Connection.Polarity = GpioActiveBoth;
  WereEnabled := LockGpio(Gpio);
  Before := ReadPad(Gpio, Location);
  Outcome := PadConnected;
  if Before.Owner <> PadOwnerHost then
    Outcome := PadNotHostOwned
  else if not Before.DriverMode then
    Outcome := PadInAcpiMode
  else
  begin
    Desired := InterruptPadConfig(Before.Config0, Connection.LevelTriggered, ActiveLow, BothEdges);
    if not Before.Locked then
      WriteCommunity(Gpio, Location.Community, PadConfigOffsetOf(Gpio, Location) + PadConfig0, Desired)
    else if not PadConfigServesInterrupt(Before.Config0, Connection.LevelTriggered, ActiveLow, BothEdges) then
      Outcome := PadLockedOtherwise;
    Gpio^.Lines[Pin].Handler := Handler;
    Gpio^.Lines[Pin].Context := Context;
    Gpio^.Lines[Pin].LevelTriggered := Connection.LevelTriggered;
    WriteCommunity(Gpio, Location.Community, Location.InterruptStatusOffset, GroupBit(Location.BitInGroup));
    if Gpio^.InterruptConnected then
    begin
      Enabled := ReadCommunity(Gpio, Location.Community, Location.InterruptEnableOffset);
      WriteCommunity(Gpio, Location.Community, Location.InterruptEnableOffset,
        Enabled or GroupBit(Location.BitInGroup));
    end;
  end;
  After := ReadPad(Gpio, Location);
  UnlockGpio(Gpio, WereEnabled);
  ReportPadConnection(Gpio^.Soc, Location, Before, After, Connection, Outcome, Gpio^.InterruptConnected);
  Result := Outcome in [PadConnected, PadLockedOtherwise];
end;

procedure DisconnectIntelPad(Controller: PGpioController; Pin: LongWord);
const
  DrainSpins = 100000;
var
  Gpio: PIntelGpio;
  Location: TIntelPadLocation;
  Enabled: LongWord;
  WereEnabled: Boolean;
  Spins: LongWord;
begin
  Gpio := PIntelGpio(Controller^.Context);
  if Pin >= MaximumGpioNumbers then
    Exit;
  WereEnabled := LockGpio(Gpio);
  if LocateIntelGpio(Gpio^.Soc, Pin, Location) then
  begin
    Enabled := ReadCommunity(Gpio, Location.Community, Location.InterruptEnableOffset);
    WriteCommunity(Gpio, Location.Community, Location.InterruptEnableOffset,
      Enabled and not GroupBit(Location.BitInGroup));
    WriteCommunity(Gpio, Location.Community, Location.InterruptStatusOffset, GroupBit(Location.BitInGroup));
  end;
  Gpio^.Lines[Pin].Handler := nil;
  UnlockGpio(Gpio, WereEnabled);
  { A handler taken before the lock may still be running elsewhere. }
  Spins := 0;
  while (AtomicFetchAndAdd(Gpio^.Calling, 0) <> 0) and (Spins < DrainSpins) do
  begin
    CpuRelax;
    Inc(Spins);
  end;
  Gpio^.Lines[Pin].Context := nil;
end;

procedure SetIntelPadMasked(Controller: PGpioController; Pin: LongWord; Masked: Boolean);
var
  Gpio: PIntelGpio;
  Location: TIntelPadLocation;
  Enabled: LongWord;
  WereEnabled: Boolean;
begin
  Gpio := PIntelGpio(Controller^.Context);
  if not Gpio^.InterruptConnected or not LocateIntelGpio(Gpio^.Soc, Pin, Location) then
    Exit;
  WereEnabled := LockGpio(Gpio);
  Enabled := ReadCommunity(Gpio, Location.Community, Location.InterruptEnableOffset);
  if Masked then
    Enabled := Enabled and not GroupBit(Location.BitInGroup)
  else
  begin
    { The status first: what the line did while masked was served. }
    WriteCommunity(Gpio, Location.Community, Location.InterruptStatusOffset, GroupBit(Location.BitInGroup));
    Enabled := Enabled or GroupBit(Location.BitInGroup);
  end;
  WriteCommunity(Gpio, Location.Community, Location.InterruptEnableOffset, Enabled);
  UnlockGpio(Gpio, WereEnabled);
end;

function ReadIntelPad(Controller: PGpioController; Pin: LongWord): Boolean;
var
  Gpio: PIntelGpio;
  Location: TIntelPadLocation;
begin
  Gpio := PIntelGpio(Controller^.Context);
  if not LocateIntelGpio(Gpio^.Soc, Pin, Location) then
    Exit(False);
  Result := PadLevel(ReadCommunity(Gpio, Location.Community, PadConfigOffsetOf(Gpio, Location) + PadConfig0));
end;

{ The pad may be driven by its GPIO driver (pinctrl-intel's
  intel_gpio_request, and intel_pad_locked for the TX state): in GPIO
  mode, the host's, the driver's (not ACPI's), its TX state not locked. }
function PadDrivable(Gpio: PIntelGpio; constref Location: TIntelPadLocation): Boolean;
var
  State: TIntelPadState;
begin
  State := ReadPad(Gpio, Location);
  Result := (PadMode(State.Config0) = 0) and (State.Owner = PadOwnerHost) and State.DriverMode and
    not State.TransmitLocked;
end;

{ intel_gpio_set: PADCFG0's GPIOTXSTATE. }
procedure WriteIntelPad(Controller: PGpioController; Pin: LongWord; High: Boolean);
var
  Gpio: PIntelGpio;
  Location: TIntelPadLocation;
  Offset: LongWord;
  Value: LongWord;
  WereEnabled: Boolean;
begin
  Gpio := PIntelGpio(Controller^.Context);
  if not LocateIntelGpio(Gpio^.Soc, Pin, Location) or not PadDrivable(Gpio, Location) then
    Exit;
  Offset := PadConfigOffsetOf(Gpio, Location) + PadConfig0;
  WereEnabled := LockGpio(Gpio);
  Value := ReadCommunity(Gpio, Location.Community, Offset);
  if High then
    Value := Value or PadTransmitState
  else
    Value := Value and not PadTransmitState;
  WriteCommunity(Gpio, Location.Community, Offset, Value);
  UnlockGpio(Gpio, WereEnabled);
end;

{ intel_gpio_direction_input and _output: GPIOTXDIS (the input stays
  on either way, as __intel_gpio_set_direction leaves GPIORXDIS); an
  output's level set first. }
function SetIntelPadDirection(Controller: PGpioController; Pin: LongWord; Output, High: Boolean): Boolean;
var
  Gpio: PIntelGpio;
  Location: TIntelPadLocation;
  Offset: LongWord;
  Value: LongWord;
  WereEnabled: Boolean;
begin
  Gpio := PIntelGpio(Controller^.Context);
  if not LocateIntelGpio(Gpio^.Soc, Pin, Location) or not PadDrivable(Gpio, Location) then
    Exit(False);
  Offset := PadConfigOffsetOf(Gpio, Location) + PadConfig0;
  WereEnabled := LockGpio(Gpio);
  Value := ReadCommunity(Gpio, Location.Community, Offset);
  if Output then
  begin
    if High then
      Value := Value or PadTransmitState
    else
      Value := Value and not PadTransmitState;
    Value := Value and not PadTransmitDisabled;
  end
  else
    Value := Value or PadTransmitDisabled;
  WriteCommunity(Gpio, Location.Community, Offset, Value);
  UnlockGpio(Gpio, WereEnabled);
  Result := True;
end;

{ --- Probing ---------------------------------------------------------------------- }

{ Every group's interrupts disabled and their statuses cleared. }
procedure QuietCommunity(Gpio: PIntelGpio; Community: Integer);
var
  Entry: PIntelCommunity;
  Group: Integer;
  Location: TIntelPadLocation;
begin
  Entry := IntelGpioCommunity(Gpio^.Soc, Community);
  for Group := Entry^.FirstGroup to Entry^.FirstGroup + Entry^.GroupCount - 1 do
    if LocateIntelPad(Gpio^.Soc, Group, 0, Location) then
    begin
      WriteCommunity(Gpio, Community, Location.InterruptEnableOffset, 0);
      WriteCommunity(Gpio, Community, Location.InterruptStatusOffset, AllOnes);
    end;
end;

{ Every community's window mapped and read; False with Failed the one
  that could not be (no range, not mapped, all ones). }
function MapCommunities(Device: PPlatformDevice; Gpio: PIntelGpio; out Failed: Integer): Boolean;
var
  Community: Integer;
  Window: PIntelCommunityWindow;
  Length: QWord;
begin
  Result := False;
  for Community := 0 to Gpio^.Soc^.CommunityCount - 1 do
  begin
    Failed := Community;
    Window := @Gpio^.Communities[Community];
    if not PlatformMemoryRange(Device, Community, Window^.PhysicalStart, Length) then
      Exit;
    Window^.Length := Length;
    Window^.Registers := PByte(MapPlatformMemory(Device, Community, Length));
    if Window^.Registers = nil then
      Exit;
    Window^.Revision := ReadCommunity(Gpio, Community, IntelGpioRevision);
    if Window^.Revision = AllOnes then
      Exit;
    Window^.PadBase := ReadCommunity(Gpio, Community, IntelGpioPadBase);
    Window^.Stride := IntelPadConfigStride(Window^.Revision);
  end;
  Failed := -1;
  Result := True;
end;

function SocOf(Device: PPlatformDevice): PIntelGpioSoc;
var
  Index: Integer;
begin
  Result := FindIntelGpioSocOfUnique(@Device^.HardwareId[0], Device^.UniqueId);
  Index := 0;
  while (Result = nil) and (Index < Device^.CompatibleIdCount) do
  begin
    Result := FindIntelGpioSocOfUnique(@Device^.CompatibleIds[Index][0], Device^.UniqueId);
    Inc(Index);
  end;
end;

procedure UnmapCommunities(Gpio: PIntelGpio);
var
  Community: Integer;
begin
  for Community := 0 to High(Gpio^.Communities) do
    if Gpio^.Communities[Community].Registers <> nil then
    begin
      UnmapDeviceMemory(Gpio^.Communities[Community].Registers, Gpio^.Communities[Community].Length);
      Gpio^.Communities[Community].Registers := nil;
    end;
end;

function ProbeIntelGpio(Device: PPlatformDevice): Boolean;
var
  Gpio: PIntelGpio;
  Community: Integer;
begin
  Result := False;
  if SocOf(Device) = nil then
    Exit;
  Gpio := PIntelGpio(AllocateZeroedKernelMemory(SizeOf(TIntelGpio)));
  if Gpio = nil then
    Exit;
  Gpio^.Soc := SocOf(Device);
  if Device^.Resources.MemoryCount < Gpio^.Soc^.CommunityCount then
  begin
    ReportControllerUnusable(Device, Gpio^.Soc, 'its _CRS has fewer memory ranges than communities:',
      Device^.Resources.MemoryCount);
    FreeKernelMemory(Gpio);
    Exit;
  end;
  if not MapCommunities(Device, Gpio, Community) then
  begin
    ReportControllerUnusable(Device, Gpio^.Soc, 'not mapped, or its registers read all ones: community', Community);
    UnmapCommunities(Gpio);
    FreeKernelMemory(Gpio);
    Exit;
  end;
  InitializeSpinLock(Gpio^.Lock);
  for Community := 0 to Gpio^.Soc^.CommunityCount - 1 do
    QuietCommunity(Gpio, Community);
  Gpio^.Controller.Name := 'intel-gpio';
  Gpio^.Controller.Device := Device;
  Gpio^.Controller.PinCount := IntelGpioNumberLimit(Gpio^.Soc);
  if Gpio^.Controller.PinCount > MaximumGpioNumbers then
    Gpio^.Controller.PinCount := MaximumGpioNumbers;
  Gpio^.Controller.Connect := @ConnectIntelPad;
  Gpio^.Controller.Disconnect := @DisconnectIntelPad;
  Gpio^.Controller.SetMasked := @SetIntelPadMasked;
  Gpio^.Controller.ReadPin := @ReadIntelPad;
  Gpio^.Controller.WritePin := @WriteIntelPad;
  Gpio^.Controller.SetDirection := @SetIntelPadDirection;
  Gpio^.Controller.Context := Gpio;
  if Device^.Resources.InterruptCount > 0 then
    Gpio^.InterruptConnected := ConnectPlatformInterrupt(Device, 0, @HandleIntelGpioInterrupt, Gpio);
  RegisterGpioController(@Gpio^.Controller);
  if Device^.DeviceNode <> nil then
    PDeviceNode(Device^.DeviceNode)^.DriverContext := Gpio;
  ReportIntelController(Device, Gpio^.Soc, Gpio^.Communities, Gpio^.InterruptConnected);
  Result := True;
end;

{ --- Stopping ----------------------------------------------------------------- }

function GpioOfNode(Node: PDeviceNode): PIntelGpio;
begin
  Result := nil;
  if Node <> nil then
    Result := PIntelGpio(Node^.DriverContext);
end;

function RefuseIntelGpio(Device: PPlatformDevice): PChar;
var
  Gpio: PIntelGpio;
begin
  Result := nil;
  Gpio := GpioOfNode(PDeviceNode(Device^.DeviceNode));
  if Gpio <> nil then
    Result := GpioControllerStopRefusal(@Gpio^.Controller);
end;

function StopIntelGpio(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Gpio: PIntelGpio;
begin
  Gpio := GpioOfNode(Node);
  if Gpio = nil then
    Exit(True);
  { The consumers stopped first and gave their lines back. }
  if not UnregisterGpioController(@Gpio^.Controller) then
    Exit(False);
  if Gpio^.InterruptConnected then
    DisconnectPlatformInterrupt(Device, 0, @HandleIntelGpioInterrupt, Gpio);
  Gpio^.InterruptConnected := False;
  Result := True;
end;

procedure RemoveIntelGpio(Device: PPlatformDevice; Node: PDeviceNode);
var
  Gpio: PIntelGpio;
begin
  Gpio := GpioOfNode(Node);
  if Gpio = nil then
    Exit;
  Node^.DriverContext := nil;
  UnmapCommunities(Gpio);
  FreeKernelMemory(Gpio);
end;

const
  IntelGpioIds: array[0..7] of PChar = ('INT34C5', 'INTC1055', 'INTC105E', 'INTC1083', 'INT3452', 'INT34D1',
    'INT3453', nil);
  IntelGpioDriver: TPlatformDriver = (Name: 'intel-gpio'; Ids: @IntelGpioIds[0]; Probe: @ProbeIntelGpio);

procedure RegisterIntelGpioDriver;
begin
  RegisterAcpiPlatformDriver(IntelGpioDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  { docs/architecture/stop-and-start.md }
  SetAcpiPlatformDriverStop(IntelGpioDriver, @StopIntelGpio, @RemoveIntelGpio, @RefuseIntelGpio, nil);
end;

end.
