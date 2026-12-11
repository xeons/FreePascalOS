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
  The Start menu's right column, on the frame: the account picture at
  the top - the user's (~/.face.ico) or the theme's person, changing to
  the icon of the place under the pointer - then the places
  (Desktop.StartPlaces) in their groups, a place shown as a menu with an
  arrow at its right.

  It shows a program's recent item list instead while one is open
  (ShowRecentList): on a pane like the program pane, "Pinned" and its
  items, then "Recent" and its items; the item under the pointer shows
  a pin at its right, which pins it to the list (or unpins it) instead
  of opening it.
}
unit Desktop.StartPlacesPane;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Desktop.StartMenuOptions,
  Desktop.RecentItemLists;

type
  TPlacesPaneEvent = procedure(Index: LongInt) of object;
  TPlacesPaneMenuEvent = procedure(Index: LongInt; X, Y: LongInt) of object;
  TRecentEntryEvent = procedure(Index: LongInt; OnPin: Boolean) of object;

  TStartPlacesPane = class(TControl)
  private
    FPlaces: array of TStartPlace;
    FDisplays: array of TPlaceDisplay;
    FBreakBefore: array of Boolean;
    FHot: LongInt;
    FPicture: string;
    FShowingList: Boolean;
    FListProgram: string;
    FEntries: TRecentEntries;
    FHotEntry: LongInt;
    FPinHot: Boolean;
    FOnPlaceChosen: TPlacesPaneEvent;
    FOnPlaceHot: TPlacesPaneEvent;
    FOnPlaceMenu: TPlacesPaneMenuEvent;
    FOnEntryChosen: TRecentEntryEvent;
    FOnEntryMenu: TPlacesPaneMenuEvent;
    function PictureBox: TRectangle;
    function PlacesTop: LongInt;
    function PlaceAt(Y: LongInt): LongInt;
    function EntryAt(Y: LongInt): LongInt;
    function PinBox(Index: LongInt): TRectangle;
    procedure SetHot(Index: LongInt);
    procedure PaintPlaces(var Canvas: TCanvas);
    procedure PaintList(var Canvas: TCanvas);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure PointerLeave; override;
  public
    constructor Create(AParent: TControl); override;
    { The places shown, as the options say (hidden ones and those the
      system lacks left out). }
    procedure ShowPlaces(const Options: TStartMenuOptions);
    procedure ShowRecentList(const ProgramName: string; const Entries: TRecentEntries);
    procedure ShowPlacesAgain;
    function PlaceCount: LongInt;
    function PlaceOf(Index: LongInt): TStartPlace;
    function DisplayOf(Index: LongInt): TPlaceDisplay;
    function PlaceBox(Index: LongInt): TRectangle;
    function EntryBox(Index: LongInt): TRectangle;
    { The height the places need. }
    function NeededHeight: LongInt;
    { The keys: the next place or item Step away (wrapping). }
    procedure StepHot(Step: LongInt);
    procedure SetHotEntry(Index: LongInt);
    property HotIndex: LongInt read FHot;
    property HotEntry: LongInt read FHotEntry;
    property ShowingList: Boolean read FShowingList;
    property ListProgram: string read FListProgram;
    property Entries: TRecentEntries read FEntries;
    property OnPlaceChosen: TPlacesPaneEvent read FOnPlaceChosen write FOnPlaceChosen;
    { The place under the pointer changed (-1: none). }
    property OnPlaceHot: TPlacesPaneEvent read FOnPlaceHot write FOnPlaceHot;
    property OnPlaceMenu: TPlacesPaneMenuEvent read FOnPlaceMenu write FOnPlaceMenu;
    property OnEntryChosen: TRecentEntryEvent read FOnEntryChosen write FOnEntryChosen;
    property OnEntryMenu: TPlacesPaneMenuEvent read FOnEntryMenu write FOnEntryMenu;
  end;

{ The account picture: the user's icon file, or the theme's person. }
function AccountPictureName: string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.FileNames,
  Controls.IconTheme,
  Controls.OutlinedParts,
  Configuration.ProgramMenuLists,
  Desktop.StartPlaces,
  Desktop.StartMenuLook,
  Desktop.StartTargets;

const
  { Logical units. }
  PictureSize = 48;
  PictureMargin = 6;
  PlaceHeight = 28;
  GroupGap = 9;
  EntryHeight = 24;
  HeadingHeight = 24;
  Inset = 4;

  { Where each group of places begins (a separator above it). }
  GroupStarts: set of TStartPlace = [PlaceComputer, PlaceControlPanel, PlaceRun];

function AccountPictureName: string;
var
  Path: string;
begin
  Path := CombinePath(HomeFolderPath, '.face.ico');
  if PathExists(PChar(Path)) then
    Result := Path
  else
    Result := 'app-contacts';
end;

constructor TStartPlacesPane.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FHot := -1;
  FHotEntry := -1;
  FPicture := AccountPictureName;
end;

procedure TStartPlacesPane.ShowPlaces(const Options: TStartMenuOptions);
var
  Place: TStartPlace;
  Count: LongInt;
  GroupPending: Boolean;
begin
  FPlaces := nil;
  FDisplays := nil;
  FBreakBefore := nil;
  Count := 0;
  GroupPending := False;
  for Place := Low(TStartPlace) to High(TStartPlace) do
  begin
    if Place in GroupStarts then
      GroupPending := True;
    if not PlaceShown(Options, Place) or not PlaceAvailable(Place) then
      Continue;
    SetLength(FPlaces, Count + 1);
    SetLength(FDisplays, Count + 1);
    SetLength(FBreakBefore, Count + 1);
    FPlaces[Count] := Place;
    FDisplays[Count] := AllowedDisplay(Place, Options.Places[Place]);
    FBreakBefore[Count] := GroupPending and (Count > 0);
    GroupPending := False;
    Inc(Count);
  end;
  FPicture := AccountPictureName;
  ShowPlacesAgain;
end;

procedure TStartPlacesPane.ShowRecentList(const ProgramName: string; const Entries: TRecentEntries);
begin
  FShowingList := True;
  FListProgram := ProgramName;
  FEntries := Entries;
  FHotEntry := -1;
  FPinHot := False;
  FHot := -1;
  Invalidate;
end;

procedure TStartPlacesPane.ShowPlacesAgain;
begin
  FShowingList := False;
  FListProgram := '';
  FEntries := nil;
  FHotEntry := -1;
  FHot := -1;
  FPicture := AccountPictureName;
  Invalidate;
end;

function TStartPlacesPane.PlaceCount: LongInt;
begin
  Result := Length(FPlaces);
end;

function TStartPlacesPane.PlaceOf(Index: LongInt): TStartPlace;
begin
  Result := FPlaces[Index];
end;

function TStartPlacesPane.DisplayOf(Index: LongInt): TPlaceDisplay;
begin
  Result := FDisplays[Index];
end;

function TStartPlacesPane.PictureBox: TRectangle;
var
  Side: LongInt;
begin
  Side := Scaled(PictureSize + 2 * Inset);
  Result := MakeRectangle((RectangleWidth(PixelBounds) - Side) div 2, Scaled(PictureMargin), Side, Side);
end;

function TStartPlacesPane.PlacesTop: LongInt;
begin
  Result := PictureBox.Bottom + Scaled(PictureMargin + 4);
end;

function TStartPlacesPane.PlaceBox(Index: LongInt): TRectangle;
var
  Top: LongInt;
  Row: LongInt;
begin
  Top := PlacesTop;
  for Row := 0 to Index do
  begin
    if FBreakBefore[Row] then
      Inc(Top, Scaled(GroupGap));
    if Row < Index then
      Inc(Top, Scaled(PlaceHeight));
  end;
  Result := MakeRectangle(0, Top, RectangleWidth(PixelBounds), Scaled(PlaceHeight));
end;

function TStartPlacesPane.NeededHeight: LongInt;
var
  Index: LongInt;
begin
  Result := PictureSize + 2 * Inset + 2 * PictureMargin + 4;
  for Index := 0 to High(FPlaces) do
  begin
    Inc(Result, PlaceHeight);
    if FBreakBefore[Index] then
      Inc(Result, GroupGap);
  end;
end;

function TStartPlacesPane.PlaceAt(Y: LongInt): LongInt;
var
  Index: LongInt;
  Box: TRectangle;
begin
  for Index := 0 to High(FPlaces) do
  begin
    Box := PlaceBox(Index);
    if (Y >= Box.Top) and (Y < Box.Bottom) then
      Exit(Index);
  end;
  Result := -1;
end;

{ The list's rows: a heading before the pinned items and one before the
  recent ones. Row R of the list is entry EntryOfRow(R), or a heading. }
function HeadingBefore(const Entries: TRecentEntries; Index: LongInt): Boolean;
begin
  Result := (Index = 0) or (Entries[Index].Kind <> Entries[Index - 1].Kind);
end;

function TStartPlacesPane.EntryBox(Index: LongInt): TRectangle;
var
  Top: LongInt;
  Row: LongInt;
begin
  Top := Scaled(Inset);
  for Row := 0 to Index do
  begin
    if HeadingBefore(FEntries, Row) then
      Inc(Top, Scaled(HeadingHeight));
    if Row < Index then
      Inc(Top, Scaled(EntryHeight));
  end;
  Result := MakeRectangle(Scaled(Inset), Top, RectangleWidth(PixelBounds) - 2 * Scaled(Inset), Scaled(EntryHeight));
end;

function TStartPlacesPane.EntryAt(Y: LongInt): LongInt;
var
  Index: LongInt;
  Box: TRectangle;
begin
  for Index := 0 to High(FEntries) do
  begin
    Box := EntryBox(Index);
    if (Y >= Box.Top) and (Y < Box.Bottom) then
      Exit(Index);
  end;
  Result := -1;
end;

function TStartPlacesPane.PinBox(Index: LongInt): TRectangle;
var
  Box: TRectangle;
begin
  Box := EntryBox(Index);
  Result := MakeRectangle(Box.Right - RectangleHeight(Box), Box.Top, RectangleHeight(Box), RectangleHeight(Box));
end;

procedure TStartPlacesPane.SetHot(Index: LongInt);
begin
  if Index = FHot then
    Exit;
  FHot := Index;
  if Index >= 0 then
    FPicture := PlaceIconName(FPlaces[Index])
  else
    FPicture := AccountPictureName;
  Invalidate;
  if Assigned(FOnPlaceHot) then
    FOnPlaceHot(Index);
end;

procedure TStartPlacesPane.SetHotEntry(Index: LongInt);
begin
  if Index = FHotEntry then
    Exit;
  FHotEntry := Index;
  FPinHot := False;
  Invalidate;
end;

procedure TStartPlacesPane.StepHot(Step: LongInt);
var
  Count: LongInt;
  Next: LongInt;
begin
  if FShowingList then
    Count := Length(FEntries)
  else
    Count := Length(FPlaces);
  if Count = 0 then
    Exit;
  if FShowingList then
    Next := FHotEntry
  else
    Next := FHot;
  if Next < 0 then
  begin
    if Step > 0 then
      Next := 0
    else
      Next := Count - 1;
  end
  else
    Next := (Next + Step + Count) mod Count;
  if FShowingList then
    SetHotEntry(Next)
  else
    SetHot(Next);
end;

{ --- Painting --------------------------------------------------------------------- }

procedure TStartPlacesPane.PaintPlaces(var Canvas: TCanvas);
var
  Index: LongInt;
  Box: TRectangle;
  TextColor: TColor;
  Picture: TRectangle;
  Arrow: LongInt;
  Middle: LongInt;
  Step: LongInt;
begin
  Picture := PictureBox;
  PaintPictureFrame(Canvas, Picture);
  DrawThemeIcon(Canvas, FPicture, InflateRectangle(Picture, -Scaled(Inset)));
  for Index := 0 to High(FPlaces) do
  begin
    Box := PlaceBox(Index);
    if FBreakBefore[Index] then
      DrawFrameSeparator(Canvas, Scaled(8), RectangleWidth(PixelBounds) - Scaled(8), Box.Top - Scaled(GroupGap) div 2);
    TextColor := FrameTextColor;
    if Index = FHot then
      TextColor := PaintPlaceHot(Canvas, Box);
    DrawTextInBox(Canvas, ControlFace, PlaceCaption(FPlaces[Index]), MakeRectangle(Box.Left + Scaled(10), Box.Top,
      RectangleWidth(Box) - Scaled(28), RectangleHeight(Box)), AlignTextLeft, TextColor);
    if FDisplays[Index] = DisplayMenu then
    begin
      { A small arrow: the place opens a menu. }
      Arrow := Scaled(3);
      Middle := (Box.Top + Box.Bottom) div 2;
      for Step := 0 to Arrow - 1 do
        FillRectangle(Canvas, MakeRectangle(Box.Right - Scaled(12) + Step, Middle - Arrow + Step + 1, 1,
          2 * (Arrow - Step) - 1), TextColor);
    end;
  end;
end;

procedure TStartPlacesPane.PaintList(var Canvas: TCanvas);
var
  Index: LongInt;
  Box: TRectangle;
  TextColor: TColor;
  Heading: string;
  Icon: TRectangle;
  Side: LongInt;
begin
  PaintProgramPane(Canvas, MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds)));
  Side := Scaled(16);
  for Index := 0 to High(FEntries) do
  begin
    Box := EntryBox(Index);
    if HeadingBefore(FEntries, Index) then
    begin
      if FEntries[Index].Kind = RecentEntryPinned then
        Heading := 'Pinned'
      else
        Heading := 'Recent';
      DrawTextInBox(Canvas, ControlBoldFace, Heading, MakeRectangle(Box.Left + Scaled(6), Box.Top -
        Scaled(HeadingHeight), RectangleWidth(Box) - Scaled(12), Scaled(HeadingHeight)), AlignTextLeft,
        PaneQuietTextColor);
    end;
    TextColor := PaneTextColor;
    if Index = FHotEntry then
      TextColor := PaintProgramHot(Canvas, Box);
    Icon := MakeRectangle(Box.Left + Scaled(6), Box.Top + (RectangleHeight(Box) - Side) div 2, Side, Side);
    DrawThemeIcon(Canvas, FileIconName(FEntries[Index].Item.Target, False), Icon);
    DrawTextInBox(Canvas, ControlFace, ShownTitle(FEntries[Index].Item), MakeRectangle(Icon.Right + Scaled(6),
      Box.Top, Box.Right - Icon.Right - Scaled(6) - RectangleHeight(Box), RectangleHeight(Box)), AlignTextLeft,
      TextColor);
    if Index = FHotEntry then
    begin
      Icon := PinBox(Index);
      Icon := MakeRectangle(Icon.Left + (RectangleWidth(Icon) - Side) div 2, Icon.Top + (RectangleHeight(Icon) - Side)
        div 2, Side, Side);
      if FPinHot then
        DrawRoundedOutline(Canvas, InflateRectangle(Icon, Scaled(3)), Scaled(4), OutlineWidth, TextColor);
      if FEntries[Index].Kind = RecentEntryPinned then
        DrawThemeIcon(Canvas, 'action-unpin', Icon)
      else
        DrawThemeIcon(Canvas, 'action-pin', Icon);
    end;
  end;
  if Length(FEntries) = 0 then
    DrawTextInBox(Canvas, ControlFace, 'Nothing opened lately.', MakeRectangle(Scaled(10), Scaled(Inset),
      RectangleWidth(PixelBounds) - Scaled(20), Scaled(HeadingHeight)), AlignTextLeft, PaneQuietTextColor);
end;

procedure TStartPlacesPane.Paint(var Canvas: TCanvas);
begin
  if FShowingList then
    PaintList(Canvas)
  else
    PaintPlaces(Canvas);
end;

{ --- The pointer ------------------------------------------------------------------ }

procedure TStartPlacesPane.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Index: LongInt;
  PinHot: Boolean;
begin
  if not FShowingList then
  begin
    SetHot(PlaceAt(Y));
    Exit;
  end;
  Index := EntryAt(Y);
  PinHot := (Index >= 0) and RectangleContainsPoint(PinBox(Index), X, Y);
  if (Index = FHotEntry) and (PinHot = FPinHot) then
    Exit;
  FHotEntry := Index;
  FPinHot := PinHot;
  Invalidate;
end;

procedure TStartPlacesPane.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
begin
  if FShowingList then
  begin
    Index := EntryAt(Y);
    if Index < 0 then
      Exit;
    if (Button = ButtonRight) and Assigned(FOnEntryMenu) then
      FOnEntryMenu(Index, X, Y)
    else if (Button = ButtonLeft) and Assigned(FOnEntryChosen) then
      FOnEntryChosen(Index, RectangleContainsPoint(PinBox(Index), X, Y));
    Exit;
  end;
  Index := PlaceAt(Y);
  if Index < 0 then
    Exit;
  if (Button = ButtonRight) and Assigned(FOnPlaceMenu) then
    FOnPlaceMenu(Index, X, Y)
  else if (Button = ButtonLeft) and Assigned(FOnPlaceChosen) then
    FOnPlaceChosen(Index);
end;

procedure TStartPlacesPane.PointerLeave;
begin
  if not FShowingList then
    SetHot(-1);
end;

end.
