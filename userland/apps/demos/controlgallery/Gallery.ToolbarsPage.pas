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
  The Toolbars and status bars page: a toolbar with every kind of tool
  button (one that stays down, a drop-down arrow beside it, the whole
  button a drop-down, a menu when held, a badge, a disabled one, a
  combo box among them); a toolbar with captions under large pictures;
  a command bar (commands that leave for an overflow menu when the bar
  is narrow, a drop-down, one kept at the right); a toolbox whose
  toolbar the user arranges (Customize shows the palette to drag items
  from); and a status bar with panels (one centred, one the program
  draws) that can show a single text instead, with or without its
  size grip.

  It prints:

    toolbar TEXT 0|1      a tool button (and whether it is down)
    tool-menu TEXT        an item of a tool button's menu
    command TEXT          a command bar command
    toolbox CHANGED       the toolbox's arrangement changed (its items)
}
unit Gallery.ToolbarsPage;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Drawing.Rectangles,
  Windowing.Messages,
  Controls.Base,
  Controls.Buttons,
  Controls.Menus,
  Controls.ToolBar,
  Controls.CommandBar,
  Controls.CustomToolBars,
  Controls.ToolbarPalette,
  Controls.StatusBar,
  Gallery.PageBase;

type
  TToolbarsPage = class(TGalleryPage)
  private
    FMenu: TMenuItem;
    FToolbox: TToolbox;
    FToolboxBar: TCustomToolBar;
    FPalette: TToolbarPalette;
    FCustomizeButton: TButton;
    FStatus: TStatusBar;
    procedure BuildToolBar;
    procedure BuildLargeToolBar;
    procedure BuildCommandBar;
    procedure BuildToolbox;
    procedure BuildStatusBar;
    procedure BuildOptions;
    function Icon(const Name: string): LongInt;
    procedure ToolClicked(Sender: TControl);
    procedure ToolMenuChosen(Item: TMenuItem);
    procedure CommandClicked(Sender: TControl);
    procedure CommandMenuOpening(Sender: TCommandButton; Menu: TMenuItem);
    function CreateToolboxItem(Toolbar: TCustomToolBar; const Id: string): TControl;
    procedure ToolboxChanged(Sender: TControl);
    procedure CustomizeClicked(Sender: TControl);
    procedure PaletteDone(Sender: TControl);
    procedure DrawStatusPanel(Sender: TStatusBar; var Canvas: TCanvas; Index: LongInt; const Box: TRectangle);
    procedure SimpleTextChanged(Sender: TControl);
    procedure SizeGripChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.Panels,
  Controls.Toggles,
  Controls.ComboBox,
  Controls.IconTheme;

const
  MessageEndCustomize = MessageUser + 1;
  ToolboxItems: array[0..4] of string = ('new', 'open', 'save', 'print', 'find');
  ToolboxCaptions: array[0..4] of string = ('New', 'Open', 'Save', 'Print', 'Find');
  ToolboxIcons: array[0..4] of string = ('action-new', 'action-open', 'action-save', 'action-print', 'action-find');

procedure TToolbarsPage.Build;
begin
  FMenu := TMenuItem.Create('');
  FMenu.Add('&First', @ToolMenuChosen);
  FMenu.Add('&Second', @ToolMenuChosen);
  FMenu.Add('&Third', @ToolMenuChosen);
  BuildToolBar;
  BuildLargeToolBar;
  BuildCommandBar;
  BuildToolbox;
  BuildStatusBar;
  BuildOptions;
end;

destructor TToolbarsPage.Destroy;
begin
  FMenu.Free;
  inherited Destroy;
end;

function TToolbarsPage.Icon(const Name: string): LongInt;
begin
  Result := AddThemeIcon(Context.Images, Name);
end;

procedure TToolbarsPage.BuildToolBar;
var
  Bar: TToolBar;
  Button: TToolButton;
  Zoom: TComboBox;
begin
  Bar := TToolBar.Create(Self);
  { Placed on the page, not docked along its top as a window's are. }
  Bar.Align := AlignNone;
  Bar.SetBounds(PageMargin, PageMargin, 524, 28);
  Bar.Images := Context.Images;
  Button := Bar.AddImageButton(Icon('action-bold'), 'Bold', 'Stays down until clicked again', 62, @ToolClicked);
  Button.IsToggle := True;
  Bar.AddSeparator;
  Button := Bar.AddImageButton(Icon('action-undo'), 'Undo', 'A drop-down arrow beside the button', 76,
    @ToolClicked);
  Button.DropDownKind := DropDownArrow;
  Button.DropDownMenu := FMenu;
  Button := Bar.AddImageButton(Icon('action-view'), 'View', 'The whole button opens a menu', 70, @ToolClicked);
  Button.DropDownKind := DropDownWhole;
  Button.DropDownMenu := FMenu;
  Button := Bar.AddImageButton(Icon('action-back'), 'Back', 'Hold it down for a menu', 62, @ToolClicked);
  Button.DropDownKind := DropDownOnHold;
  Button.DropDownMenu := FMenu;
  Button := Bar.AddImageButton(Icon('status-notification'), '', 'A badge on the picture', 28, @ToolClicked);
  Button.BadgeText := '3';
  Button := Bar.AddImageButton(Icon('action-delete'), 'Off', 'Disabled', 54, @ToolClicked);
  Button.Enabled := False;
  Bar.AddSeparator;
  Zoom := TComboBox.Create(Bar);
  Zoom.Items.Add('100%');
  Zoom.Items.Add('200%');
  Zoom.ItemIndex := 0;
  Bar.AddControl(Zoom, 70);
  AddToEnabled(Bar);
end;

procedure TToolbarsPage.BuildLargeToolBar;
var
  Bar: TToolBar;
  Button: TToolButton;
  Index: LongInt;
const
  Captions: array[0..3] of string = ('Play', 'Pause', 'Stop', 'Share');
  Icons: array[0..3] of string = ('action-play', 'action-pause', 'action-stop', 'action-share');
begin
  Bar := TToolBar.Create(Self);
  Bar.Align := AlignNone;
  Bar.SetBounds(PageMargin, 40, 300, 52);
  Bar.Images := Context.Images;
  for Index := 0 to High(Captions) do
  begin
    Button := Bar.AddImageButton(Icon(Icons[Index]), Captions[Index], '', 60, @ToolClicked);
    Button.CaptionBelow := True;
    Button.IconSize := 24;
  end;
  AddToEnabled(Bar);
end;

procedure TToolbarsPage.BuildCommandBar;
var
  Bar: TCommandBar;
begin
  AddCaption(Self, 'A command bar (narrower: an overflow menu):', PageMargin, 98, 330);
  Bar := TCommandBar.Create(Self);
  Bar.Align := AlignNone;
  Bar.SetBounds(PageMargin, 116, 340, 32);
  Bar.Images := Context.Images;
  Bar.AddCommand('New', Icon('action-new'), 'A new document', @CommandClicked);
  Bar.AddDropDown('Sort', Icon('action-sort'), 'Sort by', @CommandMenuOpening);
  Bar.AddSeparator;
  Bar.AddCommand('Copy', Icon('action-copy'), 'Copy', @CommandClicked);
  Bar.AddCommand('Paste', Icon('action-paste'), 'Paste', @CommandClicked);
  Bar.AddCommand('Rename', Icon('action-rename'), 'Rename', @CommandClicked);
  Bar.AddCommand('Delete', Icon('action-delete'), 'Delete', @CommandClicked);
  Bar.AddCommand('Details', Icon('action-details-pane'), 'Details pane', @CommandClicked, False).AlignRight := True;
  AddToEnabled(Bar);
end;

procedure TToolbarsPage.BuildToolbox;
var
  Index: LongInt;
begin
  AddCaption(Self, 'A toolbox the user arranges:', PageMargin, 154, 300);
  FToolbox := TToolbox.Create(Self);
  FToolbox.Align := AlignNone;
  FToolbox.SetBounds(PageMargin, 172, 420, 32);
  FToolbox.Images := Context.Images;
  for Index := 0 to High(ToolboxItems) do
    FToolbox.DefineItem(ToolboxItems[Index], ToolboxCaptions[Index], Icon(ToolboxIcons[Index]));
  FToolbox.OnCreateItem := @CreateToolboxItem;
  FToolbox.OnChanged := @ToolboxChanged;
  FToolboxBar := FToolbox.AddToolbar('demo', 'new,open,separator,save,spring');
  { A toolbar starts empty (a program puts back what the user kept). }
  FToolboxBar.SetItems(FToolboxBar.DefaultItems);
  FCustomizeButton := AddCommand(Self, 'C&ustomize...', 436, 172, 96, @CustomizeClicked);
  AddToEnabled(FCustomizeButton);
end;

procedure TToolbarsPage.BuildStatusBar;
begin
  FStatus := TStatusBar.Create(Self);
  FStatus.Align := AlignNone;
  FStatus.SetBounds(PageMargin, 214, 524, 24);
  FStatus.SetPanels([170, 100, 120, 0]);
  { OnDrawPanel draws only the meter: the other panels keep their text. }
  FStatus.PanelOwnerDrawn[0] := False;
  FStatus.PanelOwnerDrawn[1] := False;
  FStatus.PanelOwnerDrawn[3] := False;
  FStatus.PanelText[0] := 'A status bar''s panels';
  FStatus.PanelText[1] := 'Centred';
  FStatus.PanelAlignment[1] := AlignTextCenter;
  FStatus.PanelOwnerDrawn[2] := True;
  FStatus.PanelText[3] := 'The rest';
  FStatus.SimpleText := 'One text across the whole bar';
  FStatus.ShowsSizeGrip := False;
  FStatus.OnDrawPanel := @DrawStatusPanel;
  AddToEnabled(FStatus);
end;

procedure TToolbarsPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 352, 40, 180, 108);
  AddEnabledOption(Group, 10, 22);
  AddOption(Group, '&One text', 10, 46, False, @SimpleTextChanged).Hint := 'The status bar shows one text';
  AddOption(Group, 'Si&ze grip', 10, 70, False, @SizeGripChanged);
end;

procedure TToolbarsPage.ToolClicked(Sender: TControl);
begin
  Log('toolbar ' + Sender.Text + ' ' + IntToStr(Ord(TToolButton(Sender).Down)));
end;

procedure TToolbarsPage.ToolMenuChosen(Item: TMenuItem);
begin
  Log('tool-menu ' + Item.Caption);
end;

procedure TToolbarsPage.CommandClicked(Sender: TControl);
begin
  Log('command ' + TCommandButton(Sender).Caption);
end;

procedure TToolbarsPage.CommandMenuOpening(Sender: TCommandButton; Menu: TMenuItem);
begin
  Menu.Clear;
  Menu.Add('By &name', @ToolMenuChosen);
  Menu.Add('By &date', @ToolMenuChosen);
  Menu.Add('By &size', @ToolMenuChosen);
end;

function TToolbarsPage.CreateToolboxItem(Toolbar: TCustomToolBar; const Id: string): TControl;
var
  Button: TToolButton;
  Definition: TToolbarItemDefinition;
begin
  Result := nil;
  Definition := FToolbox.Definition(Id);
  if Definition = nil then
    Exit;
  Button := TToolButton.Create(Toolbar);
  Button.Images := Context.Images;
  Button.ImageIndex := Definition.ImageIndex;
  Button.Text := Definition.Caption;
  Button.AutoSize := True;
  Button.OnClick := @ToolClicked;
  Result := Button;
end;

procedure TToolbarsPage.ToolboxChanged(Sender: TControl);
begin
  Log('toolbox ' + FToolboxBar.Items);
end;

procedure TToolbarsPage.CustomizeClicked(Sender: TControl);
begin
  if FPalette <> nil then
    Exit;
  FToolbox.BeginCustomize;
  FPalette := TToolbarPalette.CreateFor(Self, FToolbox);
  FPalette.SetBounds(PageMargin, 246, 524, 160);
  FPalette.OnDone := @PaletteDone;
  FCustomizeButton.Enabled := False;
  ScrollControlIntoView(FPalette);
end;

procedure TToolbarsPage.PaletteDone(Sender: TControl);
begin
  { The palette's own button: it goes once the click is over. }
  PostMessage(Self, MessageEndCustomize);
end;

procedure TToolbarsPage.ReceiveMessage(var Message: TPostedMessage);
begin
  if Message.Code <> MessageEndCustomize then
  begin
    inherited ReceiveMessage(Message);
    Exit;
  end;
  if FPalette = nil then
    Exit;
  FToolbox.EndCustomize;
  FreeAndNil(FPalette);
  FCustomizeButton.Enabled := True;
end;

{ A meter: how full a pretend disk is. }
procedure TToolbarsPage.DrawStatusPanel(Sender: TStatusBar; var Canvas: TCanvas; Index: LongInt;
  const Box: TRectangle);
var
  Meter: TRectangle;
begin
  Meter := InflateRectangle(Box, -Scaled(4));
  FillRectangle(Canvas, Meter, Theme.Field);
  Meter.Right := Meter.Left + RectangleWidth(Meter) * 7 div 10;
  FillRectangle(Canvas, Meter, Theme.Selection);
end;

procedure TToolbarsPage.SimpleTextChanged(Sender: TControl);
begin
  FStatus.ShowsSimpleText := TCheckBox(Sender).Checked;
end;

procedure TToolbarsPage.SizeGripChanged(Sender: TControl);
begin
  FStatus.ShowsSizeGrip := TCheckBox(Sender).Checked;
end;

end.
