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
  New > Shortcut: a wizard of two steps. The first asks what the
  shortcut points to (typed, or chosen with Browse...: a file, or a
  folder with Browse for a folder), Next checks that it exists; the
  second asks the shortcut's name (the item's name to start with), Back
  goes back, Finish makes it. A shortcut is a symbolic link.
}
unit Desktop.ShortcutWizard;

{$mode objfpc}
{$H+}

interface

{ Asks for a shortcut's target and name; False if cancelled. }
function AskForShortcut(out Target, Name: string): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Controls.Base,
  Controls.Dialogs,
  Controls.Labels,
  Controls.EditBox,
  Controls.FileDialog,
  Controls.FileNames,
  Controls.MessageBoxes,
  Desktop.DesktopFolder,
  Desktop.Report;

const
  ResultBrowseFile = 101;
  ResultBrowseFolder = 102;
  ResultNext = 103;
  ResultBack = 104;
  ResultFinish = 105;
  DialogWidth = 460;

{ Step one; the result says what was pressed. }
function AskTarget(var Target: string): LongInt;
var
  Dialog: TDialog;
  Caption: TLabel;
  Hint: TLabel;
  Edit: TEditBox;
begin
  Dialog := TDialog.CreateDialog('Create shortcut', DialogWidth, 170);
  try
    Caption := TLabel.Create(Dialog.Root);
    Caption.Text := 'What item would you like the shortcut to point to?';
    Caption.SetBounds(12, 12, DialogWidth - 24, 18);
    Hint := TLabel.Create(Dialog.Root);
    Hint.Text := '&Type the location of the item:';
    Hint.SetBounds(12, 40, DialogWidth - 24, 18);
    Edit := TEditBox.Create(Dialog.Root);
    Edit.SetBounds(12, 62, DialogWidth - 24, 24);
    Edit.Text := Target;
    Edit.SelectAll;
    Dialog.AddButton('&Browse...', ResultBrowseFile, 12, 94, 96, 26);
    Dialog.AddButton('Browse for a &folder...', ResultBrowseFolder, 116, 94, 150, 26);
    Dialog.AddButton('&Next', ResultNext, DialogWidth - 172, 132, 76, 26, True);
    Dialog.AddButton('Cancel', ResultCancel, DialogWidth - 88, 132, 76, 26, False, True);
    Edit.SetFocus;
    Say('shortcut-wizard target');
    Result := Dialog.ShowModal;
    Target := Trim(Edit.Text);
  finally
    Dialog.Free;
  end;
end;

{ Step two. }
function AskName(var Name: string): LongInt;
var
  Dialog: TDialog;
  Caption: TLabel;
  Edit: TEditBox;
begin
  Dialog := TDialog.CreateDialog('Create shortcut', DialogWidth, 130);
  try
    Caption := TLabel.Create(Dialog.Root);
    Caption.Text := '&What would you like to name the shortcut?';
    Caption.SetBounds(12, 12, DialogWidth - 24, 18);
    Edit := TEditBox.Create(Dialog.Root);
    Edit.SetBounds(12, 36, DialogWidth - 24, 24);
    Edit.Text := Name;
    Edit.SelectAll;
    Dialog.AddButton('< &Back', ResultBack, DialogWidth - 256, 92, 76, 26);
    Dialog.AddButton('&Finish', ResultFinish, DialogWidth - 172, 92, 76, 26, True);
    Dialog.AddButton('Cancel', ResultCancel, DialogWidth - 88, 92, 76, 26, False, True);
    Edit.SetFocus;
    Say('shortcut-wizard name');
    Result := Dialog.ShowModal;
    Name := Trim(Edit.Text);
  finally
    Dialog.Free;
  end;
end;

function AskForShortcut(out Target, Name: string): Boolean;
var
  Answer: LongInt;
  Chosen: string;
begin
  Target := '';
  Name := '';
  repeat
    Answer := AskTarget(Target);
    case Answer of
      ResultBrowseFile:
        if ChooseFileToOpen('Browse', HomeFolder, '', Chosen) then
          Target := Chosen;
      ResultBrowseFolder:
        if ChooseFolder('Browse for a folder', HomeFolder, Chosen) then
          Target := Chosen;
      ResultNext:
        begin
          if (Target <> '') and (Target[1] = '~') then
            Target := HomeFolder + Copy(Target, 2, Length(Target));
          if (Target = '') or (Target[1] <> '/') or not PathExists(PChar(Target)) then
          begin
            ShowMessageBox('Create shortcut', 'There is no item at "' + Target + '".'#10 +
              'Type a full path, or choose one with Browse.', MessageOk, SignError);
            Continue;
          end;
          Name := LastPartOf(Target);
          Answer := AskName(Name);
          if Answer = ResultFinish then
          begin
            Result := Name <> '';
            if Result then
              Exit;
          end
          else if Answer <> ResultBack then
            Exit(False);
        end;
    else
      Exit(False);
    end;
  until False;
end;

end.
