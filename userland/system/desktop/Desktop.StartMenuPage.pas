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
  The Start Menu page of the taskbar's properties: the menu's style
  (the two-column menu or the classic one), the power button's action,
  privacy (store and show recently opened programs; recently opened
  items) and Customize... (Desktop.StartMenuCustomize). Keep writes the
  options to the user's settings (Desktop.StartMenuSettings).

  Its controls' places are "properties-start-NAME" (style, power,
  recent-programs, recent-items, start-customize).
}
unit Desktop.StartMenuPage;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Controls.Base,
  Controls.Toggles,
  Controls.Buttons,
  Controls.ComboBox,
  Desktop.StartMenuOptions;

type
  TStartMenuPage = class
  private
    FOwner: TWindow;
    FOptions: TStartMenuOptions;
    FStyle: TComboBox;
    FPower: TComboBox;
    FRecentPrograms: TCheckBox;
    FRecentItems: TCheckBox;
    FCustomize: TButton;
    procedure CustomizeClicked(Sender: TControl);
  public
    { Its controls on Page, Width wide (logical units), in Owner. }
    constructor Create(Page: TControl; Width: LongInt; Owner: TWindow);
    procedure Load;
    procedure Keep;
    procedure TellPlaces;
  end;

implementation

uses
  Windowing.Connection,
  Controls.Labels,
  Desktop.Report,
  Desktop.StartMenuSettings,
  Desktop.StartMenuCustomize;

const
  { Logical units. }
  Margin = 12;
  RowHeight = 28;
  LabelWidth = 180;

  StyleCaptions: array[TStartMenuStyle] of string = ('Two columns, with search', 'Classic Start menu');

function AddLabel(Page: TControl; const Text: string; Left, Top, Width, Height: LongInt): TLabel;
begin
  Result := TLabel.Create(Page);
  Result.Text := Text;
  Result.WordWrap := Height > 24;
  Result.SetBounds(Left, Top, Width, Height);
end;

constructor TStartMenuPage.Create(Page: TControl; Width: LongInt; Owner: TWindow);
var
  Top: LongInt;
  Style: TStartMenuStyle;
  Action: TPowerAction;
  Content: LongInt;
begin
  inherited Create;
  FOwner := Owner;
  Content := Width - 2 * Margin;
  Top := Margin;
  AddLabel(Page, 'To customize how links, icons, and menus look and behave in the Start menu, click Customize.',
    Margin, Top, Content - 120, 40);
  FCustomize := TButton.Create(Page);
  FCustomize.Text := '&Customize...';
  FCustomize.SetBounds(Width - Margin - 110, Top + 6, 110, 26);
  FCustomize.OnClick := @CustomizeClicked;
  Inc(Top, 52);
  AddLabel(Page, 'Start menu st&yle:', Margin, Top + 4, LabelWidth, 20);
  FStyle := TComboBox.Create(Page);
  for Style := Low(TStartMenuStyle) to High(TStartMenuStyle) do
    FStyle.Items.Add(StyleCaptions[Style]);
  FStyle.SetBounds(Margin + LabelWidth, Top, Content - LabelWidth, 24);
  Inc(Top, RowHeight + 6);
  AddLabel(Page, '&Power button action:', Margin, Top + 4, LabelWidth, 20);
  FPower := TComboBox.Create(Page);
  for Action := Low(TPowerAction) to High(TPowerAction) do
    FPower.Items.Add(PowerActionCaptions[Action]);
  FPower.SetBounds(Margin + LabelWidth, Top, Content - LabelWidth, 24);
  Inc(Top, RowHeight + 14);
  AddLabel(Page, 'Privacy', Margin, Top, Content, 20);
  Inc(Top, 24);
  FRecentPrograms := TCheckBox.Create(Page);
  FRecentPrograms.Text := 'Store and display recently opened p&rograms in the Start menu';
  FRecentPrograms.SetBounds(Margin, Top, Content, 22);
  Inc(Top, RowHeight);
  FRecentItems := TCheckBox.Create(Page);
  FRecentItems.Text := 'Store and display recently opened i&tems in the Start menu and the taskbar';
  FRecentItems.SetBounds(Margin, Top, Content, 22);
end;

procedure TStartMenuPage.Load;
begin
  FOptions := ReadStartMenuOptions;
  FStyle.ItemIndex := Ord(FOptions.Style);
  FPower.ItemIndex := Ord(FOptions.PowerAction);
  FRecentPrograms.Checked := FOptions.StoreRecentPrograms;
  FRecentItems.Checked := FOptions.StoreRecentItems;
end;

procedure TStartMenuPage.Keep;
begin
  if FStyle.ItemIndex >= 0 then
    FOptions.Style := TStartMenuStyle(FStyle.ItemIndex);
  if FPower.ItemIndex >= 0 then
    FOptions.PowerAction := TPowerAction(FPower.ItemIndex);
  FOptions.StoreRecentPrograms := FRecentPrograms.Checked;
  FOptions.StoreRecentItems := FRecentItems.Checked;
  WriteStartMenuOptions(FOptions);
end;

procedure TStartMenuPage.CustomizeClicked(Sender: TControl);
begin
  CustomizeStartMenu(FOptions, FOwner);
end;

procedure TStartMenuPage.TellPlaces;

  procedure Tell(const Name: string; Control: TControl);
  begin
    SayPlace('properties-start-' + Name, FOwner, Control.PixelBounds.Left + Scaled(8),
      (Control.PixelBounds.Top + Control.PixelBounds.Bottom) div 2);
  end;

begin
  Tell('style', FStyle);
  Tell('power', FPower);
  Tell('recent-programs', FRecentPrograms);
  Tell('recent-items', FRecentItems);
  Tell('customize', FCustomize);
end;

end.
