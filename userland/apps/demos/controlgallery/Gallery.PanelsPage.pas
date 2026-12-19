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
  The Panels and groups page: panels with each edge (flat, raised,
  sunken), group boxes with each header (etched, a gold band, a navy
  section band), header bands in both colours, a scroll box of more
  rows than fit, a pane beside a splitter (dragged, or moved with the
  arrow keys once focused) and a size grip that resizes the window. The
  options enable or disable the group boxes and let the scroll box
  scroll sideways as well.

  It prints:

    splitter N            the pane beside the splitter is N units wide
}
unit Gallery.PanelsPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.ScrollBox,
  Controls.Splitter,
  Gallery.PageBase;

type
  TPanelsPage = class(TGalleryPage)
  private
    FScrollBox: TScrollBox;
    FPane: TPanel;
    procedure BuildEdges;
    procedure BuildGroups;
    procedure BuildBands;
    procedure BuildScrollBox;
    procedure BuildSplitter;
    procedure BuildOptions;
    procedure SplitterMoved(Sender: TControl);
    procedure SidewaysChanged(Sender: TControl);
  protected
    procedure Build; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Labels,
  Controls.Toggles,
  Controls.Buttons,
  Controls.HeaderBands,
  Controls.SizeGrip;

const
  EdgeNames: array[TPanelEdge] of string = ('Flat', 'Raised', 'Sunken');
  HeaderNames: array[TGroupHeaderStyle] of string = ('Etched', 'Band', 'Section');

procedure TPanelsPage.Build;
begin
  BuildEdges;
  BuildGroups;
  BuildBands;
  BuildScrollBox;
  BuildSplitter;
  BuildOptions;
end;

procedure TPanelsPage.BuildEdges;
var
  Kind: TPanelEdge;
  Panel: TPanel;
begin
  for Kind := Low(TPanelEdge) to High(TPanelEdge) do
  begin
    Panel := TPanel.Create(Self);
    Panel.Edge := Kind;
    Panel.SetBounds(PageMargin + Ord(Kind) * 92, PageMargin, 84, 44);
    AddNote(Panel, EdgeNames[Kind] + ' panel', 6, 12, 72, 18);
  end;
end;

procedure TPanelsPage.BuildGroups;
var
  Style: TGroupHeaderStyle;
  Group: TGroupBox;
begin
  for Style := Low(TGroupHeaderStyle) to High(TGroupHeaderStyle) do
  begin
    Group := AddSection(HeaderNames[Style], PageMargin + Ord(Style) * 92, 60, 84, 70);
    Group.HeaderStyle := Style;
    AddToEnabled(Group);
    AddToEnabled(AddOption(Group, 'Inside', 8, 38, Ord(Style) = 0, nil));
  end;
end;

procedure TPanelsPage.BuildBands;
var
  Band: THeaderBand;
begin
  Band := THeaderBand.Create(Self);
  Band.Text := 'A gold header band';
  Band.SetBounds(PageMargin, 138, 268, 26);
  Band := THeaderBand.Create(Self);
  Band.Text := 'A navy header band';
  Band.Style := HeaderBandNavy;
  Band.SetBounds(PageMargin, 168, 268, 26);
end;

procedure TPanelsPage.BuildScrollBox;
var
  Index: LongInt;
  Row: TCheckBox;
begin
  AddCaption(Self, 'A scroll box:', 290, PageMargin, 120);
  FScrollBox := TScrollBox.Create(Self);
  FScrollBox.Edge := PanelSunken;
  FScrollBox.SetBounds(290, 26, 242, 104);
  for Index := 1 to 12 do
  begin
    Row := TCheckBox.Create(FScrollBox);
    Row.Text := 'Row ' + IntToStr(Index) + ' of a list longer than its box';
    Row.SetBounds(6, 4 + (Index - 1) * 22, 300, 20);
  end;
end;

{ A pane docked left with the splitter on its edge, the rest filling
  the frame; a size grip in the frame's corner. }
procedure TPanelsPage.BuildSplitter;
var
  Frame: TPanel;
  Rest: TPanel;
  Splitter: TSplitter;
  Grip: TSizeGrip;
begin
  Frame := TPanel.Create(Self);
  Frame.Edge := PanelSunken;
  Frame.SetBounds(PageMargin, 202, 268, 76);
  FPane := TPanel.Create(Frame);
  FPane.SetBounds(0, 0, 100, 0);
  FPane.Align := AlignLeft;
  AddNote(FPane, 'A pane', 6, 6, 88, 18);
  Splitter := TSplitter.Create(Frame);
  Splitter.Align := AlignLeft;
  Splitter.Pane := FPane;
  Splitter.MinimumWidth := 40;
  Splitter.MinimumRest := 60;
  Splitter.KeyboardMovable := True;
  Splitter.OnChange := @SplitterMoved;
  Splitter.Hint := 'A splitter: drag it, or focus it and press the arrows';
  Rest := TPanel.Create(Frame);
  Rest.Align := AlignClient;
  AddNote(Rest, 'The grip in this corner resizes the window.', 6, 6, 140, 60);
  { In the corner of the rest as laid out now (reading its size lays
    the page out); its anchors keep it there. }
  Grip := TSizeGrip.Create(Rest);
  Grip.MinimumWidth := 640;
  Grip.MinimumHeight := 420;
  Grip.Hint := 'A size grip: drag it to resize the window';
  Grip.PlaceInCorner(Unscaled(RectangleWidth(Rest.PixelBounds)), Unscaled(RectangleHeight(Rest.PixelBounds)));
end;

procedure TPanelsPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 290, 138, 242, 76);
  AddEnabledOption(Group, 10, 22).Hint := 'The group boxes enabled or not';
  AddOption(Group, '&Sideways too', 10, 46, False, @SidewaysChanged).Hint :=
    'The scroll box scrolls across as well';
end;

procedure TPanelsPage.SplitterMoved(Sender: TControl);
begin
  Log('splitter ' + IntToStr(Unscaled(RectangleWidth(FPane.PixelBounds))));
end;

procedure TPanelsPage.SidewaysChanged(Sender: TControl);
begin
  FScrollBox.HorizontalScrolling := TCheckBox(Sender).Checked;
end;

end.
