{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The serial unit (rtl-extra) for FreePascalOS: Free Pascal's serial
    port calls on the system's serial ports (/dev/serial1, ...; the
    kernel's serial port controls, as Sys.SerialPorts uses them). A
    TSerialHandle is the port's handle; SerOpen gives -1 when the port
    cannot be opened. Part of the FreePascalOS patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

unit Serial;

{$mode objfpc}

interface

type
  TSerialHandle = LongInt;

  TParityType = (NoneParity, OddParity, EvenParity);

  TSerialFlags = set of (RtsCtsFlowControl);

  { The port's settings, kept by SerSaveState. }
  TSerialState = record
    LineState: LongWord;
    Settings: QWord;
  end;

{ Opens a serial port by its device name (/dev/serial1, or serial1);
  -1 if it could not be opened. }
function SerOpen(const DeviceName: String): TSerialHandle;
procedure SerClose(Handle: TSerialHandle);
procedure SerFlush(Handle: TSerialHandle); deprecated;
procedure SerSync(Handle: TSerialHandle);
{ Waits until everything written has been sent. }
procedure SerDrain(Handle: TSerialHandle);
procedure SerFlushInput(Handle: TSerialHandle);
procedure SerFlushOutput(Handle: TSerialHandle);
function SerRead(Handle: TSerialHandle; var Buffer; Count: LongInt): LongInt;
function SerWrite(Handle: TSerialHandle; Const Buffer; Count: LongInt): LongInt;
procedure SerSetParams(Handle: TSerialHandle; BitsPerSec: LongInt;
  ByteSize: Integer; Parity: TParityType; StopBits: Integer;
  Flags: TSerialFlags);
function SerSaveState(Handle: TSerialHandle): TSerialState;
procedure SerRestoreState(Handle: TSerialHandle; State: TSerialState);
procedure SerSetDTR(Handle: TSerialHandle; State: Boolean);
procedure SerSetRTS(Handle: TSerialHandle; State: Boolean);
function SerGetCTS(Handle: TSerialHandle): Boolean;
function SerGetDSR(Handle: TSerialHandle): Boolean;
function SerGetCD(Handle: TSerialHandle): Boolean;
function SerGetRI(Handle: TSerialHandle): Boolean;
{ A break of mSec milliseconds (250 for zero or less); with sync, what
  waits to be sent goes first and the break is sent before returning. }
procedure SerBreak(Handle: TSerialHandle; mSec: LongInt=0; sync: boolean= true);

type
  TSerialIdle = procedure(h: TSerialHandle);

{ Called while SerReadTimeout waits, so a program's main thread can keep
  its windows going. }
var
  SerialIdle: TSerialIdle = nil;

{ Reads one byte at most, waiting up to mSec for it. }
function SerReadTimeout(Handle: TSerialHandle; var Buffer; mSec: LongInt): LongInt;
{ Reads up to count bytes, as many as come within mSec. }
function SerReadTimeout(Handle: TSerialHandle; var Buffer: array of byte; count, mSec: LongInt): LongInt;

implementation

uses
  SysUtils, Abi.SystemCalls, Sys.Kernel, Sys.Objects, Sys.SerialPorts, SerialLineSettings;

const
  DefaultBreakMilliseconds = 250;

function Control(Handle: TSerialHandle; Request: LongWord; Argument: QWord): Int64;
begin
  Result := KernelControlHandle(Handle, Request, Argument);
end;

function SerOpen(const DeviceName: String): TSerialHandle;
var
  Opened: Int64;
begin
  Opened := KernelOpen(PChar(SerialPortPath(DeviceName)), OpenRead or OpenWrite);
  if Opened < 0 then
    Result := -1
  else
    Result := TSerialHandle(Opened);
end;

procedure SerClose(Handle: TSerialHandle);
begin
  KernelClose(Handle);
end;

procedure SerFlush(Handle: TSerialHandle);
begin
  SerDrain(Handle);
end;

{ Written bytes go out as soon as the UART takes them: nothing to push. }
procedure SerSync(Handle: TSerialHandle);
begin
end;

procedure SerDrain(Handle: TSerialHandle);
begin
  Control(Handle, ControlSerialDrain, QWord(InfiniteWait));
end;

procedure SerFlushInput(Handle: TSerialHandle);
begin
  Control(Handle, ControlSerialPurge, SerialPurgeReceive);
end;

procedure SerFlushOutput(Handle: TSerialHandle);
begin
  Control(Handle, ControlSerialPurge, SerialPurgeTransmit);
end;

function SerRead(Handle: TSerialHandle; var Buffer; Count: LongInt): LongInt;
var
  Done: Int64;
begin
  Done := KernelRead(Handle, @Buffer, Count);
  if Done < 0 then
    Result := -1
  else
    Result := Done;
end;

function SerWrite(Handle: TSerialHandle; Const Buffer; Count: LongInt): LongInt;
var
  Done: Int64;
begin
  Done := KernelWrite(Handle, @Buffer, Count);
  if Done < 0 then
    Result := -1
  else
    Result := Done;
end;

procedure SerSetParams(Handle: TSerialHandle; BitsPerSec: LongInt;
  ByteSize: Integer; Parity: TParityType; StopBits: Integer;
  Flags: TSerialFlags);
var
  Settings: TSerialLineSettings;
  Value: Int64;
begin
  GetDefaultSerialSettings(Settings);
  Value := Control(Handle, ControlSerialGetSettings, 0);
  if Value >= 0 then
    DecodeSerialSettings(QWord(Value), Settings);
  Settings.BaudRate := BitsPerSec;
  Settings.DataBits := ByteSize;
  case Parity of
    OddParity: Settings.Parity := SerialParityOdd;
    EvenParity: Settings.Parity := SerialParityEven;
  else
    Settings.Parity := SerialParityNone;
  end;
  if StopBits = 2 then
    Settings.StopBits := SerialStopBitsTwo
  else
    Settings.StopBits := SerialStopBitsOne;
  if RtsCtsFlowControl in Flags then
    Settings.FlowControl := SerialFlowRtsCts
  else
    Settings.FlowControl := SerialFlowNone;
  if SerialSettingsAreValid(Settings) then
    Control(Handle, ControlSerialSetSettings, EncodeSerialSettings(Settings));
end;

function SerSaveState(Handle: TSerialHandle): TSerialState;
var
  Value: Int64;
begin
  Value := Control(Handle, ControlSerialGetModemStatus, 0);
  if Value < 0 then
    Value := 0;
  Result.LineState := LongWord(Value);
  Value := Control(Handle, ControlSerialGetSettings, 0);
  if Value < 0 then
    Value := 0;
  Result.Settings := QWord(Value);
end;

procedure SerRestoreState(Handle: TSerialHandle; State: TSerialState);
begin
  if State.Settings <> 0 then
    Control(Handle, ControlSerialSetSettings, State.Settings);
  SerSetDTR(Handle, (State.LineState and SerialModemDtr) <> 0);
  SerSetRTS(Handle, (State.LineState and SerialModemRts) <> 0);
end;

procedure ChangeModemLine(Handle: TSerialHandle; Line: LongWord; Enabled: Boolean);
var
  Argument: QWord;
begin
  Argument := QWord(Line) shl 8;
  if Enabled then
    Argument := Argument or Line;
  Control(Handle, ControlSerialSetModemLines, Argument);
end;

procedure SerSetDTR(Handle: TSerialHandle; State: Boolean);
begin
  ChangeModemLine(Handle, SerialModemDtr, State);
end;

procedure SerSetRTS(Handle: TSerialHandle; State: Boolean);
begin
  ChangeModemLine(Handle, SerialModemRts, State);
end;

function ModemLineIsSet(Handle: TSerialHandle; Line: LongWord): Boolean;
var
  Status: Int64;
begin
  Status := Control(Handle, ControlSerialGetModemStatus, 0);
  Result := (Status >= 0) and ((Status and Line) <> 0);
end;

function SerGetCTS(Handle: TSerialHandle): Boolean;
begin
  Result := ModemLineIsSet(Handle, SerialModemCts);
end;

function SerGetDSR(Handle: TSerialHandle): Boolean;
begin
  Result := ModemLineIsSet(Handle, SerialModemDsr);
end;

function SerGetCD(Handle: TSerialHandle): Boolean;
begin
  Result := ModemLineIsSet(Handle, SerialModemCarrier);
end;

function SerGetRI(Handle: TSerialHandle): Boolean;
begin
  Result := ModemLineIsSet(Handle, SerialModemRing);
end;

procedure SerBreak(Handle: TSerialHandle; mSec: LongInt; sync: boolean);
begin
  if mSec <= 0 then
    mSec := DefaultBreakMilliseconds;
  if sync then
    SerDrain(Handle);
  if Control(Handle, ControlSerialSetBreak, 1) < 0 then
    Exit;
  Sleep(mSec);
  Control(Handle, ControlSerialSetBreak, 0);
  if sync then
    SerDrain(Handle);
end;

function SerReadTimeout(Handle: TSerialHandle; var Buffer; mSec: LongInt): LongInt;
begin
  Result := 0;
  if WaitForHandle(Handle, mSec) = ErrorNone then
    Result := SerRead(Handle, Buffer, 1);
end;

function SerReadTimeout(Handle: TSerialHandle; var Buffer: array of byte; count, mSec: LongInt): LongInt;
var
  Deadline, Now: QWord;
  Done: LongInt;
begin
  Result := 0;
  if count > Length(Buffer) then
    count := Length(Buffer);
  Deadline := GetTickCount64 + QWord(mSec);
  while Result < count do
    begin
    Now := GetTickCount64;
    if Now >= Deadline then
      Break;
    if WaitForHandle(Handle, Deadline - Now) <> ErrorNone then
      Break;
    Done := SerRead(Handle, Buffer[Result], count - Result);
    if Done <= 0 then
      Break;
    Inc(Result, Done);
    if Assigned(SerialIdle) then
      SerialIdle(Handle);
    end;
end;

end.
