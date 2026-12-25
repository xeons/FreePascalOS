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
  Intel's LPSS ("Serial IO") I2C controllers: the PCI functions an Intel
  laptop's touchpad and touch screen buses are (Alder Lake-P's I2C #0,
  8086:51E8, on an MSI Raider GE76), with a DesignWare controller inside
  (Drivers.DesignWareI2c does the bus).

  Binding (at boot): every Intel function whose id Drivers.IntelLpssPlatforms
  knows; its BAR0 is mapped, its power state and capabilities read, and
  its ACPI companion found (the device under its root bridge whose _ADR
  is its device and function: \_SB.PC00.I2C0 for 00:15.0). A device's
  I2cSerialBus names that companion, which has no _HID and so is no
  platform device of the namespace walk's: one is added for it, whose
  interrupt is the PCI function's (MSI-X or MSI if it has them, else
  its interrupt line through _PRT). The controller is registered with
  the platform's input clock and line timings; nothing is written yet.

  Set up when a device on the bus is first used (the DesignWare prepare
  routine calls back here after the companion's _PS0): the function put
  in D0 if it is not, memory decoding and bus mastering on, then held in
  reset and let out (RESETS: the function and its DMA engine), and
  REMAP_ADDR given the BAR's address, as Linux's intel-lpss does; the
  I2C function's clock divider is left alone (the controller counts the
  platform's clock). Then the DesignWare setup proper: the firmware's
  SSCN/FMCN/FPCN counts if the companion has them, else computed.

  Runtime power (docs/architecture/driver-framework-runtime-power.md):
  Linux has two devices, the LPSS PCI function (intel-lpss-pci: allowed,
  no delay of its own; its runtime routines save the 64 private
  registers and hold the function in reset, and on resume let it out
  and write them back) and the DesignWare platform device below it
  (1000 ms autosuspend; disabled on suspend, i2c_dw_init on resume).
  Here they are one node, the PCI function's: 1000 ms, allowed; its
  suspend disables the DesignWare controller and then does
  intel_lpss_suspend, its resume intel_lpss_resume and then sets the
  DesignWare controller up again; the PCI bus saves and restores the
  configuration and the D-state around them. Transfers hold the node
  (Io.I2cBuses), so the touchpad's reads resume it.

  Stopping (docs/architecture/stop-and-start.md; Linux's
  intel_lpss_remove): the devices on the bus stop first, then the
  DesignWare side is stopped (bus unregistered, its devices' nodes
  removed, controller disabled, interrupt disconnected), the function
  held in reset; the removal frees the records and unmaps BAR 0. The
  companion's platform device stays (the namespace's); started again,
  the function is probed as at boot.

  Behaviour after Linux's intel-lpss and intel-lpss-pci (read for how
  the hardware behaves, not translated).
}
unit Drivers.IntelLpssI2c;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of Intel's LPSS I2C functions (by device ID): each becomes
  a DesignWare I2C controller of its ACPI companion. }
procedure RegisterIntelLpssI2cDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Runtime.Text,
  Kernel.Interrupts,
  Kernel.Scheduler,
  Kernel.Arch.Cpu,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceWalk,
  Io.AcpiNamespace,
  Io.AcpiPciDevices,
  Io.Pci,
  Io.PciLineInterrupts,
  Io.PciMessageInterrupts,
  Io.PlatformDevices,
  Drivers.IntelLpssPlatforms,
  Drivers.DesignWareI2cCore,
  Drivers.DesignWareI2cTransfers,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.RuntimePowerEngine,
  Io.RuntimePower,
  Io.PciBus;

const
  PciCapabilityPowerManagement = $01;
  PowerManagementControlStatus = 4;
  PowerStateMask = $3;
  { The PCI power management specification's D3hot to D0 recovery. }
  PowerUpMilliseconds = 10;
  AllOnes = $FFFFFFFF;
  { LPSS_PRIV_REG_COUNT: the private registers intel_lpss_suspend saves. }
  LpssPrivateRegisterCount = $100 div 4;
  { The DesignWare platform device's autosuspend delay (dw_i2c_plat_probe). }
  AutosuspendMilliseconds = 1000;

type
  TLpssInterruptKind = (LpssInterruptNone, LpssInterruptMessage, LpssInterruptLine);

  PLpssI2c = ^TLpssI2c;
  TLpssI2c = record
    Pci: PPciDevice;
    Platform: TLpssI2cPlatform;
    Registers: PByte;
    BarAddress: QWord;
    BarLength: QWord;
    Controller: PDesignWareI2c;
    InterruptKind: TLpssInterruptKind;
    { intel_lpss's priv_ctx. }
    PrivateContext: array[0..LpssPrivateRegisterCount - 1] of LongWord;
  end;

function ReadLpss(Lpss: PLpssI2c; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Lpss^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteLpss(Lpss: PLpssI2c; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Lpss^.Registers + Offset)^ := Value;
end;

procedure WritePciLocation(Pci: PPciDevice);
begin
  DebugWriteHex(Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Pci^.FunctionNumber);
end;

{ The D-state the function is in (0-3), 0 if it has no power management. }
function PowerStateOf(Pci: PPciDevice): LongWord;
var
  Capability: Word;
begin
  Capability := FindPciCapability(Pci, PciCapabilityPowerManagement);
  if Capability = 0 then
    Exit(0);
  Result := PciRead16(Pci, Capability + PowerManagementControlStatus) and PowerStateMask;
end;

procedure PowerUpFunction(Pci: PPciDevice);
var
  Capability: Word;
  Control: Word;
begin
  Capability := FindPciCapability(Pci, PciCapabilityPowerManagement);
  if Capability = 0 then
    Exit;
  Control := PciRead16(Pci, Capability + PowerManagementControlStatus);
  if (Control and PowerStateMask) = 0 then
    Exit;
  PciWrite16(Pci, Capability + PowerManagementControlStatus, Control and not PowerStateMask);
  SleepMilliseconds(PowerUpMilliseconds);
end;

{ --- The companion's interrupt -------------------------------------------------- }

procedure ReportInterrupt(Lpss: PLpssI2c);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite('Intel LPSS ');
  WritePciLocation(Lpss^.Pci);
  case Lpss^.InterruptKind of
    LpssInterruptMessage: DebugWriteLine(': interrupt by message (MSI)');
    LpssInterruptLine: DebugWriteLine(': interrupt by its PCI line (_PRT)');
  else
    DebugWriteLine(': NO interrupt (no MSI, line not routed): transfers are polled');
  end;
  DebugEndMessage;
end;

{ The companion platform device's interrupt connect routine: the PCI
  function's own interrupt. }
function ConnectLpssInterrupt(Context: Pointer; Device: PPlatformDevice; Index: Integer;
  Handler: TInterruptHandler; HandlerContext: Pointer): Boolean;
var
  Lpss: PLpssI2c;
begin
  Lpss := PLpssI2c(Context);
  Result := False;
  if Index <> 0 then
    Exit;
  if ConnectPciInterrupt(Lpss^.Pci, Handler, HandlerContext) <> PciInterruptNone then
    Lpss^.InterruptKind := LpssInterruptMessage
  else if ConnectPciLineInterrupt(Lpss^.Pci, Handler, HandlerContext) then
    Lpss^.InterruptKind := LpssInterruptLine;
  ReportInterrupt(Lpss);
  Result := Lpss^.InterruptKind <> LpssInterruptNone;
end;

function DisconnectLpssInterrupt(Context: Pointer; Device: PPlatformDevice; Index: Integer;
  Handler: TInterruptHandler; HandlerContext: Pointer): Boolean;
var
  Lpss: PLpssI2c;
begin
  Lpss := PLpssI2c(Context);
  Result := False;
  if (Index <> 0) or (Lpss^.InterruptKind = LpssInterruptNone) then
    Exit;
  Result := DisconnectPciInterrupt(Lpss^.Pci, Handler, HandlerContext);
  Lpss^.InterruptKind := LpssInterruptNone;
end;

{ --- Setting the function up ------------------------------------------------------ }

type
  { What the function's registers say after it was set up (read before
    the log line: no I/O inside it). }
  TLpssState = record
    PowerStateBefore: LongWord;
    PowerState: LongWord;
    ResetsBefore: LongWord;
    Resets: LongWord;
    Remap: QWord;
    ClockParameters: LongWord;
    ActiveTolerance: LongWord;
    IdleTolerance: LongWord;
  end;

procedure ReportReady(Lpss: PLpssI2c; constref State: TLpssState);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite('Intel LPSS ');
  DebugWrite(@Lpss^.Controller^.Device^.Path[0]);
  DebugWrite(': D');
  DebugWriteDecimal(State.PowerStateBefore);
  DebugWrite(' -> D');
  DebugWriteDecimal(State.PowerState);
  DebugWrite(', resets 0x');
  DebugWriteHex(State.ResetsBefore, 1);
  DebugWrite(' -> 0x');
  DebugWriteHex(State.Resets, 1);
  DebugWrite(', remap 0x');
  DebugWriteHex(State.Remap, 1);
  DebugWrite(', clock register 0x');
  DebugWriteHex(State.ClockParameters, 8);
  DebugWrite(', LTR active 0x');
  DebugWriteHex(State.ActiveTolerance, 8);
  DebugWrite(' idle 0x');
  DebugWriteHex(State.IdleTolerance, 8);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ReportUnusable(Lpss: PLpssI2c; Why: PChar; Value: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite('Intel LPSS ');
  WritePciLocation(Lpss^.Pci);
  DebugWrite(': NOT usable: ');
  DebugWrite(Why);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 8);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ The DesignWare prepare routine's platform hook. }
function PrepareLpssFunction(Controller: PDesignWareI2c): Boolean;
var
  Lpss: PLpssI2c;
  State: TLpssState;
  Capabilities: LongWord;
begin
  Result := False;
  Lpss := PLpssI2c(Controller^.PlatformContext);
  State.PowerStateBefore := PowerStateOf(Lpss^.Pci);
  PowerUpFunction(Lpss^.Pci);
  PciEnableDevice(Lpss^.Pci, True);
  Capabilities := ReadLpss(Lpss, LpssCapabilities);
  if Capabilities = AllOnes then
  begin
    ReportUnusable(Lpss, 'its registers read all ones (powered off?): capabilities', Capabilities);
    Exit;
  end;
  if LpssFunctionType(Capabilities) <> LpssTypeI2c then
  begin
    ReportUnusable(Lpss, 'not an I2C function: capabilities', Capabilities);
    Exit;
  end;
  State.ResetsBefore := ReadLpss(Lpss, LpssResets);
  WriteLpss(Lpss, LpssResets, 0);
  WriteLpss(Lpss, LpssResets, LpssResetsReleased);
  WriteLpss(Lpss, LpssRemapAddressLow, LongWord(Lpss^.BarAddress));
  WriteLpss(Lpss, LpssRemapAddressHigh, LongWord(Lpss^.BarAddress shr 32));
  State.PowerState := PowerStateOf(Lpss^.Pci);
  State.Resets := ReadLpss(Lpss, LpssResets);
  State.Remap := (QWord(ReadLpss(Lpss, LpssRemapAddressHigh)) shl 32) or ReadLpss(Lpss, LpssRemapAddressLow);
  State.ClockParameters := ReadLpss(Lpss, LpssClockParameters);
  State.ActiveTolerance := ReadLpss(Lpss, LpssActiveLatencyTolerance);
  State.IdleTolerance := ReadLpss(Lpss, LpssIdleLatencyTolerance);
  ReportReady(Lpss, State);
  Result := True;
end;

{ --- Binding ------------------------------------------------------------------------ }

function CompanionNode(Pci: PPciDevice): PAmlNode;
begin
  LockAmlInterpreter;
  Result := FindPciDeviceNode(Pci^.Segment, Pci^.Bus, Pci^.Device, Pci^.FunctionNumber);
  UnlockAmlInterpreter;
end;

function ExistingPlatformDevice(Node: PAmlNode): PPlatformDevice;
var
  Index: Integer;
begin
  for Index := 0 to PlatformDeviceCount - 1 do
    if PlatformDeviceAt(Index)^.Node = Pointer(Node) then
      Exit(PlatformDeviceAt(Index));
  Result := nil;
end;

{ The companion as a platform device, its interrupt the function's. }
function CompanionDevice(Lpss: PLpssI2c; Node: PAmlNode): PPlatformDevice;
var
  Device: TPlatformDevice;
begin
  Result := ExistingPlatformDevice(Node);
  if Result = nil then
  begin
    ZeroMemory(@Device, SizeOf(Device));
    Device.Node := Node;
    Device.DeviceTreeNode := NoDeviceTreeNode;
    LockAmlInterpreter;
    BuildPath(Node, Device.Path);
    Device.Status := LongWord(ChildInteger(Node, '_STA', $F));
    UnlockAmlInterpreter;
    CopyText(@Device.HardwareId[0], 'INTEL-LPSS-I2C', PlatformIdLength);
    Device.Segment := Lpss^.Pci^.Segment;
    if not AddPlatformDevice(Device) then
      Exit;
    Result := PlatformDeviceAt(PlatformDeviceCount - 1);
  end;
  { Its interrupt: the PCI function's (numbered for the log by the
    interrupt line register the firmware wrote in its configuration
    space; the routing is _PRT's). }
  Result^.Resources.InterruptCount := 1;
  Result^.Resources.Interrupts[0].Number := PciRead8(Lpss^.Pci, PciConfigurationInterruptLine);
  Result^.Resources.Interrupts[0].LevelTriggered := True;
  Result^.Resources.Interrupts[0].ActiveLow := True;
  Result^.Resources.Interrupts[0].Shared := True;
  Result^.InterruptConnect := @ConnectLpssInterrupt;
  Result^.InterruptDisconnect := @DisconnectLpssInterrupt;
  Result^.InterruptController := Lpss;
  Result^.DriverName := 'intel-lpss-i2c';
end;

procedure ReportFound(Lpss: PLpssI2c; Node: PAmlNode; Path: PChar; PowerState, Capabilities: LongWord);
var
  InterruptPin: Byte;
begin
  InterruptPin := PciRead8(Lpss^.Pci, PciConfigurationInterruptLine + 1);
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite('Intel LPSS I2C ');
  WritePciLocation(Lpss^.Pci);
  DebugWrite(' (8086:');
  DebugWriteHex(Lpss^.Pci^.DeviceId, 4);
  DebugWrite(', ');
  DebugWrite(Lpss^.Platform.Name);
  DebugWrite(') at 0x');
  DebugWriteHex(Lpss^.BarAddress, 1);
  DebugWrite(': clock ');
  DebugWriteDecimal(Lpss^.Platform.ClockKilohertz div 1000);
  DebugWrite(' MHz, SDA hold ');
  DebugWriteDecimal(Lpss^.Platform.SdaHoldNanoseconds);
  DebugWrite(' ns, falls SDA ');
  DebugWriteDecimal(Lpss^.Platform.SdaFallNanoseconds);
  DebugWrite(' SCL ');
  DebugWriteDecimal(Lpss^.Platform.SclFallNanoseconds);
  DebugWrite(' ns, D');
  DebugWriteDecimal(PowerState);
  if PowerState = 0 then
  begin
    DebugWrite(', capabilities 0x');
    DebugWriteHex(Capabilities, 8);
  end;
  DebugWrite(', interrupt pin ');
  DebugWriteDecimal(InterruptPin);
  if Node = nil then
    DebugWriteLine(', NO ACPI companion (_ADR): devices on it cannot be found; not used')
  else
  begin
    DebugWrite(', ACPI companion ');
    DebugWrite(Path);
    DebugWriteLine(': registered, set up when a device on it is used');
  end;
  DebugEndMessage;
end;

function ProbeLpss(Pci: PPciDevice; PciNode: PDeviceNode; constref Platform: TLpssI2cPlatform): Boolean;
var
  Lpss: PLpssI2c;
  Bar: TPciBar;
  Node: PAmlNode;
  Device: PPlatformDevice;
  Timing: TDesignWarePlatformTiming;
  PowerState: LongWord;
  Capabilities: LongWord;
begin
  Result := False;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort or (Bar.SizeInBytes < LpssMinimumBarLength) then
    Exit;
  Lpss := PLpssI2c(AllocateZeroedKernelMemory(SizeOf(TLpssI2c)));
  if Lpss = nil then
    Exit;
  Lpss^.Pci := Pci;
  Lpss^.Platform := Platform;
  Lpss^.BarAddress := Bar.PhysicalAddress;
  Lpss^.BarLength := Bar.SizeInBytes;
  Lpss^.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  if Lpss^.Registers = nil then
  begin
    FreeKernelMemory(Lpss);
    Exit;
  end;
  PowerState := PowerStateOf(Pci);
  Capabilities := 0;
  if PowerState = 0 then
    Capabilities := ReadLpss(Lpss, LpssCapabilities);
  Node := CompanionNode(Pci);
  Device := nil;
  if Node <> nil then
    Device := CompanionDevice(Lpss, Node);
  if Device = nil then
  begin
    ReportFound(Lpss, nil, nil, PowerState, Capabilities);
    UnmapDeviceMemory(Lpss^.Registers, Lpss^.BarLength);
    FreeKernelMemory(Lpss);
    Exit;
  end;
  ReportFound(Lpss, Node, @Device^.Path[0], PowerState, Capabilities);
  Timing.ClockKilohertz := Platform.ClockKilohertz;
  Timing.SdaHoldNanoseconds := Platform.SdaHoldNanoseconds;
  Timing.SdaFallNanoseconds := Platform.SdaFallNanoseconds;
  Timing.SclFallNanoseconds := Platform.SclFallNanoseconds;
  { Its platform hook set before the bus is registered: a device on it
    may be started (and prepare it) from inside the registration. }
  Lpss^.Controller := RegisterDesignWareController(Device, PciNode, Lpss^.Registers, Bar.PhysicalAddress, Timing,
    @PrepareLpssFunction, Lpss);
  if Lpss^.Controller = nil then
  begin
    UnmapDeviceMemory(Lpss^.Registers, Lpss^.BarLength);
    FreeKernelMemory(Lpss);
    Exit;
  end;
  if PciNode <> nil then
    PciNode^.DriverContext := Lpss;
  Result := True;
end;

{ i2c_dw_runtime_suspend, then intel_lpss_suspend: the context saved and,
  an I2C function being no UART, the function held in reset. }
function SuspendLpssI2cDevice(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Lpss: PLpssI2c;
  Index: LongInt;
begin
  Result := RuntimePowerDone;
  Lpss := PLpssI2c(Node^.DriverContext);
  if Lpss = nil then
    Exit;
  SuspendDesignWareController(Lpss^.Controller);
  for Index := 0 to LpssPrivateRegisterCount - 1 do
    Lpss^.PrivateContext[Index] := ReadLpss(Lpss, LpssPrivateOffset + LongWord(Index) * 4);
  WriteLpss(Lpss, LpssResets, 0);
end;

{ intel_lpss_resume (out of reset, the context written back), then
  i2c_dw_runtime_resume. }
function ResumeLpssI2cDevice(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Lpss: PLpssI2c;
  Index: LongInt;
begin
  Result := RuntimePowerDone;
  Lpss := PLpssI2c(Node^.DriverContext);
  if Lpss = nil then
    Exit;
  WriteLpss(Lpss, LpssResets, LpssResetsReleased);
  for Index := 0 to LpssPrivateRegisterCount - 1 do
    WriteLpss(Lpss, LpssPrivateOffset + LongWord(Index) * 4, Lpss^.PrivateContext[Index]);
  ResumeDesignWareController(Lpss^.Controller);
end;

function StopLpssI2cDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Lpss: PLpssI2c;
begin
  Lpss := PLpssI2c(Node^.DriverContext);
  if Lpss = nil then
    Exit(True);
  Result := StopDesignWareController(Lpss^.Controller);
  if not Result then
    Exit;
  { Held in reset (the function and its DMA engine), as the next start's
    prepare finds it. }
  if ReadLpss(Lpss, LpssCapabilities) <> AllOnes then
    WriteLpss(Lpss, LpssResets, 0);
end;

procedure RemoveLpssI2cDevice(Node: PDeviceNode);
var
  Lpss: PLpssI2c;
begin
  Lpss := PLpssI2c(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Lpss = nil then
    Exit;
  FreeDesignWareController(Lpss^.Controller);
  UnmapDeviceMemory(Lpss^.Registers, Lpss^.BarLength);
  FreeKernelMemory(Lpss);
end;

const
  MaximumLpssIds = 192;

var
  LpssMatches: array[0..MaximumLpssIds] of TDeviceMatch;
  LpssDescription: TDriverDescription;

procedure AppendText(Destination: PChar; Source: PChar; Capacity: PtrUInt);
var
  Used: PtrUInt;
begin
  Used := TextLength(Destination);
  if Used + 1 < Capacity then
    CopyText(Destination + Used, Source, Capacity - Used);
end;

{ An HS-UART or SPI function: declined, saying what it is (the device
  manager shows the reason). }
function DeclineOtherFunction(Node: PDeviceNode; constref Found: TLpssOtherFunction): TDeviceStartStatus;
const
  ReasonLength = 160;
var
  Reason: array[0..ReasonLength - 1] of Char;
  Number: TNumberText;
begin
  CopyText(@Reason[0], 'an LPSS ', ReasonLength);
  if Found.FunctionType = LpssTypeUart then
    AppendText(@Reason[0], 'HS-UART ', ReasonLength)
  else
    AppendText(@Reason[0], 'SPI ', ReasonLength);
  AppendText(@Reason[0], FormatDecimal(Found.Number, Number), ReasonLength);
  AppendText(@Reason[0], ' function of ', ReasonLength);
  AppendText(@Reason[0], Found.Name, ReasonLength);
  if Found.FunctionType = LpssTypeUart then
    AppendText(@Reason[0], ': no driver drives LPSS UARTs yet (Linux: 8250_dw through intel-lpss)', ReasonLength)
  else
    AppendText(@Reason[0], ': no SPI controller driver yet (Linux: spi-pxa2xx through intel-lpss)', ReasonLength);
  SetNodeReason(Node, @Reason[0]);
  Result := DeviceStartDeclined;
end;

function StartLpssI2cDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Platform: TLpssI2cPlatform;
  Other: TLpssOtherFunction;
begin
  Pci := PciOfNode(Node);
  if FindLpssOtherFunction(Pci^.DeviceId, Other) then
    Exit(DeclineOtherFunction(Node, Other));
  if not FindLpssI2cPlatform(Pci^.DeviceId, Platform) then
    Exit(DeviceStartDeclined);
  if ProbeLpss(Pci, Node, Platform) then
  begin
    { intel_lpss_pci_probe's pm_runtime_put and pm_runtime_allow, with
      the DesignWare device's delay. }
    SetDevicePowerDelay(Node, AutosuspendMilliseconds);
    AllowDevicePowerDown(Node);
    DeviceSupportsRuntimePower(Node);
    Exit(DeviceStartOk);
  end;
  SetNodeReason(Node, 'no ACPI companion, or its controller could not be registered');
  Result := DeviceStartFailed;
end;

procedure RegisterIntelLpssI2cDriver;
var
  Index: Integer;
  Count: Integer;
begin
  Count := 0;
  for Index := 0 to LpssI2cIdCount - 1 do
    if Count < MaximumLpssIds then
    begin
      LpssMatches[Count] := PciDeviceMatch(IntelVendorId, LpssI2cIdAt(Index), nil);
      Inc(Count);
    end;
  for Index := 0 to LpssOtherIdCount - 1 do
    if Count < MaximumLpssIds then
    begin
      LpssMatches[Count] := PciDeviceMatch(IntelVendorId, LpssOtherIdAt(Index), nil);
      Inc(Count);
    end;
  LpssMatches[Count] := EndOfMatches;
  RegisterPciDriver(LpssDescription, 'intel-lpss-i2c', @LpssMatches[0], DeviceServiceIoSystem, @StartLpssI2cDevice);
  { docs/architecture/stop-and-start.md }
  LpssDescription.StopDevice := @StopLpssI2cDevice;
  LpssDescription.RemoveDevice := @RemoveLpssI2cDevice;
  LpssDescription.RuntimeSuspend := @SuspendLpssI2cDevice;
  { intel_lpss_prepare answers 0: resumed for every system sleep. }
  LpssDescription.Flags := LpssDescription.Flags or DriverFlagNoDirectComplete;
  LpssDescription.RuntimeResume := @ResumeLpssI2cDevice;
end;

end.
