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
  The relay test device: a device made of kernel memory, driven by the
  user-mode test driver (/lib/drivers/relaytest.so) through a relay, so
  that every part of a user-mode driver's life can be tried anywhere
  (make user-mode-driver-test). Made only with the kernel option
  driver.test=on; its class device is /dev/relaytest.

  Its "hardware": resource 0, 16 bytes of registers (status, data,
  count; RelayTestRegister*), too small to map, so reached through
  grant calls; resource 1, a level-triggered interrupt line raised in
  software. A client raises it (ControlRelayTestRaise, which the relay
  answers itself, like a device would interrupt): the value goes into
  the data register, the line asserts, and while the source is
  unmasked the source's handler runs (InterruptSourceFired, the path a
  real line's handler takes). The driver clears the line by writing 1
  to the status register, and acknowledges.

  The other requests (ControlRelayTest*, reads and writes) go to the
  driver; it is the user-mode twin of the I/O self test's driver
  (Kernel.IoSelfTest): it holds reads until data arrives (a write, or a
  raised interrupt), completes later, and honours cancels and deadlines.
}
unit Relay.TestDevice;

{$mode objfpc}

interface

{ Makes the test device and its relay when driver.test=on. }
procedure StartRelayTestDeviceIfAsked;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Kernel.Options,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Relay.Types,
  Relay.Interrupts,
  Relay.Devices;

type
  TTestHardware = record
    Lock: TSpinLock;
    Status: LongWord;
    Data: LongWord;
    Count: LongWord;
    Masked: Boolean;
    Source: TInterruptSource;
  end;

var
  Hardware: TTestHardware;
  SourceOperations: TInterruptSourceOperations;

procedure MaskLine(Context: Pointer);
begin
  { Called from the handler too: a plain store, no lock. }
  Hardware.Masked := True;
end;

procedure UnmaskLine(Context: Pointer);
begin
  Hardware.Masked := False;
end;

function LineIsAsserting(Context: Pointer): Boolean;
begin
  Result := (Hardware.Status and 1) <> 0;
end;

procedure Describe(Context: Pointer; var Description: TAbiGrantDescription);
begin
  CopyText(@Description.Identifier[0], 'relaytest', DriverIdentifierLength);
  Description.ResourceCount := 2;
  Description.Resources[0].Kind := GrantResourceMemory;
  Description.Resources[0].Length := RelayTestRegisterBytes;
  Description.Resources[1].Kind := GrantResourceInterrupt;
  Description.Resources[1].Flags := GrantResourceLevelTriggered;
  Description.Resources[1].Length := 1;
end;

function RegisterInRange(Index: LongWord; Offset: QWord; Width: LongWord): Boolean;
begin
  Result := (Index = 0) and (Offset < RelayTestRegisterBytes) and (Width <= RelayTestRegisterBytes - Offset);
end;

function ReadRegister(Context: Pointer; Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Value := 0;
  if not RegisterInRange(Index, Offset, Width) or (Width <> 4) then
    Exit(ErrorInvalidArgument);
  case Offset of
    RelayTestRegisterStatus: Value := Hardware.Status;
    RelayTestRegisterData: Value := Hardware.Data;
    RelayTestRegisterCount: Value := Hardware.Count;
  end;
  Result := ErrorNone;
end;

function WriteRegister(Context: Pointer; Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
var
  PreviousLevel: TPriorityLevel;
begin
  if not RegisterInRange(Index, Offset, Width) or (Width <> 4) then
    Exit(ErrorInvalidArgument);
  if Offset <> RelayTestRegisterStatus then
    Exit(ErrorAccessDenied);
  PreviousLevel := AcquireSpinLock(Hardware.Lock);
  { Write 1 to clear. }
  Hardware.Status := Hardware.Status and not LongWord(Value);
  ReleaseSpinLock(Hardware.Lock, PreviousLevel);
  Result := ErrorNone;
end;

function InterruptSourceOf(Context: Pointer; Index: LongWord): PInterruptSource;
begin
  if Index = 1 then
    Result := @Hardware.Source
  else
    Result := nil;
end;

procedure ResetDevice(Context: Pointer);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Hardware.Lock);
  Hardware.Status := 0;
  Hardware.Data := 0;
  Hardware.Masked := True;
  ReleaseSpinLock(Hardware.Lock, PreviousLevel);
end;

procedure RaiseLine(Value: LongWord);
var
  PreviousLevel: TPriorityLevel;
  Fire: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Hardware.Lock);
  Hardware.Data := Value;
  Hardware.Status := Hardware.Status or 1;
  Inc(Hardware.Count);
  Fire := not Hardware.Masked;
  ReleaseSpinLock(Hardware.Lock, PreviousLevel);
  if Fire then
    InterruptSourceFired(@Hardware.Source);
end;

function ClassControl(Context: Pointer; Code, Argument: QWord; out Information: Int64): LongInt;
begin
  Information := 0;
  if Code <> ControlRelayTestRaise then
    Exit(ErrorUnsupported);
  RaiseLine(LongWord(Argument));
  Result := ErrorNone;
end;

procedure StartRelayTestDeviceIfAsked;
var
  Value: array[0..15] of Char;
  Device: TRelayedDevice;
begin
  if not GetKernelOptionValue('driver.test', @Value[0], SizeOf(Value)) or not TextIsEqual(@Value[0], 'on') then
    Exit;
  FillMemory(@Hardware, SizeOf(Hardware), 0);
  InitializeSpinLock(Hardware.Lock);
  Hardware.Masked := True;
  SourceOperations.Mask := @MaskLine;
  SourceOperations.Unmask := @UnmaskLine;
  SourceOperations.IsAsserting := @LineIsAsserting;
  Hardware.Source.Operations := @SourceOperations;
  Hardware.Source.LevelTriggered := True;
  FillMemory(@Device, SizeOf(Device), 0);
  Device.Describe := @Describe;
  Device.ReadRegister := @ReadRegister;
  Device.WriteRegister := @WriteRegister;
  Device.InterruptSource := @InterruptSourceOf;
  Device.Reset := @ResetDevice;
  Device.ClassControl := @ClassControl;
  CreateRelay('relaytest', 'relaytest.so', 'relaytest', 'relaytest', Device);
end;

end.
