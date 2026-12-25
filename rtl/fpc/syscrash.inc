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
  Crash reports that can be symbolized: every address of a back trace
  ("An unhandled exception occurred at $...", "Runtime error 216 at
  $...", heap check reports) is followed by the module it lies in and
  its offset there,

    An unhandled exception occurred at $0000000000412345:
    EAccessViolation: Access violation
      $0000000000412345  coretest+$12345
      $00007F0000034567  libsystem.so+$34567

  and a process that ends with an error after writing a back trace lists
  its modules on the error output as its last words:

    Modules:
      $0000000000400000-$0000000000452000 coretest
      $00007F0000000000-$00007F00000A3000 libsystem.so

  The modules come from the kernel (CallGetProcessModules), so this
  holds wherever they were loaded. scripts/symbolize.py turns such a
  report into routine names.

  The same program also leaves a crash report, for the desktop's crash
  dialog and the log service (docs/architecture/diagnostics.md, "Crash
  records"): an unhandled exception (SysUtils notes its class, message
  and frames, NoteCrashException) or a runtime error ends with a write
  to /dev/crashes,

    Kind: exception
    ExitStatus: 217
    Message: EAccessViolation: Access violation
    Address: 0x0000000000412345
    Address: 0x0000000000412400

  and the kernel adds who the program is, its modules, the addresses'
  routines and the processor exception it last had.
}

const
  CrashModuleCapacity = 64;

var
  CrashModules: array[0..CrashModuleCapacity - 1] of TAbiModuleInformation;
  BackTraceWasWritten: Boolean = False;

const
  CrashAddressCapacity = 32;
  CrashReportCapacity = 4096;

var
  CrashAddresses: array[0..CrashAddressCapacity - 1] of QWord;
  CrashAddressCount: LongInt = 0;
  CrashExceptionText: ShortString = '';
  CrashExceptionNoted: Boolean = False;
  CrashReportWritten: Boolean = False;
  CrashReport: array[0..CrashReportCapacity - 1] of Char;
  CrashReportLength: LongInt;

procedure NoteCrashAddress(Address: QWord);
begin
  if CrashAddressCount < CrashAddressCapacity then
  begin
    CrashAddresses[CrashAddressCount] := Address;
    Inc(CrashAddressCount);
  end;
end;


function FetchCrashModules: LongInt;
var
  Count: Int64;
begin
  Count := SystemCall(CallGetProcessModules, QWord(@CrashModules[0]), CrashModuleCapacity, 0, 0, 0, 0);
  if Count < 0 then
    Count := 0;
  if Count > CrashModuleCapacity then
    Count := CrashModuleCapacity;
  FetchCrashModules := LongInt(Count);
end;

function ModuleNameText(constref Module: TAbiModuleInformation): ShortString;
var
  Text: ShortString;
  Index: LongInt;
begin
  Text := '';
  Index := 0;
  while (Index < AbiModuleNameCapacity) and (Module.Name[Index] <> #0) and (Length(Text) < 200) do
  begin
    Text := Text + Module.Name[Index];
    Inc(Index);
  end;
  ModuleNameText := Text;
end;

{ Value in hexadecimal without leading zeros. }
function ShortHexText(Value: QWord): ShortString;
var
  Text: ShortString;
begin
  Text := HexStr(Value, 16);
  while (Length(Text) > 1) and (Text[1] = '0') do
    Delete(Text, 1, 1);
  ShortHexText := Text;
end;

function ModuleBackTraceStr(Addr: CodePointer): ShortString;
var
  Text: ShortString;
  Address: QWord;
  Count: LongInt;
  Index: LongInt;
begin
  BackTraceWasWritten := True;
  Address := QWord(PtrUInt(Addr));
  { A runtime error's back trace: kept for the crash report (an
    exception's frames were noted already). }
  if not CrashExceptionNoted then
    NoteCrashAddress(Address);
  Text := '  $' + HexStr(Address, 16);
  Count := FetchCrashModules;
  Index := 0;
  while Index < Count do
  begin
    if (Address >= CrashModules[Index].Base) and (Address < CrashModules[Index].Limit) then
    begin
      Text := Text + '  ' + ModuleNameText(CrashModules[Index]) + '+$' +
        ShortHexText(Address - CrashModules[Index].Base);
      Break;
    end;
    Inc(Index);
  end;
  ModuleBackTraceStr := Text;
end;

procedure NoteModuleBackTrace;
begin
  BackTraceWasWritten := True;
end;

procedure WriteErrorText(const Text: ShortString);
begin
  SystemCall(CallWrite, StdErrorHandle, QWord(@Text[1]), Length(Text), 0, 0, 0);
end;

{ The module list after a crash report (see above); System_exit calls
  it, when the error output has been flushed. }
procedure WriteCrashModuleList;
var
  Count: LongInt;
  Index: LongInt;
begin
  if not BackTraceWasWritten or (ExitCode = 0) then
    Exit;
  Count := FetchCrashModules;
  if Count = 0 then
    Exit;
  WriteErrorText('Modules:' + LineEnding);
  Index := 0;
  while Index < Count do
  begin
    WriteErrorText('  $' + HexStr(CrashModules[Index].Base, 16) + '-$' +
      HexStr(CrashModules[Index].Limit, 16) + ' ' + ModuleNameText(CrashModules[Index]) + LineEnding);
    Inc(Index);
  end;
end;

procedure NoteCrashException(const Text: ShortString; Address: CodePointer; FrameCount: LongInt;
  Frames: PCodePointer);
var
  Index: LongInt;
begin
  if CrashExceptionNoted then
    Exit;
  CrashExceptionNoted := True;
  CrashExceptionText := Text;
  CrashAddressCount := 0;
  NoteCrashAddress(QWord(PtrUInt(Address)));
  Index := 0;
  while (Index < FrameCount) and (Frames <> nil) do
  begin
    NoteCrashAddress(QWord(PtrUInt(Frames[Index])));
    Inc(Index);
  end;
end;

procedure AddToCrashReport(const Text: ShortString);
var
  Index: LongInt;
begin
  Index := 1;
  while (Index <= Length(Text)) and (CrashReportLength < CrashReportCapacity) do
  begin
    CrashReport[CrashReportLength] := Text[Index];
    Inc(CrashReportLength);
    Inc(Index);
  end;
end;

function DecimalText(Value: LongInt): ShortString;
var
  Text: ShortString;
begin
  Str(Value, Text);
  DecimalText := Text;
end;

{ The report of a program ending with an unhandled exception or a
  runtime error (above); System_exit calls it first. }
procedure WriteCrashReport;
var
  Handle: Int64;
  Index: LongInt;
begin
  if CrashReportWritten or (ExitCode = 0) then
    Exit;
  if not CrashExceptionNoted and ((ErrorAddr = nil) or (ExitCode < 200) or (ExitCode > 255)) then
    Exit;
  CrashReportWritten := True;
  CrashReportLength := 0;
  if CrashExceptionNoted then
  begin
    AddToCrashReport('Kind: exception' + LineEnding);
    AddToCrashReport('Message: ' + CrashExceptionText + LineEnding);
  end
  else
  begin
    AddToCrashReport('Kind: runtime-error' + LineEnding);
    AddToCrashReport('Message: Runtime error ' + DecimalText(ExitCode) + LineEnding);
    AddToCrashReport('RuntimeError: ' + DecimalText(ExitCode) + LineEnding);
    { The runtime's own back trace named the error's address first. }
    if CrashAddressCount = 0 then
      NoteCrashAddress(QWord(PtrUInt(ErrorAddr)));
  end;
  AddToCrashReport('ExitStatus: ' + DecimalText(ExitCode) + LineEnding);
  Index := 0;
  while Index < CrashAddressCount do
  begin
    AddToCrashReport('Address: 0x' + HexStr(CrashAddresses[Index], 16) + LineEnding);
    Inc(Index);
  end;
  Handle := SystemCall(CallOpen, QWord(PChar('/dev/crashes')), OpenWrite, 0, 0, 0, 0);
  if Handle < 0 then
    Exit;
  SystemCall(CallWrite, QWord(Handle), QWord(@CrashReport[0]), QWord(CrashReportLength), 0, 0, 0);
  SystemCall(CallClose, QWord(Handle), 0, 0, 0, 0, 0);
end;
