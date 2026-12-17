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
  The open and save dialogs' controls and where they go: the frame the
  file dialogs (Controls.FileDialog) are built on.

    Look in: [ the place shown, in its hierarchy  v ] [<-] [^] [*] [=v]
    +--------+ +------------------------------------------------------+
    | Recent | |                                                      |
    |Desktop | |  the list: thumbnails, tiles, icons, list or details |
    |Document| |                                                      |
    |Computer| +------------------------------------------------------+
    |Network | File name:      [                         v]  [ Open   ]
    |        | Files of type:  [                         v]  [ Cancel ]
    +--------+                 [ ] Open as read-only         [ Help   ]  //

  The toolbar has Back, Up one level, Create a new folder and the View
  menu. The places bar, the read-only box, the Help button and the Open
  button's menu (Open, Open as read-only) are there when asked for
  (ShowPlacesBar, ShowReadOnlyBox, ShowHelpButton, ShowOpenMenu). The
  dialog can be resized: by its frame and by the size grip in its
  corner; the list takes the room, the fields grow with the width.

  Everything is laid out again whenever the size changes or a part is
  shown or hidden (ArrangeControls). What the controls do is the
  descendants' (Controls.FileDialogNavigation, Controls.FileDialogFiles,
  Controls.FileDialog): the frame only tells them through its virtual
  methods.
}
unit Controls.FileDialogFrame;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Labels,
  Controls.Buttons,
  Controls.Toggles,
  Controls.ComboBox,
  Controls.ListBox,
  Controls.ToolBar,
  Controls.Menus,
  Controls.ImageList,
  Controls.ItemViewLayout,
  Controls.ItemView,
  Controls.SizeGrip,
  Controls.PlacesBar,
  Controls.CommonDialogs,
  Controls.FileDialogPlaces,
  Controls.FileDialogSettings;

const
  { Logical units. }
  FileDialogWidth = 600;
  FileDialogHeight = 420;
  FileDialogMinimumWidth = 440;
  FileDialogMinimumHeight = 300;

type
  TFileDialogFrame = class(TCommonDialog)
  private
    FLookInLabel: TLabel;
    FLookInBox: TComboBox;
    FToolBar: TToolBar;
    FToolImages: TImageList;
    FBackButton: TToolButton;
    FUpButton: TToolButton;
    FNewFolderButton: TToolButton;
    FViewButton: TToolButton;
    FViewMenu: TMenuItem;
    FPlacesBar: TPlacesBar;
    FList: TItemView;
    FNameLabel: TLabel;
    FNameBox: TComboBox;
    FTypeLabel: TLabel;
    FTypeBox: TComboBox;
    FReadOnlyBox: TCheckBox;
    FHelpButton: TButton;
    FOpenMenu: TMenuItem;
    FSizeGrip: TSizeGrip;
    FLookInRows: TLookInRows;
    FView: TFileDialogView;
    FShowsPlacesBar: Boolean;
    FShowsReadOnlyBox: Boolean;
    FShowsHelpButton: Boolean;
    FShowsOpenMenu: Boolean;
    FChoosingLookIn: Boolean;
    procedure BuildTopRow;
    procedure BuildBottomRows;
    procedure LookInDrawsItem(Sender: TComboBox; var Canvas: TCanvas; Index: LongInt; const Row: TRectangle;
      State: TListItemDrawStates; InField: Boolean);
    procedure LookInChanged(Sender: TControl);
    procedure BackClicked(Sender: TControl);
    procedure UpClicked(Sender: TControl);
    procedure NewFolderClicked(Sender: TControl);
    procedure ViewMenuOpening(Sender: TControl);
    procedure ViewItemChosen(Item: TMenuItem);
    procedure HelpButtonClicked(Sender: TControl);
    procedure OpenMenuChosen(Item: TMenuItem);
    procedure PlacesBarChose(Sender: TControl; const Place: TDialogPlace);
    procedure SetShowsPlacesBar(Value: Boolean);
    procedure SetShowsReadOnlyBox(Value: Boolean);
    procedure SetShowsHelpButton(Value: Boolean);
    procedure SetShowsOpenMenu(Value: Boolean);
  protected
    procedure Resized; override;
    { Lays every control out for the client area's size now. }
    procedure ArrangeControls;
    { The "Look in" box shows Rows, Chosen the place shown. }
    procedure ShowLookInRows(const Rows: TLookInRows; Chosen: LongInt);
    { The view chosen from the View menu (or set at the start). }
    procedure ApplyView(AView: TFileDialogView); virtual;
    procedure SetBackEnabled(Value: Boolean);
    procedure SetUpEnabled(Value: Boolean);
    procedure SetNewFolderEnabled(Value: Boolean);
    { What the controls ask for (the descendants act). }
    procedure GoToPlace(const APlace: TDialogPlace); virtual; abstract;
    procedure GoBack; virtual; abstract;
    procedure GoUp; virtual; abstract;
    procedure CreateNewFolder; virtual; abstract;
    procedure HelpRequested; virtual;
    { "Open as read-only" was chosen from the Open button's menu. }
    procedure OpenAsReadOnlyChosen; virtual;
    property ToolBar: TToolBar read FToolBar;
    property ViewMenu: TMenuItem read FViewMenu;
  public
    constructor CreateFrame(const ATitle: string; Width, Height: LongInt);
    destructor Destroy; override;
    { The captions of the parts, as an open or a save dialog has them
      ("Look in:", "Save in:"...). }
    procedure SetCaptions(const LookIn, FileName, FileType, OkCaption: string);
    property LookInBox: TComboBox read FLookInBox;
    property PlacesBar: TPlacesBar read FPlacesBar;
    property FileList: TItemView read FList;
    property NameBox: TComboBox read FNameBox;
    property TypeBox: TComboBox read FTypeBox;
    property ReadOnlyBox: TCheckBox read FReadOnlyBox;
    property HelpButton: TButton read FHelpButton;
    property BackButton: TToolButton read FBackButton;
    property UpButton: TToolButton read FUpButton;
    property NewFolderButton: TToolButton read FNewFolderButton;
    property ViewButton: TToolButton read FViewButton;
    property SizeGrip: TSizeGrip read FSizeGrip;
    property View: TFileDialogView read FView;
    property ShowPlacesBar: Boolean read FShowsPlacesBar write SetShowsPlacesBar;
    property ShowReadOnlyBox: Boolean read FShowsReadOnlyBox write SetShowsReadOnlyBox;
    property ShowHelpButton: Boolean read FShowsHelpButton write SetShowsHelpButton;
    { The Open button drops a menu: Open, Open as read-only. }
    property ShowOpenMenu: Boolean read FShowsOpenMenu write SetShowsOpenMenu;
  end;

implementation

uses
  Drawing.Colors,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.Dialogs,
  Controls.IconTheme,
  Controls.OutlinedParts;

const
  RowHeight = 23;
  RowGap = 5;
  LabelWidth = 84;
  ToolButtonWidth = 26;
  ViewButtonWidth = 38;
  ToolBarWidth = 3 * ToolButtonWidth + ViewButtonWidth + 4;
  IndentWidth = 10;
  SmallIcon = 16;

constructor TFileDialogFrame.CreateFrame(const ATitle: string; Width, Height: LongInt);
begin
  inherited CreateResizableDialog(ATitle, Width, Height);
  SetSizeLimits(FileDialogMinimumWidth, FileDialogMinimumHeight, 0, 0);
  FShowsPlacesBar := True;
  FView := FileViewList;
  { In tab order: Look in, the places, the list, the name, the type, the
    read-only box, the buttons. }
  BuildTopRow;
  FPlacesBar := TPlacesBar.Create(Root);
  FPlacesBar.OnPlaceChosen := @PlacesBarChose;
  FList := TItemView.Create(Root);
  FList.Mode := ItemViewList;
  BuildBottomRows;
  FSizeGrip := TSizeGrip.Create(Root);
  FSizeGrip.MinimumWidth := FileDialogMinimumWidth;
  FSizeGrip.MinimumHeight := FileDialogMinimumHeight;
  ArrangeControls;
end;

destructor TFileDialogFrame.Destroy;
begin
  inherited Destroy;
  FViewMenu.Free;
  FOpenMenu.Free;
  FToolImages.Free;
end;

procedure TFileDialogFrame.BuildTopRow;
var
  EachView: TFileDialogView;
  Item: TMenuItem;
begin
  FLookInLabel := TLabel.Create(Root);
  FLookInLabel.Text := 'Look &in:';
  FLookInBox := TComboBox.Create(Root);
  FLookInBox.DropDownCount := 16;
  FLookInBox.OnDrawItem := @LookInDrawsItem;
  FLookInBox.OnChange := @LookInChanged;
  FToolImages := TImageList.Create(SmallIcon, SmallIcon);
  FToolBar := TToolBar.Create(Root);
  FToolBar.Align := AlignNone;
  FToolBar.Images := FToolImages;
  FBackButton := FToolBar.AddImageButton(AddThemeIcon(FToolImages, 'action-back'), '', 'Back (Alt+Left)',
    ToolButtonWidth, @BackClicked);
  FUpButton := FToolBar.AddImageButton(AddThemeIcon(FToolImages, 'action-up'), '', 'Up one level (Alt+Up)',
    ToolButtonWidth, @UpClicked);
  FNewFolderButton := FToolBar.AddImageButton(AddThemeIcon(FToolImages, 'action-new-folder'), '',
    'Create a new folder', ToolButtonWidth, @NewFolderClicked);
  FViewMenu := TMenuItem.Create('View');
  for EachView := Low(TFileDialogView) to High(TFileDialogView) do
  begin
    Item := FViewMenu.Add(FileDialogViewCaptions[EachView], @ViewItemChosen);
    Item.Tag := Ord(EachView);
    Item.CheckMark := MenuCheckDot;
  end;
  FViewButton := FToolBar.AddImageButton(AddThemeIcon(FToolImages, 'action-view'), '', 'View menu', ViewButtonWidth);
  FViewButton.DropDownKind := DropDownWhole;
  FViewButton.DropDownMenu := FViewMenu;
  FViewButton.OnDropDown := @ViewMenuOpening;
end;

procedure TFileDialogFrame.BuildBottomRows;
var
  Item: TMenuItem;
begin
  FNameLabel := TLabel.Create(Root);
  FNameLabel.Text := 'File &name:';
  FNameBox := TComboBox.Create(Root);
  FNameBox.Editable := True;
  FTypeLabel := TLabel.Create(Root);
  FTypeLabel.Text := 'Files of &type:';
  FTypeBox := TComboBox.Create(Root);
  FReadOnlyBox := TCheckBox.Create(Root);
  FReadOnlyBox.Text := 'Open as &read-only';
  FReadOnlyBox.Visible := False;
  AddOkAndCancel(FileDialogWidth, FileDialogHeight);
  OkButton.Anchors := [];
  CancelButton.Anchors := [];
  FHelpButton := TButton.Create(Root);
  FHelpButton.Text := '&Help';
  FHelpButton.OnClick := @HelpButtonClicked;
  FHelpButton.Visible := False;
  FOpenMenu := TMenuItem.Create('Open');
  Item := FOpenMenu.Add('&Open', @OpenMenuChosen);
  Item.Tag := 0;
  Item.IsDefault := True;
  Item := FOpenMenu.Add('Open as &read-only', @OpenMenuChosen);
  Item.Tag := 1;
end;

procedure TFileDialogFrame.ArrangeControls;
var
  Width: LongInt;
  Height: LongInt;
  ContentLeft: LongInt;
  FieldLeft: LongInt;
  FieldWidth: LongInt;
  ButtonLeft: LongInt;
  Bottom: LongInt;
  ThirdTop: LongInt;
  TypeTop: LongInt;
  NameTop: LongInt;
  ListTop: LongInt;
  HasThirdRow: Boolean;
begin
  Width := ClientWidth;
  Height := ClientHeight;
  if (Width <= 0) or (Height <= 0) then
    Exit;
  { The top row: Look in, its box, the toolbar at the right. }
  FLookInLabel.SetBounds(DialogMargin, DialogMargin, LabelWidth, RowHeight);
  FToolBar.SetBounds(Width - DialogMargin - ToolBarWidth, DialogMargin - 1, ToolBarWidth, RowHeight + 2);
  FLookInBox.SetBounds(DialogMargin + LabelWidth, DialogMargin, Width - 2 * DialogMargin - LabelWidth - ToolBarWidth -
    RowGap, RowHeight);
  ListTop := DialogMargin + RowHeight + RowGap + 2;
  { The places bar down the left. }
  FPlacesBar.Visible := FShowsPlacesBar;
  if FShowsPlacesBar then
  begin
    FPlacesBar.SetBounds(DialogMargin, ListTop, PlacesBarWidth, Height - DialogMargin - ListTop);
    ContentLeft := DialogMargin + PlacesBarWidth + RowGap + 1;
  end
  else
    ContentLeft := DialogMargin;
  { The rows at the bottom, from the bottom up. }
  HasThirdRow := FShowsReadOnlyBox or FShowsHelpButton;
  Bottom := Height - DialogMargin;
  ThirdTop := Bottom - DialogButtonHeight;
  if HasThirdRow then
    Bottom := ThirdTop - RowGap + 1;
  TypeTop := Bottom - DialogButtonHeight;
  NameTop := TypeTop - RowGap - DialogButtonHeight;
  ButtonLeft := Width - DialogMargin - DialogButtonWidth;
  FieldLeft := ContentLeft + LabelWidth + 10;
  FieldWidth := ButtonLeft - DialogButtonGap - 4 - FieldLeft;
  FList.SetBounds(ContentLeft, ListTop, Width - DialogMargin - ContentLeft, NameTop - RowGap - 2 - ListTop);
  FNameLabel.SetBounds(ContentLeft, NameTop, LabelWidth + 10, DialogButtonHeight);
  FNameBox.SetBounds(FieldLeft, NameTop, FieldWidth, DialogButtonHeight);
  FTypeLabel.SetBounds(ContentLeft, TypeTop, LabelWidth + 10, DialogButtonHeight);
  FTypeBox.SetBounds(FieldLeft, TypeTop, FieldWidth, DialogButtonHeight);
  FReadOnlyBox.Visible := FShowsReadOnlyBox;
  FReadOnlyBox.SetBounds(FieldLeft, ThirdTop, FieldWidth, DialogButtonHeight);
  OkButton.SetBounds(ButtonLeft, NameTop, DialogButtonWidth, DialogButtonHeight);
  CancelButton.SetBounds(ButtonLeft, TypeTop, DialogButtonWidth, DialogButtonHeight);
  FHelpButton.Visible := FShowsHelpButton;
  FHelpButton.SetBounds(ButtonLeft, ThirdTop, DialogButtonWidth, DialogButtonHeight);
  FSizeGrip.SetBounds(Width - SizeGripSize, Height - SizeGripSize, SizeGripSize, SizeGripSize);
  FSizeGrip.BringToFront;
end;

procedure TFileDialogFrame.Resized;
begin
  inherited Resized;
  if FSizeGrip <> nil then
    ArrangeControls;
end;

procedure TFileDialogFrame.SetCaptions(const LookIn, FileName, FileType, OkCaption: string);
begin
  FLookInLabel.Text := LookIn;
  FNameLabel.Text := FileName;
  FTypeLabel.Text := FileType;
  OkButton.Text := OkCaption;
  FOpenMenu[0].Text := OkCaption;
end;

procedure TFileDialogFrame.ShowLookInRows(const Rows: TLookInRows; Chosen: LongInt);
var
  Index: LongInt;
begin
  FChoosingLookIn := True;
  try
    FLookInRows := Rows;
    FLookInBox.Items.BeginUpdate;
    FLookInBox.Items.Clear;
    for Index := 0 to High(Rows) do
      FLookInBox.Items.Add(Rows[Index].Caption);
    FLookInBox.Items.EndUpdate;
    FLookInBox.ItemIndex := Chosen;
  finally
    FChoosingLookIn := False;
  end;
end;

{ A row of the Look in box: its icon, indented by its level (not in the
  field, which shows the place alone), and its caption. }
procedure TFileDialogFrame.LookInDrawsItem(Sender: TComboBox; var Canvas: TCanvas; Index: LongInt;
  const Row: TRectangle; State: TListItemDrawStates; InField: Boolean);
var
  Left: LongInt;
  TextBox: TRectangle;
  TextColor: TColor;
begin
  if (Index < 0) or (Index > High(FLookInRows)) then
    Exit;
  TextColor := Sender.FieldTextColor;
  if ItemDrawSelected in State then
  begin
    DrawItemSelection(Canvas, Row);
    TextColor := SelectedItemTextColor;
  end;
  Left := Row.Left + Scaled(4);
  if not InField then
    Left := Left + Scaled(FLookInRows[Index].Indent * IndentWidth);
  DrawThemeIconAt(Canvas, FLookInRows[Index].IconName, Left, Row.Top + (RectangleHeight(Row) - Scaled(SmallIcon)) div 2,
    SmallIcon);
  TextBox := Row;
  TextBox.Left := Left + Scaled(SmallIcon + 5);
  DrawTextInBox(Canvas, Sender.ControlFace, FLookInRows[Index].Caption, TextBox, AlignTextLeft, TextColor);
  if ItemDrawFocused in State then
    DrawItemFocus(Canvas, Row, TextColor);
end;

procedure TFileDialogFrame.LookInChanged(Sender: TControl);
begin
  if FChoosingLookIn or (FLookInBox.ItemIndex < 0) or (FLookInBox.ItemIndex > High(FLookInRows)) then
    Exit;
  GoToPlace(FLookInRows[FLookInBox.ItemIndex].Place);
end;

procedure TFileDialogFrame.PlacesBarChose(Sender: TControl; const Place: TDialogPlace);
begin
  GoToPlace(Place);
end;

procedure TFileDialogFrame.BackClicked(Sender: TControl);
begin
  GoBack;
end;

procedure TFileDialogFrame.UpClicked(Sender: TControl);
begin
  GoUp;
end;

procedure TFileDialogFrame.NewFolderClicked(Sender: TControl);
begin
  CreateNewFolder;
end;

procedure TFileDialogFrame.ViewMenuOpening(Sender: TControl);
var
  Index: LongInt;
begin
  for Index := 0 to FViewMenu.Count - 1 do
    FViewMenu[Index].Checked := FViewMenu[Index].Tag = Ord(FView);
end;

procedure TFileDialogFrame.ViewItemChosen(Item: TMenuItem);
begin
  ApplyView(TFileDialogView(Item.Tag));
end;

procedure TFileDialogFrame.ApplyView(AView: TFileDialogView);
begin
  FView := AView;
  case AView of
    FileViewThumbnails: FList.Mode := ItemViewLargeIcons;
    FileViewTiles: FList.Mode := ItemViewTiles;
    FileViewIcons: FList.Mode := ItemViewMediumIcons;
    FileViewList: FList.Mode := ItemViewList;
  else
    FList.Mode := ItemViewDetails;
  end;
end;

procedure TFileDialogFrame.HelpButtonClicked(Sender: TControl);
begin
  HelpRequested;
end;

procedure TFileDialogFrame.HelpRequested;
begin
end;

procedure TFileDialogFrame.OpenMenuChosen(Item: TMenuItem);
begin
  if Item.Tag = 1 then
    OpenAsReadOnlyChosen
  else
    OkButton.OnClick(OkButton);
end;

procedure TFileDialogFrame.OpenAsReadOnlyChosen;
begin
end;

procedure TFileDialogFrame.SetBackEnabled(Value: Boolean);
begin
  FBackButton.Enabled := Value;
end;

procedure TFileDialogFrame.SetUpEnabled(Value: Boolean);
begin
  FUpButton.Enabled := Value;
end;

procedure TFileDialogFrame.SetNewFolderEnabled(Value: Boolean);
begin
  FNewFolderButton.Enabled := Value;
end;

procedure TFileDialogFrame.SetShowsPlacesBar(Value: Boolean);
begin
  FShowsPlacesBar := Value;
  ArrangeControls;
end;

procedure TFileDialogFrame.SetShowsReadOnlyBox(Value: Boolean);
begin
  FShowsReadOnlyBox := Value;
  ArrangeControls;
end;

procedure TFileDialogFrame.SetShowsHelpButton(Value: Boolean);
begin
  FShowsHelpButton := Value;
  ArrangeControls;
end;

procedure TFileDialogFrame.SetShowsOpenMenu(Value: Boolean);
begin
  FShowsOpenMenu := Value;
  if Value then
  begin
    OkButton.Kind := ButtonSplit;
    OkButton.DropDownMenu := FOpenMenu;
  end
  else
  begin
    OkButton.Kind := ButtonPush;
    OkButton.DropDownMenu := nil;
  end;
end;

end.
