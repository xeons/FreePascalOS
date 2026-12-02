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
  clibtest - a C library built by the C toolchain, loaded into a Pascal
  program with dynlibs

  Loads libcinterop.so (toolchain/ctest/cinterop.c, in /usr/lib) by its
  bare name - the loader finds it, libc.so and ld.so in /usr/lib - and
  checks, on the main thread, on threads the Pascal runtime started
  (BeginThread) and on a thread the library starts (pthread_create):

    * errno is set by the C library's calls and is each thread's own;
    * a __thread variable starts from its image (42) in every thread
      and is each thread's own;
    * memory crosses the boundary: C's malloc'd copy freed with C's
      free, a block from C's malloc freed by the library;
    * stdio reaches the process's standard streams: a line to stderr,
      and one left in stdout's buffer, which libc.so's destructor
      flushes when the program ends ("clibtest: buffered by C, flushed
      at exit" after the summary);
    * getenv sees the program's environment;
    * pthread mutexes (a recursive one owned by the thread id in the
      thread's control block) and keys work on Pascal threads;
    * callbacks into Pascal: a Pascal function called by C, qsort with a
      Pascal comparison, and a Pascal function running on a thread the
      C library started, using threadvars and strings there;
    * the dynamic linker's interface from C: dladdr, dl_iterate_phdr,
      dlopen and dlsym.

  Prints "ok NAME" or "FAIL NAME" per check and "clibtest: N checks, F
  failed"; exits with 1 if a check failed, 2 if the library is missing.
}
program clibtest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  dynlibs,
  Sys.Streams;

const
  LibraryName = 'libcinterop.so';
  ThreadCount = 4;
  IncrementsPerThread = 1000;
  ElfThreadValue = 42;
  ErrorBadHandle = 9; { EBADF }
  ErrorRange = 34; { ERANGE }

type
  TNumberFunction = function: LongInt; cdecl;
  TNumberToNumber = function(Value: LongInt): LongInt; cdecl;
  TAddressFunction = function: PLongInt; cdecl;
  TDuplicate = function(Text: PChar): PChar; cdecl;
  TAllocate = function(Size: PtrUInt): Pointer; cdecl;
  TRelease = procedure(Block: Pointer); cdecl;
  TFillSumAndFree = function(Block: PByte; Size: PtrUInt): PtrUInt; cdecl;
  TTextFunction = function(Text: PChar): LongInt; cdecl;
  TGetEnvironment = function(Name: PChar): PChar; cdecl;
  TLockedIncrements = function(Times: LongInt): PtrInt; cdecl;
  TValueCallback = function(Value: LongInt; Context: Pointer): LongInt; cdecl;
  TCallBack = function(Callback: TValueCallback; Value: LongInt; Context: Pointer): LongInt; cdecl;
  TCompare = function(First, Second: Pointer): LongInt; cdecl;
  TSort = procedure(Values: PLongInt; Count: PtrUInt; Compare: TCompare); cdecl;
  TThreadCallback = function(Value: LongInt): LongInt; cdecl;
  TRunInNewThread = function(Callback: TThreadCallback; Value: LongInt;
    ThreadValueSeen, ErrnoKept: PLongInt): LongInt; cdecl;

  TThreadReport = record
    Index: LongInt;
    ErrnoKept: Boolean;
    ThreadValueStart: LongInt;
    ThreadValueAfter: LongInt;
    ThreadValueAddress: PLongInt;
    KeyRoundTrip: LongInt;
    RecursiveLock: LongInt;
    CallBackResult: LongInt;
  end;
  PThreadReport = ^TThreadReport;

var
  Checks: Integer = 0;
  Failures: Integer = 0;

  FailingCallErrno: TNumberFunction;
  ErrnoSurvives: TNumberToNumber;
  ThreadAdd: TNumberToNumber;
  ThreadValueAddress: TAddressFunction;
  Duplicate: TDuplicate;
  Allocate: TAllocate;
  Release: TRelease;
  FillSumAndFree: TFillSumAndFree;
  CMalloc: TAllocate;
  CFree: TRelease;
  WriteStandardError: TTextFunction;
  BufferStandardOutput: TTextFunction;
  GetEnvironment: TGetEnvironment;
  LockedIncrements: TLockedIncrements;
  RecursiveLockWorks: TNumberFunction;
  KeyRoundTrip: TNumberToNumber;
  CallBack: TCallBack;
  Sort: TSort;
  RunInNewThread: TRunInNewThread;
  DladdrFindsItself: TNumberFunction;
  IterateFindsModules: TNumberFunction;
  DlsymWorks: TNumberFunction;

  Reports: array[0..ThreadCount - 1] of TThreadReport;
  MainThreadId: TThreadID;
  CallbackThreadId: TThreadID;
  CallbackText: string;

threadvar
  CallbackMark: LongInt;

procedure Check(Passed: Boolean; const Name: string);
begin
  Inc(Checks);
  if Passed then
    PrintStringLine('ok ' + Name)
  else
  begin
    PrintStringLine('FAIL ' + Name);
    Inc(Failures);
  end;
end;

procedure Finish;
begin
  PrintStringLine(Format('clibtest: %d checks, %d failed', [Checks, Failures]));
  FlushStandardStreams;
  if Failures > 0 then
    Halt(1);
end;

function Entry(Handle: TLibHandle; const Name: string): Pointer;
begin
  Result := GetProcedureAddress(Handle, Name);
  if Result = nil then
    Check(False, 'entry point ' + Name);
end;

procedure FindEntryPoints(Handle: TLibHandle);
begin
  FailingCallErrno := TNumberFunction(Entry(Handle, 'cinterop_failing_call_errno'));
  ErrnoSurvives := TNumberToNumber(Entry(Handle, 'cinterop_errno_survives'));
  ThreadAdd := TNumberToNumber(Entry(Handle, 'cinterop_thread_add'));
  ThreadValueAddress := TAddressFunction(Entry(Handle, 'cinterop_thread_value_address'));
  Duplicate := TDuplicate(Entry(Handle, 'cinterop_duplicate'));
  Allocate := TAllocate(Entry(Handle, 'cinterop_allocate'));
  Release := TRelease(Entry(Handle, 'cinterop_release'));
  FillSumAndFree := TFillSumAndFree(Entry(Handle, 'cinterop_fill_sum_and_free'));
  { The C library's own, found through the library that needs it. }
  CMalloc := TAllocate(Entry(Handle, 'malloc'));
  CFree := TRelease(Entry(Handle, 'free'));
  WriteStandardError := TTextFunction(Entry(Handle, 'cinterop_write_stderr'));
  BufferStandardOutput := TTextFunction(Entry(Handle, 'cinterop_buffer_stdout'));
  GetEnvironment := TGetEnvironment(Entry(Handle, 'cinterop_getenv'));
  LockedIncrements := TLockedIncrements(Entry(Handle, 'cinterop_locked_increments'));
  RecursiveLockWorks := TNumberFunction(Entry(Handle, 'cinterop_recursive_lock_works'));
  KeyRoundTrip := TNumberToNumber(Entry(Handle, 'cinterop_key_round_trip'));
  CallBack := TCallBack(Entry(Handle, 'cinterop_call_back'));
  Sort := TSort(Entry(Handle, 'cinterop_sort'));
  RunInNewThread := TRunInNewThread(Entry(Handle, 'cinterop_run_in_new_thread'));
  DladdrFindsItself := TNumberFunction(Entry(Handle, 'cinterop_dladdr_finds_itself'));
  IterateFindsModules := TNumberFunction(Entry(Handle, 'cinterop_iterate_finds_modules'));
  DlsymWorks := TNumberFunction(Entry(Handle, 'cinterop_dlsym_works'));
end;

{ --- Called by C --------------------------------------------------------- }

{ Value plus the number Context points at. }
function AddContext(Value: LongInt; Context: Pointer): LongInt; cdecl;
begin
  Result := Value + PLongInt(Context)^;
end;

function CompareNumbers(First, Second: Pointer): LongInt; cdecl;
begin
  Result := PLongInt(First)^ - PLongInt(Second)^;
end;

{ Runs on a thread the C library started: the Pascal runtime makes its
  threadvar block and the heap serves it. }
function OnCThread(Value: LongInt): LongInt; cdecl;
begin
  CallbackThreadId := GetCurrentThreadId;
  CallbackMark := Value;
  CallbackText := 'from C thread ' + IntToStr(Value);
  Result := CallbackMark * 3;
end;

{ --- Pascal threads ------------------------------------------------------- }

function RunThread(Argument: Pointer): PtrInt;
var
  Report: PThreadReport;
  Context: LongInt;
begin
  Report := PThreadReport(Argument);
  Report^.ThreadValueStart := ThreadAdd(0);
  Report^.ThreadValueAfter := ThreadAdd(Report^.Index + 1);
  Report^.ThreadValueAddress := ThreadValueAddress();
  Report^.ErrnoKept := ErrnoSurvives(100 + Report^.Index) = 100 + Report^.Index;
  Report^.KeyRoundTrip := KeyRoundTrip(10 + Report^.Index);
  Report^.RecursiveLock := RecursiveLockWorks();
  LockedIncrements(IncrementsPerThread);
  Context := 1000 * Report^.Index;
  Report^.CallBackResult := CallBack(@AddContext, Report^.Index, @Context);
  Result := 0;
end;

procedure CheckPascalThreads(MainThreadValue: PLongInt);
var
  Handles: array[0..ThreadCount - 1] of TThreadID;
  ThreadIds: array[0..ThreadCount - 1] of TThreadID;
  Index: Integer;
  Other: Integer;
  Distinct: Boolean;
  Report: PThreadReport;
begin
  for Index := 0 to ThreadCount - 1 do
  begin
    FillChar(Reports[Index], SizeOf(Reports[Index]), 0);
    Reports[Index].Index := Index;
    Handles[Index] := BeginThread(@RunThread, @Reports[Index], ThreadIds[Index]);
  end;
  for Index := 0 to ThreadCount - 1 do
  begin
    WaitForThreadTerminate(Handles[Index], -1);
    CloseThread(Handles[Index]);
  end;
  Distinct := True;
  for Index := 0 to ThreadCount - 1 do
  begin
    Report := @Reports[Index];
    Check(Report^.ThreadValueStart = ElfThreadValue, Format('thread %d: __thread starts from the image', [Index]));
    Check(Report^.ThreadValueAfter = ElfThreadValue + Index + 1, Format('thread %d: __thread keeps its value', [Index]));
    Check(Report^.ErrnoKept, Format('thread %d: errno is its own', [Index]));
    Check(Report^.KeyRoundTrip = 10 + Index, Format('thread %d: pthread key set and read', [Index]));
    Check(Report^.RecursiveLock = 1, Format('thread %d: recursive mutex', [Index]));
    Check(Report^.CallBackResult = Index * 2 + 1000 * Index + 1, Format('thread %d: callback into Pascal', [Index]));
    if (Report^.ThreadValueAddress = nil) or (Report^.ThreadValueAddress = MainThreadValue) then
      Distinct := False;
    for Other := Index + 1 to ThreadCount - 1 do
      if Report^.ThreadValueAddress = Reports[Other].ThreadValueAddress then
        Distinct := False;
  end;
  Check(Distinct, 'every thread has its own __thread variable');
  Check(LockedIncrements(0) = ThreadCount * IncrementsPerThread, 'mutex: no increment lost');
end;

{ --- Main thread ----------------------------------------------------------- }

procedure CheckMemory;
var
  Copy: PChar;
  Block: PByte;
begin
  Copy := Duplicate('across the boundary');
  Check((Copy <> nil) and (StrComp(Copy, 'across the boundary') = 0), 'a copy C allocated reads right');
  CFree(Copy);
  Block := CMalloc(100);
  Check(Block <> nil, 'C''s malloc called from Pascal');
  Check(FillSumAndFree(Block, 100) = 5050, 'a block Pascal got from C''s malloc, freed by C');
  Block := Allocate(4096);
  if Block <> nil then
  begin
    FillChar(Block^, 4096, $5A);
    Release(Block);
  end;
  Check(Block <> nil, 'a block C allocated, written by Pascal, freed by C');
end;

procedure CheckCallbacks;
var
  Context: LongInt;
  Values: array[0..5] of LongInt = (5, 3, 9, 1, 7, 2);
  ThreadValueSeen: LongInt;
  ErrnoKept: LongInt;
  Outcome: LongInt;
begin
  Context := 100;
  Check(CallBack(@AddContext, 10, @Context) = 121, 'C calls a Pascal function');
  Sort(@Values[0], Length(Values), @CompareNumbers);
  Check((Values[0] = 1) and (Values[1] = 2) and (Values[2] = 3) and (Values[3] = 5) and (Values[4] = 7) and
    (Values[5] = 9), 'qsort with a Pascal comparison');
  ThreadValueSeen := 0;
  ErrnoKept := 0;
  CallbackThreadId := MainThreadId;
  Outcome := RunInNewThread(@OnCThread, 7, @ThreadValueSeen, @ErrnoKept);
  Check(Outcome = 21, Format('Pascal runs on a thread C started (%d)', [Outcome]));
  Check(CallbackThreadId <> MainThreadId, 'that thread is another one');
  Check(CallbackText = 'from C thread 7', 'threadvars and strings work there');
  Check(ThreadValueSeen = ElfThreadValue, '__thread starts from the image in a thread C started');
  Check(ErrnoKept = 1, 'errno is its own in a thread C started');
end;

var
  Handle: TLibHandle;
  CEnvironment: PChar;
begin
  MainThreadId := GetCurrentThreadId;
  Handle := LoadLibrary(LibraryName);
  Check(Handle <> NilHandle, 'LoadLibrary ' + LibraryName + ' ' + GetLoadErrorStr);
  if Handle = NilHandle then
  begin
    Finish;
    Halt(2);
  end;
  FindEntryPoints(Handle);
  if Failures > 0 then
    Finish;

  Check(FailingCallErrno() = ErrorBadHandle, 'errno after a failing call');
  Check(ThreadAdd(0) = ElfThreadValue, '__thread starts from the image');
  Check(ThreadAdd(8) = ElfThreadValue + 8, '__thread keeps its value');
  CheckMemory;
  { Pascal's buffered output first, so C's line starts a line of its own
    when both go to one file. }
  FlushStandardStreams;
  Check(WriteStandardError('clibtest: written by C to stderr') > 0, 'fprintf to stderr');
  Check(BufferStandardOutput('clibtest: buffered by C, flushed at exit') = 1, 'fputs to stdout');
  CEnvironment := GetEnvironment('PATH');
  Check(((CEnvironment = nil) and (GetEnvironmentVariable('PATH') = '')) or
    ((CEnvironment <> nil) and (StrPas(CEnvironment) = GetEnvironmentVariable('PATH'))),
    'getenv sees the environment');
  Check(RecursiveLockWorks() = 1, 'recursive mutex');
  Check(KeyRoundTrip(5) = 5, 'pthread key set and read');
  CheckCallbacks;
  Check(DladdrFindsItself() = 1, 'dladdr names the library and the function');
  Check(IterateFindsModules() = 1, 'dl_iterate_phdr lists the modules');
  Check(DlsymWorks() = 1, 'dlopen and dlsym from C');
  CheckPascalThreads(ThreadValueAddress());
  Finish;
end.
