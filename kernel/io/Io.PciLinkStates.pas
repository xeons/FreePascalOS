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
  PCI Express link power states a driver turns off (Linux 7.3.7's
  drivers/pci/pcie/aspm.c: pci_disable_link_state, with
  pci_calc_aspm_disable_mask, pcie_config_aspm_link and
  pcie_config_aspm_l1ss). The kernel leaves ASPM as the firmware set it;
  a driver whose device misbehaves in a state (igc's I226 in L1.2) takes
  that state off its link. What is enabled is read from the two ends
  (Link Control's ASPM Control and the L1 PM Substates Control 1), the
  states asked for come off, and the result is written in Linux's
  order: ASPM off at the functions of the link's bus, then at the
  bridge; the substates cleared at the device, then at the bridge, and
  set again at the bridge, then the device; ASPM on again at the bridge,
  then the functions.
}
unit Io.PciLinkStates;

{$mode objfpc}

interface

uses
  Io.Pci;

const
  { PCIE_LINK_STATE_* (include/linux/pci.h). }
  PciLinkStateL0sUp = $01;
  PciLinkStateL0sDown = $02;
  PciLinkStateL0s = PciLinkStateL0sUp or PciLinkStateL0sDown;
  PciLinkStateL1 = $04;
  PciLinkStateL11 = $08;
  PciLinkStateL12 = $10;
  PciLinkStateL11PciPm = $20;
  PciLinkStateL12PciPm = $40;
  PciLinkStateClockPm = $80;
  PciLinkStateL1Substates = PciLinkStateL11 or PciLinkStateL11PciPm or PciLinkStateL12 or PciLinkStateL12PciPm;

{ pci_disable_link_state: States (PciLinkState*) off on the link above
  Device. False if Device has no PCI Express link to a bridge the
  kernel knows. Passive level. }
function PciDisableLinkStates(Device: PPciDevice; States: LongWord): Boolean;

implementation

uses
  Io.DmaAliases;

const
  ExtendedCapabilityL1Substates = $1E;
  L1SubstatesControl1 = $08;
  L1SubstatesPciPmL12 = $00000001;
  L1SubstatesPciPmL11 = $00000002;
  L1SubstatesAspmL12 = $00000004;
  L1SubstatesAspmL11 = $00000008;
  L1SubstatesMask = $0000000F;
  LinkControlAspmL0s = $0001;
  LinkControlAspmL1 = $0002;
  LinkControlAspmMask = $0003;

procedure SetAspmControl(Device: PPciDevice; Value: Word);
var
  Capability: Word;
begin
  Capability := FindPciCapability(Device, PciCapabilityExpress);
  if Capability = 0 then
    Exit;
  PciWrite16(Device, Capability + PciExpressLinkControl,
    (PciRead16(Device, Capability + PciExpressLinkControl) and not LinkControlAspmMask) or Value);
end;

function AspmControl(Device: PPciDevice): Word;
var
  Capability: Word;
begin
  Capability := FindPciCapability(Device, PciCapabilityExpress);
  if Capability = 0 then
    Exit(0);
  Result := PciRead16(Device, Capability + PciExpressLinkControl) and LinkControlAspmMask;
end;

procedure SetSubstates(Device: PPciDevice; Capability: Word; Value: LongWord);
begin
  PciWrite32(Device, Capability + L1SubstatesControl1,
    (PciRead32(Device, Capability + L1SubstatesControl1) and not L1SubstatesMask) or Value);
end;

{ The functions on Device's bus (the link's downstream side). }
function LinkFunctionCount(Device: PPciDevice; var Functions: array of PPciDevice): Integer;
var
  Index: Integer;
  Candidate: PPciDevice;
begin
  Result := 0;
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Candidate := PciDeviceAt(Index);
    if (Candidate^.Segment = Device^.Segment) and (Candidate^.Bus = Device^.Bus) and not Candidate^.Removed and
      (Result <= High(Functions)) then
    begin
      Functions[Result] := Candidate;
      Inc(Result);
    end;
  end;
end;

function PciDisableLinkStates(Device: PPciDevice; States: LongWord): Boolean;
var
  Parent: PPciDevice;
  Functions: array[0..31] of PPciDevice;
  FunctionCount: Integer;
  Index: Integer;
  ChildSubstates: Word;
  ParentSubstates: Word;
  ChildControl: Word;
  ParentControl: Word;
  Control1: LongWord;
  Enabled: LongWord;
  Disable: LongWord;
  State: LongWord;
  Upstream: Word;
  Downstream: Word;
  Value: LongWord;
begin
  Result := False;
  Parent := PciBridgeAbove(Device^.Segment, Device^.Bus);
  if (Parent = nil) or (FindPciCapability(Device, PciCapabilityExpress) = 0) or
    (FindPciCapability(Parent, PciCapabilityExpress) = 0) then
    Exit;
  ChildSubstates := FindPciExtendedCapability(Device, ExtendedCapabilityL1Substates);
  ParentSubstates := FindPciExtendedCapability(Parent, ExtendedCapabilityL1Substates);
  { What the link has enabled now. }
  ChildControl := AspmControl(Device);
  ParentControl := AspmControl(Parent);
  Enabled := 0;
  if (ChildControl and LinkControlAspmL0s) <> 0 then
    Enabled := Enabled or PciLinkStateL0sUp;
  if (ParentControl and LinkControlAspmL0s) <> 0 then
    Enabled := Enabled or PciLinkStateL0sDown;
  if (ChildControl and ParentControl and LinkControlAspmL1) <> 0 then
    Enabled := Enabled or PciLinkStateL1;
  if (ChildSubstates <> 0) and (ParentSubstates <> 0) then
  begin
    Control1 := PciRead32(Device, ChildSubstates + L1SubstatesControl1);
    if (Control1 and L1SubstatesAspmL11) <> 0 then
      Enabled := Enabled or PciLinkStateL11;
    if (Control1 and L1SubstatesAspmL12) <> 0 then
      Enabled := Enabled or PciLinkStateL12;
    if (Control1 and L1SubstatesPciPmL11) <> 0 then
      Enabled := Enabled or PciLinkStateL11PciPm;
    if (Control1 and L1SubstatesPciPmL12) <> 0 then
      Enabled := Enabled or PciLinkStateL12PciPm;
  end;
  { pci_calc_aspm_disable_mask: L1 PM substates require L1. }
  Disable := States and not PciLinkStateClockPm;
  if (Disable and PciLinkStateL1) <> 0 then
    Disable := Disable or PciLinkStateL1Substates;
  State := Enabled and not Disable;
  if (State and PciLinkStateL1) = 0 then
    State := State and not PciLinkStateL1Substates;
  Result := True;
  if State = Enabled then
    Exit;
  Upstream := 0;
  Downstream := 0;
  if (State and PciLinkStateL0sUp) <> 0 then
    Downstream := Downstream or LinkControlAspmL0s;
  if (State and PciLinkStateL0sDown) <> 0 then
    Upstream := Upstream or LinkControlAspmL0s;
  if (State and PciLinkStateL1) <> 0 then
  begin
    Upstream := Upstream or LinkControlAspmL1;
    Downstream := Downstream or LinkControlAspmL1;
  end;
  FunctionCount := LinkFunctionCount(Device, Functions);
  { Spec 2.0 suggests all functions should be configured the same
    setting for ASPM; the downstream side goes first. }
  for Index := 0 to FunctionCount - 1 do
    SetAspmControl(Functions[Index], 0);
  SetAspmControl(Parent, 0);
  if (ChildSubstates <> 0) and (ParentSubstates <> 0) then
  begin
    { pcie_config_aspm_l1ss. }
    Value := 0;
    if (State and PciLinkStateL11) <> 0 then
      Value := Value or L1SubstatesAspmL11;
    if (State and PciLinkStateL12) <> 0 then
      Value := Value or L1SubstatesAspmL12;
    if (State and PciLinkStateL11PciPm) <> 0 then
      Value := Value or L1SubstatesPciPmL11;
    if (State and PciLinkStateL12PciPm) <> 0 then
      Value := Value or L1SubstatesPciPmL12;
    SetSubstates(Device, ChildSubstates, 0);
    SetSubstates(Parent, ParentSubstates, 0);
    SetSubstates(Parent, ParentSubstates, Value);
    SetSubstates(Device, ChildSubstates, Value);
  end;
  SetAspmControl(Parent, Upstream);
  for Index := 0 to FunctionCount - 1 do
    SetAspmControl(Functions[Index], Downstream);
end;

end.
