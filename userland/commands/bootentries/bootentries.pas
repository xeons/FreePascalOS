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
  bootentries - the firmware's boot entries (UEFI Boot#### variables)

  bootentries [list] [-v]
      BootCurrent, BootNext, Timeout, BootOrder and every entry: its
      number, * when active, the description and the device path (-v:
      optional data too)
  bootentries create -d DESCRIPTION -p PARTITION -f FILE [-n NUMBER] [--last]
      a new active entry starting FILE (\EFI\VENDOR\X.EFI) on PARTITION
      (diskNpM: a GPT partition, usually the EFI system partition),
      first in BootOrder (--last: last). NUMBER (hexadecimal) instead of
      the first unused one.
  bootentries delete NUMBER
      removes Boot<NUMBER> and takes it out of BootOrder
  bootentries order NUMBER[,NUMBER]...
      sets BootOrder
  bootentries next NUMBER
      boots NUMBER once, at the next start (BootNext)
  bootentries activate|deactivate NUMBER

  Root only. Without UEFI runtime services (a device tree boot) there
  are no firmware variables and every command says so.
}
program bootentries;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.FirmwareGuids,
  Sys.FirmwareVariables,
  Sys.LoadOptions,
  Util.CommandLine,
  BootEntries.Partitions;

const
  Usage = 'Usage: bootentries [list] [-v]'#10 +
    '       bootentries create -d DESCRIPTION -p PARTITION -f FILE [-n NUMBER] [--last]'#10 +
    '       bootentries delete NUMBER'#10 +
    '       bootentries order NUMBER[,NUMBER]...'#10 +
    '       bootentries next NUMBER'#10 +
    '       bootentries activate|deactivate NUMBER'#10 +
    'Show or change the firmware''s boot entries (UEFI Boot#### variables).'#10 +
    #10 +
    '  -v, --verbose            list: show each entry''s optional data'#10 +
    '  -d, --description TEXT   create: what the firmware''s menu shows'#10 +
    '  -p, --partition NAME     create: the GPT partition holding the file (disk0p1)'#10 +
    '  -f, --file PATH          create: the file to start (\EFI\VENDOR\X.EFI)'#10 +
    '  -n, --number HEX         create: the entry''s number (default: the first free)'#10 +
    '      --last               create: put it last in BootOrder, not first'#10;

  OptionVerbose = 1;
  OptionDescription = 2;
  OptionPartition = 3;
  OptionFile = 4;
  OptionNumber = 5;
  OptionLast = 6;

procedure Fail(const Message: string);
begin
  WriteLn(StdErr, 'bootentries: ', Message);
  Halt(1);
end;

procedure Check(Error: LongInt; const What: string);
begin
  if Error = ErrorUnsupported then
    Fail('the firmware''s variables cannot be reached (no UEFI runtime services)');
  if Error <> ErrorNone then
    Fail(What + ': ' + ErrorMessage(Error));
end;

function NumberText(Number: Word): string;
begin
  Result := IntToHex(Number, 4);
end;

function ParseNumber(const Text: string): Word;
var
  Value: LongWord;
begin
  if (Length(Text) = 0) or (Length(Text) > 4) or not TryStrToDWord('$' + Text, Value) then
    Fail('not an entry number (four hexadecimal digits): ' + Text);
  Result := Word(Value);
end;

function ReadGlobal(const Name: UnicodeString; out Data: TFirmwareData): LongInt;
var
  Attributes: LongWord;
begin
  Result := GetFirmwareVariable(Name, GlobalVariableGuid, Attributes, Data);
end;

function ReadBootOrder: TBootOrder;
var
  Data: TFirmwareData;
  Error: LongInt;
begin
  Result := nil;
  Error := ReadGlobal('BootOrder', Data);
  if Error = ErrorNotFound then
    Exit;
  Check(Error, 'BootOrder');
  if not ParseBootOrder(Data, Result) then
    Fail('BootOrder is malformed');
end;

procedure WriteBootOrder(const Order: TBootOrder);
begin
  Check(SetFirmwareVariable('BootOrder', GlobalVariableGuid, BootVariableAttributes, BuildBootOrder(Order)),
    'writing BootOrder');
end;

{ The numbers of every Boot#### variable, in the firmware's order. }
function ListEntryNumbers: TBootOrder;
var
  Name: UnicodeString;
  Vendor: TFirmwareGuid;
  Number: Word;
  Error: LongInt;
begin
  Result := nil;
  Name := '';
  FillChar(Vendor, SizeOf(Vendor), 0);
  repeat
    Error := NextFirmwareVariable(Name, Vendor);
    if Error = ErrorNotFound then
      Break;
    Check(Error, 'listing the variables');
    if FirmwareGuidsEqual(Vendor, GlobalVariableGuid) and ParseBootOptionName(Name, Number) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Number;
    end;
  until False;
end;

function Contains(const Order: TBootOrder; Number: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Order) do
    if Order[Index] = Number then
      Exit(True);
  Result := False;
end;

function OrderText(const Order: TBootOrder): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Order) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + NumberText(Order[Index]);
  end;
end;

procedure ShowWordVariable(const Name: UnicodeString; const Caption: string; AsSeconds: Boolean);
var
  Data: TFirmwareData;
  Error: LongInt;
begin
  Error := ReadGlobal(Name, Data);
  if Error = ErrorNotFound then
    Exit;
  Check(Error, UTF8Encode(Name));
  if Length(Data) < 2 then
    Exit;
  if AsSeconds then
    WriteLn(Caption, ': ', Data[0] or (Data[1] shl 8), ' seconds')
  else
    WriteLn(Caption, ': ', NumberText(Data[0] or (Data[1] shl 8)));
end;

procedure ShowEntry(Number: Word; Verbose: Boolean);
var
  Data: TFirmwareData;
  Option: TLoadOption;
  Active: string;
  Index: Integer;
  Extra: string;
begin
  Check(ReadGlobal(BootOptionName(Number), Data), UTF8Encode(BootOptionName(Number)));
  if not ParseLoadOption(Data, Option) then
  begin
    WriteLn('Boot', NumberText(Number), '  (malformed)');
    Exit;
  end;
  Active := ' ';
  if (Option.Attributes and LoadOptionActive) <> 0 then
    Active := '*';
  WriteLn('Boot', NumberText(Number), Active, ' ', UTF8Encode(Option.Description), #9,
    DevicePathToText(Option.FilePath));
  if Verbose and (Length(Option.OptionalData) > 0) then
  begin
    Extra := '';
    for Index := 0 to High(Option.OptionalData) do
      Extra := Extra + IntToHex(Option.OptionalData[Index], 2);
    WriteLn('          optional data: ', Extra);
  end;
end;

procedure ListEntries(Verbose: Boolean);
var
  Order, All: TBootOrder;
  Index: Integer;
begin
  ShowWordVariable('BootCurrent', 'BootCurrent', False);
  ShowWordVariable('BootNext', 'BootNext', False);
  ShowWordVariable('Timeout', 'Timeout', True);
  Order := ReadBootOrder;
  WriteLn('BootOrder: ', OrderText(Order));
  All := ListEntryNumbers;
  for Index := 0 to High(Order) do
    if Contains(All, Order[Index]) then
      ShowEntry(Order[Index], Verbose);
  for Index := 0 to High(All) do
    if not Contains(Order, All[Index]) then
      ShowEntry(All[Index], Verbose);
end;

procedure CreateEntry(const Description, Partition, FilePath, RequestedNumber: string; AtEnd: Boolean);
var
  Drive: THardDrivePath;
  Problem: string;
  Option: TLoadOption;
  All, Order, NewOrder: TBootOrder;
  Number: Word;
  Index: Integer;
begin
  if (Description = '') or (Partition = '') or (FilePath = '') then
    Fail('create needs -d DESCRIPTION, -p PARTITION and -f FILE');
  if not DescribeGptPartition(Partition, Drive, Problem) then
    Fail(Problem);
  All := ListEntryNumbers;
  if RequestedNumber <> '' then
    Number := ParseNumber(RequestedNumber)
  else
  begin
    Number := 0;
    while Contains(All, Number) do
      Inc(Number);
  end;
  Option := Default(TLoadOption);
  Option.Attributes := LoadOptionActive;
  Option.Description := UTF8Decode(Description);
  Option.FilePath := BuildHardDriveFilePath(Drive, UTF8Decode(StringReplace(FilePath, '/', '\', [rfReplaceAll])));
  Check(SetFirmwareVariable(BootOptionName(Number), GlobalVariableGuid, BootVariableAttributes,
    BuildLoadOption(Option)), 'writing Boot' + NumberText(Number));

  Order := ReadBootOrder;
  NewOrder := nil;
  if not AtEnd then
  begin
    SetLength(NewOrder, 1);
    NewOrder[0] := Number;
  end;
  for Index := 0 to High(Order) do
    if Order[Index] <> Number then
    begin
      SetLength(NewOrder, Length(NewOrder) + 1);
      NewOrder[High(NewOrder)] := Order[Index];
    end;
  if AtEnd then
  begin
    SetLength(NewOrder, Length(NewOrder) + 1);
    NewOrder[High(NewOrder)] := Number;
  end;
  WriteBootOrder(NewOrder);
  WriteLn('Boot', NumberText(Number), ' created: ', Description, ' ', DevicePathToText(Option.FilePath));
end;

procedure DeleteEntry(Number: Word);
var
  Order, NewOrder: TBootOrder;
  Index: Integer;
begin
  Check(DeleteFirmwareVariable(BootOptionName(Number), GlobalVariableGuid), 'deleting Boot' + NumberText(Number));
  Order := ReadBootOrder;
  NewOrder := nil;
  for Index := 0 to High(Order) do
    if Order[Index] <> Number then
    begin
      SetLength(NewOrder, Length(NewOrder) + 1);
      NewOrder[High(NewOrder)] := Order[Index];
    end;
  if Length(NewOrder) <> Length(Order) then
    WriteBootOrder(NewOrder);
  WriteLn('Boot', NumberText(Number), ' deleted');
end;

procedure SetOrder(const Text: string);
var
  Parts: TStringArray;
  Order: TBootOrder;
  Index: Integer;
begin
  Parts := Text.Split([',']);
  Order := nil;
  SetLength(Order, Length(Parts));
  for Index := 0 to High(Parts) do
    Order[Index] := ParseNumber(Trim(Parts[Index]));
  WriteBootOrder(Order);
  WriteLn('BootOrder: ', OrderText(Order));
end;

procedure SetNext(Number: Word);
var
  Data: TFirmwareData;
begin
  Data := nil;
  SetLength(Data, 2);
  Data[0] := Byte(Number);
  Data[1] := Byte(Number shr 8);
  Check(SetFirmwareVariable('BootNext', GlobalVariableGuid, BootVariableAttributes, Data), 'writing BootNext');
  WriteLn('BootNext: ', NumberText(Number));
end;

procedure SetActive(Number: Word; Active: Boolean);
var
  Data: TFirmwareData;
  Attributes: LongWord;
  Option: TLoadOption;
begin
  Check(GetFirmwareVariable(BootOptionName(Number), GlobalVariableGuid, Attributes, Data),
    'Boot' + NumberText(Number));
  if not ParseLoadOption(Data, Option) then
    Fail('Boot' + NumberText(Number) + ' is malformed');
  if Active then
    Option.Attributes := Option.Attributes or LoadOptionActive
  else
    Option.Attributes := Option.Attributes and not LoadOptionActive;
  Check(SetFirmwareVariable(BootOptionName(Number), GlobalVariableGuid, Attributes, BuildLoadOption(Option)),
    'writing Boot' + NumberText(Number));
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value, Command, Description, Partition, FilePath, RequestedNumber: string;
  Verbose, AtEnd: Boolean;
begin
  Verbose := False;
  AtEnd := False;
  Description := '';
  Partition := '';
  FilePath := '';
  RequestedNumber := '';
  CommandLine := TCommandLine.Create([
    CommandOption('v', 'verbose', False, OptionVerbose),
    CommandOption('d', 'description', True, OptionDescription),
    CommandOption('p', 'partition', True, OptionPartition),
    CommandOption('f', 'file', True, OptionFile),
    CommandOption('n', 'number', True, OptionNumber),
    CommandOption(#0, 'last', False, OptionLast)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionVerbose: Verbose := True;
      OptionDescription: Description := Value;
      OptionPartition: Partition := Value;
      OptionFile: FilePath := Value;
      OptionNumber: RequestedNumber := Value;
      OptionLast: AtEnd := True;
    end;
  if CommandLine.OperandCount = 0 then
    Command := 'list'
  else
    Command := CommandLine.Operands[0];
  if (Command = 'list') and (CommandLine.OperandCount <= 1) then
    ListEntries(Verbose)
  else if (Command = 'create') and (CommandLine.OperandCount = 1) then
    CreateEntry(Description, Partition, FilePath, RequestedNumber, AtEnd)
  else if (Command = 'delete') and (CommandLine.OperandCount = 2) then
    DeleteEntry(ParseNumber(CommandLine.Operands[1]))
  else if (Command = 'order') and (CommandLine.OperandCount = 2) then
    SetOrder(CommandLine.Operands[1])
  else if (Command = 'next') and (CommandLine.OperandCount = 2) then
    SetNext(ParseNumber(CommandLine.Operands[1]))
  else if (Command = 'activate') and (CommandLine.OperandCount = 2) then
    SetActive(ParseNumber(CommandLine.Operands[1]), True)
  else if (Command = 'deactivate') and (CommandLine.OperandCount = 2) then
    SetActive(ParseNumber(CommandLine.Operands[1]), False)
  else
  begin
    Write(StdErr, Usage);
    Halt(1);
  end;
end.
