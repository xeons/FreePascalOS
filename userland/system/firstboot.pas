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
  firstboot - sets up a system at its first boot

  firstboot [--text] [--answers FILE] [--force]

  While the system is not set up (Sys.FirstBoot: the marker
  /etc/firstboot, or the kernel option firstboot), asks for, in turn:

    language        en-US (kept as Region/Language for when programs
                    are translated; the system speaks English)
    time zone       UTC, or a zone of timezone -l (Europe/Berlin)
    keyboard        us, or layouts to switch between (de,us; keyboard
                    list names them)
    user            the first user's name, full name and password; the
                    user is an administrator (wheel)
    computer name   fpos (Network/HostName)
    network         dhcp (every interface by DHCP, as the system comes)
                    or none (eth0 left down)

  then applies them (root: the system settings service keeps the zone),
  removes the marker and ends. An empty answer takes the default.
  --answers reads them from FILE instead, "key = value" lines (language,
  timezone, keyboard, user, fullname, password, hostname, network), for
  scripted images; --text asks on the terminal (the default when no
  answers are given). On a system already set up it says so and does
  nothing (--force: set it up anyway).

  login runs it on the text console at the first boot; the session
  manager runs the installer's first-boot mode, or a terminal with it.
}
program FirstBoot;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Streams,
  Sys.Information,
  Sys.TimeZones,
  Sys.SystemSettings,
  Sys.Keyboard,
  Sys.FirstBoot,
  Util.Accounts,
  Util.AccountChanges,
  Util.CommandLine,
  Util.Messages,
  Util.Passwords,
  Util.SystemRequests,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.KeyboardSettings;

const
  Usage = 'Usage: firstboot [--text] [--answers FILE] [--force]'#10 +
    'Set up this system at its first boot: language, time zone, keyboard, user,'#10 +
    'computer name and network.'#10;
  OptionText = 1;
  OptionAnswers = 2;
  OptionForce = 3;
  LanguageSetting = 'Region/Language';
  HostNameSetting = 'Network/HostName';
  FirstInterfaceMethodSetting = 'Network/Interfaces/eth0/Method';
  FirstInterfaceUpSetting = 'Network/Interfaces/eth0/Up';

type
  TFirstBootChoices = record
    Language: string;
    TimeZone: string;
    Keyboard: string;
    UserName: string;
    FullName: string;
    Password: string;
    HostName: string;
    Network: string;
  end;

procedure Say(const Text: string);
begin
  PrintStringLine('firstboot: ' + Text);
  FlushStream(StandardOutput);
end;

function DefaultChoices: TFirstBootChoices;
begin
  Result := Default(TFirstBootChoices);
  Result.Language := 'en-US';
  Result.TimeZone := 'UTC';
  Result.Keyboard := DefaultKeyboardLayout;
  Result.HostName := 'fpos';
  Result.Network := 'dhcp';
end;

{ What is wrong with a choice, '' if nothing. }
function ProblemWithTimeZone(const Name: string): string;
begin
  if (Name = 'UTC') or (FindTimeZone(PChar(Name)) <> nil) then
    Result := ''
  else
    Result := 'there is no time zone ' + Name + ' (timezone -l lists them)';
end;

function ProblemWithKeyboard(const Text: string): string;
var
  Names: TStringArray;
  Index: Integer;
begin
  Names := SplitLayoutNames(Text);
  if Length(Names) = 0 then
    Exit('which keyboard layout?');
  for Index := 0 to High(Names) do
    if not IsKnownLayout(Names[Index]) then
      Exit('there is no keyboard layout ' + Names[Index] + ' (keyboard list names them)');
  Result := '';
end;

function ProblemWithHostName(const Name: string): string;
var
  Index: Integer;
begin
  Result := '';
  if (Name = '') or (Length(Name) > 63) then
    Exit('a computer name has 1 to 63 letters, digits, hyphens and dots');
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '.']) then
      Exit('a computer name has 1 to 63 letters, digits, hyphens and dots');
end;

function ProblemWithChoices(const Choices: TFirstBootChoices): string;
begin
  Result := ProblemWithTimeZone(Choices.TimeZone);
  if Result = '' then
    Result := ProblemWithKeyboard(Choices.Keyboard);
  if (Result = '') and not IsValidUserName(Choices.UserName) then
    Result := 'a user name is 1 to 32 lower case letters, digits, "-" and "_", from a letter';
  if (Result = '') and (Choices.FullName <> '') and not IsValidFullName(Choices.FullName) then
    Result := 'the full name cannot have ":" or a line end';
  if Result = '' then
    Result := ProblemWithHostName(Choices.HostName);
  if (Result = '') and (Choices.Network <> 'dhcp') and (Choices.Network <> 'none') then
    Result := 'the network is dhcp or none';
end;

{ --- Answers from a file -------------------------------------------------------- }

function ReadAnswers(const Path: string; out Choices: TFirstBootChoices): Boolean;
var
  Lines: TStringList;
  Index: Integer;
  Line: string;
  Equals: Integer;
  Key: string;
  Value: string;
begin
  Choices := DefaultChoices;
  Result := False;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
    except
      Report(Path + ': cannot be read');
      Exit;
    end;
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[Index]);
      if (Line = '') or (Line[1] = '#') then
        Continue;
      Equals := Pos('=', Line);
      if Equals = 0 then
      begin
        Report(Format('%s line %d: not "key = value"', [Path, Index + 1]));
        Exit;
      end;
      Key := LowerCase(Trim(Copy(Line, 1, Equals - 1)));
      Value := Trim(Copy(Line, Equals + 1, MaxInt));
      case Key of
        'language': Choices.Language := Value;
        'timezone': Choices.TimeZone := Value;
        'keyboard': Choices.Keyboard := Value;
        'user': Choices.UserName := Value;
        'fullname': Choices.FullName := Value;
        'password': Choices.Password := Value;
        'hostname': Choices.HostName := Value;
        'network': Choices.Network := LowerCase(Value);
      else
        Report(Format('%s line %d: no answer is called %s', [Path, Index + 1, Key]));
        Exit;
      end;
    end;
  finally
    Lines.Free;
  end;
  Result := True;
end;

{ --- Asking on the terminal ------------------------------------------------------- }

type
  { What is wrong with an answer, '' if nothing. }
  TChoiceCheck = function(const Text: string): string;

{ Asks Question until the answer passes Check; Answer holds the default
  (kept by an empty line; '' for none). False at the end of input. }
function Ask(const Question: string; Check: TChoiceCheck; var Answer: string): Boolean;
var
  Default: string;
  HadLineEnd: Boolean;
  Problem: string;
begin
  Default := Answer;
  repeat
    if Default <> '' then
      PrintString(Question + ' [' + Default + ']: ')
    else
      PrintString(Question + ': ');
    FlushStream(StandardOutput);
    if not ReadTextLine(StandardInput, Answer, HadLineEnd) then
      Exit(False);
    Answer := Trim(Answer);
    if Answer = '' then
      Answer := Default;
    if Assigned(Check) then
      Problem := Check(Answer)
    else
      Problem := '';
    if Problem <> '' then
      PrintStringLine('  ' + Problem);
  until Problem = '';
  Result := True;
end;

function CheckUserName(const Name: string): string;
begin
  if IsValidUserName(Name) then
    Result := ''
  else
    Result := 'a user name is 1 to 32 lower case letters, digits, "-" and "_", from a letter';
end;

function CheckNetwork(const Text: string): string;
begin
  if (Text = 'dhcp') or (Text = 'none') then
    Result := ''
  else
    Result := 'dhcp or none';
end;

function AskPassword(out Password: string): Boolean;
var
  First: PChar;
  Second: PChar;
begin
  repeat
    First := ReadPassword('Password: ');
    if First = nil then
      Exit(False);
    Second := ReadPassword('The password again: ');
    if Second = nil then
    begin
      ForgetPassword(First);
      Exit(False);
    end;
    Result := StrComp(First, Second) = 0;
    if Result then
      Password := StrPas(First)
    else
      PrintStringLine('  the two were not the same');
    ForgetPassword(First);
    ForgetPassword(Second);
  until Result;
end;

function AskChoices(out Choices: TFirstBootChoices): Boolean;
begin
  Choices := DefaultChoices;
  PrintStringLine('');
  PrintStringLine('Welcome to FreePascalOS. Before the first login, a few questions');
  PrintStringLine('(Enter takes the answer in brackets).');
  PrintStringLine('');
  Result := Ask('Language', nil, Choices.Language) and
    Ask('Time zone (timezone -l lists them)', @ProblemWithTimeZone, Choices.TimeZone) and
    Ask('Keyboard layouts, the first typed with (keyboard list names them)', @ProblemWithKeyboard,
      Choices.Keyboard) and
    Ask('Your user name', @CheckUserName, Choices.UserName) and
    Ask('Your full name', nil, Choices.FullName) and
    AskPassword(Choices.Password) and
    Ask('Computer name', @ProblemWithHostName, Choices.HostName) and
    Ask('Network: dhcp or none', @CheckNetwork, Choices.Network);
end;

{ --- Applying them -------------------------------------------------------------- }

function SetTimeZone(const Name: string): LongInt;
var
  Request: TSystemSettingsRequest;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetTimeZone);
  SetRequestText(Request.Text, Name);
  Result := SendSystemRequest(Request, False);
end;

function ApplyChoices(const Choices: TFirstBootChoices): Boolean;
var
  Store: TSettings;
  Keyboard: TKeyboardSettings;
  Names: TStringArray;
  Problem: string;
  Error: LongInt;
begin
  Result := True;
  Error := AddUser(Choices.UserName, Choices.FullName, PChar(Choices.Password), True);
  if Error <> ErrorNone then
  begin
    ReportError(Error, 'cannot add the user ' + Choices.UserName);
    Exit(False);
  end;
  Say('user ' + Choices.UserName + ' added (an administrator)');

  Error := SetTimeZone(Choices.TimeZone);
  if Error = ErrorNone then
    Say('time zone ' + Choices.TimeZone)
  else
    ReportError(Error, 'cannot set the time zone');

  Names := SplitLayoutNames(Choices.Keyboard);
  Keyboard := NewKeyboardSettings(Names[0]);
  Keyboard.Layouts := Names;
  if ApplyKeyboardSettingsNow(Keyboard, Problem) <> ErrorNone then
    Report('keyboard layouts: ' + Problem);

  Error := SetNodeName(PChar(Choices.HostName));
  if Error <> ErrorNone then
    ReportError(Error, 'cannot set the computer name');

  Store := OpenSystemSettings;
  try
    Store.WriteString(LanguageSetting, Choices.Language, ScopeSystem);
    RememberKeyboardSettings(Store, Keyboard, ScopeSystem);
    Store.WriteString(HostNameSetting, Choices.HostName, ScopeSystem);
    if Choices.Network = 'none' then
    begin
      Store.WriteString(FirstInterfaceMethodSetting, 'none', ScopeSystem);
      Store.WriteBoolean(FirstInterfaceUpSetting, False, ScopeSystem);
    end;
    Error := Store.Flush;
  finally
    Store.Free;
  end;
  if Error <> ErrorNone then
  begin
    ReportError(Error, 'cannot keep the settings');
    Exit(False);
  end;
  Say(Format('language %s, keyboard %s, computer name %s, network %s', [Choices.Language,
    JoinLayoutNames(Names), Choices.HostName, Choices.Network]));
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  OptionValue: string;
  AnswersPath: string;
  Force: Boolean;
  Choices: TFirstBootChoices;
  Problem: string;
  Error: LongInt;
begin
  AnswersPath := '';
  Force := False;
  CommandLine := TCommandLine.Create([CommandOption(#0, 'text', False, OptionText),
    CommandOption(#0, 'answers', True, OptionAnswers),
    CommandOption(#0, 'force', False, OptionForce)], Usage);
  while CommandLine.NextOption(Code, OptionValue) do
    case Code of
      OptionAnswers: AnswersPath := OptionValue;
      OptionForce: Force := True;
    end;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint('no operands are taken');
  if CurrentUserId <> RootId then
    Fail(1, 'only root sets the system up');
  if not FirstBootPending and not Force then
  begin
    Say('this system is set up already');
    Halt(0);
  end;
  if AnswersPath <> '' then
  begin
    if not ReadAnswers(AnswersPath, Choices) then
      Halt(1);
  end
  else if not AskChoices(Choices) then
    Fail(1, 'no answers (the end of the input)');
  Problem := ProblemWithChoices(Choices);
  if Problem <> '' then
    Fail(1, Problem);
  if not ApplyChoices(Choices) then
    Halt(1);
  Error := ClearFirstBootMarker;
  if Error <> ErrorNone then
    FailWithError(1, Error, 'cannot remove ' + FirstBootMarker);
  Say('done: the system is set up');
end.
