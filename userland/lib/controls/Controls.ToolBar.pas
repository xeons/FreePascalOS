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
  Toolbars: a strip of flat buttons along the top of a window.

  A tool button shows its picture from its own image list or the
  toolbar's (Images, ImageIndex), IconSize logical units across, and
  its text beside it or below it (CaptionBelow; either may be left out,
  or OnPaint may draw it); a hint (Hint) says what it does. It looks
  raised while the pointer is over it, pressed while held, and clicks
  when let go on it, or on Alt and its mnemonic ("&Bold"). A toggle
  button stays down until clicked again (Down). Other controls (an edit box, a combo box)
  go in line with the buttons (AddControl). Separators are gaps
  with an etched line.

  A button added without a width is as wide as its picture and text
  need, measured again whenever the toolbar is laid out (the scale or
  the text face changed, its Text or picture changed): when it needs
  another width, it grows or shrinks and what comes after it moves
  along, so a caption is never cut short. A button whose picture and
  text need more than a button's usual height (CaptionBelow, a large
  IconSize) is made that tall, as far as the toolbar's height allows,
  in the middle of it; back to the usual height when it no longer
  needs more.

  A button may drop a menu down (DropDownMenu, filled in OnDropDown):
  DropDownOnHold clicks as usual but opens the menu when held for a
  moment or right-clicked (a browser's Back and Forward with their
  history); DropDownArrow is a split button whose narrow arrow part
  opens it; DropDownWhole opens it on any press (a menu button, a
  bookmarks folder).
}
unit Controls.ToolBar;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  Controls.ImageList,
  Controls.Menus,
  Controls.Timers;

type
  TToolDropDownKind = (DropDownNone, DropDownOnHold, DropDownArrow, DropDownWhole);

  TToolButton = class(TControl)
  private
    FHovered: Boolean;
    FHeld: Boolean;
    FIsToggle: Boolean;
    FDown: Boolean;
    FIsSeparator: Boolean;
    FImageIndex: LongInt;
    FImages: TImageList;
    FIconSize: LongInt;
    FCaptionBelow: Boolean;
    FDropDownKind: TToolDropDownKind;
    FDropDownMenu: TMenuItem;
    FOnDropDown: TControlEvent;
    FHoldTimer: TTimer;
    FBadgeText: string;
    { Added without a width: sized to what it shows. }
    FAutoWidth: Boolean;
    { Made taller than ButtonHeight by its toolbar for what it shows. }
    FTallerForContent: Boolean;
    procedure SetDown(Value: Boolean);
    procedure SetBadgeText(const Value: string);
    procedure PaintBadge(var Canvas: TCanvas; const ImageBox: TRectangle);
    procedure SetImageIndex(Value: LongInt);
    procedure SetImages(Value: TImageList);
    procedure SetIconSize(Value: LongInt);
    procedure SetCaptionBelow(Value: Boolean);
    procedure SetDropDownKind(Value: TToolDropDownKind);
    procedure SetIsSeparator(Value: Boolean);
    function PictureList: TImageList;
    function ArrowWidth: LongInt;
    function InArrow(X: LongInt): Boolean;
    procedure HoldTimerFired(Sender: TTimer);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerEnter; override;
    procedure PointerLeave; override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); override;
    procedure ContextMenu(X, Y: LongInt; FromKeyboard: Boolean); override;
    procedure TextChanged; override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    function MatchesMnemonic(Character: LongWord): Boolean; override;
    procedure ActivateMnemonic(Character: LongWord); override;
    { What its picture, text and arrow need (logical units). }
    function PreferredSize: TSize; override;
    { Opens its menu under it (after OnDropDown), as a press would. }
    procedure OpenDropDown;
    property IsToggle: Boolean read FIsToggle write FIsToggle;
    property Down: Boolean read FDown write SetDown;
    property IsSeparator: Boolean read FIsSeparator write SetIsSeparator;
    { Its picture in Images (-1, the default: none). }
    property ImageIndex: LongInt read FImageIndex write SetImageIndex;
    { Its own pictures (shared, not owned); nil: the toolbar's. }
    property Images: TImageList read FImages write SetImages;
    { How large its picture is drawn, logical units (16 unless set). }
    property IconSize: LongInt read FIconSize write SetIconSize;
    { The text under the picture rather than beside it. }
    property CaptionBelow: Boolean read FCaptionBelow write SetCaptionBelow;
    property DropDownKind: TToolDropDownKind read FDropDownKind write SetDropDownKind;
    { The menu it drops down (not owned). }
    property DropDownMenu: TMenuItem read FDropDownMenu write FDropDownMenu;
    { The menu is about to drop down: fill it. }
    property OnDropDown: TControlEvent read FOnDropDown write FOnDropDown;
    { A short text on the picture's lower corner (a count); '' none. }
    property BadgeText: string read FBadgeText write SetBadgeText;
  end;

  TToolBar = class(TControl)
  private
    FNextLeft: LongInt;
    FImages: TImageList;
    procedure SetImages(Value: TImageList);
    function AutomaticWidth(Button: TToolButton): LongInt;
    function AppendButton(const AText: string; ImageIndex, Width: LongInt; AOnClick: TControlEvent): TToolButton;
    procedure FitAutomaticButtons;
    procedure FitButtonHeights;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure Layout; override;
  public
    constructor Create(AParent: TControl); override;
    { A button of Width logical units after the last (0: as wide as its
      text needs). }
    function AddButton(const AText: string; Width: LongInt; AOnClick: TControlEvent = nil): TToolButton;
    { The same with picture ImageIndex of Images, and a hint (Width 0: as
      wide as the picture and its text need). }
    function AddImageButton(ImageIndex: LongInt; const AText, AHint: string; Width: LongInt;
      AOnClick: TControlEvent = nil): TToolButton;
    procedure AddSeparator;
    { Puts Control (made with the toolbar as its parent: an edit box, a
      combo box, a label) after the last item, Width logical units wide
      (0: its preferred width), as tall as it would like (at most the
      toolbar's room) and centred across the toolbar. }
    procedure AddControl(Control: TControl; Width: LongInt);
    function PreferredSize: TSize; override;
    { The buttons' pictures (shared: the toolbar does not own it). }
    property Images: TImageList read FImages write SetImages;
  end;

implementation

uses
  Math,
  Abi.SystemCalls,
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Icons,
  Controls.Text,
  Controls.Window,
  Controls.LayoutRules,
  Controls.Painting,
  Controls.OutlinedParts;

const
  { Logical units either side of a text button's caption. }
  TextButtonPadding = 16;
  ToolBarHeight = 26;
  ButtonHeight = 22;
  SeparatorWidth = 8;
  { The arrow part of a split button, and the gap around a picture. }
  ArrowPartWidth = 13;
  PictureGap = 3;
  { How long a press is held before the menu of DropDownOnHold opens. }
  HoldMilliseconds = 450;

constructor TToolButton.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FImageIndex := -1;
  FIconSize := SmallIconSize;
end;

destructor TToolButton.Destroy;
begin
  FHoldTimer.Free;
  inherited Destroy;
end;

procedure TToolButton.SetDown(Value: Boolean);
begin
  if FDown = Value then
    Exit;
  FDown := Value;
  Invalidate;
  Changed;
end;

procedure TToolButton.SetBadgeText(const Value: string);
begin
  if FBadgeText = Value then
    Exit;
  FBadgeText := Value;
  Invalidate;
end;

procedure TToolButton.PaintBadge(var Canvas: TCanvas; const ImageBox: TRectangle);
var
  Box: TRectangle;
  Width, Height: LongInt;
begin
  Height := TextHeight(ControlBoldFace);
  Width := Max(Height, TextWidth(ControlBoldFace, FBadgeText) + Scaled(6));
  Box := MakeRectangle(ImageBox.Right - Width + Scaled(4), ImageBox.Bottom - Height + Scaled(3), Width, Height);
  if Box.Right > RectangleWidth(PixelBounds) then
    Box := OffsetRectangle(Box, RectangleWidth(PixelBounds) - Box.Right, 0);
  FillRoundedBox(Canvas, Box, Height div 2, Theme.DarkShadow);
  FillRoundedBox(Canvas, InflateRectangle(Box, -Scaled(1)), Height div 2, $FF5A5F6B);
  DrawTextInBox(Canvas, ControlBoldFace, FBadgeText, Box, AlignTextCenter, $FFFFFFFF);
end;

procedure TToolButton.SetImageIndex(Value: LongInt);
begin
  FImageIndex := Value;
  if FAutoWidth and (Parent <> nil) then
    Parent.RequestLayout;
  Invalidate;
end;

procedure TToolButton.TextChanged;
begin
  inherited TextChanged;
  if FAutoWidth and (Parent <> nil) then
    Parent.RequestLayout;
end;

procedure TToolButton.SetImages(Value: TImageList);
begin
  FImages := Value;
  if FAutoWidth and (Parent <> nil) then
    Parent.RequestLayout;
  Invalidate;
end;

procedure TToolButton.SetIconSize(Value: LongInt);
begin
  if FIconSize = Value then
    Exit;
  FIconSize := Value;
  RequestLayout;
  Invalidate;
end;

procedure TToolButton.SetCaptionBelow(Value: Boolean);
begin
  if FCaptionBelow = Value then
    Exit;
  FCaptionBelow := Value;
  RequestLayout;
  Invalidate;
end;

procedure TToolButton.SetDropDownKind(Value: TToolDropDownKind);
begin
  FDropDownKind := Value;
  RequestLayout;
  Invalidate;
end;

procedure TToolButton.SetIsSeparator(Value: Boolean);
begin
  FIsSeparator := Value;
  Invalidate;
end;

function TToolButton.PictureList: TImageList;
begin
  Result := FImages;
  if (Result = nil) and (Parent is TToolBar) then
    Result := TToolBar(Parent).Images;
  if (Result <> nil) and not Result.ValidIndex(FImageIndex) then
    Result := nil;
end;

{ Pixels. }
function TToolButton.ArrowWidth: LongInt;
begin
  if FDropDownKind in [DropDownArrow, DropDownWhole] then
    Result := Scaled(ArrowPartWidth)
  else
    Result := 0;
end;

function TToolButton.InArrow(X: LongInt): Boolean;
begin
  Result := (FDropDownKind = DropDownArrow) and (X >= RectangleWidth(PixelBounds) - ArrowWidth);
end;

function TToolButton.PreferredSize: TSize;
var
  TextPart: LongInt;
begin
  if FIsSeparator then
    Exit(MakeSize(SeparatorWidth, ButtonHeight));
  TextPart := 0;
  if Text <> '' then
    TextPart := PixelsToLogicalCeiling(MnemonicTextWidth(ControlFace, Text));
  if FCaptionBelow and (Text <> '') then
  begin
    Result.Width := Max(FIconSize, TextPart) + 2 * PictureGap + 4;
    Result.Height := FIconSize + PixelsToLogicalCeiling(TextHeight(ControlFace)) + 3 * PictureGap;
  end
  else
  begin
    Result.Width := 2 * PictureGap + 2;
    if (FImageIndex >= 0) or (Text = '') then
      Result.Width := Result.Width + FIconSize;
    if Text <> '' then
      Result.Width := Result.Width + TextPart + PictureGap * 2;
    Result.Height := Max(FIconSize + 2 * PictureGap, ButtonHeight);
  end;
  if FDropDownKind in [DropDownArrow, DropDownWhole] then
    Result.Width := Result.Width + ArrowPartWidth;
end;

procedure TToolButton.Paint(var Canvas: TCanvas);
var
  Box, Face, ImageBox, TextBox, ArrowBox: TRectangle;
  Shift, ImageSize, Arrow: LongInt;
  Pictures: TImageList;
  State: TImageDrawState;
  Pressed: Boolean;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  if FIsSeparator then
  begin
    DrawEtchedVerticalLine(Canvas, RectangleWidth(Box) div 2 - BevelLine, 2, RectangleHeight(Box) - 2);
    Exit;
  end;
  Arrow := ArrowWidth;
  Shift := 0;
  Pressed := (FHeld and FHovered) or FDown;
  if Theme.OutlinedLook then
  begin
    { Outlined: a soft rounded face under the pointer, deeper held, the
      accent's tint while down (checked). }
    if Pressed then
      Shift := 1;
    if FHeld and FHovered then
      DrawOutlinedFlatPart(Canvas, Box, PartStatePressed, FDown)
    else if FDown then
      DrawOutlinedFlatPart(Canvas, Box, PartStateNormal, True)
    else if FHovered and Enabled then
      DrawOutlinedFlatPart(Canvas, Box, PartStateHot, False);
    if FHovered and Enabled and (FDropDownKind = DropDownArrow) then
      DrawEtchedVerticalLine(Canvas, Box.Right - Arrow, Scaled(4), Box.Bottom - Scaled(4));
  end
  else if Pressed then
  begin
    if FDown and not FHeld then
      FillRectangle(Canvas, Box, Theme.Light);
    DrawSunkenEdge(Canvas, Box);
    Shift := 1;
  end
  else if FHovered and Enabled then
  begin
    FillRectangle(Canvas, Box, Theme.HotButtonFace);
    DrawRaisedEdge(Canvas, Box);
    if FDropDownKind = DropDownArrow then
      DrawEtchedVerticalLine(Canvas, Box.Right - Arrow, Scaled(2), Box.Bottom - Scaled(2));
  end;
  Face := Box;
  Dec(Face.Right, Arrow);
  if Arrow > 0 then
  begin
    ArrowBox := MakeRectangle(Box.Right - Arrow + Shift, Box.Top + Shift, Arrow, RectangleHeight(Box));
    if Enabled then
      DrawArrowGlyph(Canvas, ArrowBox, ArrowDown, Max(2, Scaled(3)), Theme.FaceText)
    else
      DrawArrowGlyph(Canvas, ArrowBox, ArrowDown, Max(2, Scaled(3)), Theme.DisabledText);
  end;
  Pictures := PictureList;
  State := ImageDrawNormal;
  if not Enabled then
    State := ImageDrawDisabled;
  ImageSize := Scaled(FIconSize);
  if FCaptionBelow and (Text <> '') then
  begin
    ImageBox := MakeRectangle((RectangleWidth(Face) - ImageSize) div 2, Scaled(PictureGap), ImageSize, ImageSize);
    if Pictures <> nil then
      Pictures.DrawInBox(Canvas, FImageIndex, OffsetRectangle(ImageBox, Shift, Shift), State);
    TextBox := MakeRectangle(Face.Left, ImageBox.Bottom + Scaled(1), RectangleWidth(Face),
      Face.Bottom - ImageBox.Bottom - Scaled(1));
  end
  else
  begin
    TextBox := Face;
    if Pictures <> nil then
    begin
      { The picture at the left (in the middle without a text), the text
        in what is left. }
      if Text = '' then
        ImageBox := MakeRectangle((RectangleWidth(Face) - ImageSize) div 2, (RectangleHeight(Face) - ImageSize) div 2,
          ImageSize, ImageSize)
      else
        ImageBox := MakeRectangle(Scaled(PictureGap), (RectangleHeight(Face) - ImageSize) div 2, ImageSize, ImageSize);
      Pictures.DrawInBox(Canvas, FImageIndex, OffsetRectangle(ImageBox, Shift, Shift), State);
      TextBox.Left := ImageBox.Right;
    end;
  end;
  if (FBadgeText <> '') and (Pictures <> nil) then
    PaintBadge(Canvas, OffsetRectangle(ImageBox, Shift, Shift));
  if Text = '' then
    Exit;
  if Enabled then
    DrawMnemonicTextInBox(Canvas, ControlFace, Text, OffsetRectangle(InflateRectangle(TextBox, -Scaled(2)), Shift,
      Shift), AlignTextCenter, Theme.FaceText)
  else
    DrawDisabledMnemonicText(Canvas, ControlFace, Text, TextBox.Left + (RectangleWidth(TextBox) -
      MnemonicTextWidth(ControlFace, Text)) div 2, TextBox.Top + (RectangleHeight(TextBox) -
      TextHeight(ControlFace)) div 2);
end;

function TToolButton.MatchesMnemonic(Character: LongWord): Boolean;
begin
  Result := not FIsSeparator and TextMatchesMnemonic(Character);
end;

procedure TToolButton.ActivateMnemonic(Character: LongWord);
begin
  if FDropDownKind = DropDownWhole then
  begin
    OpenDropDown;
    Exit;
  end;
  if FIsToggle then
    Down := not FDown;
  Click;
end;

procedure TToolButton.PointerEnter;
begin
  FHovered := True;
  Invalidate;
end;

procedure TToolButton.PointerLeave;
begin
  FHovered := False;
  Invalidate;
end;

procedure TToolButton.OpenDropDown;
var
  Window: TControlWindow;
begin
  if FHoldTimer <> nil then
    FHoldTimer.Enabled := False;
  FHeld := False;
  Invalidate;
  if Assigned(FOnDropDown) then
    FOnDropDown(Self);
  if (FDropDownMenu = nil) or (FDropDownMenu.Count = 0) or (Host = nil) or
     not (Host.OwnerWindow is TControlWindow) then
    Exit;
  Window := TControlWindow(Host.OwnerWindow);
  ShowPopupMenu(Window, FDropDownMenu, Window.ScreenLeft + Unscaled(PixelBounds.Left),
    Window.ScreenTop + Unscaled(PixelBounds.Bottom));
end;

procedure TToolButton.HoldTimerFired(Sender: TTimer);
begin
  Sender.Enabled := False;
  if FHeld and FHovered then
    OpenDropDown;
end;

procedure TToolButton.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  if FIsSeparator or not Enabled then
    Exit;
  if (Button = ButtonRight) and (FDropDownKind in [DropDownOnHold, DropDownArrow]) then
  begin
    OpenDropDown;
    Exit;
  end;
  if Button <> ButtonLeft then
    Exit;
  if (FDropDownKind = DropDownWhole) or InArrow(X) then
  begin
    OpenDropDown;
    Exit;
  end;
  FHeld := True;
  if FDropDownKind = DropDownOnHold then
  begin
    if FHoldTimer = nil then
    begin
      FHoldTimer := TTimer.Create(Self);
      FHoldTimer.Interval := HoldMilliseconds;
      FHoldTimer.OnTimer := @HoldTimerFired;
    end;
    FHoldTimer.Enabled := False;
    FHoldTimer.Enabled := True;
  end;
  Invalidate;
end;

procedure TToolButton.PointerUp(X, Y: LongInt; Button: LongWord);
var
  Inside: Boolean;
begin
  if FHoldTimer <> nil then
    FHoldTimer.Enabled := False;
  if not FHeld then
    Exit;
  FHeld := False;
  Inside := (X >= 0) and (Y >= 0) and (X < RectangleWidth(PixelBounds)) and (Y < RectangleHeight(PixelBounds));
  FHovered := Inside;
  Invalidate;
  if not Inside then
    Exit;
  if FIsToggle then
    Down := not FDown;
  Click;
end;

procedure TToolButton.ContextMenu(X, Y: LongInt; FromKeyboard: Boolean);
begin
  { A right press opened the menu already. }
  if FDropDownKind in [DropDownOnHold, DropDownArrow] then
  begin
    if FromKeyboard then
      OpenDropDown;
    Exit;
  end;
  inherited ContextMenu(X, Y, FromKeyboard);
end;

{ Its buttons in a row, and its own height. }
function TToolBar.PreferredSize: TSize;
begin
  Result := MakeSize(FNextLeft + 2, ToolBarHeight);
end;

constructor TToolBar.Create(AParent: TControl);
begin
  inherited Create(AParent);
  SetBounds(0, 0, 0, ToolBarHeight);
  Align := AlignTop;
  FNextLeft := 2;
end;

procedure TToolBar.SetImages(Value: TImageList);
var
  Index: LongInt;
begin
  FImages := Value;
  RequestLayout;
  for Index := 0 to ChildCount - 1 do
    Children[Index].Invalidate;
end;

{ What a button added without a width needs (logical units): the
  picture at the left and the text beside it, or the text alone. }
function TToolBar.AutomaticWidth(Button: TToolButton): LongInt;
var
  TextPart: LongInt;
begin
  TextPart := 0;
  if Button.Text <> '' then
    TextPart := Unscaled(MnemonicTextWidth(ControlFace, Button.Text));
  if Button.PictureList = nil then
    Result := TextPart + TextButtonPadding
  else if Button.Text <> '' then
    Result := PictureGap + SmallIconSize + TextPart + TextButtonPadding
  else
    Result := PictureGap + SmallIconSize + PictureGap;
end;

function TToolBar.AppendButton(const AText: string; ImageIndex, Width: LongInt;
  AOnClick: TControlEvent): TToolButton;
begin
  Result := TToolButton.Create(Self);
  Result.Text := AText;
  Result.OnClick := AOnClick;
  Result.FImageIndex := ImageIndex;
  Result.FAutoWidth := Width <= 0;
  if Result.FAutoWidth then
    Width := AutomaticWidth(Result);
  Result.SetBounds(FNextLeft, (ToolBarHeight - ButtonHeight) div 2, Width, ButtonHeight);
  FNextLeft := FNextLeft + Width + 1;
end;

function TToolBar.AddImageButton(ImageIndex: LongInt; const AText, AHint: string; Width: LongInt;
  AOnClick: TControlEvent): TToolButton;
begin
  Result := AppendButton(AText, ImageIndex, Width, AOnClick);
  Result.Hint := AHint;
end;

function TToolBar.AddButton(const AText: string; Width: LongInt; AOnClick: TControlEvent): TToolButton;
begin
  Result := AppendButton(AText, -1, Width, AOnClick);
end;

{ Each button sized to what it shows that needs another width now
  (another scale or text face, another text or picture): it changes
  and whatever comes after it moves along. }
procedure TToolBar.FitAutomaticButtons;
var
  Index: LongInt;
  Other: LongInt;
  Button: TToolButton;
  Box: TRectangle;
  OtherBox: TRectangle;
  Change: LongInt;
begin
  for Index := 0 to ChildCount - 1 do
  begin
    if not (Children[Index] is TToolButton) then
      Continue;
    Button := TToolButton(Children[Index]);
    if not Button.FAutoWidth or Button.FIsSeparator then
      Continue;
    Box := Button.Bounds;
    Change := AutomaticWidth(Button) - RectangleWidth(Box);
    if Change = 0 then
      Continue;
    for Other := 0 to ChildCount - 1 do
    begin
      OtherBox := Children[Other].Bounds;
      if (Other <> Index) and (OtherBox.Left >= Box.Right) then
        Children[Other].SetBounds(OtherBox.Left + Change, OtherBox.Top, RectangleWidth(OtherBox),
          RectangleHeight(OtherBox));
    end;
    Button.SetBounds(Box.Left, Box.Top, RectangleWidth(Box) + Change, RectangleHeight(Box));
    Inc(FNextLeft, Change);
  end;
end;

{ Each button as tall as its picture and text need (no taller than the
  toolbar), in the middle of the toolbar; those that need no more than
  ButtonHeight keep the height they were given. }
procedure TToolBar.FitButtonHeights;
var
  Index: LongInt;
  Button: TToolButton;
  Box: TRectangle;
  Room: LongInt;
  Wanted: LongInt;
begin
  Room := RectangleHeight(Bounds);
  if Room <= 0 then
    Room := ToolBarHeight;
  for Index := 0 to ChildCount - 1 do
  begin
    if not (Children[Index] is TToolButton) then
      Continue;
    Button := TToolButton(Children[Index]);
    if Button.FIsSeparator then
      Continue;
    Wanted := Button.PreferredSize.Height;
    if Wanted > ButtonHeight then
      Button.FTallerForContent := True
    else if Button.FTallerForContent then
    begin
      Button.FTallerForContent := False;
      Wanted := ButtonHeight;
    end
    else
      Continue;
    if Wanted > Room then
      Wanted := Room;
    Box := Button.Bounds;
    if RectangleHeight(Box) <> Wanted then
      Button.SetBounds(Box.Left, (Room - Wanted) div 2, RectangleWidth(Box), Wanted);
  end;
end;

procedure TToolBar.Layout;
begin
  FitAutomaticButtons;
  FitButtonHeights;
  inherited Layout;
end;

procedure TToolBar.AddSeparator;
var
  Separator: TToolButton;
begin
  Separator := TToolButton.Create(Self);
  Separator.FIsSeparator := True;
  Separator.SetBounds(FNextLeft, (ToolBarHeight - ButtonHeight) div 2, SeparatorWidth, ButtonHeight);
  FNextLeft := FNextLeft + SeparatorWidth;
end;

procedure TToolBar.AddControl(Control: TControl; Width: LongInt);
var
  Wanted: TSize;
  Height: LongInt;
begin
  Wanted := Control.PreferredSize;
  if Width <= 0 then
    Width := Wanted.Width;
  Height := Wanted.Height;
  if (Height <= 0) or (Height > ToolBarHeight - 2) then
    Height := ToolBarHeight - 2;
  Control.SetBounds(FNextLeft + 1, (ToolBarHeight - Height) div 2, Width, Height);
  FNextLeft := FNextLeft + Width + 3;
end;

procedure TToolBar.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  FillRectangle(Canvas, Box, Theme.Face);
  DrawEtchedHorizontalLine(Canvas, 0, Box.Right, Box.Bottom - 2 * BevelLine);
end;

end.
