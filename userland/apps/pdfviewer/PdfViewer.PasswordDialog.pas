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
  Asking for a document's password: a dialog with a password box, OK
  and Cancel. A wrong password asks again, saying so; Cancel gives up.
  The password is tried on the document (Authenticate) and the box is
  wiped as the dialog goes.
}
unit PdfViewer.PasswordDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Pdf.Document;

{ True once Document is opened with a password typed; False if the user
  gave up. }
function AskForPassword(Owner: TWindow; Document: TPdfDocument; const FileName: string): Boolean;

implementation

uses
  SysUtils,
  Controls.Base,
  Controls.Labels,
  Controls.PasswordBox,
  Controls.CommonDialogs,
  PdfViewer.Output;

const
  DialogWidth = 400;
  DialogHeight = 120;

type
  TPasswordDialog = class(TCommonDialog)
  private
    FBox: TPasswordBox;
  protected
    procedure Showing; override;
  end;

procedure TPasswordDialog.Showing;
begin
  FocusControl(FBox);
  inherited Showing;
end;

{ One question; True with the box's password tried on Document. }
function AskOnce(Owner: TWindow; Document: TPdfDocument; const Prompt: string; out Accepted: Boolean): Boolean;
var
  Dialog: TPasswordDialog;
  Caption: TLabel;
  Password: string;
begin
  Accepted := False;
  Dialog := TPasswordDialog.CreateDialog('Password', DialogWidth, DialogHeight, Owner);
  try
    Caption := TLabel.Create(Dialog.Root);
    Caption.Text := Prompt;
    Caption.WordWrap := True;
    Caption.SetBounds(DialogMargin, DialogMargin, DialogWidth - 2 * DialogMargin, 36);
    Dialog.FBox := TPasswordBox.Create(Dialog.Root);
    Dialog.FBox.SetBounds(DialogMargin, DialogMargin + 40, DialogWidth - 2 * DialogMargin, 22);
    Dialog.FBox.Anchors := [akLeft, akTop, akRight];
    Dialog.AddOkAndCancel(DialogWidth, DialogHeight);
    Result := Dialog.Execute;
    if Result then
    begin
      Password := StrPas(Dialog.FBox.Password);
      Accepted := Document.Authenticate(Password);
      { Not left lying about in memory. }
      if Length(Password) > 0 then
        FillChar(Password[1], Length(Password), 0);
    end;
    Dialog.FBox.Clear;
  finally
    Dialog.Free;
  end;
end;

function AskForPassword(Owner: TWindow; Document: TPdfDocument; const FileName: string): Boolean;
var
  Prompt: string;
  Accepted: Boolean;
begin
  Prompt := FileName + ' is protected. Type its password to open it:';
  while True do
  begin
    if not AskOnce(Owner, Document, Prompt, Accepted) then
    begin
      Say('password cancelled');
      Exit(False);
    end;
    if Accepted then
    begin
      Say('password accepted');
      Exit(True);
    end;
    Say('password wrong');
    Prompt := 'That password is not right. Try again to open ' + FileName + ':';
  end;
end;

end.
