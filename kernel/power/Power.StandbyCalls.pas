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
  The low power S0 idle device's functions ("LPS0", the PNP0D80 device
  modern standby firmware describes): which _DSM functions are called,
  in which order, around suspend to idle.

  The device's _DSM has up to three sets of functions, each under a
  UUID of its own, each with function 0 answering which of them it has
  (bit N: function N; bit 0 must be set for any to count):
  - Microsoft's (11E00D56-CE64-47CE-837B-1F898F9AA461, revision 0):
    3 display off, 4 display on, 5 entry, 6 exit, 7 modern standby
    entry, 8 modern standby exit;
  - AMD's (E3F32452-FEBC-43CE-9039-932122D37721, revision 0), on AMD
    processors: 2 entry, 3 exit, 4 display off, 5 display on;
  - Intel's (C4EB40A0-6CD2-11E2-BCFD-0800200C9A66, revision 1),
    elsewhere: 3 display off, 4 display on, 5 entry, 6 exit.
  The firmware uses them to quiet what the operating system does not
  own (the embedded controller's polling, the panel's power rails, the
  keyboard's lights) before the processor package goes to its deepest
  state.

  The order is Linux's (drivers/acpi/x86/s2idle.c, read for behaviour
  only). Going in, after every device is suspended:
    display off (vendor, then Microsoft); on AMD the AMD entry; then
    Microsoft's modern standby entry and entry; elsewhere the vendor's
    entry.
  Coming out, before the devices resume:
    Microsoft's modern standby exit; the vendor's exit; Microsoft's
    exit; display on (Microsoft, then the vendor).
  A function the device does not list is skipped.

  Plain Pascal (the order host tested by tools/LaptopPlatformTest).
}
unit Power.StandbyCalls;

{$mode objfpc}

interface

type
  TStandbyFunctionSet = (StandbySetMicrosoft, StandbySetAmd, StandbySetIntel);
  TStandbyUuid = array[0..15] of Byte;

  TStandbyCall = record
    FunctionSet: TStandbyFunctionSet;
    FunctionIndex: Byte;
    Name: PChar;
  end;

  TStandbyPlan = record
    Count: Integer;
    Calls: array[0..7] of TStandbyCall;
  end;

const
  { As _DSM takes them: the first three fields little endian. }
  MicrosoftStandbyUuid: TStandbyUuid = ($56, $0D, $E0, $11, $64, $CE, $CE, $47, $83, $7B, $1F, $89, $8F, $9A,
    $A4, $61);
  AmdStandbyUuid: TStandbyUuid = ($52, $24, $F3, $E3, $BC, $FE, $CE, $43, $90, $39, $93, $21, $22, $D3, $77, $21);
  IntelStandbyUuid: TStandbyUuid = ($A0, $40, $EB, $C4, $D2, $6C, $E2, $11, $BC, $FD, $08, $00, $20, $0C, $9A,
    $66);

  MicrosoftDisplayOff = 3;
  MicrosoftDisplayOn = 4;
  MicrosoftEntry = 5;
  MicrosoftExit = 6;
  MicrosoftModernStandbyEntry = 7;
  MicrosoftModernStandbyExit = 8;
  AmdEntry = 2;
  AmdExit = 3;
  AmdDisplayOff = 4;
  AmdDisplayOn = 5;
  IntelDisplayOff = 3;
  IntelDisplayOn = 4;
  IntelEntry = 5;
  IntelExit = 6;

{ Whether a function 0 answer lists any function (bit 0 set). }
function StandbyMaskIsValid(Mask: QWord): Boolean;
function StandbyFunctionIsListed(Mask: QWord; FunctionIndex: Byte): Boolean;
{ The calls going in (Entering) or coming out, given what function 0
  answered for Microsoft's set and the vendor's (AMD's on an AMD
  processor, else Intel's); a mask that is not valid lists nothing. }
procedure PlanStandbyCalls(Entering: Boolean; MicrosoftMask, VendorMask: QWord; IsAmd: Boolean;
  out Plan: TStandbyPlan);
function StandbyRevision(FunctionSet: TStandbyFunctionSet): LongWord;
function StandbySetName(FunctionSet: TStandbyFunctionSet): PChar;

implementation

function StandbyMaskIsValid(Mask: QWord): Boolean;
begin
  Result := (Mask and 1) <> 0;
end;

function StandbyFunctionIsListed(Mask: QWord; FunctionIndex: Byte): Boolean;
begin
  Result := StandbyMaskIsValid(Mask) and (FunctionIndex < 64) and ((Mask and (QWord(1) shl FunctionIndex)) <> 0);
end;

procedure AddCall(var Plan: TStandbyPlan; Mask: QWord; FunctionSet: TStandbyFunctionSet; FunctionIndex: Byte;
  Name: PChar);
begin
  if not StandbyFunctionIsListed(Mask, FunctionIndex) or (Plan.Count > High(Plan.Calls)) then
    Exit;
  Plan.Calls[Plan.Count].FunctionSet := FunctionSet;
  Plan.Calls[Plan.Count].FunctionIndex := FunctionIndex;
  Plan.Calls[Plan.Count].Name := Name;
  Inc(Plan.Count);
end;

procedure PlanStandbyCalls(Entering: Boolean; MicrosoftMask, VendorMask: QWord; IsAmd: Boolean;
  out Plan: TStandbyPlan);
var
  VendorSet: TStandbyFunctionSet;
begin
  Plan.Count := 0;
  if IsAmd then
    VendorSet := StandbySetAmd
  else
    VendorSet := StandbySetIntel;
  if Entering then
  begin
    if IsAmd then
      AddCall(Plan, VendorMask, VendorSet, AmdDisplayOff, 'display off')
    else
      AddCall(Plan, VendorMask, VendorSet, IntelDisplayOff, 'display off');
    AddCall(Plan, MicrosoftMask, StandbySetMicrosoft, MicrosoftDisplayOff, 'display off');
    if IsAmd then
      AddCall(Plan, VendorMask, VendorSet, AmdEntry, 'entry');
    AddCall(Plan, MicrosoftMask, StandbySetMicrosoft, MicrosoftModernStandbyEntry, 'modern standby entry');
    AddCall(Plan, MicrosoftMask, StandbySetMicrosoft, MicrosoftEntry, 'entry');
    if not IsAmd then
      AddCall(Plan, VendorMask, VendorSet, IntelEntry, 'entry');
  end
  else
  begin
    AddCall(Plan, MicrosoftMask, StandbySetMicrosoft, MicrosoftModernStandbyExit, 'modern standby exit');
    if IsAmd then
      AddCall(Plan, VendorMask, VendorSet, AmdExit, 'exit')
    else
      AddCall(Plan, VendorMask, VendorSet, IntelExit, 'exit');
    AddCall(Plan, MicrosoftMask, StandbySetMicrosoft, MicrosoftExit, 'exit');
    AddCall(Plan, MicrosoftMask, StandbySetMicrosoft, MicrosoftDisplayOn, 'display on');
    if IsAmd then
      AddCall(Plan, VendorMask, VendorSet, AmdDisplayOn, 'display on')
    else
      AddCall(Plan, VendorMask, VendorSet, IntelDisplayOn, 'display on');
  end;
end;

function StandbyRevision(FunctionSet: TStandbyFunctionSet): LongWord;
begin
  if FunctionSet = StandbySetIntel then
    Result := 1
  else
    Result := 0;
end;

function StandbySetName(FunctionSet: TStandbyFunctionSet): PChar;
begin
  case FunctionSet of
    StandbySetMicrosoft: Result := 'Microsoft';
    StandbySetAmd: Result := 'AMD';
  else
    Result := 'Intel';
  end;
end;

end.
