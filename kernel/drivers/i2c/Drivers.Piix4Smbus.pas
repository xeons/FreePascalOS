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
  The PIIX4-compatible SMBus hosts, as Linux 7.3.7's i2c-piix4.c and
  i2c-piix4.h drive them: Intel's 82371AB (PIIX4, 8086:7113, QEMU's pc
  machine) and 82443MX, EFAR's SLC90E66, ATI's IXP200/300/400 and SBx00,
  AMD's Hudson-2 and Kern and later FCHs (every Zen machine's), Hygon's,
  and ServerWorks' OSB4, CSB5, CSB6, HT1000 and HT1100 south bridges;
  each an I2C bus doing SMBus only (quick, byte, byte data, word data,
  block data), polled.

  PIIX4 (piix4_setup): SMBBA (90h) & FFF0h, SMBHSTCFG (D2h) bit 0 must
  be on (force is not taken), the interrupt routing said, SMBREV (D6h);
  ServerWorks' CSB5 waits 2 ms after the start instead of 250 us; the
  DMI quirks (the Sapphire AM2RD790 and DFI LP UT 790FX boards, Intel
  hosts on IBM machines) refuse it.

  SB800 and later (piix4_setup_sb800): the base from the FCH's PM
  registers (index CD6h/CD7h, or the MMIO at FED80300h on Kern with
  revision 51h and later; Drivers.AmdFchPm, shared with the SP5100
  watchdog), at SMB_EN 2Ch (28h for the auxiliary) or, on Hudson-2
  revision 41h+, Kern 49h+ and Hygon, at DECODEEN's bytes 0 and 1 (bit 4
  enabled, the high byte the base, 20h for the auxiliary); four main
  ports (two on Kern and Hudson-2 revision 1Fh+), selected around each
  transaction by the port selection register (DECODEEN + 2's bits 4:3 on
  Kern, else 2Eh or, on ATI, 2Ch/2Eh by 2Fh's bit 0) and put back after,
  under the host semaphore in SMBSLVCNT (bit 4 taken, bit 5 given back,
  500 tries a millisecond apart); with the IMC active (00:14.3's 40h
  bit 7 on Kern), block transactions tell it through its mailbox (3Eh,
  3Fh: 82h cleared, 83h B4h or B5h, 80h 96h, until 82h reads FAh) and
  stop telling it when it does not answer. The auxiliary host: ATI's
  SBx00 before revision 40h at 58h, the SB800-style one on the others,
  none on AMD with \_SB.ASFC (ASF uses it). Every range is checked
  against the namespace's operation regions first (acpi_check_region).

  The transaction (piix4_transaction): a busy status cleared (-EBUSY if
  it stays), the start bit (40h), 250 us, then status polled every 250
  us up to 500 times: 10h failed (-EIO), 08h collision (-EIO), 04h no
  answer (-ENXIO), the status cleared after.

  The buses' ACPI companions: the function's node's child whose _ADR is
  the hardware port (0 for the main or PIIX4 host, 1 for the auxiliary,
  2 to 4 for the SB800's other ports), as acpi_preset_companion.

  The SP5100 TCO watchdog of the FCHs sp5100_tco knows (1002:4385,
  1022:780B, 1022:790B, 1D94:790B) is the function's sub-function
  "i2c-piix4.sp5100-tco" (Drivers.Sp5100Tco), made whether the SMBus
  host could be driven or not, as sp5100_tco does not need i2c-piix4.

  The transactions and the SB800's choices are Drivers.Piix4SmbusHost's
  (pure, run on a model by make i2c-driver-replay-test).

  Not done: force and force_addr (dangerous by Linux's own word), the
  SPD EEPROMs' instantiation from DMI (i2c_register_spd_write_enable).
}
unit Drivers.Piix4Smbus;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterPiix4SmbusDriver;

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
  Firmware.ReportTables,
  Firmware.SmbiosStrings,
  Io.AcpiNamespace,
  Io.AcpiPciDevices,
  Io.Pci,
  Io.PciBus,
  Io.PlatformDevices,
  Io.I2cBuses,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Drivers.AmdFchPm,
  Drivers.Piix4SmbusHost,
  Debug.Output;

const
  ImcIndexPort = $3E;
  ImcDataPort = $3F;
  NanosecondsPerMillisecond = 1000 * 1000;
  SpinNanoseconds = 2 * NanosecondsPerMillisecond;

  MainPortNames: array[0..Piix4MaximumAdapters - 1] of PChar = (' port 0', ' port 2', ' port 3', ' port 4');
  AuxiliaryPortName = ' port 1';

type
  PPiix4 = ^TPiix4;

  PPiix4Adapter = ^TPiix4Adapter;
  TPiix4Adapter = record
    Bus: TI2cBus;
    Controller: PPiix4;
    Host: TPiix4Host;
    Ports: Word;
    Sb800Main: Boolean;
    UseMmio: Boolean;
    Registered: Boolean;
    Name: array[0..47] of Char;
    WaitStarted: QWord;
  end;

  TPiix4 = record
    Pci: PPciDevice;
    Node: PDeviceNode;
    Csb5Delay: Boolean;
    PortSelect: Byte;
    PortMask: Byte;
    PortShift: Byte;
    MainCount: Integer;
    Main: array[0..Piix4MaximumAdapters - 1] of TPiix4Adapter;
    Auxiliary: TPiix4Adapter;
  end;

{ --- Small helpers ------------------------------------------------------------------- }

function Contains(Text, Part: PChar): Boolean;
var
  Start, Index: PtrUInt;
  TextBytes, PartBytes: PtrUInt;
  Matched: Boolean;
begin
  TextBytes := TextLength(Text);
  PartBytes := TextLength(Part);
  if PartBytes > TextBytes then
    Exit(False);
  for Start := 0 to TextBytes - PartBytes do { unsigned-loop: PartBytes <= TextBytes (checked above) }
  begin
    Matched := True;
    Index := 0;
    while Matched and (Index < PartBytes) do
    begin
      if Text[Start + Index] <> Part[Index] then
        Matched := False;
      Inc(Index);
    end;
    if Matched then
      Exit(True);
  end;
  Result := False;
end;

{ DMI_MATCH: the field holds the text. }
function DmiMatches(StructureType: Byte; Field: Integer; Part: PChar): Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Text: array[0..63] of Char;
begin
  Result := False;
  Table := ReportedSmbiosTable(Header);
  if Table = nil then
    Exit;
  if FindSmbiosString(Table, Header.TableLength, StructureType, Field, @Text[0], SizeOf(Text)) then
    Result := Contains(@Text[0], Part);
end;

procedure Report(Text: PChar; Number: LongWord; Digits: Integer; Tail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('piix4_smbus');
  DebugWrite(Text);
  if Digits > 0 then
    DebugWriteHex(Number, Digits);
  DebugWriteLine(Tail);
  DebugEndMessage;
end;

procedure ReportHost(Base: Word; Revision: Byte);
begin
  DebugBeginMessage;
  DebugWriteTag('piix4_smbus');
  DebugWrite('SMBus Host Controller at 0x');
  DebugWriteHex(Base, 1);
  DebugWrite(', revision ');
  DebugWriteDecimal(Revision);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Register access for Drivers.Piix4SmbusHost ------------------------------------------ }

function ReadHost(Context: Pointer; Offset: Word): Byte;
begin
  Result := ReadPortByte(PPiix4Adapter(Context)^.Ports + Offset);
end;

procedure WriteHost(Context: Pointer; Offset: Word; Value: Byte);
begin
  WritePortByte(PPiix4Adapter(Context)^.Ports + Offset, Value);
end;

function ReadPm(Context: Pointer; Index: Byte): Byte;
var
  Window: PByte;
begin
  if PPiix4Adapter(Context)^.UseMmio then
  begin
    Window := FchPmWindow;
    if Window = nil then
      Exit(0);
    Result := Window[Index];
  end
  else
    Result := ReadFchPmIndexed(Index);
end;

procedure WritePm(Context: Pointer; Index, Value: Byte);
var
  Window: PByte;
begin
  if PPiix4Adapter(Context)^.UseMmio then
  begin
    Window := FchPmWindow;
    if Window <> nil then
      Window[Index] := Value;
  end
  else
    WriteFchPmIndexed(Index, Value);
end;

function ReadImc(Context: Pointer; Index: Byte): Byte;
begin
  WritePortByte(ImcIndexPort, Index);
  Result := ReadPortByte(ImcDataPort);
end;

procedure WriteImc(Context: Pointer; Index, Value: Byte);
begin
  WritePortByte(ImcIndexPort, Index);
  WritePortByte(ImcDataPort, Value);
end;

{ usleep_range: spun for the first two milliseconds of a transaction,
  slept after. }
procedure Pause(Context: Pointer; Microseconds: LongWord);
var
  Adapter: PPiix4Adapter;
  Until_: QWord;
begin
  Adapter := PPiix4Adapter(Context);
  if ClockNanoseconds - Adapter^.WaitStarted > SpinNanoseconds then
  begin
    SleepMilliseconds((Microseconds + 999) div 1000);
    Exit;
  end;
  Until_ := ClockNanoseconds + QWord(Microseconds) * 1000;
  while ClockNanoseconds < Until_ do
    CpuRelax;
end;

procedure Say(Context: Pointer; Text: PChar; Value: LongWord; HasValue: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite(@PPiix4Adapter(Context)^.Name[0]);
  DebugWrite(': ');
  DebugWrite(Text);
  if HasValue then
  begin
    DebugWrite(' (');
    DebugWriteHex(Value, 2);
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- The buses ------------------------------------------------------------------- }

function PreparePiix4(Bus: PI2cBus; Speed: LongWord): Boolean;
begin
  Result := True;
end;

function SmbusOnPiix4(Bus: PI2cBus; Address: Word; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): TI2cResult;
var
  Adapter: PPiix4Adapter;
  Status: LongInt;
begin
  Adapter := PPiix4Adapter(Bus^.Context);
  if Address > $7F then
    Exit(I2cBadRequest);
  Adapter^.WaitStarted := ClockNanoseconds;
  if Adapter^.Sb800Main then
  begin
    { piix4_sb800_region_request around the transaction. }
    AcquireFchPm;
    Status := Piix4AccessSb800(Adapter^.Host, Byte(Address), Protocol, IsRead, Command, Data, DataLength);
    ReleaseFchPm;
  end
  else
    Status := Piix4Access(Adapter^.Host, Byte(Address), Protocol, IsRead, Command, Data, DataLength);
  case -Status of
    ErrorNone: Result := I2cDone;
    ErrorNoSuchAddress: Result := I2cNoAnswer;
    ErrorTimedOut: Result := I2cTimedOut;
    ErrorUnsupported: Result := I2cUnsupported;
    ErrorProtocol: Result := I2cProtocolError;
    ErrorInvalidArgument: Result := I2cBadRequest;
  else
    Result := I2cFailed;
  end;
end;

{ acpi_preset_companion: the function's node's child with _ADR Port. }
function PortCompanion(Controller: PPiix4; HardwarePort: Byte): PPlatformDevice;
var
  FunctionNode, Child: PAmlNode;
  Found: PAmlNode;
  Device: TPlatformDevice;
  Index: Integer;
begin
  Result := nil;
  Found := nil;
  LockAmlInterpreter;
  FunctionNode := FindPciDeviceNode(Controller^.Pci^.Segment, Controller^.Pci^.Bus, Controller^.Pci^.Device,
    Controller^.Pci^.FunctionNumber);
  if FunctionNode <> nil then
  begin
    Child := FunctionNode^.FirstChild;
    while (Child <> nil) and (Found = nil) do
    begin
      if (Child^.Kind = NodeDevice) and (ChildInteger(Child, '_ADR', $FFFFFFFF) = HardwarePort) then
        Found := Child;
      Child := Child^.NextSibling;
    end;
  end;
  UnlockAmlInterpreter;
  if Found = nil then
    Exit;
  for Index := 0 to PlatformDeviceCount - 1 do
    if PlatformDeviceAt(Index)^.Node = Pointer(Found) then
      Exit(PlatformDeviceAt(Index));
  ZeroMemory(@Device, SizeOf(Device));
  Device.Node := Found;
  Device.DeviceTreeNode := NoDeviceTreeNode;
  LockAmlInterpreter;
  BuildPath(Found, Device.Path);
  Device.Status := LongWord(ChildInteger(Found, '_STA', $F));
  UnlockAmlInterpreter;
  CopyText(@Device.HardwareId[0], 'PIIX4-SMBUS-PORT', PlatformIdLength);
  Device.Segment := Controller^.Pci^.Segment;
  Device.DriverName := 'i2c-piix4';
  if not AddPlatformDevice(Device) then
    Exit(nil);
  Result := PlatformDeviceAt(PlatformDeviceCount - 1);
end;

{ %04x's lower case. }
function LowerHex(Text: PChar): PChar;
var
  Index: PtrUInt;
begin
  Index := 0;
  while Text[Index] <> #0 do
  begin
    if (Text[Index] >= 'A') and (Text[Index] <= 'F') then
      Text[Index] := Char(Byte(Text[Index]) + 32);
    Inc(Index);
  end;
  Result := Text;
end;

procedure AppendText(var Name: array of Char; Text: PChar);
var
  Used: PtrUInt;
begin
  Used := TextLength(@Name[0]);
  CopyText(@Name[Used], Text, PtrUInt(Length(Name)) - Used);
end;

{ piix4_add_adapter. }
procedure AddAdapter(Controller: PPiix4; Adapter: PPiix4Adapter; Ports: Word; Sb800Main: Boolean; Port: Byte;
  NotifyImc: Boolean; HardwarePort: Byte; Name: PChar);
var
  Number: TNumberText;
  Companion: PPlatformDevice;
  Pci: PPciDevice;
begin
  Pci := Controller^.Pci;
  Adapter^.Controller := Controller;
  Adapter^.Ports := Ports;
  Adapter^.Sb800Main := Sb800Main;
  Adapter^.UseMmio := Piix4UsesMmio(Pci^.VendorId, Pci^.DeviceId, Pci^.Revision);
  Adapter^.Host.Access.Context := Adapter;
  Adapter^.Host.Access.ReadHost := @ReadHost;
  Adapter^.Host.Access.WriteHost := @WriteHost;
  Adapter^.Host.Access.ReadPm := @ReadPm;
  Adapter^.Host.Access.WritePm := @WritePm;
  Adapter^.Host.Access.ReadImc := @ReadImc;
  Adapter^.Host.Access.WriteImc := @WriteImc;
  Adapter^.Host.Access.Pause := @Pause;
  Adapter^.Host.Access.Say := @Say;
  Adapter^.Host.Csb5Delay := Controller^.Csb5Delay;
  Adapter^.Host.NotifyImc := NotifyImc;
  Adapter^.Host.Port := Byte(Port shl Controller^.PortShift);
  Adapter^.Host.PortSelect := Controller^.PortSelect;
  Adapter^.Host.PortMask := Controller^.PortMask;
  Adapter^.Name[0] := #0;
  AppendText(Adapter^.Name, 'SMBus PIIX4 adapter');
  AppendText(Adapter^.Name, Name);
  AppendText(Adapter^.Name, ' at ');
  AppendText(Adapter^.Name, LowerHex(FormatHexadecimal(Ports, 4, Number)));
  Companion := PortCompanion(Controller, HardwarePort);
  Adapter^.Bus.Name := @Adapter^.Name[0];
  Adapter^.Bus.Kind := 'piix4';
  Adapter^.Bus.Device := Companion;
  if Companion <> nil then
    Adapter^.Bus.Node := Controller^.Node;
  Adapter^.Bus.Prepare := @PreparePiix4;
  Adapter^.Bus.Transfer := nil;
  Adapter^.Bus.Smbus := @SmbusOnPiix4;
  Adapter^.Bus.Functionality := DriverI2cFunctionSmbusQuick or DriverI2cFunctionSmbusByte or
    DriverI2cFunctionSmbusByteData or DriverI2cFunctionSmbusWordData or DriverI2cFunctionSmbusBlockData;
  Adapter^.Bus.Context := Adapter;
  Adapter^.Bus.PowerNode := nil;
  RegisterI2cBus(@Adapter^.Bus);
  Adapter^.Registered := True;
  DebugBeginMessage;
  DebugWriteTag('i2c');
  DebugWrite(@Adapter^.Name[0]);
  if Companion <> nil then
  begin
    DebugWrite(', ACPI companion ');
    DebugWrite(@Companion^.Path[0]);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Finding the hosts ---------------------------------------------------------------- }

{ piix4_setup: the base, 0 if none. }
function SetUpPiix4(Controller: PPiix4): Word;
var
  Pci: PPciDevice;
  Base: Word;
  Configuration: Byte;
begin
  Result := 0;
  Pci := Controller^.Pci;
  if (Pci^.VendorId = Piix4VendorServerWorks) and (Pci^.DeviceId = Piix4DeviceServerWorksCsb5) then
    Controller^.Csb5Delay := True;
  if (DmiMatches(SmbiosTypeBoard, SmbiosManufacturerField, 'SAPPHIRE Inc.') and
      DmiMatches(SmbiosTypeBoard, SmbiosProductNameField, 'PC-AM2RD790')) or
     (DmiMatches(SmbiosTypeBoard, SmbiosManufacturerField, 'DFI Inc.') and
      DmiMatches(SmbiosTypeBoard, SmbiosProductNameField, 'LP UT 790FX')) then
  begin
    Report('Accessing the SMBus on this system is unsafe!', 0, 0, '');
    Exit;
  end;
  if DmiMatches(SmbiosTypeSystem, SmbiosManufacturerField, 'IBM') and (Pci^.VendorId = Piix4VendorIntel) then
  begin
    Report('IBM system detected; this module may corrupt your serial eeprom! Refusing to load module!', 0, 0, '');
    Exit;
  end;
  Base := PciRead16(Pci, Piix4SmbusBase) and $FFF0;
  if Base = 0 then
  begin
    Report('SMBus base address uninitialized - upgrade BIOS or use force_addr=0xaddr', 0, 0, '');
    Exit;
  end;
  if AcpiRegionConflicts(AcpiSpaceSystemIo, Base, Piix4SmbusIoSize) then
    Exit;
  Configuration := PciRead8(Pci, Piix4HostConfiguration);
  if (Configuration and 1) = 0 then
  begin
    Report('SMBus Host Controller not enabled!', 0, 0, '');
    Exit;
  end;
  if ((Configuration and $0E) <> 8) and ((Configuration and $0E) <> 2) and ((Configuration and $0E) <> 0) then
    Report('Illegal Interrupt configuration (or code out of date)!', 0, 0, '');
  ReportHost(Base, PciRead8(Pci, Piix4SmbusRevision));
  Result := Base;
end;

{ piix4_setup_sb800 (Auxiliary: its second host): the base, 0 if none. }
function SetUpSb800(Controller: PPiix4; Auxiliary: Boolean): Word;
var
  Pci: PPciDevice;
  Enable, Low, High, Selection: Byte;
  Base: Word;
  Window: PByte;
begin
  Result := 0;
  Pci := Controller^.Pci;
  Enable := Piix4Sb800EnableRegister(Pci^.VendorId, Pci^.DeviceId, Pci^.Revision, Auxiliary);
  { piix4_setup_sb800_smba. }
  AcquireFchPm;
  if Piix4UsesMmio(Pci^.VendorId, Pci^.DeviceId, Pci^.Revision) then
  begin
    Window := FchPmWindow;
    if Window = nil then
    begin
      ReleaseFchPm;
      Report('SMBus base address mapping failed.', 0, 0, '');
      Exit;
    end;
    Low := Window[0];
    High := Window[1];
  end
  else
  begin
    Low := ReadFchPmIndexed(Enable);
    High := ReadFchPmIndexed(Enable + 1);
  end;
  ReleaseFchPm;
  if not Piix4DecodeSb800Base(Enable, Low, High, Auxiliary, Base) then
  begin
    Report('SMBus Host Controller not enabled!', 0, 0, '');
    Exit;
  end;
  if AcpiRegionConflicts(AcpiSpaceSystemIo, Base, Piix4SmbusIoSize) then
    Exit;
  if Auxiliary then
  begin
    Report('Auxiliary SMBus Host Controller at 0x', Base, 1, '');
    Exit(Base);
  end;
  ReportHost(Base, ReadPortByte(Base + Piix4I2cConfiguration) shr 4);
  Selection := 0;
  if (Pci^.VendorId <> Piix4VendorAmd) and (Pci^.VendorId <> Piix4VendorHygon) then
  begin
    AcquireFchPm;
    Selection := ReadFchPmIndexed(Piix4PortIndexSelect);
    ReleaseFchPm;
  end;
  Piix4ChoosePortSelection(Pci^.VendorId, Pci^.DeviceId, Pci^.Revision, Selection, Controller^.PortSelect,
    Controller^.PortMask, Controller^.PortShift);
  Report('Using register 0x', Controller^.PortSelect, 2, ' for SMBus port selection');
  Result := Base;
end;

{ piix4_setup_aux. }
function SetUpAuxiliary(Controller: PPiix4; BaseRegister: Word): Word;
var
  Base: Word;
begin
  Result := 0;
  Base := PciRead16(Controller^.Pci, BaseRegister);
  if (Base and 1) = 0 then
    Exit;
  Base := Base and $FFF0;
  if Base = 0 then
    Exit;
  if AcpiRegionConflicts(AcpiSpaceSystemIo, Base, Piix4SmbusIoSize) then
    Exit;
  Report('Auxiliary SMBus Host Controller at 0x', Base, 1, '');
  Result := Base;
end;

procedure AddWatchdog(Node: PDeviceNode);
var
  Identity: TSubFunctionIdentity;
begin
  ZeroMemory(@Identity, SizeOf(Identity));
  CopyText(@Identity.Name[0], 'i2c-piix4.sp5100-tco', SizeOf(Identity.Name));
  CreateSubFunctionNode(Node, 'watchdog', Identity, 'SP5100/SB800 TCO watchdog', nil);
end;

{ piix4_probe. }
function StartPiix4(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci, Bridge: PPciDevice;
  Controller: PPiix4;
  Base, AuxiliaryBase: Word;
  IsSb800, NotifyImc, IsAsf: Boolean;
  Port: Integer;
begin
  Pci := PciOfNode(Node);
  if Pci = nil then
    Exit(DeviceStartDeclined);
  Controller := AllocateZeroedKernelMemory(SizeOf(TPiix4));
  if Controller = nil then
    Exit(DeviceStartFailed);
  Controller^.Pci := Pci;
  Controller^.Node := Node;
  Node^.DriverContext := Controller;
  PciEnableDevice(Pci, False);
  IsSb800 := Piix4IsSb800(Pci^.VendorId, Pci^.DeviceId, Pci^.Revision);
  if IsSb800 then
  begin
    NotifyImc := False;
    if ((Pci^.VendorId = Piix4VendorAmd) or (Pci^.VendorId = Piix4VendorHygon)) and
      (Pci^.DeviceId = Piix4DeviceAmdKernCz) then
    begin
      { coreboot's AMD IMC notes: 00:14.3's 40h bit 7. }
      Bridge := FindPciFunction(Pci^.Segment, Pci^.Bus, $14, 3);
      if (Bridge <> nil) and ((PciRead8(Bridge, $40) and $80) <> 0) then
        NotifyImc := True;
    end;
    Base := SetUpSb800(Controller, False);
    if Base <> 0 then
    begin
      Controller^.MainCount := Piix4MainPortCount(Pci^.DeviceId, Pci^.Revision);
      for Port := 0 to Controller^.MainCount - 1 do
        AddAdapter(Controller, @Controller^.Main[Port], Base, True, Byte(Port), NotifyImc, Piix4HardwarePort(Port),
          MainPortNames[Port]);
    end;
  end
  else
  begin
    Base := SetUpPiix4(Controller);
    if Base <> 0 then
    begin
      AddAdapter(Controller, @Controller^.Main[0], Base, False, 0, False, 0, '');
      Controller^.MainCount := 1;
    end;
  end;
  { The auxiliary host, if there is one. }
  AuxiliaryBase := 0;
  if (Base <> 0) and (Pci^.VendorId = Piix4VendorAti) and (Pci^.DeviceId = Piix4DeviceAtiSbx00) then
  begin
    if Pci^.Revision < $40 then
      AuxiliaryBase := SetUpAuxiliary(Controller, Piix4AuxiliaryBaseSp5100)
    else
      AuxiliaryBase := SetUpSb800(Controller, True);
  end;
  LockAmlInterpreter;
  IsAsf := LookupText(nil, '\_SB.ASFC') <> nil;
  UnlockAmlInterpreter;
  { No auxiliary port where ASF has it. }
  if (Base <> 0) and (Pci^.VendorId = Piix4VendorAmd) and
    ((Pci^.DeviceId = Piix4DeviceAmdHudson2) or (Pci^.DeviceId = Piix4DeviceAmdKernCz)) and not IsAsf then
    AuxiliaryBase := SetUpSb800(Controller, True);
  if AuxiliaryBase <> 0 then
  begin
    if IsSb800 then
      AddAdapter(Controller, @Controller^.Auxiliary, AuxiliaryBase, False, 0, False, 1, AuxiliaryPortName)
    else
      AddAdapter(Controller, @Controller^.Auxiliary, AuxiliaryBase, False, 0, False, 1, '');
  end;
  if Piix4HasSp5100Tco(Pci^.VendorId, Pci^.DeviceId) then
    AddWatchdog(Node);
  if Base = 0 then
    SetNodeReason(Node, 'no SMBus host (its watchdog only)');
  Result := DeviceStartOk;
end;

{ piix4_remove. }
function StopPiix4(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Controller: PPiix4;
  Port: Integer;
begin
  Result := True;
  Controller := PPiix4(Node^.DriverContext);
  if Controller = nil then
    Exit;
  for Port := Controller^.MainCount - 1 downto 0 do
    if Controller^.Main[Port].Registered then
    begin
      if not UnregisterI2cBus(@Controller^.Main[Port].Bus) then
        Exit(False);
      Controller^.Main[Port].Registered := False;
    end;
  if Controller^.Auxiliary.Registered then
  begin
    if not UnregisterI2cBus(@Controller^.Auxiliary.Bus) then
      Exit(False);
    Controller^.Auxiliary.Registered := False;
  end;
end;

procedure RemovePiix4(Node: PDeviceNode);
var
  Controller: PPiix4;
begin
  Controller := PPiix4(Node^.DriverContext);
  Node^.DriverContext := nil;
  if Controller <> nil then
    FreeKernelMemory(Controller);
end;

var
  Matches: array[0..15] of TDeviceMatch;
  Description: TDriverDescription;

procedure RegisterPiix4SmbusDriver;
begin
  PrepareFchPm;
  { piix4_ids. }
  Matches[0] := PciDeviceMatch(Piix4VendorIntel, $7113, nil);
  Matches[1] := PciDeviceMatch(Piix4VendorIntel, $719B, nil);
  Matches[2] := PciDeviceMatch(Piix4VendorEfar, $9463, nil);
  Matches[3] := PciDeviceMatch(Piix4VendorAti, $4353, nil);
  Matches[4] := PciDeviceMatch(Piix4VendorAti, $4363, nil);
  Matches[5] := PciDeviceMatch(Piix4VendorAti, $4372, nil);
  Matches[6] := PciDeviceMatch(Piix4VendorAti, Piix4DeviceAtiSbx00, nil);
  Matches[7] := PciDeviceMatch(Piix4VendorAmd, Piix4DeviceAmdHudson2, nil);
  Matches[8] := PciDeviceMatch(Piix4VendorAmd, Piix4DeviceAmdKernCz, nil);
  Matches[9] := PciDeviceMatch(Piix4VendorHygon, Piix4DeviceAmdKernCz, nil);
  Matches[10] := PciDeviceMatch(Piix4VendorServerWorks, $0200, nil);
  Matches[11] := PciDeviceMatch(Piix4VendorServerWorks, Piix4DeviceServerWorksCsb5, nil);
  Matches[12] := PciDeviceMatch(Piix4VendorServerWorks, $0203, nil);
  Matches[13] := PciDeviceMatch(Piix4VendorServerWorks, $0205, nil);
  Matches[14] := PciDeviceMatch(Piix4VendorServerWorks, $0408, nil);
  Matches[15] := EndOfMatches;
  RegisterPciDriver(Description, 'i2c-piix4', @Matches[0], DeviceServiceIoSystem, @StartPiix4);
  Description.StopDevice := @StopPiix4;
  Description.RemoveDevice := @RemovePiix4;
end;

end.
