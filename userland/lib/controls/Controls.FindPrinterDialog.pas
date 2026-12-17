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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Find Printers: the printers whose name and place hold what was typed
  (case ignored; an empty box matches all), listed with their place and
  comment. Find Now searches again; OK, or a double click on one, takes
  the printer chosen.
}
unit Controls.FindPrinterDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Configuration.Printers,
  Controls.Base,
  Controls.EditBox,
  Controls.ListView,
  Controls.CommonDialogs;

type
  TFindPrinterDialog = class(TCommonDialog)
  private
    FFound: TPrinterInfos;
    FNameEdit: TEditBox;
    FLocationEdit: TEditBox;
    FResults: TListView;
    procedure FindNowClicked(Sender: TControl);
    procedure ResultActivated(Sender: TControl);
  protected
    function Accept: Boolean; override;
  public
    constructor CreateFindPrinterDialog(AOwner: TWindow);
    { The printers found by the last search, in the list's order. }
    procedure FindNow;
    function ChosenName: string;
    property NameEdit: TEditBox read FNameEdit;
    property LocationEdit: TEditBox read FLocationEdit;
    property Results: TListView read FResults;
  end;

{ True and the printer's name in Name if one was chosen. }
function FindPrinterByDialog(AOwner: TWindow; out Name: string): Boolean;

implementation

uses
  SysUtils,
  Controls.Labels,
  Controls.Buttons,
  Controls.Dialogs;

const
  DialogWidth = 440;
  DialogHeight = 270;

constructor TFindPrinterDialog.CreateFindPrinterDialog(AOwner: TWindow);
var
  Caption: TLabel;
  FindButton: TButton;
begin
  inherited CreateDialog('Find Printers', DialogWidth, DialogHeight, AOwner);
  Caption := TLabel.Create(Root);
  Caption.Text := '&Name:';
  Caption.SetBounds(DialogMargin, DialogMargin + 3, 70, 18);
  FNameEdit := TEditBox.Create(Root);
  FNameEdit.SetBounds(80, DialogMargin, 240, 22);
  Caption := TLabel.Create(Root);
  Caption.Text := '&Location:';
  Caption.SetBounds(DialogMargin, DialogMargin + 33, 70, 18);
  FLocationEdit := TEditBox.Create(Root);
  FLocationEdit.SetBounds(80, DialogMargin + 30, 240, 22);
  FindButton := TButton.Create(Root);
  FindButton.Text := 'F&ind Now';
  FindButton.SetBounds(DialogWidth - DialogMargin - DialogButtonWidth, DialogMargin, DialogButtonWidth,
    DialogButtonHeight);
  FindButton.OnClick := @FindNowClicked;
  FResults := TListView.Create(Root);
  FResults.SetBounds(DialogMargin, 70, DialogWidth - 2 * DialogMargin, DialogHeight - 70 - DialogButtonHeight -
    2 * DialogMargin);
  FResults.AddColumn('Name', 140);
  FResults.AddColumn('Location', 130);
  FResults.AddColumn('Comment', 140);
  FResults.OnActivate := @ResultActivated;
  AddOkAndCancel(DialogWidth, DialogHeight);
  FindNow;
end;

procedure TFindPrinterDialog.FindNow;
var
  Printers: TPrinterInfos;
  Index: LongInt;
  NameWanted, LocationWanted: string;
begin
  Printers := SystemPrinters;
  NameWanted := LowerCase(Trim(FNameEdit.Text));
  LocationWanted := LowerCase(Trim(FLocationEdit.Text));
  FFound := nil;
  FResults.Clear;
  for Index := 0 to High(Printers) do
    if ((NameWanted = '') or (Pos(NameWanted, LowerCase(Printers[Index].Name)) > 0)) and
       ((LocationWanted = '') or (Pos(LocationWanted, LowerCase(Printers[Index].Location)) > 0)) then
    begin
      SetLength(FFound, Length(FFound) + 1);
      FFound[High(FFound)] := Printers[Index];
      FResults.AddRow([Printers[Index].Name, Printers[Index].Location, Printers[Index].Comment]);
    end;
  if Length(FFound) > 0 then
    FResults.ItemIndex := 0;
end;

procedure TFindPrinterDialog.FindNowClicked(Sender: TControl);
begin
  FindNow;
end;

function TFindPrinterDialog.ChosenName: string;
begin
  Result := '';
  if (FResults.ItemIndex >= 0) and (FResults.ItemIndex <= High(FFound)) then
    Result := FFound[FResults.ItemIndex].Name;
end;

function TFindPrinterDialog.Accept: Boolean;
begin
  Result := ChosenName <> '';
end;

procedure TFindPrinterDialog.ResultActivated(Sender: TControl);
begin
  if Accept then
    EndModal(ResultOk);
end;

function FindPrinterByDialog(AOwner: TWindow; out Name: string): Boolean;
var
  Dialog: TFindPrinterDialog;
begin
  Name := '';
  Dialog := TFindPrinterDialog.CreateFindPrinterDialog(AOwner);
  try
    Result := Dialog.Execute;
    if Result then
      Name := Dialog.ChosenName;
  finally
    Dialog.Free;
  end;
end;

end.
