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
  The find bar along the foot of the PDF viewer's window (Ctrl+F): the
  text to find, Previous and Next, what was found ("3 of 12 so far",
  "Not found") and a button to close it. Typing finds as it goes
  (OnQueryChanged); Enter and F3 go to the next match, Shift with them
  to the previous (the window's keys, OnStep), Escape closes it
  (OnClosed).
}
unit PdfViewer.FindBar;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.ToolBar,
  Controls.EditBox,
  Controls.Labels;

type
  TFindStepEvent = procedure(Sender: TObject; Forward: Boolean) of object;

  TPdfFindBar = class(TToolBar)
  private
    FEdit: TEditBox;
    FStatus: TLabel;
    FOnStep: TFindStepEvent;
    FOnQueryChanged: TControlEvent;
    FOnClosed: TControlEvent;
    procedure EditChanged(Sender: TControl);
    procedure PreviousClicked(Sender: TControl);
    procedure NextClicked(Sender: TControl);
    procedure CloseClicked(Sender: TControl);
    function GetQuery: string;
  protected
    function KeyDown(Code, Character, Modifiers: LongWord): Boolean; override;
  public
    constructor Create(AParent: TControl); override;
    procedure ShowStatus(const Message: string);
    procedure FocusQuery;
    property Edit: TEditBox read FEdit;
    property Query: string read GetQuery;
    property OnStep: TFindStepEvent read FOnStep write FOnStep;
    property OnQueryChanged: TControlEvent read FOnQueryChanged write FOnQueryChanged;
    property OnClosed: TControlEvent read FOnClosed write FOnClosed;
  end;

implementation

uses
  Abi.SystemCalls,
  Controls.Keys;

const
  { Logical units. }
  EditWidth = 220;
  StatusWidth = 200;

constructor TPdfFindBar.Create(AParent: TControl);
var
  Caption: TLabel;
begin
  inherited Create(AParent);
  Align := AlignBottom;
  Caption := TLabel.Create(Self);
  Caption.Text := 'Find:';
  AddControl(Caption, 36);
  FEdit := TEditBox.Create(Self);
  FEdit.OnChange := @EditChanged;
  AddControl(FEdit, EditWidth);
  AddButton('Previous', 0, @PreviousClicked).Hint := 'Previous match (Shift+F3)';
  AddButton('Next', 0, @NextClicked).Hint := 'Next match (F3, Enter)';
  AddSeparator;
  FStatus := TLabel.Create(Self);
  AddControl(FStatus, StatusWidth);
  AddButton('Close', 0, @CloseClicked).Hint := 'Close the find bar (Escape)';
end;

function TPdfFindBar.GetQuery: string;
begin
  Result := FEdit.Text;
end;

procedure TPdfFindBar.ShowStatus(const Message: string);
begin
  FStatus.Text := Message;
end;

procedure TPdfFindBar.FocusQuery;
begin
  FEdit.SetFocus;
  FEdit.SelectAll;
end;

procedure TPdfFindBar.EditChanged(Sender: TControl);
begin
  if Assigned(FOnQueryChanged) then
    FOnQueryChanged(Self);
end;

procedure TPdfFindBar.PreviousClicked(Sender: TControl);
begin
  if Assigned(FOnStep) then
    FOnStep(Self, False);
end;

procedure TPdfFindBar.NextClicked(Sender: TControl);
begin
  if Assigned(FOnStep) then
    FOnStep(Self, True);
end;

procedure TPdfFindBar.CloseClicked(Sender: TControl);
begin
  if Assigned(FOnClosed) then
    FOnClosed(Self);
end;

{ Keys the edit box leaves: Enter (Shift+Enter) and Escape. }
function TPdfFindBar.KeyDown(Code, Character, Modifiers: LongWord): Boolean;
begin
  if IsEnterKey(Code) and Assigned(FOnStep) then
  begin
    FOnStep(Self, (Modifiers and ModifierShift) = 0);
    Exit(True);
  end;
  if (Code = KeyEscape) and Assigned(FOnClosed) then
  begin
    FOnClosed(Self);
    Exit(True);
  end;
  Result := inherited KeyDown(Code, Character, Modifiers);
end;

end.
