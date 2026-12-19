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
  The Layout page: no positions computed but the anchored button's,
  placed once from the bar's width. A split container fills the page
  above a bar docked to its bottom; its first side holds buttons in a
  row that wraps when it is narrow (a flow layout panel, sized to them)
  over a form in a table (captions as wide as the widest, the fields
  stretched across the rest); its second side a marquee and options in
  a panel that scrolls (a control focused with Tab is scrolled into
  view). The bar's options lay the split out top and bottom and hide
  its second side; its button keeps to the corner when the window is
  resized.

  It prints:

    splitter N            the split moved (its first side N units)
    place anchored-apply X Y  the anchored button, whenever the bar
                          changes size with the page shown
}
unit Gallery.LayoutPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.Buttons,
  Controls.SplitContainer,
  Gallery.PageBase;

type
  TLayoutPage = class(TGalleryPage)
  private
    FBar: TPanel;
    FAnchoredButton: TButton;
    FSplit: TSplitContainer;
    procedure BuildBar;
    procedure BuildFlowAndForm(Area: TControl);
    procedure BuildScrollingPanel(Area: TControl);
    procedure BarResized(Sender: TControl);
    procedure SplitterMoved(Sender: TControl);
    procedure StackedChanged(Sender: TControl);
    procedure CollapsedChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Labels,
  Controls.EditBox,
  Controls.ComboBox,
  Controls.Toggles,
  Controls.ProgressBar,
  Controls.LayoutRules,
  Controls.SplitRules,
  Controls.TableArrangement,
  Controls.FlowPanel,
  Controls.TablePanel;

procedure TLayoutPage.Build;
begin
  { The page's children fill it; nothing to scroll. }
  AutoScroll := False;
  BuildBar;
  FSplit := TSplitContainer.Create(Self);
  FSplit.Align := AlignClient;
  FSplit.FixedPanel := FixedPanel1;
  FSplit.Panel1MinSize := 150;
  FSplit.Panel2MinSize := 100;
  FSplit.SplitterDistance := 270;
  FSplit.OnSplitterMoved := @SplitterMoved;
  BuildFlowAndForm(FSplit.Panel1);
  BuildScrollingPanel(FSplit.Panel2);
end;

procedure TLayoutPage.BuildBar;
var
  BarWidth: LongInt;
begin
  FBar := TPanel.Create(Self);
  FBar.SetBounds(0, 0, 0, 36);
  FBar.Align := AlignBottom;
  FBar.OnResize := @BarResized;
  AddOption(FBar, 'Top and &bottom', 8, 9, False, @StackedChanged).Hint :=
    'The split container''s sides one over the other';
  AddOption(FBar, '&Second side hidden', 140, 9, False, @CollapsedChanged);
  { The bar's width now (reading it lays the window out), for the button
    to be put at its right end; its anchors keep it there. }
  BarWidth := Unscaled(RectangleWidth(FBar.PixelBounds));
  FAnchoredButton := TButton.Create(FBar);
  FAnchoredButton.Text := 'Apply';
  FAnchoredButton.SetBounds(BarWidth - 8 - 75, 6, 75, 23);
  FAnchoredButton.Anchors := [akRight, akBottom];
  FAnchoredButton.Hint := 'Anchored to the bottom right: resize the window';
  Watch(FAnchoredButton, 'apply');
end;

{ Buttons in a row that wraps when the side is narrow (sized to them),
  and a form in a table under them. }
procedure TLayoutPage.BuildFlowAndForm(Area: TControl);
const
  Captions: array[0..4] of string = ('One', 'Two', 'Three', 'Four', 'Five');
var
  Flow: TFlowLayoutPanel;
  Table: TTableLayoutPanel;
  Button: TButton;
  Caption: TLabel;
  Field: TEditBox;
  Choice: TComboBox;
  Remember: TCheckBox;
  Index: LongInt;
begin
  Flow := TFlowLayoutPanel.Create(Area);
  Flow.Align := AlignTop;
  Flow.AutoSize := True;
  Flow.ContentPadding := UniformSpacing(4);
  for Index := Low(Captions) to High(Captions) do
  begin
    Button := TButton.Create(Flow);
    Button.Text := Captions[Index];
    Button.AutoSize := True;
    Button.Margins := UniformSpacing(2);
    Watch(Button, 'flow ' + LowerCase(Captions[Index]));
  end;
  Table := TTableLayoutPanel.Create(Area);
  Table.Align := AlignClient;
  Table.ContentPadding := UniformSpacing(4);
  Table.AddColumn(TrackAutoSize);
  Table.AddColumn(TrackPercent, 100);
  Caption := TLabel.Create(Table);
  Caption.Text := '&Name:';
  Caption.AutoSize := True;
  Caption.Anchors := [akLeft];
  Caption.Margins := UniformSpacing(3);
  Field := TEditBox.Create(Table);
  Field.SetBounds(0, 0, 100, 22);
  Field.Anchors := [akLeft, akRight];
  Field.Margins := UniformSpacing(3);
  Caption := TLabel.Create(Table);
  Caption.Text := 'C&ity:';
  Caption.AutoSize := True;
  Caption.Anchors := [akLeft];
  Caption.Margins := UniformSpacing(3);
  Choice := TComboBox.Create(Table);
  Choice.SetBounds(0, 0, 100, 22);
  Choice.Anchors := [akLeft, akRight];
  Choice.Margins := UniformSpacing(3);
  Choice.Items.Add('Berlin');
  Choice.Items.Add('Lisbon');
  Choice.Items.Add('Oslo');
  Choice.ItemIndex := 0;
  Remember := TCheckBox.Create(Table);
  Remember.Text := 'Re&member these';
  Remember.AutoSize := True;
  Remember.Margins := UniformSpacing(3);
  Table.SetSpan(Remember, 2, 1);
end;

{ More options than fit: the panel scrolls. }
procedure TLayoutPage.BuildScrollingPanel(Area: TControl);
var
  Marquee: TProgressBar;
  Heading: TLabel;
  Scroller: TPanel;
  Box: TCheckBox;
  Index: LongInt;
begin
  Marquee := TProgressBar.Create(Area);
  Marquee.SetBounds(0, 0, 0, 14);
  Marquee.Align := AlignTop;
  Marquee.Margins := MakeSpacing(4, 4, 4, 2);
  Marquee.Marquee := True;
  Heading := TLabel.Create(Area);
  Heading.ShowsMnemonic := False;
  Heading.Text := 'Options (scrolling):';
  Heading.SetBounds(0, 0, 0, 20);
  Heading.Align := AlignTop;
  Heading.Margins := MakeSpacing(4, 2, 4, 0);
  Scroller := TPanel.Create(Area);
  Scroller.Align := AlignClient;
  Scroller.AutoScroll := True;
  Scroller.ContentPadding := UniformSpacing(4);
  for Index := 1 to 14 do
  begin
    Box := TCheckBox.Create(Scroller);
    Box.Text := 'Option ' + IntToStr(Index);
    Box.SetBounds(0, (Index - 1) * 24, 0, 0);
    Box.AutoSize := True;
  end;
end;

procedure TLayoutPage.BarResized(Sender: TControl);
begin
  if IsShown and Context.TellsPlaces then
    TellPlaces;
end;

procedure TLayoutPage.SplitterMoved(Sender: TControl);
begin
  Log('splitter ' + IntToStr(FSplit.SplitterDistance));
end;

procedure TLayoutPage.StackedChanged(Sender: TControl);
begin
  if TCheckBox(Sender).Checked then
  begin
    FSplit.Orientation := SplitHorizontal;
    FSplit.SplitterDistance := 110;
  end
  else
  begin
    FSplit.Orientation := SplitVertical;
    FSplit.SplitterDistance := 270;
  end;
end;

procedure TLayoutPage.CollapsedChanged(Sender: TControl);
begin
  FSplit.Panel2Collapsed := TCheckBox(Sender).Checked;
end;

procedure TLayoutPage.TellPlaces;
begin
  TellMiddle('anchored-apply', FAnchoredButton);
end;

end.
