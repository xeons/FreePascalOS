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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  A USB interface as a user-mode driver reaches it (DriverBusUsbInterface:
  docs/architecture/driver-framework-user-mode.md, "Bus grants"): what
  it is (DescribeUsb: the device's and the interface's descriptors'
  fields, its endpoints), and transfers on it, submitted and completed
  later:

    - control transfers on endpoint 0 (the setup packet, and wLength
      bytes out or in), within what the kernel's policy allows;
    - interrupt IN reads (a report each, completed when one comes, with
      when it came: ReportTime, microseconds since boot), interrupt OUT
      writes, bulk reads and writes on the interface's own endpoints;
    - clearing an endpoint's halt;
    - streams (U2, docs/architecture/driver-framework-user-mode-u2.md):
      the stream pool (OpenStreamPool: memory the host controller moves
      packets to and from, mapped here, StreamPool), isochronous
      transfers of up to DriverUsbIsochronousMaximumPackets packets in
      it (each packet's bytes moved, status and frame number come back
      in the completion's Packets), bulk transfers in it (PoolOffset,
      up to DriverUsbStreamTransferMaximum bytes), alternate settings
      (UsbSetInterfaceTransfer: ErrorNoSpace when the bus has not the
      bandwidth); and a class device's buffer pool (MapClassPool: a
      camera's frame buffers).

  Each transfer is at most UsbMaximumTransfer bytes (but those in the
  stream pool) and carries a tag of the driver's. TakeCompletion gives
  the completions in the order they came; a transfer cancelled (CancelTransfer) completes with
  ErrorInterrupted if it was still waiting, ErrorNoDevice once the
  device is gone.

  The host gives a driver a TGrantUsbBus (Driver.GrantUsbBus, over the
  grant and its bus ring); a test a TReplayUsbBus or a TModelUsbBus
  (Driver.UsbReplay). Nothing here calls the kernel.
}
unit Driver.UsbBus;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus;

const
  UsbMaximumTransfer = 4096;
  UsbTransferControl = 0;
  UsbTransferIsochronous = 1;
  UsbTransferBulk = 2;
  UsbTransferInterrupt = 3;
  { bmRequestType's direction, type and recipient. }
  UsbDirectionIn = $80;
  UsbTypeStandard = $00;
  UsbTypeClass = $20;
  UsbRecipientInterface = $01;
  UsbRequestGetDescriptor = $06;
  UsbRequestGetReport = $01;
  UsbRequestSetReport = $09;
  UsbDescriptorHidReport = $22;

type
  TUsbTransfer = record
    Tag: QWord;
    { DriverUsb*. }
    Operation: LongWord;
    Endpoint: Byte;
    { Control transfers: DriverUsbControl's setup packet. }
    Setup: QWord;
    { What goes out (OUT transfers); IN transfers read up to Length. }
    Data: TBytes;
    Length: LongWord;
    { Uptime milliseconds; 0 for none (a read waiting for a report). }
    Deadline: QWord;
    { Isochronous transfers: the packets (Offset, Length in the stream
      pool). }
    Packets: array of TAbiUsbIsochronousPacket;
    { Bulk transfers in the stream pool (DriverEntryStreamPool): where,
      Length bytes. }
    InPool: Boolean;
    PoolOffset: LongWord;
  end;

  TUsbCompletion = record
    Tag: QWord;
    TransferId: QWord;
    Operation: LongWord;
    Endpoint: Byte;
    Status: LongInt;
    { What came in (IN transfers), the bytes moved long. }
    Data: TBytes;
    Moved: LongWord;
    { Interrupt IN: when the report came; isochronous and pool
      transfers: when the transfer finished (microseconds since boot). }
    ReportTime: QWord;
    { Isochronous: each packet as it finished (Actual, Status, Frame). }
    Packets: array of TAbiUsbIsochronousPacket;
  end;

  { A class device's buffer pool, mapped. }
  TClassPool = record
    Base: PByte;
    Bytes: QWord;
    BufferCount: LongWord;
    BufferBytes: LongWord;
    Serial: LongWord;
    Handle: Int64;
  end;

  TUsbDeviceBus = class(TDeviceBus)
  public
    function Describe(out Description: TAbiGrantDescription): LongInt; override;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt; override;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt; override;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; override;
    function DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt; virtual; abstract;
    { ErrorBusy when there is no room (64 transfers outstanding). }
    function Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt; virtual; abstract;
    procedure CancelTransfer(TransferId: QWord); virtual; abstract;
    function TakeCompletion(out Completion: TUsbCompletion): Boolean; virtual; abstract;
    { How many transfers wait for their completion. }
    function Outstanding: LongInt; virtual; abstract;
    { The stream pool, Bytes of it (once; ErrorUnsupported for a bus
      without one). }
    function OpenStreamPool(Bytes: LongWord): LongInt; virtual;
    function StreamPool: PByte; virtual;
    function StreamPoolBytes: LongWord; virtual;
    { The class device's pool whose serial the relay named. }
    function MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt; virtual;
    procedure UnmapClassPool(var Pool: TClassPool); virtual;
    { The device's whole configuration descriptor (wTotalLength, up to
      64 KiB, as the bus driver read it), ErrorUnsupported for a bus
      that cannot give it (then a GET_DESCRIPTOR through a transfer
      reads at most UsbMaximumTransfer). }
    function ReadConfiguration(out Data: TBytes): LongInt; virtual;
  end;

{ DriverUsbControl's setup packet. }
function UsbSetup(RequestType, Request: Byte; Value, Index, Length: Word): QWord;
function UsbControlTransfer(Tag: QWord; RequestType, Request: Byte; Value, Index: Word; const Data: TBytes;
  Length: Word): TUsbTransfer;
function UsbInterruptInTransfer(Tag: QWord; Endpoint: Byte; Length: LongWord): TUsbTransfer;
function UsbInterruptOutTransfer(Tag: QWord; Endpoint: Byte; const Data: TBytes): TUsbTransfer;
{ An isochronous transfer (DriverUsbIsochronousIn or ...Out). }
function UsbIsochronousTransfer(Tag: QWord; Operation: LongWord; Endpoint: Byte;
  const Packets: array of TAbiUsbIsochronousPacket): TUsbTransfer;
{ A bulk transfer (DriverUsbBulkIn or ...Out) of Length bytes at Offset
  in the stream pool. }
function UsbPoolBulkTransfer(Tag: QWord; Operation: LongWord; Endpoint: Byte; Offset, Length: LongWord): TUsbTransfer;
{ Selects alternate setting Setting of interface InterfaceNumber. }
function UsbSetInterfaceTransfer(Tag: QWord; InterfaceNumber, Setting: Byte): TUsbTransfer;
{ The interface's first endpoint of a transfer type and direction; False
  if it has none. }
function FindUsbEndpoint(const Description: TAbiGrantUsbDescription; TransferType: Byte; WantIn: Boolean;
  out Endpoint: TAbiGrantUsbEndpoint): Boolean;
function UsbOperationName(Operation: LongWord): string;

implementation

function TUsbDeviceBus.Describe(out Description: TAbiGrantDescription): LongInt;
begin
  Description := Default(TAbiGrantDescription);
  Description.Size := SizeOf(Description);
  Result := ErrorNone;
end;

function TUsbDeviceBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Value := 0;
  Result := ErrorUnsupported;
end;

function TUsbDeviceBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
begin
  Result := ErrorUnsupported;
end;

function TUsbDeviceBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
begin
  Interrupt := nil;
  Result := ErrorUnsupported;
end;

function UsbSetup(RequestType, Request: Byte; Value, Index, Length: Word): QWord;
begin
  Result := QWord(RequestType) or (QWord(Request) shl 8) or (QWord(Value) shl 16) or (QWord(Index) shl 32) or
    (QWord(Length) shl 48);
end;

function UsbControlTransfer(Tag: QWord; RequestType, Request: Byte; Value, Index: Word; const Data: TBytes;
  Length: Word): TUsbTransfer;
begin
  Result := Default(TUsbTransfer);
  Result.Tag := Tag;
  Result.Operation := DriverUsbControl;
  Result.Setup := UsbSetup(RequestType, Request, Value, Index, Length);
  Result.Data := Data;
  Result.Length := Length;
end;

function UsbInterruptInTransfer(Tag: QWord; Endpoint: Byte; Length: LongWord): TUsbTransfer;
begin
  Result := Default(TUsbTransfer);
  Result.Tag := Tag;
  Result.Operation := DriverUsbInterruptIn;
  Result.Endpoint := Endpoint;
  Result.Length := Length;
end;

function UsbInterruptOutTransfer(Tag: QWord; Endpoint: Byte; const Data: TBytes): TUsbTransfer;
begin
  Result := Default(TUsbTransfer);
  Result.Tag := Tag;
  Result.Operation := DriverUsbInterruptOut;
  Result.Endpoint := Endpoint;
  Result.Data := Data;
  Result.Length := Length(Data);
end;

function TUsbDeviceBus.OpenStreamPool(Bytes: LongWord): LongInt;
begin
  Result := ErrorUnsupported;
end;

function TUsbDeviceBus.StreamPool: PByte;
begin
  Result := nil;
end;

function TUsbDeviceBus.StreamPoolBytes: LongWord;
begin
  Result := 0;
end;

function TUsbDeviceBus.MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt;
begin
  Pool := Default(TClassPool);
  Result := ErrorUnsupported;
end;

procedure TUsbDeviceBus.UnmapClassPool(var Pool: TClassPool);
begin
  Pool := Default(TClassPool);
end;

function TUsbDeviceBus.ReadConfiguration(out Data: TBytes): LongInt;
begin
  Data := nil;
  Result := ErrorUnsupported;
end;

function UsbIsochronousTransfer(Tag: QWord; Operation: LongWord; Endpoint: Byte;
  const Packets: array of TAbiUsbIsochronousPacket): TUsbTransfer;
var
  Index: LongInt;
begin
  Result := Default(TUsbTransfer);
  Result.Tag := Tag;
  Result.Operation := Operation;
  Result.Endpoint := Endpoint;
  SetLength(Result.Packets, Length(Packets));
  for Index := 0 to High(Packets) do
  begin
    Result.Packets[Index] := Packets[Index];
    Inc(Result.Length, Packets[Index].Length);
  end;
end;

function UsbPoolBulkTransfer(Tag: QWord; Operation: LongWord; Endpoint: Byte; Offset, Length: LongWord): TUsbTransfer;
begin
  Result := Default(TUsbTransfer);
  Result.Tag := Tag;
  Result.Operation := Operation;
  Result.Endpoint := Endpoint;
  Result.InPool := True;
  Result.PoolOffset := Offset;
  Result.Length := Length;
end;

function UsbSetInterfaceTransfer(Tag: QWord; InterfaceNumber, Setting: Byte): TUsbTransfer;
begin
  Result := Default(TUsbTransfer);
  Result.Tag := Tag;
  Result.Operation := DriverUsbSetInterface;
  Result.Setup := QWord(InterfaceNumber) or (QWord(Setting) shl 8);
end;

function FindUsbEndpoint(const Description: TAbiGrantUsbDescription; TransferType: Byte; WantIn: Boolean;
  out Endpoint: TAbiGrantUsbEndpoint): Boolean;
var
  Index: LongInt;
begin
  Endpoint := Default(TAbiGrantUsbEndpoint);
  for Index := 0 to LongInt(Description.EndpointCount) - 1 do
    if ((Description.Endpoints[Index].Attributes and 3) = TransferType) and
       (((Description.Endpoints[Index].Address and $80) <> 0) = WantIn) then
    begin
      Endpoint := Description.Endpoints[Index];
      Exit(True);
    end;
  Result := False;
end;

function UsbOperationName(Operation: LongWord): string;
begin
  case Operation of
    DriverUsbControl: Result := 'control';
    DriverUsbInterruptIn: Result := 'interrupt-in';
    DriverUsbInterruptOut: Result := 'interrupt-out';
    DriverUsbBulkIn: Result := 'bulk-in';
    DriverUsbBulkOut: Result := 'bulk-out';
    DriverUsbClearHalt: Result := 'clear-halt';
    DriverUsbIsochronousIn: Result := 'isochronous-in';
    DriverUsbIsochronousOut: Result := 'isochronous-out';
    DriverUsbSetInterface: Result := 'set-interface';
  else
    Result := 'unknown';
  end;
end;

end.
