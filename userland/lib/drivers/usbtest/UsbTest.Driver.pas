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
  The usbtest package's driver (a test driver: taken only with
  driver.test=usb): QEMU's USB keyboard (usb-kbd, 0627:0001, its boot
  keyboard interface) driven from user mode end to end, for
  make usb-user-mode-driver-test.

  - At the start it reads the device descriptor (a control transfer
    the policy allows) and tries SET_CONFIGURATION (one it refuses),
    and logs both ("usbtest: device descriptor 12 01 ...", "usbtest:
    SET_CONFIGURATION refused (error 13)").
  - Its class device (/dev/usbtestN, the test class) gives a program
    the keyboard's reports: each read posts one interrupt IN read and
    completes with the report (8 bytes) when it comes, with when it came
    (the relay's latency figures); a read cancelled cancels its
    transfer, a read the device went away under fails ErrorNoDevice.
  - A control request of the class device (code DriverControlUsbTestCounters)
    answers how many reports came.
}
unit UsbTest.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass;

const
  DriverControlUsbTestCounters = 1;

type
  TClientRead = record
    Request: TDriverRequest;
    TransferId: QWord;
    Tag: QWord;
  end;

  TUsbTestDriver = class(TUsbClassDriver)
  private
    FIn: TAbiGrantUsbEndpoint;
    FReads: array of TClientRead;
    FNextTag: QWord;
    FReports: QWord;
    function SubmitRead(var Read: TClientRead): Boolean;
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
    procedure ClassRequest(const Request: TDriverRequest); override;
    procedure CancelRequest(RequestId: QWord); override;
  public
    function Name: string; override;
    function Version: string; override;
  end;

implementation

const
  TagDeviceDescriptor = 1;
  TagSetConfiguration = 2;
  TagFirstRead = 16;
  UsbRequestSetConfiguration = $09;
  UsbDescriptorDevice = 1;

function TUsbTestDriver.Name: string;
begin
  Result := 'usbtest';
end;

function TUsbTestDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TUsbTestDriver.ClassKind: LongWord;
begin
  Result := DriverClassTest;
end;

function TUsbTestDriver.StartUsb: LongInt;
begin
  if not FindUsbEndpoint(FUsbDescription, UsbTransferInterrupt, True, FIn) then
    Exit(ErrorNoDevice);
  FNextTag := TagFirstRead;
  Submit(UsbControlTransfer(TagDeviceDescriptor, UsbDirectionIn, UsbRequestGetDescriptor, UsbDescriptorDevice shl 8,
    0, nil, 18));
  Submit(UsbControlTransfer(TagSetConfiguration, 0, UsbRequestSetConfiguration, 1, 0, nil, 0));
  Say(Format('interface %d of %.4x:%.4x at %s, endpoint %.2x', [FUsbDescription.InterfaceNumber,
    FUsbDescription.Vendor, FUsbDescription.Product, StrPas(@FUsbDescription.Location[0]), FIn.Address]));
  Result := ErrorNone;
end;

function TUsbTestDriver.SubmitRead(var Read: TClientRead): Boolean;
var
  Transfer: TUsbTransfer;
begin
  Inc(FNextTag);
  Read.Tag := FNextTag;
  Transfer := UsbInterruptInTransfer(Read.Tag, FIn.Address, 8);
  Result := (FUsb <> nil) and not FGone and (FUsb.Submit(Transfer, Read.TransferId) = ErrorNone);
end;

procedure TUsbTestDriver.UsbCompleted(const Completion: TUsbCompletion);
var
  Index: LongInt;
  Text: string;
  Read: TClientRead;
  Moved: LongWord;
begin
  case Completion.Tag of
    TagDeviceDescriptor:
      begin
        Text := '';
        for Index := 0 to High(Completion.Data) do
          Text := Text + ' ' + IntToHex(Completion.Data[Index], 2);
        if Completion.Status = ErrorNone then
          WriteLn(StdErr, 'usbtest: device descriptor', Text)
        else
          WriteLn(StdErr, 'usbtest: device descriptor failed (error ', Completion.Status, ')');
      end;
    TagSetConfiguration:
      if Completion.Status = ErrorNone then
        WriteLn(StdErr, 'usbtest: SET_CONFIGURATION was allowed')
      else
        WriteLn(StdErr, 'usbtest: SET_CONFIGURATION refused (error ', Completion.Status, ')');
  else
    for Index := 0 to High(FReads) do
      if FReads[Index].Tag = Completion.Tag then
      begin
        Read := FReads[Index];
        Delete(FReads, Index, 1);
        if Completion.Status = ErrorNone then
        begin
          Inc(FReports);
          Moved := Completion.Moved;
          if Moved > Read.Request.Entry.BufferLength then
            Moved := Read.Request.Entry.BufferLength;
          if Moved > 0 then
            Move(Completion.Data[0], Read.Request.Data^, Moved);
          Completer.CompleteWithTime(Read.Request, ErrorNone, Moved, Completion.ReportTime);
        end
        else
          Complete(Read.Request, Completion.Status, 0);
        Exit;
      end;
  end;
end;

procedure TUsbTestDriver.ClassRequest(const Request: TDriverRequest);
var
  Read: TClientRead;
begin
  case Request.Entry.Operation of
    DriverRequestRead:
      begin
        if (Request.Data = nil) or (Request.Entry.BufferLength < 8) then
        begin
          Complete(Request, ErrorInvalidArgument, 0);
          Exit;
        end;
        Read := Default(TClientRead);
        Read.Request := Request;
        if not SubmitRead(Read) then
        begin
          if FGone then
            Complete(Request, ErrorNoDevice, 0)
          else
            Complete(Request, ErrorBusy, 0);
          Exit;
        end;
        SetLength(FReads, Length(FReads) + 1);
        FReads[High(FReads)] := Read;
      end;
    DriverRequestControl:
      if Request.Entry.Code = DriverControlUsbTestCounters then
        Complete(Request, ErrorNone, Int64(FReports))
      else
        Complete(Request, ErrorUnsupported, 0);
  else
    Complete(Request, ErrorUnsupported, 0);
  end;
end;

procedure TUsbTestDriver.CancelRequest(RequestId: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to High(FReads) do
    if FReads[Index].Request.Entry.RequestId = RequestId then
    begin
      { Completed when the bus says the transfer was cancelled. }
      FUsb.CancelTransfer(FReads[Index].TransferId);
      Exit;
    end;
end;

end.
