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
  The I2C device bus over its grant (DriverBusI2cDevice): transfers and
  SMBus transactions go through the grant's bus ring
  (ControlGrantOpenBusRing), one at a time, each waited for (the kernel
  carries an I2C operation out as it takes it); the GPIO lines, ACPI
  methods, notifications and power state are grant calls. The GPIO
  interrupt lines are the grant's interrupt resources (ConnectInterrupt).

  After the relay revoked the grant every call fails with ErrorNoDevice.
}
unit Driver.GrantI2cBus;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  DriverRings,
  Driver.Bus,
  Driver.GrantBus,
  Driver.I2cBus;

type
  TGrantI2cBus = class(TI2cDeviceBus)
  private
    FResources: TGrantBus;
    FSection: Int64;
    FSubmitEvent: Int64;
    FCompleteEvent: Int64;
    FBase: PByte;
    FSubmission: TDriverRingView;
    FCompletion: TDriverRingView;
    FNextId: QWord;
    FViolation: Boolean;
    function Grant: Int64;
    { One ring operation, waited for: its status, Moved bytes back at the
      slot's start. }
    function Carry(Operation: LongWord; Code: QWord; Value: Int64; var Data: TBytes; Length: LongWord;
      out Moved: LongWord): LongInt;
    function GpioAccess(Code: QWord; Index: LongWord; Output: Boolean; var Value: LongWord): LongInt;
    function Evaluate(const Method: string; const Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord;
      ArgumentKind: LongWord; ArgumentInteger: QWord; const Argument: TBytes; out Answer: TAcpiResult): LongInt;
  public
    constructor Create(AGrant: Int64);
    destructor Destroy; override;
    function Open: LongInt;
    function Describe(out Description: TAbiGrantDescription): LongInt; override;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt; override;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt; override;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; override;
    function DescribeI2c(out Description: TAbiGrantI2cDescription): LongInt; override;
    function ClaimAddresses(Count, Shift: LongWord; out Addresses: TI2cAddressList): LongInt; override;
    function Transfer(const WriteData: TBytes; ReadLength: LongWord; out ReadData: TBytes): LongInt; override;
    function Smbus(Protocol: LongWord; IsRead: Boolean; Command: Byte; var Data: TBytes): LongInt; override;
    function DescribeGpio(out Description: TAbiGrantGpioDescription): LongInt; override;
    function GpioRead(Index: LongWord; out Level: Boolean): LongInt; override;
    function GpioWrite(Index: LongWord; Level: Boolean): LongInt; override;
    function GpioDirection(Index: LongWord; Output, Level: Boolean): LongInt; override;
    function EvaluateMethod(const Method: string; ArgumentKind: LongWord; ArgumentInteger: QWord;
      const Argument: TBytes; out Answer: TAcpiResult): LongInt; override;
    function EvaluateDsm(const Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord; ArgumentKind: LongWord;
      ArgumentInteger: QWord; const Argument: TBytes; out Answer: TAcpiResult): LongInt; override;
    function ConnectNotify(out Interrupt: TDeviceInterrupt): LongInt; override;
    function TakeNotifications(out Values: TLongWordArray; out Lost: LongWord): LongInt; override;
    function SetPower(State: LongWord): LongInt; override;
    property Violation: Boolean read FViolation;
  end;

{ The data an SMBus transaction carries in and the room it needs back
  (Abi.Drivers.inc's layout). }
function SmbusBufferLength(Protocol: LongWord; IsRead: Boolean; WriteLength: LongWord): LongWord;

implementation

uses
  Sys.Kernel,
  Sys.Objects,
  Sys.Time;

const
  { A transfer the kernel has not answered in this long is given up on
    (the relay's deadline would restart the driver anyway). }
  TransferWaitMilliseconds = 2000;

function SmbusBufferLength(Protocol: LongWord; IsRead: Boolean; WriteLength: LongWord): LongWord;
begin
  case Protocol of
    DriverSmbusQuick: Result := 0;
    DriverSmbusByte, DriverSmbusByteData: Result := 1;
    DriverSmbusWordData, DriverSmbusProcessCall: Result := 2;
    DriverSmbusBlockProcessCall: Result := DriverSmbusBlockMaximum + 1;
  else
    if IsRead then
      Result := DriverSmbusBlockMaximum + 1
    else
      Result := WriteLength;
  end;
  if WriteLength > Result then
    Result := WriteLength;
end;

constructor TGrantI2cBus.Create(AGrant: Int64);
begin
  inherited Create;
  FResources := TGrantBus.Create(AGrant);
  FSection := -1;
  FSubmitEvent := -1;
  FCompleteEvent := -1;
end;

destructor TGrantI2cBus.Destroy;
begin
  if FBase <> nil then
    UnmapSection(FBase);
  if FSection >= 0 then
    CloseHandle(FSection);
  if FSubmitEvent >= 0 then
    CloseHandle(FSubmitEvent);
  if FCompleteEvent >= 0 then
    CloseHandle(FCompleteEvent);
  FResources.Free;
  inherited Destroy;
end;

function TGrantI2cBus.Grant: Int64;
begin
  Result := FResources.Grant;
end;

function TGrantI2cBus.Open: LongInt;
var
  Ring: TAbiGrantUsbRing;
begin
  if FBase <> nil then
    Exit(ErrorNone);
  Ring := Default(TAbiGrantUsbRing);
  Ring.Size := SizeOf(Ring);
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantOpenBusRing, @Ring, SizeOf(Ring),
    ControlDataIn or ControlDataOut));
  if Result <> ErrorNone then
    Exit;
  FSection := Ring.Section;
  FSubmitEvent := Ring.SubmitEvent;
  FCompleteEvent := Ring.CompleteEvent;
  if (Ring.SectionBytes <> DriverRingSectionBytes) or (Ring.EntryCount <> DriverRingEntries) then
    Exit(ErrorInvalidArgument);
  FBase := MapSection(FSection, 0, DriverRingSectionBytes);
  if FBase = nil then
    Exit(ErrorOutOfMemory);
  if not RingHeaderIsValid(FBase, DriverRingSectionBytes) then
    Exit(ErrorInvalidArgument);
  ViewSubmissionRing(FBase, FSubmission);
  ViewCompletionRing(FBase, FCompletion);
end;

function TGrantI2cBus.Describe(out Description: TAbiGrantDescription): LongInt;
begin
  Result := FResources.Describe(Description);
end;

function TGrantI2cBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Value := 0;
  Result := ErrorUnsupported;
end;

function TGrantI2cBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
begin
  Result := ErrorUnsupported;
end;

function TGrantI2cBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
begin
  Result := FResources.ConnectInterrupt(Index, Interrupt);
end;

function TGrantI2cBus.Carry(Operation: LongWord; Code: QWord; Value: Int64; var Data: TBytes; Length: LongWord;
  out Moved: LongWord): LongInt;
var
  Entry: TAbiDriverRingEntry;
  Answer: TAbiDriverRingEntry;
  Outcome: TRingTake;
  GiveUp: QWord;
  Copied: LongWord;
begin
  Moved := 0;
  if FBase = nil then
    Exit(ErrorNoDevice);
  if Length > DriverI2cTransferMaximum then
    Exit(ErrorInvalidArgument);
  Inc(FNextId);
  Entry := Default(TAbiDriverRingEntry);
  Entry.RequestId := FNextId;
  Entry.Operation := Operation;
  Entry.Code := Code;
  Entry.Value := Value;
  Entry.BufferOffset := 0;
  Entry.BufferLength := Length;
  Entry.Deadline := UptimeMilliseconds + TransferWaitMilliseconds;
  Copied := System.Length(Data);
  if Copied > Length then
    Copied := Length;
  if Copied > 0 then
    Move(Data[0], FBase[DriverRingPoolOffset], Copied);
  if PutEntry(FSubmission, Entry) <> RingPut then
    Exit(ErrorBusy);
  if ConsumerWantsSignal(FSubmission) then
    SetEvent(FSubmitEvent);
  GiveUp := UptimeMilliseconds + TransferWaitMilliseconds;
  repeat
    Outcome := TakeEntry(FCompletion, Answer);
    if Outcome = RingViolation then
    begin
      FViolation := True;
      Exit(ErrorIo);
    end;
    if Outcome = RingTaken then
    begin
      if Answer.RequestId <> Entry.RequestId then
      begin
        { An answer to an operation given up on, or none of ours. }
        if Answer.RequestId > Entry.RequestId then
          FViolation := True;
        Continue;
      end;
      Result := Answer.Status;
      if (Result = ErrorNone) and (Answer.Value > 0) and (Answer.Value <= Length) then
      begin
        Moved := LongWord(Answer.Value);
        SetLength(Data, Moved);
        Move(FBase[DriverRingPoolOffset], Data[0], Moved);
      end;
      Exit;
    end;
    if UptimeMilliseconds >= GiveUp then
      Exit(ErrorTimedOut);
    if DriverRings.PrepareToSleep(FCompletion) then
      WaitForHandles([FCompleteEvent], 20);
    CancelSleep(FCompletion);
  until False;
end;

function TGrantI2cBus.DescribeI2c(out Description: TAbiGrantI2cDescription): LongInt;
begin
  Description := Default(TAbiGrantI2cDescription);
  Description.Size := SizeOf(Description);
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantI2cDescribe, @Description, SizeOf(Description),
    ControlDataIn or ControlDataOut));
end;

function TGrantI2cBus.ClaimAddresses(Count, Shift: LongWord; out Addresses: TI2cAddressList): LongInt;
var
  Request: TAbiGrantI2cAddresses;
  Index: LongWord;
begin
  Addresses := nil;
  Request := Default(TAbiGrantI2cAddresses);
  Request.Size := SizeOf(Request);
  Request.Count := Count;
  Request.Shift := Shift;
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantI2cClaimAddresses, @Request, SizeOf(Request),
    ControlDataIn or ControlDataOut));
  if Result <> ErrorNone then
    Exit;
  SetLength(Addresses, Request.Count);
  for Index := 1 to Request.Count do
    Addresses[Index - 1] := Request.Addresses[Index - 1];
end;

function AddressCode(Index: LongWord): QWord;
begin
  Result := QWord(Index shl DriverI2cAddressIndexShift) and DriverI2cAddressIndexMask;
end;

function TGrantI2cBus.Transfer(const WriteData: TBytes; ReadLength: LongWord; out ReadData: TBytes): LongInt;
var
  Data: TBytes;
  Moved: LongWord;
  Total: LongWord;
begin
  ReadData := nil;
  Data := Copy(WriteData);
  Total := LongWord(Length(WriteData)) + ReadLength;
  if Total = 0 then
    Exit(ErrorInvalidArgument);
  Result := Carry(DriverI2cTransfer, AddressCode(FAddressIndex), Length(WriteData), Data, Total, Moved);
  if (Result = ErrorNone) and (ReadLength > 0) then
  begin
    if Moved <> ReadLength then
      Exit(ErrorIo);
    ReadData := Data;
  end;
end;

function TGrantI2cBus.Smbus(Protocol: LongWord; IsRead: Boolean; Command: Byte; var Data: TBytes): LongInt;
var
  Code: QWord;
  Moved: LongWord;
  Buffer: TBytes;
begin
  Code := (Protocol and $FF) or (QWord(Command) shl 16) or AddressCode(FAddressIndex);
  if IsRead then
    Code := Code or DriverSmbusRead;
  Buffer := Copy(Data);
  Result := Carry(DriverI2cSmbus, Code, 0, Buffer, SmbusBufferLength(Protocol, IsRead, Length(Data)), Moved);
  if Result <> ErrorNone then
    Exit;
  if Moved > 0 then
    Data := Buffer
  else if IsRead then
    Data := nil;
end;

function TGrantI2cBus.DescribeGpio(out Description: TAbiGrantGpioDescription): LongInt;
begin
  Description := Default(TAbiGrantGpioDescription);
  Description.Size := SizeOf(Description);
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantGpioDescribe, @Description, SizeOf(Description),
    ControlDataIn or ControlDataOut));
end;

function TGrantI2cBus.GpioAccess(Code: QWord; Index: LongWord; Output: Boolean; var Value: LongWord): LongInt;
var
  Access: TAbiGrantGpioAccess;
begin
  Access := Default(TAbiGrantGpioAccess);
  Access.Size := SizeOf(Access);
  Access.Index := Index;
  Access.Output := Ord(Output);
  Access.Value := Value;
  Result := StatusOf(KernelControlHandleWithData(Grant, Code, @Access, SizeOf(Access), ControlDataIn or ControlDataOut));
  Value := Access.Value;
end;

function TGrantI2cBus.GpioRead(Index: LongWord; out Level: Boolean): LongInt;
var
  Value: LongWord;
begin
  Value := 0;
  Result := GpioAccess(ControlGrantGpioRead, Index, False, Value);
  Level := Value <> 0;
end;

function TGrantI2cBus.GpioWrite(Index: LongWord; Level: Boolean): LongInt;
var
  Value: LongWord;
begin
  Value := Ord(Level);
  Result := GpioAccess(ControlGrantGpioWrite, Index, True, Value);
end;

function TGrantI2cBus.GpioDirection(Index: LongWord; Output, Level: Boolean): LongInt;
var
  Value: LongWord;
begin
  Value := Ord(Level);
  Result := GpioAccess(ControlGrantGpioDirection, Index, Output, Value);
end;

function TGrantI2cBus.Evaluate(const Method: string; const Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord;
  ArgumentKind: LongWord; ArgumentInteger: QWord; const Argument: TBytes; out Answer: TAcpiResult): LongInt;
var
  Buffer: TBytes;
  Request: ^TAbiGrantAcpiEvaluate;
  Index: LongInt;
  Room: LongWord;
begin
  Answer := Default(TAcpiResult);
  if (Length(Method) <> 4) or (Length(Argument) > GrantAcpiArgumentMaximum) then
    Exit(ErrorInvalidArgument);
  Room := GrantAcpiResultMaximum;
  if LongWord(Length(Argument)) > Room then
    Room := Length(Argument);
  SetLength(Buffer, SizeOf(TAbiGrantAcpiEvaluate) + Room);
  FillChar(Buffer[0], Length(Buffer), 0);
  Request := @Buffer[0];
  Request^.Size := SizeOf(TAbiGrantAcpiEvaluate);
  for Index := 0 to 3 do
    Request^.Method[Index] := Method[Index + 1];
  Move(Uuid[0], Request^.Uuid[0], 16);
  Request^.Revision := Revision;
  Request^.FunctionIndex := FunctionIndex;
  Request^.ArgumentKind := ArgumentKind;
  Request^.ArgumentLength := Length(Argument);
  Request^.ArgumentInteger := ArgumentInteger;
  if Length(Argument) > 0 then
    Move(Argument[0], Buffer[SizeOf(TAbiGrantAcpiEvaluate)], Length(Argument));
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantAcpiEvaluate, @Buffer[0], Length(Buffer),
    ControlDataIn or ControlDataOut));
  if Result <> ErrorNone then
    Exit;
  Answer.Kind := Request^.ResultKind;
  Answer.Integer := Request^.ResultInteger;
  if (Request^.ResultLength > 0) and (Request^.ResultLength <= Room) then
    Answer.Data := Copy(Buffer, SizeOf(TAbiGrantAcpiEvaluate), Request^.ResultLength);
end;

function TGrantI2cBus.EvaluateMethod(const Method: string; ArgumentKind: LongWord; ArgumentInteger: QWord;
  const Argument: TBytes; out Answer: TAcpiResult): LongInt;
var
  NoUuid: TAcpiUuid;
begin
  FillChar(NoUuid, SizeOf(NoUuid), 0);
  Result := Evaluate(Method, NoUuid, 0, 0, ArgumentKind, ArgumentInteger, Argument, Answer);
end;

function TGrantI2cBus.EvaluateDsm(const Uuid: TAcpiUuid; Revision, FunctionIndex: LongWord; ArgumentKind: LongWord;
  ArgumentInteger: QWord; const Argument: TBytes; out Answer: TAcpiResult): LongInt;
begin
  Result := Evaluate('_DSM', Uuid, Revision, FunctionIndex, ArgumentKind, ArgumentInteger, Argument, Answer);
end;

function TGrantI2cBus.ConnectNotify(out Interrupt: TDeviceInterrupt): LongInt;
var
  Connection: TAbiGrantInterrupt;
  Handle: Int64;
begin
  Interrupt := nil;
  Connection := Default(TAbiGrantInterrupt);
  Connection.Size := SizeOf(Connection);
  Handle := KernelControlHandleWithData(Grant, ControlGrantAcpiConnectNotify, @Connection, SizeOf(Connection),
    ControlDataIn);
  Result := StatusOf(Handle);
  if Result = ErrorNone then
    Interrupt := TGrantInterrupt.Create(Handle, High(LongWord));
end;

function TGrantI2cBus.TakeNotifications(out Values: TLongWordArray; out Lost: LongWord): LongInt;
var
  Notifications: TAbiGrantAcpiNotifications;
  Index: LongInt;
begin
  Values := nil;
  Lost := 0;
  Notifications := Default(TAbiGrantAcpiNotifications);
  Notifications.Size := SizeOf(Notifications);
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantAcpiTakeNotifications, @Notifications,
    SizeOf(Notifications), ControlDataIn or ControlDataOut));
  if Result <> ErrorNone then
    Exit;
  if Notifications.Count > GrantAcpiMaximumNotifications then
    Notifications.Count := GrantAcpiMaximumNotifications;
  SetLength(Values, Notifications.Count);
  for Index := 0 to LongInt(Notifications.Count) - 1 do
    Values[Index] := Notifications.Values[Index];
  Lost := Notifications.Lost;
end;

function TGrantI2cBus.SetPower(State: LongWord): LongInt;
var
  Power: TAbiGrantPower;
begin
  Power := Default(TAbiGrantPower);
  Power.Size := SizeOf(Power);
  Power.State := State;
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantSetPower, @Power, SizeOf(Power), ControlDataIn));
end;

end.
