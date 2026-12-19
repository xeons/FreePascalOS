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
  A page of the installer's wizard: a panel filling the window's page
  area, with a title (shown above it and in the step list at the left)
  and the plan it reads from and writes to. Enter fills the page from
  the plan when it shows; Leave writes it back when Next is pressed,
  and may refuse (Problem says why, in a message box). The helpers lay
  pages out the same way: a heading, a line of text, a caption over a
  field, top to bottom.
}
unit Installer.Pages;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Controls.Base,
  Controls.Panels,
  Controls.Labels,
  Installation.Plan;

const
  { Logical units. }
  PageMargin = 16;
  FieldWidth = 320;
  FieldHeight = 24;
  LineGap = 8;

type
  TInstallerPage = class(TPanel)
  private
    FNextTop: LongInt;
  protected
    FPlan: PInstallationPlan;
    FWindow: TWindow;
    { A text line (wrapped to the page) at the next place down. }
    function AddText(const Line: string): TLabel;
    { A caption at the next place down; the field goes under it. }
    function AddCaption(const Caption: string): TLabel;
    { Places Control at the next place down (Width wide, Height high). }
    procedure PlaceNext(Control: TControl; Width, Height: LongInt);
    property NextTop: LongInt read FNextTop write FNextTop;
  public
    constructor CreatePage(AParent: TControl; Window: TWindow; Plan: PInstallationPlan); virtual;
    function Title: string; virtual; abstract;
    { The name in "page NAME" lines. }
    function Name: string; virtual; abstract;
    procedure Enter; virtual;
    function Leave(out Problem: string): Boolean; virtual;
    { "place" lines for what a test clicks on this page. }
    procedure TellPlaces; virtual;
    { Whether Next shows (the progress page has none). }
    function AllowsNext: Boolean; virtual;
    function AllowsBack: Boolean; virtual;
  end;
  TInstallerPageClass = class of TInstallerPage;

implementation

uses
  Controls.LayoutRules;

constructor TInstallerPage.CreatePage(AParent: TControl; Window: TWindow; Plan: PInstallationPlan);
begin
  inherited Create(AParent);
  FWindow := Window;
  FPlan := Plan;
  FNextTop := PageMargin;
  Align := AlignClient;
  Visible := False;
end;

procedure TInstallerPage.PlaceNext(Control: TControl; Width, Height: LongInt);
begin
  Control.SetBounds(PageMargin, FNextTop, Width, Height);
  Inc(FNextTop, Height + LineGap);
end;

function TInstallerPage.AddText(const Line: string): TLabel;
var
  Lines: LongInt;
begin
  Result := TLabel.Create(Self);
  Result.Text := Line;
  Result.ShowsMnemonic := False;
  Result.WordWrap := True;
  Lines := 1 + Length(Line) div 80;
  PlaceNext(Result, 2 * FieldWidth, 18 * Lines);
end;

function TInstallerPage.AddCaption(const Caption: string): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Text := Caption;
  Result.SetBounds(PageMargin, FNextTop, FieldWidth, 18);
  Inc(FNextTop, 20);
end;

procedure TInstallerPage.Enter;
begin
end;

function TInstallerPage.Leave(out Problem: string): Boolean;
begin
  Problem := '';
  Result := True;
end;

procedure TInstallerPage.TellPlaces;
begin
end;

function TInstallerPage.AllowsNext: Boolean;
begin
  Result := True;
end;

function TInstallerPage.AllowsBack: Boolean;
begin
  Result := True;
end;

end.
