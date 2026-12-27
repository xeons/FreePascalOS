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
  The USB printer driver (docs/architecture/driver-framework-user-mode-u3.md,
  "Printing"): a class service driver; the print service does the
  printing. At the start it finds the printer settings of the grant's
  interfaces (UsbPrinter.Interfaces), picks IPP over USB (7/1/4) if the
  printer has it (selecting that alternate setting), else a legacy
  bidirectional or unidirectional one, reads the IEEE 1284 device ID
  and registers the printer with the service (PrintUsbRegister:
  "device id\nipp-usb|legacy\nlocation").

  Then it is a pipe: what the service sends (PrintUsbData) goes out on
  the bulk OUT endpoint in pieces of up to 4 KiB, two in flight; what
  comes in on bulk IN (two reads of 1 KiB kept posted) goes to the
  service as PrintUsbData. PrintUsbReset drops what still waits to go
  out. With no service channel (the service not running) the driver
  idles and says so.
}
unit UsbPrinter.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  UsbPrinter.Interfaces;

type
  TUsbPrinterDriver = class(TUsbClassDriver)
  private
    FSetting: TPrinterSetting;
    FDeviceId: string;
    FRegistered: Boolean;
    FOutgoing: TBytes;
    FWritesInFlight: LongInt;
    FReadsInFlight: LongInt;
    FReadFailures: LongInt;
    FStarted: Boolean;
    FBytesIn, FBytesOut: QWord;
    procedure Register;
    procedure PostReads;
    procedure SendOutgoing;
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
  public
    function Name: string; override;
    function Version: string; override;
    procedure ServeService; override;
    property Setting: TPrinterSetting read FSetting;
    property DeviceId: string read FDeviceId;
    property Registered: Boolean read FRegistered;
    property BytesIn: QWord read FBytesIn;
    property BytesOut: QWord read FBytesOut;
  end;

implementation

uses
  Sys.Objects,
  Print.Protocol;

const
  TagSetInterface = 1;
  TagDeviceId = 2;
  TagRead = 3;
  TagWrite = 4;
  ReadBytes = 1024;
  ReadsPosted = 2;
  WritePiece = UsbMaximumTransfer;
  WritesAtOnce = 2;
  DeviceIdBytes = 1024;
  ReadFailureLimit = 8;

function TUsbPrinterDriver.Name: string;
begin
  Result := 'usb-printer';
end;

function TUsbPrinterDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TUsbPrinterDriver.ClassKind: LongWord;
begin
  Result := DriverClassService;
end;

function TUsbPrinterDriver.StartUsb: LongInt;
var
  Configuration: TBytes;
  Granted: array of Byte;
  Index: LongInt;
begin
  Granted := nil;
  Insert(FUsbDescription.InterfaceNumber, Granted, 0);
  for Index := 0 to LongInt(FUsbDescription.ClaimedCount) - 1 do
    if Index <= High(FUsbDescription.Claimed) then
      Insert(FUsbDescription.Claimed[Index], Granted, Length(Granted));
  Result := FUsb.ReadConfiguration(Configuration);
  if Result <> ErrorNone then
  begin
    Say('the configuration descriptor cannot be read');
    Exit;
  end;
  if not ChoosePrinterSetting(FindPrinterSettings(Configuration, Granted), FSetting) then
  begin
    Say('no printer interface with bulk endpoints');
    Exit(ErrorNoDevice);
  end;
  if FSetting.Setting <> 0 then
    Submit(UsbSetInterfaceTransfer(TagSetInterface, FSetting.InterfaceNumber, FSetting.Setting))
  else
    Submit(UsbControlTransfer(TagDeviceId, UsbDirectionIn or UsbTypeClass or UsbRecipientInterface,
      PrinterRequestGetDeviceId, 0, Word(FSetting.InterfaceNumber) shl 8, nil, DeviceIdBytes));
  Result := ErrorNone;
end;

procedure TUsbPrinterDriver.Register;
var
  Kind: string;
begin
  FStarted := True;
  if FSetting.Protocol = PrinterProtocolIppUsb then
    Kind := 'ipp-usb'
  else
    Kind := 'legacy';
  Say(Format('%s printer on interface %d setting %d: %s', [Kind, FSetting.InterfaceNumber, FSetting.Setting,
    FDeviceId]));
  if ServiceChannel < 0 then
  begin
    Say('no print service to register with');
    Exit;
  end;
  FRegistered := SendPrintMessage(ServiceChannel, MakePrintMessage(PrintUsbRegister, 0,
    TextBytes(FDeviceId + #10 + Kind + #10 + string(PChar(@FUsbDescription.Location[0]))))) = ErrorNone;
  PostReads;
end;

procedure TUsbPrinterDriver.PostReads;
var
  Transfer: TUsbTransfer;
begin
  if (FSetting.BulkIn = 0) or FGone then
    Exit;
  while FReadsInFlight < ReadsPosted do
  begin
    Transfer := Default(TUsbTransfer);
    Transfer.Tag := TagRead;
    Transfer.Operation := DriverUsbBulkIn;
    Transfer.Endpoint := FSetting.BulkIn;
    Transfer.Length := ReadBytes;
    if not Submit(Transfer) then
      Exit;
    Inc(FReadsInFlight);
  end;
end;

procedure TUsbPrinterDriver.SendOutgoing;
var
  Transfer: TUsbTransfer;
  Piece: LongInt;
begin
  while (Length(FOutgoing) > 0) and (FWritesInFlight < WritesAtOnce) and not FGone do
  begin
    Piece := Length(FOutgoing);
    if Piece > WritePiece then
      Piece := WritePiece;
    Transfer := Default(TUsbTransfer);
    Transfer.Tag := TagWrite;
    Transfer.Operation := DriverUsbBulkOut;
    Transfer.Endpoint := FSetting.BulkOut;
    Transfer.Data := Copy(FOutgoing, 0, Piece);
    Transfer.Length := Piece;
    if not Submit(Transfer) then
      Exit;
    Delete(FOutgoing, 0, Piece);
    Inc(FWritesInFlight);
  end;
end;

procedure TUsbPrinterDriver.UsbCompleted(const Completion: TUsbCompletion);
var
  Message: TPrintMessage;
begin
  case Completion.Tag of
    TagSetInterface:
      begin
        if Completion.Status <> ErrorNone then
          Say(Format('selecting setting %d failed (%d)', [FSetting.Setting, Completion.Status]));
        Submit(UsbControlTransfer(TagDeviceId, UsbDirectionIn or UsbTypeClass or UsbRecipientInterface,
          PrinterRequestGetDeviceId, 0, (Word(FSetting.InterfaceNumber) shl 8) or FSetting.Setting, nil,
          DeviceIdBytes));
      end;
    TagDeviceId:
      begin
        if Completion.Status = ErrorNone then
          FDeviceId := DeviceIdText(Completion.Data, Completion.Moved);
        if FDeviceId = '' then
          FDeviceId := Format('MFG:Unknown;MDL:USB printer %.4x:%.4x;', [FUsbDescription.Vendor,
            FUsbDescription.Product]);
        Register;
      end;
    TagRead:
      begin
        Dec(FReadsInFlight);
        if Completion.Status = ErrorNone then
        begin
          FReadFailures := 0;
          if Completion.Moved > 0 then
          begin
            Inc(FBytesIn, Completion.Moved);
            if ServiceChannel >= 0 then
              SendPrintMessage(ServiceChannel, MakePrintMessage(PrintUsbData, 0,
                Copy(Completion.Data, 0, Completion.Moved)));
          end;
        end
        else if Completion.Status = ErrorNoDevice then
          FGone := True
        else
        begin
          Inc(FReadFailures);
          if FReadFailures >= ReadFailureLimit then
          begin
            Say(Format('bulk IN fails (%d): no more reads', [Completion.Status]));
            Exit;
          end;
        end;
        PostReads;
      end;
    TagWrite:
      begin
        Dec(FWritesInFlight);
        if Completion.Status = ErrorNone then
          Inc(FBytesOut, Completion.Moved)
        else
        begin
          if Completion.Status = ErrorNoDevice then
            FGone := True;
          { The stream is broken: the service hears it as an error. }
          FOutgoing := nil;
          if ServiceChannel >= 0 then
          begin
            Message := MakePrintMessage(PrintUsbData, 0, nil);
            Message.Header.Status := Completion.Status;
            SendPrintMessage(ServiceChannel, Message);
          end;
        end;
        SendOutgoing;
      end;
  end;
end;

procedure TUsbPrinterDriver.ServeService;
var
  Message: TPrintMessage;
  Status: LongInt;
begin
  if ServiceChannel < 0 then
    Exit;
  repeat
    Status := ReceivePrintMessage(ServiceChannel, 0, Message);
    if Status <> ErrorNone then
    begin
      if Status <> ErrorTimedOut then
      begin
        { The service went away: wait for none. }
        Say('the print service closed its channel');
        CloseHandle(ServiceChannel);
        ServiceChannel := -1;
      end;
      Exit;
    end;
    case Message.Header.Kind of
      PrintUsbData:
        if FStarted then
          FOutgoing := Concat(FOutgoing, Message.Payload);
      PrintUsbReset:
        FOutgoing := nil;
    end;
    SendOutgoing;
  until False;
end;

end.
