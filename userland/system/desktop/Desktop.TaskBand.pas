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
  The taskbar's band of buttons: the pinned programs and the windows of
  the other programs, grouped by program (Desktop.TaskGroups) and laid
  out by the combining mode (Desktop.TaskLayout), only the virtual
  desktop shown's windows unless the taskbar shows all.

  A click on a window's button activates it, or minimizes it when it
  is the active one; on a program's button with several windows it
  activates the one used last, or the next when one of them is active;
  on a pinned program's (no window), Shift+click or a middle click it
  starts the program anew. A right click (or a drag up) asks for the
  program's menu, Shift+right click for the window's menu (OnMenu says
  which). Buttons can be dragged along the band to put the programs in
  another order; a pinned program's new place is kept. The pointer
  resting on a button asks for its thumbnails (OnPreview).

  Where each button is is said ("place task-TITLE X Y" for a window's,
  "place group-PROGRAM X Y" for a program's several windows, "place
  pinned-PROGRAM X Y" for a pinned program's without windows), and
  every button there is in one line when that changes ("buttons
  NAME...").
}
unit Desktop.TaskBand;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Desktop.WindowList,
  Desktop.TaskbarOptions,
  Desktop.TaskGroups,
  Desktop.TaskLayout,
  Desktop.TaskButtons;

type
  TTaskBand = class;
  TTaskMenuKind = (TaskMenuProgram, TaskMenuWindow);
  { A button asks for a menu at (X, Y), pixels of the band. }
  TTaskMenuEvent = procedure(Sender: TTaskBand; Kind: TTaskMenuKind; Group, Window: LongInt; X, Y: LongInt) of object;
  { The pointer came to rest on a button (Shown), or left the band. }
  TTaskPreviewEvent = procedure(Sender: TTaskBand; Group, Window: LongInt; const Button: TRectangle;
    Shown: Boolean) of object;
  TTaskBandEvent = procedure(Sender: TTaskBand) of object;

  TTaskBand = class(TControl)
  private
    FWindowList: TWindowList;
    FOptions: TTaskbarOptions;
    FCurrentDesktop: LongInt;
    FOrder: TStringArray;
    FGroups: TTaskGroups;
    FLayout: TBandButtons;
    FButtons: TList;
    FFlashOn: Boolean;
    FPhase: LongInt;
    FOnMenu: TTaskMenuEvent;
    FOnPreview: TTaskPreviewEvent;
    FOnPinnedChanged: TTaskBandEvent;
    { The buttons last said ("buttons NAME..."). }
    FToldButtons: string;
    { Where the buttons were last said to be. }
    FToldPlaces: string;
    function ButtonPlaceName(Index: LongInt): string;
    function ButtonCount: LongInt;
    function Button(Index: LongInt): TTaskButton;
    function GroupedWindows: TGroupedWindows;
    function Metrics: TBandMetrics;
    function LookOf(const Laid: TBandButton): TTaskButtonLook;
    function ActiveWindowOf(Group: LongInt): LongInt;
    procedure MakeButtons;
    procedure ButtonActivate(Sender: TTaskButton; Modifiers: LongWord);
    procedure ButtonMiddleClick(Sender: TTaskButton; Modifiers: LongWord);
    procedure ButtonContextMenu(Sender: TTaskButton; X, Y: LongInt; Modifiers: LongWord);
    procedure ButtonDragMove(Sender: TTaskButton; X, Y: LongInt; Modifiers: LongWord);
    procedure ButtonDragEnd(Sender: TTaskButton; X, Y: LongInt; Modifiers: LongWord);
    procedure ButtonDragUp(Sender: TTaskButton; Modifiers: LongWord);
    procedure ButtonHover(Sender: TTaskButton; Hovering: Boolean);
  protected
    { Its buttons are placed by the band's own layout, never docked. }
    procedure Layout; override;
  public
    constructor CreateBand(AParent: TControl; WindowList: TWindowList);
    destructor Destroy; override;
    { Follows the window list, the options and the desktop shown. }
    procedure Refresh;
    procedure SetOptions(const Options: TTaskbarOptions);
    procedure SetCurrentDesktop(Desktop: LongInt);
    { Turns attention flashing and progress bands on (every tick). }
    procedure Tick;
    { Whether anything moves (a tick is wanted). }
    function Animating: Boolean;
    { Group Index's program, windows and caption. }
    function GroupCount: LongInt;
    function GroupProgram(Group: LongInt): string;
    function GroupWindowIds(Group: LongInt): TLongWordArray;
    function GroupCaption(Group: LongInt): string;
    function GroupPinned(Group: LongInt): Boolean;
    { The button of group Group (and window place Window, -1: the group's
      own), in the band's pixels; empty if it has none. }
    function ButtonBounds(Group, Window: LongInt): TRectangle;
    { Super+N: group Index (from 0) activated, or started anew. }
    procedure ActivateGroup(Group: LongInt; StartAnew: Boolean);
    { Starts group Group's program again. }
    procedure StartGroupProgram(Group: LongInt);
    { Pins or unpins a program (kept in the settings). }
    procedure SetPinned(const ProgramName: string; Pinned: Boolean);
    function IsPinned(const ProgramName: string): Boolean;
    { Says where every button is. }
    procedure TellPlaces;
    property Options: TTaskbarOptions read FOptions;
    property OnMenu: TTaskMenuEvent read FOnMenu write FOnMenu;
    property OnPreview: TTaskPreviewEvent read FOnPreview write FOnPreview;
    property OnPinnedChanged: TTaskBandEvent read FOnPinnedChanged write FOnPinnedChanged;
  end;

implementation

uses
  Abi.SystemCalls,
  Windowing.Protocol,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Shell,
  Desktop.Programs,
  Desktop.TaskbarSettings,
  Desktop.Report;

const
  { Logical units. }
  ButtonThickness = 24;
  SmallButtonThickness = 20;
  IconButtonLength = 40;
  SmallIconButtonLength = 30;
  LeastCaptionedLength = 72;
  MostCaptionedLength = 160;
  Gap = 4;
  { A vertical band at least this wide shows captions. }
  CaptionsWidth = 120;

constructor TTaskBand.CreateBand(AParent: TControl; WindowList: TWindowList);
begin
  inherited Create(AParent);
  FWindowList := WindowList;
  FButtons := TList.Create;
  FOptions := DefaultTaskbarOptions;
end;

destructor TTaskBand.Destroy;
begin
  FButtons.Free;
  inherited Destroy;
end;

function TTaskBand.ButtonCount: LongInt;
begin
  Result := FButtons.Count;
end;

function TTaskBand.Button(Index: LongInt): TTaskButton;
begin
  Result := TTaskButton(FButtons[Index]);
end;

procedure TTaskBand.SetOptions(const Options: TTaskbarOptions);
begin
  FOptions := Options;
  Refresh;
end;

procedure TTaskBand.SetCurrentDesktop(Desktop: LongInt);
begin
  if Desktop = FCurrentDesktop then
    Exit;
  FCurrentDesktop := Desktop;
  Refresh;
end;

function TTaskBand.GroupedWindows: TGroupedWindows;
var
  Index: LongInt;
  Entry: TTaskWindow;
  Window: TGroupedWindow;
begin
  Result := nil;
  for Index := 0 to FWindowList.Count - 1 do
  begin
    if not FWindowList.HasButton(Index) then
      Continue;
    Entry := FWindowList[Index];
    if not WindowOnTaskbar(Entry.Desktop, (Entry.Flags and ShellWindowAllDesktops) <> 0, FCurrentDesktop,
       FOptions.AllDesktops) then
      Continue;
    Window.Id := Entry.Id;
    Window.ProgramName := Entry.ProgramName;
    Insert(Window, Result, Length(Result));
  end;
end;

function TTaskBand.Metrics: TBandMetrics;
begin
  Result.Horizontal := IsHorizontal(FOptions.Edge);
  Result.Width := RectangleWidth(PixelBounds);
  Result.Height := RectangleHeight(PixelBounds);
  Result.Rows := FOptions.Rows;
  if not Result.Horizontal then
    Result.Rows := 1;
  if FOptions.SmallIcons then
  begin
    Result.ButtonThickness := Scaled(SmallButtonThickness);
    Result.IconButtonLength := Scaled(SmallIconButtonLength);
  end
  else
  begin
    Result.ButtonThickness := Scaled(ButtonThickness);
    Result.IconButtonLength := Scaled(IconButtonLength);
  end;
  Result.LeastCaptionedLength := Scaled(LeastCaptionedLength);
  Result.MostCaptionedLength := Scaled(MostCaptionedLength);
  Result.Gap := Scaled(Gap);
  Result.CaptionsWhenVertical := Result.Width >= Scaled(CaptionsWidth);
end;

function TTaskBand.GroupCount: LongInt;
begin
  Result := Length(FGroups);
end;

function TTaskBand.GroupProgram(Group: LongInt): string;
begin
  Result := FGroups[Group].ProgramName;
end;

function TTaskBand.GroupWindowIds(Group: LongInt): TLongWordArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(FGroups[Group].Windows));
  for Index := 0 to High(FGroups[Group].Windows) do
    Result[Index] := FGroups[Group].Windows[Index];
end;

function TTaskBand.GroupPinned(Group: LongInt): Boolean;
begin
  Result := FGroups[Group].Pinned;
end;

function TTaskBand.GroupCaption(Group: LongInt): string;
var
  Index: LongInt;
begin
  Index := IndexOfDesktopProgram(FGroups[Group].ProgramName);
  if Index >= 0 then
    Exit(DesktopPrograms[Index].Caption);
  if Length(FGroups[Group].Windows) > 0 then
  begin
    Index := FWindowList.IndexOf(FGroups[Group].Windows[0]);
    if Index >= 0 then
      Exit(FWindowList[Index].Title);
  end;
  Result := FGroups[Group].ProgramName;
end;

{ A task button's caption: the window's title, and that its program
  does not respond (the display server's ShellWindowNotResponding). }
function TaskTitle(const Entry: TTaskWindow): string;
begin
  if (Entry.Flags and ShellWindowNotResponding) <> 0 then
    Result := Entry.Title + ' (Not responding)'
  else
    Result := Entry.Title;
end;

function TTaskBand.LookOf(const Laid: TBandButton): TTaskButtonLook;
var
  Group: TTaskGroup;
  Index: LongInt;
  Place: LongInt;
  Entry: TTaskWindow;
  AllMinimized: Boolean;
begin
  Result := Default(TTaskButtonLook);
  Group := FGroups[Laid.Group];
  Result.ProgramIndex := IndexOfDesktopProgram(Group.ProgramName);
  Result.Captioned := Laid.Captioned;
  Result.Caption := GroupCaption(Laid.Group);
  if Laid.Window >= 0 then
  begin
    Index := FWindowList.IndexOf(Group.Windows[Laid.Window]);
    if Index < 0 then
      Exit;
    Entry := FWindowList[Index];
    Result.Caption := TaskTitle(Entry);
    Result.IconWindowId := Entry.Id;
    Result.IconVersion := Entry.IconVersion;
    Result.WindowCount := 1;
    Result.Active := (Entry.Flags and ShellWindowActive) <> 0;
    Result.Minimized := (Entry.Flags and ShellWindowMinimized) <> 0;
    Result.Attention := (Entry.Flags and ShellWindowAttention) <> 0;
    Result.ProgressState := Entry.ProgressState;
    Result.ProgressValue := Entry.ProgressValue;
    Result.OverlayName := FWindowList.OverlayOf(Entry.Id);
    Exit;
  end;
  Result.WindowCount := Length(Group.Windows);
  AllMinimized := Result.WindowCount > 0;
  for Place := 0 to High(Group.Windows) do
  begin
    Index := FWindowList.IndexOf(Group.Windows[Place]);
    if Index < 0 then
      Continue;
    Entry := FWindowList[Index];
    { Its first window's icon when its program has no picture here. }
    if (Place = 0) and (Result.ProgramIndex < 0) then
    begin
      Result.IconWindowId := Entry.Id;
      Result.IconVersion := Entry.IconVersion;
    end;
    if (Entry.Flags and ShellWindowActive) <> 0 then
      Result.Active := True;
    if (Entry.Flags and ShellWindowMinimized) = 0 then
      AllMinimized := False;
    if (Entry.Flags and ShellWindowAttention) <> 0 then
      Result.Attention := True;
    { The bar of the window with the most to show. }
    if Entry.ProgressState > Result.ProgressState then
    begin
      Result.ProgressState := Entry.ProgressState;
      Result.ProgressValue := Entry.ProgressValue;
    end;
    if Result.OverlayName = '' then
      Result.OverlayName := FWindowList.OverlayOf(Entry.Id);
  end;
  Result.Minimized := AllMinimized;
end;

procedure TTaskBand.MakeButtons;
var
  Index: LongInt;
  TaskButton: TTaskButton;
  Laid: TBandButton;
begin
  while ButtonCount > Length(FLayout) do
  begin
    TaskButton := Button(ButtonCount - 1);
    FButtons.Delete(ButtonCount - 1);
    TaskButton.Free;
  end;
  while ButtonCount < Length(FLayout) do
  begin
    TaskButton := TTaskButton.Create(Self);
    TaskButton.OnActivate := @ButtonActivate;
    TaskButton.OnMiddleClick := @ButtonMiddleClick;
    TaskButton.OnContextMenu := @ButtonContextMenu;
    TaskButton.OnDragMove := @ButtonDragMove;
    TaskButton.OnDragEnd := @ButtonDragEnd;
    TaskButton.OnDragUp := @ButtonDragUp;
    TaskButton.OnHover := @ButtonHover;
    FButtons.Add(TaskButton);
  end;
  for Index := 0 to High(FLayout) do
  begin
    Laid := FLayout[Index];
    TaskButton := Button(Index);
    TaskButton.Group := Laid.Group;
    TaskButton.Window := Laid.Window;
    TaskButton.ShowLook(LookOf(Laid));
    TaskButton.SetPixelBounds(OffsetRectangle(Laid.Bounds, PixelBounds.Left, PixelBounds.Top));
  end;
end;

procedure TTaskBand.Refresh;
var
  Groups: TTaskGroups;
begin
  Groups := GroupWindows(FOrder, FOptions.PinnedPrograms, GroupedWindows);
  FGroups := Groups;
  FLayout := LayOutBand(FGroups, FOptions.Combine, Metrics);
  MakeButtons;
  Invalidate;
  TellPlaces;
end;

procedure TTaskBand.Layout;
begin
  Refresh;
end;

{ The name a button's place is said under. }
function TTaskBand.ButtonPlaceName(Index: LongInt): string;
begin
  if Button(Index).Look.WindowCount = 1 then
    Result := 'task-' + Button(Index).Look.Caption
  else if Button(Index).Look.WindowCount > 1 then
    Result := 'group-' + GroupProgram(Button(Index).Group)
  else
    Result := 'pinned-' + GroupProgram(Button(Index).Group);
end;

procedure TTaskBand.TellPlaces;
var
  Index: LongInt;
  Place: TRectangle;
  Window: TWindow;
  Names: string;
  Places: string;
begin
  if Host = nil then
    Exit;
  Window := TWindow(Host.OwnerWindow);
  { Said again only when a button came, went or moved (the band is laid
    out again at every change of a window). }
  Places := Format('%d,%d', [Window.ScreenLeft, Window.ScreenTop]);
  for Index := 0 to ButtonCount - 1 do
  begin
    Place := Button(Index).PixelBounds;
    Places := Places + Format(' %s@%d,%d,%d,%d', [ButtonPlaceName(Index), Place.Left, Place.Top, Place.Right,
      Place.Bottom]);
  end;
  if Places = FToldPlaces then
    Exit;
  FToldPlaces := Places;
  Names := '';
  for Index := 0 to ButtonCount - 1 do
  begin
    Place := Button(Index).PixelBounds;
    SayPlace(ButtonPlaceName(Index), Window, (Place.Left + Place.Right) div 2, (Place.Top + Place.Bottom) div 2);
    Names := Names + ' ' + StringReplace(ButtonPlaceName(Index), ' ', '-', [rfReplaceAll]);
    if Button(Index).Look.WindowCount = 1 then
    begin
      Place := OffsetRectangle(Button(Index).IconBox, Place.Left, Place.Top);
      SayPlace('task-icon-' + Button(Index).Look.Caption, Window, (Place.Left + Place.Right) div 2,
        (Place.Top + Place.Bottom) div 2);
    end;
  end;
  { Every button there is now, in one line, when that changed. }
  if Names <> FToldButtons then
  begin
    FToldButtons := Names;
    Say('buttons' + Names);
  end;
end;

function TTaskBand.ButtonBounds(Group, Window: LongInt): TRectangle;
var
  Index: LongInt;
begin
  for Index := 0 to High(FLayout) do
    if (FLayout[Index].Group = Group) and ((FLayout[Index].Window = Window) or (FLayout[Index].Window < 0)) then
      Exit(FLayout[Index].Bounds);
  Result := MakeRectangle(0, 0, 0, 0);
end;

function TTaskBand.Animating: Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to ButtonCount - 1 do
    if Button(Index).Look.Attention or (Button(Index).Look.ProgressState = TaskbarProgressIndeterminate) then
      Exit(True);
  Result := False;
end;

procedure TTaskBand.Tick;
var
  Index: LongInt;
begin
  FPhase := (FPhase + 5) mod 100;
  if FPhase mod 20 = 0 then
    FFlashOn := not FFlashOn;
  for Index := 0 to ButtonCount - 1 do
  begin
    Button(Index).FlashOn := FFlashOn;
    Button(Index).Phase := FPhase;
  end;
end;

{ The place in group Group of its active window, or -1. }
function TTaskBand.ActiveWindowOf(Group: LongInt): LongInt;
var
  Place: LongInt;
  Index: LongInt;
begin
  for Place := 0 to High(FGroups[Group].Windows) do
  begin
    Index := FWindowList.IndexOf(FGroups[Group].Windows[Place]);
    if (Index >= 0) and ((FWindowList[Index].Flags and ShellWindowActive) <> 0) then
      Exit(Place);
  end;
  Result := -1;
end;

procedure TTaskBand.StartGroupProgram(Group: LongInt);
var
  Index: LongInt;
begin
  if (Group < 0) or (Group > High(FGroups)) then
    Exit;
  Index := IndexOfDesktopProgram(FGroups[Group].ProgramName);
  if Index >= 0 then
    StartDesktopProgram(Index)
  else if Pos('window-', FGroups[Group].ProgramName) <> 1 then
    StartCommand(FGroups[Group].ProgramName, '', GroupCaption(Group));
end;

procedure TTaskBand.ActivateGroup(Group: LongInt; StartAnew: Boolean);
var
  Active: LongInt;
  Windows: TLongWordArray;
  Next: LongWord;
begin
  if (Group < 0) or (Group > High(FGroups)) then
    Exit;
  Windows := GroupWindowIds(Group);
  if StartAnew or (Length(Windows) = 0) then
  begin
    StartGroupProgram(Group);
    Exit;
  end;
  Active := ActiveWindowOf(Group);
  if (Length(Windows) = 1) and (Active = 0) then
  begin
    ManageWindow(Windows[0], ManageMinimize);
    Exit;
  end;
  { The next of its windows after the active one; else the one used
    last (the window list keeps them in the order used). }
  if Active >= 0 then
    Next := Windows[(Active + 1) mod Length(Windows)]
  else
    Next := FWindowList.MostRecentlyActive(Windows);
  ManageWindow(Next, ManageActivate);
end;

procedure TTaskBand.ButtonActivate(Sender: TTaskButton; Modifiers: LongWord);
var
  Id: LongWord;
  Index: LongInt;
begin
  if (Modifiers and ModifierShift) <> 0 then
  begin
    Say('task-new ' + GroupProgram(Sender.Group));
    StartGroupProgram(Sender.Group);
    Exit;
  end;
  if Sender.Window < 0 then
  begin
    if Length(FGroups[Sender.Group].Windows) = 0 then
      Say('pinned-start ' + GroupProgram(Sender.Group));
    ActivateGroup(Sender.Group, False);
    Exit;
  end;
  Id := FGroups[Sender.Group].Windows[Sender.Window];
  Index := FWindowList.IndexOf(Id);
  if (Index >= 0) and ((FWindowList[Index].Flags and ShellWindowActive) <> 0) then
    ManageWindow(Id, ManageMinimize)
  else
    ManageWindow(Id, ManageActivate);
end;

procedure TTaskBand.ButtonMiddleClick(Sender: TTaskButton; Modifiers: LongWord);
begin
  Say('task-new ' + GroupProgram(Sender.Group));
  StartGroupProgram(Sender.Group);
end;

procedure TTaskBand.ButtonContextMenu(Sender: TTaskButton; X, Y: LongInt; Modifiers: LongWord);
var
  Kind: TTaskMenuKind;
begin
  Kind := TaskMenuProgram;
  if ((Modifiers and ModifierShift) <> 0) and (Length(FGroups[Sender.Group].Windows) > 0) then
    Kind := TaskMenuWindow;
  if Assigned(FOnMenu) then
    FOnMenu(Self, Kind, Sender.Group, Sender.Window, Sender.PixelBounds.Left - PixelBounds.Left + X,
      Sender.PixelBounds.Top - PixelBounds.Top + Y);
end;

procedure TTaskBand.ButtonDragUp(Sender: TTaskButton; Modifiers: LongWord);
begin
  if Assigned(FOnMenu) then
    FOnMenu(Self, TaskMenuProgram, Sender.Group, Sender.Window,
      (Sender.PixelBounds.Left + Sender.PixelBounds.Right) div 2 - PixelBounds.Left,
      Sender.PixelBounds.Top - PixelBounds.Top);
end;

{ A button dragged over another group's: its program takes that place
  in the band's order. }
procedure TTaskBand.ButtonDragMove(Sender: TTaskButton; X, Y: LongInt; Modifiers: LongWord);
var
  Target: LongInt;
  From: LongInt;
  To_: LongInt;
  Name: string;
begin
  if Assigned(FOnPreview) then
    FOnPreview(Self, -1, -1, MakeRectangle(0, 0, 0, 0), False);
  Target := ButtonAtPoint(FLayout, Sender.PixelBounds.Left - PixelBounds.Left + X,
    Sender.PixelBounds.Top - PixelBounds.Top + Y);
  if (Target < 0) or (FLayout[Target].Group = Sender.Group) then
    Exit;
  Name := GroupProgram(Sender.Group);
  From := IndexOfText(FOrder, Name);
  To_ := IndexOfText(FOrder, GroupProgram(FLayout[Target].Group));
  if (From < 0) or (To_ < 0) then
    Exit;
  MoveText(FOrder, From, To_);
  Refresh;
  { The pressed button is the one at the new place now: it keeps the
    drag (the pointer stays captured by the button pressed). }
  Sender.Group := IndexOfGroup(FGroups, Name);
end;

function JoinTexts(const Texts: TStringArray): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Texts) do
  begin
    if Index > 0 then
      Result := Result + ' ';
    Result := Result + Texts[Index];
  end;
end;

procedure TTaskBand.ButtonDragEnd(Sender: TTaskButton; X, Y: LongInt; Modifiers: LongWord);
var
  Pinned: TStringArray;
  Index: LongInt;
  Reordered: Boolean;
begin
  Pinned := PinnedInBandOrder(FOrder, FOptions.PinnedPrograms);
  Reordered := Length(Pinned) <> Length(FOptions.PinnedPrograms);
  for Index := 0 to High(Pinned) do
    if not Reordered and (Pinned[Index] <> FOptions.PinnedPrograms[Index]) then
      Reordered := True;
  Say('task-order ' + JoinTexts(FOrder));
  if not Reordered then
  begin
    Refresh;
    Exit;
  end;
  FOptions.PinnedPrograms := Pinned;
  WritePinnedPrograms(Pinned);
  Refresh;
  if Assigned(FOnPinnedChanged) then
    FOnPinnedChanged(Self);
end;

procedure TTaskBand.ButtonHover(Sender: TTaskButton; Hovering: Boolean);
begin
  if Sender.Dragging then
    Exit;
  if Assigned(FOnPreview) then
    FOnPreview(Self, Sender.Group, Sender.Window, OffsetRectangle(Sender.PixelBounds, -PixelBounds.Left,
      -PixelBounds.Top), Hovering);
end;

function TTaskBand.IsPinned(const ProgramName: string): Boolean;
begin
  Result := IndexOfText(FOptions.PinnedPrograms, ProgramName) >= 0;
end;

procedure TTaskBand.SetPinned(const ProgramName: string; Pinned: Boolean);
var
  Place: LongInt;
  Index: LongInt;
begin
  if Pinned = IsPinned(ProgramName) then
    Exit;
  if Pinned then
  begin
    { Where its button is now, among the pinned ones before it. }
    Place := 0;
    Index := IndexOfText(FOrder, ProgramName);
    while (Index > 0) do
    begin
      Dec(Index);
      if IsPinned(FOrder[Index]) then
        Inc(Place);
    end;
    AddText(FOptions.PinnedPrograms, ProgramName, Place);
    Say('pinned ' + ProgramName);
  end
  else
  begin
    RemoveText(FOptions.PinnedPrograms, ProgramName);
    Say('unpinned ' + ProgramName);
  end;
  WritePinnedPrograms(FOptions.PinnedPrograms);
  Refresh;
  if Assigned(FOnPinnedChanged) then
    FOnPinnedChanged(Self);
end;

end.
