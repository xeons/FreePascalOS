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
  The text of a kernel options file (options.txt, the Raspberry Pi's
  cmdline.txt): words separated by spaces, tabs and line breaks, flags
  ("kshell") or NAME=VALUE pairs ("isolcpus=2-3"). The loader joins the
  lines into one command line.

  OptionValueInText reads an option; SetOptionInText gives one a new
  value (or removes it): every word of that name goes, and the new word
  is put where the first one was - else at the end of the last line
  that has words - so the rest of the file, its other words, lines and
  spacing, stays as it was. Pure: checked on the host (SystemPanelsTest).
}
unit Util.KernelOptionText;

{$mode objfpc}
{$H+}

interface

{ The value of NAME=VALUE in Text; False (Value empty) if there is none.
  A bare flag NAME gives True with an empty Value. }
function OptionValueInText(const Text, Name: string; out Value: string): Boolean;
{ Text with option Name set to Value ("NAME=VALUE"), or without it when
  Value is empty. }
function SetOptionInText(const Text, Name, Value: string): string;
{ A kernel option's name: lower-case letters, digits, '.', '-', '_'. }
function IsOptionName(const Name: string): Boolean;
{ A value that fits one word: no spaces, tabs or line breaks. }
function IsOptionValue(const Value: string): Boolean;

implementation

function IsSeparator(Character: Char): Boolean;
begin
  Result := Character in [' ', #9, #10, #13, #0];
end;

{ Whether the word Text[Start..Finish-1] is option Name. }
function WordIsOption(const Text: string; Start, Finish: Integer; const Name: string): Boolean;
var
  Length_: Integer;
begin
  Length_ := Finish - Start;
  if Length_ < Length(Name) then
    Exit(False);
  if Copy(Text, Start, Length(Name)) <> Name then
    Exit(False);
  Result := (Length_ = Length(Name)) or (Text[Start + Length(Name)] = '=');
end;

function OptionValueInText(const Text, Name: string; out Value: string): Boolean;
var
  Start, Finish: Integer;
begin
  Value := '';
  Start := 1;
  while Start <= Length(Text) do
  begin
    while (Start <= Length(Text)) and IsSeparator(Text[Start]) do
      Inc(Start);
    Finish := Start;
    while (Finish <= Length(Text)) and not IsSeparator(Text[Finish]) do
      Inc(Finish);
    if (Finish > Start) and WordIsOption(Text, Start, Finish, Name) then
    begin
      if Finish - Start > Length(Name) then
        Value := Copy(Text, Start + Length(Name) + 1, Finish - Start - Length(Name) - 1);
      Exit(True);
    end;
    Start := Finish;
  end;
  Result := False;
end;

function SetOptionInText(const Text, Name, Value: string): string;
var
  Start, Finish: Integer;
  NewWord: string;
  Placed: Boolean;
  LastWordEnd: Integer;
begin
  if Value = '' then
    NewWord := ''
  else
    NewWord := Name + '=' + Value;
  Result := '';
  Placed := False;
  Start := 1;
  while Start <= Length(Text) do
  begin
    Finish := Start;
    if IsSeparator(Text[Start]) then
    begin
      while (Finish <= Length(Text)) and IsSeparator(Text[Finish]) do
        Inc(Finish);
      Result := Result + Copy(Text, Start, Finish - Start);
    end
    else
    begin
      while (Finish <= Length(Text)) and not IsSeparator(Text[Finish]) do
        Inc(Finish);
      if WordIsOption(Text, Start, Finish, Name) then
      begin
        if not Placed and (NewWord <> '') then
          Result := Result + NewWord
        else
        begin
          { The word goes with one space before it, so no gap remains. }
          if (Length(Result) > 0) and (Result[Length(Result)] = ' ') then
            SetLength(Result, Length(Result) - 1)
          else
            while (Finish <= Length(Text)) and (Text[Finish] = ' ') do
              Inc(Finish);
        end;
        Placed := True;
      end
      else
        Result := Result + Copy(Text, Start, Finish - Start);
    end;
    Start := Finish;
  end;
  if Placed or (NewWord = '') then
    Exit;
  { After the last word, on its line. }
  LastWordEnd := Length(Result);
  while (LastWordEnd > 0) and IsSeparator(Result[LastWordEnd]) do
    Dec(LastWordEnd);
  if LastWordEnd = 0 then
    Result := NewWord + #10
  else
    Result := Copy(Result, 1, LastWordEnd) + ' ' + NewWord + Copy(Result, LastWordEnd + 1, MaxInt);
end;

function IsOptionName(const Name: string): Boolean;
var
  Index: Integer;
begin
  Result := (Length(Name) >= 1) and (Length(Name) <= 32);
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['a'..'z', '0'..'9', '.', '-', '_']) then
      Result := False;
end;

function IsOptionValue(const Value: string): Boolean;
var
  Index: Integer;
begin
  Result := Length(Value) <= 200;
  for Index := 1 to Length(Value) do
    if IsSeparator(Value[Index]) or (Value[Index] < ' ') then
      Result := False;
end;

end.
