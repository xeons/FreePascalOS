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
  Asking for the name a custom view is saved under (a filter of the Log
  Viewer kept in the user's settings).
}
unit LogViewer.ViewNameDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows;

{ True with Name when one was given and OK pressed. }
function AskViewName(Owner: TWindow; const Suggested: string; out Name: string): Boolean;

implementation

uses
  SysUtils,
  Controls.Base,
  Controls.Dialogs,
  Controls.Labels,
  Controls.EditBox;

function AskViewName(Owner: TWindow; const Suggested: string; out Name: string): Boolean;
var
  Dialog: TDialog;
  Prompt: TLabel;
  NameBox: TEditBox;
begin
  Dialog := TDialog.CreateDialog('Save Custom View', 360, 116, Owner);
  try
    Prompt := TLabel.Create(Dialog.Root);
    Prompt.Text := '&Name of the view:';
    Prompt.SetBounds(16, 16, 328, 20);
    NameBox := TEditBox.Create(Dialog.Root);
    NameBox.SetBounds(16, 40, 328, 24);
    NameBox.Text := Suggested;
    NameBox.SelectAll;
    NameBox.Hint := 'The name the filter is kept under (Custom Views)';
    Dialog.AddButton('OK', ResultOk, 176, 80, 80, 26, True, False);
    Dialog.AddButton('Cancel', ResultCancel, 264, 80, 80, 26, False, True);
    NameBox.SetFocus;
    Result := Dialog.ShowModal = ResultOk;
    Name := Trim(NameBox.Text);
    Result := Result and (Name <> '');
  finally
    Dialog.Free;
  end;
end;

end.
