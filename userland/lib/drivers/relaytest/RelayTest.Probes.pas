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
  What the relay test driver tries when asked (ControlRelayTestProbe),
  each of which its grant or its sandbox must refuse: a RelayProbe* bit
  for each refused. drivertest expects RelayProbeAll.
}
unit RelayTest.Probes;

{$mode objfpc}{$H+}

interface

uses
  Driver.Bus;

function ProbeSandbox(Bus: TDeviceBus): LongWord;

implementation

uses
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Objects,
  Sys.Sockets,
  Sys.Processes,
  Sys.Libraries,
  Driver.GrantBus;

function Refused(CallResult: Int64): Boolean;
begin
  Result := CallResult < 0;
end;

{ Files, also those under /lib and /etc, and devices. }
function FileOpenRefused(Path: PChar): Boolean;
var
  Handle: Int64;
begin
  Handle := KernelOpen(Path, OpenRead);
  Result := Refused(Handle);
  if not Result then
    KernelClose(Handle);
end;

function GrantPassingRefused(Bus: TDeviceBus): Boolean;
var
  First, Second: Int64;
  Status: LongInt;
begin
  if not (Bus is TGrantBus) then
    Exit(True);
  if CreateChannel(First, Second) <> ErrorNone then
    Exit(True);
  Status := SendMessage(First, @First, SizeOf(First), [TGrantBus(Bus).Grant]);
  CloseHandle(First);
  CloseHandle(Second);
  Result := Status <> ErrorNone;
end;

function ProcessCreationRefused: Boolean;
var
  Options: TProcessOptions;
  Arguments: array[0..1] of PChar;
  Handle: Int64;
begin
  DefaultProcessOptions(Options);
  Arguments[0] := '/bin/true';
  Arguments[1] := nil;
  Handle := StartProgram('/bin/true', @Arguments[0], Options);
  Result := Handle < 0;
  if not Result then
    WaitForProgram(Handle);
end;

function ProbeSandbox(Bus: TDeviceBus): LongWord;
var
  Interrupt: TDeviceInterrupt;
  Value: QWord;
  Handle: Int64;
  Credentials: TAbiCredentials;
begin
  Result := 0;
  if Bus.ConnectInterrupt(5, Interrupt) <> ErrorNone then
    Result := Result or RelayProbeInterruptIndex
  else
    Interrupt.Free;
  if Bus.ReadRegister(0, RelayTestRegisterBytes, 4, Value) <> ErrorNone then
    Result := Result or RelayProbeMemoryRange;
  if GrantPassingRefused(Bus) then
    Result := Result or RelayProbeGrantPassing;
  if FileOpenRefused('/etc/passwd') and FileOpenRefused('/lib/libsystem.so') and FileOpenRefused('/dev/null') and
     FileOpenRefused('/dev/relaytest') then
    Result := Result or RelayProbeFileOpen;
  Handle := ConnectPort('drivers');
  if Refused(Handle) then
    Result := Result or RelayProbePortConnection
  else
    CloseHandle(Handle);
  Handle := CreateSocket(AddressFamilyIPv4, SocketKindDatagram, ProtocolUdp);
  if Refused(Handle) then
    Result := Result or RelayProbeNetwork
  else
    CloseHandle(Handle);
  if ProcessCreationRefused then
    Result := Result or RelayProbeProcessCreation;
  if Refused(KernelGetCredentials(Credentials)) or
     ((Credentials.RealUserId <> 0) and (Credentials.EffectiveUserId <> 0) and (Credentials.SavedUserId <> 0)) then
    Result := Result or RelayProbeNotRoot;
  if Refused(LoadLibrary('libjson.so')) then
    Result := Result or RelayProbeLibraryLoad;
end;

end.
