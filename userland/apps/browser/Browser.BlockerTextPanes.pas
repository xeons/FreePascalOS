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

  The panes follow uBlock Origin's dashboard (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, GPLv3.
}

{
  The dashboard's text panes. My filters: the user's own filters, one a
  line, used once applied. My rules: the permanent rules on the left,
  the temporary ones (what pages use now) on the right, editable; Apply
  makes the text the temporary rules, Save makes the temporary rules
  permanent, Undo puts the permanent ones back. Trusted sites: a
  hostname, a URL with wildcards or /regex/ a line, applied.
}
unit Browser.BlockerTextPanes;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Labels,
  Controls.Buttons,
  Controls.TextEdit;

type
  TBlockerTextPanes = class
  private
    FFilters: TTextEdit;
    FPermanent, FTemporary: TTextEdit;
    FTrusted: TTextEdit;
    procedure ApplyFiltersClicked(Sender: TControl);
    procedure RevertFiltersClicked(Sender: TControl);
    procedure ApplyRulesClicked(Sender: TControl);
    procedure SaveRulesClicked(Sender: TControl);
    procedure UndoRulesClicked(Sender: TControl);
    procedure ApplyTrustedClicked(Sender: TControl);
    procedure RevertTrustedClicked(Sender: TControl);
  public
    constructor Create(FiltersPage, RulesPage, TrustedPage: TControl);
    { Everything from the service again. }
    procedure Fill;
    { The rules panes again (rules changed elsewhere). }
    procedure RulesChanged;
  end;

implementation

uses
  SysUtils,
  Browser.BlockerService,
  Browser.Output;

function Editor(Parent: TControl; Left, Top, Width, Height: LongInt): TTextEdit;
begin
  Result := TTextEdit.Create(Parent);
  Result.SetBounds(Left, Top, Width, Height);
end;

function ButtonAt(Parent: TControl; const Caption: string; Left, Top: LongInt; OnClick: TControlEvent): TButton;
begin
  Result := TButton.Create(Parent);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, 100, 26);
  Result.OnClick := OnClick;
end;

function Caption(Parent: TControl; const Text: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.Text := Text;
  Result.ShowsMnemonic := False;
  Result.SetBounds(Left, Top, Width, 20);
end;

constructor TBlockerTextPanes.Create(FiltersPage, RulesPage, TrustedPage: TControl);
begin
  inherited Create;
  Caption(FiltersPage, 'Your own filters, one a line (uBO and Adblock Plus syntax). ! starts a comment.', 12, 8, 650);
  FFilters := Editor(FiltersPage, 12, 32, 658, 336);
  ButtonAt(FiltersPage, '&Apply', 462, 378, @ApplyFiltersClicked);
  ButtonAt(FiltersPage, '&Revert', 570, 378, @RevertFiltersClicked);

  Caption(RulesPage, 'Permanent rules', 12, 8, 320);
  Caption(RulesPage, 'Temporary rules (in use now)', 346, 8, 320);
  FPermanent := Editor(RulesPage, 12, 32, 324, 336);
  FPermanent.ReadOnly := True;
  FTemporary := Editor(RulesPage, 346, 32, 324, 336);
  ButtonAt(RulesPage, '&Save', 12, 378, @SaveRulesClicked);
  ButtonAt(RulesPage, '&Undo', 120, 378, @UndoRulesClicked);
  ButtonAt(RulesPage, '&Apply', 570, 378, @ApplyRulesClicked);

  Caption(TrustedPage, 'Sites where the content blocker is off: a hostname, an address (* matches anything) ' +
    'or /regex/ a line.', 12, 8, 650);
  FTrusted := Editor(TrustedPage, 12, 32, 658, 336);
  ButtonAt(TrustedPage, '&Apply', 462, 378, @ApplyTrustedClicked);
  ButtonAt(TrustedPage, '&Revert', 570, 378, @RevertTrustedClicked);
  Fill;
end;

procedure TBlockerTextPanes.Fill;
begin
  FFilters.SetAllText(BlockerService.MyFilters);
  FTrusted.SetAllText(BlockerService.TrustedSites.ToText);
  RulesChanged;
end;

procedure TBlockerTextPanes.RulesChanged;
begin
  FPermanent.SetAllText(BlockerService.PermanentRules.ToText);
  FTemporary.SetAllText(BlockerService.SessionRules.ToText);
  FTrusted.SetAllText(BlockerService.TrustedSites.ToText);
end;

procedure TBlockerTextPanes.ApplyFiltersClicked(Sender: TControl);
begin
  BlockerService.SetMyFilters(FFilters.AllText);
  Say('blocker-my-filters ' + IntToStr(FFilters.Lines.Count));
end;

procedure TBlockerTextPanes.RevertFiltersClicked(Sender: TControl);
begin
  FFilters.SetAllText(BlockerService.MyFilters);
end;

procedure TBlockerTextPanes.ApplyRulesClicked(Sender: TControl);
begin
  BlockerService.SetSessionRulesText(FTemporary.AllText);
end;

procedure TBlockerTextPanes.SaveRulesClicked(Sender: TControl);
begin
  BlockerService.SetSessionRulesText(FTemporary.AllText);
  BlockerService.CommitAllRules;
end;

procedure TBlockerTextPanes.UndoRulesClicked(Sender: TControl);
begin
  BlockerService.RevertAllRules;
end;

procedure TBlockerTextPanes.ApplyTrustedClicked(Sender: TControl);
begin
  BlockerService.SetTrustedText(FTrusted.AllText);
end;

procedure TBlockerTextPanes.RevertTrustedClicked(Sender: TControl);
begin
  FTrusted.SetAllText(BlockerService.TrustedSites.ToText);
end;

end.
