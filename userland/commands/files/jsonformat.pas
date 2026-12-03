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
  jsonformat - check JSON and print it indented or compact (through libjson)
  jsonformat [-c] [-i N] [-t] [-s] [-a] [-p POINTER] [-l] [-q] [--jsonc] [FILE...]

  Each FILE (standard input when there is none, or for "-") is read as
  strict JSON and printed back: indented by two spaces, or as the
  options say. -p prints only the value a JSON Pointer names; -l reads
  newline-delimited JSON and prints one compact value per line; -q
  prints nothing and only answers by the exit status. Text that is not
  JSON is reported with its line and column, and the status is 1.
}
program jsonformat;

{$mode objfpc}{$H+}

uses
  Classes,
  SysUtils,
  Json.Errors,
  Json.Options,
  Json.Values,
  Json.Parsing,
  Json.Pointer,
  Util.CommandLine,
  Util.Messages;

const
  Usage = 'Usage: jsonformat [OPTION]... [FILE]...'#10 +
    'Check JSON and print it indented (or compact).'#10 +
    #10 +
    '  -c, --compact        print without line breaks'#10 +
    '  -i, --indent=N       indent by N spaces (default 2)'#10 +
    '  -t, --tab            indent by tabs'#10 +
    '  -s, --sort-keys      print the members of objects in the order of their keys'#10 +
    '  -a, --ascii          escape every character past ASCII'#10 +
    '  -p, --pointer=PTR    print only the value the JSON Pointer PTR names'#10 +
    '  -l, --lines          read newline-delimited JSON, print a value per line'#10 +
    '  -q, --quiet          print nothing: only check'#10 +
    '      --jsonc          allow comments and trailing commas'#10 +
    '      --help           display this help and exit'#10 +
    #10 +
    'With no FILE, or when FILE is -, read standard input.';

  OptionCompact = 100;
  OptionIndent = 101;
  OptionTab = 102;
  OptionSortKeys = 103;
  OptionAscii = 104;
  OptionPointer = 105;
  OptionLines = 106;
  OptionQuiet = 107;
  OptionJsonc = 108;

var
  ReaderOptions: TJsonReaderOptions;
  WriterOptions: TJsonWriterOptions;
  PointerText: string = '';
  PointerGiven: Boolean = False;
  Quiet: Boolean = False;
  ExitStatus: Integer = 0;

function ReadAll(Source: TStream): string;
var
  Buffer: array[0..65535] of Byte;
  Count: LongInt;
  Text: TStringStream;
begin
  Text := TStringStream.Create('');
  try
    repeat
      Count := Source.Read(Buffer[0], SizeOf(Buffer));
      if Count > 0 then
        Text.WriteBuffer(Buffer[0], Count);
    until Count <= 0;
    Result := Text.DataString;
  finally
    Text.Free;
  end;
end;

procedure PrintValue(Value: TJsonValue);
var
  Shown: TJsonValue;
begin
  Shown := Value;
  if PointerGiven then
  begin
    Shown := ResolveJsonPointer(Value, PointerText);
    if Shown = nil then
      raise EJsonPointerError.CreateFmt('nothing at %s', [PointerText]);
  end;
  if not Quiet then
    WriteLn(Shown.ToJson(WriterOptions));
end;

procedure FormatText(const Name, Text: string);
var
  Document: TJsonValue;
  Index: Integer;
begin
  try
    Document := ParseJson(Text, ReaderOptions);
    try
      if ReaderOptions.LineDelimited then
        for Index := 0 to TJsonArray(Document).Count - 1 do
          PrintValue(TJsonArray(Document)[Index])
      else
        PrintValue(Document);
    finally
      Document.Free;
    end;
  except
    on Error: EJsonParseError do
    begin
      Report(Format('%s:%d:%d: %s', [Name, Error.Line, Error.Column, Error.Reason]));
      ExitStatus := 1;
    end;
    on Error: EJsonError do
    begin
      Report(Name + ': ' + Error.Message);
      ExitStatus := 1;
    end;
  end;
end;

procedure FormatFile(const Name: string);
var
  Source: TStream;
begin
  try
    if Name = '-' then
      Source := THandleStream.Create(StdInputHandle)
    else
      Source := TFileStream.Create(Name, fmOpenRead or fmShareDenyNone);
    try
      FormatText(Name, ReadAll(Source));
    finally
      Source.Free;
    end;
  except
    on Failure: EStreamError do
    begin
      Report(Name + ': ' + Failure.Message);
      ExitStatus := 1;
    end;
  end;
end;

var
  CommandLine: TCommandLine;
  Code, Index, Width: Integer;
  Value: string;
begin
  ReaderOptions := DefaultJsonReaderOptions;
  WriterOptions := PrettyJsonWriterOptions;
  CommandLine := TCommandLine.Create([
    CommandOption('c', 'compact', False, OptionCompact),
    CommandOption('i', 'indent', True, OptionIndent),
    CommandOption('t', 'tab', False, OptionTab),
    CommandOption('s', 'sort-keys', False, OptionSortKeys),
    CommandOption('a', 'ascii', False, OptionAscii),
    CommandOption('p', 'pointer', True, OptionPointer),
    CommandOption('l', 'lines', False, OptionLines),
    CommandOption('q', 'quiet', False, OptionQuiet),
    CommandOption(#0, 'jsonc', False, OptionJsonc)], Usage);
  try
    while CommandLine.NextOption(Code, Value) do
      case Code of
        OptionCompact: WriterOptions.Pretty := False;
        OptionIndent:
          begin
            if not TryStrToInt(Value, Width) or (Width < 0) or (Width > 16) then
            begin
              Report('invalid indentation: ' + Value);
              Halt(2);
            end;
            WriterOptions.Indent := StringOfChar(' ', Width);
          end;
        OptionTab: WriterOptions.Indent := #9;
        OptionSortKeys: WriterOptions.SortKeys := True;
        OptionAscii: WriterOptions.EscapeNonAscii := True;
        OptionPointer:
          begin
            PointerText := Value;
            PointerGiven := True;
          end;
        OptionLines:
          begin
            ReaderOptions.LineDelimited := True;
            WriterOptions.Pretty := False;
          end;
        OptionQuiet: Quiet := True;
        OptionJsonc:
          begin
            ReaderOptions.AllowComments := True;
            ReaderOptions.AllowTrailingCommas := True;
          end;
      end;
    if CommandLine.OperandCount = 0 then
      FormatFile('-')
    else
      for Index := 0 to CommandLine.OperandCount - 1 do
        FormatFile(CommandLine.Operands[Index]);
  finally
    CommandLine.Free;
  end;
  Halt(ExitStatus);
end.
