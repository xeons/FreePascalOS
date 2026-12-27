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
  CallReadHardwareData: what the machine is made of, for the hardware
  report (userland/commands/hwreport). Each kind of item comes from the
  part of the kernel that knows it (Abi.HardwareData.inc lists them):
  the kernel log (Debug.LogRing), the PCI functions (Io.Pci, their sizes
  from Io.PciSizes), expansion ROMs (Io.PciExpansionRom), Intel's
  OpRegion (Io.GraphicsOpRegion), AMD GPUs' discovery binaries and
  registers (AmdGpu.Report), the HD Audio codecs' dumps
  (Drivers.HdAudio.CodecReport), USB descriptors asked for now
  (Drivers.UsbReport) (the drivers' readers registered with
  Io.HardwareReports), what drivers kept of their devices
  (Io.DriverRecords), the ACPI and SMBIOS tables
  (Firmware.ReportTables), the boot's memory map and framebuffer
  (Firmware.BootFacts) and the displays (Drivers.DisplayDevice); for
  the Device Manager the PCI devices' summaries (Io.PciSummary), the USB
  devices (Drivers.UsbReport), the platform and I2C devices
  (Io.PlatformReport) and the interrupt sources (Io.InterruptRouting).

  An item is copied from the caller's Offset, at most Capacity bytes;
  the result is its whole size. Reading devices' memory (the ROMs, the
  OpRegion) goes through a kernel buffer of at most ChunkBytes, one
  caller at a time.
}
unit Processes.HardwareDataCalls;

{$mode objfpc}
{$pointermath on}

interface

procedure InitializeHardwareDataCalls;

function PerformReadHardwareData(Kind, Index, BufferAddress, Capacity, Offset: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Boot.Information,
  Runtime.Memory,
  Kernel.Mutex,
  Memory.KernelHeap,
  Debug.LogRing,
  Io.Pci,
  Io.PciSizes,
  Io.PciExpansionRom,
  Io.GraphicsOpRegion,
  Io.PciSummary,
  Io.PlatformReport,
  Io.InterruptRouting,
  Io.DriverRecords,
  Io.HardwareReports,
  Firmware.BootFacts,
  Firmware.ReportTables,
  Drivers.DisplayDevice,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess;

const
  ChunkBytes = 1024 * 1024;
  ConventionalConfigurationBytes = 256;

var
  DeviceMemoryLock: TMutex;

procedure InitializeHardwareDataCalls;
begin
  InitializeMutex(DeviceMemoryLock);
end;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function CallerIsRoot: Boolean;
begin
  Result := CurrentProcess^.Credentials.EffectiveUserId = RootUserId;
end;

{ Copies the part [Offset, Offset + Capacity) of Size bytes at Source
  that exists; returns Size or an error. }
function CopyItem(Source: Pointer; Size, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Count: QWord;
  Error: LongInt;
begin
  if (Offset < Size) and (Capacity > 0) then
  begin
    Count := Size - Offset;
    if Count > Capacity then
      Count := Capacity;
    Error := CopyToUser(BufferAddress, PByte(Source) + Offset, Count);
    if Error <> ErrorNone then
      Exit(Failure(Error));
  end;
  Result := Int64(Size);
end;

function ReadKernelLogLine(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Line: TLogLine;
  Item: TAbiKernelLogLine;
begin
  if (Index > High(LongWord)) or not ReadLogLine(LongWord(Index), Line) then
    Exit(Failure(ErrorNotFound));
  ZeroMemory(@Item, SizeOf(Item));
  Item.Sequence := Line.Sequence;
  Item.Length := Line.Length;
  Item.Continued := Ord(Line.Continued);
  Item.Origin := Line.Origin;
  Item.UptimeNanoseconds := Line.UptimeNanoseconds;
  CopyMemory(@Item.Text[0], @Line.Text[0], Line.Length);
  Result := CopyItem(@Item, SizeOf(Item), BufferAddress, Capacity, Offset);
end;

function ReadPciFunction(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Device: PPciDevice;
  Item: PAbiPciFunction;
  Position: LongWord;
  BarIndex: Integer;
begin
  if Index >= QWord(PciDeviceCount) then
    Exit(Failure(ErrorNotFound));
  Item := PAbiPciFunction(AllocateKernelMemory(SizeOf(TAbiPciFunction)));
  if Item = nil then
    Exit(Failure(ErrorOutOfMemory));
  ZeroMemory(Item, SizeOf(TAbiPciFunction));
  Device := PciDeviceAt(Index);
  Item^.Segment := Device^.Segment;
  Item^.Bus := Device^.Bus;
  Item^.Device := Device^.Device;
  Item^.FunctionNumber := Device^.FunctionNumber;
  Item^.ConfigurationBytes := ConventionalConfigurationBytes;
  if FindPciCapability(Device, PciCapabilityExpress) <> 0 then
    Item^.ConfigurationBytes := PciConfigurationSpaceBytes;
  { 32 bits at a time, as configuration space is meant to be read. }
  Position := 0;
  while Position < Item^.ConfigurationBytes do
  begin
    PLongWord(@Item^.Configuration[Position])^ := PciRead32(Device, Position);
    Inc(Position, 4);
  end;
  for BarIndex := 0 to PciBarCount - 1 do
    Item^.BarSizes[BarIndex] := RecordedPciBarSize(Index, BarIndex);
  Item^.ExpansionRomSize := RecordedPciRomSize(Index);
  Result := CopyItem(Item, SizeOf(TAbiPciFunction), BufferAddress, Capacity, Offset);
  FreeKernelMemory(Item);
end;

{ An item read from a device's memory through a kernel buffer. }
function ReadDeviceMemory(Reader: TDeviceMemoryReader; Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Buffer: Pointer;
  Count: QWord;
  Copied: QWord;
  Error: LongInt;
begin
  if (Index >= QWord(PciDeviceCount)) or not Assigned(Reader) then
    Exit(Failure(ErrorNotFound));
  Count := Capacity;
  if Count > ChunkBytes then
    Count := ChunkBytes;
  Buffer := nil;
  if Count > 0 then
  begin
    Buffer := AllocateKernelMemory(Count);
    if Buffer = nil then
      Exit(Failure(ErrorOutOfMemory));
  end;
  AcquireMutex(DeviceMemoryLock);
  Result := Reader(Integer(Index), Offset, Buffer, Count, Copied);
  ReleaseMutex(DeviceMemoryLock);
  if (Result >= 0) and (Copied > 0) then
  begin
    Error := CopyToUser(BufferAddress, Buffer, Copied);
    if Error <> ErrorNone then
      Result := Failure(Error);
  end;
  if Buffer <> nil then
    FreeKernelMemory(Buffer);
end;

function ReadAcpiTable(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Table: PByte;
  Length: QWord;
begin
  Table := nil;
  Length := 0;
  if Index <= QWord(High(LongInt)) then
    Table := ReportedAcpiTable(LongInt(Index), Length);
  if Table = nil then
    Exit(Failure(ErrorNotFound));
  Result := CopyItem(Table, Length, BufferAddress, Capacity, Offset);
end;

function ReadSmbios(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Size: QWord;
  Copied: Int64;
begin
  Table := ReportedSmbiosTable(Header);
  if (Index <> 0) or (Table = nil) then
    Exit(Failure(ErrorNotFound));
  Size := SizeOf(Header) + Header.TableLength;
  { The header's part, then the table's. }
  if Offset < SizeOf(Header) then
  begin
    Copied := CopyItem(@Header, SizeOf(Header), BufferAddress, Capacity, Offset);
    if Copied < 0 then
      Exit(Copied);
    if Capacity <= SizeOf(Header) - Offset then
      Exit(Int64(Size));
    Result := CopyItem(Table, Header.TableLength, BufferAddress + (SizeOf(Header) - Offset),
      Capacity - (SizeOf(Header) - Offset), 0);
  end
  else
    Result := CopyItem(Table, Header.TableLength, BufferAddress, Capacity, Offset - SizeOf(Header));
  if Result >= 0 then
    Result := Int64(Size);
end;

function ReadMemoryRegion(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Region: TMemoryRegion;
  Item: TAbiMemoryRegion;
begin
  if (Index > QWord(High(LongInt))) or not KeptMemoryRegion(LongInt(Index), Region) then
    Exit(Failure(ErrorNotFound));
  ZeroMemory(@Item, SizeOf(Item));
  Item.PhysicalStart := Region.PhysicalStart;
  Item.PageCount := Region.PageCount;
  Item.Kind := Region.Kind;
  Result := CopyItem(@Item, SizeOf(Item), BufferAddress, Capacity, Offset);
end;

function ReadFirmwareFramebuffer(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Framebuffer: TFramebufferInformation;
  Item: TAbiFirmwareFramebuffer;
begin
  if Index <> 0 then
    Exit(Failure(ErrorNotFound));
  Framebuffer := KeptFirmwareFramebuffer;
  ZeroMemory(@Item, SizeOf(Item));
  Item.PhysicalBase := Framebuffer.PhysicalBase;
  Item.SizeInBytes := Framebuffer.SizeInBytes;
  Item.Width := Framebuffer.Width;
  Item.Height := Framebuffer.Height;
  Item.PixelsPerScanLine := Framebuffer.PixelsPerScanLine;
  Item.PixelFormat := Framebuffer.PixelFormat;
  Item.HasEdid := Framebuffer.HasEdid;
  CopyMemory(@Item.Edid[0], @Framebuffer.Edid[0], HardwareEdidBytes);
  Result := CopyItem(@Item, SizeOf(Item), BufferAddress, Capacity, Offset);
end;

function ReadDisplay(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Item: TAbiDisplayDescription;
begin
  if (Index > QWord(High(LongInt))) or not DescribeDisplay(LongInt(Index), Item) then
    Exit(Failure(ErrorNotFound));
  Result := CopyItem(@Item, SizeOf(Item), BufferAddress, Capacity, Offset);
end;

function ReadUsb4Item(Kind, Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Domain: TAbiUsb4Domain;
  Router: TAbiUsb4Router;
  Tunnel: TAbiUsb4Tunnel;
  Usb4: TUsb4ReportOperations;
begin
  Usb4 := Usb4Reports;
  if (Index > QWord(High(LongInt))) or not Assigned(Usb4.DescribeDomain) then
    Exit(Failure(ErrorNotFound));
  case Kind of
    HardwareDataUsb4Domain:
      if Usb4.DescribeDomain(LongInt(Index), Domain) then
        Result := CopyItem(@Domain, SizeOf(Domain), BufferAddress, Capacity, Offset)
      else
        Result := Failure(ErrorNotFound);
    HardwareDataUsb4Router:
      if Usb4.DescribeRouter(LongInt(Index), Router) then
        Result := CopyItem(@Router, SizeOf(Router), BufferAddress, Capacity, Offset)
      else
        Result := Failure(ErrorNotFound);
  else
    if Usb4.DescribeTunnel(LongInt(Index), Tunnel) then
      Result := CopyItem(@Tunnel, SizeOf(Tunnel), BufferAddress, Capacity, Offset)
    else
      Result := Failure(ErrorNotFound);
  end;
end;

{ The Device Manager's items, which anyone may read. }
function ReadDeviceItem(Kind, Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Pci: TAbiPciDevice;
  Usb: TAbiUsbDevice;
  Platform: TAbiPlatformDevice;
  I2c: TAbiI2cDevice;
  Source: TAbiInterruptSource;
  Configuration: PByte;
  Length: LongWord;
  Found: Boolean;
  UsbReport: TUsbReportOperations;
begin
  if Index > QWord(High(LongInt)) then
    Exit(Failure(ErrorNotFound));
  Result := Failure(ErrorNotFound);
  UsbReport := UsbReports;
  case Kind of
    HardwareDataPciDevice:
      if DescribePciDevice(LongInt(Index), CallerIsRoot, Pci) then
        Result := CopyItem(@Pci, SizeOf(Pci), BufferAddress, Capacity, Offset);
    HardwareDataUsbDevice:
      if Assigned(UsbReport.DescribeDevice) and UsbReport.DescribeDevice(LongInt(Index), Usb) then
        Result := CopyItem(@Usb, SizeOf(Usb), BufferAddress, Capacity, Offset);
    HardwareDataUsbConfiguration:
      if Assigned(UsbReport.CopyConfiguration) then
      begin
        Configuration := UsbReport.CopyConfiguration(LongInt(Index), Length);
        if Configuration <> nil then
        begin
          Result := CopyItem(Configuration, Length, BufferAddress, Capacity, Offset);
          FreeKernelMemory(Configuration);
        end;
      end;
    HardwareDataPlatformDevice:
      if DescribePlatformDevice(LongInt(Index), CallerIsRoot, Platform) then
        Result := CopyItem(@Platform, SizeOf(Platform), BufferAddress, Capacity, Offset);
    HardwareDataI2cDevice:
      if DescribeI2cDevice(LongInt(Index), I2c) then
        Result := CopyItem(@I2c, SizeOf(I2c), BufferAddress, Capacity, Offset);
  else
    begin
      Found := DescribeInterruptSource(LongInt(Index), Source);
      if Found then
        Result := CopyItem(@Source, SizeOf(Source), BufferAddress, Capacity, Offset);
    end;
  end;
end;

{ A codec dump, made afresh into a kernel buffer. }
function ReadHdAudioCodec(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Reader: TCodecDumpReader;
  Buffer: Pointer;
  Size: Int64;
begin
  Reader := CodecReports;
  if (Index > QWord(High(LongInt))) or not Assigned(Reader) then
    Exit(Failure(ErrorNotFound));
  Buffer := AllocateKernelMemory(HdAudioCodecDumpMaximumBytes);
  if Buffer = nil then
    Exit(Failure(ErrorOutOfMemory));
  Size := Reader(LongInt(Index), Buffer, HdAudioCodecDumpMaximumBytes);
  if Size < 0 then
    Result := Failure(ErrorNotFound)
  else
    Result := CopyItem(Buffer, QWord(Size), BufferAddress, Capacity, Offset);
  FreeKernelMemory(Buffer);
end;

function ReadUsbDescriptor(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Buffer: PByte;
  Length: LongWord;
  Error: LongInt;
begin
  if not Assigned(UsbReports.ReadDescriptorNow) then
    Exit(Failure(ErrorNotFound));
  Buffer := PByte(AllocateKernelMemory(UsbDescriptorMaximumBytes));
  if Buffer = nil then
    Exit(Failure(ErrorOutOfMemory));
  Error := UsbReports.ReadDescriptorNow(Index, Buffer, Length);
  if Error <> ErrorNone then
    Result := Failure(Error)
  else
    Result := CopyItem(Buffer, Length, BufferAddress, Capacity, Offset);
  FreeKernelMemory(Buffer);
end;

function ReadDriverRecord(Index, BufferAddress, Capacity, Offset: QWord): Int64;
var
  Item: PAbiDriverRecord;
begin
  Item := nil;
  if Index <= QWord(High(LongInt)) then
    Item := DriverRecordAt(LongInt(Index));
  if Item = nil then
    Exit(Failure(ErrorNotFound));
  Result := CopyItem(Item, SizeOf(TAbiDriverRecord) + Item^.Length, BufferAddress, Capacity, Offset);
end;

function PerformReadHardwareData(Kind, Index, BufferAddress, Capacity, Offset: QWord): Int64;
begin
  case Kind of
    HardwareDataHdAudioCodec, HardwareDataUsbDescriptor, HardwareDataDriverRecord:
      begin
        if not CallerIsRoot then
          Exit(Failure(ErrorNotPermitted));
        case Kind of
          HardwareDataHdAudioCodec: Result := ReadHdAudioCodec(Index, BufferAddress, Capacity, Offset);
          HardwareDataUsbDescriptor: Result := ReadUsbDescriptor(Index, BufferAddress, Capacity, Offset);
        else
          Result := ReadDriverRecord(Index, BufferAddress, Capacity, Offset);
        end;
      end;
    HardwareDataPciDevice, HardwareDataUsbDevice, HardwareDataUsbConfiguration, HardwareDataPlatformDevice,
    HardwareDataI2cDevice, HardwareDataInterruptSource:
      Result := ReadDeviceItem(Kind, Index, BufferAddress, Capacity, Offset);
    HardwareDataUsb4Domain, HardwareDataUsb4Router, HardwareDataUsb4Tunnel:
      Result := ReadUsb4Item(Kind, Index, BufferAddress, Capacity, Offset);
    HardwareDataKernelLogLine: Result := ReadKernelLogLine(Index, BufferAddress, Capacity, Offset);
    HardwareDataMemoryRegion: Result := ReadMemoryRegion(Index, BufferAddress, Capacity, Offset);
    HardwareDataFirmwareFramebuffer: Result := ReadFirmwareFramebuffer(Index, BufferAddress, Capacity, Offset);
    HardwareDataDisplay: Result := ReadDisplay(Index, BufferAddress, Capacity, Offset);
    HardwareDataPciFunction, HardwareDataPciExpansionRom, HardwareDataAcpiTable, HardwareDataGraphicsOpRegion,
    HardwareDataSmbios, HardwareDataAmdGpuDiscovery, HardwareDataAmdGpuRegisters:
      begin
        if not CallerIsRoot then
          Exit(Failure(ErrorNotPermitted));
        case Kind of
          HardwareDataPciFunction: Result := ReadPciFunction(Index, BufferAddress, Capacity, Offset);
          HardwareDataPciExpansionRom:
            Result := ReadDeviceMemory(@ReadPciExpansionRom, Index, BufferAddress, Capacity, Offset);
          HardwareDataGraphicsOpRegion:
            Result := ReadDeviceMemory(@ReadGraphicsOpRegion, Index, BufferAddress, Capacity, Offset);
          HardwareDataAmdGpuDiscovery:
            Result := ReadDeviceMemory(GraphicsReports.ReadAmdGpuDiscovery, Index, BufferAddress, Capacity, Offset);
          HardwareDataAmdGpuRegisters:
            Result := ReadDeviceMemory(GraphicsReports.ReadAmdGpuRegisters, Index, BufferAddress, Capacity, Offset);
          HardwareDataAcpiTable: Result := ReadAcpiTable(Index, BufferAddress, Capacity, Offset);
        else
          Result := ReadSmbios(Index, BufferAddress, Capacity, Offset);
        end;
      end;
  else
    Result := Failure(ErrorInvalidArgument);
  end;
end;

end.
