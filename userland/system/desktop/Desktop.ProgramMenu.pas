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
  A program's menu, from a right click on its taskbar button (or a drag
  up from it): what the program opened, pinned, often and lately, its
  tasks, and the program itself, pinning it and closing its windows
  (the rows: Desktop.ProgramMenuRows; the lists:
  Configuration.ProgramMenus).

  A pop-up like a menu, next to the taskbar: the row under the pointer
  is highlighted; an item's row shows a pin at its right while the
  pointer is on it, which pins the item to the top of the menu (or
  unpins a pinned one) instead of opening it. Opening an item starts
  the program with it (notepad FILE, files FOLDER, browser ADDRESS), a
  task with its arguments. Escape or a press outside closes it.

  It says "program-menu PROGRAM" when it opens, "place menu-TEXT X Y"
  for each row, and "program-menu-chose TEXT" for what is chosen.
}
unit Desktop.ProgramMenu;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.Window,
  Controls.Popups,
  Desktop.ProgramMenuRows;

type
  TProgramPinEvent = procedure(const ProgramName: string; Pinned: Boolean) of object;

  TProgramMenu = class(TPopupWindow)
  private
    FProgramName: string;
    FWindows: array of LongWord;
    FRows: TMenuRows;
    FHot: LongInt;
    FPinHot: Boolean;
    FOnPinChanged: TProgramPinEvent;
    function RowTop(Index: LongInt): LongInt;
    function RowHeight(Kind: TMenuRowKind): LongInt;
    function RowAt(Y: LongInt): LongInt;
    function PinBox(Index: LongInt): TRectangle;
    procedure Choose(Index: LongInt; OnPin: Boolean);
    procedure PaintMenu(Sender: TControl; var Canvas: TCanvas);
    procedure TellPlaces;
  protected
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure KeyDown(Code, Character, Modifiers: LongWord); override;
  public
    { The menu of ProgramName (shown as Caption; Pinned on the taskbar;
      with Windows), opening from Anchor on the taskbar (screen logical
      units). }
    constructor CreateProgramMenu(AOwner: TControlWindow; const ProgramName, Caption: string; Pinned: Boolean;
      const Windows: array of LongWord; const Anchor: TRectangle);
    procedure Open;
    property OnPinChanged: TProgramPinEvent read FOnPinChanged write FOnPinChanged;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Colors,
  Drawing.Bevels,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Windowing.Shell,
  Controls.Text,
  Controls.Keys,
  Controls.IconTheme,
  Configuration.ProgramMenuLists,
  Configuration.ProgramMenus,
  Desktop.Programs,
  Desktop.TaskbarPlace,
  Desktop.Report;

const
  { Logical units. }
  MenuWidth = 300;
  ItemHeight = 24;
  HeadingHeight = 22;
  SeparatorHeight = 9;
  Padding = 4;
  IconSize = 16;
  TextIndent = 30;

function MenuHeight(const Rows: TMenuRows): LongInt;
var
  Index: LongInt;
begin
  Result := 2 * Padding;
  for Index := 0 to High(Rows) do
    case Rows[Index].Kind of
      RowHeading:
        Inc(Result, HeadingHeight);
      RowSeparator:
        Inc(Result, SeparatorHeight);
    else
      Inc(Result, ItemHeight);
    end;
end;

constructor TProgramMenu.CreateProgramMenu(AOwner: TControlWindow; const ProgramName, Caption: string;
  Pinned: Boolean; const Windows: array of LongWord; const Anchor: TRectangle);
var
  Index: LongInt;
  ProgramIcon: string;
  Left: LongInt;
  Top: LongInt;
  Height: LongInt;
begin
  FProgramName := ProgramName;
  SetLength(FWindows, Length(Windows));
  for Index := 0 to High(Windows) do
    FWindows[Index] := Windows[Index];
  ProgramIcon := '';
  Index := IndexOfDesktopProgram(ProgramName);
  if Index >= 0 then
    ProgramIcon := DesktopPrograms[Index].ThemeIconName;
  FRows := BuildMenuRows(Caption, ProgramIcon, Pinned, Length(Windows), PinnedItems(ProgramName),
    FrequentItems(ProgramName), RecentItems(ProgramName), ProgramTasks(ProgramName));
  FHot := -1;
  Height := MenuHeight(FRows);
  PlaceNextToTaskbar(Anchor, MenuWidth, Height, Left, Top);
  inherited CreatePopup(AOwner, Left, Top, MenuWidth, Height);
  Root.OnPaint := @PaintMenu;
end;

function TProgramMenu.RowHeight(Kind: TMenuRowKind): LongInt;
begin
  case Kind of
    RowHeading:
      Result := Scaled(HeadingHeight);
    RowSeparator:
      Result := Scaled(SeparatorHeight);
  else
    Result := Scaled(ItemHeight);
  end;
end;

function TProgramMenu.RowTop(Index: LongInt): LongInt;
var
  Row: LongInt;
begin
  Result := Scaled(Padding);
  for Row := 0 to Index - 1 do
    Inc(Result, RowHeight(FRows[Row].Kind));
end;

function TProgramMenu.RowAt(Y: LongInt): LongInt;
var
  Index: LongInt;
  Top: LongInt;
begin
  Top := Scaled(Padding);
  for Index := 0 to High(FRows) do
  begin
    if (Y >= Top) and (Y < Top + RowHeight(FRows[Index].Kind)) then
    begin
      if FRows[Index].Kind in [RowHeading, RowSeparator] then
        Exit(-1);
      Exit(Index);
    end;
    Inc(Top, RowHeight(FRows[Index].Kind));
  end;
  Result := -1;
end;

function TProgramMenu.PinBox(Index: LongInt): TRectangle;
var
  Height: LongInt;
begin
  Height := RowHeight(FRows[Index].Kind);
  Result := MakeRectangle(PixelWidth - Scaled(Padding) - Height, RowTop(Index), Height, Height);
end;

procedure TProgramMenu.PaintMenu(Sender: TControl; var Canvas: TCanvas);
var
  Index: LongInt;
  Top: LongInt;
  Height: LongInt;
  Row: TRectangle;
  TextBox: TRectangle;
  Icon: TRectangle;
  TextColor: TColor;
  Side: LongInt;
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), Theme.Menu);
  DrawBevel(Canvas, MakeRectangle(0, 0, PixelWidth, PixelHeight), RaisedThemeBevel);
  Side := Scaled(IconSize);
  for Index := 0 to High(FRows) do
  begin
    Top := RowTop(Index);
    Height := RowHeight(FRows[Index].Kind);
    Row := MakeRectangle(Scaled(Padding), Top, PixelWidth - 2 * Scaled(Padding), Height);
    case FRows[Index].Kind of
      RowHeading:
        DrawTextInBox(Canvas, ControlBoldFace, FRows[Index].Text, MakeRectangle(Row.Left + Scaled(6), Top,
          RectangleWidth(Row) - Scaled(6), Height), AlignTextLeft, Theme.Shadow);
      RowSeparator:
        begin
          FillRectangle(Canvas, MakeRectangle(Row.Left + Scaled(4), Top + Height div 2 - 1, RectangleWidth(Row) -
            Scaled(8), 1), Theme.Shadow);
          FillRectangle(Canvas, MakeRectangle(Row.Left + Scaled(4), Top + Height div 2, RectangleWidth(Row) -
            Scaled(8), 1), Theme.Highlight);
        end;
    else
      TextColor := Theme.MenuText;
      if Index = FHot then
      begin
        FillRectangle(Canvas, Row, Theme.MenuSelection);
        TextColor := Theme.MenuSelectionText;
      end;
      Icon := MakeRectangle(Row.Left + Scaled(6), Top + (Height - Side) div 2, Side, Side);
      if FRows[Index].IconName <> '' then
        DrawThemeIcon(Canvas, FRows[Index].IconName, Icon);
      TextBox := MakeRectangle(Row.Left + Scaled(TextIndent), Top, RectangleWidth(Row) - Scaled(TextIndent) - Height,
        Height);
      DrawTextInBox(Canvas, ControlFace, FRows[Index].Text, TextBox, AlignTextLeft, TextColor);
      { The pin of the item under the pointer. }
      if (Index = FHot) and IsItemRow(FRows[Index].Kind) then
      begin
        Icon := PinBox(Index);
        Icon := MakeRectangle(Icon.Left + (Height - Side) div 2, Icon.Top + (Height - Side) div 2, Side, Side);
        if FPinHot then
          DrawRectangleOutline(Canvas, InflateRectangle(Icon, Scaled(2)), TextColor);
        if FRows[Index].Kind = RowPinnedItem then
          DrawThemeIcon(Canvas, 'action-unpin', Icon)
        else
          DrawThemeIcon(Canvas, 'action-pin', Icon);
      end;
    end;
  end;
end;

procedure TProgramMenu.Open;
begin
  Popup;
  Say('program-menu ' + FProgramName);
  TellPlaces;
end;

procedure TProgramMenu.TellPlaces;
var
  Index: LongInt;
  Top: LongInt;
begin
  PrepareToReceive;
  for Index := 0 to High(FRows) do
    if not (FRows[Index].Kind in [RowHeading, RowSeparator]) then
    begin
      Top := RowTop(Index) + RowHeight(FRows[Index].Kind) div 2;
      SayPlace('menu-' + LowerCase(FRows[Index].Text), Self, Scaled(60), Top);
      if IsItemRow(FRows[Index].Kind) then
        SayPlace('menu-pin-' + LowerCase(FRows[Index].Text), Self, (PinBox(Index).Left + PinBox(Index).Right) div 2,
          Top);
    end;
end;

procedure TProgramMenu.PointerMove(X, Y: LongInt; Buttons: LongWord);
var
  Hot: LongInt;
  PinHot: Boolean;
begin
  inherited PointerMove(X, Y, Buttons);
  Hot := -1;
  if ContainsPixel(X, Y) then
    Hot := RowAt(Y);
  PinHot := (Hot >= 0) and IsItemRow(FRows[Hot].Kind) and RectangleContainsPoint(PinBox(Hot), X, Y);
  if (Hot = FHot) and (PinHot = FPinHot) then
    Exit;
  FHot := Hot;
  FPinHot := PinHot;
  Invalidate;
end;

procedure TProgramMenu.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Index: LongInt;
begin
  inherited PointerUp(X, Y, Button);
  if Closing or not ContainsPixel(X, Y) or not (Button in [ButtonLeft, ButtonRight]) then
    Exit;
  Index := RowAt(Y);
  if Index < 0 then
    Exit;
  Choose(Index, IsItemRow(FRows[Index].Kind) and RectangleContainsPoint(PinBox(Index), X, Y));
end;

procedure TProgramMenu.KeyDown(Code, Character, Modifiers: LongWord);
var
  Step: LongInt;
  Next: LongInt;
begin
  if (Code = KeyArrowUp) or (Code = KeyArrowDown) then
  begin
    if Code = KeyArrowUp then
      Step := -1
    else
      Step := 1;
    Next := FHot;
    repeat
      Next := Next + Step;
      if Next < 0 then
        Next := High(FRows)
      else if Next > High(FRows) then
        Next := 0;
    until not (FRows[Next].Kind in [RowHeading, RowSeparator]) or (Next = FHot);
    FHot := Next;
    FPinHot := False;
    Invalidate;
    Exit;
  end;
  if ((Code = KeyEnter) or (Code = KeySpace)) and (FHot >= 0) then
  begin
    Choose(FHot, False);
    Exit;
  end;
  if Code = KeyEscape then
  begin
    Dismiss;
    Exit;
  end;
  inherited KeyDown(Code, Character, Modifiers);
end;

{ Starts the program with Argument ('' for none). }
procedure StartProgramWith(const ProgramName, Argument: string);
var
  Index: LongInt;
  Caption: string;
begin
  Caption := ProgramName;
  Index := IndexOfDesktopProgram(ProgramName);
  if Index >= 0 then
    Caption := DesktopPrograms[Index].Caption;
  if (Argument = '') and (Index >= 0) then
    StartDesktopProgram(Index)
  else
    StartCommand(ProgramName, Argument, Caption);
end;

procedure TProgramMenu.Choose(Index: LongInt; OnPin: Boolean);
var
  Row: TMenuRow;
  Window: LongInt;
  Name: string;
  Handler: TProgramPinEvent;
begin
  Row := FRows[Index];
  Name := FProgramName;
  Handler := FOnPinChanged;
  Say('program-menu-chose ' + LowerCase(Row.Text));
  Dismiss;
  if OnPin then
  begin
    if Row.Kind = RowPinnedItem then
      UnpinItem(Name, Row.Target)
    else
      PinItem(Name, ProgramMenuItem(Row.Target, Row.Text));
    Exit;
  end;
  case Row.Kind of
    RowPinnedItem, RowFrequentItem, RowRecentItem, RowTask:
      StartProgramWith(Name, Row.Target);
    RowStartProgram:
      StartProgramWith(Name, '');
    RowPinProgram, RowUnpinProgram:
      if Assigned(Handler) then
        Handler(Name, Row.Kind = RowPinProgram);
    RowCloseWindows:
      for Window := 0 to High(FWindows) do
        ManageWindow(FWindows[Window], ManageClose);
  end;
end;

end.
