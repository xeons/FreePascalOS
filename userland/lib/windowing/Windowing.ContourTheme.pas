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
  The Contour theme, the default: clean light surfaces and a clear
  hierarchy, but every control drawn with a crisp one-line outline
  (as thick as the display's scale makes a line, so it stays sharp),
  rounded corners (controls 5, menus 6, windows 8 logical units), gentle
  vertical gradients on buttons, and one accent colour the user picks
  (Appearance/Accent, Windowing.Accents) for the primary button, the
  selection, checked boxes, sliders, progress, links, the focus ring
  and the active window's tinted title bar. Windows and pop-ups float
  on soft shadows with anti-aliased rounded corners, composed by the
  display server. The text is Noto Sans, monospaced text DejaVu Sans
  Mono.

  Contour Dark is the same look on dark surfaces.
}
unit Windowing.ContourTheme;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Theme;

function ContourThemeValues: TTheme;
function ContourDarkThemeValues: TTheme;

implementation

uses
  Drawing.Colors,
  Windowing.Accents;

type
  { The neutral colours a variant is built from. }
  TContourGround = record
    Face: TColor;
    Field: TColor;
    Text: TColor;
    QuietText: TColor;
    DisabledText: TColor;
    Outline: TColor;
    OutlineDisabled: TColor;
    Separator: TColor;
    Light: TColor;
    ButtonTop: TColor;
    ButtonBottom: TColor;
    ButtonPressedTop: TColor;
    ButtonPressedBottom: TColor;
    DisabledFace: TColor;
    Menu: TColor;
    Track: TColor;
    InactiveTitle: TColor;
    InactiveWindowOutline: TColor;
    Tooltip: TColor;
    TooltipText: TColor;
    TooltipBorder: TColor;
    Shadow: TColor;
    TabFace: TColor;
    TabHotFace: TColor;
    TabOutline: TColor;
  end;

const
  LightGround: TContourGround = (
    Face: $FFF3F4F7;
    Field: $FFFFFFFF;
    Text: $FF1C2026;
    QuietText: $FF5F6773;
    DisabledText: $FF9CA3AD;
    Outline: $FF878F9A;
    OutlineDisabled: $FFC7CCD3;
    Separator: $FFD3D7DE;
    Light: $FFFAFBFC;
    ButtonTop: $FFFFFFFF;
    ButtonBottom: $FFEAEDF1;
    ButtonPressedTop: $FFD7DCE3;
    ButtonPressedBottom: $FFE3E7EC;
    DisabledFace: $FFEDEFF2;
    Menu: $FFFFFFFF;
    Track: $FFE9ECF0;
    InactiveTitle: $FFEDEFF2;
    InactiveWindowOutline: $FF9AA1AB;
    Tooltip: $FF2D3239;
    TooltipText: $FFF5F7FA;
    TooltipBorder: $FF16191E;
    Shadow: $58000000;
    TabFace: $FFE3E6EB;
    TabHotFace: $FFEEF0F4;
    TabOutline: $FFA9B0BA);

  DarkGround: TContourGround = (
    Face: $FF24272D;
    Field: $FF1A1C21;
    Text: $FFE7E9ED;
    QuietText: $FFA6ADB8;
    DisabledText: $FF6C737E;
    Outline: $FF737B88;
    OutlineDisabled: $FF454A53;
    Separator: $FF3D424B;
    Light: $FF2E3238;
    ButtonTop: $FF3A3E46;
    ButtonBottom: $FF30343B;
    ButtonPressedTop: $FF25282E;
    ButtonPressedBottom: $FF2B2E34;
    DisabledFace: $FF2A2D33;
    Menu: $FF2C2F36;
    Track: $FF2C2F35;
    InactiveTitle: $FF2A2D33;
    InactiveWindowOutline: $FF555B65;
    Tooltip: $FFE7E9ED;
    TooltipText: $FF1C2026;
    TooltipBorder: $FF9AA1AB;
    Shadow: $90000000;
    TabFace: $FF1C1E23;
    TabHotFace: $FF2E3239;
    TabOutline: $FF5A616C);

procedure SetGroundColors(var Values: TTheme; const Ground: TContourGround);
begin
  Values.DesktopIconText := $FFFFFFFF;
  Values.DesktopIconTextShadow := $FF0A0D14;
  Values.WallpaperGlow := $B0FFF4E0;

  Values.Face := Ground.Face;
  { The bevel colours, for whatever still draws an edge. }
  Values.Highlight := Ground.Light;
  Values.Light := Ground.Light;
  Values.Shadow := Ground.Separator;
  Values.DarkShadow := Ground.Outline;
  Values.FaceText := Ground.Text;
  Values.DisabledText := Ground.DisabledText;
  { No emboss: disabled text is just quieter. }
  Values.DisabledTextEmboss := ColorTransparent;

  Values.Field := Ground.Field;
  Values.FieldText := Ground.Text;
  Values.Error := $FFD93025;
  Values.ErrorMark := $FFFFFFFF;

  Values.Tooltip := Ground.Tooltip;
  Values.TooltipText := Ground.TooltipText;
  Values.TooltipBorder := Ground.TooltipBorder;

  Values.MenuBar := Ground.Face;
  Values.MenuBarText := Ground.Text;
  Values.Menu := Ground.Menu;
  Values.MenuText := Ground.Text;

  Values.ActiveTitleText := Ground.Text;
  Values.InactiveTitleStart := Ground.InactiveTitle;
  Values.InactiveTitleEnd := Ground.InactiveTitle;
  Values.InactiveTitleEdge := ColorTransparent;
  Values.InactiveTitleText := Ground.QuietText;
  Values.TitleButtonFace := Ground.ButtonTop;
  Values.TitleButtonHotFace := Ground.ButtonTop;
  Values.TitleButtonHighlight := Ground.Light;
  Values.TitleButtonShadow := Ground.Separator;
  Values.TitleButtonFrame := Ground.Outline;
  Values.TitleButtonGlyph := Ground.Text;
  Values.InactiveTitleButtonFace := Ground.InactiveTitle;
  Values.InactiveTitleButtonGlyph := Ground.QuietText;
  Values.DragOutlineDark := Ground.Text;
  Values.InactiveWindowOutline := Ground.InactiveWindowOutline;
  Values.CloseButtonHot := $FFD93025;
  Values.CloseButtonHotGlyph := $FFFFFFFF;

  Values.TaskbarFace := Ground.Face;
  Values.TaskbarText := Ground.Text;
  Values.TrayFace := Ground.Face;
  Values.TrayText := Ground.Text;
  Values.LockText := $FFFFFFFF;
  Values.LockDimText := $FFD8DEEA;
  Values.LockWarningText := $FFFFC4B8;

  Values.Outline := Ground.Outline;
  Values.OutlineHot := Ground.Outline;
  Values.OutlineDisabled := Ground.OutlineDisabled;
  Values.Separator := Ground.Separator;
  Values.ButtonTop := Ground.ButtonTop;
  Values.ButtonBottom := Ground.ButtonBottom;
  Values.ButtonHotTop := Ground.ButtonTop;
  Values.ButtonHotBottom := Ground.ButtonBottom;
  Values.ButtonPressedTop := Ground.ButtonPressedTop;
  Values.ButtonPressedBottom := Ground.ButtonPressedBottom;
  Values.DisabledFace := Ground.DisabledFace;
  Values.ShadowColor := Ground.Shadow;

  Values.HotButtonFace := Ground.ButtonTop;
  Values.PressedButtonFace := Ground.ButtonPressedTop;
  Values.ProgressTrough := Ground.Track;
  Values.ScrollTrack := Ground.Track;
  Values.MenuIconColumn := Ground.Menu;
  Values.BandedGroupBody := Ground.Face;
  { Golden header bands are not drawn (HeaderBandsShown is off); where a
    band still shows (the login window) it is the face's. }
  Values.HeaderBandTop := Ground.ButtonTop;
  Values.HeaderBandBottom := Ground.ButtonBottom;
  Values.HeaderBandEdge := Ground.Separator;
  Values.HeaderBandText := Ground.Text;

  { The chosen tab is the pages' face; the others sit a little deeper. }
  Values.TabSelectedFace := Ground.Face;
  Values.TabFace := Ground.TabFace;
  Values.TabHotFace := Ground.TabHotFace;
  Values.TabOutline := Ground.TabOutline;
end;

procedure SetContourStyle(var Values: TTheme);
begin
  Values.TitleGradientVertical := True;
  Values.TitleIcon := True;
  Values.TintedTitleButtons := True;
  Values.StartMenuBand := False;
  Values.TintedStartButton := True;

  Values.ScaledBevelLines := True;
  Values.DefaultButtonOutline := 1;
  Values.HeaderBandsShown := False;
  Values.MenuIconColumnShown := False;
  Values.CalendarHeaderFilled := True;
  Values.StatusBarEtched := True;
  Values.SplitterGrip := False;
  Values.OutlinedLook := True;
  Values.AccentFollowsSetting := True;
  Values.GlassTitleButtons := True;
  Values.MinimizeGlass := $FFE3A21A;
  Values.MaximizeGlass := $FF3A9A48;
  Values.CloseGlass := $FFD43B2A;
end;

procedure SetContourMetrics(var Values: TTheme);
begin
  Values.BorderWidth := 1;
  Values.TitleHeight := 30;
  Values.TitleButtonWidth := 30;
  Values.TitleButtonHeight := 20;
  Values.TitleButtonGap := 6;
  Values.CloseTitleButtonWidth := 46;
  Values.TitleTextIndent := 8;
  Values.MinimumWidth := 140;
  Values.MinimumHeight := 32;
  Values.ScrollBarWidth := 14;
  Values.MenuBarHeight := 24;
  Values.MenuItemHeight := 28;
  Values.MenuSeparatorHeight := 9;
  Values.MenuPadding := 5;
  Values.MenuIconColumnWidth := 28;
  Values.MenuTextGap := 6;
  Values.MenuShortcutGap := 32;
  Values.MenuArrowColumnWidth := 24;
  Values.StartMenuBandWidth := 26;
  Values.TitlePoints := 90;
  Values.TextPoints := 90;
  Values.TextFamily := 'noto-sans';
  Values.FixedFamily := 'dejavu-sans-mono';

  Values.ControlRadius := 5;
  Values.MenuRadius := 6;
  Values.WindowRadius := 8;
  Values.FocusRingWidth := 2;
  Values.FocusRingGap := 1;
  Values.WindowShadowSize := 14;
  Values.WindowShadowOffset := 4;
  Values.PopupShadowSize := 8;
  Values.PopupShadowOffset := 2;
  Values.ResizeMargin := 6;
  Values.TabAccentBarHeight := 3;
end;

function ContourValues(const Key, DisplayName: string; const Ground: TContourGround): TTheme;
begin
  Result := Default(TTheme);
  Result.Key := Key;
  Result.DisplayName := DisplayName;
  SetGroundColors(Result, Ground);
  SetContourStyle(Result);
  SetContourMetrics(Result);
  ApplyAccent(Result, DefaultAccent);
end;

function ContourThemeValues: TTheme;
begin
  Result := ContourValues(ContourThemeKey, 'Contour', LightGround);
end;

function ContourDarkThemeValues: TTheme;
begin
  Result := ContourValues(ContourDarkThemeKey, 'Contour Dark', DarkGround);
end;

end.
