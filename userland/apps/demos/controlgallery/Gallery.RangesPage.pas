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
  The Sliders and progress page: a slider with ticks and a selected
  span driving three progress bars (plain, with its percentage, and a
  vertical one) and a horizontal scroll bar; a vertical slider and
  scroll bar; a progress bar that only says something is happening
  (marquee); numeric up/down boxes (a quantity with thousands
  separators, a hexadecimal value, a price with two decimal places);
  and a throughput graph of a pretend copy (Run starts it). The options
  enable or disable them all and reverse the sliders and bars.

  It prints, besides the watched controls' changes:

    slider N              the slider moved
    released N            the slider let go of
    quantity N            the quantity's value (as shown)
    hex N                 the hexadecimal value (as shown)
    price N               the price
    copy done             the pretend copy finished
    place quantity X Y    a point in the quantity box
}
unit Gallery.RangesPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.Slider,
  Controls.ProgressBar,
  Controls.ScrollBar,
  Controls.NumericUpDown,
  Controls.Timers,
  Controls.TransferRates,
  Controls.ThroughputGraph,
  Gallery.PageBase;

type
  TRangesPage = class(TGalleryPage)
  private
    FSlider: TSlider;
    FVerticalSlider: TSlider;
    FBar: TProgressBar;
    FTextBar: TProgressBar;
    FVerticalBar: TProgressBar;
    FMarquee: TProgressBar;
    FScrollBar: TScrollBar;
    FQuantity: TNumericUpDown;
    FHexValue: TNumericUpDown;
    FPrice: TNumericUpDown;
    FGraph: TThroughputGraph;
    FMeter: TTransferRateMeter;
    FCopyTimer: TTimer;
    FCopyTicks: LongInt;
    FCopyDone: QWord;
    procedure BuildSliders;
    procedure BuildBars;
    procedure BuildNumbers;
    procedure BuildGraph;
    procedure BuildOptions;
    procedure SliderChanged(Sender: TControl);
    procedure SliderReleased(Sender: TControl);
    procedure NumberChanged(Sender: TControl);
    procedure RunClicked(Sender: TControl);
    procedure CopyTicked(Sender: TTimer);
    procedure ReversedChanged(Sender: TControl);
    procedure MarqueeChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
    procedure PageHidden; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Toggles;

const
  CopyTotal = 100 * 1024 * 1024;
  CopyInterval = 100;

procedure TRangesPage.Build;
begin
  BuildSliders;
  BuildBars;
  BuildNumbers;
  BuildGraph;
  BuildOptions;
end;

destructor TRangesPage.Destroy;
begin
  FCopyTimer.Free;
  FGraph.Meter := nil;
  FMeter.Free;
  inherited Destroy;
end;

procedure TRangesPage.BuildSliders;
begin
  AddCaption(Self, '&Slider:', PageMargin, PageMargin, 120);
  FSlider := TSlider.Create(Self);
  FSlider.SetBounds(PageMargin, 24, 220, 32);
  FSlider.SetRange(0, 100);
  FSlider.TickStep := 10;
  FSlider.PageStep := 10;
  FSlider.Position := 40;
  FSlider.SelectionStart := 20;
  FSlider.SelectionEnd := 60;
  FSlider.AddTick(75);
  FSlider.OnChange := @SliderChanged;
  FSlider.OnRelease := @SliderReleased;
  FSlider.Hint := 'A slider: ticks every ten, one at 75, 20 to 60 selected';
  WatchFocus(FSlider, 'slider');
  AddToEnabled(FSlider);
  FVerticalSlider := TSlider.Create(Self);
  FVerticalSlider.Vertical := True;
  FVerticalSlider.SetBounds(236, PageMargin, 32, 140);
  FVerticalSlider.SetRange(0, 10);
  FVerticalSlider.TickStep := 1;
  FVerticalSlider.Position := 3;
  FVerticalSlider.Hint := 'A vertical slider';
  AddSubject(FVerticalSlider, 'vertical slider');
end;

procedure TRangesPage.BuildBars;
var
  Vertical: TScrollBar;
begin
  FBar := TProgressBar.Create(Self);
  FBar.SetBounds(PageMargin, 62, 220, 18);
  FBar.Hint := 'A progress bar';
  FTextBar := TProgressBar.Create(Self);
  FTextBar.SetBounds(PageMargin, 86, 220, 18);
  FTextBar.ShowsText := True;
  FTextBar.Hint := 'A progress bar showing its percentage';
  FMarquee := TProgressBar.Create(Self);
  FMarquee.SetBounds(PageMargin, 110, 220, 18);
  FMarquee.Marquee := True;
  FMarquee.Hint := 'A marquee: something is happening, how far along is not known';
  FVerticalBar := TProgressBar.Create(Self);
  FVerticalBar.Vertical := True;
  FVerticalBar.SetBounds(274, PageMargin, 18, 140);
  FVerticalBar.Hint := 'A vertical progress bar';
  FScrollBar := TScrollBar.Create(Self);
  FScrollBar.Kind := ScrollHorizontal;
  FScrollBar.SetBounds(PageMargin, 134, 220, 16);
  FScrollBar.SetRange(0, 110, 10);
  FScrollBar.Hint := 'A scroll bar, its range 0 to 100 and its page 10';
  AddSubject(FScrollBar, 'scroll bar');
  Vertical := TScrollBar.Create(Self);
  Vertical.Kind := ScrollVertical;
  Vertical.SetBounds(298, PageMargin, 16, 140);
  Vertical.SetRange(0, 50, 10);
  AddSubject(Vertical, 'vertical scroll bar');
  AddToEnabled(FBar);
  AddToEnabled(FTextBar);
  AddToEnabled(FVerticalBar);
  AddToEnabled(FMarquee);
  SliderChanged(FSlider);
end;

procedure TRangesPage.BuildNumbers;
begin
  AddCaption(Self, '&Quantity:', PageMargin, 160, 96);
  FQuantity := TNumericUpDown.Create(Self);
  FQuantity.SetBounds(PageMargin, 178, 96, 22);
  FQuantity.SetRange(0, 1000000);
  FQuantity.ThousandsSeparator := True;
  FQuantity.Value := 5;
  FQuantity.OnValueChanged := @NumberChanged;
  FQuantity.Hint := 'Numbers only, 0 to 1,000,000; Up and Down step';
  AddCaption(Self, 'He&x value:', 112, 160, 80);
  FHexValue := TNumericUpDown.Create(Self);
  FHexValue.SetBounds(112, 178, 80, 22);
  FHexValue.Hexadecimal := True;
  FHexValue.SetRange(0, 4095);
  FHexValue.Value := 255;
  FHexValue.OnValueChanged := @NumberChanged;
  AddCaption(Self, '&Price:', 200, 160, 92);
  FPrice := TNumericUpDown.Create(Self);
  FPrice.SetBounds(200, 178, 92, 22);
  FPrice.DecimalPlaces := 2;
  FPrice.Increment := 0.25;
  FPrice.SetRange(0, 999.99);
  FPrice.Value := 9.75;
  FPrice.OnValueChanged := @NumberChanged;
  AddToEnabled(FQuantity);
  AddToEnabled(FHexValue);
  AddToEnabled(FPrice);
end;

procedure TRangesPage.BuildGraph;
begin
  AddCaption(Self, 'Throughput of a pretend copy:', 324, PageMargin, 208);
  FMeter := TTransferRateMeter.Create;
  FGraph := TThroughputGraph.Create(Self);
  FGraph.SetBounds(324, 26, 208, 84);
  FGraph.Meter := FMeter;
  FGraph.Hint := 'A throughput graph: speed against how much is done';
  AddToEnabled(AddCommand(Self, '&Run', 324, 116, 80, @RunClicked));
  FCopyTimer := TTimer.Create(Self);
  FCopyTimer.Interval := 0;
  FCopyTimer.OnTimer := @CopyTicked;
end;

procedure TRangesPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 324, 150, 208, 98);
  AddEnabledOption(Group, 10, 22);
  AddOption(Group, 'Re&versed', 10, 46, False, @ReversedChanged).Hint :=
    'The sliders and bars run the other way';
  AddOption(Group, '&Marquee moving', 10, 70, True, @MarqueeChanged);
end;

procedure TRangesPage.SliderChanged(Sender: TControl);
begin
  FBar.Position := FSlider.Position;
  FTextBar.Position := FSlider.Position;
  FVerticalBar.Position := FSlider.Position;
  FScrollBar.Position := FSlider.Position;
  if Sender = FSlider then
    Log('slider ' + IntToStr(FSlider.Position));
end;

procedure TRangesPage.SliderReleased(Sender: TControl);
begin
  Log('released ' + IntToStr(FSlider.Position));
end;

procedure TRangesPage.NumberChanged(Sender: TControl);
begin
  if Sender = FQuantity then
    Log('quantity ' + FQuantity.Editor.Text)
  else if Sender = FHexValue then
    Log('hex ' + FHexValue.Editor.Text)
  else
    Log('price ' + FPrice.Editor.Text);
end;

procedure TRangesPage.RunClicked(Sender: TControl);
begin
  FMeter.Reset;
  FCopyTicks := 0;
  FCopyDone := 0;
  FMeter.AddSample(0, 0, CopyTotal);
  FCopyTimer.Interval := CopyInterval;
  FGraph.Invalidate;
  Log('copy started');
end;

{ The pretend copy: fast, a slow patch in the middle, fast again. }
procedure TRangesPage.CopyTicked(Sender: TTimer);
var
  Step: QWord;
begin
  Inc(FCopyTicks);
  if (FCopyTicks > 15) and (FCopyTicks < 25) then
    Step := 400 * 1024
  else
    Step := 2 * 1024 * 1024 + QWord(FCopyTicks mod 5) * 256 * 1024;
  Inc(FCopyDone, Step);
  if FCopyDone >= CopyTotal then
  begin
    FCopyDone := CopyTotal;
    FCopyTimer.Interval := 0;
    Log('copy done');
  end;
  FMeter.AddSample(QWord(FCopyTicks) * CopyInterval, FCopyDone, CopyTotal);
  FGraph.Invalidate;
end;

procedure TRangesPage.ReversedChanged(Sender: TControl);
var
  Reversed: Boolean;
begin
  Reversed := TCheckBox(Sender).Checked;
  FSlider.Reversed := Reversed;
  FVerticalSlider.Reversed := Reversed;
  FBar.Reversed := Reversed;
  FTextBar.Reversed := Reversed;
  FVerticalBar.Reversed := Reversed;
end;

procedure TRangesPage.MarqueeChanged(Sender: TControl);
begin
  FMarquee.Marquee := TCheckBox(Sender).Checked;
end;

procedure TRangesPage.PageHidden;
begin
  { The copy stops with the page out of sight. }
  if FCopyTimer.Interval <> 0 then
  begin
    FCopyTimer.Interval := 0;
    Log('copy stopped');
  end;
  inherited PageHidden;
end;

procedure TRangesPage.TellPlaces;
begin
  TellPlace('quantity', FQuantity, Scaled(30), RectangleHeight(FQuantity.PixelBounds) div 2);
end;

end.
