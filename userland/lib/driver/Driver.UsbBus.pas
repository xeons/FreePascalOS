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
    - clearing an endpoint's halt.

  Each transfer is at most UsbMaximumTransfer bytes and carries a tag
  of the driver's. TakeCompletion gives the completions in the order
  they came; a transfer cancelled (CancelTransfer) completes with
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
    { Interrupt IN: when the report came, microseconds since boot. }
    ReportTime: QWord;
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
  end;

{ DriverUsbControl's setup packet. }
function UsbSetup(RequestType, Request: Byte; Value, Index, Length: Word): QWord;
function UsbControlTransfer(Tag: QWord; RequestType, Request: Byte; Value, Index: Word; const Data: TBytes;
  Length: Word): TUsbTransfer;
function UsbInterruptInTransfer(Tag: QWord; Endpoint: Byte; Length: LongWord): TUsbTransfer;
function UsbInterruptOutTransfer(Tag: QWord; Endpoint: Byte; const Data: TBytes): TUsbTransfer;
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
  else
    Result := 'unknown';
  end;
end;

end.
