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
  The firmware's error injection (EINJ, ACPI 6.5, 18.6), for tests only:
  off unless the kernel option einj=on is given, and then only for root
  through /dev/hardwareerrors (ControlHardwareErrorsInject).

  As Linux's einj-core.c (behaviour only): BEGIN_OPERATION; the error
  type, through SET_ERROR_TYPE_WITH_ADDRESS's parameter block where the
  table has it (ACPI 5: type, flags, APIC id, memory address and range,
  PCIe segment/bus/device/function) or SET_ERROR_TYPE; EXECUTE_OPERATION
  until CHECK_BUSY_STATUS clears; GET_COMMAND_STATUS; then the trigger
  table's TRIGGER_ERROR actions (GET_TRIGGER_TABLE gives where it is);
  END_OPERATION. GET_ERROR_TYPE says which types the firmware offers.
}
unit Io.ErrorInjection;

{$mode objfpc}
{$pointermath on}

interface

procedure StartErrorInjection;
function ErrorInjectionWasFound: Boolean;
function ErrorInjectionIsEnabled: Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.DeviceMapping,
  Firmware.Acpi,
  Firmware.ApeiTables,
  Kernel.Clock,
  Kernel.Mutex,
  Kernel.Options,
  Debug.Output,
  Io.ApeiRegisters,
  Io.HardwareErrorRecords,
  Io.HardwareErrorsDevice;

const
  OperationBusy = 1;
  StatusSuccess = 0;
  StatusFailed = 1;
  StatusInvalid = 2;
  { SET_ERROR_TYPE_WITH_ADDRESS flags. }
  ParameterProcessor = 1;
  ParameterMemory = 2;
  ParameterPciExpress = 4;
  ParameterBlockLength = 36;
  OperationTimeoutNanoseconds = QWord(1000000000);
  MaximumTriggerTableLength = 4096;

type
  TParameterBlock = packed record
    ErrorType: LongWord;
    VendorExtension: LongWord;
    Flags: LongWord;
    ApicId: LongWord;
    MemoryAddress: QWord;
    MemoryRange: QWord;
    PciExpressFunction: LongWord;
  end;
  PParameterBlock = ^TParameterBlock;

var
  Prepared: TPreparedActions;
  Found: Boolean;
  Enabled: Boolean;
  Parameters: PParameterBlock;
  Available: LongWord;
  Lock: TMutex;

function ErrorInjectionWasFound: Boolean;
begin
  Result := Found;
end;

function ErrorInjectionIsEnabled: Boolean;
begin
  Result := Enabled;
end;

function Trigger(TableAddress: QWord): Boolean;
var
  Header: PByte;
  Table: PByte;
  Length: LongWord;
  Triggers: TPreparedActions;
  Context: TApeiContext;
begin
  Result := False;
  Header := MapDeviceMemory(TableAddress, 16);
  if Header = nil then
    Exit;
  Length := TriggerTableLength(Header);
  UnmapDeviceMemory(Header, 16);
  if (Length < 16) or (Length > MaximumTriggerTableLength) then
    Exit;
  Table := MapDeviceMemory(TableAddress, Length);
  if Table = nil then
    Exit;
  if ParseTriggerTable(Table, Length, Triggers.Actions) and PrepareApeiActions(Triggers) then
  begin
    ZeroMemory(@Context, SizeOf(Context));
    Result := RunApeiAction(Triggers, EinjTriggerError, Context) = ApeiDone;
  end
  else
    { No trigger actions: the error is already in. }
    Result := Triggers.Actions.Count = 0;
  UnmapDeviceMemory(Table, Length);
end;

function InjectLocked(var Injection: TAbiHardwareErrorInjection): LongInt;
var
  Context: TApeiContext;
  Deadline: QWord;
begin
  ZeroMemory(@Context, SizeOf(Context));
  if RunOptionalApeiAction(Prepared, EinjBeginOperation, Context) <> ApeiDone then
    Exit(ErrorIo);
  Context.Value := Injection.Kind;
  if Parameters <> nil then
  begin
    Parameters^.ErrorType := Injection.Kind;
    Parameters^.Flags := 0;
    if Injection.Targeted <> 0 then
      case Injection.Kind of
        HardwareErrorInjectProcessorCorrectable, HardwareErrorInjectProcessorUncorrectable,
        HardwareErrorInjectProcessorFatal:
          begin
            Parameters^.ApicId := LongWord(Injection.Address);
            Parameters^.Flags := ParameterProcessor;
          end;
        HardwareErrorInjectMemoryCorrectable, HardwareErrorInjectMemoryUncorrectable,
        HardwareErrorInjectMemoryFatal:
          begin
            Parameters^.MemoryAddress := Injection.Address;
            Parameters^.MemoryRange := Injection.Mask;
            Parameters^.Flags := ParameterMemory;
          end;
        HardwareErrorInjectPciExpressCorrectable, HardwareErrorInjectPciExpressUncorrectable,
        HardwareErrorInjectPciExpressFatal:
          begin
            Parameters^.PciExpressFunction := (LongWord(Injection.PciSegment) shl 24) or
              (LongWord(Injection.PciBus) shl 16) or (LongWord(Injection.PciDevice) shl 11) or
              (LongWord(Injection.PciFunction) shl 8);
            Parameters^.Flags := ParameterPciExpress;
          end;
      end;
  end
  else if RunApeiAction(Prepared, EinjSetErrorType, Context) <> ApeiDone then
    Exit(ErrorIo);
  if RunApeiAction(Prepared, EinjExecuteOperation, Context) <> ApeiDone then
    Exit(ErrorIo);
  Deadline := ClockNanoseconds + OperationTimeoutNanoseconds;
  repeat
    if RunApeiAction(Prepared, EinjCheckBusyStatus, Context) <> ApeiDone then
      Exit(ErrorIo);
    if (Context.Value and OperationBusy) = 0 then
      Break;
    if ClockNanoseconds > Deadline then
      Exit(ErrorTimedOut);
    StallApeiMicroseconds(1);
  until False;
  if RunApeiAction(Prepared, EinjGetCommandStatus, Context) <> ApeiDone then
    Exit(ErrorIo);
  case Context.Value of
    StatusSuccess: ;
    StatusFailed: Exit(ErrorBusy);
    StatusInvalid: Exit(ErrorInvalidArgument);
  else
    Exit(ErrorIo);
  end;
  if RunApeiAction(Prepared, EinjGetTriggerTable, Context) <> ApeiDone then
    Exit(ErrorIo);
  if not Trigger(Context.Value) then
    Exit(ErrorIo);
  if RunOptionalApeiAction(Prepared, EinjEndOperation, Context) <> ApeiDone then
    Exit(ErrorIo);
  Result := ErrorNone;
end;

function Inject(var Injection: TAbiHardwareErrorInjection): LongInt;
begin
  Injection.Available := Available;
  { Exactly one type, one the firmware offers. }
  if (Injection.Kind = 0) and (Injection.Targeted = 0) then
    Exit(ErrorNone);
  if ((Injection.Kind and (Injection.Kind - 1)) <> 0) or ((Injection.Kind and Available) = 0) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(Lock);
  Result := InjectLocked(Injection);
  ReleaseMutex(Lock);
  DebugBeginMessage;
  DebugWriteTag('hardware');
  DebugWrite('error injection of type 0x');
  DebugWriteHex(Injection.Kind, 1);
  if Result = ErrorNone then
    DebugWriteLine(' done')
  else
    DebugWriteLine(' failed');
  DebugEndMessage;
end;

procedure ContributeSummary(var Summary: TAbiHardwareErrorSummary);
begin
  if Found then
    Summary.FirmwareTables := Summary.FirmwareTables or FirmwareErrorTableEinj;
  if Enabled then
    Summary.FirmwareTables := Summary.FirmwareTables or FirmwareErrorTableEinjEnabled;
end;

procedure StartErrorInjection;
var
  Table: PAcpiTableHeader;
  Context: TApeiContext;
  Index: LongWord;
begin
  RegisterSummaryContributor(@ContributeSummary);
  Table := FindAcpiTable('EINJ', 0);
  if Table = nil then
    Exit;
  Found := True;
  if not KernelOptionIsSet('einj=on') then
    Exit;
  if not ParseEinj(PByte(Table), Table^.Length, Prepared.Actions) or not PrepareApeiActions(Prepared) then
    Exit;
  ZeroMemory(@Context, SizeOf(Context));
  if RunApeiAction(Prepared, EinjGetErrorType, Context) <> ApeiDone then
    Exit;
  Available := LongWord(Context.Value);
  for Index := 1 to Prepared.Actions.Count do
    if Prepared.Actions.Instructions[Index - 1].Action = EinjSetErrorTypeWithAddress then
    begin
      Parameters := PParameterBlock(MapDeviceMemory(Prepared.Actions.Instructions[Index - 1].Register.Address,
        ParameterBlockLength));
      Break;
    end;
  InitializeMutex(Lock);
  Enabled := True;
  SetHardwareErrorInjector(@Inject);
  DebugBeginMessage;
  DebugWriteTag('hardware');
  DebugWrite('error injection on (einj=on), types 0x');
  DebugWriteHex(Available, 1);
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
