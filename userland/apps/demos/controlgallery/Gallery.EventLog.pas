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
  The gallery's event log: what the controls report, a line each, in a
  list under the pages (the newest at the bottom, the oldest dropped
  past MaximumLines) and on the standard output. Its bar has a Clear
  button and a box that says whether focus changes are logged too.
}
unit Gallery.EventLog;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Labels,
  Controls.Buttons,
  Controls.Toggles,
  Controls.Panels,
  Controls.ListBox;

const
  MaximumLines = 500;

type
  TEventLog = class
  private
    FBar: TPanel;
    FList: TListBox;
    FFocusBox: TCheckBox;
    FCount: LongInt;
    FOnAdded: TControlEvent;
    procedure ClearClicked(Sender: TControl);
    function GetLogsFocus: Boolean;
  public
    { The bar and the list, filling Area. }
    constructor Create(Area: TControl);
    procedure Add(const Text: string);
    procedure Clear;
    property List: TListBox read FList;
    { Focus changes are logged (the box in the bar). }
    property LogsFocus: Boolean read GetLogsFocus;
    { How many lines were added since the last Clear. }
    property Count: LongInt read FCount;
    property OnAdded: TControlEvent read FOnAdded write FOnAdded;
  end;

implementation

uses
  Controls.ControlLooks,
  Controls.LayoutRules,
  Gallery.Output;

function BoldFont: TControlFont;
begin
  Result := DefaultControlFont;
  Result.Bold := True;
end;

constructor TEventLog.Create(Area: TControl);
var
  Caption: TLabel;
  ClearButton: TButton;
begin
  inherited Create;
  FBar := TPanel.Create(Area);
  FBar.SetBounds(0, 0, 0, 26);
  FBar.Align := AlignTop;
  Caption := TLabel.Create(FBar);
  Caption.ShowsMnemonic := False;
  Caption.Text := 'Events';
  Caption.OwnFont := BoldFont;
  Caption.SetBounds(4, 4, 60, 18);
  FFocusBox := TCheckBox.Create(FBar);
  FFocusBox.Text := 'Log focus changes';
  FFocusBox.Checked := True;
  FFocusBox.SetBounds(70, 3, 150, 20);
  ClearButton := TButton.Create(FBar);
  ClearButton.Text := 'Clear';
  ClearButton.Hint := 'Empty the event log';
  ClearButton.SetBounds(0, 2, 64, 22);
  ClearButton.Align := AlignRight;
  ClearButton.Margins := MakeSpacing(0, 2, 4, 2);
  ClearButton.OnClick := @ClearClicked;
  FList := TListBox.Create(Area);
  FList.Align := AlignClient;
  FList.Hint := 'What the controls reported, newest last';
end;

procedure TEventLog.Add(const Text: string);
begin
  Say(Text);
  Inc(FCount);
  if FList.Items.Count >= MaximumLines then
    FList.Items.Delete(0);
  FList.Items.Add(Text);
  if FList.Items.Count > FList.VisibleCount then
    FList.TopIndex := FList.Items.Count - FList.VisibleCount;
  if Assigned(FOnAdded) then
    FOnAdded(FList);
end;

procedure TEventLog.Clear;
begin
  FList.Items.Clear;
  FCount := 0;
  if Assigned(FOnAdded) then
    FOnAdded(FList);
end;

procedure TEventLog.ClearClicked(Sender: TControl);
begin
  Clear;
end;

function TEventLog.GetLogsFocus: Boolean;
begin
  Result := FFocusBox.Checked;
end;

end.
