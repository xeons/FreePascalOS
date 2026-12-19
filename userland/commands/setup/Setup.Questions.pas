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
  Asking on the console: a line with a default, yes or no, one of a
  list (by number or by its code), a password twice. When standard
  input ends (or setup runs with -y) the default is taken, so a setup
  given all its answers never waits.
}
unit Setup.Questions;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Choices;

var
  { -y: every question takes its default without asking. }
  TakeDefaults: Boolean = False;
  { The input ended (Ctrl+D) before the questions did: nothing more is
    asked, and nothing may be done with the defaults it left. }
  InputEnded: Boolean = False;

function Ask(const Question, Default: string): string;
function AskYesNo(const Question: string; Default: Boolean): Boolean;
{ One of Choices; Default is a code. Lists longer than ShownChoices are
  not printed whole: a code or part of a name is typed instead. }
function AskChoice(const Question: string; const Choices: TChoices; const Default: string): string;
{ A password typed twice (without echo on the console); '' if
  AllowEmpty and nothing was typed. }
function AskPassword(const Question: string; AllowEmpty: Boolean): string;
procedure Say(const Line: string);

implementation

uses
  SysUtils,
  Util.Passwords;

const
  ShownChoices = 30;

procedure Say(const Line: string);
begin
  WriteLn(Line);
end;

function Ask(const Question, Default: string): string;
var
  Line: string;
begin
  Result := Default;
  if TakeDefaults then
    Exit;
  if Default <> '' then
    Write(Question, ' [', Default, ']: ')
  else
    Write(Question, ': ');
  if EOF(Input) then
  begin
    TakeDefaults := True;
    InputEnded := True;
    WriteLn;
    Exit;
  end;
  ReadLn(Line);
  Line := Trim(Line);
  if Line <> '' then
    Result := Line;
end;

function AskYesNo(const Question: string; Default: Boolean): Boolean;
var
  Answer, DefaultText: string;
begin
  if Default then
    DefaultText := 'yes'
  else
    DefaultText := 'no';
  repeat
    Answer := LowerCase(Ask(Question + ' (yes/no)', DefaultText));
    if (Answer = 'y') or (Answer = 'yes') then
      Exit(True);
    if (Answer = 'n') or (Answer = 'no') then
      Exit(False);
    Say('Please answer yes or no.');
  until False;
end;

function FindByNameOrNumber(const Choices: TChoices; const Answer: string): Integer;
var
  Number, Index, Found: Integer;
begin
  if TryStrToInt(Answer, Number) and (Number >= 1) and (Number <= Length(Choices)) then
    Exit(Number - 1);
  Result := IndexOfChoice(Choices, Answer);
  if Result >= 0 then
    Exit;
  Found := -1;
  for Index := 0 to High(Choices) do
    if Pos(LowerCase(Answer), LowerCase(Choices[Index].Name + ' ' + Choices[Index].Code)) > 0 then
    begin
      if Found >= 0 then
        Exit(-2);
      Found := Index;
    end;
  Result := Found;
end;

function AskChoice(const Question: string; const Choices: TChoices; const Default: string): string;
var
  Index: Integer;
  Answer: string;
begin
  Result := Default;
  if TakeDefaults or (Length(Choices) = 0) then
    Exit;
  if Length(Choices) <= ShownChoices then
    for Index := 0 to High(Choices) do
      if Choices[Index].Name <> '' then
        Say(Format('  %2d  %-24s %s', [Index + 1, Choices[Index].Code, Choices[Index].Name]))
      else
        Say(Format('  %2d  %s', [Index + 1, Choices[Index].Code]));
  repeat
    Answer := Ask(Question, Default);
    if Answer = Default then
      Exit(Default);
    Index := FindByNameOrNumber(Choices, Answer);
    if Index >= 0 then
      Exit(Choices[Index].Code);
    if Index = -2 then
      Say('More than one fits "' + Answer + '"; type more of it.')
    else
      Say('There is no "' + Answer + '".');
  until False;
end;

function AskPassword(const Question: string; AllowEmpty: Boolean): string;
var
  First, Second: PChar;
begin
  Result := '';
  if TakeDefaults then
    Exit;
  repeat
    First := ReadPassword(Question + ': ');
    Second := ReadPassword('Again: ');
    if (First = nil) or (Second = nil) then
    begin
      ForgetPassword(First);
      ForgetPassword(Second);
      TakeDefaults := True;
      InputEnded := True;
      Exit;
    end;
    if StrComp(First, Second) = 0 then
    begin
      Result := First;
      ForgetPassword(First);
      ForgetPassword(Second);
      if (Result <> '') or AllowEmpty then
        Exit;
      Say('A password is needed.');
    end
    else
    begin
      ForgetPassword(First);
      ForgetPassword(Second);
      Say('The two do not match; again.');
    end;
  until False;
end;

end.
