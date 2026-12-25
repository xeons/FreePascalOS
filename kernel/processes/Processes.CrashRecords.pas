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
  Crash records: what the system knows about a program that ended
  because it went wrong, kept for the programs that tell the user
  (the desktop's crash dialog, the log service's crash reports;
  docs/architecture/diagnostics.md, "Crash records").

  A record is text, one "Key: value" line each, built by the ending
  thread itself at passive level, in its address space (so its stack,
  image and module files can be read):

    CrashRecord: 1
    Sequence: 7
    Kind: fault
    Time: 1798000000
    ProcessId: 44
    Name: notepad
    Program: /bin/notepad
    ...
    Exception: page fault
    FaultAddress: 0x0000000000000000
    Register: rip 0x0000000000407AB6
    Frame: 0 0x0000000000407AB6 notepad 0x7AB6 NOTEPAD.SAVE 0x6
    Module: 0x0000000000400000 0x000000000041C000 notepad /bin/notepad

  Where they come from:

    fault           a processor exception no dispatcher took
                    (Processes.UserProcess.HandleUserException)
    signal          a crash signal the program sent itself (abort(),
                    a failed assert(), raise(SIGSEGV)): made as the
                    sending thread leaves the kernel
    out-of-memory   the out-of-memory policy ended it
    (a program's)   what a program writes to /dev/crashes
                    (Processes.CrashDevice): its runtime's report of an
                    unhandled exception, or the desktop's of a program
                    the user ended because it stopped responding; the
                    kernel puts its own lines (who, its modules, the
                    named frames of the addresses given, and the
                    processor exception the thread last had) in front

  The last CrashRecordCapacity records are kept in memory, in slots
  allocated at start (so a record can be kept when memory is short);
  each open of /dev/crashes reads those made after it opened, one
  record per read. A reader that is not root sees the whole record only
  of its own user's programs; of the others only who ended and how
  (Restricted: yes).

  Nothing here runs with interrupts disabled; building takes the
  process's lock (the modules) and reads files (the back trace).
}
unit Processes.CrashRecords;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Arch.TrapFrame,
  Kernel.Events,
  Processes.Process;

const
  CrashRecordFormatVersion = 1;
  CrashRecordCapacity = 16;
  CrashRecordTextCapacity = 12 * 1024;
  { The most a program writes in one report. }
  CrashReportBodyLimit = 8 * 1024;
  { The most addresses of a program's report that are named. }
  CrashReportAddressLimit = 32;
  { A processor exception the dispatcher was handed this recently is
    taken for the one a program's report is about. }
  DispatchedFaultReach = 10 * 1000;

  CrashKindNone = 0;
  CrashKindFault = 1;
  CrashKindSignal = 2;
  CrashKindOutOfMemory = 3;

type
  PCrashReader = ^TCrashReader;
  TCrashReader = record
    Next: PCrashReader;
    Previous: PCrashReader;
    LastSequence: QWord;
    UserId: LongWord;
    SeesEverything: Boolean;
    { Signaled while a record it has not read is kept. }
    Ready: TEvent;
  end;

procedure InitializeCrashRecords;

{ The record of a processor exception nobody took (Frame: where;
  Description: what), written to the kernel log as well: the back
  trace and the modules (Processes.UserBackTrace, .LoadedModules) under
  Tag. Passive level, interrupts enabled. }
procedure RecordFaultCrash(Process: PProcess; Frame: PTrapFrame; Description: PChar; FaultAddress: QWord;
  Tag: PChar);

{ Notes that the ending process gets a record of Kind (made by
  RecordPendingCrash): Thread (a PThread), if not nil, is the only one
  that may make it. Under the registry lock (no waiting, no memory). }
procedure NotePendingCrashLocked(Process: PProcess; Kind: LongWord; Signal: LongInt; Thread: Pointer;
  FootprintPages: QWord);
{ Signals whose default end means the program went wrong (Unix's core
  dumping ones). }
function SignalIsCrash(Signal: LongInt): Boolean;

{ Makes the record noted for the current process, if this thread is the
  one to (Frame: its user registers, nil if not known). Passive level. }
procedure RecordPendingCrash(Frame: PTrapFrame);

{ A report a program wrote (Text, Length bytes; Processes.CrashDevice):
  ErrorNone, ErrorInvalidArgument, ErrorNoSuchProcess or
  ErrorNotPermitted (a Subject the writer may not control). }
function SubmitCrashReport(Text: PChar; Length: QWord): LongInt;

{ Readers (the opens of /dev/crashes): records made from now on. }
function OpenCrashReader: PCrashReader;
procedure CloseCrashReader(Reader: PCrashReader);
{ The oldest record Reader has not read, into Buffer (cut short to
  Capacity); False if there is none. }
function TakeCrashRecord(Reader: PCrashReader; Buffer: PChar; Capacity: QWord; out Length: QWord): Boolean;

{ The text of the newest record whose ProcessId is ProcessId (for
  tests and the debug shell); False if none is kept. }
function FindCrashRecordOf(ProcessId: QWord; Buffer: PChar; Capacity: QWord; out Length: QWord): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.WallClock,
  Kernel.Arch.Exceptions,
  Objects.Manager,
  Processes.Thread,
  Processes.Security,
  Processes.LoadedModules,
  Processes.UserBackTrace,
  Processes.UserExceptions,
  Processes.ImageLoader,
  Processes.Paths,
  Processes.Arch.CrashRegisters,
  Runtime.Atomic,
  Debug.Output;

type
  TCrashSlot = record
    Sequence: QWord;
    ProcessId: QWord;
    UserId: LongWord;
    Length: QWord;
    Text: PChar;
  end;

  { A record being built. }
  TCrashText = record
    Buffer: PChar;
    Capacity: QWord;
    Length: QWord;
  end;
  PCrashText = ^TCrashText;

var
  RingLock: TMutex;
  Slots: array[0..CrashRecordCapacity - 1] of TCrashSlot;
  NewestSequence: QWord = 0;
  Readers: PCrashReader = nil;
  { Where a record is built when the heap has no room for one. }
  SpareLock: TMutex;
  SpareBuffer: PChar = nil;
  Initialized: Boolean = False;

{ --- Building text ------------------------------------------------------ }

procedure AddText(var Text: TCrashText; Value: PChar);
begin
  if Value = nil then
    Exit;
  while (Value^ <> #0) and (Text.Length + 1 < Text.Capacity) do
  begin
    { One line per field: what the program gave can hold no breaks. }
    if (Value^ < ' ') and (Value^ <> #10) then
      Text.Buffer[Text.Length] := ' '
    else
      Text.Buffer[Text.Length] := Value^;
    Inc(Text.Length);
    Inc(Value);
  end;
  Text.Buffer[Text.Length] := #0;
end;

{ Value on one line: a line break in it becomes a space. }
procedure AddValue(var Text: TCrashText; Value: PChar);
begin
  if Value = nil then
    Exit;
  while (Value^ <> #0) and (Text.Length + 1 < Text.Capacity) do
  begin
    if Value^ < ' ' then
      Text.Buffer[Text.Length] := ' '
    else
      Text.Buffer[Text.Length] := Value^;
    Inc(Text.Length);
    Inc(Value);
  end;
  Text.Buffer[Text.Length] := #0;
end;

procedure AddDecimal(var Text: TCrashText; Value: QWord);
var
  Number: TNumberText;
begin
  AddText(Text, FormatDecimal(Value, Number));
end;

procedure AddSignedDecimal(var Text: TCrashText; Value: Int64);
var
  Number: TNumberText;
begin
  AddText(Text, FormatSignedDecimal(Value, Number));
end;

procedure AddAddress(var Text: TCrashText; Value: QWord);
var
  Number: TNumberText;
begin
  AddText(Text, '0x');
  AddText(Text, FormatHexadecimal(Value, 16, Number));
end;

procedure AddHex(var Text: TCrashText; Value: QWord);
var
  Number: TNumberText;
begin
  AddText(Text, '0x');
  AddText(Text, FormatHexadecimal(Value, 1, Number));
end;

procedure AddKey(var Text: TCrashText; Key: PChar);
begin
  AddText(Text, Key);
  AddText(Text, ': ');
end;

procedure EndLine(var Text: TCrashText);
begin
  AddText(Text, #10);
end;

procedure AddField(var Text: TCrashText; Key, Value: PChar);
begin
  AddKey(Text, Key);
  AddValue(Text, Value);
  EndLine(Text);
end;

procedure AddNumberField(var Text: TCrashText; Key: PChar; Value: QWord);
begin
  AddKey(Text, Key);
  AddDecimal(Text, Value);
  EndLine(Text);
end;

procedure AddAddressField(var Text: TCrashText; Key: PChar; Value: QWord);
begin
  AddKey(Text, Key);
  AddAddress(Text, Value);
  EndLine(Text);
end;

{ --- Who it is -------------------------------------------------------- }

function KindName(Kind: LongWord): PChar;
begin
  case Kind of
    CrashKindFault: Result := 'fault';
    CrashKindSignal: Result := 'signal';
    CrashKindOutOfMemory: Result := 'out-of-memory';
  else
    Result := 'reported';
  end;
end;

function SignalName(Signal: LongInt): PChar;
begin
  case Signal of
    SignalQuit: Result := 'quit';
    SignalIllegalInstruction: Result := 'illegal instruction';
    SignalTrap: Result := 'trap';
    SignalAbort: Result := 'abort';
    SignalBus: Result := 'bus error';
    SignalFloatingPoint: Result := 'arithmetic error';
    SignalSegmentation: Result := 'segmentation fault';
  else
    Result := 'signal';
  end;
end;

function SignalIsCrash(Signal: LongInt): Boolean;
begin
  Result := Signal in [SignalQuit, SignalIllegalInstruction, SignalTrap, SignalAbort, SignalBus,
    SignalFloatingPoint, SignalSegmentation];
end;

procedure AddParent(var Text: TCrashText; Process: PProcess);
var
  Parent: PProcess;
  Name: array[0..ProcessNameLength - 1] of Char;
begin
  Name[0] := #0;
  LockProcessRegistryShared;
  Parent := FindRunningProcessLocked(Process^.ParentProcessId);
  if Parent <> nil then
    CopyText(@Name[0], @Parent^.Name[0], ProcessNameLength);
  UnlockProcessRegistry;
  AddNumberField(Text, 'ParentProcessId', Process^.ParentProcessId);
  if Name[0] <> #0 then
    AddField(Text, 'ParentName', @Name[0]);
end;

procedure NoteProgramPath(Context: Pointer; Name: PChar; Base, Limit: QWord; UserPath: PChar);
begin
  { The first module is the program. }
  if PChar(Context)^ = #0 then
    CopyText(PChar(Context), UserPath, ProcessPathCapacity);
end;

procedure AddIdentity(var Text: TCrashText; Process: PProcess; Kind: PChar; ThreadId: QWord);
var
  ProgramPath: array[0..ProcessPathCapacity - 1] of Char;
begin
  AddNumberField(Text, 'CrashRecord', CrashRecordFormatVersion);
  AddField(Text, 'Kind', Kind);
  AddKey(Text, 'Time');
  AddSignedDecimal(Text, WallClockSeconds);
  EndLine(Text);
  AddNumberField(Text, 'Uptime', UptimeMilliseconds);
  AddNumberField(Text, 'ProcessId', Process^.ProcessId);
  if ThreadId <> 0 then
    AddNumberField(Text, 'ThreadId', ThreadId);
  AddField(Text, 'Name', @Process^.Name[0]);
  ProgramPath[0] := #0;
  VisitProcessModules(Process, @NoteProgramPath, @ProgramPath[0]);
  if ProgramPath[0] <> #0 then
    AddField(Text, 'Program', @ProgramPath[0]);
  AddField(Text, 'CommandLine', @Process^.CommandLine[0]);
  AddField(Text, 'WorkingDirectory', @Process^.CurrentDirectory[0]);
  AddParent(Text, Process);
  AddNumberField(Text, 'UserId', Process^.Credentials.RealUserId);
  AddNumberField(Text, 'SessionId', Process^.SessionId);
  AddNumberField(Text, 'GroupId', Process^.GroupId);
end;

procedure AddRegister(Context: Pointer; Name: PChar; Value: QWord);
begin
  AddKey(PCrashText(Context)^, 'Register');
  AddText(PCrashText(Context)^, Name);
  AddText(PCrashText(Context)^, ' ');
  AddAddress(PCrashText(Context)^, Value);
  EndLine(PCrashText(Context)^);
end;

procedure AddRegisters(var Text: TCrashText; Process: PProcess; Frame: PTrapFrame);
begin
  { Registers show what the program held: not for one that may not be
    read (Processes.UserBackTrace). }
  if (Frame = nil) or Process^.ImageUnreadable then
    Exit;
  VisitCrashRegisters(Frame, @AddRegister, @Text);
end;

procedure AddFrame(Context: Pointer; constref Frame: TBackTraceFrame);
var
  Text: PCrashText;
begin
  Text := PCrashText(Context);
  AddKey(Text^, 'Frame');
  AddDecimal(Text^, LongWord(Frame.Index));
  AddText(Text^, ' ');
  AddAddress(Text^, Frame.Pc);
  if Frame.ModuleName = nil then
    AddText(Text^, ' - 0x0')
  else
  begin
    AddText(Text^, ' ');
    AddValue(Text^, Frame.ModuleName);
    AddText(Text^, ' ');
    AddHex(Text^, Frame.ModuleOffset);
  end;
  if Frame.SymbolName <> nil then
  begin
    AddText(Text^, ' ');
    AddValue(Text^, Frame.SymbolName);
    AddText(Text^, ' ');
    AddHex(Text^, Frame.SymbolOffset);
  end;
  EndLine(Text^);
end;

procedure AddModule(Context: Pointer; Name: PChar; Base, Limit: QWord; UserPath: PChar);
var
  Text: PCrashText;
begin
  Text := PCrashText(Context);
  AddKey(Text^, 'Module');
  AddAddress(Text^, Base);
  AddText(Text^, ' ');
  AddAddress(Text^, Limit);
  AddText(Text^, ' ');
  AddValue(Text^, Name);
  if (UserPath <> nil) and (UserPath^ <> #0) then
  begin
    AddText(Text^, ' ');
    AddValue(Text^, UserPath);
  end;
  EndLine(Text^);
end;

{ --- Keeping ---------------------------------------------------------- }

function StartText(out Text: TCrashText; out UsesSpare: Boolean): Boolean;
begin
  UsesSpare := False;
  Text.Length := 0;
  Text.Capacity := CrashRecordTextCapacity;
  Text.Buffer := PChar(AllocateKernelMemory(CrashRecordTextCapacity));
  if Text.Buffer = nil then
  begin
    if SpareBuffer = nil then
      Exit(False);
    AcquireMutex(SpareLock);
    UsesSpare := True;
    Text.Buffer := SpareBuffer;
  end;
  Text.Buffer[0] := #0;
  Result := True;
end;

procedure ReleaseText(var Text: TCrashText; UsesSpare: Boolean);
begin
  if UsesSpare then
    ReleaseMutex(SpareLock)
  else
    FreeKernelMemory(Text.Buffer);
  Text.Buffer := nil;
end;

procedure Publish(var Text: TCrashText; ProcessId: QWord; UserId: LongWord);
var
  Slot: ^TCrashSlot;
  Header: TCrashText;
  Reader: PCrashReader;
  Copied: QWord;
begin
  AcquireMutex(RingLock);
  Inc(NewestSequence);
  Slot := @Slots[NewestSequence mod CrashRecordCapacity];
  Slot^.Sequence := NewestSequence;
  Slot^.ProcessId := ProcessId;
  Slot^.UserId := UserId;
  Header.Buffer := Slot^.Text;
  Header.Capacity := CrashRecordTextCapacity;
  Header.Length := 0;
  Header.Buffer[0] := #0;
  AddNumberField(Header, 'Sequence', NewestSequence);
  Copied := Text.Length;
  if Header.Length + Copied + 1 > Header.Capacity then
    Copied := Header.Capacity - Header.Length - 1;
  CopyMemory(@Header.Buffer[Header.Length], Text.Buffer, Copied);
  Header.Length := Header.Length + Copied;
  Header.Buffer[Header.Length] := #0;
  Slot^.Length := Header.Length;
  Reader := Readers;
  while Reader <> nil do
  begin
    SignalEvent(Reader^.Ready);
    Reader := Reader^.Next;
  end;
  ReleaseMutex(RingLock);
end;

procedure NoteKept(Process: PProcess; Kind: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('crash');
  DebugWrite('record of ');
  DebugWrite(@Process^.Name[0]);
  DebugWrite(' (');
  DebugWriteDecimal(Process^.ProcessId);
  DebugWrite('): ');
  DebugWriteLine(Kind);
  DebugEndMessage;
end;

{ Whether this thread makes the process's record (only one does). }
function TakeRecordTurn(Process: PProcess): Boolean;
begin
  Result := AtomicCompareExchange32(Process^.CrashRecordMade, 1, 0) = 0;
end;

function CurrentThreadIdentity: QWord;
var
  Thread: PThread;
begin
  Thread := CurrentThreadObject;
  if Thread = nil then
    Result := 0
  else
    Result := Thread^.ControlBlock.ThreadId;
end;

{ --- Faults ----------------------------------------------------------- }

function ExceptionCodeName(Code: LongWord): PChar;
begin
  case Code of
    ExceptionAccessViolation: Result := 'access violation';
    ExceptionIntegerDivide: Result := 'integer divide by zero';
    ExceptionIntegerOverflow: Result := 'integer overflow';
    ExceptionBoundRange: Result := 'bound range exceeded';
    ExceptionIllegalInstruction: Result := 'illegal instruction';
    ExceptionBreakpoint: Result := 'breakpoint';
    ExceptionFloatingPoint: Result := 'floating point error';
    ExceptionSimdFloatingPoint: Result := 'SIMD floating point error';
    ExceptionAlignment: Result := 'misaligned access';
    ExceptionPrivilegedOperation: Result := 'privileged instruction';
    ExceptionStackOverflow: Result := 'stack overflow';
    ExceptionGuardPage: Result := 'guard page';
  else
    Result := 'processor exception';
  end;
end;

procedure AddFaultLines(var Text: TCrashText; Process: PProcess; Frame: PTrapFrame; Description: PChar;
  FaultAddress: QWord; IsPageFault: Boolean);
begin
  AddField(Text, 'Exception', Description);
  AddNumberField(Text, 'Vector', TrapFrameVector(Frame));
  AddKey(Text, 'ErrorCode');
  AddHex(Text, Frame^.ErrorCode);
  EndLine(Text);
  AddAddressField(Text, 'InstructionAddress', TrapFrameInstructionPointer(Frame));
  if IsPageFault then
  begin
    AddAddressField(Text, 'FaultAddress', FaultAddress);
    if LooksLikeStackOverflow(Frame, FaultAddress) then
      AddField(Text, 'StackOverflow', 'yes')
    else
      AddField(Text, 'StackOverflow', 'no');
  end;
end;

procedure RecordFaultCrash(Process: PProcess; Frame: PTrapFrame; Description: PChar; FaultAddress: QWord;
  Tag: PChar);
var
  Text: TCrashText;
  UsesSpare: Boolean;
  Taken: Boolean;
begin
  Taken := Initialized and TakeRecordTurn(Process) and StartText(Text, UsesSpare);
  if not Taken then
  begin
    WriteUserBackTrace(Process, Frame, Tag);
    WriteProcessModules(Process, Tag);
    Exit;
  end;
  AddIdentity(Text, Process, KindName(CrashKindFault), CurrentThreadIdentity);
  AddFaultLines(Text, Process, Frame, Description, FaultAddress, TrapFrameVector(Frame) = VectorPageFault);
  AddNumberField(Text, 'ExitStatus', ExitStatusException);
  AddRegisters(Text, Process, Frame);
  WriteUserBackTrace(Process, Frame, Tag, @AddFrame, @Text);
  WriteProcessModules(Process, Tag);
  VisitProcessModules(Process, @AddModule, @Text);
  Publish(Text, Process^.ProcessId, Process^.Credentials.RealUserId);
  ReleaseText(Text, UsesSpare);
  NoteKept(Process, 'fault');
end;

{ --- Ends decided elsewhere ------------------------------------------- }

procedure NotePendingCrashLocked(Process: PProcess; Kind: LongWord; Signal: LongInt; Thread: Pointer;
  FootprintPages: QWord);
begin
  if Process^.PendingCrashKind <> CrashKindNone then
    Exit;
  Process^.PendingCrashSignal := Signal;
  Process^.PendingCrashThread := Thread;
  Process^.PendingCrashFootprintPages := FootprintPages;
  Process^.PendingCrashKind := Kind;
end;

procedure RecordPendingCrash(Frame: PTrapFrame);
var
  Process: PProcess;
  Thread: PThread;
  Text: TCrashText;
  UsesSpare: Boolean;
  Kind: LongWord;
begin
  Process := CurrentProcess;
  Thread := CurrentThreadObject;
  if not Initialized or (Process = nil) or not Process^.IsUserProcess then
    Exit;
  Kind := Process^.PendingCrashKind;
  if (Kind = CrashKindNone) or (Process^.CrashRecordMade <> 0) then
    Exit;
  if (Process^.PendingCrashThread <> nil) and (Process^.PendingCrashThread <> Pointer(Thread)) then
    Exit;
  if not TakeRecordTurn(Process) or not StartText(Text, UsesSpare) then
    Exit;
  AddIdentity(Text, Process, KindName(Kind), CurrentThreadIdentity);
  if Kind = CrashKindSignal then
  begin
    AddKey(Text, 'Signal');
    AddDecimal(Text, LongWord(Process^.PendingCrashSignal));
    AddText(Text, ' ');
    AddText(Text, SignalName(Process^.PendingCrashSignal));
    EndLine(Text);
    AddNumberField(Text, 'ExitStatus', 128 + LongWord(Process^.PendingCrashSignal));
  end
  else
  begin
    AddNumberField(Text, 'FootprintBytes', Process^.PendingCrashFootprintPages * 4096);
    AddNumberField(Text, 'ExitStatus', ExitStatusOutOfMemory);
  end;
  if Frame <> nil then
  begin
    AddAddressField(Text, 'InstructionAddress', TrapFrameInstructionPointer(Frame));
    AddRegisters(Text, Process, Frame);
    WriteUserBackTrace(Process, Frame, 'crash', @AddFrame, @Text);
  end;
  VisitProcessModules(Process, @AddModule, @Text);
  Publish(Text, Process^.ProcessId, Process^.Credentials.RealUserId);
  ReleaseText(Text, UsesSpare);
  NoteKept(Process, KindName(Kind));
end;

{ --- Reports programs write ------------------------------------------- }

const
  { Lines only the kernel writes: a report's own are left out. }
  KernelKeys: array[0..24] of PChar = ('CrashRecord', 'Sequence', 'Time', 'Uptime', 'ProcessId',
    'ThreadId', 'Name', 'Program', 'CommandLine', 'WorkingDirectory', 'ParentProcessId', 'ParentName',
    'UserId', 'SessionId', 'GroupId', 'Exception', 'Vector', 'ErrorCode', 'InstructionAddress',
    'FaultAddress', 'StackOverflow', 'Register', 'Frame', 'Module', 'Reporter');
  ReportKinds: array[0..5] of PChar = ('exception', 'runtime-error', 'abort', 'not-responding', 'reported',
    'assertion');

type
  TReportLines = record
    Text: PChar;
    Length: QWord;
    Subject: QWord;
    Kind: array[0..31] of Char;
    Addresses: array[0..CrashReportAddressLimit - 1] of QWord;
    AddressCount: Integer;
  end;

{ The key of the line at Text (up to ':'), into Key; False if the line
  is not "Key: value". }
function LineKey(Text: PChar; Length: QWord; Key: PChar; KeyCapacity: QWord; out ValueStart: QWord): Boolean;
var
  Index: QWord;
begin
  Result := False;
  Index := 0;
  while (Index < Length) and (Index + 1 < KeyCapacity) and
        (Text[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '-']) do
  begin
    Key[Index] := Text[Index];
    Inc(Index);
  end;
  Key[Index] := #0;
  if (Index = 0) or (Index + 1 >= Length) or (Text[Index] <> ':') or (Text[Index + 1] <> ' ') then
    Exit;
  ValueStart := Index + 2;
  Result := True;
end;

function IsKernelKey(Key: PChar): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(KernelKeys) do
    if TextIsEqual(Key, KernelKeys[Index]) then
      Exit(True);
  Result := False;
end;

function IsReportKind(Kind: PChar): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(ReportKinds) do
    if TextIsEqual(Kind, ReportKinds[Index]) then
      Exit(True);
  Result := False;
end;

{ A number at Text, decimal or 0x hexadecimal; False if none. }
function ParseNumber(Text: PChar; Length: QWord; out Value: QWord): Boolean;
var
  Index: QWord;
  Digit: QWord;
  Base: QWord;
begin
  Value := 0;
  Index := 0;
  Base := 10;
  if (Length >= 2) and (Text[0] = '0') and (Text[1] in ['x', 'X']) then
  begin
    Base := 16;
    Index := 2;
  end;
  Result := Index < Length;
  while Index < Length do
  begin
    case Text[Index] of
      '0'..'9': Digit := Ord(Text[Index]) - Ord('0');
      'a'..'f': Digit := Ord(Text[Index]) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Text[Index]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    if Digit >= Base then
      Exit(False);
    Value := Value * Base + Digit;
    Inc(Index);
  end;
end;

{ Reads the lines a report is steered by: Subject, Kind, Address. }
procedure ScanReport(var Lines: TReportLines);
var
  Start, Finish, ValueStart: QWord;
  Key: array[0..31] of Char;
  Value: QWord;
begin
  Start := 0;
  while Start < Lines.Length do
  begin
    Finish := Start;
    while (Finish < Lines.Length) and (Lines.Text[Finish] <> #10) do
      Inc(Finish);
    if LineKey(@Lines.Text[Start], Finish - Start, @Key[0], SizeOf(Key), ValueStart) then
    begin
      if TextIsEqual(@Key[0], 'Subject') and
         ParseNumber(@Lines.Text[Start + ValueStart], Finish - Start - ValueStart, Value) then
        Lines.Subject := Value
      else if TextIsEqual(@Key[0], 'Address') and (Lines.AddressCount < CrashReportAddressLimit) and
         ParseNumber(@Lines.Text[Start + ValueStart], Finish - Start - ValueStart, Value) then
      begin
        Lines.Addresses[Lines.AddressCount] := Value;
        Inc(Lines.AddressCount);
      end
      else if TextIsEqual(@Key[0], 'Kind') and (Finish - Start - ValueStart < SizeOf(Lines.Kind)) then
      begin
        CopyMemory(@Lines.Kind[0], @Lines.Text[Start + ValueStart], Finish - Start - ValueStart);
        Lines.Kind[Finish - Start - ValueStart] := #0;
      end;
    end;
    Start := Finish + 1;
  end;
end;

{ The report's own lines, but for those only the kernel writes and
  those the kernel read already. }
procedure AddReportLines(var Text: TCrashText; const Lines: TReportLines);
var
  Start, Finish, ValueStart, Index: QWord;
  Key: array[0..31] of Char;
begin
  Start := 0;
  while Start < Lines.Length do
  begin
    Finish := Start;
    while (Finish < Lines.Length) and (Lines.Text[Finish] <> #10) do
      Inc(Finish);
    if LineKey(@Lines.Text[Start], Finish - Start, @Key[0], SizeOf(Key), ValueStart) and
       not IsKernelKey(@Key[0]) and not TextIsEqual(@Key[0], 'Kind') and
       not TextIsEqual(@Key[0], 'Subject') then
    begin
      Index := Start;
      while (Index < Finish) and (Text.Length + 2 < Text.Capacity) do
      begin
        if Lines.Text[Index] < ' ' then
          Text.Buffer[Text.Length] := ' '
        else
          Text.Buffer[Text.Length] := Lines.Text[Index];
        Inc(Text.Length);
        Inc(Index);
      end;
      Text.Buffer[Text.Length] := #0;
      EndLine(Text);
    end;
    Start := Finish + 1;
  end;
end;

{ The processor exception the current thread's dispatcher was handed
  last, if it was recent: what an unhandled exception's report is
  about. }
procedure AddDispatchedFault(var Text: TCrashText; Process: PProcess);
var
  Thread: PThread;
  Fault: ^TDispatchedFault;
begin
  Thread := CurrentThreadObject;
  if Thread = nil then
    Exit;
  Fault := @Thread^.LastFault;
  if (Fault^.At = 0) or (UptimeMilliseconds - Fault^.At > DispatchedFaultReach) then
    Exit;
  AddFaultLines(Text, Process, @Fault^.Frame, ExceptionCodeName(Fault^.Code), Fault^.FaultAddress,
    Fault^.Code in [ExceptionAccessViolation, ExceptionStackOverflow, ExceptionGuardPage]);
  AddNumberField(Text, 'ExceptionCode', Fault^.Code);
  AddRegisters(Text, Process, @Fault^.Frame);
end;

function SubmitCrashReport(Text: PChar; Length: QWord): LongInt;
var
  Lines: ^TReportLines;
  Writer, Subject: PProcess;
  Record_: TCrashText;
  UsesSpare: Boolean;
  IsSelf: Boolean;
begin
  if not Initialized then
    Exit(ErrorUnsupported);
  if (Text = nil) or (Length = 0) or (Length > CrashReportBodyLimit) then
    Exit(ErrorInvalidArgument);
  Writer := CurrentProcess;
  Lines := AllocateZeroedKernelMemory(SizeOf(TReportLines));
  if Lines = nil then
    Exit(ErrorOutOfMemory);
  Lines^.Text := Text;
  Lines^.Length := Length;
  ScanReport(Lines^);
  if Lines^.Kind[0] = #0 then
    CopyText(@Lines^.Kind[0], 'reported', SizeOf(Lines^.Kind));
  if not IsReportKind(@Lines^.Kind[0]) then
  begin
    FreeKernelMemory(Lines);
    Exit(ErrorInvalidArgument);
  end;
  IsSelf := (Lines^.Subject = 0) or (Lines^.Subject = Writer^.ProcessId);
  if IsSelf then
  begin
    Subject := Writer;
    ReferenceObject(Subject);
  end
  else
  begin
    LockProcessRegistryShared;
    Subject := FindRunningProcessLocked(Lines^.Subject);
    if Subject <> nil then
      ReferenceObject(Subject);
    UnlockProcessRegistry;
    if Subject = nil then
    begin
      FreeKernelMemory(Lines);
      Exit(ErrorNoSuchProcess);
    end;
    if not Subject^.IsUserProcess or not MayControlProcess(Writer, Subject) then
    begin
      DereferenceObject(Subject);
      FreeKernelMemory(Lines);
      Exit(ErrorNotPermitted);
    end;
  end;
  { A program's report about itself replaces the kernel's: one per end. }
  if IsSelf and (TakeRecordTurn(Subject) = False) then
  begin
    DereferenceObject(Subject);
    FreeKernelMemory(Lines);
    Exit(ErrorNone);
  end;
  if not StartText(Record_, UsesSpare) then
  begin
    DereferenceObject(Subject);
    FreeKernelMemory(Lines);
    Exit(ErrorOutOfMemory);
  end;
  AddIdentity(Record_, Subject, @Lines^.Kind[0], 0);
  if IsSelf then
    AddNumberField(Record_, 'ThreadId', CurrentThreadIdentity)
  else
  begin
    AddKey(Record_, 'Reporter');
    AddDecimal(Record_, Writer^.ProcessId);
    AddText(Record_, ' ');
    AddValue(Record_, @Writer^.Name[0]);
    EndLine(Record_);
  end;
  if IsSelf then
    AddDispatchedFault(Record_, Subject);
  AddReportLines(Record_, Lines^);
  if IsSelf and (Lines^.AddressCount > 0) then
    NameUserAddresses(Subject, @Lines^.Addresses[0], Lines^.AddressCount, @AddFrame, @Record_);
  VisitProcessModules(Subject, @AddModule, @Record_);
  Publish(Record_, Subject^.ProcessId, Subject^.Credentials.RealUserId);
  ReleaseText(Record_, UsesSpare);
  NoteKept(Subject, @Lines^.Kind[0]);
  DereferenceObject(Subject);
  FreeKernelMemory(Lines);
  Result := ErrorNone;
end;

{ --- Readers ---------------------------------------------------------- }

function OpenCrashReader: PCrashReader;
var
  Process: PProcess;
begin
  Result := PCrashReader(AllocateZeroedKernelMemory(SizeOf(TCrashReader)));
  if Result = nil then
    Exit;
  InitializeEvent(Result^.Ready, EventKindNotification, False);
  Process := CurrentProcess;
  if Process <> nil then
  begin
    Result^.UserId := Process^.Credentials.RealUserId;
    Result^.SeesEverything := Process^.Credentials.EffectiveUserId = RootUserId;
  end;
  AcquireMutex(RingLock);
  Result^.LastSequence := NewestSequence;
  Result^.Next := Readers;
  if Readers <> nil then
    Readers^.Previous := Result;
  Readers := Result;
  ReleaseMutex(RingLock);
end;

procedure CloseCrashReader(Reader: PCrashReader);
begin
  if Reader = nil then
    Exit;
  AcquireMutex(RingLock);
  if Reader^.Previous = nil then
    Readers := Reader^.Next
  else
    Reader^.Previous^.Next := Reader^.Next;
  if Reader^.Next <> nil then
    Reader^.Next^.Previous := Reader^.Previous;
  ReleaseMutex(RingLock);
  FreeKernelMemory(Reader);
end;

const
  { What a reader of another user's record sees. }
  RestrictedKeys: array[0..11] of PChar = ('Sequence', 'CrashRecord', 'Kind', 'Time', 'Uptime', 'ProcessId',
    'Name', 'ParentProcessId', 'ParentName', 'UserId', 'SessionId', 'ExitStatus');

function IsRestrictedKey(Key: PChar): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(RestrictedKeys) do
    if TextIsEqual(Key, RestrictedKeys[Index]) then
      Exit(True);
  Result := False;
end;

{ Slot's text, whole or (Restricted) only the lines anyone may see. }
procedure CopySlot(const Slot: TCrashSlot; Restricted: Boolean; Buffer: PChar; Capacity: QWord; out Length: QWord);
var
  Start, Finish, ValueStart, Count: QWord;
  Key: array[0..31] of Char;
  Text: TCrashText;
begin
  Length := 0;
  if Capacity = 0 then
    Exit;
  if not Restricted then
  begin
    Length := Slot.Length;
    if Length + 1 > Capacity then
      Length := Capacity - 1;
    CopyMemory(Buffer, Slot.Text, Length);
    Buffer[Length] := #0;
    Exit;
  end;
  Text.Buffer := Buffer;
  Text.Capacity := Capacity;
  Text.Length := 0;
  Buffer[0] := #0;
  Start := 0;
  while Start < Slot.Length do
  begin
    Finish := Start;
    while (Finish < Slot.Length) and (Slot.Text[Finish] <> #10) do
      Inc(Finish);
    if LineKey(@Slot.Text[Start], Finish - Start, @Key[0], SizeOf(Key), ValueStart) and
       IsRestrictedKey(@Key[0]) then
    begin
      Count := Finish - Start;
      if Text.Length + Count + 2 < Text.Capacity then
      begin
        CopyMemory(@Text.Buffer[Text.Length], @Slot.Text[Start], Count);
        Text.Length := Text.Length + Count;
        Text.Buffer[Text.Length] := #0;
        EndLine(Text);
      end;
    end;
    Start := Finish + 1;
  end;
  AddField(Text, 'Restricted', 'yes');
  Length := Text.Length;
end;

function TakeCrashRecord(Reader: PCrashReader; Buffer: PChar; Capacity: QWord; out Length: QWord): Boolean;
var
  Wanted: QWord;
  Slot: ^TCrashSlot;
begin
  Result := False;
  Length := 0;
  AcquireMutex(RingLock);
  { The oldest kept after what it read (older ones were written over). }
  Wanted := Reader^.LastSequence + 1;
  if NewestSequence >= CrashRecordCapacity then
    if Wanted < NewestSequence - CrashRecordCapacity + 1 then
      Wanted := NewestSequence - CrashRecordCapacity + 1;
  if Wanted <= NewestSequence then
  begin
    Slot := @Slots[Wanted mod CrashRecordCapacity];
    CopySlot(Slot^, not Reader^.SeesEverything and (Slot^.UserId <> Reader^.UserId), Buffer, Capacity, Length);
    Reader^.LastSequence := Wanted;
    Result := True;
  end;
  if Reader^.LastSequence >= NewestSequence then
    ResetEvent(Reader^.Ready);
  ReleaseMutex(RingLock);
end;

function FindCrashRecordOf(ProcessId: QWord; Buffer: PChar; Capacity: QWord; out Length: QWord): Boolean;
var
  Sequence: QWord;
  Slot: ^TCrashSlot;
begin
  Result := False;
  Length := 0;
  AcquireMutex(RingLock);
  Sequence := NewestSequence;
  while (Sequence > 0) and (NewestSequence - Sequence < CrashRecordCapacity) do
  begin
    Slot := @Slots[Sequence mod CrashRecordCapacity];
    if Slot^.ProcessId = ProcessId then
    begin
      CopySlot(Slot^, False, Buffer, Capacity, Length);
      Result := True;
      Break;
    end;
    Dec(Sequence);
  end;
  ReleaseMutex(RingLock);
end;

procedure InitializeCrashRecords;
var
  Index: Integer;
begin
  InitializeMutex(RingLock);
  InitializeMutex(SpareLock);
  for Index := 0 to CrashRecordCapacity - 1 do
  begin
    Slots[Index].Text := PChar(AllocateZeroedKernelMemory(CrashRecordTextCapacity));
    if Slots[Index].Text = nil then
      Exit;
  end;
  SpareBuffer := PChar(AllocateKernelMemory(CrashRecordTextCapacity));
  Initialized := True;
end;

end.
