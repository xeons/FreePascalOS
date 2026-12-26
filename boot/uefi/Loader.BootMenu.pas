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
  USB stick while trying a new graphics driver), and the two choices
  every boot has (docs/architecture/driver-framework.md, "Kernel options
  and the boot menu"):

    Safe mode             adds "safemode": the boot set and input only
    Disable a driver...   lists the drivers of \FreePascalOS\boot\drivers
                          (every module of the build, written beside the
                          boot set) to mark, or takes names typed in;
                          they join driver.disable= for this boot

  The file \FreePascalOS\menu.txt on the boot volume adds choices: one a
  line, "TITLE | OPTIONS": OPTIONS are added to those of options.txt
  when it is chosen. "timeout = SECONDS" says how long the first choice
  waits for a key (5 by default; 0 starts it at once). Blank lines and
  lines starting with "#" are ignored; at most 9 choices. Without the
  file there is no menu unless a key is held while the loader starts
  (Esc, F8, the space bar, any key): then it shows, its first choice
  starting FreePascalOS with options.txt alone.

  Keys only (the firmware's console: the screen and, on most firmware, a
  serial port): Up and Down then Enter; 1 to 9 take a menu.txt choice,
  S safe mode, D the driver list; any key stops the countdown, so the
  menu waits as long as needed. In the driver list: Up, Down, Page Up and
  Page Down move, the space bar marks, T types names (comma separated),
  Enter starts with what is marked and typed, Esc goes back.

  The menu is drawn as text through the firmware's console, which the
  firmware draws on its graphical screen (GOP) and copies to a serial
  console; there is one menu for both, as systemd-boot's.
}
unit Loader.BootMenu;

{$mode objfpc}
{$pointermath on}

interface

uses
  Boot.Information;

{ Shows the menu, if the boot volume has a menu.txt or a key is held,
  and adds the options of the choice taken to the command line. }
procedure RunBootMenu(var BootInformation: TBootInformation);

implementation

uses
  Uefi.Base,
  Uefi.TextInput,
  Uefi.TextOutput,
  Runtime.Memory,
  Runtime.Text,
  Loader.Firmware,
  Loader.Console,
  Loader.FileLoading,
  Loader.Options;

const
  MenuFilePath = '\FreePascalOS\menu.txt';
  DriversFilePath = '\FreePascalOS\boot\drivers';
  MaximumChoices = 9;
  TitleCapacity = 80;
  OptionsCapacity = 256;
  DefaultTimeoutSeconds = 5;
  MaximumTimeoutSeconds = 600;
  PollMicroseconds = 50 * 1000;
  PollsPerSecond = 20;
  TimeoutKeyword = 'timeout';
  CarriageReturn = #13;
  MaximumDrivers = 160;
  DriverNameCapacity = 48;
  DriverTextCapacity = 64;
  DriverRowsShown = 14;
  TypedCapacity = 200;
  SafeModeOptions = 'safemode';
  DisableOptionName = 'driver.disable';
  ScanCodePageUp = $09;
  ScanCodePageDown = $0A;
  KeyEnter = 13;
  KeyBackspace = 8;
  KeyEscapeCharacter = 27;

type
  TChoiceKind = (ChoiceFromFile, ChoiceStart, ChoiceSafeMode, ChoiceDisable);

  TMenuChoice = record
    Kind: TChoiceKind;
    Title: array[0..TitleCapacity - 1] of Char;
    Options: array[0..OptionsCapacity - 1] of Char;
  end;

  TBootMenu = record
    Choices: array[0..MaximumChoices + 2] of TMenuChoice;
    Count: LongInt;
    { menu.txt's choices (the first FileCount). }
    FileCount: LongInt;
    TimeoutSeconds: LongWord;
  end;

  TDriverEntry = record
    Name: array[0..DriverNameCapacity - 1] of Char;
    Text: array[0..DriverTextCapacity - 1] of Char;
    Marked: Boolean;
  end;

var
  { The driver list (global: too large for the loader's stack). }
  DriverList: array[0..MaximumDrivers - 1] of TDriverEntry;
  DriverCount: LongInt;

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
  Menu.Choices[Menu.Count].Kind := ChoiceFromFile;
  CopyTrimmed(@Line[0], 0, Separator, @Menu.Choices[Menu.Count].Title[0], TitleCapacity);
  CopyTrimmed(@Line[0], Separator + 1, TextLength(@Line[0]), @Menu.Choices[Menu.Count].Options[0],
    OptionsCapacity);
  Inc(Menu.Count);
end;

procedure ParseMenu(const MenuFile: TLoadedFile; var Menu: TBootMenu);
var
  Text: PChar;
  Start: PtrUInt;
  Finish: PtrUInt;
begin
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

procedure AddChoice(var Menu: TBootMenu; Kind: TChoiceKind; Title: PChar);
begin
  Menu.Choices[Menu.Count].Kind := Kind;
  CopyText(@Menu.Choices[Menu.Count].Title[0], Title, TitleCapacity);
  Menu.Choices[Menu.Count].Options[0] := #0;
  Inc(Menu.Count);
end;

{ The key of a choice as shown: 1-9 for menu.txt's, S and D. }
function ChoiceKey(const Menu: TBootMenu; Index: LongInt): Char;
begin
  case Menu.Choices[Index].Kind of
    ChoiceSafeMode: Result := 'S';
    ChoiceDisable: Result := 'D';
  else
    Result := Char(Ord('1') + Index);
  end;
end;

procedure ShowMenu(const Menu: TBootMenu; Selected: LongInt);
var
  Index: LongInt;
  Key: array[0..1] of Char;
begin
  ClearConsole;
  SetConsoleColor(EfiTextColorLightCyan);
  if Menu.FileCount > 0 then
    PrintLine('Boot menu (\FreePascalOS\menu.txt):')
  else
    PrintLine('Boot menu:');
  SetConsoleColor(EfiTextColorLightGray);
  PrintLine('');
  Key[1] := #0;
  for Index := 0 to Menu.Count - 1 do
  begin
    Key[0] := ChoiceKey(Menu, Index);
    if Index = Selected then
    begin
      SetConsoleColor(EfiTextColorWhite);
      PrintText(' > ');
    end
    else
      PrintText('   ');
    PrintText(@Key[0]);
    PrintText('  ');
    PrintLine(@Menu.Choices[Index].Title[0]);
    if Index = Selected then
      SetConsoleColor(EfiTextColorLightGray);
  end;
  PrintLine('');
  PrintLine('Up and Down, then Enter; or the key of a choice.');
end;

{ A key, or False when none is waiting (or there is no keyboard). }
function ReadKey(out Key: TEfiInputKey): Boolean;
var
  Input: PEfiSimpleTextInputProtocol;
begin
  Input := PEfiSimpleTextInputProtocol(FirmwareSystemTable^.ConsoleIn);
  Result := (Input <> nil) and not EfiIsError(Input^.ReadKeyStroke(Input, Key));
end;

{ Waits for a key, polling. }
procedure WaitForKey(out Key: TEfiInputKey);
begin
  while not ReadKey(Key) do
    FirmwareBootServices^.Stall(PollMicroseconds);
end;

procedure SayCountdown(Seconds: LongWord);
begin
  PrintText(CarriageReturn + 'The first choice starts in ');
  PrintDecimal(Seconds);
  PrintText(' s; any key waits.  ');
end;

function UpperOf(Character: WideChar): Char;
begin
  Result := Char(Ord(Character) and $FF);
  if Result in ['a'..'z'] then
    Result := Char(Ord(Result) - 32);
end;

{ The choice taken (from 0). Counting: the countdown of menu.txt's
  timeout runs until a key is pressed. }
function WaitForChoice(const Menu: TBootMenu; Counting: Boolean): LongInt;
var
  Key: TEfiInputKey;
  Polls: LongWord;
  Selected: LongInt;
  Index: LongInt;
  Letter: Char;
begin
  Selected := 0;
  ShowMenu(Menu, Selected);
  Polls := Menu.TimeoutSeconds * PollsPerSecond;
  if Counting then
    SayCountdown(Menu.TimeoutSeconds);
  repeat
    if ReadKey(Key) then
    begin
      Counting := False;
      if Key.ScanCode = ScanCodeUp then
      begin
        if Selected > 0 then
          Dec(Selected)
        else
          Selected := Menu.Count - 1;
      end
      else if Key.ScanCode = ScanCodeDown then
      begin
        if Selected < Menu.Count - 1 then
          Inc(Selected)
        else
          Selected := 0;
      end
      else if Ord(Key.UnicodeChar) = KeyEnter then
        Exit(Selected)
      else
      begin
        Letter := UpperOf(Key.UnicodeChar);
        for Index := 0 to Menu.Count - 1 do
          if ChoiceKey(Menu, Index) = Letter then
            Exit(Index);
      end;
      ShowMenu(Menu, Selected);
    end;
    FirmwareBootServices^.Stall(PollMicroseconds);
    if Counting then
    begin
      Dec(Polls);
      if Polls mod PollsPerSecond = 0 then
        SayCountdown(Polls div PollsPerSecond);
    end;
  until Counting and (Polls = 0);
  Result := 0;
end;

{ --- Disable a driver... ------------------------------------------------- }

procedure AppendTextTo(Destination: PChar; Capacity: PtrUInt; Text: PChar);
var
  Length: PtrUInt;
begin
  Length := TextLength(Destination);
  if Length + 1 < Capacity then
    CopyText(@Destination[Length], Text, Capacity - Length);
end;

{ The drivers file: "NAME DESCRIPTION..." lines ("#" comments). }
procedure ReadDriverList;
var
  ListFile: TLoadedFile;
  Text: PChar;
  Start: PtrUInt;
  Finish: PtrUInt;
  Gap: PtrUInt;
  Line: array[0..DriverNameCapacity + DriverTextCapacity + 8] of Char;
begin
  DriverCount := 0;
  if EfiIsError(LoadFileFromBootVolume(DriversFilePath, ListFile)) then
    Exit;
  Text := PChar(ListFile.Contents);
  Start := 0;
  while (Start < ListFile.SizeInBytes) and (DriverCount < MaximumDrivers) do
  begin
    Finish := Start;
    while (Finish < ListFile.SizeInBytes) and (Text[Finish] <> #10) do
      Inc(Finish);
    CopyTrimmed(Text, Start, Finish, @Line[0], SizeOf(Line));
    Start := Finish + 1;
    if (Line[0] = #0) or (Line[0] = '#') then
      Continue;
    Gap := 0;
    while (Line[Gap] <> #0) and (Line[Gap] <> ' ') do
      Inc(Gap);
    CopyTrimmed(@Line[0], 0, Gap, @DriverList[DriverCount].Name[0], DriverNameCapacity);
    CopyTrimmed(@Line[0], Gap, TextLength(@Line[0]), @DriverList[DriverCount].Text[0], DriverTextCapacity);
    DriverList[DriverCount].Marked := False;
    Inc(DriverCount);
  end;
  ReleaseLoadedFile(ListFile);
end;

procedure PrintPadded(Text: PChar; Width: PtrUInt);
var
  Length: PtrUInt;
begin
  PrintText(Text);
  Length := TextLength(Text);
  while Length < Width do
  begin
    PrintText(' ');
    Inc(Length);
  end;
end;

procedure ShowDriverList(Selected, Top: LongInt; Typed: PChar);
var
  Row: LongInt;
begin
  ClearConsole;
  SetConsoleColor(EfiTextColorLightCyan);
  PrintLine('Disable a driver for this boot');
  SetConsoleColor(EfiTextColorLightGray);
  PrintLine('Up, Down, Page Up, Page Down move; Space marks; T types names; Enter starts; Esc goes back.');
  PrintLine('');
  if DriverCount = 0 then
    PrintLine('  (no list of drivers on this boot volume: T to type their names)');
  for Row := Top to Top + DriverRowsShown - 1 do
  begin
    if Row >= DriverCount then
      Break;
    if Row = Selected then
    begin
      SetConsoleColor(EfiTextColorWhite);
      PrintText(' > ');
    end
    else
      PrintText('   ');
    if DriverList[Row].Marked then
      PrintText('[x] ')
    else
      PrintText('[ ] ');
    PrintPadded(@DriverList[Row].Name[0], 20);
    PrintLine(@DriverList[Row].Text[0]);
    if Row = Selected then
      SetConsoleColor(EfiTextColorLightGray);
  end;
  if DriverCount > DriverRowsShown then
  begin
    PrintText('   (');
    PrintDecimal(Selected + 1);
    PrintText(' of ');
    PrintDecimal(DriverCount);
    PrintLine(')');
  end;
  if Typed[0] <> #0 then
  begin
    PrintText('Typed: ');
    PrintLine(Typed);
  end;
end;

{ Reads a line of names into Typed (Esc leaves it as it was). }
procedure TypeNames(Typed: PChar);
var
  Line: array[0..TypedCapacity - 1] of Char;
  Length: PtrUInt;
  Key: TEfiInputKey;
  Character: Char;
  Echo: array[0..1] of Char;
begin
  PrintLine('');
  PrintText('Driver names, separated by commas: ');
  Length := 0;
  Echo[1] := #0;
  repeat
    WaitForKey(Key);
    if (Key.ScanCode = ScanCodeEscape) or (Ord(Key.UnicodeChar) = KeyEscapeCharacter) then
      Exit;
    if Ord(Key.UnicodeChar) = KeyEnter then
      Break;
    if Ord(Key.UnicodeChar) = KeyBackspace then
    begin
      if Length > 0 then
      begin
        Dec(Length);
        PrintText(#8' '#8);
      end;
      Continue;
    end;
    Character := Char(Ord(Key.UnicodeChar) and $FF);
    if (Character in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', ',', '.']) and (Length + 1 < TypedCapacity) then
    begin
      Line[Length] := Character;
      Inc(Length);
      Echo[0] := Character;
      PrintText(@Echo[0]);
    end;
  until False;
  Line[Length] := #0;
  CopyText(Typed, @Line[0], TypedCapacity);
end;

{ The names marked and typed, comma separated, into Names; False if the
  person went back (Esc) or chose nothing. }
function ChooseDrivers(Names: PChar; Capacity: PtrUInt): Boolean;
var
  Key: TEfiInputKey;
  Selected: LongInt;
  Top: LongInt;
  Typed: array[0..TypedCapacity - 1] of Char;
  Index: LongInt;
begin
  ReadDriverList;
  Selected := 0;
  Top := 0;
  Typed[0] := #0;
  repeat
    if Selected < Top then
      Top := Selected;
    if Selected >= Top + DriverRowsShown then
      Top := Selected - DriverRowsShown + 1;
    ShowDriverList(Selected, Top, @Typed[0]);
    WaitForKey(Key);
    if (Key.ScanCode = ScanCodeEscape) or (Ord(Key.UnicodeChar) = KeyEscapeCharacter) then
      Exit(False);
    if (Key.ScanCode = ScanCodeUp) and (Selected > 0) then
      Dec(Selected)
    else if (Key.ScanCode = ScanCodeDown) and (Selected < DriverCount - 1) then
      Inc(Selected)
    else if Key.ScanCode = ScanCodePageUp then
    begin
      Dec(Selected, DriverRowsShown);
      if Selected < 0 then
        Selected := 0;
    end
    else if Key.ScanCode = ScanCodePageDown then
    begin
      Inc(Selected, DriverRowsShown);
      if Selected > DriverCount - 1 then
        Selected := DriverCount - 1;
      if Selected < 0 then
        Selected := 0;
    end
    else if (Key.UnicodeChar = ' ') and (DriverCount > 0) then
      DriverList[Selected].Marked := not DriverList[Selected].Marked
    else if UpperOf(Key.UnicodeChar) = 'T' then
      TypeNames(@Typed[0])
    else if Ord(Key.UnicodeChar) = KeyEnter then
      Break;
  until False;
  Names[0] := #0;
  for Index := 0 to DriverCount - 1 do
    if DriverList[Index].Marked then
    begin
      if Names[0] <> #0 then
        AppendTextTo(Names, Capacity, ',');
      AppendTextTo(Names, Capacity, @DriverList[Index].Name[0]);
    end;
  if Typed[0] <> #0 then
  begin
    if Names[0] <> #0 then
      AppendTextTo(Names, Capacity, ',');
    AppendTextTo(Names, Capacity, @Typed[0]);
  end;
  Result := Names[0] <> #0;
end;

{ --- The menu -------------------------------------------------------------- }

{ A key waiting when the loader starts asks for the menu. }
function MenuAsked: Boolean;
var
  Key: TEfiInputKey;
begin
  Result := False;
  while ReadKey(Key) do
    Result := True;
end;

procedure RunBootMenu(var BootInformation: TBootInformation);
var
  MenuFile: TLoadedFile;
  Menu: TBootMenu;
  Choice: LongInt;
  Asked: Boolean;
  Counting: Boolean;
  Names: array[0..OptionsCapacity - 1] of Char;
begin
  Menu.Count := 0;
  Menu.TimeoutSeconds := DefaultTimeoutSeconds;
  if not EfiIsError(LoadFileFromBootVolume(MenuFilePath, MenuFile)) then
  begin
    ParseMenu(MenuFile, Menu);
    ReleaseLoadedFile(MenuFile);
  end;
  Menu.FileCount := Menu.Count;
  Asked := MenuAsked;
  if (Menu.FileCount = 0) and not Asked then
    Exit;
  if Menu.FileCount = 0 then
    AddChoice(Menu, ChoiceStart, 'Start FreePascalOS');
  AddChoice(Menu, ChoiceSafeMode, 'Safe mode: the boot set and input only, no other driver modules');
  AddChoice(Menu, ChoiceDisable, 'Disable a driver for this boot...');
  { menu.txt with "timeout = 0" starts its first choice at once, unless
    a key asks for the menu. }
  if (Menu.FileCount > 0) and (Menu.TimeoutSeconds = 0) and not Asked then
    Choice := 0
  else
  begin
    Counting := (Menu.FileCount > 0) and not Asked;
    repeat
      Choice := WaitForChoice(Menu, Counting);
      Counting := False;
      if Menu.Choices[Choice].Kind <> ChoiceDisable then
        Break;
      if ChooseDrivers(@Names[0], SizeOf(Names)) then
      begin
        PrintLine('');
        MergeListOption(BootInformation, DisableOptionName, @Names[0]);
        PrintText('Boot choice: disable for this boot: ');
        PrintLine(@Names[0]);
        Exit;
      end;
    until False;
    PrintLine('');
  end;
  PrintText('Boot choice: ');
  PrintLine(@Menu.Choices[Choice].Title[0]);
  case Menu.Choices[Choice].Kind of
    ChoiceSafeMode: AppendOptions(BootInformation, SafeModeOptions);
    ChoiceFromFile: AppendOptions(BootInformation, @Menu.Choices[Choice].Options[0]);
  end;
end;

end.
