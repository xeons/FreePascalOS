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
  The Buttons page: push buttons (plain, drawn as the default, a
  toggle that stays down, disabled, with a picture before or above the
  text), a group box with a golden header band holding a flat button, a
  split button and a drop-down button (both open a small menu), a
  disclosure button that shows more, and spin buttons stepping a
  number. The options make the push buttons flat, move the picture
  round the text and enable or disable them all.

  It prints, besides the watched buttons' clicks:

    looks TEXT            an item of the split or drop-down button's
                          menu was chosen
    looks clicked TEXT    the flat or split button was clicked
    spin N                the spin buttons stepped the number to N
    place NAME X Y        split-arrow (the split button's arrow) and
                          split-menu-2 (the second item of the menu it
                          opens)
}
unit Gallery.ButtonsPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Labels,
  Controls.Panels,
  Controls.Buttons,
  Controls.Toggles,
  Controls.ComboBox,
  Controls.Menus,
  Controls.SpinButtons,
  Controls.DisclosureButton,
  Gallery.PageBase;

type
  TButtonsPage = class(TGalleryPage)
  private
    FMenu: TMenuItem;
    FPushButtons: array of TButton;
    FPictureButton: TButton;
    FSplitButton: TButton;
    FDisclosure: TDisclosureButton;
    FDetails: TLabel;
    FSpinValue: LongInt;
    FSpinLabel: TLabel;
    FLayoutBox: TComboBox;
    procedure BuildPushButtons;
    procedure BuildLooks;
    procedure BuildOthers;
    procedure BuildOptions;
    function AddPushButton(AParent: TControl; const Caption: string; Left, Top, Width, Height: LongInt): TButton;
    procedure ItemChosen(Item: TMenuItem);
    procedure LooksClicked(Sender: TControl);
    procedure DisclosureChanged(Sender: TControl);
    procedure Stepped(Sender: TControl; Steps: LongInt);
    procedure FlatChanged(Sender: TControl);
    procedure LayoutChosen(Sender: TControl);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Windowing.Theme,
  Controls.IconTheme,
  Gallery.Artwork;

procedure TButtonsPage.Build;
begin
  FMenu := TMenuItem.Create('');
  FMenu.Add('First choice', nil, '');
  FMenu.Add('Second choice', nil, 'Ctrl+2');
  FMenu.AddSeparator;
  FMenu.Add('Disabled choice').Enabled := False;
  BuildPushButtons;
  BuildLooks;
  BuildOthers;
  BuildOptions;
end;

destructor TButtonsPage.Destroy;
begin
  inherited Destroy;
  FMenu.Free;
end;

function TButtonsPage.AddPushButton(AParent: TControl; const Caption: string; Left, Top, Width,
  Height: LongInt): TButton;
begin
  Result := TButton.Create(AParent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, Width, Height);
  AddSubject(Result, LowerCase(StringReplace(Caption, '&', '', [])) + ' button');
  SetLength(FPushButtons, Length(FPushButtons) + 1);
  FPushButtons[High(FPushButtons)] := Result;
end;

procedure TButtonsPage.BuildPushButtons;
var
  Group: TGroupBox;
  Button: TButton;
begin
  Group := AddSection('Push buttons', PageMargin, PageMargin, 262, 124);
  Button := AddPushButton(Group, 'Push', 10, 24, 110, 25);
  Button.Hint := 'A plain push button';
  Button := AddPushButton(Group, 'Default', 132, 24, 110, 25);
  Button.IsDefault := True;
  Button.Hint := 'Drawn as a window''s default button'#10'(the one Enter presses)';
  Button := AddPushButton(Group, 'Toggle', 10, 56, 110, 25);
  Button.StaysDown := True;
  Button.Hint := 'Stays down when clicked, comes up when clicked again';
  Button := AddPushButton(Group, 'Disabled', 132, 56, 110, 25);
  Button.Enabled := False;
  FPictureButton := AddPushButton(Group, 'Play', 10, 88, 110, 26);
  FPictureButton.Images := Context.Images;
  FPictureButton.ImageIndex := PlayPicture;
  FPictureButton.Hint := 'A button with a picture beside its text';
  Button := AddPushButton(Group, 'Open', 132, 88, 110, 26);
  Button.Images := Context.Images;
  Button.ImageIndex := AddThemeIcon(Context.Images, 'action-open');
  Button.PictureLayout := PictureAfterText;
  Button.Hint := 'The picture after the text';
end;

{ A group box with a header band (in themes that show bands): a flat
  button, a split button and a drop-down button. }
procedure TButtonsPage.BuildLooks;
var
  Group: TGroupBox;
  Button: TButton;
begin
  Group := AddSection('Split and drop-down buttons', 278, PageMargin, 254, 124);
  Group.HeaderStyle := GroupHeaderBand;
  Button := TButton.Create(Group);
  Button.Text := 'Flat';
  Button.Flat := True;
  Button.Hint := 'A flat button: only its text until the pointer is over it';
  Button.OnClick := @LooksClicked;
  Button.SetBounds(10, 32, 70, 25);
  AddToEnabled(Button);
  WatchFocus(Button, 'flat button');
  FSplitButton := TButton.Create(Group);
  FSplitButton.Text := 'Split';
  FSplitButton.Kind := ButtonSplit;
  FSplitButton.DropDownMenu := FMenu;
  FSplitButton.OnDropDownChoose := @ItemChosen;
  FSplitButton.OnClick := @LooksClicked;
  FSplitButton.Hint := 'A split button: the text does one thing, the arrow opens a menu';
  FSplitButton.SetBounds(88, 32, 80, 25);
  AddToEnabled(FSplitButton);
  WatchFocus(FSplitButton, 'split button');
  Button := TButton.Create(Group);
  Button.Text := 'Menu';
  Button.Kind := ButtonDropDown;
  Button.DropDownMenu := FMenu;
  Button.OnDropDownChoose := @ItemChosen;
  Button.Hint := 'A drop-down button: the whole button opens its menu';
  Button.SetBounds(176, 32, 68, 25);
  AddToEnabled(Button);
  WatchFocus(Button, 'menu button');
  Button := TButton.Create(Group);
  Button.Text := 'Disabled';
  Button.Kind := ButtonSplit;
  Button.DropDownMenu := FMenu;
  Button.Enabled := False;
  Button.SetBounds(10, 66, 90, 25);
  Button := TButton.Create(Group);
  Button.Text := 'Flat, disabled';
  Button.Flat := True;
  Button.Enabled := False;
  Button.SetBounds(110, 66, 110, 25);
end;

{ A picture above its text, a disclosure button and spin buttons. }
procedure TButtonsPage.BuildOthers;
var
  Group: TGroupBox;
  Button: TButton;
  Spin: TSpinButtons;
begin
  Group := AddSection('More buttons', PageMargin, 140, 262, 132);
  Button := TButton.Create(Group);
  Button.Text := 'Zoom';
  Button.Images := Context.Images;
  Button.ImageIndex := ZoomPicture;
  Button.PictureSize := 24;
  Button.PictureLayout := PictureAboveText;
  Button.Hint := 'The picture above the text';
  Button.SetBounds(10, 24, 72, 56);
  AddSubject(Button, 'zoom button');
  FDisclosure := TDisclosureButton.Create(Group);
  FDisclosure.CollapsedText := 'More details';
  FDisclosure.ExpandedText := 'Fewer details';
  FDisclosure.SetBounds(96, 24, 150, 22);
  FDisclosure.OnChange := @DisclosureChanged;
  AddSubject(FDisclosure, 'disclosure button');
  FDetails := AddNote(Group, 'The details a disclosure button shows.', 112, 48, 140, 32);
  FDetails.Visible := False;
  AddCaption(Group, 'Spin buttons:', 10, 94, 90);
  Spin := TSpinButtons.Create(Group);
  Spin.SetBounds(100, 90, 18, 24);
  Spin.OnStep := @Stepped;
  Spin.Hint := 'Spin buttons: a step up or down';
  AddToEnabled(Spin);
  WatchFocus(Spin, 'spin buttons');
  FSpinLabel := AddCaption(Group, '0', 126, 94, 60);
end;

procedure TButtonsPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 278, 140, 254, 132);
  AddEnabledOption(Group, 10, 22);
  AddOption(Group, '&Flat push buttons', 10, 46, False, @FlatChanged);
  AddCaption(Group, 'Pi&cture:', 10, 76, 60);
  FLayoutBox := TComboBox.Create(Group);
  FLayoutBox.SetBounds(74, 73, 160, 22);
  FLayoutBox.Items.Add('Before the text');
  FLayoutBox.Items.Add('After the text');
  FLayoutBox.Items.Add('Above the text');
  FLayoutBox.Items.Add('Below the text');
  FLayoutBox.ItemIndex := 0;
  FLayoutBox.OnChange := @LayoutChosen;
  FLayoutBox.Hint := 'Where the Play button''s picture is';
end;

procedure TButtonsPage.ItemChosen(Item: TMenuItem);
begin
  Log('looks ' + Item.Text);
end;

procedure TButtonsPage.LooksClicked(Sender: TControl);
begin
  Log('looks clicked ' + Sender.Text);
end;

procedure TButtonsPage.DisclosureChanged(Sender: TControl);
begin
  FDetails.Visible := FDisclosure.Expanded;
  Log('disclosure button: ' + BoolToStr(FDisclosure.Expanded, 'expanded', 'collapsed'));
end;

procedure TButtonsPage.Stepped(Sender: TControl; Steps: LongInt);
begin
  Inc(FSpinValue, Steps);
  FSpinLabel.Text := IntToStr(FSpinValue);
  Log('spin ' + IntToStr(FSpinValue));
end;

procedure TButtonsPage.FlatChanged(Sender: TControl);
var
  Index: LongInt;
begin
  for Index := 0 to High(FPushButtons) do
    FPushButtons[Index].Flat := TCheckBox(Sender).Checked;
end;

procedure TButtonsPage.LayoutChosen(Sender: TControl);
begin
  if FLayoutBox.ItemIndex >= 0 then
  begin
    FPictureButton.PictureLayout := TPictureLayout(FLayoutBox.ItemIndex);
    if FPictureButton.PictureLayout in [PictureAboveText, PictureBelowText] then
      FPictureButton.SetBounds(10, 88, 110, 30)
    else
      FPictureButton.SetBounds(10, 88, 110, 26);
    Log('play button: picture ' + LowerCase(FLayoutBox.Items[FLayoutBox.ItemIndex]));
  end;
end;

procedure TButtonsPage.TellPlaces;
begin
  { The split button's arrow, and the second item of the menu it opens
    (below the button: its edge and padding in, items a menu line high). }
  TellPlace('split-arrow', FSplitButton, RectangleWidth(FSplitButton.PixelBounds) - Scaled(8),
    RectangleHeight(FSplitButton.PixelBounds) div 2);
  TellPlace('split-menu-2', FSplitButton, Scaled(30), RectangleHeight(FSplitButton.PixelBounds) +
    Scaled(2 + Theme.MenuPadding + Theme.MenuItemHeight + Theme.MenuItemHeight div 2));
end;

end.
