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
  The boot menu: choices of kernel options at start, for a machine whose
  options.txt cannot be edited from where it stands (a PC booted from a
  USB stick while trying a new graphics driver).

  It is the file \FreePascalOS\menu.txt on the boot volume; without it
  there is no menu. One choice a line, "TITLE | OPTIONS": OPTIONS are
  added to those of options.txt when it is chosen. "timeout = SECONDS"
  says how long the first choice waits for a key (5 by default; 0 starts
  it at once). Blank lines and lines starting with "#" are ignored; at
  most 9 choices.

  Keys: 1 to 9 take that choice, Enter the first; any other key stops
  the countdown, so the menu waits as long as needed.
}
unit Loader.BootMenu;

{$mode objfpc}
{$pointermath on}

interface

uses
  Boot.Information;

{ Shows the boot volume's menu, if it has one, and adds the options of
  the choice taken to the command line. }
procedure RunBootMenu(var BootInformation: TBootInformation);

implementation

uses
  Uefi.Base,
  Uefi.TextInput,
  Runtime.Memory,
  Runtime.Text,
  Loader.Firmware,
  Loader.Console,
  Loader.FileLoading,
  Loader.Options;

const
  MenuFilePath = '\FreePascalOS\menu.txt';
  MaximumChoices = 9;
  TitleCapacity = 80;
  OptionsCapacity = 256;
  DefaultTimeoutSeconds = 5;
  MaximumTimeoutSeconds = 600;
  PollMicroseconds = 50 * 1000;
  PollsPerSecond = 20;
  TimeoutKeyword = 'timeout';
  CarriageReturn = #13;

type
  TMenuChoice = record
    Title: array[0..TitleCapacity - 1] of Char;
    Options: array[0..OptionsCapacity - 1] of Char;
  end;

  TBootMenu = record
    Choices: array[0..MaximumChoices - 1] of TMenuChoice;
    Count: LongInt;
    TimeoutSeconds: LongWord;
  end;

{ Copies Text[Start, Finish) without the spaces around it. }
procedure CopyTrimmed(Text: PChar; Start, Finish: PtrUInt; Destination: PChar; Capacity: PtrUInt);
var
  Length: PtrUInt;
begin
  while (Start < Finish) and (Text[Start] in [' ', #9]) do
    Inc(Start);
  while (Finish > Start) and (Text[Finish - 1] in [' ', #9, #13]) do
    Dec(Finish);
  Length := Finish - Start;
  if Length > Capacity - 1 then
    Length := Capacity - 1;
  CopyMemory(Destination, @Text[Start], Length);
  Destination[Length] := #0;
end;

function ParseNumber(Text: PChar): LongWord;
begin
  Result := 0;
  while Text^ = ' ' do
    Inc(Text);
  while (Text^ in ['0'..'9']) and (Result < MaximumTimeoutSeconds) do
  begin
    Result := Result * 10 + LongWord(Ord(Text^) - Ord('0'));
    Inc(Text);
  end;
  if Result > MaximumTimeoutSeconds then
    Result := MaximumTimeoutSeconds;
end;

{ One line of the file, Text[Start, Finish). }
procedure ParseLine(var Menu: TBootMenu; Text: PChar; Start, Finish: PtrUInt);
var
  Line: array[0..TitleCapacity + OptionsCapacity] of Char;
  Separator: PtrUInt;
  Key: array[0..15] of Char;
begin
  CopyTrimmed(Text, Start, Finish, @Line[0], SizeOf(Line));
  if (Line[0] = #0) or (Line[0] = '#') then
    Exit;
  Separator := 0;
  while (Line[Separator] <> #0) and (Line[Separator] <> '|') do
    Inc(Separator);
  { A line without "|" is a setting, "NAME = VALUE". }
  if Line[Separator] = #0 then
  begin
    Separator := 0;
    while (Line[Separator] <> #0) and (Line[Separator] <> '=') do
      Inc(Separator);
    CopyTrimmed(@Line[0], 0, Separator, @Key[0], SizeOf(Key));
    if (Line[Separator] = '=') and TextIsEqual(@Key[0], TimeoutKeyword) then
      Menu.TimeoutSeconds := ParseNumber(@Line[Separator + 1]);
    Exit;
  end;
  if Menu.Count = MaximumChoices then
    Exit;
  CopyTrimmed(@Line[0], 0, Separator, @Menu.Choices[Menu.Count].Title[0], TitleCapacity);
  CopyTrimmed(@Line[0], Separator + 1, TextLength(@Line[0]), @Menu.Choices[Menu.Count].Options[0],
    OptionsCapacity);
  Inc(Menu.Count);
end;

procedure ParseMenu(const MenuFile: TLoadedFile; out Menu: TBootMenu);
var
  Text: PChar;
  Start: PtrUInt;
  Finish: PtrUInt;
begin
  Menu.Count := 0;
  Menu.TimeoutSeconds := DefaultTimeoutSeconds;
  Text := PChar(MenuFile.Contents);
  Start := 0;
  while Start < MenuFile.SizeInBytes do
  begin
    Finish := Start;
    while (Finish < MenuFile.SizeInBytes) and (Text[Finish] <> #10) do
      Inc(Finish);
    ParseLine(Menu, Text, Start, Finish);
    Start := Finish + 1;
  end;
end;

procedure ShowMenu(const Menu: TBootMenu);
var
  Index: LongInt;
begin
  PrintLine('');
  PrintLine('Boot menu (\FreePascalOS\menu.txt):');
  for Index := 0 to Menu.Count - 1 do
  begin
    PrintText('  ');
    PrintDecimal(Index + 1);
    PrintText('  ');
    PrintLine(@Menu.Choices[Index].Title[0]);
  end;
  PrintLine('');
end;

{ A key, or False when none is waiting (or there is no keyboard). }
function ReadKey(out Key: TEfiInputKey): Boolean;
var
  Input: PEfiSimpleTextInputProtocol;
begin
  Input := PEfiSimpleTextInputProtocol(FirmwareSystemTable^.ConsoleIn);
  Result := (Input <> nil) and not EfiIsError(Input^.ReadKeyStroke(Input, Key));
end;

procedure SayCountdown(ChoiceCount: LongInt; Seconds: LongWord);
begin
  PrintText(CarriageReturn + 'Press 1-');
  PrintDecimal(ChoiceCount);
  PrintText(', or Enter for 1; 1 starts in ');
  PrintDecimal(Seconds);
  PrintText(' s  ');
end;

{ The choice taken (from 0). }
function WaitForChoice(const Menu: TBootMenu): LongInt;
var
  Key: TEfiInputKey;
  Polls: LongWord;
  Counting: Boolean;
  Number: LongInt;
begin
  Result := 0;
  { Keys pressed before the menu showed are not answers to it. }
  while ReadKey(Key) do
    ;
  Counting := True;
  Polls := Menu.TimeoutSeconds * PollsPerSecond;
  SayCountdown(Menu.Count, Menu.TimeoutSeconds);
  repeat
    if ReadKey(Key) then
    begin
      Number := Ord(Key.UnicodeChar) - Ord('0');
      if (Number >= 1) and (Number <= Menu.Count) then
        Exit(Number - 1);
      if Key.UnicodeChar = WideChar(13) then
        Exit(0);
      if Counting then
      begin
        Counting := False;
        PrintText(CarriageReturn + 'Press the number of a choice, or Enter for 1.          ');
      end;
    end;
    FirmwareBootServices^.Stall(PollMicroseconds);
    if Counting then
    begin
      Dec(Polls);
      if Polls mod PollsPerSecond = 0 then
        SayCountdown(Menu.Count, Polls div PollsPerSecond);
    end;
  until Counting and (Polls = 0);
end;

procedure RunBootMenu(var BootInformation: TBootInformation);
var
  MenuFile: TLoadedFile;
  Menu: TBootMenu;
  Choice: LongInt;
begin
  if EfiIsError(LoadFileFromBootVolume(MenuFilePath, MenuFile)) then
    Exit;
  ParseMenu(MenuFile, Menu);
  ReleaseLoadedFile(MenuFile);
  if Menu.Count = 0 then
    Exit;
  Choice := 0;
  if Menu.TimeoutSeconds > 0 then
  begin
    ShowMenu(Menu);
    Choice := WaitForChoice(Menu);
    PrintLine('');
  end;
  PrintText('Boot choice: ');
  PrintLine(@Menu.Choices[Choice].Title[0]);
  AppendOptions(BootInformation, @Menu.Choices[Choice].Options[0]);
end;

end.
