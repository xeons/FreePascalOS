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
  serial list and serial show: the ports, one line each, and one port's
  settings, lines, buffers and errors.

    serial1  16550  I/O 2F8h  interrupts  115200 8N1
    serial2  USB FTDI   node 41   user mode  9600 8N1
    serial0  the console's port (kept by the kernel)
}
unit Serial.Listing;

{$mode objfpc}
{$H+}

interface

{ Prints every port; returns the exit status. }
function ListPorts: Integer;
{ Prints what PortName has and is; returns the exit status. }
function ShowPort(const PortName: string): Integer;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Sys.Kernel,
  Sys.Streams,
  Sys.SerialPorts,
  Sys.SerialSettingsText,
  Util.Messages;

function AddressText(Capabilities: LongWord; Address: QWord): string;
begin
  { A USB adapter's port: its device node (devices show NODE). }
  if (Capabilities and SerialCapabilityUsb) <> 0 then
    Result := 'node ' + IntToStr(Address)
  else if (Capabilities and SerialCapabilityPortIo) <> 0 then
    Result := 'I/O ' + IntToHex(Address, 1) + 'h'
  else
    Result := IntToHex(Address, 1) + 'h';
end;

function DeliveryText(Capabilities: LongWord): string;
begin
  if (Capabilities and SerialCapabilityUsb) <> 0 then
    Result := 'user mode'
  else if (Capabilities and SerialCapabilityInterrupts) <> 0 then
    Result := 'interrupts'
  else
    Result := 'polled';
end;

{ The port's settings, read through an open that only asks. }
function SettingsText(const Path: string): string;
var
  Handle: Int64;
  Value: Int64;
  Settings: TSerialLineSettings;
begin
  Result := '';
  Handle := KernelOpen(PChar(Path), 0);
  if Handle < 0 then
    Exit;
  Value := KernelControlHandle(Handle, ControlSerialGetSettings, 0);
  if (Value >= 0) and DecodeSerialSettings(QWord(Value), Settings) then
    Result := FormatSerialSettingsText(Settings);
  KernelClose(Handle);
end;

function ListPorts: Integer;
var
  Ports: TSerialPortInformationArray;
  Port: TSerialPortInformation;
begin
  Ports := ListSerialPorts;
  if Length(Ports) = 0 then
  begin
    PrintStringLine('no serial ports');
    Exit(0);
  end;
  for Port in Ports do
    if Port.IsConsole then
      PrintStringLine(Format('%-8s the console''s port (kept by the kernel)', [Port.Name]))
    else
      PrintStringLine(Format('%-8s %-10s %-10s %-10s %s', [Port.Name, SerialKindText(Port.Kind),
        AddressText(Port.Capabilities, Port.Address),
        DeliveryText(Port.Capabilities), SettingsText(Port.Path)]));
  Result := 0;
end;

function CapabilitiesText(Capabilities: LongWord): string;
begin
  Result := DeliveryText(Capabilities);
  if (Capabilities and SerialCapabilitySetSpeed) <> 0 then
    Result := Result + ', speed can be set'
  else
    Result := Result + ', speed as the firmware set it';
  if (Capabilities and SerialCapabilityFlowControl) <> 0 then
    Result := Result + ', RTS/CTS';
  if (Capabilities and SerialCapabilityModemLines) = 0 then
    Result := Result + ', no modem lines';
end;

function ShowPort(const PortName: string): Integer;
var
  Port: TSerialPort;
  Error: LongInt;
  Settings: TSerialLineSettings;
  Status, Errors: Int64;
begin
  Port := TSerialPort.Create;
  try
    Error := Port.Open(PortName);
    if Error <> ErrorNone then
    begin
      if (Error = ErrorBusy) and (ExtractFileName(SerialPortPath(PortName)) = 'serial0') then
        Report(PortName + ': the console''s port, kept by the kernel')
      else
        ReportError(Error, PortName);
      Exit(1);
    end;
    PrintStringLine(Format('%s: %s at %s, %s', [PortName, SerialKindText(Port.Kind),
      AddressText(Port.Capabilities, Port.Address), CapabilitiesText(Port.Capabilities)]));
    if Port.GetSettings(Settings) = ErrorNone then
      PrintStringLine('  settings: ' + FormatSerialSettingsText(Settings));
    Status := Port.ModemStatus;
    if Status >= 0 then
      PrintStringLine('  lines:    ' + SerialModemStatusText(LongWord(Status)));
    PrintStringLine(Format('  buffered: %d to read, %d to send', [Port.BytesToRead, Port.BytesToWrite]));
    Errors := Port.TakeErrors;
    if Errors >= 0 then
      PrintStringLine('  errors:   ' + SerialErrorsText(LongWord(Errors)));
    Result := 0;
  finally
    Port.Free;
  end;
end;

end.
