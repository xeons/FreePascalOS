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
  The Charts page: the charts view (Gallery.ChartsView) filling it; its
  live chart moves on only while the page is shown.

  It prints, besides the view's lines:

    place charts-variant X Y  the button switching the variants
}
unit Gallery.ChartsPage;

{$mode objfpc}
{$H+}

interface

uses
  Gallery.ChartsView,
  Gallery.PageBase;

type
  TChartsPage = class(TGalleryPage)
  private
    FView: TChartsView;
  protected
    procedure Build; override;
  public
    procedure PageShown; override;
    procedure PageHidden; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  Controls.Base;

procedure TChartsPage.Build;
begin
  AutoScroll := False;
  FView := TChartsView.Create(Self);
  FView.Align := AlignClient;
  FView.OnLog := @Log;
end;

procedure TChartsPage.PageShown;
begin
  FView.Running := True;
  inherited PageShown;
end;

procedure TChartsPage.PageHidden;
begin
  FView.Running := False;
  inherited PageHidden;
end;

procedure TChartsPage.TellPlaces;
begin
  TellMiddle('charts-variant', FView.VariantButton);
end;

end.
