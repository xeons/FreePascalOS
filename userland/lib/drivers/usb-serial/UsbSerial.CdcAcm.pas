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
  A CDC ACM device (USB class 02h, subclass 02h: modems, development
  boards, microcontrollers' USB serial), from the USB CDC 1.2 and PSTN
  1.2 specifications; Linux's drivers/usb/class/cdc-acm.c was read for
  how devices behave.

  The grant is the communications interface (its interrupt IN endpoint
  carries the notifications); the data interface the union functional
  descriptor names was claimed with it (Relay.UsbDevices), and its bulk
  endpoints are found in the configuration descriptor. Class requests
  to the communications interface: SET_LINE_CODING (20h: the rate, stop
  bits, parity, data bits in 7 bytes), SET_CONTROL_LINE_STATE (22h: DTR
  bit 0, RTS bit 1), SEND_BREAK (23h: FFFFh on, 0 off). SERIAL_STATE
  notifications (20h) bring DCD, DSR, break, ring and the line errors.
  The ACM functional descriptor's capabilities say whether the device
  has line coding and break; ACM has no RTS/CTS of its own.
}
unit UsbSerial.CdcAcm;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Driver.UsbBus,
  UsbSerial.Chip;

const
  CdcSetLineCoding = $20;
  CdcSetControlLineState = $22;
  CdcSendBreak = $23;
  CdcNotificationSerialState = $20;

  CdcAcmCapabilityLineCoding = $02;
  CdcAcmCapabilityBreak = $04;

  CdcStateCarrier = $01;
  CdcStateDsr = $02;
  CdcStateBreak = $04;
  CdcStateRing = $08;
  CdcStateFraming = $10;
  CdcStateParity = $20;
  CdcStateOverrun = $40;

type
  TCdcFunction = record
    ControlInterface: Byte;
    DataInterface: Byte;
    HasData: Boolean;
    AcmCapabilities: Byte;
    BulkIn: TAbiGrantUsbEndpoint;
    BulkOut: TAbiGrantUsbEndpoint;
    HasBulkIn, HasBulkOut: Boolean;
  end;

{ The function of ControlInterface in a configuration descriptor. }
function ParseCdcFunction(const Configuration: TBytes; ControlInterface: Byte; out Found: TCdcFunction): Boolean;
function CdcLineCoding(const Settings: TSerialLineSettings): TBytes;

type
  TCdcAcmChip = class(TSerialChip)
  private
    FFunction: TCdcFunction;
  public
    function FindEndpoints(Bus: TUsbDeviceBus): Boolean; override;
    function SerialKind: LongWord; override;
    function ChipName: string; override;
    function Capabilities: LongWord; override;
    function MaximumBaud: LongWord; override;
    procedure Close(Plan: TControlPlan); override;
    function Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt; override;
    procedure SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan); override;
    function SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt; override;
    function TakeInterrupt(const Data: TBytes; Moved: LongWord): Boolean; override;
    function InterruptReadBytes: LongWord; override;
    property CdcFunction: TCdcFunction read FFunction;
  end;

implementation

const
  DescriptorInterface = $04;
  DescriptorEndpoint = $05;
  DescriptorClassInterface = $24;
  SubtypeAcm = $02;
  SubtypeUnion = $06;
  ClassData = $0A;

function ParseCdcFunction(const Configuration: TBytes; ControlInterface: Byte; out Found: TCdcFunction): Boolean;
var
  Offset, DescriptorLength: LongInt;
  Current: LongInt;
  CurrentSetting: Byte;
  NextDataInterface: LongInt;
  Endpoint: TAbiGrantUsbEndpoint;
begin
  Found := Default(TCdcFunction);
  Found.ControlInterface := ControlInterface;
  Current := -1;
  CurrentSetting := 0;
  NextDataInterface := -1;
  Offset := 0;
  { First the union (or the data interface after the control one). }
  while Offset + 2 <= Length(Configuration) do
  begin
    DescriptorLength := Configuration[Offset];
    if (DescriptorLength < 2) or (Offset + DescriptorLength > Length(Configuration)) then
      Break;
    case Configuration[Offset + 1] of
      DescriptorInterface:
        if DescriptorLength >= 9 then
        begin
          Current := Configuration[Offset + 2];
          if (Current > ControlInterface) and (NextDataInterface < 0) and (Configuration[Offset + 5] = ClassData) then
            NextDataInterface := Current;
        end;
      DescriptorClassInterface:
        if (Current = ControlInterface) and (DescriptorLength >= 4) then
          case Configuration[Offset + 2] of
            SubtypeAcm: Found.AcmCapabilities := Configuration[Offset + 3];
            SubtypeUnion:
              if (DescriptorLength >= 5) and (Configuration[Offset + 3] = ControlInterface) and not Found.HasData then
              begin
                Found.DataInterface := Configuration[Offset + 4];
                Found.HasData := True;
              end;
          end;
    end;
    Inc(Offset, DescriptorLength);
  end;
  if not Found.HasData and (NextDataInterface >= 0) then
  begin
    Found.DataInterface := Byte(NextDataInterface);
    Found.HasData := True;
  end;
  if not Found.HasData then
    Exit(False);
  { Then the data interface's bulk endpoints (the first setting with
    them). }
  Offset := 0;
  Current := -1;
  while Offset + 2 <= Length(Configuration) do
  begin
    DescriptorLength := Configuration[Offset];
    if (DescriptorLength < 2) or (Offset + DescriptorLength > Length(Configuration)) then
      Break;
    case Configuration[Offset + 1] of
      DescriptorInterface:
        if DescriptorLength >= 9 then
        begin
          Current := Configuration[Offset + 2];
          CurrentSetting := Configuration[Offset + 3];
        end;
      DescriptorEndpoint:
        if (Current = Found.DataInterface) and (DescriptorLength >= 7) and ((Configuration[Offset + 3] and 3) = 2) and
           ((CurrentSetting = 0) or not (Found.HasBulkIn and Found.HasBulkOut)) then
        begin
          Endpoint := Default(TAbiGrantUsbEndpoint);
          Endpoint.Address := Configuration[Offset + 2];
          Endpoint.Attributes := Configuration[Offset + 3];
          Endpoint.MaximumPacket := Word(Configuration[Offset + 4] or (Configuration[Offset + 5] shl 8)) and $7FF;
          Endpoint.Interval := Configuration[Offset + 6];
          if ((Endpoint.Address and $80) <> 0) and not Found.HasBulkIn then
          begin
            Found.BulkIn := Endpoint;
            Found.HasBulkIn := True;
          end
          else if ((Endpoint.Address and $80) = 0) and not Found.HasBulkOut then
          begin
            Found.BulkOut := Endpoint;
            Found.HasBulkOut := True;
          end;
        end;
    end;
    Inc(Offset, DescriptorLength);
  end;
  Result := Found.HasBulkIn and Found.HasBulkOut;
end;

function CdcLineCoding(const Settings: TSerialLineSettings): TBytes;
begin
  Result := nil;
  SetLength(Result, 7);
  Move(LittleEndian32(Settings.BaudRate)[0], Result[0], 4);
  { bCharFormat: 0 one, 1 one and a half, 2 two (SerialStopBits*);
    bParityType: SerialParity*'s values. }
  Result[4] := Settings.StopBits;
  Result[5] := Settings.Parity;
  Result[6] := Settings.DataBits;
end;

function TCdcAcmChip.FindEndpoints(Bus: TUsbDeviceBus): Boolean;
var
  Configuration: TBytes;
begin
  FHasInterruptIn := FindUsbEndpoint(FDescription, UsbTransferInterrupt, True, FInterruptIn);
  Result := (Bus.ReadConfiguration(Configuration) = ErrorNone) and
    ParseCdcFunction(Configuration, FInterfaceNumber, FFunction);
  if Result then
  begin
    FBulkIn := FFunction.BulkIn;
    FBulkOut := FFunction.BulkOut;
  end;
end;

function TCdcAcmChip.SerialKind: LongWord;
begin
  Result := SerialKindUsbCdcAcm;
end;

function TCdcAcmChip.ChipName: string;
begin
  Result := Format('CDC ACM %.4x:%.4x', [FDescription.Vendor, FDescription.Product]);
end;

function TCdcAcmChip.Capabilities: LongWord;
begin
  Result := SerialCapabilitySetSpeed or SerialCapabilityModemLines;
end;

function TCdcAcmChip.MaximumBaud: LongWord;
begin
  Result := 0;
end;

procedure TCdcAcmChip.Close(Plan: TControlPlan);
begin
  Plan.Add(Control(ClassOutToInterface, CdcSetControlLineState, 0, FInterfaceNumber), 0, True);
end;

function TCdcAcmChip.Configure(const Settings: TSerialLineSettings; Plan: TControlPlan): LongInt;
begin
  if Settings.FlowControl <> SerialFlowNone then
    Exit(ErrorUnsupported);
  Plan.Add(ControlOut(ClassOutToInterface, CdcSetLineCoding, 0, FInterfaceNumber, CdcLineCoding(Settings)));
  Result := ErrorNone;
end;

procedure TCdcAcmChip.SetModemLines(Dtr, Rts: Boolean; Plan: TControlPlan);
begin
  Plan.Add(Control(ClassOutToInterface, CdcSetControlLineState, Ord(Dtr) or (Ord(Rts) shl 1), FInterfaceNumber));
end;

function TCdcAcmChip.SetBreak(Enabled: Boolean; Plan: TControlPlan): LongInt;
var
  Value: Word;
begin
  if (FFunction.AcmCapabilities and CdcAcmCapabilityBreak) = 0 then
    Exit(ErrorUnsupported);
  if Enabled then
    Value := $FFFF
  else
    Value := 0;
  Plan.Add(Control(ClassOutToInterface, CdcSendBreak, Value, FInterfaceNumber));
  Result := ErrorNone;
end;

{ A notification (10 bytes for SERIAL_STATE) is longer than an 8-byte
  endpoint's packet: a read takes up to 64, ended by the short packet. }
function TCdcAcmChip.InterruptReadBytes: LongWord;
begin
  Result := 64;
end;

function TCdcAcmChip.TakeInterrupt(const Data: TBytes; Moved: LongWord): Boolean;
var
  State: Word;
  Before: TSerialLineStatus;
begin
  Result := False;
  { The notification's header (8 bytes), then its 2 bytes. }
  if (Moved < 10) or (Data[1] <> CdcNotificationSerialState) then
    Exit;
  Before := FStatus;
  State := Word(Data[8] or (Data[9] shl 8));
  FStatus.ModemInputs := 0;
  if (State and CdcStateCarrier) <> 0 then
    FStatus.ModemInputs := FStatus.ModemInputs or SerialModemCarrier;
  if (State and CdcStateDsr) <> 0 then
    FStatus.ModemInputs := FStatus.ModemInputs or SerialModemDsr;
  if (State and CdcStateRing) <> 0 then
    FStatus.ModemInputs := FStatus.ModemInputs or SerialModemRing;
  if (State and CdcStateBreak) <> 0 then
    FStatus.Errors := FStatus.Errors or SerialErrorBreak;
  if (State and CdcStateFraming) <> 0 then
    FStatus.Errors := FStatus.Errors or SerialErrorFraming;
  if (State and CdcStateParity) <> 0 then
    FStatus.Errors := FStatus.Errors or SerialErrorParity;
  if (State and CdcStateOverrun) <> 0 then
    FStatus.Errors := FStatus.Errors or SerialErrorOverrun;
  Result := (FStatus.ModemInputs <> Before.ModemInputs) or (FStatus.Errors <> Before.Errors);
end;

end.
