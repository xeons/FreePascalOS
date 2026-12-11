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
  What the PDF viewer remembers from one run to the next, in the user's
  settings (libconfiguration), group PdfViewer:

    Sidebar = true | false       the sidebar (thumbnails, outline) shown
    SidebarWidth = 200           its width, logical units
    StatusBar = true | false
    ToolBar = true | false
    ViewMode = continuous | single | two-up
    RecentFiles = [paths]        the newest first, at most RecentLimit

  Each is written as soon as it is chosen; a change made elsewhere is
  taken at once.
}
unit PdfViewer.Settings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  PdfViewer.PageLayout;

const
  PdfViewerSettingsGroup = 'PdfViewer';
  DefaultSidebarWidth = 200;
  RecentLimit = 10;

type
  TPdfViewerSettings = record
    SidebarShown: Boolean;
    SidebarWidth: LongInt;
    StatusBarShown: Boolean;
    ToolBarShown: Boolean;
    ViewMode: TPageViewMode;
    RecentFiles: TStringArray;
  end;

function RememberedSettings: TPdfViewerSettings;
procedure RememberSidebarShown(Value: Boolean);
procedure RememberSidebarWidth(Value: LongInt);
procedure RememberStatusBarShown(Value: Boolean);
procedure RememberToolBarShown(Value: Boolean);
procedure RememberViewMode(Value: TPageViewMode);
{ Puts Path first among the recent files (once), keeping RecentLimit. }
procedure RememberRecentFile(const Path: string);
procedure ForgetRecentFiles;

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

const
  SidebarSetting = 'PdfViewer/Sidebar';
  SidebarWidthSetting = 'PdfViewer/SidebarWidth';
  StatusBarSetting = 'PdfViewer/StatusBar';
  ToolBarSetting = 'PdfViewer/ToolBar';
  ViewModeSetting = 'PdfViewer/ViewMode';
  RecentFilesSetting = 'PdfViewer/RecentFiles';
  ViewModeWords: array[TPageViewMode] of string = ('continuous', 'single', 'two-up');

function ViewModeOfWord(const Word: string): TPageViewMode;
var
  Mode: TPageViewMode;
begin
  for Mode := Low(TPageViewMode) to High(TPageViewMode) do
    if SameText(ViewModeWords[Mode], Word) then
      Exit(Mode);
  Result := ViewContinuous;
end;

function RememberedSettings: TPdfViewerSettings;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result.SidebarShown := Store.ReadBoolean(SidebarSetting, True);
    Result.SidebarWidth := Store.ReadIntegerWithin(SidebarWidthSetting, DefaultSidebarWidth, 120, 600);
    Result.StatusBarShown := Store.ReadBoolean(StatusBarSetting, True);
    Result.ToolBarShown := Store.ReadBoolean(ToolBarSetting, True);
    Result.ViewMode := ViewModeOfWord(Store.ReadString(ViewModeSetting, ViewModeWords[ViewContinuous]));
    Result.RecentFiles := Store.ReadList(RecentFilesSetting, nil);
  finally
    Store.Free;
  end;
end;

{ Freeing the settings flushes them. }
procedure RememberFlag(const Key: string; Value: Boolean);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteBoolean(Key, Value);
  finally
    Store.Free;
  end;
end;

procedure RememberSidebarShown(Value: Boolean);
begin
  RememberFlag(SidebarSetting, Value);
end;

procedure RememberSidebarWidth(Value: LongInt);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteInteger(SidebarWidthSetting, Value);
  finally
    Store.Free;
  end;
end;

procedure RememberStatusBarShown(Value: Boolean);
begin
  RememberFlag(StatusBarSetting, Value);
end;

procedure RememberToolBarShown(Value: Boolean);
begin
  RememberFlag(ToolBarSetting, Value);
end;

procedure RememberViewMode(Value: TPageViewMode);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteString(ViewModeSetting, ViewModeWords[Value]);
  finally
    Store.Free;
  end;
end;

procedure RememberRecentFile(const Path: string);
var
  Store: TSettings;
  Old, Recent: TStringArray;
  Index: LongInt;
begin
  Store := OpenSettings;
  try
    Old := Store.ReadList(RecentFilesSetting, nil);
    Recent := nil;
    SetLength(Recent, 1);
    Recent[0] := Path;
    for Index := 0 to High(Old) do
      if (Old[Index] <> Path) and (Old[Index] <> '') and (Length(Recent) < RecentLimit) then
      begin
        SetLength(Recent, Length(Recent) + 1);
        Recent[High(Recent)] := Old[Index];
      end;
    Store.WriteList(RecentFilesSetting, Recent);
  finally
    Store.Free;
  end;
end;

procedure ForgetRecentFiles;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteList(RecentFilesSetting, nil);
  finally
    Store.Free;
  end;
end;

end.
