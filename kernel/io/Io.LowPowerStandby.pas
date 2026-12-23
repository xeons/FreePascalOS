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
  The low power S0 idle device (PNP0D80, "LPS0"): the firmware's side
  of modern standby.

  Found once (the first time it is asked for, on the suspend thread):
  the first device with PNP0D80 as its _HID or a _CID. Its _DSM is
  asked function 0 under Microsoft's UUID and under the vendor's (AMD's
  when the root complex is AMD's, Intel's otherwise); a set whose
  answer lacks bit 0 is not used. Logged:
    [standby] LPS0 device \_SB_.PEP_: Microsoft functions 0x1FF, AMD
    functions 0x3F
  RunStandbyCalls then makes the calls Power.StandbyCalls plans, going
  in or coming out, each logged with its outcome. A machine without the
  device (QEMU's) says so once and suspends to idle without it.
}
unit Io.LowPowerStandby;

{$mode objfpc}

interface

{ Looks for the device (once; later calls return what was found). }
function FindLowPowerStandbyDevice: Boolean;
{ The acpi-lps0 driver's list changed (docs/architecture/stop-and-start.md):
  the next suspend to idle looks for the device again. }
procedure ForgetLowPowerStandbyDevice;
{ The _DSM calls going in (Entering) or coming out. }
procedure RunStandbyCalls(Entering: Boolean);
{ Whether the vendor functions are AMD's (the root complex is AMD's). }
function PlatformIsAmd: Boolean;

implementation

uses
  Io.AcpiCoreDrivers,
  Firmware.AmlNamespace,
  Firmware.AcpiDeviceFunctions,
  Io.AcpiNamespace,
  Io.PlatformDevices,
  Io.Pci,
  Power.StandbyCalls,
  Debug.Output;

const
  AmdVendorId = $1022;

var
  Searched: Boolean = False;
  Device: PPlatformDevice = nil;
  MicrosoftMask: QWord = 0;
  VendorMask: QWord = 0;
  IsAmd: Boolean = False;

function PlatformIsAmd: Boolean;
var
  Root: PPciDevice;
begin
  Root := FindPciFunction(0, 0, 0, 0);
  Result := (Root <> nil) and (Root^.VendorId = AmdVendorId);
end;

function UuidOf(FunctionSet: TStandbyFunctionSet): TAcpiUuid;
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    case FunctionSet of
      StandbySetMicrosoft: Result[Index] := MicrosoftStandbyUuid[Index];
      StandbySetAmd: Result[Index] := AmdStandbyUuid[Index];
    else
      Result[Index] := IntelStandbyUuid[Index];
    end;
end;

{ Function 0's answer under FunctionSet (0 when there is none); the
  interpreter's lock held. }
function AskFunctions(FunctionSet: TStandbyFunctionSet): QWord;
var
  Uuid: TAcpiUuid;
begin
  Uuid := UuidOf(FunctionSet);
  if not EvaluateDeviceFunction(PAmlNode(Device^.Node), Uuid, StandbyRevision(FunctionSet), 0, Result) then
    Result := 0;
  if not StandbyMaskIsValid(Result) then
    Result := 0;
end;

procedure WriteFound;
begin
  DebugBeginMessage;
  DebugWriteTag('standby');
  if Device = nil then
    DebugWriteLine('no LPS0 device (PNP0D80): suspend to idle goes without the firmware''s modern standby calls')
  else
  begin
    DebugWrite('LPS0 device ');
    DebugWrite(@Device^.Path[0]);
    DebugWrite(' (');
    DebugWrite(@Device^.HardwareId[0]);
    DebugWrite('): Microsoft functions 0x');
    DebugWriteHex(MicrosoftMask, 1);
    if IsAmd then
      DebugWrite(', AMD functions 0x')
    else
      DebugWrite(', Intel functions 0x');
    DebugWriteHex(VendorMask, 1);
    if (MicrosoftMask = 0) and (VendorMask = 0) then
      DebugWrite(' (no function set answers: none called)');
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

procedure ForgetLowPowerStandbyDevice;
begin
  Searched := False;
  Device := nil;
  MicrosoftMask := 0;
  VendorMask := 0;
end;

function FindLowPowerStandbyDevice: Boolean;
begin
  if Searched then
    Exit(Device <> nil);
  Searched := True;
  IsAmd := PlatformIsAmd;
  { The device the acpi-lps0 driver has (Io.AcpiCoreDrivers). }
  if AcpiNamespaceIsLoaded then
    Device := AcpiDriverDevice(AcpiDriverLps0, 0);
  if (Device <> nil) and (Device^.Node = nil) then
    Device := nil;
  if Device <> nil then
  begin
    LockAmlInterpreter;
    MicrosoftMask := AskFunctions(StandbySetMicrosoft);
    if IsAmd then
      VendorMask := AskFunctions(StandbySetAmd)
    else
      VendorMask := AskFunctions(StandbySetIntel);
    UnlockAmlInterpreter;
  end;
  WriteFound;
  Result := Device <> nil;
end;

procedure RunStandbyCalls(Entering: Boolean);
var
  Plan: TStandbyPlan;
  Index: Integer;
  Uuid: TAcpiUuid;
  Answer: QWord;
  Answered: array[0..7] of Boolean;
begin
  if not FindLowPowerStandbyDevice then
    Exit;
  PlanStandbyCalls(Entering, MicrosoftMask, VendorMask, IsAmd, Plan);
  LockAmlInterpreter;
  for Index := 0 to Plan.Count - 1 do
  begin
    Uuid := UuidOf(Plan.Calls[Index].FunctionSet);
    Answered[Index] := EvaluateDeviceFunction(PAmlNode(Device^.Node), Uuid,
      StandbyRevision(Plan.Calls[Index].FunctionSet), Plan.Calls[Index].FunctionIndex, Answer);
  end;
  UnlockAmlInterpreter;
  { Logged after: a message may not be open while AML runs. }
  DebugBeginMessage;
  DebugWriteTag('standby');
  if Entering then
    DebugWrite('LPS0 calls going in:')
  else
    DebugWrite('LPS0 calls coming out:');
  if Plan.Count = 0 then
    DebugWrite(' none listed');
  for Index := 0 to Plan.Count - 1 do
  begin
    DebugWrite(' ');
    DebugWrite(StandbySetName(Plan.Calls[Index].FunctionSet));
    DebugWrite(' ');
    DebugWriteDecimal(Plan.Calls[Index].FunctionIndex);
    DebugWrite(' (');
    DebugWrite(Plan.Calls[Index].Name);
    if not Answered[Index] then
      DebugWrite(', no value');
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
