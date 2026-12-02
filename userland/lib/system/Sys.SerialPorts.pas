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
  Serial ports (/dev/serial1, /dev/serial2...; Abi.SerialPorts.inc).

  ListSerialPorts says which there are and what each is, the console's
  /dev/serial0 included (the kernel keeps it: IsConsole). A TSerialPort
  opens one by name for data - one program at a time - and then:

    Port := TSerialPort.Create;
    if Port.Open('serial1') <> ErrorNone then ...
    Port.Configure('9600 8N1 rtscts');
    Port.SetTimeouts(500, SerialTimeoutInfinite);
    Port.WriteText('AT'#13);
    Reply := Port.ReadText;      // what came within half a second
    Port.Free;                   // closes it (after the rest is sent)

  Methods return ErrorNone or an Abi error code; Read and Write return
  the bytes moved or minus an error code (ErrorTimedOut when the timeout
  passed with nothing; ErrorWouldBlock without waiting after
  SetNonBlocking). The handle can be waited on with others
  (Sys.Objects.WaitForHandles): it is ready while received bytes wait.
}
unit Sys.SerialPorts;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  SerialLineSettings;

type
  TSerialPortInformation = record
    { "serial1", and "/dev/serial1". }
    Name: string;
    Path: string;
    { SerialKind*, SerialCapability*, the registers' address; 0 for the
      console's port, which cannot be asked. }
    Kind: LongWord;
    Capabilities: LongWord;
    Address: QWord;
    { The kernel's own port (its log and the console). }
    IsConsole: Boolean;
  end;
  TSerialPortInformationArray = array of TSerialPortInformation;

  TSerialPort = class
  private
    FHandle: Int64;
    FName: string;
    function GetIsOpen: Boolean;
    function Control(Request: LongWord; Argument: QWord): Int64;
    function ControlError(Request: LongWord; Argument: QWord): LongInt;
    function ChangeModemLine(Line: LongWord; Enabled: Boolean): LongInt;
  public
    constructor Create;
    destructor Destroy; override;
    { Opens a port for data by name ("serial1" or "/dev/serial1"). ErrorBusy:
      another program has it (or it is the console's); ErrorNotFound. }
    function Open(const PortName: string): LongInt;
    { Lets what was written go out (at most two seconds) and closes it. }
    procedure Close;

    function GetSettings(out Settings: TSerialLineSettings): LongInt;
    { ErrorUnsupported: a speed the port's clock cannot make, or a format
      its UART does not have. }
    function SetSettings(constref Settings: TSerialLineSettings): LongInt;
    { Changes what Text names ("115200 8N1 rtscts", Sys.SerialSettingsText);
      ErrorInvalidArgument for text that is not understood. }
    function Configure(const Text: string): LongInt;
    function SetBaudRate(BaudRate: LongWord): LongInt;

    function Read(var Buffer; Count: LongWord): Int64;
    function Write(const Buffer; Count: LongWord): Int64;
    { What one read gives, as text ('' after a timeout or an error). }
    function ReadText(MaximumLength: LongWord = 4096): string;
    function WriteText(const Text: string): Int64;
    { Milliseconds a read waits for its first byte and a write for room,
      SerialTimeoutInfinite for no limit (both start so). }
    function SetTimeouts(ReadMilliseconds, WriteMilliseconds: LongWord): LongInt;
    { Reads and writes fail with ErrorWouldBlock instead of waiting. }
    function SetNonBlocking(NonBlocking: Boolean): LongInt;
    { True once received bytes wait, within TimeoutMilliseconds
      (InfiniteWait: no limit). }
    function WaitForInput(TimeoutMilliseconds: Int64): Boolean;
    { Waits until everything written has left the UART. }
    function Drain(TimeoutMilliseconds: Int64 = InfiniteWait): LongInt;
    function Purge(Receive, Transmit: Boolean): LongInt;
    { Received bytes waiting, and bytes waiting to be sent (or minus an
      error code). }
    function BytesToRead: Int64;
    function BytesToWrite: Int64;

    { SerialModem* bits (or minus an error code). }
    function ModemStatus: Int64;
    function SetDtr(Enabled: Boolean): LongInt;
    { ErrorBusy with RTS/CTS flow control, which drives RTS itself. }
    function SetRts(Enabled: Boolean): LongInt;
    function SetBreak(Enabled: Boolean): LongInt;
    { A break of Milliseconds. }
    function SendBreak(Milliseconds: LongWord = 250): LongInt;
    { SerialError* bits of what went wrong since the last call. }
    function TakeErrors: Int64;
    { The UART's own loopback, for tests without wiring. }
    function SetLoopback(Enabled: Boolean): LongInt;

    { SerialKind*, SerialCapability*, the registers' address. }
    function Kind: LongWord;
    function Capabilities: LongWord;
    function Address: QWord;

    property Handle: Int64 read FHandle;
    property Name: string read FName;
    property IsOpen: Boolean read GetIsOpen;
  end;

{ "/dev/serial1" for "serial1"; a path is kept as it is. }
function SerialPortPath(const Name: string): string;
{ Every /dev/serialN, by number. }
function ListSerialPorts: TSerialPortInformationArray;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Errors,
  Sys.Objects,
  Sys.SerialSettingsText;

const
  DevicePrefix = '/dev/';
  PortPrefix = 'serial';
  ConsolePortName = 'serial0';

function SerialPortPath(const Name: string): string;
begin
  if (Name <> '') and (Name[1] = '/') then
    Result := Name
  else
    Result := DevicePrefix + Name;
end;

{ N of "serialN", or -1. }
function PortNumber(const Name: string): Integer;
begin
  if (Copy(Name, 1, Length(PortPrefix)) <> PortPrefix) or
     not TryStrToInt(Copy(Name, Length(PortPrefix) + 1, MaxInt), Result) or (Result < 0) then
    Result := -1;
end;

{ What an open that only asks learns of a port. }
procedure DescribePort(var Information: TSerialPortInformation);
var
  Handle: Int64;
  Value: Int64;
begin
  Information.Path := SerialPortPath(Information.Name);
  Information.IsConsole := Information.Name = ConsolePortName;
  if Information.IsConsole then
    Exit;
  Handle := KernelOpen(PChar(Information.Path), 0);
  if Handle < 0 then
    Exit;
  Value := KernelControlHandle(Handle, ControlSerialGetInformation, 0);
  if Value >= 0 then
  begin
    Information.Kind := LongWord(Value) and $FF;
    Information.Capabilities := LongWord(Value) shr 8;
  end;
  Value := KernelControlHandle(Handle, ControlSerialGetAddress, 0);
  if Value >= 0 then
    Information.Address := QWord(Value);
  KernelClose(Handle);
end;

function ListSerialPorts: TSerialPortInformationArray;
var
  Directory: Int64;
  Entry: TAbiDirectoryEntry;
  Found: TSerialPortInformationArray;
  Number, Index, Count: Integer;
begin
  Result := nil;
  Found := nil;
  Directory := KernelOpen('/dev', OpenRead);
  if Directory < 0 then
    Exit;
  while KernelReadDirectory(Directory, Entry) > 0 do
  begin
    Number := PortNumber(StrPas(@Entry.Name[0]));
    if Number < 0 then
      Continue;
    SetLength(Found, Length(Found) + 1);
    Found[High(Found)] := Default(TSerialPortInformation);
    Found[High(Found)].Name := StrPas(@Entry.Name[0]);
  end;
  KernelClose(Directory);
  { By number: serial2 before serial10. }
  Count := 0;
  SetLength(Result, Length(Found));
  for Number := 0 to 255 do
    for Index := 0 to High(Found) do
      if PortNumber(Found[Index].Name) = Number then
      begin
        Result[Count] := Found[Index];
        DescribePort(Result[Count]);
        Inc(Count);
      end;
  SetLength(Result, Count);
end;

constructor TSerialPort.Create;
begin
  inherited Create;
  FHandle := -1;
end;

destructor TSerialPort.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TSerialPort.GetIsOpen: Boolean;
begin
  Result := FHandle >= 0;
end;

function TSerialPort.Open(const PortName: string): LongInt;
var
  NewHandle: Int64;
begin
  Close;
  NewHandle := KernelOpen(PChar(SerialPortPath(PortName)), OpenRead or OpenWrite);
  if NewHandle < 0 then
    Exit(ErrorCodeOf(NewHandle));
  FHandle := NewHandle;
  FName := PortName;
  Result := ErrorNone;
end;

procedure TSerialPort.Close;
begin
  if FHandle >= 0 then
    KernelClose(FHandle);
  FHandle := -1;
end;

function TSerialPort.Control(Request: LongWord; Argument: QWord): Int64;
begin
  if FHandle < 0 then
    Exit(-ErrorBadHandle);
  Result := KernelControlHandle(FHandle, Request, Argument);
end;

function TSerialPort.ControlError(Request: LongWord; Argument: QWord): LongInt;
begin
  Result := ErrorCodeOf(Control(Request, Argument));
end;

function TSerialPort.GetSettings(out Settings: TSerialLineSettings): LongInt;
var
  Value: Int64;
begin
  GetDefaultSerialSettings(Settings);
  Value := Control(ControlSerialGetSettings, 0);
  if Value < 0 then
    Exit(ErrorCodeOf(Value));
  if not DecodeSerialSettings(QWord(Value), Settings) then
    Exit(ErrorCorrupted);
  Result := ErrorNone;
end;

function TSerialPort.SetSettings(constref Settings: TSerialLineSettings): LongInt;
begin
  if not SerialSettingsAreValid(Settings) then
    Exit(ErrorInvalidArgument);
  Result := ControlError(ControlSerialSetSettings, EncodeSerialSettings(Settings));
end;

function TSerialPort.Configure(const Text: string): LongInt;
var
  Settings: TSerialLineSettings;
  ErrorText: string;
begin
  Result := GetSettings(Settings);
  if Result <> ErrorNone then
    Exit;
  if not ParseSerialSettingsText(Text, Settings, ErrorText) then
    Exit(ErrorInvalidArgument);
  Result := SetSettings(Settings);
end;

function TSerialPort.SetBaudRate(BaudRate: LongWord): LongInt;
var
  Settings: TSerialLineSettings;
begin
  Result := GetSettings(Settings);
  if Result <> ErrorNone then
    Exit;
  Settings.BaudRate := BaudRate;
  Result := SetSettings(Settings);
end;

function TSerialPort.Read(var Buffer; Count: LongWord): Int64;
begin
  if FHandle < 0 then
    Exit(-ErrorBadHandle);
  Result := KernelRead(FHandle, @Buffer, Count);
end;

function TSerialPort.Write(const Buffer; Count: LongWord): Int64;
begin
  if FHandle < 0 then
    Exit(-ErrorBadHandle);
  Result := KernelWrite(FHandle, @Buffer, Count);
end;

function TSerialPort.ReadText(MaximumLength: LongWord): string;
var
  Count: Int64;
begin
  Result := '';
  if MaximumLength = 0 then
    Exit;
  SetLength(Result, MaximumLength);
  Count := Read(Result[1], MaximumLength);
  if Count <= 0 then
    Count := 0;
  SetLength(Result, Count);
end;

function TSerialPort.WriteText(const Text: string): Int64;
begin
  if Text = '' then
    Exit(0);
  Result := Write(Text[1], Length(Text));
end;

function TSerialPort.SetTimeouts(ReadMilliseconds, WriteMilliseconds: LongWord): LongInt;
begin
  if ReadMilliseconds > SerialTimeoutInfinite then
    ReadMilliseconds := SerialTimeoutInfinite;
  if WriteMilliseconds > SerialTimeoutInfinite then
    WriteMilliseconds := SerialTimeoutInfinite;
  Result := ControlError(ControlSerialSetTimeouts, QWord(ReadMilliseconds) or (QWord(WriteMilliseconds) shl 32));
end;

function TSerialPort.SetNonBlocking(NonBlocking: Boolean): LongInt;
begin
  Result := ControlError(ControlSetNonBlocking, Ord(NonBlocking));
end;

function TSerialPort.WaitForInput(TimeoutMilliseconds: Int64): Boolean;
begin
  Result := (FHandle >= 0) and (WaitForHandle(FHandle, TimeoutMilliseconds) = ErrorNone);
end;

function TSerialPort.Drain(TimeoutMilliseconds: Int64): LongInt;
begin
  Result := ControlError(ControlSerialDrain, QWord(TimeoutMilliseconds));
end;

function TSerialPort.Purge(Receive, Transmit: Boolean): LongInt;
var
  What: QWord;
begin
  What := 0;
  if Receive then
    What := What or SerialPurgeReceive;
  if Transmit then
    What := What or SerialPurgeTransmit;
  Result := ControlError(ControlSerialPurge, What);
end;

function TSerialPort.BytesToRead: Int64;
begin
  Result := Control(ControlSerialGetQueueCounts, 0);
  if Result >= 0 then
    Result := Result and $FFFFFFFF;
end;

function TSerialPort.BytesToWrite: Int64;
begin
  Result := Control(ControlSerialGetQueueCounts, 0);
  if Result >= 0 then
    Result := Result shr 32;
end;

function TSerialPort.ModemStatus: Int64;
begin
  Result := Control(ControlSerialGetModemStatus, 0);
end;

function TSerialPort.ChangeModemLine(Line: LongWord; Enabled: Boolean): LongInt;
var
  Argument: QWord;
begin
  Argument := QWord(Line) shl 8;
  if Enabled then
    Argument := Argument or Line;
  Result := ControlError(ControlSerialSetModemLines, Argument);
end;

function TSerialPort.SetDtr(Enabled: Boolean): LongInt;
begin
  Result := ChangeModemLine(SerialModemDtr, Enabled);
end;

function TSerialPort.SetRts(Enabled: Boolean): LongInt;
begin
  Result := ChangeModemLine(SerialModemRts, Enabled);
end;

function TSerialPort.SetBreak(Enabled: Boolean): LongInt;
begin
  Result := ControlError(ControlSerialSetBreak, Ord(Enabled));
end;

function TSerialPort.SendBreak(Milliseconds: LongWord): LongInt;
begin
  { What waits to be sent goes first; the break follows it. }
  Drain(InfiniteWait);
  Result := SetBreak(True);
  if Result <> ErrorNone then
    Exit;
  KernelSleep(Milliseconds);
  Result := SetBreak(False);
end;

function TSerialPort.TakeErrors: Int64;
begin
  Result := Control(ControlSerialTakeErrors, 0);
end;

function TSerialPort.SetLoopback(Enabled: Boolean): LongInt;
begin
  Result := ControlError(ControlSerialSetLoopback, Ord(Enabled));
end;

function TSerialPort.Kind: LongWord;
var
  Value: Int64;
begin
  Value := Control(ControlSerialGetInformation, 0);
  if Value < 0 then
    Exit(0);
  Result := LongWord(Value) and $FF;
end;

function TSerialPort.Capabilities: LongWord;
var
  Value: Int64;
begin
  Value := Control(ControlSerialGetInformation, 0);
  if Value < 0 then
    Exit(0);
  Result := LongWord(Value) shr 8;
end;

function TSerialPort.Address: QWord;
var
  Value: Int64;
begin
  Value := Control(ControlSerialGetAddress, 0);
  if Value < 0 then
    Exit(0);
  Result := QWord(Value);
end;

end.
