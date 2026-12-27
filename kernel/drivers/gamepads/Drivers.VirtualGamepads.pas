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
  Virtual game controllers, for tests: /dev/gamepadinjector (root's
  alone, rw-------).

  QEMU emulates no game controller, so tests make controllers of their
  own here (ControlGamepadInject, TAbiGamepadInjection): a controller
  speaking any of the protocols, with the vendor, product and version
  of the USB device it imitates (and reported as a USB device, so
  libraries match it as they would the real one), fed reports exactly
  as its interrupt IN endpoint would give them. They go through the
  same protocol code and the same Drivers.GamepadHosts as USB
  controllers; what the protocol sends the controller (handshakes,
  rumble, lights) is kept, up to VirtualOutputCapacity messages, for
  the test to read back.

  A virtual controller belongs to the open that made it: closing the
  injector disconnects them all.
}
unit Drivers.VirtualGamepads;

{$mode objfpc}
{$pointermath on}

interface

{ Creates /dev/gamepadinjector. }
procedure InitializeVirtualGamepads;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Io.Manager,
  Drivers.GamepadMessages,
  Drivers.GamepadProtocols,
  Drivers.GamepadHosts,
  Debug.Output;

const
  MaximumVirtualGamepads = 8;
  VirtualOutputCapacity = 16;
  OwnerOnly = $180;

type
  PVirtualGamepad = ^TVirtualGamepad;
  TVirtualGamepad = record
    Host: TGamepadHost;
    { The open that made it (nil: free). }
    Owner: Pointer;
    IsStarted: Boolean;
    OutputLock: TSpinLock;
    Outputs: array[0..VirtualOutputCapacity - 1] of TGamepadMessage;
    OutputStart: LongWord;
    OutputCount: LongWord;
  end;

var
  Pads: array[0..MaximumVirtualGamepads - 1] of PVirtualGamepad;
  TableLock: TSpinLock;

function KeepOutput(Host: PGamepadHost; const Message: TGamepadMessage): Boolean;
var
  Pad: PVirtualGamepad;
  PreviousLevel: TPriorityLevel;
begin
  Pad := PVirtualGamepad(Host^.Transport);
  PreviousLevel := AcquireSpinLock(Pad^.OutputLock);
  if Pad^.OutputCount = VirtualOutputCapacity then
  begin
    Pad^.OutputStart := (Pad^.OutputStart + 1) mod VirtualOutputCapacity;
    Dec(Pad^.OutputCount);
  end;
  Pad^.Outputs[(Pad^.OutputStart + Pad^.OutputCount) mod VirtualOutputCapacity] := Message;
  Inc(Pad^.OutputCount);
  ReleaseSpinLock(Pad^.OutputLock, PreviousLevel);
  Result := True;
end;

{ A free record (one never used, or stopped and done with), taken for
  Owner; -1 if none. }
function TakeFreePad(Owner: Pointer): LongInt;
var
  Index: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  Result := -1;
  PreviousLevel := AcquireSpinLock(TableLock);
  for Index := 0 to MaximumVirtualGamepads - 1 do
    if (Pads[Index] <> nil) and (Pads[Index]^.Owner = nil) and
       (not Pads[Index]^.IsStarted or HostIsIdle(@Pads[Index]^.Host)) then
    begin
      Pads[Index]^.Owner := Owner;
      Result := Index;
      Break;
    end;
  ReleaseSpinLock(TableLock, PreviousLevel);
end;

function PadOf(Owner: Pointer; Handle: LongInt): PVirtualGamepad;
begin
  Result := nil;
  if (Handle < 0) or (Handle >= MaximumVirtualGamepads) or (Pads[Handle] = nil) or
     (Pads[Handle]^.Owner <> Owner) then
    Exit;
  Result := Pads[Handle];
end;

function ConnectVirtual(Owner: Pointer; var Injection: TAbiGamepadInjection): LongInt;
var
  Device: TGamepadDevice;
  Handle: LongInt;
  Pad: PVirtualGamepad;
  Descriptor: PByte;
begin
  Injection.Name[GamepadNameLength - 1] := #0;
  if Injection.DataLength > GamepadInjectionDataLength then
    Exit(ErrorInvalidArgument);
  Descriptor := nil;
  if Injection.DataLength > 0 then
    Descriptor := @Injection.Data[0];
  if not StartGamepadDevice(Device, Injection.Protocol, GamepadBusUsb, Injection.Vendor, Injection.Product,
       Injection.Version, @Injection.Name[0], Descriptor, Injection.DataLength) then
    Exit(ErrorInvalidArgument);
  Handle := TakeFreePad(Owner);
  if Handle < 0 then
    Exit(ErrorBusy);
  Pad := Pads[Handle];
  Pad^.OutputStart := 0;
  Pad^.OutputCount := 0;
  if not StartGamepadHost(@Pad^.Host, Device, @KeepOutput, Pad) then
  begin
    Pad^.Owner := nil;
    Exit(ErrorBusy);
  end;
  Pad^.IsStarted := True;
  Injection.Handle := Handle;
  Injection.Slot := Pad^.Host.Slot;
  Result := ErrorNone;
end;

function ReadVirtualOutput(Pad: PVirtualGamepad; var Injection: TAbiGamepadInjection): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Message: TGamepadMessage;
  HasMessage: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Pad^.OutputLock);
  HasMessage := Pad^.OutputCount > 0;
  if HasMessage then
  begin
    Message := Pad^.Outputs[Pad^.OutputStart];
    Pad^.OutputStart := (Pad^.OutputStart + 1) mod VirtualOutputCapacity;
    Dec(Pad^.OutputCount);
  end;
  ReleaseSpinLock(Pad^.OutputLock, PreviousLevel);
  Injection.DataLength := 0;
  if HasMessage then
  begin
    CopyMemory(@Injection.Data[0], @Message.Data[0], Message.Length);
    Injection.DataLength := Message.Length;
    { How it went: the transport, and the report id of a HID report. }
    Injection.Protocol := Ord(Message.Transport);
    Injection.Version := Message.ReportId;
  end;
  Result := ErrorNone;
end;

function Inject(Owner: Pointer; var Request: TIoRequest): LongInt;
var
  Injection: PAbiGamepadInjection;
  Pad: PVirtualGamepad;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiGamepadInjection)) then
    Exit(ErrorInvalidArgument);
  Injection := PAbiGamepadInjection(Request.Buffer);
  if Injection^.Operation = GamepadInjectConnect then
    Exit(ConnectVirtual(Owner, Injection^));
  Pad := PadOf(Owner, Injection^.Handle);
  if Pad = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  case Injection^.Operation of
    GamepadInjectReport:
      if (Injection^.DataLength = 0) or (Injection^.DataLength > GamepadInjectionDataLength) then
        Result := ErrorInvalidArgument
      else
      begin
        TakeHostReport(@Pad^.Host, @Injection^.Data[0], Injection^.DataLength);
        Injection^.Slot := Pad^.Host.Slot;
      end;
    GamepadInjectDisconnect:
      begin
        StopGamepadHost(@Pad^.Host);
        Pad^.Owner := nil;
      end;
    GamepadInjectReadOutput:
      Result := ReadVirtualOutput(Pad, Injection^);
  else
    Result := ErrorInvalidArgument;
  end;
end;

function OpenInjector(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  { The open itself is the owner of what it makes. }
  Request.OpenFile^.Context := Request.OpenFile;
  Result := ErrorNone;
end;

function CloseInjector(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Index: Integer;
begin
  for Index := 0 to MaximumVirtualGamepads - 1 do
    if (Pads[Index] <> nil) and (Pads[Index]^.Owner = Request.OpenFile^.Context) then
    begin
      StopGamepadHost(@Pads[Index]^.Host);
      Pads[Index]^.Owner := nil;
    end;
  Request.OpenFile^.Context := nil;
  Result := ErrorNone;
end;

function ControlInjector(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Request.Information := 0;
  if Request.ControlCode <> ControlGamepadInject then
    Exit(ErrorUnsupported);
  Result := Inject(Request.OpenFile^.Context, Request);
end;

procedure InitializeVirtualGamepads;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
  Index: Integer;
begin
  { The hosts' thread and lock, which no USB or Bluetooth transport may
    have set up yet (theirs are modules). }
  InitializeGamepadHosts;
  InitializeSpinLock(TableLock);
  { Allocated once and never freed: a stopped host stays registered with
    the sending thread. }
  for Index := 0 to MaximumVirtualGamepads - 1 do
  begin
    Pads[Index] := PVirtualGamepad(AllocateZeroedKernelMemory(SizeOf(TVirtualGamepad)));
    if Pads[Index] <> nil then
      InitializeSpinLock(Pads[Index]^.OutputLock);
  end;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenInjector;
  Dispatch[IoFunctionClose] := @CloseInjector;
  Dispatch[IoFunctionControl] := @ControlInjector;
  Driver := CreateDriver('gamepadinjector', Dispatch);
  if CreateDevice(Driver, 'gamepadinjector', DeviceKindCharacter, OwnerOnly, 0) = nil then
    DebugWriteLine('[input] could not create /dev/gamepadinjector');
end;

end.
