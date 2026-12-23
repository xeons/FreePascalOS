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
  Making relays, and the user-mode driver support as a whole.

  InitializeUserModeDrivers registers the object types (grants,
  interrupt objects), opens the driver service's port and makes
  /dev/relays. CreateRelay binds a relay to a device: what owns the
  device (the relay test device now, a device node's binding later)
  passes its TRelayedDevice, the driver to run (its name and library
  under /lib/drivers) and the class device's name; the relay makes the
  class device at once (clients may open it while the driver starts;
  their requests wait) and its worker asks the driver service for a
  host.
}
unit Relay.Devices;

{$mode objfpc}

interface

uses
  Relay.Types;

procedure InitializeUserModeDrivers;
{ nil if memory ran out, the name is taken or the table is full. }
function CreateRelay(DriverName, LibraryName, DeviceName, Identifier: PChar;
  const Device: TRelayedDevice): PRelay;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.SpinLock,
  Io.Manager,
  Relay.Admin,
  Relay.Grants,
  Relay.Interrupts,
  Relay.Options,
  Relay.Registry,
  Relay.Requests,
  Relay.Service,
  Relay.Trace,
  Relay.Worker,
  Debug.Output;

const
  DefaultHostMemoryLimit = 64 * 1024 * 1024;

procedure InitializeUserModeDrivers;
begin
  InitializeDeviceGrants;
  InitializeInterruptObjects;
  StartRelayService;
  CreateRelayAdminDevice;
end;

function CreateRelay(DriverName, LibraryName, DeviceName, Identifier: PChar;
  const Device: TRelayedDevice): PRelay;
begin
  Result := PRelay(AllocateZeroedKernelMemory(SizeOf(TRelay)));
  if Result = nil then
    Exit;
  Result^.ReceiveBuffer := AllocateKernelMemory(MaximumMessageBytes);
  if Result^.ReceiveBuffer = nil then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  CopyText(@Result^.DriverName[0], DriverName, DriverNameLength);
  CopyText(@Result^.LibraryName[0], LibraryName, DriverNameLength);
  CopyText(@Result^.DeviceName[0], DeviceName, DriverNameLength);
  CopyText(@Result^.Identifier[0], Identifier, DriverIdentifierLength);
  Result^.Device := Device;
  Result^.MemoryLimit := DefaultHostMemoryLimit;
  InitializeSpinLock(Result^.Lock);
  InitializeEvent(Result^.Work, EventKindSynchronization, False);
  InitializeRequestQueue(Result^.Replay);
  InitializeRequestQueue(Result^.Held);
  InitializeTrace(Result^.Trace);
  Result^.Phase := PhaseIdle;
  Result^.Device.Reset(Result^.Device.Context);
  ApplyDriverOptions(Result);
  if not RegisterRelay(Result) then
  begin
    FreeKernelMemory(Result^.ReceiveBuffer);
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Result^.ClassDevice := CreateRelayClassDevice(Result, DeviceName);
  if Result^.ClassDevice = nil then
  begin
    { Registered relays stay; this one just has no device to serve. }
    Result^.Phase := PhaseFailed;
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite('/dev/');
  DebugWrite(DeviceName);
  DebugWrite(' is driven from user mode by ');
  DebugWrite(DriverName);
  if Result^.CheckFlags <> 0 then
    DebugWrite(' (checked)');
  if Result^.Rules[0] <> #0 then
  begin
    DebugWrite(' (injecting ');
    DebugWrite(@Result^.Rules[0]);
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
  StartRelayWorker(Result);
end;

end.
