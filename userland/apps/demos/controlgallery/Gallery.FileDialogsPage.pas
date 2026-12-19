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
  The File dialogs page: open a file (starting at /, with the options'
  extras), save a file (starting at /tmp, showing *.txt), open several
  files (text or pictures), choose a folder in the file dialog, and
  choose a folder in the folder browser (at /tmp, with an edit box).
  The dialogs' controls are placed (Gallery.DialogPlaces) as they show.

  It prints:

    opened PATH           the open dialog's choice
    opened-several N A,B  the files chosen in the open dialog for several
    saved PATH            the save dialog's choice
    folder PATH           a folder chosen (either dialog)
    help                  the open dialog's Help button
    cancelled NAME        a dialog was cancelled
    place NAME X Y        open-button, save-button, folder-button
}
unit Gallery.FileDialogsPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.Buttons,
  Controls.CommonDialogs,
  Controls.FileDialog,
  Gallery.DialogPlaces,
  Gallery.PageBase;

type
  TFileDialogsPage = class(TGalleryPage)
  private
    FPlaces: TDialogPlaces;
    FOptions: TFileDialogOptions;
    FOpenButton: TButton;
    FSaveButton: TButton;
    FFolderButton: TButton;
    FExtras: TGroupBox;
    procedure AddOpenOption(const Caption: string; Top: LongInt; Option: TFileDialogOption);
    procedure OptionChanged(Sender: TControl);
    procedure OpenClicked(Sender: TControl);
    procedure SaveClicked(Sender: TControl);
    procedure OpenSeveralClicked(Sender: TControl);
    procedure ChooseFolderClicked(Sender: TControl);
    procedure FolderBrowserClicked(Sender: TControl);
    procedure HelpRequested(Dialog: TCommonDialog);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Controls.Toggles,
  Controls.FileNames,
  Controls.FolderBrowser;

const
  ButtonWidth = 150;

procedure TFileDialogsPage.Build;
begin
  FPlaces := TDialogPlaces.Create;
  FOptions := [OptionFileMustExist, OptionPathMustExist];
  FOpenButton := AddCommand(Self, '&Open...', PageMargin, PageMargin, ButtonWidth, @OpenClicked);
  FOpenButton.Hint := 'The open dialog, at /';
  FSaveButton := AddCommand(Self, '&Save...', PageMargin, PageMargin + 30, ButtonWidth, @SaveClicked);
  FSaveButton.Hint := 'The save dialog, at /tmp, showing text files';
  AddCommand(Self, 'Open se&veral...', PageMargin, PageMargin + 60, ButtonWidth, @OpenSeveralClicked).Hint :=
    'The open dialog choosing several files';
  AddCommand(Self, '&Choose a folder...', PageMargin, PageMargin + 90, ButtonWidth, @ChooseFolderClicked).Hint :=
    'The file dialog choosing a folder';
  FFolderButton := AddCommand(Self, '&Folder...', PageMargin, PageMargin + 120, ButtonWidth,
    @FolderBrowserClicked);
  FFolderButton.Hint := 'The folder browser, at /tmp';
  FExtras := AddSection('The open dialog''s extras', 176, PageMargin, 240, 150);
  AddOpenOption('A &read-only box', 22, OptionReadOnlyBox);
  AddOpenOption('Open as read-only in a &menu', 46, OptionOpenMenu);
  AddOpenOption('A &Help button', 70, OptionHelpButton);
  AddOpenOption('&No places bar', 94, OptionNoPlacesBar);
  AddOpenOption('Hidden &items shown', 118, OptionShowHidden);
  AddNote(Self, 'Each dialog remembers the folder and view it was left in, and the names typed in it.',
    176, 166, 240, 40);
end;

destructor TFileDialogsPage.Destroy;
begin
  FPlaces.Free;
  inherited Destroy;
end;

procedure TFileDialogsPage.AddOpenOption(const Caption: string; Top: LongInt; Option: TFileDialogOption);
var
  Box: TCheckBox;
begin
  Box := AddOption(FExtras, Caption, 10, Top, False, @OptionChanged);
  Box.Tag := Ord(Option);
end;

procedure TFileDialogsPage.OptionChanged(Sender: TControl);
var
  Option: TFileDialogOption;
begin
  Option := TFileDialogOption(Sender.Tag);
  if TCheckBox(Sender).Checked then
    Include(FOptions, Option)
  else
    Exclude(FOptions, Option);
end;

procedure TFileDialogsPage.OpenClicked(Sender: TControl);
var
  Dialog: TOpenFileDialog;
begin
  Dialog := TOpenFileDialog.CreateFileDialog('Open', '/', '');
  try
    Dialog.Options := FOptions;
    Dialog.OnHelp := @HelpRequested;
    Dialog.OnFolderShown := @FPlaces.FileFolderShown;
    Dialog.OnFolderChanged := @FPlaces.FileFolderChanged;
    FPlaces.FileFolderShown(Dialog);
    if Dialog.Execute then
    begin
      Log('opened ' + Dialog.Path);
      if Dialog.ReadOnlyChosen then
        Log('read-only');
    end
    else
      Log('cancelled open');
  finally
    Dialog.Free;
  end;
end;

procedure TFileDialogsPage.SaveClicked(Sender: TControl);
var
  Path: string;
begin
  if ChooseFileToSave('Save', '/tmp', '*.txt', Path) then
    Log('saved ' + Path)
  else
    Log('cancelled save');
end;

procedure TFileDialogsPage.OpenSeveralClicked(Sender: TControl);
var
  Paths: TNameList;
  FilterIndex: LongInt;
  Index: LongInt;
  Chosen: string;
begin
  FilterIndex := 0;
  if ChooseFilesToOpen('Open several', '/', 'Text files|*.txt;*.md|Pictures|*.png;*.bmp;*.jpg|All files|*',
    Paths, FilterIndex) then
  begin
    Chosen := '';
    for Index := 0 to High(Paths) do
    begin
      if Chosen <> '' then
        Chosen := Chosen + ',';
      Chosen := Chosen + Paths[Index];
    end;
    Log(Format('opened-several %d %s', [Length(Paths), Chosen]));
  end
  else
    Log('cancelled open-several');
end;

procedure TFileDialogsPage.ChooseFolderClicked(Sender: TControl);
var
  Path: string;
begin
  if ChooseFolder('Choose a folder', '/tmp', Path) then
    Log('folder ' + Path)
  else
    Log('cancelled choose-folder');
end;

procedure TFileDialogsPage.FolderBrowserClicked(Sender: TControl);
var
  Dialog: TFolderBrowserDialog;
begin
  Dialog := TFolderBrowserDialog.CreateFolderBrowser('Choose a folder', 'Choose the folder for the gallery:', '/tmp');
  try
    Dialog.ShowEditBox := True;
    Dialog.OnShowing := @FPlaces.FolderBrowserShowing;
    if Dialog.Execute then
      Log('folder ' + Dialog.Path)
    else
      Log('cancelled folder');
  finally
    Dialog.Free;
  end;
end;

procedure TFileDialogsPage.HelpRequested(Dialog: TCommonDialog);
begin
  Log('help');
end;

procedure TFileDialogsPage.TellPlaces;
begin
  TellMiddle('open-button', FOpenButton);
  TellMiddle('save-button', FSaveButton);
  TellMiddle('folder-button', FFolderButton);
end;

end.
