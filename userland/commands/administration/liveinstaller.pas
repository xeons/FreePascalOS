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
  liveinstaller - starts the installer on a live system

  liveinstaller            the graphical installer (/app/installer/installer)
  liveinstaller --text     the text installer (/bin/setup)
  liveinstaller --console  the live console: offers setup once a boot,
                           then logs the live user in (login -a)
  liveinstaller --text --answers FILE
                           an unattended installation: setup --live
                           -a FILE -y (docs/architecture/installer.md
                           has the answers)

  Only on the installer image, where it is set-user-ID root (the
  installer partitions and formats disks, which is root's) and the
  desktop's "Install FreePascalOS" shortcut and the desktop's startup
  programs (Desktop/StartupPrograms) start it. It refuses to run
  anywhere but a live system (kernel option live): on an installed
  system it gives nobody anything.

  Prints what it does ("liveinstaller: starting /app/installer/installer
  --live"); when the installer program is not on the image it says so
  and ends with status 2.
}
program LiveInstaller;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Files,
  Sys.Streams,
  Sys.Processes,
  Sys.KernelOptions,
  Util.CommandLine,
  Util.Messages;

const
  Usage = 'Usage: liveinstaller [--text [--answers FILE] | --console]'#10 +
    'Start the installer on a live system:'#10 +
    '  --text            the text installer (setup)'#10 +
    '  --answers FILE    with --text: install unattended from FILE (setup -a FILE -y)'#10 +
    '  --console         offer setup on the console, then log in'#10;
  GraphicalInstaller = '/app/installer/installer';
  TextInstaller = '/bin/setup';
  LoginProgram = '/bin/login';
  { Setup is offered on the console once a boot (the marker is on the
    live volume, in memory). }
  OfferedMarker = '/tmp/.setup-offered';
  OptionText = 1;
  OptionConsole = 2;
  OptionAnswers = 3;

procedure Say(const Text: string);
begin
  PrintStringLine('liveinstaller: ' + Text);
  FlushStream(StandardOutput);
end;

{ Runs Path with Arguments as root and waits for it; its exit status, or
  -1 if it did not start. }
function RunAsRoot(const Path: string; const Arguments: array of string): LongInt;
var
  Words: array of PChar;
  Index: Integer;
begin
  Words := nil;
  SetLength(Words, Length(Arguments) + 2);
  Words[0] := PChar(Path);
  for Index := 0 to High(Arguments) do
    Words[Index + 1] := PChar(Arguments[Index]);
  Words[High(Words)] := nil;
  Result := RunProgram(PChar(Path), @Words[0]);
end;

procedure BecomeRoot;
begin
  if (KernelSetGroupIds(0, 0, 0) < 0) or (KernelSetUserIds(0, 0, 0) < 0) then
    Fail(1, 'cannot become root (is it set-user-ID root?)');
end;

function StartInstaller(const Path: string; const Arguments: array of string): LongInt;
begin
  if not PathExists(PChar(Path)) then
  begin
    Say('the installer program is not on this image (' + Path + ')');
    Exit(2);
  end;
  Say('starting ' + Path + ' ' + String.Join(' ', Arguments));
  Result := RunAsRoot(Path, Arguments);
  Say(Format('%s ended with status %d', [Path, Result]));
end;

{ The live console: setup once, then the live user's shell. }
function RunConsole: LongInt;
var
  Marker: Int64;
begin
  PrintStringLine('');
  PrintStringLine('This is FreePascalOS running from the installer image. Nothing is written');
  PrintStringLine('to this computer''s disks until you install.');
  if PathExists(PChar(TextInstaller)) and not PathExists(PChar(OfferedMarker)) then
  begin
    Marker := OpenFile(PChar(OfferedMarker), OpenWrite or OpenCreate);
    if Marker >= 0 then
      CloseFile(Marker);
    PrintStringLine('Starting setup, the text installer (end it to get a shell; "setup" starts it again).');
    FlushStream(StandardOutput);
    StartInstaller(TextInstaller, ['--live']);
  end
  else if not PathExists(PChar(TextInstaller)) then
    Say('the text installer is not on this image (' + TextInstaller + ')');
  FlushStream(StandardOutput);
  { The live user, logged in by autologin=live. }
  Result := RunAsRoot(LoginProgram, ['-a']);
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  OptionValue: string;
  Mode: Integer;
  AnswersPath: string;
begin
  Mode := 0;
  AnswersPath := '';
  CommandLine := TCommandLine.Create([CommandOption(#0, 'text', False, OptionText),
    CommandOption(#0, 'console', False, OptionConsole),
    CommandOption(#0, 'answers', True, OptionAnswers)], Usage);
  while CommandLine.NextOption(Code, OptionValue) do
    if Code = OptionAnswers then
      AnswersPath := OptionValue
    else
      Mode := Code;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint('no operands are taken');
  if (AnswersPath <> '') and (Mode <> OptionText) then
    FailWithUsageHint('--answers goes with --text');
  if not KernelOptionIsSet('live') then
    Fail(1, 'this is not a live system (the kernel option live is not given)');
  BecomeRoot;
  case Mode of
    OptionText:
      if AnswersPath <> '' then
        Halt(StartInstaller(TextInstaller, ['--live', '-a', AnswersPath, '-y']))
      else
        Halt(StartInstaller(TextInstaller, ['--live']));
    OptionConsole:
      Halt(RunConsole);
  else
    Halt(StartInstaller(GraphicalInstaller, ['--live']));
  end;
end.
