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
  The Check boxes and radio buttons page: check boxes in each state
  (unticked, ticked, mixed; enabled and disabled), one that goes round
  all three states when clicked, radio buttons in two groups (a group
  is the radio buttons with the same parent), and a "Select all" box
  whose state follows the boxes under it (mixed when some are ticked)
  and ticks or clears them all. The options put the marks on the right
  and enable or disable them all. Each box's change is logged.
}
unit Gallery.TogglesPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.Toggles,
  Gallery.PageBase;

type
  TTogglesPage = class(TGalleryPage)
  private
    FToggles: array of TToggle;
    FSelectAll: TCheckBox;
    FFruit: array[0..2] of TCheckBox;
    FFollowing: Boolean;
    function AddCheckBox(AParent: TControl; const Caption: string; Left, Top: LongInt): TCheckBox;
    function AddRadioButton(AParent: TControl; const Caption: string; Left, Top: LongInt): TRadioButton;
    procedure BuildCheckBoxes;
    procedure BuildRadioButtons;
    procedure BuildSelectAll;
    procedure BuildOptions;
    procedure SelectAllChanged(Sender: TControl);
    procedure FruitChanged(Sender: TControl);
    procedure MarksChanged(Sender: TControl);
  protected
    procedure Build; override;
  end;

implementation

uses
  SysUtils,
  Controls.CheckMarks;

const
  CheckNames: array[TCheckState] of string = ('unchecked', 'checked', 'mixed');

function DescribeCheck(State: TCheckState): string;
begin
  Result := CheckNames[State];
end;

procedure TTogglesPage.Build;
begin
  BuildCheckBoxes;
  BuildRadioButtons;
  BuildSelectAll;
  BuildOptions;
end;

function TTogglesPage.AddCheckBox(AParent: TControl; const Caption: string; Left, Top: LongInt): TCheckBox;
begin
  Result := TCheckBox.Create(AParent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, 0, 20);
  Result.AutoSize := True;
  SetLength(FToggles, Length(FToggles) + 1);
  FToggles[High(FToggles)] := Result;
end;

function TTogglesPage.AddRadioButton(AParent: TControl; const Caption: string; Left, Top: LongInt): TRadioButton;
begin
  Result := TRadioButton.Create(AParent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, 0, 20);
  Result.AutoSize := True;
  SetLength(FToggles, Length(FToggles) + 1);
  FToggles[High(FToggles)] := Result;
end;

procedure TTogglesPage.BuildCheckBoxes;
var
  Group: TGroupBox;
  Box: TCheckBox;
begin
  Group := AddSection('Check boxes', PageMargin, PageMargin, 262, 150);
  Box := AddCheckBox(Group, 'Re&member me', 10, 22);
  Box.Hint := 'Ticked or not';
  AddSubject(Box, 'remember me');
  Box := AddCheckBox(Group, '&Three states', 10, 44);
  Box.AllowMixed := True;
  Box.State := CheckMixed;
  Box.Hint := 'Unticked, ticked, mixed and round again';
  AddSubject(Box, 'three states');
  Box := AddCheckBox(Group, 'Ticked at first', 10, 66);
  Box.Checked := True;
  AddSubject(Box, 'ticked at first');
  Box := AddCheckBox(Group, 'Disabled', 10, 92);
  Box.Enabled := False;
  Box := AddCheckBox(Group, 'Disabled, ticked', 10, 112);
  Box.Checked := True;
  Box.Enabled := False;
  Box := AddCheckBox(Group, 'Disabled, mixed', 130, 92);
  Box.AllowMixed := True;
  Box.State := CheckMixed;
  Box.Enabled := False;
end;

procedure TTogglesPage.BuildRadioButtons;
var
  Group: TGroupBox;
  Inner: TGroupBox;
  Radio: TRadioButton;
begin
  Group := AddSection('Radio buttons', 278, PageMargin, 254, 150);
  Inner := TGroupBox.Create(Group);
  Inner.Text := 'Co&lour';
  Inner.SetBounds(10, 20, 110, 92);
  Radio := AddRadioButton(Inner, 'Red', 10, 20);
  Radio.Checked := True;
  AddSubject(Radio, 'red');
  AddSubject(AddRadioButton(Inner, 'Green', 10, 42), 'green');
  AddSubject(AddRadioButton(Inner, 'Blue', 10, 64), 'blue');
  Inner := TGroupBox.Create(Group);
  Inner.Text := 'Si&ze';
  Inner.SetBounds(130, 20, 112, 92);
  AddSubject(AddRadioButton(Inner, 'Small', 10, 20), 'small');
  Radio := AddRadioButton(Inner, 'Medium', 10, 42);
  Radio.Checked := True;
  AddSubject(Radio, 'medium');
  Radio := AddRadioButton(Inner, 'Large', 10, 64);
  Radio.Enabled := False;
  AddNote(Group, 'One chosen in each group box.', 10, 116, 234, 18);
end;

{ A box over three others: ticked when they all are, mixed when some
  are; ticking it ticks them all. }
procedure TTogglesPage.BuildSelectAll;
const
  Names: array[0..2] of string = ('Apples', 'Pears', 'Plums');
var
  Group: TGroupBox;
  Index: LongInt;
begin
  Group := AddSection('A box over others', PageMargin, 166, 262, 116);
  FSelectAll := AddCheckBox(Group, 'Select &all', 10, 22);
  FSelectAll.Hint := 'Mixed while only some of the boxes under it are ticked';
  FSelectAll.OnChange := @SelectAllChanged;
  WatchFocus(FSelectAll, 'select all');
  AddToEnabled(FSelectAll);
  for Index := 0 to High(Names) do
  begin
    FFruit[Index] := AddCheckBox(Group, Names[Index], 30, 44 + Index * 22);
    FFruit[Index].OnChange := @FruitChanged;
    WatchFocus(FFruit[Index], LowerCase(Names[Index]));
    AddToEnabled(FFruit[Index]);
  end;
  FFruit[0].Checked := True;
end;

procedure TTogglesPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 278, 166, 254, 116);
  AddEnabledOption(Group, 10, 22);
  AddOption(Group, 'Marks on the ri&ght', 10, 46, False, @MarksChanged);
end;

procedure TTogglesPage.SelectAllChanged(Sender: TControl);
var
  Index: LongInt;
begin
  Log('select all: ' + DescribeCheck(FSelectAll.State));
  if FFollowing then
    Exit;
  { Ticked or cleared by the user: the three follow (mixed is not one
    the user picks: it goes on to unticked). }
  FFollowing := True;
  try
    if FSelectAll.State = CheckMixed then
      FSelectAll.State := CheckUnchecked;
    for Index := 0 to High(FFruit) do
      FFruit[Index].Checked := FSelectAll.State = CheckChecked;
  finally
    FFollowing := False;
  end;
end;

procedure TTogglesPage.FruitChanged(Sender: TControl);
var
  Index: LongInt;
  Ticked: LongInt;
begin
  Log(LowerCase(Sender.Text) + ': ' + DescribeCheck(TCheckBox(Sender).State));
  if FFollowing then
    Exit;
  Ticked := 0;
  for Index := 0 to High(FFruit) do
    if FFruit[Index].Checked then
      Inc(Ticked);
  FFollowing := True;
  try
    if Ticked = 0 then
      FSelectAll.State := CheckUnchecked
    else if Ticked = Length(FFruit) then
      FSelectAll.State := CheckChecked
    else
      FSelectAll.State := CheckMixed;
  finally
    FFollowing := False;
  end;
end;

procedure TTogglesPage.MarksChanged(Sender: TControl);
var
  Index: LongInt;
begin
  for Index := 0 to High(FToggles) do
    FToggles[Index].MarkOnRight := TCheckBox(Sender).Checked;
end;

end.
