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
  The firmware's error records: UEFI's Common Platform Error Record
  (UEFI 2.10, appendix N) and ACPI's generic error status block (ACPI
  6.5, 18.3.2.7.1), which wraps CPER sections for the generic hardware
  error sources (GHES) and the boot error region (BERT).

  - A generic error status block: its status, its entries (one CPER
    section each, with a severity, a section type and maybe a FRU text
    and a time stamp).
  - A CPER record (the ERST holds them): the header ("CPER"), its
    section descriptors.
  - The sections decoded into hardware error records: processor
    generic, IA-32/x64 processor (its error information structures:
    cache, TLB, bus, micro-architecture), ARM processor (its error
    information: cache, TLB, bus, micro-architectural), platform memory
    (and memory 2), PCI Express (and the AER registers it carries), and
    the kernel's own record (KernelRecordSection, written to the ERST
    at a fatal machine check). Other sections are kept raw, named by
    their GUID.

  Linux's drivers/firmware/efi/cper.c, cper-x86.c and cper-arm.c do the
  same (behaviour only). Plain Pascal (host test).
}
unit Firmware.CperRecords;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

type
  TCperGuid = packed record
    Data1: LongWord;
    Data2: Word;
    Data3: Word;
    Data4: array[0..7] of Byte;
  end;
  PCperGuid = ^TCperGuid;

  TCperSection = record
    SectionType: TCperGuid;
    { CperSeverity*. }
    Severity: LongWord;
    Data: PByte;
    Length: LongWord;
    FruText: array[0..20] of Char;
    { Seconds since 1970, 0 if none. }
    WallSeconds: Int64;
  end;

  { Walks the entries of a generic error status block. }
  TGenericStatusCursor = record
    Block: PByte;
    Length: LongWord;
    Offset: LongWord;
    Remaining: LongWord;
  end;

  { Walks the sections of a CPER record. }
  TCperRecordCursor = record
    RecordStart: PByte;
    Length: LongWord;
    Index: LongWord;
    Count: LongWord;
  end;

const
  CperSeverityRecoverable = 0;
  CperSeverityFatal = 1;
  CperSeverityCorrected = 2;
  CperSeverityInformational = 3;

  { Generic error status block: its header's size, and Block Status. }
  GenericStatusHeaderSize = 20;
  GenericStatusUncorrectable = 1;
  GenericStatusCorrectable = 2;
  GenericStatusEntryCountShift = 4;
  GenericStatusEntryCountMask = $3FF;
  GenericDataEntrySize = 72;
  GenericDataEntrySizeWithTime = 80;

  CperRecordHeaderSize = 128;
  CperSectionDescriptorSize = 72;

  SectionProcessorGeneric: TCperGuid = (Data1: $9876CCAD; Data2: $47B4; Data3: $4BDB;
    Data4: ($B6, $5E, $16, $F1, $93, $C4, $F3, $DB));
  SectionProcessorX86: TCperGuid = (Data1: $DC3EA0B0; Data2: $A144; Data3: $4797;
    Data4: ($B9, $5B, $53, $FA, $24, $2B, $6E, $1D));
  SectionProcessorArm: TCperGuid = (Data1: $E19E3D16; Data2: $BC11; Data3: $11E4;
    Data4: ($9C, $AA, $C2, $05, $1D, $5D, $46, $B0));
  SectionPlatformMemory: TCperGuid = (Data1: $A5BC1114; Data2: $6F64; Data3: $4EDE;
    Data4: ($B8, $63, $3E, $83, $ED, $7C, $83, $B1));
  SectionPlatformMemory2: TCperGuid = (Data1: $61EC04FC; Data2: $48E6; Data3: $D813;
    Data4: ($25, $C9, $8D, $AA, $44, $75, $0B, $12));
  SectionPciExpress: TCperGuid = (Data1: $D995E954; Data2: $BBC1; Data3: $430F;
    Data4: ($AD, $91, $B4, $4D, $CB, $3C, $6F, $35));
  SectionFirmwareErrorReference: TCperGuid = (Data1: $81212A96; Data2: $09ED; Data3: $4996;
    Data4: ($94, $71, $8D, $72, $9C, $8E, $69, $ED));
  SectionPciBus: TCperGuid = (Data1: $C5753963; Data2: $3B84; Data3: $4095;
    Data4: ($BF, $78, $ED, $DA, $D3, $F9, $C9, $DD));
  SectionPciDevice: TCperGuid = (Data1: $EB5E4685; Data2: $CA66; Data3: $4769;
    Data4: ($B6, $A2, $26, $06, $8B, $00, $13, $26));
  { The kernel's own: a TAbiHardwareErrorRecord as it was. }
  KernelRecordSection: TCperGuid = (Data1: $6B3A1F52; Data2: $3C0E; Data3: $4F2B;
    Data4: ($9A, $61, $46, $50, $4F, $53, $45, $52));
  { The creator of the kernel's CPER records. }
  KernelRecordCreator: TCperGuid = (Data1: $6B3A1F53; Data2: $3C0E; Data3: $4F2B;
    Data4: ($9A, $61, $46, $50, $4F, $53, $45, $52));
  { Notification type of a record the OS made at a machine check. }
  NotificationMachineCheck: TCperGuid = (Data1: $E8F56FFE; Data2: $919C; Data3: $4CC5;
    Data4: ($BA, $88, $65, $AB, $E1, $49, $13, $BB));

function GuidsEqual(constref A, B: TCperGuid): Boolean;
procedure AppendGuidText(Buffer: PChar; Capacity: PtrUInt; constref Guid: TCperGuid);
function RecordSeverityOfCper(Severity: LongWord): LongWord;
{ CPER's BCD time stamp (8 bytes) as seconds since 1970; 0 if not valid. }
function CperTimeToUnix(Stamp: QWord): Int64;

{ False if the block holds no error (Block Status 0) or is malformed. }
function StartGenericStatusBlock(Block: PByte; Length: LongWord; out Cursor: TGenericStatusCursor): Boolean;
function NextGenericStatusSection(var Cursor: TGenericStatusCursor; out Section: TCperSection): Boolean;
{ The block's own severity and its length in bytes (header, entries and
  raw data), to clear it. }
function GenericStatusBlockSeverity(Block: PByte): LongWord;
function GenericStatusBlockLength(Block: PByte): LongWord;

{ A CPER record ("CPER", revision, sections); False if not one. }
function StartCperRecord(RecordStart: PByte; Length: LongWord; out Cursor: TCperRecordCursor): Boolean;
function NextCperRecordSection(var Cursor: TCperRecordCursor; out Section: TCperSection): Boolean;
function CperRecordLength(RecordStart: PByte): LongWord;
function CperRecordIdentifier(RecordStart: PByte): QWord;
function CperRecordTime(RecordStart: PByte): Int64;

{ One section into a record: Source the record's source
  (HardwareErrorSourceFirmware, ...BootRecord, ...StoredRecord). }
procedure DecodeCperSection(constref Section: TCperSection; Source: LongWord; out Entry: TAbiHardwareErrorRecord);

{ Builds a CPER record holding Entry as KernelRecordSection into Buffer
  (at least CperRecordHeaderSize + CperSectionDescriptorSize +
  SizeOf(TAbiHardwareErrorRecord) bytes); its length. }
function BuildKernelCperRecord(constref Entry: TAbiHardwareErrorRecord; RecordId: QWord; Buffer: PByte;
  Capacity: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  Runtime.Time,
  Io.TextBuffers,
  Io.HardwareErrorText,
  Io.PciErrorDecode;

function ReadWord(Data: PByte; Offset: LongWord): Word;
begin
  Result := Data[Offset] or (Word(Data[Offset + 1]) shl 8);
end;

function ReadLong(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := ReadWord(Data, Offset) or (LongWord(ReadWord(Data, Offset + 2)) shl 16);
end;

function ReadQuad(Data: PByte; Offset: LongWord): QWord;
begin
  Result := ReadLong(Data, Offset) or (QWord(ReadLong(Data, Offset + 4)) shl 32);
end;

procedure WriteLong(Data: PByte; Offset: LongWord; Value: LongWord);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
  Data[Offset + 2] := Byte(Value shr 16);
  Data[Offset + 3] := Byte(Value shr 24);
end;

procedure WriteQuad(Data: PByte; Offset: LongWord; Value: QWord);
begin
  WriteLong(Data, Offset, LongWord(Value));
  WriteLong(Data, Offset + 4, LongWord(Value shr 32));
end;

function GuidsEqual(constref A, B: TCperGuid): Boolean;
var
  Index: Integer;
begin
  Result := (A.Data1 = B.Data1) and (A.Data2 = B.Data2) and (A.Data3 = B.Data3);
  if Result then
    for Index := 0 to 7 do
      if A.Data4[Index] <> B.Data4[Index] then
        Exit(False);
end;

procedure AppendGuidText(Buffer: PChar; Capacity: PtrUInt; constref Guid: TCperGuid);
var
  Index: Integer;
begin
  AppendHexText(Buffer, Capacity, Guid.Data1, 8);
  AppendText(Buffer, Capacity, '-');
  AppendHexText(Buffer, Capacity, Guid.Data2, 4);
  AppendText(Buffer, Capacity, '-');
  AppendHexText(Buffer, Capacity, Guid.Data3, 4);
  AppendText(Buffer, Capacity, '-');
  for Index := 0 to 7 do
  begin
    if Index = 2 then
      AppendText(Buffer, Capacity, '-');
    AppendHexText(Buffer, Capacity, Guid.Data4[Index], 2);
  end;
end;

function RecordSeverityOfCper(Severity: LongWord): LongWord;
begin
  case Severity of
    CperSeverityRecoverable: Result := HardwareErrorSeverityRecoverable;
    CperSeverityFatal: Result := HardwareErrorSeverityFatal;
    CperSeverityCorrected: Result := HardwareErrorSeverityCorrected;
  else
    Result := HardwareErrorSeverityInformational;
  end;
end;

function FromBcd(Value: Byte; out Number: LongInt): Boolean;
begin
  Result := ((Value and $F) <= 9) and ((Value shr 4) <= 9);
  Number := (Value shr 4) * 10 + (Value and $F);
end;

function CperTimeToUnix(Stamp: QWord): Int64;
var
  Second, Minute, Hour, Day, Month, Year, Century: LongInt;
begin
  Result := 0;
  if Stamp = 0 then
    Exit;
  if not FromBcd(Byte(Stamp), Second) or not FromBcd(Byte(Stamp shr 8), Minute) or
     not FromBcd(Byte(Stamp shr 16), Hour) or not FromBcd(Byte(Stamp shr 32), Day) or
     not FromBcd(Byte(Stamp shr 40), Month) or not FromBcd(Byte(Stamp shr 48), Year) or
     not FromBcd(Byte(Stamp shr 56), Century) then
    Exit;
  if (Month < 1) or (Month > 12) or (Day < 1) or (Day > 31) or (Hour > 23) or (Minute > 59) or (Second > 60) then
    Exit;
  Result := CalendarToUnixTime(Century * 100 + Year, Month, Day, Hour, Minute, Second);
end;

{ --- Generic error status blocks --- }

function GenericStatusBlockSeverity(Block: PByte): LongWord;
begin
  Result := ReadLong(Block, 16);
end;

function GenericStatusBlockLength(Block: PByte): LongWord;
var
  RawOffset, RawLength, DataLength: LongWord;
begin
  RawOffset := ReadLong(Block, 4);
  RawLength := ReadLong(Block, 8);
  DataLength := ReadLong(Block, 12);
  Result := GenericStatusHeaderSize + DataLength;
  if (RawLength > 0) and (RawOffset + RawLength > Result) then
    Result := RawOffset + RawLength;
end;

function StartGenericStatusBlock(Block: PByte; Length: LongWord; out Cursor: TGenericStatusCursor): Boolean;
var
  DataLength: LongWord;
begin
  ZeroMemory(@Cursor, SizeOf(Cursor));
  if (Block = nil) or (Length < GenericStatusHeaderSize) then
    Exit(False);
  if ReadLong(Block, 0) = 0 then
    Exit(False);
  DataLength := ReadLong(Block, 12);
  if DataLength > Length - GenericStatusHeaderSize then
    DataLength := Length - GenericStatusHeaderSize;
  Cursor.Block := Block;
  Cursor.Length := Length;
  Cursor.Offset := GenericStatusHeaderSize;
  Cursor.Remaining := DataLength;
  Result := True;
end;

procedure CopyFruText(var Section: TCperSection; Source: PByte; Valid: Boolean);
var
  Index: Integer;
begin
  Section.FruText[0] := #0;
  if not Valid then
    Exit;
  for Index := 0 to 19 do
  begin
    if (Source[Index] < 32) or (Source[Index] > 126) then
    begin
      Section.FruText[Index] := #0;
      Exit;
    end;
    Section.FruText[Index] := Char(Source[Index]);
  end;
  Section.FruText[20] := #0;
end;

function NextGenericStatusSection(var Cursor: TGenericStatusCursor; out Section: TCperSection): Boolean;
var
  Entry: PByte;
  Revision: Word;
  Validation: Byte;
  HeaderSize: LongWord;
  DataLength: LongWord;
begin
  ZeroMemory(@Section, SizeOf(Section));
  if Cursor.Remaining < GenericDataEntrySize then
    Exit(False);
  Entry := Cursor.Block + Cursor.Offset;
  Revision := ReadWord(Entry, 20);
  Validation := Entry[22];
  HeaderSize := GenericDataEntrySize;
  { Revision 3 adds a time stamp. }
  if (Revision shr 8) >= 3 then
    HeaderSize := GenericDataEntrySizeWithTime;
  DataLength := ReadLong(Entry, 24);
  if (HeaderSize > Cursor.Remaining) or (DataLength > Cursor.Remaining - HeaderSize) then
    Exit(False);
  CopyMemory(@Section.SectionType, Entry, SizeOf(TCperGuid));
  Section.Severity := ReadLong(Entry, 16);
  Section.Data := Entry + HeaderSize;
  Section.Length := DataLength;
  { Validation bit 1: FRU text valid. }
  CopyFruText(Section, Entry + 44, (Validation and 2) <> 0);
  if (HeaderSize = GenericDataEntrySizeWithTime) and ((Validation and 4) <> 0) then
    Section.WallSeconds := CperTimeToUnix(ReadQuad(Entry, 72));
  Cursor.Offset := Cursor.Offset + HeaderSize + DataLength;
  Cursor.Remaining := Cursor.Remaining - HeaderSize - DataLength;
  Result := True;
end;

{ --- CPER records --- }

function StartCperRecord(RecordStart: PByte; Length: LongWord; out Cursor: TCperRecordCursor): Boolean;
var
  Count: LongWord;
begin
  ZeroMemory(@Cursor, SizeOf(Cursor));
  if (RecordStart = nil) or (Length < CperRecordHeaderSize) then
    Exit(False);
  if (RecordStart[0] <> Ord('C')) or (RecordStart[1] <> Ord('P')) or (RecordStart[2] <> Ord('E')) or
     (RecordStart[3] <> Ord('R')) or (ReadLong(RecordStart, 6) <> $FFFFFFFF) then
    Exit(False);
  Count := ReadWord(RecordStart, 10);
  if ReadLong(RecordStart, 20) < Length then
    Length := ReadLong(RecordStart, 20);
  if CperRecordHeaderSize + QWord(Count) * CperSectionDescriptorSize > Length then
    Exit(False);
  Cursor.RecordStart := RecordStart;
  Cursor.Length := Length;
  Cursor.Count := Count;
  Result := True;
end;

function CperRecordLength(RecordStart: PByte): LongWord;
begin
  Result := ReadLong(RecordStart, 20);
end;

function CperRecordIdentifier(RecordStart: PByte): QWord;
begin
  Result := ReadQuad(RecordStart, 96);
end;

function CperRecordTime(RecordStart: PByte): Int64;
begin
  { Validation bit 1: the time stamp is valid. }
  if (ReadLong(RecordStart, 16) and 2) = 0 then
    Exit(0);
  Result := CperTimeToUnix(ReadQuad(RecordStart, 24));
end;

function NextCperRecordSection(var Cursor: TCperRecordCursor; out Section: TCperSection): Boolean;
var
  Descriptor: PByte;
  Offset, SectionLength: LongWord;
begin
  ZeroMemory(@Section, SizeOf(Section));
  while Cursor.Index < Cursor.Count do
  begin
    Descriptor := Cursor.RecordStart + CperRecordHeaderSize + Cursor.Index * CperSectionDescriptorSize;
    Inc(Cursor.Index);
    Offset := ReadLong(Descriptor, 0);
    SectionLength := ReadLong(Descriptor, 4);
    if (Offset > Cursor.Length) or (SectionLength > Cursor.Length - Offset) then
      Continue;
    CopyMemory(@Section.SectionType, @Descriptor[16], SizeOf(TCperGuid));
    Section.Severity := ReadLong(Descriptor, 48);
    Section.Data := Cursor.RecordStart + Offset;
    Section.Length := SectionLength;
    { Validation bit 1 of the descriptor: FRU text valid. }
    CopyFruText(Section, Descriptor + 52, (Descriptor[10] and 2) <> 0);
    Section.WallSeconds := CperRecordTime(Cursor.RecordStart);
    Exit(True);
  end;
  Result := False;
end;

{ --- Sections --- }

const
  ProcessorTypeNames: array[0..2] of PChar = ('IA-32/x64', 'IA-64', 'ARM');
  ProcessorIsaNames: array[0..4] of PChar = ('IA-32', 'IA-64', 'x64', 'ARM A32/T32', 'ARM A64');
  ProcessorOperationNames: array[0..3] of PChar = ('unknown or generic', 'data read', 'data write',
    'instruction execution');
  MemoryErrorTypeNames: array[0..16] of PChar = ('unknown', 'no error', 'single-bit ECC', 'multi-bit ECC',
    'single-symbol chipkill ECC', 'multi-symbol chipkill ECC', 'master abort', 'target abort', 'parity error',
    'watchdog timeout', 'invalid address', 'mirror broken', 'memory sparing', 'scrub corrected error',
    'scrub uncorrected error', 'physical memory map-out event', 'unknown');
  PciePortTypeNames: array[0..10] of PChar = ('PCIe endpoint', 'legacy PCI endpoint', 'unknown', 'unknown',
    'root port', 'upstream switch port', 'downstream switch port', 'PCIe to PCI/PCI-X bridge',
    'PCI/PCI-X to PCIe bridge', 'root complex integrated endpoint', 'root complex event collector');
  ArmErrorTypeNames: array[0..3] of PChar = ('cache', 'TLB', 'bus', 'micro-architectural');

  ProcessorErrorBits: array[0..3] of TBitName = (
    (Mask: 1; Name: 'cache'), (Mask: 2; Name: 'TLB'), (Mask: 4; Name: 'bus'), (Mask: 8; Name: 'micro-architectural'));
  ProcessorFlagBits: array[0..3] of TBitName = (
    (Mask: 1; Name: 'restartable'), (Mask: 2; Name: 'precise-IP'), (Mask: 4; Name: 'overflow'),
    (Mask: 8; Name: 'corrected'));

  { IA-32/x64 error information types (UEFI N.2.4.2.1). }
  X86CacheCheck: TCperGuid = (Data1: $A55701F5; Data2: $E3EF; Data3: $43DE;
    Data4: ($AC, $72, $24, $9B, $57, $3F, $AD, $2C));
  X86TlbCheck: TCperGuid = (Data1: $FC06B535; Data2: $5E1F; Data3: $4562;
    Data4: ($9F, $25, $0A, $3B, $9A, $DB, $63, $C3));
  X86BusCheck: TCperGuid = (Data1: $1CF3F8B3; Data2: $C5B1; Data3: $49A2;
    Data4: ($AA, $59, $5E, $EF, $92, $FF, $A6, $3C));
  X86MicroArchitectureCheck: TCperGuid = (Data1: $48AB7F57; Data2: $DC34; Data3: $4F6C;
    Data4: ($A7, $D3, $B0, $B5, $B0, $A7, $43, $14));

procedure DecodeProcessorGeneric(var Entry: TAbiHardwareErrorRecord; Data: PByte; Length: LongWord);
var
  Valid: QWord;
  Value: Byte;
begin
  Entry.Component := HardwareErrorComponentProcessor;
  AddSummary(Entry, 'processor error');
  if Length < 192 then
    Exit;
  Valid := ReadQuad(Data, 0);
  if ((Valid and $1) <> 0) and (Data[8] <= 2) then
    AddDetail(Entry, 'Processor type', ProcessorTypeNames[Data[8]]);
  if ((Valid and $2) <> 0) and (Data[9] <= 4) then
    AddDetail(Entry, 'Instruction set', ProcessorIsaNames[Data[9]]);
  if (Valid and $4) <> 0 then
    AddDetailBits(Entry, 'Error type', Data[10], 2, ProcessorErrorBits);
  if (Valid and $8) <> 0 then
  begin
    Value := Data[11];
    if Value <= 3 then
      AddDetail(Entry, 'Operation', ProcessorOperationNames[Value]);
  end;
  if (Valid and $10) <> 0 then
    AddDetailBits(Entry, 'Flags', Data[12], 2, ProcessorFlagBits);
  if (Valid and $20) <> 0 then
    AddDetailDecimal(Entry, 'Cache level', Data[13]);
  if (Valid and $40) <> 0 then
    AddDetailHex(Entry, 'Processor version', ReadQuad(Data, 16), 16);
  if (Valid and $100) <> 0 then
    AddDetailHex(Entry, 'Processor id', ReadQuad(Data, 152), 1);
  if (Valid and $200) <> 0 then
    AddDetailHex(Entry, 'Target address', ReadQuad(Data, 160), 16);
  if (Valid and $400) <> 0 then
    AddDetailHex(Entry, 'Requestor id', ReadQuad(Data, 168), 16);
  if (Valid and $800) <> 0 then
    AddDetailHex(Entry, 'Responder id', ReadQuad(Data, 176), 16);
  if (Valid and $1000) <> 0 then
    AddDetailHex(Entry, 'Instruction', ReadQuad(Data, 184), 16);
end;

procedure DecodeProcessorX86(var Entry: TAbiHardwareErrorRecord; Data: PByte; Length: LongWord);
var
  Valid: QWord;
  InfoCount: LongWord;
  Index: LongWord;
  Info: PByte;
  InfoValid: QWord;
  Kind: PChar;
begin
  Entry.Component := HardwareErrorComponentProcessor;
  AddSummary(Entry, 'x86 processor error');
  if Length < 64 then
    Exit;
  Valid := ReadQuad(Data, 0);
  if (Valid and 1) <> 0 then
  begin
    AddDetailDecimal(Entry, 'Local APIC id', ReadQuad(Data, 8));
    AddLocation(Entry, 'APIC ');
    AddLocationDecimal(Entry, ReadQuad(Data, 8));
  end;
  InfoCount := LongWord((Valid shr 2) and $3F);
  for Index := 1 to InfoCount do
  begin
    if 64 + QWord(Index) * 64 > Length then
      Break;
    Info := Data + 64 + (Index - 1) * 64;
    if GuidsEqual(PCperGuid(Info)^, X86CacheCheck) then
      Kind := 'cache check'
    else if GuidsEqual(PCperGuid(Info)^, X86TlbCheck) then
      Kind := 'TLB check'
    else if GuidsEqual(PCperGuid(Info)^, X86BusCheck) then
      Kind := 'bus check'
    else if GuidsEqual(PCperGuid(Info)^, X86MicroArchitectureCheck) then
      Kind := 'micro-architecture check'
    else
      Kind := 'unknown check';
    InfoValid := ReadQuad(Info, 16);
    BeginDetail(Entry, 'Error information');
    AppendDetail(Entry, Kind);
    if (InfoValid and 1) <> 0 then
    begin
      AppendDetail(Entry, ', check ');
      AppendDetailHex(Entry, ReadQuad(Info, 24), 16);
    end;
    if (InfoValid and 8) <> 0 then
    begin
      AppendDetail(Entry, ', IP ');
      AppendDetailHex(Entry, ReadQuad(Info, 56), 16);
    end;
    EndDetail(Entry);
  end;
end;

procedure DecodeProcessorArm(var Entry: TAbiHardwareErrorRecord; Data: PByte; Length: LongWord);
var
  Valid: LongWord;
  InfoCount: LongWord;
  Index: LongWord;
  Info: PByte;
  InfoValid: Word;
begin
  Entry.Component := HardwareErrorComponentProcessor;
  AddSummary(Entry, 'ARM processor error');
  if Length < 40 then
    Exit;
  Valid := ReadLong(Data, 0);
  InfoCount := ReadWord(Data, 4);
  if (Valid and 1) <> 0 then
  begin
    AddDetailHex(Entry, 'MPIDR', ReadQuad(Data, 16), 16);
    AddLocation(Entry, 'MPIDR 0x');
    AddLocationHex(Entry, ReadQuad(Data, 16), 1);
  end;
  if (Valid and 2) <> 0 then
    AddDetailDecimal(Entry, 'Affinity level', Data[12]);
  AddDetailHex(Entry, 'MIDR', ReadQuad(Data, 24), 16);
  for Index := 1 to InfoCount do
  begin
    if 40 + QWord(Index) * 32 > Length then
      Break;
    Info := Data + 40 + (Index - 1) * 32;
    InfoValid := ReadWord(Info, 2);
    BeginDetail(Entry, 'Error information');
    if Info[4] <= 3 then
      AppendDetail(Entry, ArmErrorTypeNames[Info[4]])
    else
      AppendDetail(Entry, 'unknown');
    AppendDetail(Entry, ' error, info ');
    AppendDetailHex(Entry, ReadQuad(Info, 8), 16);
    if (InfoValid and 8) <> 0 then
    begin
      AppendDetail(Entry, ', virtual ');
      AppendDetailHex(Entry, ReadQuad(Info, 16), 16);
    end;
    if (InfoValid and $10) <> 0 then
    begin
      AppendDetail(Entry, ', physical ');
      AppendDetailHex(Entry, ReadQuad(Info, 24), 16);
      if (Entry.Flags and HardwareErrorFlagAddressValid) = 0 then
      begin
        Entry.Flags := Entry.Flags or HardwareErrorFlagAddressValid;
        Entry.PhysicalAddress := ReadQuad(Info, 24);
      end;
    end;
    EndDetail(Entry);
  end;
end;

procedure DecodeMemory(var Entry: TAbiHardwareErrorRecord; Data: PByte; Length: LongWord);
var
  Valid: QWord;
  Kind: Byte;
begin
  Entry.Component := HardwareErrorComponentMemory;
  if Length < 73 then
  begin
    AddSummary(Entry, 'memory error');
    Exit;
  end;
  Valid := ReadQuad(Data, 0);
  Kind := 0;
  if (Valid and $4000) <> 0 then
    Kind := Data[72];
  if Kind > 15 then
    Kind := 16;
  if (Valid and $4000) <> 0 then
  begin
    AddSummary(Entry, 'memory error (');
    AddSummary(Entry, MemoryErrorTypeNames[Kind]);
    AddSummary(Entry, ')');
    AddDetail(Entry, 'Error type', MemoryErrorTypeNames[Kind]);
  end
  else
    AddSummary(Entry, 'memory error');
  if (Valid and $1) <> 0 then
    AddDetailHex(Entry, 'Error status', ReadQuad(Data, 8), 16);
  if (Valid and $2) <> 0 then
  begin
    Entry.Flags := Entry.Flags or HardwareErrorFlagAddressValid;
    Entry.PhysicalAddress := ReadQuad(Data, 16);
    AddDetailHex(Entry, 'Physical address', Entry.PhysicalAddress, 16);
    AddSummary(Entry, ' at 0x');
    AddSummaryHex(Entry, Entry.PhysicalAddress, 1);
  end;
  if (Valid and $4) <> 0 then
    AddDetailHex(Entry, 'Address mask', ReadQuad(Data, 24), 16);
  if (Valid and $8) <> 0 then
    AddDetailDecimal(Entry, 'Node', ReadWord(Data, 32));
  if (Valid and $10) <> 0 then
    AddDetailDecimal(Entry, 'Card', ReadWord(Data, 34));
  if (Valid and $20) <> 0 then
    AddDetailDecimal(Entry, 'Module', ReadWord(Data, 36));
  if (Valid and $40) <> 0 then
    AddDetailDecimal(Entry, 'Bank', ReadWord(Data, 38));
  if (Valid and $80) <> 0 then
    AddDetailDecimal(Entry, 'Device', ReadWord(Data, 40));
  if (Valid and $100) <> 0 then
    AddDetailDecimal(Entry, 'Row', ReadWord(Data, 42));
  if (Valid and $200) <> 0 then
    AddDetailDecimal(Entry, 'Column', ReadWord(Data, 44));
  if (Valid and $400) <> 0 then
    AddDetailDecimal(Entry, 'Bit position', ReadWord(Data, 46));
  if ((Valid and $8000) <> 0) and (Length >= 76) then
    AddDetailDecimal(Entry, 'Rank', ReadWord(Data, 74));
  if ((Valid and $10000) <> 0) and (Length >= 78) then
    AddDetailHex(Entry, 'Memory array handle (SMBIOS)', ReadWord(Data, 76), 4);
  if ((Valid and $20000) <> 0) and (Length >= 80) then
  begin
    AddDetailHex(Entry, 'Memory device handle (SMBIOS)', ReadWord(Data, 78), 4);
    AddLocation(Entry, 'memory device 0x');
    AddLocationHex(Entry, ReadWord(Data, 78), 4);
  end;
end;

procedure DecodePciExpress(var Entry: TAbiHardwareErrorRecord; Data: PByte; Length: LongWord);
var
  Valid: QWord;
  PortType: LongWord;
  Segment: Word;
  Bus, Device, FunctionNumber: Byte;
begin
  Entry.Component := HardwareErrorComponentPciDevice;
  AddSummary(Entry, 'PCI Express error');
  if Length < 208 then
    Exit;
  Valid := ReadQuad(Data, 0);
  if (Valid and $1) <> 0 then
  begin
    PortType := ReadLong(Data, 8);
    if PortType <= 10 then
      AddDetail(Entry, 'Port type', PciePortTypeNames[PortType]);
  end;
  if (Valid and $4) <> 0 then
  begin
    AddDetailHex(Entry, 'Command', ReadWord(Data, 16), 4);
    AddDetailHex(Entry, 'Status', ReadWord(Data, 18), 4);
  end;
  if (Valid and $8) <> 0 then
  begin
    BeginDetail(Entry, 'Device');
    AppendHexText(@Entry.Details[0], SizeOf(Entry.Details), ReadWord(Data, 24), 4);
    AppendDetail(Entry, ':');
    AppendHexText(@Entry.Details[0], SizeOf(Entry.Details), ReadWord(Data, 26), 4);
    AppendDetail(Entry, ', class ');
    AppendHexText(@Entry.Details[0], SizeOf(Entry.Details),
      Data[28] or (LongWord(Data[29]) shl 8) or (LongWord(Data[30]) shl 16), 6);
    EndDetail(Entry);
    FunctionNumber := Data[31];
    Device := Data[32];
    Segment := ReadWord(Data, 33);
    Bus := Data[35];
    SetPciFunction(Entry, Segment, Bus, Device, FunctionNumber);
  end;
  if (Valid and $10) <> 0 then
    AddDetailHex(Entry, 'Serial number', ReadQuad(Data, 40), 16);
  if (Valid and $20) <> 0 then
  begin
    AddDetailHex(Entry, 'Bridge secondary status', ReadWord(Data, 48), 4);
    AddDetailHex(Entry, 'Bridge control', ReadWord(Data, 50), 4);
  end;
  if (Valid and $80) <> 0 then
    DescribeAerRegisters(Entry, Data + 112, 96);
end;

procedure DecodeKernelRecord(constref Section: TCperSection; Source: LongWord; var Entry: TAbiHardwareErrorRecord);
var
  Flags: LongWord;
begin
  if Section.Length < SizeOf(TAbiHardwareErrorRecord) then
  begin
    AddSummary(Entry, 'kernel record (too short)');
    Exit;
  end;
  CopyMemory(@Entry, Section.Data, SizeOf(TAbiHardwareErrorRecord));
  Flags := Entry.Flags;
  Entry.Sequence := 0;
  Entry.TimeNanoseconds := 0;
  Entry.NodeId := 0;
  Entry.Source := Source;
  Entry.Flags := Flags or HardwareErrorFlagPreviousBoot;
end;

procedure DecodeCperSection(constref Section: TCperSection; Source: LongWord; out Entry: TAbiHardwareErrorRecord);
var
  Text: array[0..47] of Char;
begin
  StartHardwareErrorRecord(Entry, Source, RecordSeverityOfCper(Section.Severity), HardwareErrorComponentUnknown);
  if GuidsEqual(Section.SectionType, KernelRecordSection) then
  begin
    DecodeKernelRecord(Section, Source, Entry);
    Exit;
  end;
  if Source <> HardwareErrorSourceFirmware then
    Entry.Flags := Entry.Flags or HardwareErrorFlagPreviousBoot;
  Entry.WallSeconds := Section.WallSeconds;
  if GuidsEqual(Section.SectionType, SectionProcessorGeneric) then
    DecodeProcessorGeneric(Entry, Section.Data, Section.Length)
  else if GuidsEqual(Section.SectionType, SectionProcessorX86) then
    DecodeProcessorX86(Entry, Section.Data, Section.Length)
  else if GuidsEqual(Section.SectionType, SectionProcessorArm) then
    DecodeProcessorArm(Entry, Section.Data, Section.Length)
  else if GuidsEqual(Section.SectionType, SectionPlatformMemory) or
          GuidsEqual(Section.SectionType, SectionPlatformMemory2) then
    DecodeMemory(Entry, Section.Data, Section.Length)
  else if GuidsEqual(Section.SectionType, SectionPciExpress) then
    DecodePciExpress(Entry, Section.Data, Section.Length)
  else
  begin
    Entry.Component := HardwareErrorComponentPlatform;
    if GuidsEqual(Section.SectionType, SectionFirmwareErrorReference) then
      AddSummary(Entry, 'firmware error record reference')
    else if GuidsEqual(Section.SectionType, SectionPciBus) then
      AddSummary(Entry, 'PCI bus error')
    else if GuidsEqual(Section.SectionType, SectionPciDevice) then
      AddSummary(Entry, 'PCI device error')
    else
      AddSummary(Entry, 'platform error');
    Text[0] := #0;
    AppendGuidText(@Text[0], SizeOf(Text), Section.SectionType);
    AddDetail(Entry, 'Section type', @Text[0]);
  end;
  if Section.FruText[0] <> #0 then
  begin
    AddDetail(Entry, 'Part (FRU)', @Section.FruText[0]);
    if Entry.Location[0] = #0 then
      AddLocation(Entry, @Section.FruText[0]);
  end;
  AddDetail(Entry, 'Firmware severity', SeverityName(Entry.Severity));
  SetRaw(Entry, Section.Data, Section.Length);
end;

{ --- The kernel's own CPER record --- }

procedure WriteGuid(Data: PByte; Offset: LongWord; constref Guid: TCperGuid);
begin
  CopyMemory(@Data[Offset], @Guid, SizeOf(TCperGuid));
end;

function BuildKernelCperRecord(constref Entry: TAbiHardwareErrorRecord; RecordId: QWord; Buffer: PByte;
  Capacity: LongWord): LongWord;
var
  Total: LongWord;
  Descriptor: PByte;
  Severity: LongWord;
begin
  Total := CperRecordHeaderSize + CperSectionDescriptorSize + SizeOf(TAbiHardwareErrorRecord);
  if Capacity < Total then
    Exit(0);
  ZeroMemory(Buffer, Total);
  case Entry.Severity of
    HardwareErrorSeverityFatal: Severity := CperSeverityFatal;
    HardwareErrorSeverityRecoverable: Severity := CperSeverityRecoverable;
    HardwareErrorSeverityCorrected: Severity := CperSeverityCorrected;
  else
    Severity := CperSeverityInformational;
  end;
  Buffer[0] := Ord('C');
  Buffer[1] := Ord('P');
  Buffer[2] := Ord('E');
  Buffer[3] := Ord('R');
  { Revision 1.1 (UEFI 2.x). }
  Buffer[4] := 1;
  Buffer[5] := 1;
  WriteLong(Buffer, 6, $FFFFFFFF);
  Buffer[10] := 1;
  WriteLong(Buffer, 12, Severity);
  WriteLong(Buffer, 16, 0);
  WriteLong(Buffer, 20, Total);
  WriteGuid(Buffer, 64, KernelRecordCreator);
  WriteGuid(Buffer, 80, NotificationMachineCheck);
  WriteQuad(Buffer, 96, RecordId);
  Descriptor := Buffer + CperRecordHeaderSize;
  WriteLong(Descriptor, 0, CperRecordHeaderSize + CperSectionDescriptorSize);
  WriteLong(Descriptor, 4, SizeOf(TAbiHardwareErrorRecord));
  { Revision 1.1. }
  Descriptor[8] := 1;
  Descriptor[9] := 1;
  WriteGuid(Descriptor, 16, KernelRecordSection);
  WriteLong(Descriptor, 48, Severity);
  CopyMemory(@Buffer[CperRecordHeaderSize + CperSectionDescriptorSize], @Entry, SizeOf(TAbiHardwareErrorRecord));
  Result := Total;
end;

end.
