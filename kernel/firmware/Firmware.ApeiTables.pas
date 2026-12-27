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
  ACPI Platform Error Interfaces (ACPI 6.5, 18): the tables read.

  - HEST, the error sources: each generic hardware error source (GHES,
    types 9 and 10) with where its error status block's address is, how
    it notifies (polled, SCI, GPIO, NMI, ...) and, for version 2, its
    read acknowledge register; the other types counted (machine check,
    corrected machine check, NMI, AER root port/endpoint/bridge: those
    say the firmware handles them, "firmware first").
  - BERT, the boot error region: where the previous boot's error status
    block is.
  - ERST and EINJ: their action tables (serialization instructions),
    each entry an action, an instruction, a register, a value and a
    mask (run by Io.ApeiRegisters).

  Plain Pascal (host test); the tables come in as bytes.
}
unit Firmware.ApeiTables;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumGenericSources = 32;
  MaximumApeiInstructions = 64;

  { HEST error source types. }
  HestMachineCheck = 0;
  HestCorrectedMachineCheck = 1;
  HestNonMaskableInterrupt = 2;
  HestAerRootPort = 6;
  HestAerEndpoint = 7;
  HestAerBridge = 8;
  HestGenericError = 9;
  HestGenericErrorVersion2 = 10;
  HestDeferredMachineCheck = 11;

  { Notification types (HEST Hardware Error Notification). }
  NotifyPolled = 0;
  NotifyExternalInterrupt = 1;
  NotifyLocalInterrupt = 2;
  NotifySci = 3;
  NotifyNmi = 4;
  NotifyCorrectedMachineCheck = 5;
  NotifyMachineCheck = 6;
  NotifyGpio = 7;
  NotifySynchronousExternalAbort = 8;
  NotifySError = 9;
  NotifyInterruptVector = 10;
  NotifySoftwareDelegated = 11;

  { Flags of the machine check and AER entries. }
  HestFlagFirmwareFirst = 1;
  HestFlagGlobal = 2;
  HestFlagGhesAssist = 4;

  { Generic address space ids. }
  AddressSpaceMemory = 0;
  AddressSpaceIo = 1;

  { The APEI instructions (ERST uses all, EINJ the first five). }
  ApeiReadRegister = 0;
  ApeiReadRegisterValue = 1;
  ApeiWriteRegister = 2;
  ApeiWriteRegisterValue = 3;
  ApeiNoOperation = 4;
  ApeiLoadVariable1 = 5;
  ApeiLoadVariable2 = 6;
  ApeiStoreVariable1 = 7;
  ApeiAdd = 8;
  ApeiSubtract = 9;
  ApeiAddValue = 10;
  ApeiSubtractValue = 11;
  ApeiStall = 12;
  ApeiStallWhileTrue = 13;
  ApeiSkipNextIfTrue = 14;
  ApeiGoto = 15;
  ApeiSetSourceBase = 16;
  ApeiSetDestinationBase = 17;
  ApeiMoveData = 18;
  ApeiInstructionCount = 19;
  { Instruction flag: keep the register's other bits. }
  ApeiPreserveRegister = 1;

  { ERST actions. }
  ErstBeginWrite = 0;
  ErstBeginRead = 1;
  ErstBeginClear = 2;
  ErstEnd = 3;
  ErstSetRecordOffset = 4;
  ErstExecuteOperation = 5;
  ErstCheckBusyStatus = 6;
  ErstGetCommandStatus = 7;
  ErstGetRecordId = 8;
  ErstSetRecordId = 9;
  ErstGetRecordCount = 10;
  ErstBeginDummyWrite = 11;
  ErstGetErrorRange = 13;
  ErstGetErrorLength = 14;
  ErstGetErrorAttributes = 15;
  ErstExecuteTimings = 16;

  { EINJ actions. }
  EinjBeginOperation = 0;
  EinjGetTriggerTable = 1;
  EinjSetErrorType = 2;
  EinjGetErrorType = 3;
  EinjEndOperation = 4;
  EinjExecuteOperation = 5;
  EinjCheckBusyStatus = 6;
  EinjGetCommandStatus = 7;
  EinjSetErrorTypeWithAddress = 8;
  EinjGetExecuteTimings = 9;
  EinjTriggerError = $FF;

type
  TApeiAddress = record
    SpaceId: Byte;
    BitWidth: Byte;
    BitOffset: Byte;
    AccessSize: Byte;
    Address: QWord;
  end;

  TApeiInstruction = record
    Action: Byte;
    Instruction: Byte;
    Flags: Byte;
    Register: TApeiAddress;
    Value: QWord;
    Mask: QWord;
  end;

  TApeiActionTable = record
    Count: LongWord;
    Instructions: array[0..MaximumApeiInstructions - 1] of TApeiInstruction;
  end;

  TGenericSourceInfo = record
    SourceId: Word;
    Version2: Boolean;
    Enabled: Boolean;
    RelatedSourceId: Word;
    MaximumRawLength: LongWord;
    ErrorStatusAddress: TApeiAddress;
    NotifyType: Byte;
    PollIntervalMilliseconds: LongWord;
    NotifyVector: LongWord;
    ErrorBlockLength: LongWord;
    ReadAcknowledge: TApeiAddress;
    ReadAcknowledgePreserve: QWord;
    ReadAcknowledgeWrite: QWord;
  end;

  THestSummary = record
    GenericCount: LongWord;
    Generic: array[0..MaximumGenericSources - 1] of TGenericSourceInfo;
    { How many entries of each other type (index: the HEST type, 0..11). }
    TypeCounts: array[0..11] of LongWord;
    { The firmware handles PCIe AER (an AER entry with FIRMWARE_FIRST),
      or machine checks first. }
    AerFirmwareFirst: Boolean;
    MachineCheckFirmwareFirst: Boolean;
  end;

{ HEST (the whole table, its ACPI header included). }
function ParseHest(Table: PByte; Length: LongWord; out Summary: THestSummary): Boolean;
{ BERT: the boot error region. }
function ParseBert(Table: PByte; Length: LongWord; out RegionAddress: QWord; out RegionLength: LongWord): Boolean;
{ ERST and EINJ: their action tables. EINJ's flags byte is returned in
  Flags (0 for ERST). }
function ParseErst(Table: PByte; Length: LongWord; out Actions: TApeiActionTable): Boolean;
function ParseEinj(Table: PByte; Length: LongWord; out Actions: TApeiActionTable): Boolean;
{ EINJ's trigger table (at the address GET_TRIGGER_TABLE returned):
  header size, revision, table size, entry count, then entries. }
function ParseTriggerTable(Table: PByte; Length: LongWord; out Actions: TApeiActionTable): Boolean;
function TriggerTableLength(Table: PByte): LongWord;
function NotifyTypeName(NotifyType: Byte): PChar;
function ReadApeiAddress(Data: PByte): TApeiAddress;

implementation

uses
  Runtime.Memory;

const
  AcpiHeaderLength = 36;
  InstructionEntryLength = 32;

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

function ReadApeiAddress(Data: PByte): TApeiAddress;
begin
  Result.SpaceId := Data[0];
  Result.BitWidth := Data[1];
  Result.BitOffset := Data[2];
  Result.AccessSize := Data[3];
  Result.Address := ReadQuad(Data, 4);
end;

function NotifyTypeName(NotifyType: Byte): PChar;
begin
  case NotifyType of
    NotifyPolled: Result := 'polled';
    NotifyExternalInterrupt: Result := 'external interrupt';
    NotifyLocalInterrupt: Result := 'local interrupt';
    NotifySci: Result := 'SCI';
    NotifyNmi: Result := 'NMI';
    NotifyCorrectedMachineCheck: Result := 'CMCI';
    NotifyMachineCheck: Result := 'machine check';
    NotifyGpio: Result := 'GPIO';
    NotifySynchronousExternalAbort: Result := 'SEA';
    NotifySError: Result := 'SEI';
    NotifyInterruptVector: Result := 'GSIV';
    NotifySoftwareDelegated: Result := 'SDEI';
  else
    Result := 'unknown';
  end;
end;

{ Each HEST entry's length (ACPI 6.5, 18.3.2); 0 if unknown. }
function HestEntryLength(Entry: PByte; Remaining: LongWord): LongWord;
var
  Banks: LongWord;
begin
  Result := 0;
  case ReadWord(Entry, 0) of
    HestMachineCheck:
      if Remaining >= 40 then
      begin
        Banks := Entry[32];
        Result := 40 + Banks * 28;
      end;
    HestCorrectedMachineCheck, HestDeferredMachineCheck:
      if Remaining >= 48 then
      begin
        Banks := Entry[44];
        Result := 48 + Banks * 28;
      end;
    HestNonMaskableInterrupt:
      Result := 20;
    HestAerRootPort:
      Result := 48;
    HestAerEndpoint:
      Result := 44;
    HestAerBridge:
      Result := 56;
    HestGenericError:
      Result := 64;
    HestGenericErrorVersion2:
      Result := 92;
  end;
end;

function ParseHest(Table: PByte; Length: LongWord; out Summary: THestSummary): Boolean;
var
  Offset: LongWord;
  Count: LongWord;
  Index: LongWord;
  Entry: PByte;
  EntryLength: LongWord;
  Kind: Word;
  Source: ^TGenericSourceInfo;
begin
  ZeroMemory(@Summary, SizeOf(Summary));
  if (Table = nil) or (Length < AcpiHeaderLength + 4) then
    Exit(False);
  Count := ReadLong(Table, AcpiHeaderLength);
  Offset := AcpiHeaderLength + 4;
  for Index := 1 to Count do
  begin
    if Offset + 4 > Length then
      Break;
    Entry := Table + Offset;
    EntryLength := HestEntryLength(Entry, Length - Offset);
    if (EntryLength = 0) or (EntryLength > Length - Offset) then
      Break;
    Kind := ReadWord(Entry, 0);
    if Kind <= High(Summary.TypeCounts) then
      Inc(Summary.TypeCounts[Kind]);
    case Kind of
      HestMachineCheck, HestCorrectedMachineCheck, HestDeferredMachineCheck:
        if (Entry[6] and HestFlagFirmwareFirst) <> 0 then
          Summary.MachineCheckFirmwareFirst := True;
      HestAerRootPort, HestAerEndpoint, HestAerBridge:
        if (Entry[6] and HestFlagFirmwareFirst) <> 0 then
          Summary.AerFirmwareFirst := True;
      HestGenericError, HestGenericErrorVersion2:
        if Summary.GenericCount < MaximumGenericSources then
        begin
          Source := @Summary.Generic[Summary.GenericCount];
          Inc(Summary.GenericCount);
          Source^.SourceId := ReadWord(Entry, 2);
          Source^.RelatedSourceId := ReadWord(Entry, 4);
          Source^.Enabled := Entry[7] <> 0;
          Source^.MaximumRawLength := ReadLong(Entry, 16);
          Source^.ErrorStatusAddress := ReadApeiAddress(Entry + 20);
          Source^.NotifyType := Entry[32];
          Source^.PollIntervalMilliseconds := ReadLong(Entry + 32, 4);
          Source^.NotifyVector := ReadLong(Entry + 32, 8);
          Source^.ErrorBlockLength := ReadLong(Entry, 60);
          Source^.Version2 := Kind = HestGenericErrorVersion2;
          if Source^.Version2 then
          begin
            Source^.ReadAcknowledge := ReadApeiAddress(Entry + 64);
            Source^.ReadAcknowledgePreserve := ReadQuad(Entry, 76);
            Source^.ReadAcknowledgeWrite := ReadQuad(Entry, 84);
          end;
        end;
    end;
    Offset := Offset + EntryLength;
  end;
  Result := True;
end;

function ParseBert(Table: PByte; Length: LongWord; out RegionAddress: QWord; out RegionLength: LongWord): Boolean;
begin
  RegionAddress := 0;
  RegionLength := 0;
  if (Table = nil) or (Length < AcpiHeaderLength + 12) then
    Exit(False);
  RegionLength := ReadLong(Table, AcpiHeaderLength);
  RegionAddress := ReadQuad(Table, AcpiHeaderLength + 4);
  Result := (RegionAddress <> 0) and (RegionLength > 0);
end;

function ParseEntries(Entries: PByte; Count, Available: LongWord; out Actions: TApeiActionTable): Boolean;
var
  Index: LongWord;
  Entry: PByte;
  Instruction: ^TApeiInstruction;
begin
  ZeroMemory(@Actions, SizeOf(Actions));
  if QWord(Count) * InstructionEntryLength > Available then
    Count := Available div InstructionEntryLength;
  if Count > MaximumApeiInstructions then
    Exit(False);
  for Index := 1 to Count do
  begin
    Entry := Entries + (Index - 1) * InstructionEntryLength;
    Instruction := @Actions.Instructions[Index - 1];
    Instruction^.Action := Entry[0];
    Instruction^.Instruction := Entry[1];
    Instruction^.Flags := Entry[2];
    Instruction^.Register := ReadApeiAddress(Entry + 4);
    Instruction^.Value := ReadQuad(Entry, 16);
    Instruction^.Mask := ReadQuad(Entry, 24);
  end;
  Actions.Count := Count;
  Result := Count > 0;
end;

function ParseErst(Table: PByte; Length: LongWord; out Actions: TApeiActionTable): Boolean;
begin
  if (Table = nil) or (Length < AcpiHeaderLength + 12) then
  begin
    ZeroMemory(@Actions, SizeOf(Actions));
    Exit(False);
  end;
  Result := ParseEntries(Table + AcpiHeaderLength + 12, ReadLong(Table, AcpiHeaderLength + 8),
    Length - AcpiHeaderLength - 12, Actions);
end;

function ParseEinj(Table: PByte; Length: LongWord; out Actions: TApeiActionTable): Boolean;
begin
  if (Table = nil) or (Length < AcpiHeaderLength + 12) then
  begin
    ZeroMemory(@Actions, SizeOf(Actions));
    Exit(False);
  end;
  Result := ParseEntries(Table + AcpiHeaderLength + 12, ReadLong(Table, AcpiHeaderLength + 8),
    Length - AcpiHeaderLength - 12, Actions);
end;

function TriggerTableLength(Table: PByte): LongWord;
begin
  Result := ReadLong(Table, 8);
end;

function ParseTriggerTable(Table: PByte; Length: LongWord; out Actions: TApeiActionTable): Boolean;
var
  HeaderSize: LongWord;
begin
  ZeroMemory(@Actions, SizeOf(Actions));
  if (Table = nil) or (Length < 16) then
    Exit(False);
  HeaderSize := ReadLong(Table, 0);
  if (HeaderSize < 16) or (HeaderSize > Length) then
    Exit(False);
  Result := ParseEntries(Table + HeaderSize, ReadLong(Table, 12), Length - HeaderSize, Actions);
end;

end.
