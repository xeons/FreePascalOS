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
  PCI Express Advanced Error Reporting (PCIe 6.0, 7.8.4) and Downstream
  Port Containment (7.9.14) registers in words: the bits of the
  uncorrectable and correctable status, the header log of the first
  error, the error source id. Linux's aer.c names the bits the same way
  (aer_uncorrectable_error_string, aer_correctable_error_string).

  Plain Pascal (host test); the registers come in as a copy of the
  capability (DescribeAerRegisters) or one by one.
}
unit Io.PciErrorDecode;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.HardwareErrorText;

const
  { Offsets in the AER capability. }
  AerUncorrectableStatus = $04;
  AerUncorrectableMask = $08;
  AerUncorrectableSeverity = $0C;
  AerCorrectableStatus = $10;
  AerCorrectableMask = $14;
  AerCapabilityControl = $18;
  AerHeaderLog = $1C;
  AerRootCommand = $2C;
  AerRootStatus = $30;
  AerErrorSourceId = $34;
  AerPrefixLog = $38;
  AerCapabilityLength = $48;

  { Root Error Command/Status. }
  AerRootCommandCorrectable = 1;
  AerRootCommandNonFatal = 2;
  AerRootCommandFatal = 4;
  AerRootStatusCorrectable = 1;
  AerRootStatusMultipleCorrectable = 2;
  AerRootStatusUncorrectable = 4;
  AerRootStatusMultipleUncorrectable = 8;
  AerRootStatusFirstUncorrectableFatal = $10;
  AerRootStatusNonFatalReceived = $20;
  AerRootStatusFatalReceived = $40;
  AerRootStatusMask = $7F;
  AerRootStatusInterruptShift = 27;

  { Capabilities and Control. }
  AerFirstErrorPointerMask = $1F;
  AerEcrcGenerationCapable = $20;
  AerEcrcGenerationEnable = $40;
  AerEcrcCheckCapable = $80;
  AerEcrcCheckEnable = $100;
  AerPrefixLogPresent = $800;

  { Uncorrectable bits. }
  AerUncorrectableDataLinkProtocol = LongWord(1) shl 4;
  AerUncorrectableSurpriseDown = LongWord(1) shl 5;
  AerUncorrectablePoisonedTlp = LongWord(1) shl 12;
  AerUncorrectableCompletionTimeout = LongWord(1) shl 14;
  AerUncorrectableUnexpectedCompletion = LongWord(1) shl 16;
  AerUncorrectableMalformedTlp = LongWord(1) shl 18;
  AerUncorrectableUnsupportedRequest = LongWord(1) shl 20;
  { Errors that log a TLP header (Linux's AER_LOG_TLP_MASKS). }
  AerHeaderLoggedMask = (LongWord(1) shl 12) or (LongWord(1) shl 14) or (LongWord(1) shl 15) or
    (LongWord(1) shl 16) or (LongWord(1) shl 18) or (LongWord(1) shl 19) or (LongWord(1) shl 20) or
    (LongWord(1) shl 21) or (LongWord(1) shl 23) or (LongWord(1) shl 24) or (LongWord(1) shl 25) or
    (LongWord(1) shl 26);

  { Correctable bits. }
  AerCorrectableAdvisoryNonFatal = LongWord(1) shl 13;

  { The PCI Express capability. }
  { A type 1 header's Bridge Control (PCI-to-PCI Bridge 3.2, 3.2.5.18):
    SERR# enable, without which a bridge forwards no ERR_ message from
    its secondary side. }
  PciBridgeControl = $3E;
  PciBridgeControlSystemError = 2;
  PciHeaderTypeBridge = 1;

  ExpressDeviceControl = $08;
  ExpressDeviceStatus = $0A;
  ExpressRootControl = $1C;
  ExpressDeviceCapability = $04;
  ExpressDeviceControlCorrectable = 1;
  ExpressDeviceControlNonFatal = 2;
  ExpressDeviceControlFatal = 4;
  ExpressDeviceControlUnsupported = 8;
  { Linux's PCI_EXP_AER_FLAGS. }
  ExpressDeviceControlErrorReporting = $F;
  ExpressRootControlSystemErrorMask = 7;
  ExpressDeviceCapabilityRoleBased = LongWord(1) shl 15;

  { DPC (offsets in its capability). }
  DpcCapability = $04;
  DpcControl = $06;
  DpcStatus = $08;
  DpcSourceId = $0A;
  DpcRootPortProgramIoStatus = $0C;
  DpcStatusTrigger = 1;
  DpcStatusReasonShift = 1;
  DpcStatusInterrupt = 8;
  DpcStatusRootPortBusy = $10;
  DpcStatusExtendedReasonShift = 5;
  DpcControlTriggerFatal = 1;
  DpcControlTriggerNonFatal = 2;
  DpcControlInterruptEnable = 8;
  DpcControlErrorCorrectableEnable = $10;
  DpcCapabilityInterruptMessageMask = $1F;
  DpcCapabilityRootPortExtensions = $20;
  DpcCapabilityLogSizeShift = 8;

  UncorrectableBits: array[0..22] of TBitName = (
    (Mask: $00000001; Name: 'undefined'),
    (Mask: $00000010; Name: 'data link protocol'),
    (Mask: $00000020; Name: 'surprise down'),
    (Mask: $00001000; Name: 'poisoned TLP'),
    (Mask: $00002000; Name: 'flow control protocol'),
    (Mask: $00004000; Name: 'completion timeout'),
    (Mask: $00008000; Name: 'completer abort'),
    (Mask: $00010000; Name: 'unexpected completion'),
    (Mask: $00020000; Name: 'receiver overflow'),
    (Mask: $00040000; Name: 'malformed TLP'),
    (Mask: $00080000; Name: 'ECRC'),
    (Mask: $00100000; Name: 'unsupported request'),
    (Mask: $00200000; Name: 'ACS violation'),
    (Mask: $00400000; Name: 'uncorrectable internal'),
    (Mask: $00800000; Name: 'MC blocked TLP'),
    (Mask: $01000000; Name: 'AtomicOp egress blocked'),
    (Mask: $02000000; Name: 'TLP prefix blocked'),
    (Mask: $04000000; Name: 'poisoned TLP egress blocked'),
    (Mask: $08000000; Name: 'DMWr request egress blocked'),
    (Mask: $10000000; Name: 'IDE check failed'),
    (Mask: $20000000; Name: 'misrouted IDE TLP'),
    (Mask: $40000000; Name: 'PCRC check failed'),
    (Mask: $80000000; Name: 'TLP translation egress blocked'));
  CorrectableBits: array[0..7] of TBitName = (
    (Mask: $0001; Name: 'receiver'),
    (Mask: $0040; Name: 'bad TLP'),
    (Mask: $0080; Name: 'bad DLLP'),
    (Mask: $0100; Name: 'replay number rollover'),
    (Mask: $1000; Name: 'replay timer timeout'),
    (Mask: $2000; Name: 'advisory non-fatal'),
    (Mask: $4000; Name: 'corrected internal'),
    (Mask: $8000; Name: 'header log overflow'));
  DpcReasonNames: array[0..3] of PChar = ('an unmasked uncorrectable error', 'an ERR_NONFATAL message',
    'an ERR_FATAL message', 'another reason');
  DpcExtendedReasonNames: array[0..3] of PChar = ('an RP PIO error', 'the DPC software trigger', 'reserved',
    'reserved');

{ A copy of the AER capability (at least AerErrorSourceId + 4 bytes):
  its statuses, the first error, the header log. }
procedure DescribeAerRegisters(var Entry: TAbiHardwareErrorRecord; Capability: PByte; Length: LongWord);
{ The uncorrectable status's errors split into fatal and non-fatal by
  the severity register; True if any is fatal. }
function AerUncorrectableIsFatal(Status, Mask, Severity: LongWord): Boolean;
procedure DescribeAerStatus(var Entry: TAbiHardwareErrorRecord; Uncorrectable, UncorrectableMask, Severity,
  Correctable, CorrectableMask, Control: LongWord; HeaderLog: PLongWord);
procedure DescribeDpcStatus(var Entry: TAbiHardwareErrorRecord; Status, SourceId: Word);
{ A requester id (bus:device.function). }
procedure AppendRequesterId(var Entry: TAbiHardwareErrorRecord; Id: Word);

implementation

uses
  Io.TextBuffers;

function ReadLong(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function AerUncorrectableIsFatal(Status, Mask, Severity: LongWord): Boolean;
begin
  Result := (Status and not Mask and Severity) <> 0;
end;

procedure AppendRequesterId(var Entry: TAbiHardwareErrorRecord; Id: Word);
begin
  AppendDetailDigits(Entry, Id shr 8, 2);
  AppendDetail(Entry, ':');
  AppendDetailDigits(Entry, (Id shr 3) and $1F, 2);
  AppendDetail(Entry, '.');
  AppendDetailDecimal(Entry, Id and 7);
end;

function FirstErrorName(Pointer: LongWord): PChar;
var
  Index: Integer;
begin
  Result := nil;
  for Index := Low(UncorrectableBits) to High(UncorrectableBits) do
    if UncorrectableBits[Index].Mask = LongWord(1) shl Pointer then
      Exit(UncorrectableBits[Index].Name);
end;

procedure DescribeAerStatus(var Entry: TAbiHardwareErrorRecord; Uncorrectable, UncorrectableMask, Severity,
  Correctable, CorrectableMask, Control: LongWord; HeaderLog: PLongWord);
var
  Shown: LongWord;
  Index: Integer;
  First: PChar;
begin
  Shown := Uncorrectable and not UncorrectableMask;
  if Shown <> 0 then
  begin
    if (Shown and Severity) <> 0 then
      AddDetailBits(Entry, 'Uncorrectable (fatal)', Shown and Severity, 8, UncorrectableBits);
    if (Shown and not Severity) <> 0 then
      AddDetailBits(Entry, 'Uncorrectable (non-fatal)', Shown and not Severity, 8, UncorrectableBits);
    First := FirstErrorName(Control and AerFirstErrorPointerMask);
    if First <> nil then
      AddDetail(Entry, 'First error', First);
  end;
  if (Correctable and not CorrectableMask) <> 0 then
    AddDetailBits(Entry, 'Correctable', Correctable and not CorrectableMask, 8, CorrectableBits);
  if (HeaderLog <> nil) and ((Shown and AerHeaderLoggedMask) <> 0) then
  begin
    BeginDetail(Entry, 'TLP header');
    for Index := 0 to 3 do
    begin
      if Index > 0 then
        AppendDetail(Entry, ' ');
      AppendDetailDigits(Entry, HeaderLog[Index], 8);
    end;
    EndDetail(Entry);
  end;
  if (Control and (AerEcrcCheckEnable or AerEcrcGenerationEnable)) <> 0 then
    AddDetail(Entry, 'ECRC', 'on');
end;

procedure DescribeAerRegisters(var Entry: TAbiHardwareErrorRecord; Capability: PByte; Length: LongWord);
var
  HeaderLog: array[0..3] of LongWord;
  Index: Integer;
  RootStatus: LongWord;
  Source: LongWord;
begin
  if (Capability = nil) or (Length < AerErrorSourceId + 4) then
    Exit;
  for Index := 0 to 3 do
    HeaderLog[Index] := ReadLong(Capability, AerHeaderLog + 4 * Index);
  DescribeAerStatus(Entry, ReadLong(Capability, AerUncorrectableStatus), ReadLong(Capability, AerUncorrectableMask),
    ReadLong(Capability, AerUncorrectableSeverity), ReadLong(Capability, AerCorrectableStatus),
    ReadLong(Capability, AerCorrectableMask), ReadLong(Capability, AerCapabilityControl), @HeaderLog[0]);
  RootStatus := ReadLong(Capability, AerRootStatus);
  Source := ReadLong(Capability, AerErrorSourceId);
  if (RootStatus and AerRootStatusMask) <> 0 then
  begin
    AddDetailHex(Entry, 'Root error status', RootStatus, 8);
    if (RootStatus and AerRootStatusCorrectable) <> 0 then
    begin
      BeginDetail(Entry, 'Correctable source');
      AppendRequesterId(Entry, Word(Source));
      EndDetail(Entry);
    end;
    if (RootStatus and AerRootStatusUncorrectable) <> 0 then
    begin
      BeginDetail(Entry, 'Uncorrectable source');
      AppendRequesterId(Entry, Word(Source shr 16));
      EndDetail(Entry);
    end;
  end;
end;

procedure DescribeDpcStatus(var Entry: TAbiHardwareErrorRecord; Status, SourceId: Word);
var
  Reason: LongWord;
begin
  Reason := (Status shr DpcStatusReasonShift) and 3;
  BeginDetail(Entry, 'Containment');
  AppendDetail(Entry, 'the link was brought down after ');
  if Reason = 3 then
    AppendDetail(Entry, DpcExtendedReasonNames[(Status shr DpcStatusExtendedReasonShift) and 3])
  else
    AppendDetail(Entry, DpcReasonNames[Reason]);
  EndDetail(Entry);
  if Reason <> 0 then
  begin
    BeginDetail(Entry, 'Containment source');
    AppendRequesterId(Entry, SourceId);
    EndDetail(Entry);
  end;
end;

end.
