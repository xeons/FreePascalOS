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
  The Desktop background page: what is behind the desktop's icons - the
  theme's drawn design, a picture, a solid colour or a slideshow of a
  folder's pictures - with the picture's position (fill, fit, stretch,
  tile, centre), the colour (also beside a fitted or centred picture),
  the slideshow's folder, how often it changes and whether in a random
  order. Applying writes the user's settings
  (Configuration.DesktopBackground); the desktop follows them at once.

  Says "applied background STYLE" when applied, and where its controls
  are ("place background-NAME X Y").
}
unit ControlPanel.BackgroundPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drawing.Colors,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.ComboBox,
  Controls.EditBox,
  Controls.Buttons,
  Controls.Toggles,
  Controls.PaintBox,
  ControlPanel.Pages;

type
  TBackgroundPage = class(TSettingsPage)
  private
    FStyle: TComboBox;
    FPicture: TEditBox;
    FBrowsePicture: TButton;
    FPosition: TComboBox;
    FSwatch: TPaintBox;
    FChooseColor: TButton;
    FFolder: TEditBox;
    FBrowseFolder: TButton;
    FInterval: TComboBox;
    FShuffle: TCheckBox;
    FColor: LongWord;
    function AddCaption(const Caption: string; Top: LongInt): TLabel;
    procedure StyleChanged(Sender: TControl);
    procedure BrowsePictureClicked(Sender: TControl);
    procedure BrowseFolderClicked(Sender: TControl);
    procedure ChooseColorClicked(Sender: TControl);
    procedure EnableForStyle;
  protected
    procedure LoadSettings; override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    function PageName: string; override;
    function SettingsGroups: TStringArray; override;
    function Apply: Boolean; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  Configuration.Settings,
  Configuration.Locations,
  Configuration.DesktopBackground,
  Controls.FileDialog,
  Controls.ColorDialog,
  Controls.MessageBoxes,
  ControlPanel.Report;

const
  StyleCaptions: array[TWallpaperStyle] of string = ('Drawn design', 'Picture', 'Solid colour', 'Slideshow');
  PositionCaptions: array[TWallpaperPosition] of string = ('Fill', 'Fit', 'Stretch', 'Tile', 'Centre');
  IntervalSeconds: array[0..5] of LongInt = (10, 60, 600, 1800, 3600, 86400);
  IntervalCaptions: array[0..5] of string = ('10 seconds', '1 minute', '10 minutes', '30 minutes', '1 hour',
    '1 day');
  PictureFilter = '*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff;*.webp;*.jxl';
  ButtonWidth = 84;
  FieldLeft = PageMargin + LabelWidth;
  FieldWidth = PageWidth - FieldLeft - PageMargin - ButtonWidth - 6;

function TBackgroundPage.AddCaption(const Caption: string; Top: LongInt): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Text := Caption;
  Result.SetBounds(PageMargin, Top + 2, LabelWidth - 6, 18);
end;

constructor TBackgroundPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Style: TWallpaperStyle;
  Position: TWallpaperPosition;
  Index: LongInt;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  AddCaption('&Background:', 30);
  FStyle := TComboBox.Create(Self);
  FStyle.SetBounds(FieldLeft, 30, FieldWidth, RowHeight);
  FStyle.Anchors := StretchAcross;
  for Style := Low(TWallpaperStyle) to High(TWallpaperStyle) do
    FStyle.Items.Add(StyleCaptions[Style]);
  FStyle.OnChange := @StyleChanged;

  AddCaption('&Picture:', 66);
  FPicture := TEditBox.Create(Self);
  FPicture.SetBounds(FieldLeft, 66, FieldWidth, RowHeight);
  FPicture.Anchors := StretchAcross;
  FPicture.OnChange := @ControlChanged;
  FBrowsePicture := TButton.Create(Self);
  FBrowsePicture.Text := 'Br&owse...';
  FBrowsePicture.SetBounds(FieldLeft + FieldWidth + 6, 66, ButtonWidth, RowHeight + 2);
  FBrowsePicture.Anchors := KeepTopRight;
  FBrowsePicture.OnClick := @BrowsePictureClicked;

  AddCaption('P&osition:', 100);
  FPosition := TComboBox.Create(Self);
  FPosition.SetBounds(FieldLeft, 100, 150, RowHeight);
  for Position := Low(TWallpaperPosition) to High(TWallpaperPosition) do
    FPosition.Items.Add(PositionCaptions[Position]);
  FPosition.OnChange := @ControlChanged;

  AddCaption('&Colour:', 134);
  FSwatch := TPaintBox.Create(Self);
  FSwatch.SetBounds(FieldLeft, 134, 40, RowHeight);
  FChooseColor := TButton.Create(Self);
  FChooseColor.Text := 'C&hoose...';
  FChooseColor.SetBounds(FieldLeft + 48, 134, ButtonWidth, RowHeight + 2);
  FChooseColor.OnClick := @ChooseColorClicked;

  AddCaption('Slideshow &folder:', 178);
  FFolder := TEditBox.Create(Self);
  FFolder.SetBounds(FieldLeft, 178, FieldWidth, RowHeight);
  FFolder.Anchors := StretchAcross;
  FFolder.OnChange := @ControlChanged;
  FBrowseFolder := TButton.Create(Self);
  FBrowseFolder.Text := 'Bro&wse...';
  FBrowseFolder.SetBounds(FieldLeft + FieldWidth + 6, 178, ButtonWidth, RowHeight + 2);
  FBrowseFolder.Anchors := KeepTopRight;
  FBrowseFolder.OnClick := @BrowseFolderClicked;

  AddCaption('Change &every:', 212);
  FInterval := TComboBox.Create(Self);
  FInterval.SetBounds(FieldLeft, 212, 150, RowHeight);
  for Index := Low(IntervalCaptions) to High(IntervalCaptions) do
    FInterval.Items.Add(IntervalCaptions[Index]);
  FInterval.OnChange := @ControlChanged;

  FShuffle := TCheckBox.Create(Self);
  FShuffle.Text := '&Shuffle';
  FShuffle.SetBounds(FieldLeft, 246, 200, 20);
  FShuffle.OnChange := @ControlChanged;
end;

function TBackgroundPage.PageName: string;
begin
  Result := 'background';
end;

function TBackgroundPage.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := DesktopBackgroundGroup;
end;

procedure TBackgroundPage.EnableForStyle;
var
  Style: TWallpaperStyle;
begin
  Style := TWallpaperStyle(FStyle.ItemIndex);
  FPicture.Enabled := Style = WallpaperPicture;
  FBrowsePicture.Enabled := Style = WallpaperPicture;
  FPosition.Enabled := Style in [WallpaperPicture, WallpaperSlideshow];
  FSwatch.Enabled := Style <> WallpaperDesign;
  FChooseColor.Enabled := Style <> WallpaperDesign;
  FFolder.Enabled := Style = WallpaperSlideshow;
  FBrowseFolder.Enabled := Style = WallpaperSlideshow;
  FInterval.Enabled := Style = WallpaperSlideshow;
  FShuffle.Enabled := Style = WallpaperSlideshow;
end;

procedure TBackgroundPage.StyleChanged(Sender: TControl);
begin
  EnableForStyle;
  MarkModified;
end;

procedure TBackgroundPage.BrowsePictureClicked(Sender: TControl);
var
  Path: string;
  Start: string;
begin
  Start := ExtractFileDir(FPicture.Text);
  if Start = '' then
    Start := ExcludeTrailingPathDelimiter(GetUserDir);
  if not ChooseFileToOpen('Choose a picture', Start, PictureFilter, Path) then
    Exit;
  FPicture.Text := Path;
  MarkModified;
end;

procedure TBackgroundPage.BrowseFolderClicked(Sender: TControl);
var
  Path: string;
  Start: string;
begin
  Start := FFolder.Text;
  if Start = '' then
    Start := ExcludeTrailingPathDelimiter(GetUserDir);
  if not ChooseFolder('Choose the slideshow''s folder', Start, Path) then
    Exit;
  FFolder.Text := Path;
  MarkModified;
end;

procedure TBackgroundPage.ChooseColorClicked(Sender: TControl);
var
  Color: TColor;
begin
  Color := FColor;
  if not ChooseColor(Color) then
    Exit;
  FColor := Color or $FF000000;
  FSwatch.Color := FColor;
  MarkModified;
end;

{ The interval offered nearest to Seconds (at or above it). }
function IntervalChoiceOf(Seconds: LongInt): LongInt;
begin
  Result := Low(IntervalSeconds);
  while (Result < High(IntervalSeconds)) and (IntervalSeconds[Result] < Seconds) do
    Inc(Result);
end;

procedure TBackgroundPage.LoadSettings;
var
  Store: TSettings;
  Background: TDesktopBackground;
begin
  Store := OpenSettings;
  try
    Background := ReadDesktopBackground(Store);
  finally
    Store.Free;
  end;
  FStyle.ItemIndex := Ord(Background.Style);
  FPicture.Text := Background.PicturePath;
  FPosition.ItemIndex := Ord(Background.Position);
  FColor := Background.Color;
  FSwatch.Color := FColor;
  FFolder.Text := Background.SlideshowFolder;
  FInterval.ItemIndex := IntervalChoiceOf(Background.SlideshowSeconds);
  FShuffle.Checked := Background.SlideshowShuffle;
  EnableForStyle;
end;

function TBackgroundPage.Apply: Boolean;
var
  Store: TSettings;
  Background: TDesktopBackground;
begin
  Background := DefaultDesktopBackground;
  if FStyle.ItemIndex >= 0 then
    Background.Style := TWallpaperStyle(FStyle.ItemIndex);
  Background.PicturePath := Trim(FPicture.Text);
  if FPosition.ItemIndex >= 0 then
    Background.Position := TWallpaperPosition(FPosition.ItemIndex);
  Background.Color := FColor;
  Background.SlideshowFolder := ExcludeTrailingPathDelimiter(Trim(FFolder.Text));
  if FInterval.ItemIndex >= 0 then
    Background.SlideshowSeconds := IntervalSeconds[FInterval.ItemIndex];
  Background.SlideshowShuffle := FShuffle.Checked;
  if (Background.Style = WallpaperPicture) and (Background.PicturePath = '') then
  begin
    ShowMessageBox('Desktop background', 'Choose a picture first.', MessageOk, SignWarning, Window);
    Exit(False);
  end;
  if (Background.Style = WallpaperSlideshow) and (Background.SlideshowFolder = '') then
  begin
    ShowMessageBox('Desktop background', 'Choose the slideshow''s folder first.', MessageOk, SignWarning, Window);
    Exit(False);
  end;
  Store := OpenSettings;
  Result := Store.HasScope(ScopeUser);
  if Result then
  begin
    WriteDesktopBackground(Store, Background);
    Store.Flush;
  end;
  Store.Free;
  if not Result then
  begin
    ShowMessageBox('Desktop background', 'There is no home folder to keep your settings in.', MessageOk, SignError,
      Window);
    Exit;
  end;
  Say('applied background ' + WallpaperStyleNames[Background.Style] + ' ' +
    WallpaperPositionNames[Background.Position] + ' ' + ColorText(Background.Color));
  inherited Apply;
end;

procedure TBackgroundPage.TellPlaces;
begin
  SayControlPlace('background-style', Window, FStyle);
  SayControlPlace('background-picture', Window, FPicture);
  SayControlPlace('background-browse-picture', Window, FBrowsePicture);
  SayControlPlace('background-position', Window, FPosition);
  SayControlPlace('background-color', Window, FChooseColor);
  SayControlPlace('background-folder', Window, FFolder);
  SayControlPlace('background-browse-folder', Window, FBrowseFolder);
  SayControlPlace('background-interval', Window, FInterval);
  SayControlPlace('background-shuffle', Window, FShuffle);
end;

end.
