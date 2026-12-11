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
  The Run dialog (the Start menu's Run..., Super+R): a line naming what
  to open, kept for next time.

    a folder        opens in the file manager
    a file          opens with its program (files --open)
    an address      opens in the browser (it has "://" or starts www.)
    anything else   a program, its arguments after it (split at spaces)
}
unit Desktop.RunDialog;

{$mode objfpc}
{$H+}

interface

procedure OpenRunDialog;
{ What the dialog does with Line (empty: nothing); False when nothing
  could be started. }
function RunLine(const Line: string): Boolean;

implementation

uses
  SysUtils,
  Sys.Files,
  Controls.Base,
  Controls.Labels,
  Controls.EditBox,
  Controls.Dialogs,
  Configuration.Settings,
  Configuration.Locations,
  Desktop.Report,
  Desktop.Programs;

const
  LastRunPath = 'StartMenu/LastRun';

function ReadLastRun: string;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := Store.ReadString(LastRunPath, '');
  finally
    Store.Free;
  end;
end;

procedure WriteLastRun(const Line: string);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteString(LastRunPath, Line);
  finally
    Store.Free;
  end;
end;

function IsAddress(const Line: string): Boolean;
begin
  Result := (Pos('://', Line) > 0) or (Pos('www.', LowerCase(Line)) = 1);
end;

function RunLine(const Line: string): Boolean;
var
  Text: string;
  Words: TStringArray;
  Arguments: array of string;
  Index: LongInt;
begin
  Text := Trim(Line);
  if Text = '' then
    Exit(False);
  Say('run ' + Text);
  if IsAddress(Text) then
    Exit(StartCommand('browser', Text, 'Browser'));
  if PathExists(PChar(Text)) then
  begin
    if IsDirectory(PChar(Text)) then
      Exit(StartCommand('files', Text, 'Files'));
    Exit(StartCommandWith('files', ['--open', Text], 'Files'));
  end;
  Words := Text.Split([' '], TStringSplitOptions.ExcludeEmpty);
  Arguments := nil;
  for Index := 1 to High(Words) do
    Insert(Words[Index], Arguments, Length(Arguments));
  Result := StartCommandWith(Words[0], Arguments, Words[0]);
end;

procedure OpenRunDialog;
var
  Dialog: TDialog;
  Prompt: TLabel;
  Line: TEditBox;
begin
  Dialog := TDialog.CreateDialog('Run', 400, 132);
  try
    Prompt := TLabel.Create(Dialog.Root);
    Prompt.Text := 'Type the name of a program, folder, document or address, and it will be opened.';
    Prompt.WordWrap := True;
    Prompt.SetBounds(12, 12, 376, 36);
    Line := TEditBox.Create(Dialog.Root);
    Line.Text := ReadLastRun;
    Line.SetBounds(12, 54, 376, 26);
    Line.SelectAll;
    Dialog.AddButton('OK', ResultOk, 220, 94, 80, 26, True);
    Dialog.AddButton('Cancel', ResultCancel, 308, 94, 80, 26, False, True);
    Dialog.FocusControl(Line);
    Say('run-dialog');
    if Dialog.ShowModal <> ResultOk then
      Exit;
    WriteLastRun(Trim(Line.Text));
    RunLine(Line.Text);
  finally
    Dialog.Free;
  end;
end;

end.
