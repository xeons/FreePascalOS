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
  Which PCI Express features the firmware lets the kernel drive: the PCI
  host bridges' _OSC (PCI Firmware Specification 3.3, 4.5), as Linux's
  pci_root.c asks it (negotiate_os_control, behaviour only).

  Each root bridge (PNP0A08) is told what the kernel supports (extended
  configuration space, PCI segments, MSI, ASPM and clock power
  management reporting - Linux's ACPI_PCIE_REQ_SUPPORT) and asked for
  control of native hot plug, AER, the PCI Express capability
  structure and DPC; first as a query, then for what the query
  granted. A segment's error reporting is native only if every root
  bridge of it granted AER (and the capability structure); DPC needs AER
  too (Linux: native DPC follows native AER). Without ACPI (a device
  tree) the kernel drives them; with ACPI but without _OSC, the firmware
  keeps them (as Linux does).

  The kernel option pcie_ports=native takes them whatever the firmware
  says (Linux's pcie_ports=native); pcie_ports=compat leaves them.
}
unit Io.PciHostControl;

{$mode objfpc}
{$pointermath on}

interface

const
  { _OSC control bits. }
  HostControlNativeHotplug = $01;
  HostControlStandardHotplug = $02;
  HostControlPowerManagementEvents = $04;
  HostControlErrorReporting = $08;
  HostControlCapabilityStructure = $10;
  HostControlLatencyTolerance = $20;
  HostControlPortContainment = $80;

{ After the ACPI namespace is loaded. }
procedure NegotiatePciHostControl;
{ What the firmware granted for Segment (all bits on a device tree
  machine). }
function PciHostControlGranted(Segment: Word): LongWord;
function PciErrorReportingIsNative(Segment: Word): Boolean;
function PciPortContainmentIsNative(Segment: Word): Boolean;

implementation

uses
  Firmware.AmlNamespace,
  Firmware.AmlValues,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceIds,
  Firmware.AcpiDeviceWalk,
  Firmware.Acpi,
  Kernel.Options,
  Debug.Output,
  Io.AcpiNamespace;

const
  PciHostUuid: array[0..15] of Byte = (
    $5B, $4D, $DB, $33, $F7, $1F, $1C, $40, $96, $57, $74, $41, $C0, $3D, $D7, $66);
  OscQueryFlag = 1;
  OscErrorMask = $0E;
  { Support: extended config, ASPM, clock PM, segments, MSI. }
  SupportExtendedConfiguration = $01;
  SupportActiveStatePower = $02;
  SupportClockPower = $04;
  SupportSegments = $08;
  SupportMessageInterrupts = $10;
  RequestedSupport = SupportExtendedConfiguration or SupportActiveStatePower or SupportClockPower or
    SupportSegments or SupportMessageInterrupts;
  RequestedControl = HostControlNativeHotplug or HostControlErrorReporting or HostControlCapabilityStructure or
    HostControlPortContainment;
  MaximumSegments = 16;
  MaximumDepth = 4;

type
  TSegmentControl = record
    Segment: Word;
    Granted: LongWord;
  end;

var
  Segments: array[0..MaximumSegments - 1] of TSegmentControl;
  SegmentCount: Integer;
  Negotiated: Boolean;
  ForceNative: Boolean;
  ForceFirmware: Boolean;

function CallOsc(Bridge: PAmlNode; Control: LongWord; Query: Boolean; out Granted: LongWord): Boolean;
var
  Arguments: array[0..3] of TAmlValue;
  Answer: TAmlValue;
  Words: PLongWord;
begin
  Result := False;
  Granted := 0;
  Arguments[0] := MakeBufferFrom(@PciHostUuid[0], SizeOf(PciHostUuid));
  Arguments[1] := MakeInteger(1);
  Arguments[2] := MakeInteger(3);
  Arguments[3] := MakeBuffer(12);
  if (Arguments[0].Kind = AmlBuffer) and (Arguments[3].Kind = AmlBuffer) then
  begin
    Words := PLongWord(ValueData(Arguments[3]));
    if Query then
      Words[0] := OscQueryFlag
    else
      Words[0] := 0;
    Words[1] := RequestedSupport;
    Words[2] := Control;
    if EvaluatePath(Bridge, '_OSC', @Arguments[0], 4, Answer) then
    begin
      if (Answer.Kind = AmlBuffer) and (ValueLength(Answer) >= 12) then
      begin
        Words := PLongWord(ValueData(Answer));
        { "Capabilities masked" (bit 4) only says not all was granted. }
        Result := (Words[0] and OscErrorMask) = 0;
        Granted := Words[2];
      end;
      ReleaseValue(Answer);
    end;
  end;
  ReleaseValue(Arguments[0]);
  ReleaseValue(Arguments[3]);
end;

function SegmentSlot(Segment: Word): Integer;
var
  Index: Integer;
begin
  for Index := 0 to SegmentCount - 1 do
    if Segments[Index].Segment = Segment then
      Exit(Index);
  Result := -1;
  if SegmentCount >= MaximumSegments then
    Exit;
  Result := SegmentCount;
  Segments[Result].Segment := Segment;
  Segments[Result].Granted := High(LongWord);
  Inc(SegmentCount);
end;

procedure NegotiateBridge(Bridge: PAmlNode);
var
  Segment: Word;
  Slot: Integer;
  Queried, Granted: LongWord;
begin
  Segment := Word(ChildInteger(Bridge, '_SEG', 0));
  Slot := SegmentSlot(Segment);
  if Slot < 0 then
    Exit;
  Granted := 0;
  if FindChild(Bridge, SegmentOf('_OSC')) <> nil then
    if CallOsc(Bridge, RequestedControl, True, Queried) and (Queried <> 0) then
      if not CallOsc(Bridge, Queried and RequestedControl, False, Granted) then
        Granted := 0;
  Segments[Slot].Granted := Segments[Slot].Granted and Granted;

  DebugBeginMessage;
  DebugWriteTag('pci');
  DebugWrite('segment ');
  DebugWriteDecimal(Segment);
  DebugWrite(' _OSC granted:');
  if (Granted and HostControlNativeHotplug) <> 0 then DebugWrite(' hot plug');
  if (Granted and HostControlErrorReporting) <> 0 then DebugWrite(' AER');
  if (Granted and HostControlCapabilityStructure) <> 0 then DebugWrite(' capability structure');
  if (Granted and HostControlPortContainment) <> 0 then DebugWrite(' DPC');
  if Granted = 0 then DebugWrite(' nothing');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SearchScope(Scope: PAmlNode; Depth: Integer);
var
  Child: PAmlNode;
begin
  if (Scope = nil) or (Depth > MaximumDepth) then
    Exit;
  Child := Scope^.FirstChild;
  while Child <> nil do
  begin
    if Child^.Kind = NodeDevice then
    begin
      if DeviceHasId(Child, 'PNP0A08') then
        NegotiateBridge(Child)
      else if not DeviceHasId(Child, 'PNP0A03') then
        SearchScope(Child, Depth + 1);
    end;
    Child := Child^.NextSibling;
  end;
end;

procedure NegotiatePciHostControl;
var
  Value: array[0..15] of Char;
begin
  if GetKernelOptionValue('pcie_ports', @Value[0], SizeOf(Value)) then
  begin
    ForceNative := (Value[0] = 'n') and (Value[1] = 'a');
    ForceFirmware := (Value[0] = 'c') and (Value[1] = 'o');
  end;
  if not AcpiNamespaceIsLoaded or (NamespaceRoot = nil) then
    Exit;
  LockAmlInterpreter;
  SearchScope(FindChild(NamespaceRoot, SegmentOf('_SB_')), 0);
  UnlockAmlInterpreter;
  Negotiated := True;
end;

function PciHostControlGranted(Segment: Word): LongWord;
var
  Index: Integer;
begin
  if ForceFirmware then
    Exit(0);
  if ForceNative or (FindAcpiTable('FACP', 0) = nil) then
    Exit(High(LongWord));
  Result := 0;
  if not Negotiated then
    Exit;
  for Index := 0 to SegmentCount - 1 do
    if Segments[Index].Segment = Segment then
      Exit(Segments[Index].Granted);
end;

function PciErrorReportingIsNative(Segment: Word): Boolean;
const
  Needed = HostControlErrorReporting or HostControlCapabilityStructure;
begin
  Result := (PciHostControlGranted(Segment) and Needed) = Needed;
end;

function PciPortContainmentIsNative(Segment: Word): Boolean;
begin
  Result := PciErrorReportingIsNative(Segment) and
    ((PciHostControlGranted(Segment) and HostControlPortContainment) <> 0);
end;

end.
