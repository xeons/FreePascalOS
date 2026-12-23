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
  The firmware's error record store (ERST, ACPI 6.5, 18.5): CPER records
  kept across a reset, as Linux's erst.c uses it (behaviour only).

  The kernel keeps there the record of a fatal hardware error as it
  panics (KeepFatalRecord, Io.HardwareErrorRecords): a CPER record with
  one section, the kernel's own (Firmware.CperRecords'
  KernelRecordSection), written through the error log address range
  and the serialization actions (Io.ApeiRegisters) without a lock or the
  heap; every register and the range were mapped at start.

  At start the store's records are read (GET_RECORD_ID until it repeats
  or says none, Linux's record id walk), each decoded into records of
  the previous boot (Source HardwareErrorSourceStoredRecord); the
  kernel's own are cleared from the store once read, others' (the
  firmware's, another OS's) are left in it.

  A store whose range is NVRAM (attribute bit 1) is not used: Linux
  does not either ("NVRAM ERST Log Address Range not implemented").
}
unit Io.ErrorRecordStore;

{$mode objfpc}
{$pointermath on}

interface

procedure StartErrorRecordStore;
function ErrorRecordStoreWasFound: Boolean;
function ErrorRecordStoreWorks: Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Runtime.Memory,
  Memory.DeviceMapping,
  Firmware.Acpi,
  Firmware.ApeiTables,
  Firmware.CperRecords,
  Kernel.Clock,
  Debug.Output,
  Io.ApeiRegisters,
  Io.HardwareErrorRecords,
  Io.HardwareErrorText;

const
  InvalidRecordId = High(QWord);
  StatusSuccess = 0;
  StatusRecordStoreEmpty = 4;
  StatusRecordNotFound = 5;
  RangeAttributeNvram = 2;
  OperationTimeoutNanoseconds = QWord(1000000000);
  MaximumRecordsRead = 64;
  { The largest range used (Linux takes what the firmware says). }
  MaximumRangeLength = 1024 * 1024;

var
  Prepared: TPreparedActions;
  Found: Boolean;
  Works: Boolean;
  Busy: PtrUInt;
  Range: PByte;
  RangeLength: LongWord;
  NextRecordId: QWord;

function ErrorRecordStoreWasFound: Boolean;
begin
  Result := Found;
end;

function ErrorRecordStoreWorks: Boolean;
begin
  Result := Works;
end;

{ Linux's __erst_write_to_storage and its siblings: the operation runs
  until CHECK_BUSY_STATUS says done; GET_COMMAND_STATUS's answer. }
function RunOperation(var Context: TApeiContext; out Status: QWord): Boolean;
var
  Deadline: QWord;
begin
  Status := High(QWord);
  if RunApeiAction(Prepared, ErstExecuteOperation, Context) <> ApeiDone then
    Exit(False);
  Deadline := ClockNanoseconds + OperationTimeoutNanoseconds;
  repeat
    if RunApeiAction(Prepared, ErstCheckBusyStatus, Context) <> ApeiDone then
      Exit(False);
    if Context.Value = 0 then
      Break;
    if ClockNanoseconds > Deadline then
      Exit(False);
    StallApeiMicroseconds(1);
  until False;
  if RunApeiAction(Prepared, ErstGetCommandStatus, Context) <> ApeiDone then
    Exit(False);
  Status := Context.Value;
  Result := RunOptionalApeiAction(Prepared, ErstEnd, Context) = ApeiDone;
end;

function WriteRecord(Length: LongWord): Boolean;
var
  Context: TApeiContext;
  Status: QWord;
begin
  ZeroMemory(@Context, SizeOf(Context));
  if RunOptionalApeiAction(Prepared, ErstBeginWrite, Context) <> ApeiDone then
    Exit(False);
  Context.Value := 0;
  if RunApeiAction(Prepared, ErstSetRecordOffset, Context) <> ApeiDone then
    Exit(False);
  Result := RunOperation(Context, Status) and (Status = StatusSuccess);
end;

function ReadRecord(RecordId: QWord): Boolean;
var
  Context: TApeiContext;
  Status: QWord;
begin
  ZeroMemory(@Context, SizeOf(Context));
  if RunOptionalApeiAction(Prepared, ErstBeginRead, Context) <> ApeiDone then
    Exit(False);
  Context.Value := 0;
  if RunApeiAction(Prepared, ErstSetRecordOffset, Context) <> ApeiDone then
    Exit(False);
  Context.Value := RecordId;
  if RunApeiAction(Prepared, ErstSetRecordId, Context) <> ApeiDone then
    Exit(False);
  Result := RunOperation(Context, Status) and (Status = StatusSuccess);
end;

function ClearRecord(RecordId: QWord): Boolean;
var
  Context: TApeiContext;
  Status: QWord;
begin
  ZeroMemory(@Context, SizeOf(Context));
  if RunOptionalApeiAction(Prepared, ErstBeginClear, Context) <> ApeiDone then
    Exit(False);
  Context.Value := RecordId;
  if RunApeiAction(Prepared, ErstSetRecordId, Context) <> ApeiDone then
    Exit(False);
  Result := RunOperation(Context, Status) and ((Status = StatusSuccess) or (Status = StatusRecordNotFound));
end;

function NextStoredRecordId(out RecordId: QWord): Boolean;
var
  Context: TApeiContext;
begin
  ZeroMemory(@Context, SizeOf(Context));
  RecordId := InvalidRecordId;
  if RunApeiAction(Prepared, ErstGetRecordId, Context) <> ApeiDone then
    Exit(False);
  RecordId := Context.Value;
  Result := (RecordId <> InvalidRecordId) and (RecordId <> 0);
end;

{ The panic path (KeepFatalRecord): no lock, no heap; a store busy with
  the thread is left alone. }
function KeepRecord(constref Entry: TAbiHardwareErrorRecord): Boolean;
var
  Length: LongWord;
begin
  Result := False;
  if not Works then
    Exit;
  if AtomicCompareExchange(Busy, 1, 0) <> 0 then
    Exit;
  {$push}{$Q-}{$R-} { a record id is a unique number, not a quantity }
  Inc(NextRecordId);
  {$pop}
  Length := BuildKernelCperRecord(Entry, NextRecordId, Range, RangeLength);
  if Length > 0 then
    Result := WriteRecord(Length);
  AtomicStore(Busy, 0);
end;

procedure ReportRecord(RecordId: QWord; out Ours: Boolean);
var
  Cursor: TCperRecordCursor;
  Section: TCperSection;
  Entry: TAbiHardwareErrorRecord;
  Length: LongWord;
begin
  Ours := False;
  Length := CperRecordLength(Range);
  if Length > RangeLength then
    Length := RangeLength;
  if not StartCperRecord(Range, Length, Cursor) then
    Exit;
  Ours := GuidsEqual(PCperGuid(Range + 64)^, KernelRecordCreator);
  while NextCperRecordSection(Cursor, Section) do
  begin
    DecodeCperSection(Section, HardwareErrorSourceStoredRecord, Entry);
    if Entry.Location[0] = #0 then
      AddLocation(Entry, 'previous boot');
    BeginDetail(Entry, 'Stored record');
    AppendDetailHex(Entry, RecordId, 16);
    if Ours then
      AppendDetail(Entry, ' (the kernel''s, kept as it panicked)');
    EndDetail(Entry);
    SubmitHardwareErrorRecord(Entry);
  end;
end;

procedure ReadStoredRecords;
var
  Seen: array[0..MaximumRecordsRead - 1] of QWord;
  SeenCount: LongWord;
  RecordId: QWord;
  Index: LongWord;
  Repeated: Boolean;
  Ours: Boolean;
  Reported: LongWord;
  Cleared: LongWord;
begin
  ZeroMemory(@Seen, SizeOf(Seen));
  SeenCount := 0;
  Reported := 0;
  Cleared := 0;
  while SeenCount < MaximumRecordsRead do
  begin
    if AtomicCompareExchange(Busy, 1, 0) <> 0 then
      Break;
    if not NextStoredRecordId(RecordId) then
    begin
      AtomicStore(Busy, 0);
      Break;
    end;
    Repeated := False;
    for Index := 1 to SeenCount do
      if Seen[Index - 1] = RecordId then
        Repeated := True;
    if Repeated then
    begin
      AtomicStore(Busy, 0);
      Break;
    end;
    Seen[SeenCount] := RecordId;
    Inc(SeenCount);
    if ReadRecord(RecordId) then
    begin
      ReportRecord(RecordId, Ours);
      Inc(Reported);
      if Ours and ClearRecord(RecordId) then
        Inc(Cleared);
    end;
    if RecordId > NextRecordId then
      NextRecordId := RecordId;
    AtomicStore(Busy, 0);
  end;
  DebugBeginMessage;
  DebugWriteTag('hardware');
  DebugWrite('error record store: ');
  DebugWriteDecimal(Reported);
  DebugWrite(' records read');
  if Cleared > 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Cleared);
    DebugWrite(' of the kernel''s cleared');
  end;
  DebugWrite(', ');
  DebugWriteDecimal(RangeLength);
  DebugWriteLine(' byte range');
  DebugEndMessage;
end;

procedure ContributeSummary(var Summary: TAbiHardwareErrorSummary);
begin
  if Found then
    Summary.FirmwareTables := Summary.FirmwareTables or FirmwareErrorTableErst;
  if Works then
    Summary.FirmwareTables := Summary.FirmwareTables or FirmwareErrorTableErstWorks;
end;

procedure Refuse(Reason: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('hardware');
  DebugWrite('error record store not used: ');
  DebugWriteLine(Reason);
  DebugEndMessage;
end;

procedure StartErrorRecordStore;
var
  Table: PAcpiTableHeader;
  Context: TApeiContext;
  Base, Length, Attributes: QWord;
begin
  RegisterSummaryContributor(@ContributeSummary);
  Table := FindAcpiTable('ERST', 0);
  if Table = nil then
    Exit;
  Found := True;
  if not ParseErst(PByte(Table), Table^.Length, Prepared.Actions) then
  begin
    Refuse('its action table could not be read');
    Exit;
  end;
  if not PrepareApeiActions(Prepared) then
  begin
    Refuse('a register is in an address space it cannot use');
    Exit;
  end;
  ZeroMemory(@Context, SizeOf(Context));
  if RunApeiAction(Prepared, ErstGetErrorRange, Context) <> ApeiDone then
    Exit;
  Base := Context.Value;
  if RunApeiAction(Prepared, ErstGetErrorLength, Context) <> ApeiDone then
    Exit;
  Length := Context.Value;
  if RunApeiAction(Prepared, ErstGetErrorAttributes, Context) <> ApeiDone then
    Exit;
  Attributes := Context.Value;
  if (Attributes and RangeAttributeNvram) <> 0 then
  begin
    Refuse('its range is NVRAM');
    Exit;
  end;
  if (Base = 0) or (Length < CperRecordHeaderSize + CperSectionDescriptorSize + SizeOf(TAbiHardwareErrorRecord)) then
  begin
    Refuse('its error log address range is too small');
    Exit;
  end;
  if Length > MaximumRangeLength then
    Length := MaximumRangeLength;
  RangeLength := LongWord(Length);
  Range := MapDeviceMemory(Base, RangeLength);
  if Range = nil then
    Exit;
  NextRecordId := QWord(CurrentWallClockTime) shl 16;
  ReadStoredRecords;
  Works := True;
  SetFatalRecordKeeper(@KeepRecord);
end;

end.
