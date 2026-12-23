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
  The hardware error records' device, /dev/hardwareerrors
  (Io.HardwareErrorsDevice; docs/architecture/hardware-errors.md).
  Included at the end of Abi.SystemCalls.inc.

  Every fault the hardware reports - a machine check bank, a PCI Express
  error message, a firmware-first error from the ACPI error tables, the
  firmware's record of the previous boot's fatal error, the kernel's own
  record of it - becomes one TAbiHardwareErrorRecord, numbered in the
  order the kernel heard of it (Sequence, from 1 each boot). The kernel
  keeps the newest HardwareErrorRingSize; older ones fall out (Lost in
  the summary). A record names the device node it is attributed to
  where one is known (NodeId; /dev/devices describes it).

  Queries (CallControlHandleWithData, the record named; anyone may ask):

  - ControlHardwareErrorsGetSummary: TAbiHardwareErrorSummary, counts
    by source and severity and what the machine has (machine check
    banks and their features, PCI Express ports reporting errors, the
    firmware's error tables).
  - ControlHardwareErrorsReadRecord: TAbiHardwareErrorQuery. In:
    AfterSequence (0 for the oldest kept) and NodeId (0: any device).
    Out: the first record after AfterSequence (of that node), or
    ErrorNotFound when there is none.
  - ControlHardwareErrorsNodeCounts: TAbiHardwareErrorNodeCounts. In:
    NodeId. Out: its counts and whether its corrected errors passed the
    warning rate.

  read() gives whole records that arrived since the handle was opened
  (or since the last read), never waits: ErrorWouldBlock when none.

  Action (root only, and only with the kernel option einj=on, which
  turns on the firmware's error injection table for tests):

  - ControlHardwareErrorsInject: TAbiHardwareErrorInjection.
}

const
  HardwareErrorsAbiVersion = 1;

  HardwareErrorRingSize = 128;
  HardwareErrorLocationLength = 64;
  HardwareErrorSummaryLength = 160;
  HardwareErrorDetailsLength = 1024;
  HardwareErrorRawLength = 256;

  { Where a record came from. }
  HardwareErrorSourceNone = 0;
  HardwareErrorSourceMachineCheck = 1;
  HardwareErrorSourcePciExpress = 2;
  HardwareErrorSourcePortContainment = 3;
  HardwareErrorSourceFirmware = 4;
  HardwareErrorSourceBootRecord = 5;
  HardwareErrorSourceStoredRecord = 6;
  HardwareErrorSourceDmaRemapping = 7;
  HardwareErrorSourceCount = 8;

  HardwareErrorSeverityInformational = 0;
  HardwareErrorSeverityCorrected = 1;
  HardwareErrorSeverityRecoverable = 2;
  HardwareErrorSeverityFatal = 3;
  HardwareErrorSeverityCount = 4;

  { What failed. }
  HardwareErrorComponentUnknown = 0;
  HardwareErrorComponentProcessor = 1;
  HardwareErrorComponentCache = 2;
  HardwareErrorComponentMemory = 3;
  HardwareErrorComponentPciDevice = 4;
  HardwareErrorComponentPlatform = 5;

  { TAbiHardwareErrorRecord.Flags. }
  HardwareErrorFlagPreviousBoot = $0001;
  HardwareErrorFlagAddressValid = $0002;
  { Deferred by the hardware (AMD) or uncorrected with no action
    required (Intel's UCNA): logged, nothing to do now. }
  HardwareErrorFlagDeferred = $0004;
  { The bank or register held more errors than it could keep. }
  HardwareErrorFlagOverflow = $0008;
  HardwareErrorFlagProcessEnded = $0010;
  { The bank is in a storm: polled once a second, interrupt off. }
  HardwareErrorFlagStorm = $0020;
  { Its log line was left out by the rate limit. }
  HardwareErrorFlagNotLogged = $0040;
  HardwareErrorFlagPciValid = $0080;
  HardwareErrorFlagDeviceRecovered = $0100;
  HardwareErrorFlagPanicked = $0200;
  { The page was taken out of use (machine check memory errors). }
  HardwareErrorFlagPageRetired = $0400;

  HardwareErrorNoProcessor = $FFFFFFFF;

  { TAbiHardwareErrorSummary.MachineCheckFeatures. }
  MachineCheckFeatureAvailable = $0001;
  MachineCheckFeatureGlobalControl = $0002;
  MachineCheckFeatureCorrectedInterrupt = $0004;
  MachineCheckFeatureSoftwareRecovery = $0008;
  MachineCheckFeatureLocal = $0010;
  MachineCheckFeatureScalable = $0020;
  MachineCheckFeatureThresholdInterrupt = $0040;
  MachineCheckFeatureDeferredInterrupt = $0080;
  MachineCheckFeatureRecoverySupport = $0100;

  MachineCheckVendorNone = 0;
  MachineCheckVendorIntel = 1;
  MachineCheckVendorAmd = 2;
  MachineCheckVendorArm = 3;

  { TAbiHardwareErrorSummary.FirmwareTables. }
  FirmwareErrorTableHest = $0001;
  FirmwareErrorTableBert = $0002;
  FirmwareErrorTableErst = $0004;
  FirmwareErrorTableEinj = $0008;
  FirmwareErrorTableErstWorks = $0010;
  FirmwareErrorTableEinjEnabled = $0020;

  { TAbiHardwareErrorInjection.Kind: the EINJ error types (ACPI 6.5,
    table 18.30), one bit each. }
  HardwareErrorInjectProcessorCorrectable = $0001;
  HardwareErrorInjectProcessorUncorrectable = $0002;
  HardwareErrorInjectProcessorFatal = $0004;
  HardwareErrorInjectMemoryCorrectable = $0008;
  HardwareErrorInjectMemoryUncorrectable = $0010;
  HardwareErrorInjectMemoryFatal = $0020;
  HardwareErrorInjectPciExpressCorrectable = $0040;
  HardwareErrorInjectPciExpressUncorrectable = $0080;
  HardwareErrorInjectPciExpressFatal = $0100;
  HardwareErrorInjectPlatformCorrectable = $0200;
  HardwareErrorInjectPlatformUncorrectable = $0400;
  HardwareErrorInjectPlatformFatal = $0800;

  { Requests with records (CallControlHandleWithData). }
  ControlHardwareErrorsGetSummary = 820;
  ControlHardwareErrorsReadRecord = 821;
  ControlHardwareErrorsNodeCounts = 822;
  ControlHardwareErrorsInject = 823;

type
  TAbiHardwareErrorRecord = record
    Sequence: QWord;
    { Since boot (previous boot's records: when this boot read them). }
    TimeNanoseconds: QWord;
    { When it happened, seconds since 1970 if anyone said (the firmware's
      time stamp, the kernel's clock); 0 if not known. }
    WallSeconds: Int64;
    { The device node it is attributed to; 0 if none. }
    NodeId: QWord;
    { The physical address in error (HardwareErrorFlagAddressValid). }
    PhysicalAddress: QWord;
    { HardwareErrorSource*, HardwareErrorSeverity*, HardwareErrorFlag*,
      HardwareErrorComponent*. }
    Source: LongWord;
    Severity: LongWord;
    Flags: LongWord;
    Component: LongWord;
    { The logical processor that saw it, HardwareErrorNoProcessor if
      none. }
    Processor: LongWord;
    { The PCI function (HardwareErrorFlagPciValid). }
    PciSegment: Word;
    PciBus: Byte;
    PciDevice: Byte;
    PciFunction: Byte;
    Reserved: array[0..2] of Byte;
    RawLength: LongWord;
    { Where: "0000:00:1c.0", "CPU 3 bank 15 (umc)", "DIMM A2". }
    Location: array[0..HardwareErrorLocationLength - 1] of Char;
    { One line in words. }
    Summary: array[0..HardwareErrorSummaryLength - 1] of Char;
    { The decoded fields, one per line ("name: value"). }
    Details: array[0..HardwareErrorDetailsLength - 1] of Char;
    { The registers or the firmware's record as read (for machine
      checks: status, address, misc, synd, ipid, MCG status, the bank
      and processor). }
    Raw: array[0..HardwareErrorRawLength - 1] of Byte;
  end;
  PAbiHardwareErrorRecord = ^TAbiHardwareErrorRecord;

  TAbiHardwareErrorSummary = record
    { HardwareErrorsAbiVersion. }
    Version: LongWord;
    MachineCheckVendor: LongWord;
    NewestSequence: QWord;
    OldestSequence: QWord;
    { Records that fell out of the ring. }
    Lost: QWord;
    { Records the hardware gave faster than the kernel could take. }
    Dropped: QWord;
    { Log lines left out by the rate limit. }
    NotLogged: QWord;
    Counts: array[0..HardwareErrorSourceCount - 1] of array[0..HardwareErrorSeverityCount - 1] of QWord;
    { Records of the previous boot (BERT, ERST) read at this boot. }
    PreviousBootCount: LongWord;
    MachineCheckBanks: LongWord;
    { MachineCheckFeature*. }
    MachineCheckFeatures: LongWord;
    { Milliseconds between polls of the banks now (Linux's adaptive
      interval: 5 minutes, halved while errors are found). }
    MachineCheckPollMilliseconds: LongWord;
    ErrorReportingPorts: LongWord;
    ContainmentPorts: LongWord;
    { Generic hardware error sources of the HEST, and how many are read
      (some notification types are not). }
    FirmwareSources: LongWord;
    FirmwareSourcesActive: LongWord;
    { FirmwareErrorTable*. }
    FirmwareTables: LongWord;
    Reserved: LongWord;
  end;
  PAbiHardwareErrorSummary = ^TAbiHardwareErrorSummary;

  TAbiHardwareErrorQuery = record
    AfterSequence: QWord;
    NodeId: QWord;
    Entry: TAbiHardwareErrorRecord;
  end;
  PAbiHardwareErrorQuery = ^TAbiHardwareErrorQuery;

  TAbiHardwareErrorNodeCounts = record
    NodeId: QWord;
    Counts: array[0..HardwareErrorSeverityCount - 1] of QWord;
    LastSequence: QWord;
    { 1 when corrected errors came faster than the warning rate (10 in
      an hour). }
    Warning: LongWord;
    Reserved: LongWord;
  end;
  PAbiHardwareErrorNodeCounts = ^TAbiHardwareErrorNodeCounts;

  TAbiHardwareErrorInjection = record
    { One HardwareErrorInject* bit. }
    Kind: LongWord;
    { 1: a memory address (Address, Mask) or a PCI function
      (PciSegment...) is given. }
    Targeted: LongWord;
    Address: QWord;
    Mask: QWord;
    PciSegment: Word;
    PciBus: Byte;
    PciDevice: Byte;
    PciFunction: Byte;
    Reserved: array[0..2] of Byte;
    { Out: the EINJ error types the firmware offers (HardwareErrorInject*). }
    Available: LongWord;
    Reserved2: LongWord;
  end;
  PAbiHardwareErrorInjection = ^TAbiHardwareErrorInjection;
