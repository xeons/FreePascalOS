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
  Asking for a virtual desktop's new name: a small dialog with the name
  in an edit box (selected), OK and Cancel. An empty name gives the
  desktop its default one back.
}
unit Desktop.RenameDialog;

{$mode objfpc}
{$H+}

interface

{ Asks for a new name for the desktop now called Name; False if
  cancelled. }
function AskDesktopName(const Name: string; out NewName: string): Boolean;

implementation

uses
  Controls.Base,
  Controls.Dialogs,
  Controls.Labels,
  Controls.EditBox,
  Desktop.Report;

function AskDesktopName(const Name: string; out NewName: string): Boolean;
var
  Dialog: TDialog;
  Caption: TLabel;
  Edit: TEditBox;
begin
  NewName := Name;
  Dialog := TDialog.CreateDialog('Rename desktop', 320, 112);
  try
    Caption := TLabel.Create(Dialog.Root);
    Caption.Text := '&Name of the desktop:';
    Caption.SetBounds(12, 12, 296, 18);
    Edit := TEditBox.Create(Dialog.Root);
    Edit.SetBounds(12, 34, 296, 24);
    Edit.Text := Name;
    Edit.SelectAll;
    Dialog.AddButton('OK', ResultOk, 148, 74, 76, 26, True);
    Dialog.AddButton('Cancel', ResultCancel, 232, 74, 76, 26, False, True);
    Edit.SetFocus;
    Say('rename-desktop ' + Name);
    Result := Dialog.ShowModal = ResultOk;
    if Result then
      NewName := Edit.Text;
  finally
    Dialog.Free;
  end;
end;

end.
