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
  What drivers report for the hardware report and the Device Manager
  (CallReadHardwareData, Processes.HardwareDataCalls) and for the
  system volume's wait (Processes.SystemVolumeWait): the readers a
  driver registers, so the core names none of them. The kernel copies
  the items out; the drivers only describe them.

  - USB (Drivers.UsbReport, Drivers.Xhci): the devices, their
    configuration descriptors, a descriptor asked for now, and the
    controllers' ports for the screen when no system volume came.
  - USB4 (Usb4.Report): the domains, routers and tunnels.
  - HD Audio (Drivers.HdAudio.CodecReport): a codec's dump.
  - AMD GPUs (AmdGpu.Report): the discovery binary and registers.

  Registered from the built-in table (Io.BuiltinDrivers) before any
  program can ask; a reader left nil reads as "not found".
}
unit Io.HardwareReports;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

type
  { Count bytes of device DeviceIndex's memory from Offset into Buffer
    (kernel memory); Copied says how many came. 0 or a negative Error*
    code. }
  TDeviceMemoryReader = function(DeviceIndex: Integer; Offset: QWord; Buffer: Pointer; Count: QWord;
    out Copied: QWord): Int64;

  TUsbReportOperations = record
    { Device Index; False past the last. }
    DescribeDevice: function(Index: Integer; out Item: TAbiUsbDevice): Boolean;
    { Device Index's configuration descriptor in kernel memory
      (FreeKernelMemory it), nil without one. }
    CopyConfiguration: function(Index: Integer; out Length: LongWord): PByte;
    { The GET_DESCRIPTOR Request names sent now, into Buffer
      (UsbDescriptorMaximumBytes); ErrorNone or an Error* code. }
    ReadDescriptorNow: function(Request: QWord; Buffer: PByte; out Length: LongWord): LongInt;
    { Every controller's ports with something on them, in the log. }
    WritePortSummary: procedure;
  end;

  TUsb4ReportOperations = record
    DescribeDomain: function(Index: Integer; out Item: TAbiUsb4Domain): Boolean;
    DescribeRouter: function(Index: Integer; out Item: TAbiUsb4Router): Boolean;
    DescribeTunnel: function(Index: Integer; out Item: TAbiUsb4Tunnel): Boolean;
  end;

  { Codec Index's dump into Buffer: its size, or negative past the last. }
  TCodecDumpReader = function(Index: LongInt; Buffer: Pointer; Capacity: QWord): Int64;

  TGraphicsReportOperations = record
    ReadAmdGpuDiscovery: TDeviceMemoryReader;
    ReadAmdGpuRegisters: TDeviceMemoryReader;
  end;

procedure RegisterUsbReports(constref Operations: TUsbReportOperations);
procedure RegisterUsb4Reports(constref Operations: TUsb4ReportOperations);
procedure RegisterCodecReports(Reader: TCodecDumpReader);
procedure RegisterGraphicsReports(constref Operations: TGraphicsReportOperations);

{ The core's side (all nil without a driver). }
function UsbReports: TUsbReportOperations;
function Usb4Reports: TUsb4ReportOperations;
function CodecReports: TCodecDumpReader;
function GraphicsReports: TGraphicsReportOperations;

implementation

var
  Usb: TUsbReportOperations;
  Usb4: TUsb4ReportOperations;
  Codecs: TCodecDumpReader;
  Graphics: TGraphicsReportOperations;

procedure RegisterUsbReports(constref Operations: TUsbReportOperations);
begin
  Usb := Operations;
end;

procedure RegisterUsb4Reports(constref Operations: TUsb4ReportOperations);
begin
  Usb4 := Operations;
end;

procedure RegisterCodecReports(Reader: TCodecDumpReader);
begin
  Codecs := Reader;
end;

procedure RegisterGraphicsReports(constref Operations: TGraphicsReportOperations);
begin
  Graphics := Operations;
end;

function UsbReports: TUsbReportOperations;
begin
  Result := Usb;
end;

function Usb4Reports: TUsb4ReportOperations;
begin
  Result := Usb4;
end;

function CodecReports: TCodecDumpReader;
begin
  Result := Codecs;
end;

function GraphicsReports: TGraphicsReportOperations;
begin
  Result := Graphics;
end;

end.
