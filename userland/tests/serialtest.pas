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
  serialtest - checks the serial ports (Sys.SerialPorts, the kernel's
  serialport driver)

  serialtest [PORT]

  Takes PORT (default: the first port that is not the console's) and
  checks:

  - the console's port (serial0) is the kernel's: busy for programs;
  - one opener for data at a time, opens that only ask (and what they
    may not do);
  - settings set and read back, refused when wrong, kept from one open
    to the next;
  - the read timeout, non-blocking reads, waiting on the handle;
  - through the UART's own loopback: bytes sent come back in order (a
    few thousand at 115200 without loss), DTR and RTS come back as DSR
    and CTS, RTS/CTS flow control, the buffered counts, purging,
    draining, break;
  - through an external loopback (the port's transmit wired to its own
    receive: QEMU's pipe of scripts/test-qemu.sh), the same bytes the
    way a cable carries them. Required when the kernel option
    serialloop=PORT names the port, skipped otherwise if nothing comes
    back.

  Without a port besides the console's every check is skipped. Each
  check prints a line; the exit status is 1 if any failed.

  QEMU: a second serial port is COM2 (serial1) on x86-64:

    -serial file:log -serial pipe:/tmp/loop    (with /tmp/loop.in and
    /tmp/loop.out the same FIFO, so it loops back), or
    -serial tcp:127.0.0.1:5555,server=on,wait=off   (then "serial echo"
    or a program on the host at the other end).
}
program SerialTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Sys.Kernel,
  Sys.KernelOptions,
  Sys.Streams,
  Sys.Time,
  Sys.SerialPorts,
  Sys.SerialSettingsText;

const
  ReplyTimeout = 3000;
  LoopbackOption = 'serialloop';

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  PortName: string;
  Port: TSerialPort;
  Capabilities: LongWord;

procedure Say(const Text: string);
begin
  WriteString(StandardOutput, 'serialtest: ' + Text + #10);
  FlushStream(StandardOutput);
end;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    Say('pass: ' + Name)
  else
  begin
    Say('FAIL: ' + Name);
    Inc(Failures);
  end;
end;

function HasCapability(Capability: LongWord): Boolean;
begin
  Result := (Capabilities and Capability) <> 0;
end;

{ A pattern that is not the same at any small shift. }
function Pattern(Length: Integer; Seed: Integer): string;
var
  Index: Integer;
begin
  SetLength(Result, Length);
  for Index := 1 to Length do
    Result[Index] := Chr((Index * 7 + Seed + Index div 251) and $FF);
end;

{ Reads until Count bytes came or TimeoutMilliseconds passed. }
function ReceiveBytes(Count: Integer; TimeoutMilliseconds: QWord): string;
var
  Deadline: QWord;
  Piece: string;
begin
  Result := '';
  Deadline := UptimeMilliseconds + TimeoutMilliseconds;
  Port.SetTimeouts(50, SerialTimeoutInfinite);
  while (Length(Result) < Count) and (UptimeMilliseconds < Deadline) do
  begin
    Piece := Port.ReadText(Count - Length(Result));
    Result := Result + Piece;
  end;
  Port.SetTimeouts(SerialTimeoutInfinite, SerialTimeoutInfinite);
end;

function FindPort: string;
var
  Ports: TSerialPortInformationArray;
  Information: TSerialPortInformation;
begin
  Result := '';
  Ports := ListSerialPorts;
  for Information in Ports do
    if not Information.IsConsole then
      Exit(Information.Name);
end;

procedure TestConsolePort;
var
  Ports: TSerialPortInformationArray;
  Information: TSerialPortInformation;
  Console: TSerialPort;
begin
  Ports := ListSerialPorts;
  for Information in Ports do
    if Information.IsConsole then
    begin
      Console := TSerialPort.Create;
      Check('the console''s port is busy for programs', Console.Open(Information.Name) = ErrorBusy);
      Console.Free;
    end;
end;

procedure TestOpens;
var
  Second: TSerialPort;
  Asking: Int64;
  Value: Int64;
begin
  Second := TSerialPort.Create;
  Check('a second opener for data is refused', Second.Open(PortName) = ErrorBusy);
  Second.Free;
  Asking := KernelOpen(PChar(SerialPortPath(PortName)), 0);
  Check('an open that only asks', Asking >= 0);
  if Asking < 0 then
    Exit;
  Value := KernelControlHandle(Asking, ControlSerialGetInformation, 0);
  Check('it reads what the port is', (Value >= 0) and ((LongWord(Value) and $FF) = Port.Kind));
  Check('it reads the settings', KernelControlHandle(Asking, ControlSerialGetSettings, 0) >= 0);
  Check('it may not change them', KernelControlHandle(Asking, ControlSerialSetSettings,
    KernelControlHandle(Asking, ControlSerialGetSettings, 0)) = -ErrorAccessDenied);
  Check('it may not read', KernelRead(Asking, @Value, 1) = -ErrorAccessDenied);
  KernelClose(Asking);
end;

procedure TestSettings;
var
  Settings, ReadBack: TSerialLineSettings;
  ErrorText: string;
begin
  GetDefaultSerialSettings(Settings);
  Check('115200 8N1', Port.SetSettings(Settings) = ErrorNone);
  if HasCapability(SerialCapabilitySetSpeed) then
  begin
    ParseSerialSettingsText('9600 7E2', Settings, ErrorText);
    Check('9600 7E2 is taken', Port.SetSettings(Settings) = ErrorNone);
    Check('and read back', (Port.GetSettings(ReadBack) = ErrorNone) and SerialSettingsAreEqual(Settings, ReadBack));
    Check('Configure changes only what it names', (Port.Configure('8N1') = ErrorNone) and
      (Port.GetSettings(ReadBack) = ErrorNone) and (ReadBack.BaudRate = 9600) and (ReadBack.DataBits = 8));
    Check('a speed the clock cannot make is refused', Port.SetBaudRate(MaximumSerialBaudRate) = ErrorUnsupported);
  end
  else
    Check('a speed cannot be set: refused', Port.SetBaudRate(9600) = ErrorUnsupported);
  Check('settings with bits outside the layout are refused',
    KernelControlHandle(Port.Handle, ControlSerialSetSettings, QWord(1) shl 60) = -ErrorInvalidArgument);
  GetDefaultSerialSettings(Settings);
  Check('back to 115200 8N1', Port.SetSettings(Settings) = ErrorNone);
end;

procedure TestTimeouts;
var
  Start: QWord;
  Buffer: Byte;
  Outcome: Int64;
begin
  Port.Purge(True, True);
  Check('timeouts are taken', Port.SetTimeouts(200, 1000) = ErrorNone);
  Check('and read back', KernelControlHandle(Port.Handle, ControlSerialGetTimeouts, 0) =
    Int64(200 or (QWord(1000) shl 32)));
  Start := UptimeMilliseconds;
  Outcome := Port.Read(Buffer, 1);
  Check('a read of nothing times out', Outcome = -ErrorTimedOut);
  Check('after the read timeout', UptimeMilliseconds - Start >= 150);
  Port.SetTimeouts(SerialTimeoutInfinite, SerialTimeoutInfinite);
  Check('non-blocking', Port.SetNonBlocking(True) = ErrorNone);
  Check('a non-blocking read of nothing would block', Port.Read(Buffer, 1) = -ErrorWouldBlock);
  Port.SetNonBlocking(False);
  Check('nothing to wait for', not Port.WaitForInput(50));
end;

procedure TestLoopbackData;
var
  Sent, Received: string;
  Errors: Int64;
begin
  Port.Purge(True, True);
  Port.TakeErrors;
  Sent := 'hello through the loopback';
  Check('a write queues it all', Port.WriteText(Sent) = Length(Sent));
  Check('the handle becomes ready', Port.WaitForInput(ReplyTimeout));
  Received := ReceiveBytes(Length(Sent), ReplyTimeout);
  Check('the bytes come back in order', Received = Sent);
  Sent := Pattern(3000, 1);
  Check('3000 bytes queued', Port.WriteText(Sent) = Length(Sent));
  Received := ReceiveBytes(Length(Sent), 10000);
  Check('3000 bytes come back, none lost', Received = Sent);
  Errors := Port.TakeErrors;
  Check('without overrun or a full buffer', (Errors >= 0) and
    ((Errors and (SerialErrorOverrun or SerialErrorBufferFull)) = 0));
  Check('draining', Port.Drain(ReplyTimeout) = ErrorNone);
  Check('nothing left to send', Port.BytesToWrite = 0);
end;

procedure TestLoopbackLinesAndBuffers;
var
  Status: Int64;
  Waited: QWord;
begin
  Check('DTR on, RTS off', (Port.SetDtr(True) = ErrorNone) and (Port.SetRts(False) = ErrorNone));
  Status := Port.ModemStatus;
  Check('DTR comes back as DSR, RTS as CTS (off)', (Status >= 0) and ((Status and SerialModemDsr) <> 0) and
    ((Status and SerialModemCts) = 0) and ((Status and SerialModemDtr) <> 0));
  Check('DTR off, RTS on', (Port.SetDtr(False) = ErrorNone) and (Port.SetRts(True) = ErrorNone));
  Status := Port.ModemStatus;
  Check('and back as DSR off, CTS on', (Status >= 0) and ((Status and SerialModemDsr) = 0) and
    ((Status and SerialModemCts) <> 0));
  Port.SetDtr(True);

  Port.WriteText('12345');
  Waited := UptimeMilliseconds + ReplyTimeout;
  while (Port.BytesToRead < 5) and (UptimeMilliseconds < Waited) do
    KernelSleep(5);
  Check('five bytes to read', Port.BytesToRead = 5);
  Check('purging the receive side', (Port.Purge(True, False) = ErrorNone) and (Port.BytesToRead = 0));

  Check('RTS/CTS flow control', Port.Configure('rtscts') = ErrorNone);
  Check('RTS is the driver''s then', Port.SetRts(False) = ErrorBusy);
  Port.WriteText('flow');
  Check('bytes go through with RTS looped to CTS', ReceiveBytes(4, ReplyTimeout) = 'flow');
  Check('flow control off again', Port.Configure('noflow') = ErrorNone);

  Check('a break', (Port.SetBreak(True) = ErrorNone) and (Port.SetBreak(False) = ErrorNone));
  Port.Purge(True, True);
  Port.TakeErrors;
end;

procedure TestInternalLoopback;
begin
  if not HasCapability(SerialCapabilityLoopback) then
  begin
    Say('the UART has no loopback: skipped');
    Exit;
  end;
  Check('loopback on', Port.SetLoopback(True) = ErrorNone);
  TestLoopbackData;
  TestLoopbackLinesAndBuffers;
  Check('loopback off', Port.SetLoopback(False) = ErrorNone);
end;

procedure TestExternalLoopback;
var
  Required: Boolean;
  Wired: string;
  Probe, Sent, Received: string;
begin
  Required := GetKernelOption(LoopbackOption, Wired) and (Wired = PortName);
  Port.Purge(True, True);
  Probe := 'probe';
  Port.WriteText(Probe);
  Received := ReceiveBytes(Length(Probe), 1000);
  if Received <> Probe then
  begin
    if Required then
      Check('the external loopback carries bytes', False)
    else
      Say('nothing comes back without the UART''s loopback: external loopback skipped');
    Exit;
  end;
  Check('the external loopback carries bytes', True);
  Sent := Pattern(2000, 5);
  Check('2000 bytes out', Port.WriteText(Sent) = Length(Sent));
  Received := ReceiveBytes(Length(Sent), 10000);
  Check('and back the same', Received = Sent);
  if HasCapability(SerialCapabilitySetSpeed) then
  begin
    Check('9600 baud', Port.SetBaudRate(9600) = ErrorNone);
    Port.WriteText('slow');
    Check('bytes at 9600 come back', ReceiveBytes(4, ReplyTimeout) = 'slow');
    Port.SetBaudRate(DefaultSerialBaudRate);
  end;
end;

procedure TestKeptSettings;
var
  Settings: TSerialLineSettings;
begin
  if not HasCapability(SerialCapabilitySetSpeed) then
    Exit;
  Port.SetBaudRate(57600);
  Port.Close;
  Check('reopened', Port.Open(PortName) = ErrorNone);
  Check('the settings were kept', (Port.GetSettings(Settings) = ErrorNone) and (Settings.BaudRate = 57600));
  GetDefaultSerialSettings(Settings);
  Port.SetSettings(Settings);
end;

begin
  if ParamCount >= 1 then
    PortName := ParamStr(1)
  else
    PortName := FindPort;
  TestConsolePort;
  if PortName = '' then
    Say('no serial port besides the console''s: skipped')
  else
  begin
    Port := TSerialPort.Create;
    Check('opening ' + PortName, Port.Open(PortName) = ErrorNone);
    if Port.IsOpen then
    begin
      Capabilities := Port.Capabilities;
      Say(Format('%s: %s, capabilities %xh', [PortName, SerialKindText(Port.Kind), Capabilities]));
      TestOpens;
      TestSettings;
      TestTimeouts;
      TestInternalLoopback;
      TestExternalLoopback;
      TestKeptSettings;
    end;
    Port.Free;
  end;
  Say(Format('%d of %d checks passed', [Checks - Failures, Checks]));
  if Failures > 0 then
    Halt(1);
end.
