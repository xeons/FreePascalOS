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
  What the usb-serial driver asks of an adapter's chip (UsbSerial.Ftdi,
  UsbSerial.Cp210x, UsbSerial.Ch34x, UsbSerial.CdcAcm): each operation
  of the serial port class (open, settings, modem outputs, break,
  purge) becomes a plan of control transfers, carried out one after
  the other by UsbSerial.Driver. A step whose answer the chip wants
  (Answer <> 0: a part number, a register to change one bit of) goes to
  Learn, which may fill in or add the steps after it. A step that may
  fail (MayFail: a feature probed) does not fail its plan.

  The chip also reads what the adapter sends: the line's bytes on the
  bulk IN endpoint (with status bytes in them on some chips), modem
  inputs and line errors on an interrupt endpoint or by polling.
}
unit UsbSerial.Chip;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Driver.UsbBus;

const
  { bmRequestType: vendor and class, to the device or the interface. }
  VendorOutToDevice = $40;
  VendorInFromDevice = $C0;
  VendorOutToInterface = $41;
  VendorInFromInterface = $C1;
  ClassOutToInterface = $21;

type
  TControlStep = record
    Transfer: TUsbTransfer;
    Answer: LongWord;
    MayFail: Boolean;
  end;

  TControlPlan = class
  public
    Steps: array of TControlStep;
    procedure Add(const Transfer: TUsbTransfer; Answer: LongWord = 0; MayFail: Boolean = False);
    function Count: LongInt;
  end;

  { What the adapter said about the line. }
  TSerialLineStatus = record
    { SerialModemCts, SerialModemDsr, SerialModemRing, SerialModemCarrier. }
    ModemInputs: LongWord;
    { SerialError*, since the last status taken. }
    Errors: LongWord;
    TransmitterEmpty: Boolean;
  end;

  TSerialChip = class
  protected
    FDescription: TAbiGrantUsbDescription;
    FInterfaceNumber: Byte;
    FStatus: TSerialLineStatus;
    FBulkIn: TAbiGrantUsbEndpoint;
    FBulkOut: TAbiGrantUsbEndpoint;
    FInterruptIn: TAbiGrantUsbEndpoint;
    FHasInterruptIn: Boolean;
    function Control(RequestType, Request: Byte; Value, Index: Word): TUsbTransfer;
    function ControlIn(RequestType, Request: Byte; Value, Index, Length: Word): TUsbTransfer;
    function ControlOut(RequestType, Request: Byte; Value, Index: Word; const Data: TBytes): TUsbTransfer;
  public
    constructor Create(const Description: TAbiGrantUsbDescription); virtual;
    { The endpoints, from the grant's description (CDC ACM: from the
      configuration's data interface). False: the adapter lacks one. }
    function FindEndpoints(Bus: TUsbDeviceBus): Boolean; virtual;
    function SerialKind: LongWord; virtual; abstract;
    function ChipName: string; virtual; abstract;
    { SerialCapability*: by default speed, modem lines, RTS/CTS. }
    function Capabilities: LongWord; virtual;
    { 0: not known. }
    function MaximumBaud: LongWord; virtual; abstract;
    procedure Probe(Plan: TControlPlan); virtual;
    procedure Learn(Answer: LongWord; const Data: TBytes; Failed: Boolean; Plan: TControlPlan); virtual;
    procedure Open(Plan: TControlPlan); virtual;
    procedure Close(Plan: TControlPlan); virtual;
    { ErrorUnsupported for what the chip cannot do (Plan untouched). }
    function Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt; virtual; abstract;
    procedure SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan); virtual; abstract;
    function SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt; virtual; abstract;
    procedure Purge(Receive, Transmit: Boolean; Plan: TControlPlan); virtual;
    { A bulk IN read's bytes: the line's bytes appended to Payload;
      True if the status changed (Status then the new one). }
    function TakeBulkIn(const Data: TBytes; Moved: LongWord; var Payload: TBytes): Boolean; virtual;
    { An interrupt IN read's bytes: True if the status changed. }
    function TakeInterrupt(const Data: TBytes; Moved: LongWord): Boolean; virtual;
    { A poll of the modem inputs (chips without a notification), or
      False; and its answer: True if the status changed. }
    function PollStep(out Transfer: TUsbTransfer): Boolean; virtual;
    function TakePoll(const Data: TBytes): Boolean; virtual;
    { The bytes for the bulk OUT endpoint of a piece of the line's
      (most chips: the same); the most a piece may have. }
    function FrameOut(const Data: TBytes): TBytes; virtual;
    function OutPieceBytes: LongWord; virtual;
    { An interrupt IN read's length: by default the endpoint's packet. }
    function InterruptReadBytes: LongWord; virtual;
    { The errors are handed out once. }
    function TakeStatus: TSerialLineStatus;
    property Status: TSerialLineStatus read FStatus;
    property BulkIn: TAbiGrantUsbEndpoint read FBulkIn;
    property BulkOut: TAbiGrantUsbEndpoint read FBulkOut;
    property InterruptIn: TAbiGrantUsbEndpoint read FInterruptIn;
    property HasInterruptIn: Boolean read FHasInterruptIn;
  end;

  TSerialChipClass = class of TSerialChip;

function LittleEndian32(Value: LongWord): TBytes;

implementation

procedure TControlPlan.Add(const Transfer: TUsbTransfer; Answer: LongWord; MayFail: Boolean);
begin
  SetLength(Steps, Length(Steps) + 1);
  Steps[High(Steps)].Transfer := Transfer;
  Steps[High(Steps)].Answer := Answer;
  Steps[High(Steps)].MayFail := MayFail;
end;

function TControlPlan.Count: LongInt;
begin
  Result := Length(Steps);
end;

function LittleEndian32(Value: LongWord): TBytes;
begin
  Result := nil;
  SetLength(Result, 4);
  Result[0] := Byte(Value);
  Result[1] := Byte(Value shr 8);
  Result[2] := Byte(Value shr 16);
  Result[3] := Byte(Value shr 24);
end;

constructor TSerialChip.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create;
  FDescription := Description;
  FInterfaceNumber := Description.InterfaceNumber;
end;

function TSerialChip.Control(RequestType, Request: Byte; Value, Index: Word): TUsbTransfer;
begin
  Result := UsbControlTransfer(0, RequestType, Request, Value, Index, nil, 0);
end;

function TSerialChip.ControlIn(RequestType, Request: Byte; Value, Index, Length: Word): TUsbTransfer;
begin
  Result := UsbControlTransfer(0, RequestType, Request, Value, Index, nil, Length);
end;

function TSerialChip.ControlOut(RequestType, Request: Byte; Value, Index: Word; const Data: TBytes): TUsbTransfer;
begin
  Result := UsbControlTransfer(0, RequestType, Request, Value, Index, Data, Length(Data));
end;

function TSerialChip.FindEndpoints(Bus: TUsbDeviceBus): Boolean;
begin
  FHasInterruptIn := FindUsbEndpoint(FDescription, UsbTransferInterrupt, True, FInterruptIn);
  Result := FindUsbEndpoint(FDescription, UsbTransferBulk, True, FBulkIn) and
    FindUsbEndpoint(FDescription, UsbTransferBulk, False, FBulkOut);
end;

function TSerialChip.Capabilities: LongWord;
begin
  Result := SerialCapabilitySetSpeed or SerialCapabilityModemLines or SerialCapabilityFlowControl;
end;

procedure TSerialChip.Probe(Plan: TControlPlan);
begin
end;

procedure TSerialChip.Learn(Answer: LongWord; const Data: TBytes; Failed: Boolean; Plan: TControlPlan);
begin
end;

procedure TSerialChip.Open(Plan: TControlPlan);
begin
end;

procedure TSerialChip.Close(Plan: TControlPlan);
begin
end;

procedure TSerialChip.Purge(Receive, Transmit: Boolean; Plan: TControlPlan);
begin
end;

function TSerialChip.TakeBulkIn(const Data: TBytes; Moved: LongWord; var Payload: TBytes): Boolean;
var
  Start: LongInt;
begin
  Result := False;
  if Moved = 0 then
    Exit;
  Start := Length(Payload);
  SetLength(Payload, Start + LongInt(Moved));
  Move(Data[0], Payload[Start], Moved);
end;

function TSerialChip.TakeInterrupt(const Data: TBytes; Moved: LongWord): Boolean;
begin
  Result := False;
end;

function TSerialChip.PollStep(out Transfer: TUsbTransfer): Boolean;
begin
  Transfer := Default(TUsbTransfer);
  Result := False;
end;

function TSerialChip.TakePoll(const Data: TBytes): Boolean;
begin
  Result := False;
end;

function TSerialChip.FrameOut(const Data: TBytes): TBytes;
begin
  Result := Data;
end;

function TSerialChip.OutPieceBytes: LongWord;
begin
  Result := UsbMaximumTransfer;
end;

function TSerialChip.InterruptReadBytes: LongWord;
begin
  Result := FInterruptIn.MaximumPacket;
end;

function TSerialChip.TakeStatus: TSerialLineStatus;
begin
  Result := FStatus;
  FStatus.Errors := 0;
end;

end.
