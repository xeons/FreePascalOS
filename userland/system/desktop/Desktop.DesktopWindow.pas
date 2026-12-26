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
  A desktop window: the wallpaper covering one display, and on the first
  display the desktop's icons (Desktop.IconView: the user's Desktop
  folder, the system's icons and the programs; the menus and commands
  are Desktop.DesktopCommands').

  It is a desktop to the display server (WindowDesktop): always below
  every other window, never raised over them, though it takes the
  keyboard when clicked. The Desktop folder and the recycle bin are
  watched (Sys.FileWatches): a change reads the icons again a moment
  later, so files made, renamed or removed anywhere show at once and the
  recycle bin's icon is full or empty as it is. The settings (group
  Desktop) are followed as they change: the icons' options and the
  wallpaper (Desktop.Wallpaper; a slideshow moves on with a timer). In
  safe mode the four corners say so (Sys.DriverBootState), as Windows'
  desktop does.
}
unit Desktop.DesktopWindow;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Drawing.Rectangles,
  Drawing.Surfaces,
  Drawing.Canvas,
  Windowing.Windows,
  Configuration.Changes,
  Controls.Window,
  Controls.DragData,
  Desktop.IconView,
  Desktop.DesktopCommands;

type
  TDesktopWindow = class(TControlWindow)
  private
    FDisplayNumber: LongInt;
    FShowsIcons: Boolean;
    FSafeMode: Boolean;
    FWallpaper: TSurface;
    FView: TDesktopIconView;
    FCommands: TDesktopCommands;
    FFolderWatch: Int64;
    FTrashWatch: Int64;
    procedure PaintWallpaper(Sender: TDesktopIconView; var Canvas: TCanvas);
    procedure PaintSafeModeCorners(var Canvas: TCanvas);
    procedure ViewOpen(Sender: TDesktopIconView);
    procedure ViewMenu(Sender: TDesktopIconView; OnItem: Boolean; X, Y: LongInt);
    procedure ViewKey(Sender: TDesktopIconView; Code, Modifiers: LongWord; var Handled: Boolean);
    procedure ViewDrop(Sender: TDesktopIconView; Paths: TStrings; Target: LongInt; Effect: TDropEffect;
      X, Y: LongInt);
    procedure ViewRenamed(Sender: TDesktopIconView; Index: LongInt; const NewName: string);
    procedure ViewSizeChanged(Sender: TDesktopIconView);
    procedure DesktopSettingsChanged(const Group: string; const Changes: TSettingChanges);
    procedure WatchFolders;
    procedure StopWatching;
    procedure FolderChanged(Handle: Int64);
    procedure StartSlideshowTimer;
    procedure PlaceView;
  protected
    procedure Resized; override;
    procedure ThemeChanged; override;
    procedure TimerFired(TimerId: LongWord); override;
    procedure CloseRequested; override;
  public
    { Covers the display numbered DisplayNumber: Left, Top, Width,
      Height in logical units of the desktop. }
    constructor CreateDesktop(DisplayNumber: LongInt; Left, Top, Width, Height: LongInt; ShowsIcons: Boolean);
    destructor Destroy; override;
    { Says where each icon is (for tests). }
    procedure TellPlaces;
    { The icons stand in Area (logical units of the window: what the
      taskbar leaves of the display); empty: the whole window. }
    procedure SetIconArea(const Area: TRectangle);
    property DisplayNumber: LongInt read FDisplayNumber;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Sys.FileWatches,
  Sys.Objects,
  Util.Trash,
  Drawing.Colors,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.SettingsChanges,
  Windowing.HandleWatches,
  Desktop.Wallpaper,
  Desktop.Settings,
  Desktop.IconSettings,
  Desktop.DesktopFolder,
  Desktop.Report,
  Sys.KernelOptions,
  Controls.Text;

const
  RefreshTimer = 1;
  SlideshowTimer = 2;
  { A burst of changes is read once, this long after the first. }
  RefreshMilliseconds = 300;

constructor TDesktopWindow.CreateDesktop(DisplayNumber: LongInt; Left, Top, Width, Height: LongInt;
  ShowsIcons: Boolean);
begin
  FDisplayNumber := DisplayNumber;
  FShowsIcons := ShowsIcons;
  FSafeMode := KernelOptionIsSet('safemode');
  FFolderWatch := -1;
  FTrashWatch := -1;
  inherited Create('Desktop', Left, Top, Width, Height, WindowDesktop);
  FView := TDesktopIconView.CreateView(Root, ShowsIcons);
  FView.OnPaintBackground := @PaintWallpaper;
  FView.OnOpen := @ViewOpen;
  FView.OnMenu := @ViewMenu;
  FView.OnCommandKey := @ViewKey;
  FView.OnDropFiles := @ViewDrop;
  FView.OnRenamed := @ViewRenamed;
  FView.OnSizeChanged := @ViewSizeChanged;
  FCommands := TDesktopCommands.Create(Self, FView);
  PlaceView;
  if ShowsIcons then
  begin
    FView.SetOptions(ReadDesktopIconOptions);
    FView.Reload;
    WatchFolders;
  end;
  SubscribeToSettings(DesktopSettingsGroup, @DesktopSettingsChanged);
  StartSlideshowTimer;
  FView.SetFocus;
end;

destructor TDesktopWindow.Destroy;
begin
  UnsubscribeFromSettings(@DesktopSettingsChanged);
  StopWatching;
  FCommands.Free;
  FreeSurface(FWallpaper);
  inherited Destroy;
end;

procedure TDesktopWindow.PlaceView;
begin
  if FView <> nil then
    FView.AssignBounds(0, 0, ClientWidth, ClientHeight);
end;

procedure TDesktopWindow.PaintWallpaper(Sender: TDesktopIconView; var Canvas: TCanvas);
begin
  if (FWallpaper.Width <> PixelWidth) or (FWallpaper.Height <> PixelHeight) then
    RenderWallpaper(FWallpaper, PixelWidth, PixelHeight);
  if FWallpaper.Pixels <> nil then
    DrawSurface(Canvas, FWallpaper, MakeRectangle(0, 0, FWallpaper.Width, FWallpaper.Height), 0, 0, False, 255)
  else
    FillRectangle(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), Theme.Desktop);
  if FSafeMode then
    PaintSafeModeCorners(Canvas);
end;

{ "Safe mode" in each corner, light on a dark band so it reads on any
  wallpaper. }
procedure TDesktopWindow.PaintSafeModeCorners(var Canvas: TCanvas);
const
  Caption = 'Safe mode';
var
  Width: LongInt;
  Height: LongInt;
  Margin: LongInt;
  Corner: Integer;
  Box: TRectangle;
begin
  Width := TextWidth(ControlFace, Caption) + Scaled(12);
  Height := TextHeight(ControlFace) + Scaled(6);
  Margin := Scaled(4);
  for Corner := 0 to 3 do
  begin
    if Corner in [0, 2] then
      Box.Left := Margin
    else
      Box.Left := PixelWidth - Margin - Width;
    if Corner in [0, 1] then
      Box.Top := Margin
    else
      Box.Top := PixelHeight - Margin - Height - Scaled(48);
    Box.Right := Box.Left + Width;
    Box.Bottom := Box.Top + Height;
    FillRectangle(Canvas, Box, $FF000000);
    DrawTextInBox(Canvas, ControlFace, Caption, Box, AlignTextCenter, $FFFFFFFF);
  end;
end;

procedure TDesktopWindow.StartSlideshowTimer;
var
  Interval: QWord;
begin
  StopTimer(SlideshowTimer);
  { One window moves the slideshow on for all. }
  if FDisplayNumber <> 0 then
    Exit;
  Interval := SlideshowIntervalMilliseconds;
  if Interval > 0 then
    StartTimer(SlideshowTimer, Interval);
end;

{ The settings changed: the wallpaper, or how the icons show. }
procedure TDesktopWindow.DesktopSettingsChanged(const Group: string; const Changes: TSettingChanges);
begin
  if WallpaperChangesMatter(Changes) then
  begin
    FreeSurface(FWallpaper);
    Invalidate;
    if FDisplayNumber = 0 then
      Say('wallpaper ' + DescribeWallpaper);
    StartSlideshowTimer;
  end;
  if FShowsIcons and (ChangesInclude(Changes, IconSizeSetting) or ChangesInclude(Changes, AutoArrangeSetting) or
     ChangesInclude(Changes, AlignToGridSetting) or ChangesInclude(Changes, ShowIconsSetting) or
     ChangesInclude(Changes, SortBySetting) or ChangesInclude(Changes, SystemIconsSetting)) then
    FView.SetOptions(ReadDesktopIconOptions);
end;

procedure TDesktopWindow.TimerFired(TimerId: LongWord);
begin
  case TimerId of
    RefreshTimer:
      begin
        StopTimer(RefreshTimer);
        FView.Reload;
      end;
    SlideshowTimer:
      begin
        AdvanceSlideshow;
        FreeSurface(FWallpaper);
        Invalidate;
      end;
  else
    inherited TimerFired(TimerId);
  end;
end;

{ --- watching --- }

procedure TDesktopWindow.WatchFolders;
var
  Trash: string;
begin
  StopWatching;
  FFolderWatch := WatchPath(PChar(DesktopFolderPath), WatchNames or WatchContents or WatchAttributes);
  if (FFolderWatch >= 0) and not WatchHandle(FFolderWatch, @FolderChanged) then
  begin
    CloseHandle(FFolderWatch);
    FFolderWatch := -1;
  end;
  Trash := HomeTrashFolder + '/files';
  if not PathExists(PChar(Trash)) then
    Exit;
  FTrashWatch := WatchPath(PChar(Trash), WatchNames);
  if (FTrashWatch >= 0) and not WatchHandle(FTrashWatch, @FolderChanged) then
  begin
    CloseHandle(FTrashWatch);
    FTrashWatch := -1;
  end;
end;

procedure TDesktopWindow.StopWatching;
begin
  if FFolderWatch >= 0 then
  begin
    StopWatchingHandle(FFolderWatch);
    CloseHandle(FFolderWatch);
    FFolderWatch := -1;
  end;
  if FTrashWatch >= 0 then
  begin
    StopWatchingHandle(FTrashWatch);
    CloseHandle(FTrashWatch);
    FTrashWatch := -1;
  end;
end;

procedure TDesktopWindow.FolderChanged(Handle: Int64);
var
  Reader: TFileChangeReader;
  Change: TFileChange;
begin
  if ReadFileChanges(Reader, Handle) <> ErrorNone then
    Exit;
  while NextFileChange(Reader, Change) do
    ;
  StartTimer(RefreshTimer, RefreshMilliseconds);
end;

{ --- the view's events --- }

procedure TDesktopWindow.ViewOpen(Sender: TDesktopIconView);
begin
  FCommands.OpenSelection;
end;

procedure TDesktopWindow.ViewMenu(Sender: TDesktopIconView; OnItem: Boolean; X, Y: LongInt);
begin
  FCommands.OpenMenu(OnItem, X, Y);
end;

procedure TDesktopWindow.ViewKey(Sender: TDesktopIconView; Code, Modifiers: LongWord; var Handled: Boolean);
begin
  Handled := FCommands.HandleKey(Code, Modifiers);
end;

procedure TDesktopWindow.ViewDrop(Sender: TDesktopIconView; Paths: TStrings; Target: LongInt; Effect: TDropEffect;
  X, Y: LongInt);
begin
  FCommands.DropFiles(Paths, Target, Effect, X, Y);
end;

procedure TDesktopWindow.ViewRenamed(Sender: TDesktopIconView; Index: LongInt; const NewName: string);
begin
  FCommands.Renamed(Index, NewName);
end;

procedure TDesktopWindow.ViewSizeChanged(Sender: TDesktopIconView);
begin
  WriteDesktopIconOptions(FView.Options);
end;

{ --- the window --- }

{ The wallpaper's colours are the theme's: drawn again. }
procedure TDesktopWindow.ThemeChanged;
begin
  FreeSurface(FWallpaper);
  inherited ThemeChanged;
end;

procedure TDesktopWindow.Resized;
begin
  inherited Resized;
  PlaceView;
  TellPlaces;
end;

procedure TDesktopWindow.TellPlaces;
begin
  FView.TellPlaces;
end;

procedure TDesktopWindow.SetIconArea(const Area: TRectangle);
begin
  FView.SetIconArea(Area);
end;

procedure TDesktopWindow.CloseRequested;
begin
  { Alt+F4 on the desktop: the desktop stays (shutting down is in the
    Start menu). }
end;

end.
