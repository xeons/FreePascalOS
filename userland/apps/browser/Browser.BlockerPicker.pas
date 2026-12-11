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

  The tools follow uBlock Origin's element picker and zapper
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, GPLv3.
}

{
  The content blocker's element zapper and element picker, in a small
  window of their own beside the page. The zapper removes every element
  pressed on the page until Done (nothing is saved: the page loaded
  again has them back). The picker lists the filters that would hide
  the element pressed - the site's own ones first, then generic ones,
  then for its resource network filters - in a box that can be edited;
  Preview hides what the filter matches (cosmetic filters) on the page,
  Create adds it to My filters and hides it, Pick chooses again.
}
unit Browser.BlockerPicker;

{$mode objfpc}
{$H+}

interface

uses
  WebView.Control;

procedure StartElementPicker(View: TWebView; Zapper: Boolean);
{ What the page said was pressed while a tool was on. }
procedure BlockerElementPicked(View: TWebView; const PathText, ResourceUrl, Selector, PageUrl: string);
{ A view going away ends a tool on it. }
procedure BlockerViewGone(View: TWebView);

implementation

uses
  SysUtils,
  Classes,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  Controls.ListBox,
  Controls.EditBox,
  Controls.Toggles,
  ContentBlocking.Hostnames,
  ContentBlocking.PickerFilters,
  Browser.BlockerService,
  Browser.Output;

type
  TPickerWindow = class(TControlWindow)
  private
    FView: TWebView;
    FZapper: Boolean;
    FHint: TLabel;
    FList: TListBox;
    FFilter: TEditBox;
    FPreview: TCheckBox;
    FCreate, FPick, FUndo, FQuit: TButton;
    FZapped: Integer;
    procedure ListChanged(Sender: TControl);
    procedure FilterChanged(Sender: TControl);
    procedure PreviewChanged(Sender: TControl);
    procedure CreateClicked(Sender: TControl);
    procedure PickClicked(Sender: TControl);
    procedure QuitClicked(Sender: TControl);
    procedure UndoClicked(Sender: TControl);
    procedure ShowZapped;
    function CosmeticSelector: string;
    procedure UpdatePreview;
    procedure Arrange;
  protected
    procedure CloseRequested; override;
  public
    constructor Create;
    procedure Start(View: TWebView; Zapper: Boolean);
    procedure Stop;
    procedure Picked(const PathText, ResourceUrl, Selector, PageUrl: string);
    property View: TWebView read FView;
  end;

var
  PickerWindow: TPickerWindow;

constructor TPickerWindow.Create;
begin
  inherited Create('Element Picker', 160, 160, 420, 300);
  IconName := 'content-blocker';
  FHint := TLabel.Create(Root);
  FHint.ShowsMnemonic := False;
  FHint.WordWrap := True;
  FHint.SetBounds(10, 8, 400, 34);
  FList := TListBox.Create(Root);
  FList.SetBounds(10, 46, 400, 140);
  FList.OnChange := @ListChanged;
  FFilter := TEditBox.Create(Root);
  FFilter.SetBounds(10, 192, 400, 24);
  FFilter.Placeholder := 'The filter';
  FFilter.OnChange := @FilterChanged;
  FPreview := TCheckBox.Create(Root);
  FPreview.Text := 'P&review';
  FPreview.SetBounds(10, 226, 100, 22);
  FPreview.OnChange := @PreviewChanged;
  FPick := TButton.Create(Root);
  FPick.Text := '&Pick';
  FPick.SetBounds(150, 262, 80, 28);
  FPick.OnClick := @PickClicked;
  FCreate := TButton.Create(Root);
  FCreate.Text := '&Create';
  FCreate.SetBounds(240, 262, 80, 28);
  FCreate.OnClick := @CreateClicked;
  FUndo := TButton.Create(Root);
  FUndo.Text := '&Undo';
  FUndo.Hint := 'Bring back the element removed last';
  FUndo.OnClick := @UndoClicked;
  FQuit := TButton.Create(Root);
  FQuit.Text := '&Quit';
  FQuit.SetBounds(330, 262, 80, 28);
  FQuit.OnClick := @QuitClicked;
end;

procedure TPickerWindow.Arrange;
begin
  FList.Visible := not FZapper;
  FFilter.Visible := not FZapper;
  FPreview.Visible := not FZapper;
  FPick.Visible := not FZapper;
  FCreate.Visible := not FZapper;
  FUndo.Visible := FZapper;
  if FZapper then
  begin
    Title := 'Element Zapper';
    FQuit.Text := '&Done';
    FUndo.SetBounds(240, 50, 80, 28);
    FUndo.Enabled := FZapped > 0;
    FQuit.SetBounds(330, 50, 80, 28);
    SetClientSize(420, 88);
  end
  else
  begin
    Title := 'Element Picker';
    FQuit.Text := '&Quit';
    FQuit.SetBounds(330, 262, 80, 28);
    SetClientSize(420, 300);
  end;
end;

procedure TPickerWindow.Start(View: TWebView; Zapper: Boolean);
begin
  if (FView <> nil) and (FView <> View) then
    Stop;
  FView := View;
  FZapper := Zapper;
  FZapped := 0;
  FList.Items.Clear;
  FList.Invalidate;
  FFilter.Text := '';
  FPreview.Checked := False;
  if Zapper then
    FHint.Text := 'Press the elements on the page to remove them. They come back when the page is loaded again.'
  else
    FHint.Text := 'Press the element on the page that should be hidden.';
  Arrange;
  FView.StartPicking;
  Show;
end;

procedure TPickerWindow.Stop;
begin
  if FView <> nil then
  begin
    FView.StopPicking;
    FView := nil;
  end;
  Hide;
end;

procedure TPickerWindow.CloseRequested;
begin
  Stop;
end;

procedure TPickerWindow.Picked(const PathText, ResourceUrl, Selector, PageUrl: string);
var
  Path: TPickedPath;
  Candidates: TStringArray;
  Hostname: string;
  Index: Integer;
begin
  if FZapper then
  begin
    if Selector <> '' then
    begin
      FView.HideSelector(Selector);
      Inc(FZapped);
    end;
    ShowZapped;
    Exit;
  end;
  { One element at a time: the page is the user's again while choosing. }
  FView.StopPicking;
  Hostname := HostnameFromUrl(PageUrl);
  Path := DecodePickedPath(PathText);
  FList.Items.Clear;
  Candidates := CosmeticCandidates(Path);
  for Index := 0 to High(Candidates) do
    FList.Items.Add(CosmeticFilterFor(Hostname, Candidates[Index], False));
  for Index := 0 to High(Candidates) do
    FList.Items.Add(CosmeticFilterFor(Hostname, Candidates[Index], True));
  if ResourceUrl <> '' then
  begin
    Candidates := NetworkCandidates(ResourceUrl);
    for Index := 0 to High(Candidates) do
      FList.Items.Add(Candidates[Index]);
  end;
  FList.Invalidate;
  FHint.Text := 'Choose a filter, change it if you like, then Create.';
  if FList.Items.Count > 0 then
    FList.ItemIndex := 0
  else if Selector <> '' then
    FFilter.Text := CosmeticFilterFor(Hostname, Selector, False);
  Activate;
end;

{ The selector of the filter in the box ('' for a network filter). }
function TPickerWindow.CosmeticSelector: string;
var
  Text: string;
  Position: Integer;
begin
  Text := Trim(FFilter.Text);
  Position := Pos('##', Text);
  if Position = 0 then
    Exit('');
  Result := Copy(Text, Position + 2, Length(Text));
end;

procedure TPickerWindow.UpdatePreview;
begin
  if FView = nil then
    Exit;
  if FPreview.Checked then
    FView.PreviewSelector(CosmeticSelector)
  else
    FView.PreviewSelector('');
end;

procedure TPickerWindow.ListChanged(Sender: TControl);
begin
  if (FList.ItemIndex >= 0) and (FList.ItemIndex < FList.Items.Count) then
    FFilter.Text := FList.Items[FList.ItemIndex];
  UpdatePreview;
end;

procedure TPickerWindow.FilterChanged(Sender: TControl);
begin
  UpdatePreview;
end;

procedure TPickerWindow.PreviewChanged(Sender: TControl);
begin
  UpdatePreview;
end;

procedure TPickerWindow.CreateClicked(Sender: TControl);
var
  Filter, Selector: string;
begin
  Filter := Trim(FFilter.Text);
  if Filter = '' then
    Exit;
  BlockerService.AddMyFilter(Filter);
  Selector := CosmeticSelector;
  if (FView <> nil) and (Selector <> '') then
  begin
    FView.PreviewSelector('');
    FView.HideSelector(Selector);
  end;
  Say('blocker-filter-created ' + Filter);
  Stop;
end;

procedure TPickerWindow.PickClicked(Sender: TControl);
begin
  if FView = nil then
    Exit;
  FView.PreviewSelector('');
  FPreview.Checked := False;
  FView.StartPicking;
  FHint.Text := 'Press the element on the page that should be hidden.';
end;

procedure TPickerWindow.ShowZapped;
begin
  if FZapped = 0 then
    FHint.Text := 'Press the elements on the page to remove them. They come back when the page is loaded again.'
  else
    FHint.Text := IntToStr(FZapped) + ' removed. Press more elements, Undo, or Done.';
  FUndo.Enabled := FZapped > 0;
end;

{ The zapper's history: the element removed last comes back. }
procedure TPickerWindow.UndoClicked(Sender: TControl);
begin
  if (FView = nil) or (FZapped = 0) then
    Exit;
  FView.UnhideLastSelector;
  Dec(FZapped);
  ShowZapped;
end;

procedure TPickerWindow.QuitClicked(Sender: TControl);
begin
  Stop;
end;

procedure StartElementPicker(View: TWebView; Zapper: Boolean);
begin
  if View = nil then
    Exit;
  if PickerWindow = nil then
    PickerWindow := TPickerWindow.Create;
  PickerWindow.Start(View, Zapper);
  PickerWindow.Activate;
  Say('blocker-picker ' + BoolToStr(Zapper, 'zapper', 'picker'));
end;

procedure BlockerElementPicked(View: TWebView; const PathText, ResourceUrl, Selector, PageUrl: string);
begin
  if (PickerWindow = nil) or (PickerWindow.View <> View) then
    Exit;
  Say('blocker-picked ' + Selector);
  PickerWindow.Picked(PathText, ResourceUrl, Selector, PageUrl);
end;

procedure BlockerViewGone(View: TWebView);
begin
  if (PickerWindow <> nil) and (PickerWindow.View = View) then
    PickerWindow.Stop;
end;

end.
