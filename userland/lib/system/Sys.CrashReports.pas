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
  Crash records for programs (docs/architecture/diagnostics.md, "Crash
  records"): reading them from /dev/crashes, what they say in plain
  words, and the text report a user saves or copies.

  A record is the kernel's text (Processes.CrashRecords), "Key: value"
  lines; TCrashReport reads one and keeps its frames, registers and
  modules apart. ReasonText says in one sentence why the program
  ended ("It tried to read memory at 0x0 (a null pointer)."), and
  FormatCrashReport writes everything a report holds, the source lines
  of the frames where the module's debug information has them
  (Sys.SourceLines).

  OpenCrashFeed opens /dev/crashes: each open reads the records made
  after it opened, ReadCrashRecord one at a time (False when there is
  none; the handle is ready while there is one). SubmitCrashReport
  writes a report of a program's own, or of another (Subject).
}
unit Sys.CrashReports;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils;

const
  CrashFeedPath = '/dev/crashes';
  { The largest record (the kernel's CrashRecordTextCapacity). }
  CrashRecordReadCapacity = 16 * 1024;

  CrashKindFault = 'fault';
  CrashKindSignal = 'signal';
  CrashKindOutOfMemory = 'out-of-memory';
  CrashKindException = 'exception';
  CrashKindRuntimeError = 'runtime-error';
  CrashKindNotResponding = 'not-responding';
  CrashKindAbort = 'abort';
  CrashKindAssertion = 'assertion';

type
  TCrashFrame = record
    Index: LongInt;
    Address: QWord;
    { Empty for an address in no module. }
    ModuleName: string;
    ModuleOffset: QWord;
    { Empty where no routine was found. }
    Symbol: string;
    SymbolOffset: QWord;
    { Where the debug information has it (FindSourceLines). }
    SourceFile: string;
    SourceLine: LongInt;
  end;

  TCrashModule = record
    Base: QWord;
    Limit: QWord;
    Name: string;
    Path: string;
  end;

  TCrashRegister = record
    Name: string;
    Value: QWord;
  end;

  TCrashReport = class
  private
    FText: string;
    FFields: TStringList;
    FFrames: array of TCrashFrame;
    FModules: array of TCrashModule;
    FRegisters: array of TCrashRegister;
    FLogLines: TStringList;
    function GetFrame(Index: LongInt): TCrashFrame;
    function GetModule(Index: LongInt): TCrashModule;
    function GetRegister(Index: LongInt): TCrashRegister;
    procedure TakeLine(const Line: string);
  public
    constructor Create;
    destructor Destroy; override;
    { Reads a record (the kernel's text); False if it is not one. }
    function Parse(const RecordText: string): Boolean;
    { A field's value ('' if the record has none). }
    function Value(const Key: string): string;
    function NumberValue(const Key: string; Default: Int64 = 0): Int64;
    function HasValue(const Key: string): Boolean;
    function Kind: string;
    function Sequence: QWord;
    function ProcessId: QWord;
    function UserId: LongInt;
    function ProgramName: string;
    function ProgramPath: string;
    function CommandLine: string;
    function WorkingDirectory: string;
    function ParentName: string;
    function Time: Int64;
    function ExitStatus: LongInt;
    { Another user's program: only who ended and how. }
    function Restricted: Boolean;
    { The program and its arguments, as it was started (the kernel keeps
      them joined by spaces, so an argument with a space in it is
      split: the best there is). }
    function Arguments: TStringArray;
    { Fills in the frames' source lines from their modules' files. }
    procedure FindSourceLines;
    function FrameCount: LongInt;
    function ModuleCount: LongInt;
    function RegisterCount: LongInt;
    property Frames[Index: LongInt]: TCrashFrame read GetFrame;
    property Modules[Index: LongInt]: TCrashModule read GetModule;
    property Registers[Index: LongInt]: TCrashRegister read GetRegister;
    { The program's last log lines, filled in by whoever asks the log
      service for them. }
    property LogLines: TStringList read FLogLines;
    property Text: string read FText;
  end;

{ "Notepad" for notepad: the name of a program for a person. }
function ReadableProgramName(const Name: string): string;
{ One sentence: why the program ended. }
function ReasonText(Report: TCrashReport): string;
{ The exception in a few lines (what, where, how). }
function ExceptionText(Report: TCrashReport): string;
{ The back trace, a frame per line. }
function BackTraceText(Report: TCrashReport): string;
function FrameText(const Frame: TCrashFrame): string;
function RegistersText(Report: TCrashReport): string;
function ModulesText(Report: TCrashReport): string;
{ Time (wall clock seconds) as the local date and time with the offset
  from UTC; 'unknown' for 0. }
function TimeText(Time: Int64): string;
{ The whole report as text, for saving or copying: DisplayName is the
  program's name as the desktop shows it. }
function FormatCrashReport(Report: TCrashReport; const DisplayName: string): string;
{ "Notepad-2026-12-24-174000.txt" }
function CrashReportFileName(Report: TCrashReport; const DisplayName: string): string;

{ /dev/crashes for reading; a negative Abi error if it cannot be opened. }
function OpenCrashFeed: Int64;
{ The next record of Feed, into Text; False if there is none now. }
function ReadCrashRecord(Feed: Int64; out Text: string): Boolean;
{ Writes a report ("Key: value" lines; Subject 0 for the program's own):
  ErrorNone or an Abi error. }
function SubmitCrashReport(Subject: QWord; const Kind: string; const Lines: array of string): LongInt;

implementation

uses
  Abi.SystemCalls,
  Sys.Files,
  Sys.Errors,
  Sys.LocalTime,
  Sys.SourceLines;

{ --- TCrashReport ------------------------------------------------------ }

constructor TCrashReport.Create;
begin
  inherited Create;
  FFields := TStringList.Create;
  FFields.NameValueSeparator := #1;
  FLogLines := TStringList.Create;
end;

destructor TCrashReport.Destroy;
begin
  FFields.Free;
  FLogLines.Free;
  inherited Destroy;
end;

function ParseHex(const Text: string; out Value: QWord): Boolean;
var
  Digits: string;
  Code: LongInt;
begin
  Digits := Text;
  if (Length(Digits) > 2) and (Digits[1] = '0') and (Digits[2] in ['x', 'X']) then
    Digits := '$' + Copy(Digits, 3, MaxInt)
  else if Digits = '' then
    Exit(False);
  Val(Digits, Value, Code);
  Result := Code = 0;
end;

function NextWord(var Rest: string): string;
var
  Space: LongInt;
begin
  Rest := TrimLeft(Rest);
  Space := Pos(' ', Rest);
  if Space = 0 then
  begin
    Result := Rest;
    Rest := '';
  end
  else
  begin
    Result := Copy(Rest, 1, Space - 1);
    Rest := Copy(Rest, Space + 1, MaxInt);
  end;
end;

procedure TCrashReport.TakeLine(const Line: string);
var
  Colon: LongInt;
  Key, Rest: string;
  Frame: TCrashFrame;
  Module: TCrashModule;
  Register_: TCrashRegister;
  Number: QWord;
begin
  Colon := Pos(': ', Line);
  if Colon <= 1 then
    Exit;
  Key := Copy(Line, 1, Colon - 1);
  Rest := Copy(Line, Colon + 2, MaxInt);
  if Key = 'Frame' then
  begin
    Frame := Default(TCrashFrame);
    Frame.Index := StrToIntDef(NextWord(Rest), Length(FFrames));
    ParseHex(NextWord(Rest), Frame.Address);
    Frame.ModuleName := NextWord(Rest);
    if Frame.ModuleName = '-' then
      Frame.ModuleName := '';
    ParseHex(NextWord(Rest), Frame.ModuleOffset);
    Frame.Symbol := NextWord(Rest);
    if Frame.Symbol <> '' then
      ParseHex(NextWord(Rest), Frame.SymbolOffset);
    Insert(Frame, FFrames, Length(FFrames));
  end
  else if Key = 'Module' then
  begin
    Module := Default(TCrashModule);
    ParseHex(NextWord(Rest), Module.Base);
    ParseHex(NextWord(Rest), Module.Limit);
    Module.Name := NextWord(Rest);
    Module.Path := Trim(Rest);
    Insert(Module, FModules, Length(FModules));
  end
  else if Key = 'Register' then
  begin
    Register_.Name := NextWord(Rest);
    if ParseHex(NextWord(Rest), Number) then
    begin
      Register_.Value := Number;
      Insert(Register_, FRegisters, Length(FRegisters));
    end;
  end
  else if Key = 'Log' then
    FLogLines.Add(Rest)
  else if FFields.IndexOfName(Key) < 0 then
    FFields.Add(Key + #1 + Rest);
end;

function TCrashReport.Parse(const RecordText: string): Boolean;
var
  Lines: TStringArray;
  Line: string;
begin
  FText := RecordText;
  FFields.Clear;
  FFrames := nil;
  FModules := nil;
  FRegisters := nil;
  Lines := RecordText.Split([#10]);
  for Line in Lines do
    TakeLine(TrimRight(Line));
  Result := HasValue('CrashRecord') and HasValue('ProcessId');
end;

function TCrashReport.Value(const Key: string): string;
begin
  Result := FFields.Values[Key];
end;

function TCrashReport.NumberValue(const Key: string; Default: Int64): Int64;
var
  Found: string;
  Number: QWord;
begin
  Found := Value(Key);
  if (Length(Found) > 2) and (Found[2] = 'x') and ParseHex(Found, Number) then
    Exit(Int64(Number));
  Result := StrToInt64Def(NextWord(Found), Default);
end;

function TCrashReport.HasValue(const Key: string): Boolean;
begin
  Result := FFields.IndexOfName(Key) >= 0;
end;

function TCrashReport.Kind: string;
begin
  Result := Value('Kind');
end;

function TCrashReport.Sequence: QWord;
begin
  Result := QWord(NumberValue('Sequence'));
end;

function TCrashReport.ProcessId: QWord;
begin
  Result := QWord(NumberValue('ProcessId'));
end;

function TCrashReport.UserId: LongInt;
begin
  Result := LongInt(NumberValue('UserId', -1));
end;

function TCrashReport.ProgramName: string;
begin
  Result := Value('Name');
end;

function TCrashReport.ProgramPath: string;
begin
  Result := Value('Program');
end;

function TCrashReport.CommandLine: string;
begin
  Result := Value('CommandLine');
end;

function TCrashReport.WorkingDirectory: string;
begin
  Result := Value('WorkingDirectory');
end;

function TCrashReport.ParentName: string;
begin
  Result := Value('ParentName');
end;

function TCrashReport.Time: Int64;
begin
  Result := NumberValue('Time');
end;

function TCrashReport.ExitStatus: LongInt;
begin
  Result := LongInt(NumberValue('ExitStatus'));
end;

function TCrashReport.Restricted: Boolean;
begin
  Result := Value('Restricted') = 'yes';
end;

function TCrashReport.Arguments: TStringArray;
begin
  Result := CommandLine.Split([' '], TStringSplitOptions.ExcludeEmpty);
end;

function TCrashReport.GetFrame(Index: LongInt): TCrashFrame;
begin
  Result := FFrames[Index];
end;

function TCrashReport.GetModule(Index: LongInt): TCrashModule;
begin
  Result := FModules[Index];
end;

function TCrashReport.GetRegister(Index: LongInt): TCrashRegister;
begin
  Result := FRegisters[Index];
end;

function TCrashReport.FrameCount: LongInt;
begin
  Result := Length(FFrames);
end;

function TCrashReport.ModuleCount: LongInt;
begin
  Result := Length(FModules);
end;

function TCrashReport.RegisterCount: LongInt;
begin
  Result := Length(FRegisters);
end;

procedure TCrashReport.FindSourceLines;
var
  Index, ModuleIndex: LongInt;
  Path, FileName: string;
  Line: LongInt;
begin
  for Index := 0 to High(FFrames) do
  begin
    if FFrames[Index].ModuleName = '' then
      Continue;
    Path := '';
    for ModuleIndex := 0 to High(FModules) do
      if FModules[ModuleIndex].Name = FFrames[Index].ModuleName then
      begin
        Path := FModules[ModuleIndex].Path;
        Break;
      end;
    if Path = '' then
      Continue;
    { A return address is named by the call before it. }
    if FindSourceLine(Path, FFrames[Index].ModuleOffset - QWord(Ord(Index > 0)), FileName, Line) then
    begin
      FFrames[Index].SourceFile := FileName;
      FFrames[Index].SourceLine := Line;
    end;
  end;
end;

{ --- Words --------------------------------------------------------------- }

function ReadableProgramName(const Name: string): string;
begin
  Result := Name;
  if Result = '' then
    Exit('The program');
  Result[1] := UpCase(Result[1]);
end;

function AddressText(Value: QWord): string;
begin
  Result := '0x' + IntToHex(Value, 1);
end;

function RuntimeErrorMeaning(Error: LongInt): string;
begin
  case Error of
    200: Result := 'division by zero';
    201: Result := 'a value out of range';
    202: Result := 'a stack overflow';
    203: Result := 'out of memory';
    204: Result := 'an invalid pointer';
    205, 206, 207: Result := 'a floating point error';
    210: Result := 'an object not initialized';
    211: Result := 'an abstract method called';
    214: Result := 'a misaligned access';
    215: Result := 'an arithmetic overflow';
    216: Result := 'an invalid memory access';
    217: Result := 'an unhandled exception';
    218: Result := 'a privileged instruction';
    219: Result := 'an invalid type cast';
    227: Result := 'a failed assertion';
  else
    Result := '';
  end;
end;

{ The access a page fault was (x86-64 error code: bit 1 write, bit 4 an
  instruction fetch). }
function AccessVerb(Report: TCrashReport): string;
var
  ErrorCode: Int64;
begin
  Result := 'use';
  if Report.NumberValue('Vector', -1) <> 14 then
    Exit;
  ErrorCode := Report.NumberValue('ErrorCode', -1);
  if ErrorCode < 0 then
    Exit;
  if (ErrorCode and $10) <> 0 then
    Result := 'run code at'
  else if (ErrorCode and 2) <> 0 then
    Result := 'write to'
  else
    Result := 'read';
end;

function MemoryReason(Report: TCrashReport): string;
var
  Address: QWord;
  Verb: string;
begin
  if Report.Value('StackOverflow') = 'yes' then
    Exit('It ran out of stack space (a stack overflow), most likely by calling itself without end.');
  Address := QWord(Report.NumberValue('FaultAddress'));
  Verb := AccessVerb(Report);
  if Verb = 'run code at' then
    Result := 'It tried to run code at ' + AddressText(Address)
  else
    Result := 'It tried to ' + Verb + ' memory at ' + AddressText(Address);
  if Address < $10000 then
    Result := Result + ' (a null pointer).'
  else
    Result := Result + ', which it may not use.';
end;

function FaultReason(Report: TCrashReport): string;
var
  Exception_: string;
begin
  Exception_ := LowerCase(Report.Value('Exception'));
  if (Pos('page fault', Exception_) > 0) or (Pos('access violation', Exception_) > 0) or
     (Pos('guard page', Exception_) > 0) or (Pos('stack overflow', Exception_) > 0) or
     Report.HasValue('FaultAddress') then
    Result := MemoryReason(Report)
  else if Pos('divide', Exception_) > 0 then
    Result := 'It divided a number by zero.'
  else if Pos('overflow', Exception_) > 0 then
    Result := 'A calculation in it overflowed.'
  else if (Pos('invalid opcode', Exception_) > 0) or (Pos('illegal instruction', Exception_) > 0) then
    Result := 'It ran an instruction the processor does not have.'
  else if Pos('floating', Exception_) > 0 then
    Result := 'A floating point calculation in it failed.'
  else if Pos('breakpoint', Exception_) > 0 then
    Result := 'It stopped at a breakpoint with no debugger to take it.'
  else if Pos('protection', Exception_) > 0 then
    Result := 'It ran an instruction it may not use (a general protection fault).'
  else if Exception_ <> '' then
    Result := 'It caused a processor exception (' + Report.Value('Exception') + ').'
  else
    Result := 'It caused a processor exception.';
end;

function ReasonText(Report: TCrashReport): string;
var
  Kind, Message, Meaning: string;
  Signal: LongInt;
  Bytes: Int64;
begin
  Kind := Report.Kind;
  Message := Report.Value('Message');
  if Kind = CrashKindFault then
    Result := FaultReason(Report)
  else if Kind = CrashKindOutOfMemory then
  begin
    Bytes := Report.NumberValue('FootprintBytes');
    if Bytes > 0 then
      Result := Format('The system ran out of memory, and it was ended to free %d MiB.',
        [Bytes div (1024 * 1024)])
    else
      Result := 'The system ran out of memory, and it was ended to free some.';
  end
  else if Kind = CrashKindNotResponding then
    Result := 'It stopped responding, and you ended it.'
  else if Kind = CrashKindSignal then
  begin
    Signal := LongInt(Report.NumberValue('Signal'));
    case Signal of
      6: Result := 'It stopped itself because something went wrong inside it (it called abort).';
      11: Result := 'It tried to use memory it may not use (a segmentation fault).';
      4: Result := 'It ran an instruction the processor does not have.';
      7: Result := 'It tried to use memory that is not there (a bus error).';
      8: Result := 'A calculation in it failed (an arithmetic error).';
      5: Result := 'It stopped at a breakpoint with no debugger to take it.';
    else
      Result := 'It ended because of a signal (' + Report.Value('Signal') + ').';
    end;
  end
  else if Kind = CrashKindAssertion then
    Result := 'A check inside it failed: ' + Message
  else if Kind = CrashKindRuntimeError then
  begin
    Meaning := RuntimeErrorMeaning(LongInt(Report.NumberValue('RuntimeError', Report.ExitStatus)));
    if Report.HasValue('FaultAddress') then
      Result := MemoryReason(Report)
    else if Meaning <> '' then
      Result := Format('It stopped with runtime error %d (%s).', [Report.NumberValue('RuntimeError'), Meaning])
    else
      Result := 'It stopped with ' + LowerCase(Message) + '.';
  end
  else if Kind = CrashKindException then
  begin
    { A processor exception turned into the language's: it says more. }
    if Report.HasValue('FaultAddress') or (Pos('EAccessViolation', Message) = 1) then
      Result := FaultReason(Report)
    else if Report.HasValue('Exception') then
      Result := FaultReason(Report)
    else if Message <> '' then
      Result := 'It met an error it did not handle: ' + Message
    else
      Result := 'It met an error it did not handle.';
  end
  else if Message <> '' then
    Result := Message
  else
    Result := 'It ended unexpectedly.';
  if Report.Restricted and (Result = '') then
    Result := 'It ended unexpectedly.';
end;

function FrameText(const Frame: TCrashFrame): string;
begin
  Result := Format('#%-2d %s', [Frame.Index, '0x' + IntToHex(Frame.Address, 16)]);
  if Frame.ModuleName <> '' then
    Result := Result + '  ' + Frame.ModuleName + '+0x' + IntToHex(Frame.ModuleOffset, 1);
  if Frame.Symbol <> '' then
    Result := Result + '  ' + Frame.Symbol + '+0x' + IntToHex(Frame.SymbolOffset, 1);
  if Frame.SourceFile <> '' then
    Result := Result + Format('  (%s:%d)', [Frame.SourceFile, Frame.SourceLine]);
end;

function ExceptionText(Report: TCrashReport): string;
const
  Shown: array[0..13] of string = ('Kind', 'Message', 'Exception', 'Vector', 'ErrorCode', 'InstructionAddress',
    'FaultAddress', 'StackOverflow', 'Signal', 'RuntimeError', 'FootprintBytes', 'ExitStatus', 'Window',
    'Reporter');
var
  Key: string;
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.Add(ReasonText(Report));
    Lines.Add('');
    for Key in Shown do
      if Report.HasValue(Key) then
        Lines.Add(Format('%-19s %s', [Key + ':', Report.Value(Key)]));
    Result := TrimRight(Lines.Text);
  finally
    Lines.Free;
  end;
end;

function BackTraceText(Report: TCrashReport): string;
var
  Index: LongInt;
  Lines: TStringList;
begin
  if Report.FrameCount = 0 then
    Exit('(no back trace)');
  Lines := TStringList.Create;
  try
    for Index := 0 to Report.FrameCount - 1 do
      Lines.Add(FrameText(Report.Frames[Index]));
    Result := TrimRight(Lines.Text);
  finally
    Lines.Free;
  end;
end;

function RegistersText(Report: TCrashReport): string;
var
  Index: LongInt;
  Line: string;
  Lines: TStringList;
begin
  if Report.RegisterCount = 0 then
    Exit('(no registers)');
  Lines := TStringList.Create;
  try
    Line := '';
    for Index := 0 to Report.RegisterCount - 1 do
    begin
      Line := Line + Format('%-7s 0x%s', [Report.Registers[Index].Name, IntToHex(Report.Registers[Index].Value, 16)]);
      if Index mod 2 = 1 then
      begin
        Lines.Add(Line);
        Line := '';
      end
      else
        Line := Line + '    ';
    end;
    if Line <> '' then
      Lines.Add(TrimRight(Line));
    Result := TrimRight(Lines.Text);
  finally
    Lines.Free;
  end;
end;

function ModulesText(Report: TCrashReport): string;
var
  Index: LongInt;
  Module: TCrashModule;
  Lines: TStringList;
begin
  if Report.ModuleCount = 0 then
    Exit('(no modules)');
  Lines := TStringList.Create;
  try
    for Index := 0 to Report.ModuleCount - 1 do
    begin
      Module := Report.Modules[Index];
      Lines.Add(Format('0x%s-0x%s  %s  %s', [IntToHex(Module.Base, 16), IntToHex(Module.Limit, 16), Module.Name,
        Module.Path]));
    end;
    Result := TrimRight(Lines.Text);
  finally
    Lines.Free;
  end;
end;

function TimeText(Time: Int64): string;
var
  Local: TLocalTime;
begin
  if Time <= 0 then
    Exit('unknown');
  DecodeLocalTime(Time, Local);
  Result := Format('%.4d-%.2d-%.2d %.2d:%.2d:%.2d %s', [Local.DateTime.Year, Local.DateTime.Month,
    Local.DateTime.Day, Local.DateTime.Hour, Local.DateTime.Minute, Local.DateTime.Second,
    FormatUtcOffset(Local.Offset)]);
end;

function FormatCrashReport(Report: TCrashReport; const DisplayName: string): string;
var
  Lines: TStringList;

  procedure Section(const Title, Body: string);
  begin
    Lines.Add('');
    Lines.Add(Title);
    Lines.Add(StringOfChar('-', Length(Title)));
    Lines.Add(Body);
  end;

begin
  Lines := TStringList.Create;
  try
    Lines.Add('Problem report: ' + DisplayName + ' stopped working');
    Lines.Add(StringOfChar('=', Length(Lines[0])));
    Lines.Add(Format('%-14s %s', ['Program:', Report.ProgramPath]));
    Lines.Add(Format('%-14s %d (thread %s), user %s, session %s', ['Process:', Report.ProcessId,
      Report.Value('ThreadId'), Report.Value('UserId'), Report.Value('SessionId')]));
    if Report.ParentName <> '' then
      Lines.Add(Format('%-14s %s (%s)', ['Started by:', Report.ParentName, Report.Value('ParentProcessId')]));
    Lines.Add(Format('%-14s %s', ['Command line:', Report.CommandLine]));
    Lines.Add(Format('%-14s %s', ['Folder:', Report.WorkingDirectory]));
    Lines.Add(Format('%-14s %s', ['Time:', TimeText(Report.Time)]));
    Lines.Add(Format('%-14s %s', ['Reason:', ReasonText(Report)]));
    Section('Exception', ExceptionText(Report));
    Section('Back trace', BackTraceText(Report));
    Section('Registers', RegistersText(Report));
    Section('Modules', ModulesText(Report));
    if Report.LogLines.Count > 0 then
      Section('Last log lines', TrimRight(Report.LogLines.Text));
    Section('Crash record', TrimRight(Report.Text));
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function CrashReportFileName(Report: TCrashReport; const DisplayName: string): string;
var
  Local: TLocalTime;
  Name: string;
  Index: LongInt;
begin
  Name := DisplayName;
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_']) then
      Name[Index] := '-';
  if Report.Time > 0 then
  begin
    DecodeLocalTime(Report.Time, Local);
    Result := Format('%s-%.4d-%.2d-%.2d-%.2d%.2d%.2d.txt', [Name, Local.DateTime.Year, Local.DateTime.Month,
      Local.DateTime.Day, Local.DateTime.Hour, Local.DateTime.Minute, Local.DateTime.Second]);
  end
  else
    Result := Name + '-' + IntToStr(Report.ProcessId) + '.txt';
end;

{ --- The device ---------------------------------------------------------- }

function OpenCrashFeed: Int64;
begin
  Result := OpenFile(CrashFeedPath, OpenRead);
end;

function ReadCrashRecord(Feed: Int64; out Text: string): Boolean;
var
  Count: Int64;
begin
  Text := '';
  SetLength(Text, CrashRecordReadCapacity);
  Count := ReadFile(Feed, @Text[1], CrashRecordReadCapacity);
  if Count <= 0 then
  begin
    Text := '';
    Exit(False);
  end;
  SetLength(Text, Count);
  { The kernel ends the text with a zero. }
  while (Text <> '') and (Text[Length(Text)] = #0) do
    SetLength(Text, Length(Text) - 1);
  Result := True;
end;

function SubmitCrashReport(Subject: QWord; const Kind: string; const Lines: array of string): LongInt;
var
  Body, Line: string;
  Handle: Int64;
begin
  Body := 'Kind: ' + Kind + #10;
  if Subject <> 0 then
    Body := Body + 'Subject: ' + IntToStr(Subject) + #10;
  for Line in Lines do
    Body := Body + StringReplace(Line, #10, ' ', [rfReplaceAll]) + #10;
  Handle := OpenFile(CrashFeedPath, OpenWrite);
  if Handle < 0 then
    Exit(ErrorCodeOf(Handle));
  Result := WriteAll(Handle, @Body[1], Length(Body));
  CloseFile(Handle);
end;

end.
