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
  Intel's SMBus host controller (the PCH's or ICH's function 31.3 or
  31.4, 8086:2930 on QEMU's q35 and its ICH9) as an I2C bus that does
  SMBus transactions only (Io.I2cBuses' Smbus routine): Linux's
  i2c-i801, its PCI ID table and per-chip features
  (Drivers.I801SmbusTransactions carries the transactions out).

  Binding: an Intel function whose id the table knows; BAR 4 (its I/O
  range) is used, the host enabled in its host configuration if the
  firmware left it off (Linux logs "Enabling SMBus device" then), I/O
  decoding on. Its ACPI companion (\_SB.PCI0.SMB0 on q35, by _ADR as an
  LPSS controller's) becomes a platform device if the namespace walk
  did not make one, and the devices whose I2cSerialBus names it become
  nodes on the bus (Io.I2cBusNodes): Linux's i2c_acpi_register_devices
  on an adapter with an ACPI companion. Linux also instantiates the
  memory modules' SPD EEPROMs from the DMI tables (i2c_register_spd):
  not done here.

  The TCO watchdog (i801_add_tco): on the PCHs Linux marks
  FEATURE_TCO_CNL, when TCOCTL (54h) has bit 8, the itco-wdt
  sub-function with TCOBASE (50h, bit 0 cleared) and iTCO version 6
  (Drivers.IntelTcoWatchdog); FEATURE_TCO_SPT's (Sunrise Point to Comet
  Lake V): version 4, NO_REBOOT in SMBCTRL at the P2SB's BAR plus
  C6000Ch (CF000Ch on Denverton; Drivers.IntelP2sb). Linux skips both when the firmware
  has a WDAT table (acpi_has_watchdog), whose driver is not built here:
  the TCO is used then too.

  Not done (Linux does): the interrupt (completions are polled every
  quarter millisecond, as Linux without one), PEC, Host Notify and the
  GPIO multiplexer platform devices.

  ACPI's claim (i801_acpi_io_handler): once AML touches the SMBus I/O
  range, the firmware has the host for good: the driver's transactions
  fail (Linux: -EBUSY) and the function is held up. Linux watches the
  SystemIO operation regions in the companion's scope; here every AML
  access to the range counts (Io.AcpiNamespace's port watch). Linux
  resumes the function before AML's access goes on (get_sync); here,
  inside the interpreter (whose lock a resume may need for _PS0), the
  resume is asked and not waited for.

  Runtime power (i801_probe): 1000 ms autosuspend, allowed; each
  transaction holds the function (i801_access, through Io.I2cBuses).
  No runtime routines of its own (Linux has none): the PCI bus saves
  the configuration and, with a PM capability, puts it in D3hot.

  Stopping (docs/architecture/stop-and-start.md): the bus unregistered
  (the devices on it stop first), the host configuration and control
  given back as the firmware had them; removal frees the record.
}
unit Drivers.I801Smbus;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of Intel's SMBus host functions (by device ID). }
procedure RegisterI801SmbusDriver;

{ i801_add_tco's choice by device id: 0 none, 1 FEATURE_TCO_SPT, 2
  FEATURE_TCO_CNL. }
function I801TcoKind(DeviceId: Word): LongInt;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Scheduler,
  Memory.KernelHeap,
  Hal.PortIo,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceWalk,
  Io.AcpiNamespace,
  Io.AcpiPciDevices,
  Io.Pci,
  Io.PciBus,
  Io.PlatformDevices,
  Io.I2cBuses,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.RuntimePower,
  Io.Watchdog,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Drivers.IntelP2sb,
  Drivers.I801SmbusTransactions,
  Debug.Output;

const
  IntelVendorId = $8086;
  SmbusBar = 4;
  NanosecondsPerMillisecond = 1000 * 1000;
  { Polls spin this long before they sleep between looks: a byte data
    transaction at 100 kHz is some 0.4 ms. }
  SpinNanoseconds = 2 * NanosecondsPerMillisecond;
  PauseNanoseconds = 250 * 1000;
  { i801_probe's pm_runtime_set_autosuspend_delay. }
  AutosuspendMilliseconds = 1000;

type
  TI801Id = record
    DeviceId: Word;
    Features: Word;
  end;

const
  { Linux's i801_ids (7.3), the features this driver uses. }
  I801Ids: array[0..69] of TI801Id = (
    (DeviceId: $2413; Features: 0), (DeviceId: $2423; Features: 0), (DeviceId: $2443; Features: 0),
    (DeviceId: $2483; Features: 0), (DeviceId: $24C3; Features: I801FeaturesIch4),
    (DeviceId: $24D3; Features: I801FeaturesIch5), (DeviceId: $25A4; Features: I801FeaturesIch5),
    (DeviceId: $266A; Features: I801FeaturesIch5), (DeviceId: $27DA; Features: I801FeaturesIch5),
    (DeviceId: $269B; Features: I801FeaturesIch5), (DeviceId: $283E; Features: I801FeaturesIch5),
    (DeviceId: $2930; Features: I801FeaturesIch5), (DeviceId: $5032; Features: I801FeaturesIch5),
    (DeviceId: $3A30; Features: I801FeaturesIch5), (DeviceId: $3A60; Features: I801FeaturesIch5),
    (DeviceId: $3B30; Features: I801FeaturesIch5), (DeviceId: $1C22; Features: I801FeaturesIch5),
    (DeviceId: $1D22; Features: I801FeaturesIch5), (DeviceId: $1D70; Features: I801FeaturesIch5),
    (DeviceId: $1D71; Features: I801FeaturesIch5), (DeviceId: $1D72; Features: I801FeaturesIch5),
    (DeviceId: $2330; Features: I801FeaturesIch5), (DeviceId: $1E22; Features: I801FeaturesIch5),
    (DeviceId: $8C22; Features: I801FeaturesIch5), (DeviceId: $9C22; Features: I801FeaturesIch5),
    (DeviceId: $1F3C; Features: I801FeaturesIch5), (DeviceId: $8D22; Features: I801FeaturesIch5),
    (DeviceId: $8D7D; Features: I801FeaturesIch5), (DeviceId: $8D7E; Features: I801FeaturesIch5),
    (DeviceId: $8D7F; Features: I801FeaturesIch5), (DeviceId: $23B0; Features: I801FeaturesIch5),
    (DeviceId: $31D4; Features: I801FeaturesIch5), (DeviceId: $8CA2; Features: I801FeaturesIch5),
    (DeviceId: $9CA2; Features: I801FeaturesIch5), (DeviceId: $0F12; Features: I801FeaturesIch5),
    (DeviceId: $2292; Features: I801FeaturesIch5), (DeviceId: $A123; Features: I801FeaturesIch5),
    (DeviceId: $9D23; Features: I801FeaturesIch5), (DeviceId: $18DF; Features: I801FeaturesIch5),
    (DeviceId: $19DF; Features: I801FeaturesIch5), (DeviceId: $1BC9; Features: I801FeaturesIch5),
    (DeviceId: $5AD4; Features: I801FeaturesIch5), (DeviceId: $A1A3; Features: I801FeaturesIch5),
    (DeviceId: $A223; Features: I801FeaturesIch5), (DeviceId: $A2A3; Features: I801FeaturesIch5),
    (DeviceId: $A323; Features: I801FeaturesIch5), (DeviceId: $9DA3; Features: I801FeaturesIch5),
    (DeviceId: $34A3; Features: I801FeaturesIch5), (DeviceId: $38A3; Features: I801FeaturesIch5),
    (DeviceId: $02A3; Features: I801FeaturesIch5), (DeviceId: $06A3; Features: I801FeaturesIch5),
    (DeviceId: $A3A3; Features: I801FeaturesIch5), (DeviceId: $4B23; Features: I801FeaturesIch5),
    (DeviceId: $A0A3; Features: I801FeaturesIch5), (DeviceId: $43A3; Features: I801FeaturesIch5),
    (DeviceId: $4DA3; Features: I801FeaturesIch5), (DeviceId: $7AA3; Features: I801FeaturesIch5),
    (DeviceId: $51A3; Features: I801FeaturesIch5), (DeviceId: $54A3; Features: I801FeaturesIch5),
    (DeviceId: $7A23; Features: I801FeaturesIch5), (DeviceId: $7E22; Features: I801FeaturesIch5),
    (DeviceId: $AE22; Features: I801FeaturesIch5), (DeviceId: $7F23; Features: I801FeaturesIch5),
    (DeviceId: $5796; Features: I801FeaturesIch5), (DeviceId: $5827; Features: I801FeaturesIch5),
    (DeviceId: $7722; Features: I801FeaturesIch5), (DeviceId: $E322; Features: I801FeaturesIch5),
    (DeviceId: $E422; Features: I801FeaturesIch5), (DeviceId: $4D22; Features: I801FeaturesIch5),
    (DeviceId: $6E23; Features: I801FeaturesIch5));

type
  PI801Smbus = ^TI801Smbus;
  TI801Smbus = record
    Bus: TI2cBus;
    Pci: PPciDevice;
    Ports: Word;
    Host: TI801Host;
    { Polling: when this wait began, and whether it spins yet. }
    WaitStarted: QWord;
    EnabledByUs: Boolean;
    Node: PDeviceNode;
    BarLength: Word;
    { AML touched the SMBus range (Linux's acpi_reserved). }
    AcpiReserved: Boolean;
  end;

{ --- Register access ------------------------------------------------------------ }

function ReadHost(Context: Pointer; Offset: LongWord): Byte;
begin
  Result := ReadPortByte(PI801Smbus(Context)^.Ports + Word(Offset));
end;

procedure WriteHost(Context: Pointer; Offset: LongWord; Value: Byte);
begin
  WritePortByte(PI801Smbus(Context)^.Ports + Word(Offset), Value);
end;

function ReadHostConfiguration(Context: Pointer; Offset: LongWord): Byte;
begin
  Result := PciRead8(PI801Smbus(Context)^.Pci, Word(Offset));
end;

procedure WriteHostConfiguration(Context: Pointer; Offset: LongWord; Value: Byte);
begin
  PciWrite8(PI801Smbus(Context)^.Pci, Word(Offset), Value);
end;

function HostMilliseconds(Context: Pointer): QWord;
begin
  Result := ClockNanoseconds div NanosecondsPerMillisecond;
end;

{ A quarter millisecond: spun for the first two milliseconds of a
  transaction's wait (most are over by then), slept after. }
procedure PauseHost(Context: Pointer);
var
  Smbus: PI801Smbus;
  Now: QWord;
  SpinUntil: QWord;
begin
  Smbus := PI801Smbus(Context);
  Now := ClockNanoseconds;
  if Now - Smbus^.WaitStarted > SpinNanoseconds then
  begin
    SleepMilliseconds(1);
    Exit;
  end;
  SpinUntil := Now + PauseNanoseconds;
  while ClockNanoseconds < SpinUntil do
    CpuRelax;
end;

{ --- The bus ------------------------------------------------------------------- }

function PrepareI801(Bus: PI2cBus; Speed: LongWord): Boolean;
begin
  { SMBus runs at the host's own clock (100 kHz); nothing to set. }
  Result := True;
end;

function SmbusOnI801(Bus: PI2cBus; Address: Word; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): TI2cResult;
var
  Smbus: PI801Smbus;
  Status: LongInt;
begin
  Smbus := PI801Smbus(Bus^.Context);
  if Address > $7F then
    Exit(I2cBadRequest);
  if Smbus^.AcpiReserved then
    Exit(I2cFailed);
  Smbus^.WaitStarted := ClockNanoseconds;
  Status := I801Transaction(Smbus^.Host, Byte(Address), Protocol, IsRead, Command, Data, DataLength);
  case Status of
    ErrorNone: Result := I2cDone;
    ErrorNoSuchAddress: Result := I2cNoAnswer;
    ErrorWouldBlock: Result := I2cArbitrationLost;
    ErrorTimedOut: Result := I2cTimedOut;
    ErrorUnsupported: Result := I2cUnsupported;
    ErrorProtocol: Result := I2cProtocolError;
    ErrorBusy: Result := I2cFailed;
  else
    Result := I2cFailed;
  end;
end;

{ --- Binding ------------------------------------------------------------------- }

function FeaturesOf(DeviceId: Word; out Features: LongWord): Boolean;
var
  Index: Integer;
begin
  Features := 0;
  for Index := Low(I801Ids) to High(I801Ids) do
    if I801Ids[Index].DeviceId = DeviceId then
    begin
      Features := I801Ids[Index].Features;
      Exit(True);
    end;
  Result := False;
end;

function CompanionNode(Pci: PPciDevice): PAmlNode;
begin
  LockAmlInterpreter;
  Result := FindPciDeviceNode(Pci^.Segment, Pci^.Bus, Pci^.Device, Pci^.FunctionNumber);
  UnlockAmlInterpreter;
end;

{ The companion as a platform device (one of the namespace walk's if it
  has a _HID, else added). No interrupt: the host is polled. }
function CompanionDevice(Pci: PPciDevice; Node: PAmlNode): PPlatformDevice;
var
  Device: TPlatformDevice;
  Index: Integer;
begin
  for Index := 0 to PlatformDeviceCount - 1 do
    if PlatformDeviceAt(Index)^.Node = Pointer(Node) then
      Exit(PlatformDeviceAt(Index));
  ZeroMemory(@Device, SizeOf(Device));
  Device.Node := Node;
  Device.DeviceTreeNode := NoDeviceTreeNode;
  LockAmlInterpreter;
  BuildPath(Node, Device.Path);
  Device.Status := LongWord(ChildInteger(Node, '_STA', $F));
  UnlockAmlInterpreter;
  CopyText(@Device.HardwareId[0], 'INTEL-I801-SMBUS', PlatformIdLength);
  Device.Segment := Pci^.Segment;
  Device.DriverName := 'i801-smbus';
  if not AddPlatformDevice(Device) then
    Exit(nil);
  Result := PlatformDeviceAt(PlatformDeviceCount - 1);
end;

procedure ReportFound(Smbus: PI801Smbus; Companion: PPlatformDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite('Intel SMBus host ');
  DebugWriteHex(Smbus^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Smbus^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Smbus^.Pci^.FunctionNumber);
  DebugWrite(' (8086:');
  DebugWriteHex(Smbus^.Pci^.DeviceId, 4);
  DebugWrite(') at I/O 0x');
  DebugWriteHex(Smbus^.Ports, 4);
  if Smbus^.EnabledByUs then
    DebugWrite(', enabled (the firmware had it off)');
  if (Smbus^.Host.Features and I801FeatureBlockBuffer) <> 0 then
    DebugWrite(', block buffer');
  if (Smbus^.Host.Features and I801FeatureI2cBlockRead) <> 0 then
    DebugWrite(', I2C block read');
  if (Smbus^.Host.OriginalConfiguration and I801HostConfigurationSpdWriteDisable) <> 0 then
    DebugWrite(', SPD write disabled');
  if Companion = nil then
    DebugWriteLine(', no ACPI companion: no devices on it')
  else
  begin
    DebugWrite(', ACPI companion ');
    DebugWrite(@Companion^.Path[0]);
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

{ The interpreter's lock held. }
procedure NoteAcpiAccess(Context: Pointer; Port: Word);
var
  Smbus: PI801Smbus;
begin
  Smbus := PI801Smbus(Context);
  if Smbus^.AcpiReserved then
    Exit;
  Smbus^.AcpiReserved := True;
  DebugWriteLine('[i801] BIOS is accessing SMBus registers: driver SMBus register access inhibited');
  if DevicePowerIsActive(Smbus^.Node) then
    HoldDevicePowerNoResume(Smbus^.Node)
  else
    HoldDevicePowerAsync(Smbus^.Node);
end;

const
  { i801_ids' FEATURE_TCO_SPT and FEATURE_TCO_CNL (Linux 7.3.7). }
  TcoSptIds: array[0..7] of Word = ($A123, $9D23, $19DF, $A1A3, $A223, $A2A3, $A3A3, $0000);
  TcoCnlIds: array[0..24] of Word = ($18DF, $1BC9, $A323, $9DA3, $34A3, $38A3, $02A3, $06A3, $4B23, $A0A3,
    $43A3, $4DA3, $7AA3, $51A3, $54A3, $7A23, $7E22, $AE22, $7F23, $7722, $E322, $E422, $4D22, $6E23, $0000);
  TcoBaseRegister = $50;
  TcoControlRegister = $54;
  TcoControlEnable = $100;
  { SBREG_SMBCTRL, SBREG_SMBCTRL_DNV. }
  SidebandSmbusControl = $C6000C;
  SidebandSmbusControlDenverton = $CF000C;

function I801TcoKind(DeviceId: Word): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  if DeviceId = 0 then
    Exit;
  for Index := Low(TcoSptIds) to High(TcoSptIds) do
    if TcoSptIds[Index] = DeviceId then
      Exit(1);
  for Index := Low(TcoCnlIds) to High(TcoCnlIds) do
    if TcoCnlIds[Index] = DeviceId then
      Exit(2);
end;

{ i801_add_tco. }
procedure AddTco(Node: PDeviceNode; Pci: PPciDevice);
var
  Kind: LongInt;
  Base, Control: LongWord;
  Identity: TSubFunctionIdentity;
  Cell: PDeviceNode;
  SidebandStart, SidebandLength: QWord;
begin
  SidebandStart := 0;
  Kind := I801TcoKind(Pci^.DeviceId);
  { "If we have ACPI based watchdog use that instead". }
  if (Kind = 0) or AcpiHasWatchdog then
    Exit;
  Base := PciRead32(Pci, TcoBaseRegister);
  Control := PciRead32(Pci, TcoControlRegister);
  if (Control and TcoControlEnable) = 0 then
    Exit;
  if Kind = 1 then
  begin
    { i801_add_tco_spt: NO_REBOOT in SMBCTRL through the P2SB. }
    if not P2sbBar(0, SidebandStart, SidebandLength) then
    begin
      DebugWriteTag('i801');
      DebugWriteLine('failed to create iTCO device (no P2SB BAR)');
      Exit;
    end;
    if Pci^.DeviceId = $19DF then
      SidebandStart := SidebandStart + SidebandSmbusControlDenverton
    else
      SidebandStart := SidebandStart + SidebandSmbusControl;
  end;
  ZeroMemory(@Identity, SizeOf(Identity));
  CopyText(@Identity.Name[0], 'i801-smbus.itco-wdt', SizeOf(Identity.Name));
  Cell := CreateSubFunctionNode(Node, 'itco', Identity, 'Intel TCO watchdog', nil);
  if Cell = nil then
    Exit;
  LockDeviceTree;
  if Kind = 1 then
  begin
    SetNodeIntegerProperty(Cell, 'itco.version', 4);
    SetNodeIntegerProperty(Cell, 'itco.gcs', SidebandStart);
  end
  else
    SetNodeIntegerProperty(Cell, 'itco.version', 6);
  SetNodeIntegerProperty(Cell, 'itco.tco-base', Base and not LongWord(1));
  SetNodeTextProperty(Cell, 'itco.name', 'Intel PCH');
  UnlockDeviceTree;
end;

function StartI801Device(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Bar: TPciBar;
  Smbus: PI801Smbus;
  Features: LongWord;
  Configuration: Byte;
  Companion: PPlatformDevice;
  AmlNode: PAmlNode;
begin
  Pci := PciOfNode(Node);
  if (Pci = nil) or not FeaturesOf(Pci^.DeviceId, Features) then
    Exit(DeviceStartDeclined);
  if not PciReadBar(Pci, SmbusBar, Bar) or not Bar.IsIoPort or (Bar.PhysicalAddress = 0) or
    (Bar.PhysicalAddress > $FFFF) then
  begin
    SetNodeReason(Node, 'no SMBus I/O range (BAR 4)');
    Exit(DeviceStartFailed);
  end;
  Smbus := PI801Smbus(AllocateZeroedKernelMemory(SizeOf(TI801Smbus)));
  if Smbus = nil then
    Exit(DeviceStartFailed);
  Smbus^.Pci := Pci;
  Smbus^.Node := Node;
  Smbus^.Ports := Word(Bar.PhysicalAddress);
  Smbus^.BarLength := Word(Bar.SizeInBytes);
  PciEnableDevice(Pci, False);
  Configuration := PciRead8(Pci, I801HostConfiguration);
  Smbus^.EnabledByUs := (Configuration and I801HostConfigurationEnable) = 0;
  Smbus^.Host.Access.Context := Smbus;
  Smbus^.Host.Access.Read := @ReadHost;
  Smbus^.Host.Access.Write := @WriteHost;
  Smbus^.Host.Access.ReadConfiguration := @ReadHostConfiguration;
  Smbus^.Host.Access.WriteConfiguration := @WriteHostConfiguration;
  Smbus^.Host.Access.Pause := @PauseHost;
  Smbus^.Host.Access.Now := @HostMilliseconds;
  Smbus^.Host.Features := Features;
  SetUpI801Host(Smbus^.Host);
  AmlNode := CompanionNode(Pci);
  Companion := nil;
  if AmlNode <> nil then
    Companion := CompanionDevice(Pci, AmlNode);
  ReportFound(Smbus, Companion);
  Smbus^.Bus.Name := 'i801-smbus';
  Smbus^.Bus.Kind := 'i801';
  Smbus^.Bus.Device := Companion;
  if Companion <> nil then
    Smbus^.Bus.Node := Node;
  Smbus^.Bus.Prepare := @PrepareI801;
  Smbus^.Bus.Transfer := nil;
  Smbus^.Bus.Smbus := @SmbusOnI801;
  Smbus^.Bus.Functionality := I801Functionality(Smbus^.Host);
  Smbus^.Bus.Context := Smbus;
  Smbus^.Bus.PowerNode := Node;
  Node^.DriverContext := Smbus;
  WatchAcpiPorts(Smbus^.Ports, Smbus^.Ports + Smbus^.BarLength - 1, @NoteAcpiAccess, Smbus);
  RegisterI2cBus(@Smbus^.Bus);
  AddTco(Node, Pci);
  SetDevicePowerDelay(Node, AutosuspendMilliseconds);
  AllowDevicePowerDown(Node);
  DeviceSupportsRuntimePower(Node);
  Result := DeviceStartOk;
end;

function StopI801Device(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Smbus: PI801Smbus;
begin
  Smbus := PI801Smbus(Node^.DriverContext);
  if Smbus = nil then
    Exit(True);
  Result := UnregisterI2cBus(@Smbus^.Bus);
  if not Result then
    Exit;
  StopWatchingAcpiPorts(Smbus);
  { The registers given back with the function up (the stop's hold:
    i801_remove's get_noresume); ACPI's claim lets go of its own. }
  RestoreI801Host(Smbus^.Host);
  if Smbus^.AcpiReserved then
    ReleaseDevicePowerNoIdle(Node);
  Smbus^.AcpiReserved := False;
end;

procedure RemoveI801Device(Node: PDeviceNode);
var
  Smbus: PI801Smbus;
begin
  Smbus := PI801Smbus(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Smbus <> nil then
    FreeKernelMemory(Smbus);
end;

var
  I801Matches: array[0..Length(I801Ids)] of TDeviceMatch;
  I801Description: TDriverDescription;

procedure RegisterI801SmbusDriver;
var
  Index: Integer;
  Count: Integer;
begin
  Count := 0;
  for Index := Low(I801Ids) to High(I801Ids) do
  begin
    I801Matches[Count] := PciDeviceMatch(IntelVendorId, I801Ids[Index].DeviceId, nil);
    Inc(Count);
  end;
  I801Matches[Count] := EndOfMatches;
  RegisterPciDriver(I801Description, 'i801-smbus', @I801Matches[0], DeviceServiceIoSystem, @StartI801Device);
  I801Description.StopDevice := @StopI801Device;
  I801Description.RemoveDevice := @RemoveI801Device;
  { i801_probe's DPM_FLAG_NO_DIRECT_COMPLETE. }
  I801Description.Flags := I801Description.Flags or DriverFlagNoDirectComplete;
end;

end.
