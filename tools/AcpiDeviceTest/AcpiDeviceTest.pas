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
  Host test of the ACPI platform device discovery (make acpi-device-test):

    - the kernel's AML interpreter loads a DSDT that make-table.py
      assembles, laid out like the Raspberry Pi 4 firmware's, and
      Firmware.AcpiDeviceWalk walks it: which devices are found (not the
      absent one, nor its child), their ids (strings and EISA ids, _CID
      as a package), _UID, _CRS (fixed and quad word memory, interrupts,
      I/O ports, a _CRS that is a method), _CCA and _DMA inherited from
      the container, _SEG;
    - Firmware.AcpiProperties reads the Ethernet controller's _DSD;
    - an AMD laptop's GPIO controller, I2C controller and HID over I2C
      touchpad: the touchpad's I2C place and GPIO interrupt
      (Firmware.AcpiConnections) and its HID descriptor register from
      _DSM (Firmware.AcpiDeviceFunctions);
    - AMD reference firmware's forms: a legacy IRQ controller interrupt and
      a serialized _CRS method concatenating templates under an If;
      GpioInt and GpioIo descriptors as iasl writes them;
    - Firmware.AcpiResourceList decodes descriptors the table does not
      have (IRQ, fixed I/O, 24-bit memory, word and extended address
      space) and stops at a damaged template.

  Prints every failed check and exits with 1 if there was one. With
  "--list" after the table it also lists the devices it found.
}
program AcpiDeviceTest;

{$mode objfpc}
{$pointermath on}

uses
  Firmware.AmlHost,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiResourceList,
  Firmware.AcpiProperties,
  Firmware.AcpiConnections,
  Firmware.AcpiDeviceFunctions,
  Firmware.AcpiDeviceWalk;

const
  MaximumDevices = 32;

var
  Devices: array[0..MaximumDevices - 1] of TAcpiDeviceDescription;
  DeviceCount: Integer;
  Failures: Integer;

{ --- The host ------------------------------------------------------------------ }

function HostAllocate(ByteCount: PtrUInt): Pointer;
begin
  Result := AllocMem(ByteCount);
end;

procedure HostFree(Block: Pointer);
begin
  FreeMem(Block);
end;

function HostRead(Space: Byte; Address: QWord; Width: Byte; out Value: QWord): Boolean;
begin
  Value := 0;
  Result := False;
end;

function HostWrite(Space: Byte; Address: QWord; Width: Byte; Value: QWord): Boolean;
begin
  Result := False;
end;

procedure HostSleep(Milliseconds: QWord);
begin
end;

procedure HostStall(Microseconds: QWord);
begin
end;

function HostTimer: QWord;
begin
  Result := 0;
end;

procedure HostLog(Text: PChar);
begin
  WriteLn('log: ', Text);
end;

procedure SetUpHost;
begin
  AmlHost.Allocate := @HostAllocate;
  AmlHost.Free := @HostFree;
  AmlHost.ReadSpace := @HostRead;
  AmlHost.WriteSpace := @HostWrite;
  AmlHost.Sleep := @HostSleep;
  AmlHost.Stall := @HostStall;
  AmlHost.Timer := @HostTimer;
  AmlHost.Log := @HostLog;
end;

function ReadTable(FileName: string): PByte;
var
  TableFile: File;
  Size: Int64;
begin
  Assign(TableFile, FileName);
  Reset(TableFile, 1);
  Size := FileSize(TableFile);
  Result := GetMem(Size);
  BlockRead(TableFile, Result^, Size);
  Close(TableFile);
end;

{ --- Checking ---------------------------------------------------------------- }

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('FAILED: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: QWord; const What: string);
begin
  if Actual <> Expected then
  begin
    WriteLn('FAILED: ', What, ': $', HexStr(Actual, 16), ' instead of $', HexStr(Expected, 16));
    Inc(Failures);
  end;
end;

procedure RememberDevice(var Description: TAcpiDeviceDescription; Context: Pointer);
begin
  if DeviceCount < MaximumDevices then
  begin
    Devices[DeviceCount] := Description;
    Inc(DeviceCount);
  end;
end;

function DeviceAt(Path: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to DeviceCount - 1 do
    if string(PChar(@Devices[Index].Path[0])) = Path then
      Exit(Index);
  WriteLn('FAILED: no device ', Path);
  Inc(Failures);
  Result := -1;
end;

procedure CheckMailbox;
var
  Index: Integer;
begin
  Index := DeviceAt('\_SB_.GDV0.RPIQ');
  if Index < 0 then
    Exit;
  with Devices[Index] do
  begin
    Check(string(PChar(@HardwareId[0])) = 'BCM2849', 'mailbox hardware id');
    CheckNumber(Resources.MemoryCount, 1, 'mailbox memory ranges');
    CheckNumber(Resources.Memory[0].Start, $FE00B880, 'mailbox registers');
    CheckNumber(Resources.Memory[0].Length, $24, 'mailbox register length');
    Check(HasCoherency and not Coherent, 'mailbox inherits _CCA 0');
    Check(HasDma, 'mailbox inherits _DMA');
    CheckNumber(DmaRanges.MemoryCount, 1, 'DMA windows');
    CheckNumber(DmaRanges.Memory[0].Start, 0, 'DMA window processor address');
    CheckNumber(DmaRanges.Memory[0].BusStart, $C0000000, 'DMA window bus address');
    CheckNumber(DmaRanges.Memory[0].Length, $40000000, 'DMA window length');
  end;
end;

procedure CheckSdController;
var
  Index: Integer;
begin
  Index := DeviceAt('\_SB_.GDV0.SDC3');
  if Index < 0 then
    Exit;
  with Devices[Index] do
  begin
    Check(string(PChar(@HardwareId[0])) = 'BRCME88C', 'EMMC2 hardware id');
    CheckNumber(UniqueId, 1, 'EMMC2 _UID');
    CheckNumber(Resources.MemoryCount, 1, 'EMMC2 memory ranges (from a _CRS method)');
    CheckNumber(Resources.Memory[0].Start, $FE340000, 'EMMC2 registers');
    CheckNumber(Resources.InterruptCount, 1, 'EMMC2 interrupts');
    CheckNumber(Resources.Interrupts[0].Number, $9E, 'EMMC2 interrupt');
    Check(Resources.Interrupts[0].LevelTriggered and not Resources.Interrupts[0].ActiveLow and
      not Resources.Interrupts[0].IsIsaIrq, 'EMMC2 interrupt: level, active high, a GSI');
  end;
end;

procedure CheckEthernet;
var
  Index: Integer;
  MacBytes: array[0..7] of Byte;
  ByteCount: LongWord;
  Text: array[0..31] of Char;
  Number: QWord;
begin
  Index := DeviceAt('\_SB_.GDV0.ETH0');
  if Index < 0 then
    Exit;
  with Devices[Index] do
  begin
    CheckNumber(CompatibleIdCount, 1, 'GENET compatible ids (a single string)');
    Check(string(PChar(@CompatibleIds[0][0])) = 'BCM6E4E', 'GENET compatible id');
    CheckNumber(Resources.InterruptCount, 2, 'GENET interrupts');
    CheckNumber(Resources.Interrupts[1].Number, $BE, 'GENET second interrupt');
    Check(Properties.Kind = AmlPackage, 'GENET _DSD kept');
    Check(DevicePropertyBytes(Properties, 'local-mac-address', @MacBytes[0], SizeOf(MacBytes), ByteCount),
      'local-mac-address found');
    CheckNumber(ByteCount, 6, 'local-mac-address length');
    CheckNumber(MacBytes[0], $DC, 'local-mac-address first byte');
    CheckNumber(MacBytes[5], $03, 'local-mac-address last byte');
    Check(DevicePropertyText(Properties, 'phy-mode', @Text[0], SizeOf(Text)) and
      (string(PChar(@Text[0])) = 'rgmii-rxid'), 'phy-mode text');
    Check(DevicePropertyInteger(Properties, 'phy-address', Number) and (Number = 1), 'phy-address integer');
    Check(DevicePropertyBytes(Properties, 'byte-list', @MacBytes[0], SizeOf(MacBytes), ByteCount) and
      (ByteCount = 3) and (MacBytes[2] = 3), 'a package of integers as bytes');
    Check(not DevicePropertyInteger(Properties, 'missing', Number), 'a missing property');
    Check(not DevicePropertyInteger(Properties, 'phy-mode', Number), 'a text property is no integer');
  end;
end;

procedure CheckXhci;
var
  Index: Integer;
begin
  Index := DeviceAt('\_SB_.XHC0');
  if Index < 0 then
    Exit;
  with Devices[Index] do
  begin
    Check(string(PChar(@HardwareId[0])) = 'PNP0D10', 'xHCI EISA hardware id');
    CheckNumber(CompatibleIdCount, 2, 'xHCI compatible ids (a package)');
    Check(string(PChar(@CompatibleIds[1][0])) = 'XHCI0001', 'xHCI second compatible id');
    CheckNumber(UniqueId, 12, 'xHCI _UID "12": a string of digits is its number');
    Check(HasCoherency and Coherent, 'xHCI _CCA 1');
    Check(not HasDma, 'xHCI has no _DMA');
    CheckNumber(Resources.MemoryCount, 1, 'xHCI memory ranges');
    CheckNumber(Resources.Memory[0].Start, $600000000, 'xHCI registers above 4 GiB');
    CheckNumber(Resources.Memory[0].Length, $1000, 'xHCI register length');
    Check(not Resources.Memory[0].IsProducer, 'xHCI range consumed');
    CheckNumber(Resources.Interrupts[0].Number, 175, 'xHCI interrupt');
  end;
end;

procedure CheckRootBridge;
var
  Index: Integer;
begin
  Index := DeviceAt('\_SB_.PCI0');
  if Index < 0 then
    Exit;
  with Devices[Index] do
  begin
    Check(string(PChar(@HardwareId[0])) = 'PNP0A08', 'root bridge hardware id');
    Check(string(PChar(@CompatibleIds[0][0])) = 'PNP0A03', 'root bridge compatible id');
    CheckNumber(Segment, 1, 'root bridge _SEG');
    Check(not HasCoherency, 'root bridge has no _CCA');
    CheckNumber(Resources.MemoryCount, 1, 'root bridge memory windows');
    Check(Resources.Memory[0].IsProducer, 'root bridge window produced');
    CheckNumber(Resources.Memory[0].Length, $2EFF0000, 'root bridge window length');
    CheckNumber(Resources.IoCount, 1, 'root bridge I/O ranges');
    CheckNumber(Resources.Io[0].Start, $CF8, 'root bridge I/O ports');
    CheckNumber(Resources.Io[0].Length, 8, 'root bridge I/O length');
  end;
end;

procedure CheckTouchpad;
var
  Index: Integer;
  Register: Word;
begin
  Index := DeviceAt('\_SB_.GPIO');
  if Index >= 0 then
    with Devices[Index] do
    begin
      CheckNumber(Resources.MemoryCount, 1, 'GPIO controller memory ranges');
      CheckNumber(Resources.Memory[0].Start, $FED81500, 'GPIO controller registers');
      CheckNumber(Resources.Interrupts[0].Number, 7, 'GPIO controller interrupt');
      Check(Resources.Interrupts[0].LevelTriggered and Resources.Interrupts[0].ActiveLow,
        'GPIO controller interrupt: level, active low');
    end;
  Index := DeviceAt('\_SB_.I2CA.TPAD');
  if Index < 0 then
    Exit;
  with Devices[Index] do
  begin
    Check(string(PChar(@CompatibleIds[0][0])) = 'PNP0C50', 'touchpad compatible id');
    CheckNumber(Resources.SerialBusCount, 1, 'touchpad serial bus connections');
    CheckNumber(Resources.SerialBuses[0].BusType, SerialBusI2c, 'touchpad bus type');
    CheckNumber(Resources.SerialBuses[0].Address, $2C, 'touchpad address');
    CheckNumber(Resources.SerialBuses[0].Speed, 400000, 'touchpad bus speed');
    Check(Resources.SerialBuses[0].ControllerInitiated and not Resources.SerialBuses[0].TenBitAddressing,
      'touchpad: controller initiated, seven-bit address');
    Check(string(PChar(@Resources.SerialBuses[0].Source[0])) = '\_SB.I2CA', 'touchpad I2C controller path');
    CheckNumber(Resources.GpioCount, 1, 'touchpad GPIO connections');
    Check(Resources.Gpios[0].IsInterrupt and Resources.Gpios[0].LevelTriggered, 'touchpad GPIO: level interrupt');
    CheckNumber(Resources.Gpios[0].Polarity, GpioActiveLow, 'touchpad GPIO polarity');
    Check(Resources.Gpios[0].WakeCapable, 'touchpad GPIO wake capable');
    CheckNumber(Resources.Gpios[0].DebounceTimeout, 50, 'touchpad GPIO debounce');
    CheckNumber(Resources.Gpios[0].PinCount, 1, 'touchpad GPIO pins');
    CheckNumber(Resources.Gpios[0].Pins[0], 8, 'touchpad GPIO pin');
    Check(string(PChar(@Resources.Gpios[0].Source[0])) = '\_SB.GPIO', 'touchpad GPIO controller path');
    Check(HidDescriptorRegister(Node, Register), 'touchpad _DSM answers');
    CheckNumber(Register, $20, 'touchpad HID descriptor register');
  end;
end;

{ AMD's reference firmware: the controller's interrupt a legacy IRQ
  descriptor; the touchpad's _CRS a serialized method concatenating a
  bus template and, when a namespace variable says so, a GpioInt one. }
procedure CheckConditionalTouchpad;
var
  Index: Integer;
begin
  Index := DeviceAt('\_SB_.I2CD');
  if Index >= 0 then
    with Devices[Index] do
    begin
      CheckNumber(Resources.InterruptCount, 1, 'I2CD interrupts');
      CheckNumber(Resources.Interrupts[0].Number, 6, 'I2CD interrupt');
      Check(Resources.Interrupts[0].IsIsaIrq and not Resources.Interrupts[0].LevelTriggered and
        not Resources.Interrupts[0].ActiveLow, 'I2CD interrupt: legacy IRQ, edge, active high');
    end
  else
    Check(False, 'I2CD found');
  Index := DeviceAt('\_SB_.I2CD.TPD2');
  if Index < 0 then
  begin
    Check(False, 'the touchpad with a method _CRS found');
    Exit;
  end;
  with Devices[Index] do
  begin
    CheckNumber(Resources.SerialBusCount, 1, 'method _CRS: serial bus connections');
    CheckNumber(Resources.SerialBuses[0].Address, $2C, 'method _CRS: address');
    CheckNumber(Resources.GpioCount, 1, 'method _CRS: the concatenated GpioInt');
    Check(Resources.Gpios[0].IsInterrupt and Resources.Gpios[0].LevelTriggered, 'method _CRS: level GpioInt');
    CheckNumber(Resources.Gpios[0].Polarity, GpioActiveLow, 'method _CRS: GpioInt polarity');
    CheckNumber(Resources.Gpios[0].Pins[0], 9, 'method _CRS: GpioInt pin');
    Check(string(PChar(@Resources.Gpios[0].Source[0])) = '\_SB.GPIO', 'method _CRS: GpioInt controller');
  end;
end;

function IdOf(constref Id: array of Char): string;
begin
  Result := string(PChar(@Id[0]));
end;

{ What device nodes are made of (Io.AcpiBus): _DEP with its suppliers'
  ids, _ADR, _CLS, _PR0, _PRW, _DSD properties by index, the pseudo ids
  of thermal zones and processor objects. }
procedure CheckLaptopDevices;
var
  Index: Integer;
  Name: array[0..31] of Char;
  Value: TAmlValue;
  Found: Integer;
begin
  Index := DeviceAt('\_SB_.BAT1');
  Check(Index >= 0, 'the battery found');
  if Index >= 0 then
    with Devices[Index] do
    begin
      CheckNumber(DependencyCount, 2, 'the battery''s _DEP');
      Check(IdOf(Dependencies[0].Path) = '\_SB_.LPCB.EC0_', 'its first supplier''s path');
      CheckNumber(Dependencies[0].IdCount, 1, 'the EC''s ids');
      Check(IdOf(Dependencies[0].Ids[0]) = 'PNP0C09', 'the EC''s _HID');
      CheckNumber(Dependencies[1].IdCount, 2, 'the PEP device''s ids');
      Check((IdOf(Dependencies[1].Ids[0]) = 'AMDI0007') and (IdOf(Dependencies[1].Ids[1]) = 'PNP0D80'),
        'the PEP device''s _HID and _CID');
      Check(Dependencies[1].Node <> nil, 'and its node');
      Check(not HasAddress, 'the battery has no _ADR');
      CheckNumber(ClassCode, AcpiNoClass, 'nor a _CLS');
      CheckNumber(WakeGpe, AcpiNoWakeGpe, 'nor a _PRW');
    end;
  Index := DeviceAt('\_SB_.SATA');
  Check(Index >= 0, 'the AHCI device found');
  if Index >= 0 then
    with Devices[Index] do
    begin
      Check(HasAddress, 'its _ADR');
      CheckNumber(Address, $00080002, 'its address');
      CheckNumber(ClassCode, $010601, 'its _CLS');
      CheckNumber(PowerResourceCount, 1, 'its _PR0');
      Check(IdOf(PowerResources[0]) = '\_SB_.PRT0', 'its power resource');
      CheckNumber(WakeGpe, $0D, 'its wake GPE');
    end;
  Index := DeviceAt('\_SB_.LPCB.EC0_');
  Check(Index >= 0, 'the EC below the LPC bridge (no _HID of its own) found');
  Index := DeviceAt('\_SB_.ACCL');
  Check(Index >= 0, 'the PRP0001 device found');
  if Index >= 0 then
    with Devices[Index] do
    begin
      Found := 0;
      while DevicePropertyAt(Properties, Found, @Name[0], SizeOf(Name), Value) do
      begin
        if Found = 0 then
          Check(string(PChar(@Name[0])) = 'compatible', 'the first property''s name');
        if Found = 1 then
          Check((string(PChar(@Name[0])) = 'wakeup-source') and (Value.Kind = AmlInteger) and (Value.Integer = 1),
            'the second property, an integer');
        Inc(Found);
      end;
      CheckNumber(Found, 2, 'properties by index');
      CheckNumber(Resources.SerialBusCount, 1, 'its I2C connection');
    end;
  Index := DeviceAt('\_SB_.TZ00');
  Check((Index >= 0) and (IdOf(Devices[Index].HardwareId) = 'LNXTHERM'), 'a thermal zone as LNXTHERM');
  Index := DeviceAt('\_SB_.C000');
  Check((Index >= 0) and (IdOf(Devices[Index].HardwareId) = 'LNXCPU'), 'a processor object as LNXCPU');
end;

procedure CheckWalk;
var
  Index: Integer;
begin
  CheckNumber(DeviceCount, 18, 'devices found');
  for Index := 0 to DeviceCount - 1 do
    Check(Copy(string(PChar(@Devices[Index].HardwareId[0])), 1, 4) <> 'TEST',
      'an absent device (or its child) was found: ' + string(PChar(@Devices[Index].Path[0])));
  Index := DeviceAt('\_SB_.GDV0');
  if Index >= 0 then
    Check(Devices[Index].HasDma and Devices[Index].HasCoherency, 'the container has _DMA and _CCA');
  CheckMailbox;
  CheckSdController;
  CheckEthernet;
  CheckXhci;
  CheckRootBridge;
  CheckTouchpad;
  CheckConditionalTouchpad;
  CheckLaptopDevices;
end;

{ GpioInt (Level, ActiveLow, ExclusiveAndWake, PullUp, 0x0000,
  "\\_SB.GPIO", 0x00, ResourceConsumer, ,), pin 8, and GpioIo
  (Exclusive, PullNone, 0, 0, IoRestrictionNone, "\\_SB.GPIO"), pins 54h
  and 55h, as iasl writes them (ACPICA's AML_RESOURCE_GPIO: a one-byte
  connection type at 4), byte for byte rather than from make-table.py
  (which once shared the decoder's mistake). }
procedure CheckIaslGpioDescriptors;
const
  Interrupt: array[0..34] of Byte = (
    $8C, $20, $00, $01, $00, $01, $00, $12, $00, $01, $00, $00, $00, $00, $17, $00,
    $00, $19, $00, $23, $00, $00, $00, $08, $00, $5C, $5F, $53, $42, $2E, $47, $50,
    $49, $4F, $00);
  Line: array[0..36] of Byte = (
    $8C, $22, $00, $01, $01, $01, $00, $00, $00, $03, $00, $00, $00, $00, $17, $00,
    $00, $1B, $00, $25, $00, $00, $00, $54, $00, $55, $00, $5C, $5F, $53, $42, $2E,
    $47, $50, $49, $4F, $00);
var
  Connection: TAcpiGpioConnection;
  List: TAcpiResourceList;
  Template: array[0..80] of Byte;
begin
  Check(DecodeGpioConnection(@Interrupt[0], SizeOf(Interrupt), Connection), 'iasl GpioInt decodes');
  Check(Connection.IsInterrupt, 'iasl GpioInt is an interrupt');
  Check(Connection.LevelTriggered, 'iasl GpioInt is level triggered');
  CheckNumber(Connection.Polarity, GpioActiveLow, 'iasl GpioInt polarity');
  Check(Connection.WakeCapable and not Connection.Shared, 'iasl GpioInt exclusive and wake');
  CheckNumber(Connection.PinConfiguration, GpioPullUp, 'iasl GpioInt pull up');
  CheckNumber(Connection.PinCount, 1, 'iasl GpioInt pins');
  CheckNumber(Connection.Pins[0], 8, 'iasl GpioInt pin');
  Check(string(PChar(@Connection.Source[0])) = '\_SB.GPIO', 'iasl GpioInt controller');
  Check(DecodeGpioConnection(@Line[0], SizeOf(Line), Connection), 'iasl GpioIo decodes');
  Check(not Connection.IsInterrupt, 'iasl GpioIo is no interrupt');
  CheckNumber(Connection.PinConfiguration, GpioPullNone, 'iasl GpioIo no pull');
  CheckNumber(Connection.PinCount, 2, 'iasl GpioIo pins');
  CheckNumber(Connection.Pins[1], $55, 'iasl GpioIo second pin');
  { In a template, after an I2cSerialBusV2 as in a touchpad's _CRS. }
  FillChar(Template, SizeOf(Template), 0);
  Move(Interrupt[0], Template[0], SizeOf(Interrupt));
  Template[SizeOf(Interrupt)] := $79;
  Check(ParseResourceTemplate(@Template[0], SizeOf(Interrupt) + 2, List), 'iasl GpioInt template');
  CheckNumber(List.GpioCount, 1, 'iasl GpioInt in the list');
  CheckNumber(List.Gpios[0].Pins[0], 8, 'iasl GpioInt pin in the list');
  { Cut short: refused, not read past its end. }
  Check(not DecodeGpioConnection(@Interrupt[0], 22, Connection), 'a GpioInt shorter than its header is refused');
end;

{ --- Descriptors the table does not have ----------------------------------------- }

procedure CheckDescriptors;
const
  { IRQ 5 and 7, level, active low, shared; fixed I/O 3F8h (8 ports);
    24-bit memory D0000h (64 KiB); a word I/O range 1000h-10FFh with
    translation 4000h; an extended memory range 8000000000h (1 MiB);
    the end tag. }
  Template: array[0..99] of Byte = (
    $23, $A0, $00, $18,
    $4B, $F8, $03, $08,
    $81, $09, $00, $01, $00, $0D, $00, $0D, $00, $00, $00, $01,
    $88, $0D, $00, $01, $0D, $00, $00, $00, $00, $10, $FF, $10, $00, $40, $00, $01,
    $8B, $35, $00, $00, $0D, $01, $01, $00,
      $00, $00, $00, $00, $00, $00, $00, $00,
      $00, $00, $00, $00, $80, $00, $00, $00,
      $FF, $FF, $0F, $00, $80, $00, $00, $00,
      $00, $00, $00, $00, $00, $00, $00, $00,
      $00, $00, $10, $00, $00, $00, $00, $00,
      $00, $00, $00, $00, $00, $00, $00, $00,
    $79, $00, $00, $00, $00, $00, $00, $00);
  { A large descriptor whose length runs past the end. }
  Damaged: array[0..5] of Byte = ($86, $20, $00, $01, $00, $00);
var
  List: TAcpiResourceList;
begin
  Check(ParseResourceTemplate(@Template[0], SizeOf(Template), List), 'the descriptor template decodes');
  CheckNumber(List.InterruptCount, 2, 'IRQ descriptor interrupts');
  CheckNumber(List.Interrupts[0].Number, 5, 'first IRQ');
  CheckNumber(List.Interrupts[1].Number, 7, 'second IRQ');
  Check(List.Interrupts[0].IsIsaIrq and List.Interrupts[0].LevelTriggered and List.Interrupts[0].ActiveLow and
    List.Interrupts[0].Shared, 'IRQ flags');
  CheckNumber(List.IoCount, 2, 'I/O ranges');
  CheckNumber(List.Io[0].Start, $3F8, 'fixed I/O base');
  CheckNumber(List.Io[0].Length, 8, 'fixed I/O length');
  CheckNumber(List.Io[1].Start, $5000, 'word I/O range, translated');
  CheckNumber(List.Io[1].BusStart, $1000, 'word I/O range on the bus');
  CheckNumber(List.Io[1].Length, $100, 'word I/O range length');
  CheckNumber(List.MemoryCount, 2, 'memory ranges');
  CheckNumber(List.Memory[0].Start, $D0000, '24-bit memory base');
  CheckNumber(List.Memory[0].Length, $10000, '24-bit memory length');
  CheckNumber(List.Memory[1].Start, $8000000000, 'extended memory base');
  CheckNumber(List.Memory[1].Length, $100000, 'extended memory length');
  Check(not ParseResourceTemplate(@Damaged[0], SizeOf(Damaged), List), 'a damaged template is refused');
end;

var
  Table: PByte;
  Index: Integer;
begin
  SetUpHost;
  if ParamCount < 1 then
  begin
    WriteLn('usage: AcpiDeviceTest <table.aml>');
    Halt(2);
  end;
  Check(InitializeNamespace, 'namespace made');
  Table := ReadTable(ParamStr(1));
  Check(LoadAmlTable(Table), 'table loaded');
  WalkAcpiDevices(@RememberDevice, nil);
  { --list: what was found (for looking at another machine's table). }
  if (ParamCount >= 2) and (ParamStr(2) = '--list') then
    for Index := 0 to DeviceCount - 1 do
      WriteLn(PChar(@Devices[Index].Path[0]), ' ', PChar(@Devices[Index].HardwareId[0]));
  CheckWalk;
  CheckDescriptors;
  CheckIaslGpioDescriptors;
  if Failures > 0 then
  begin
    WriteLn('ACPI DEVICE TEST FAILED: ', Failures, ' checks');
    Halt(1);
  end;
  WriteLn('ACPI DEVICE TEST PASSED');
end.
