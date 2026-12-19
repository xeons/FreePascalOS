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
  The Edit boxes page: labels and single-line edit boxes in their
  kinds - two to copy and paste between (Ctrl+C, Ctrl+V, or the right
  click's edit menu), an empty one (to watch its caret blink), one
  with a placeholder, read-only and disabled ones, one taking digits
  only (six at most), one making letters capitals, one aligned right,
  one hiding its text, a password box (which keeps what is typed in a
  buffer of its own) and one dropping suggestions as it is typed in;
  a borderless edit box inside a frame with a button (an address bar,
  dropping pages with their addresses as it is typed in), and labels that wrap and align. The options enable or disable them
  and make the plain ones read-only.

  It prints, besides the watched boxes' changes:

    pasted TEXT           the paste box changed (its text)
    suggestion TEXT       a suggestion was accepted
    address PATH          a page was chosen under the framed box
    place NAME X Y        copy-box, paste-box, caret-box (a point on
                          each) and caret-box-inside (the left of the
                          empty box's inside, where its caret is)
}
unit Gallery.EditBoxesPage;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Controls.Base,
  Controls.Labels,
  Controls.Panels,
  Controls.Buttons,
  Controls.EditBox,
  Controls.PasswordBox,
  Controls.SuggestionList,
  Controls.SuggestionPopup,
  Gallery.PageBase;

type
  TEditBoxesPage = class(TGalleryPage)
  private
    FCopyBox: TEditBox;
    FPasteBox: TEditBox;
    FCaretBox: TEditBox;
    FPlainBoxes: array of TEditBox;
    FSuggestBox: TEditBox;
    FSuggestions: TSuggestionDropDown;
    FWords: TStringList;
    FAccepting: Boolean;
    FAddressBox: TEditBox;
    FAddressPopup: TSuggestionPopup;
    function AddRow(Left, Top: LongInt; const Caption, Name: string): TEditBox;
    procedure BuildLeftColumn;
    procedure BuildRightColumn;
    procedure BuildAddressBar;
    procedure BuildLabels;
    procedure BuildOptions;
    procedure PasteChanged(Sender: TControl);
    procedure SuggestChanged(Sender: TControl);
    procedure SuggestionAccepted(Index: LongInt);
    procedure GoClicked(Sender: TControl);
    procedure AddressChanged(Sender: TControl);
    procedure AddressKeyDown(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
    procedure AddressChosen(Sender: TObject; Index: LongInt);
    procedure ReadOnlyChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Text,
  Controls.TextFilters,
  Controls.Toggles,
  Controls.Keys,
  Controls.LayoutRules;

const
  CaptionWidth = 96;
  BoxWidth = 150;
  RowHeight = 28;
  RightColumn = 278;
  Words: array[0..11] of string = ('apple', 'apricot', 'avocado', 'banana', 'blackberry', 'blueberry', 'cherry',
    'grape', 'grapefruit', 'peach', 'pear', 'plum');

procedure TEditBoxesPage.Build;
var
  Index: LongInt;
begin
  FWords := TStringList.Create;
  for Index := Low(Words) to High(Words) do
    FWords.Add(Words[Index]);
  BuildLeftColumn;
  BuildRightColumn;
  BuildAddressBar;
  BuildLabels;
  BuildOptions;
end;

destructor TEditBoxesPage.Destroy;
begin
  FAddressPopup.Free;
  FSuggestions.Free;
  FWords.Free;
  inherited Destroy;
end;

function TEditBoxesPage.AddRow(Left, Top: LongInt; const Caption, Name: string): TEditBox;
begin
  AddCaption(Self, Caption, Left, Top + 3, CaptionWidth);
  Result := TEditBox.Create(Self);
  Result.SetBounds(Left + CaptionWidth, Top, BoxWidth, 22);
  if Name <> '' then
    AddSubject(Result, Name);
end;

procedure TEditBoxesPage.BuildLeftColumn;
var
  Box: TEditBox;
begin
  FCopyBox := AddRow(PageMargin, PageMargin, 'Copy fr&om:', 'copy box');
  FCopyBox.Text := 'copy me';
  FCopyBox.Hint := 'Ctrl+A and Ctrl+C here, then Ctrl+V in the box below';
  FPasteBox := AddRow(PageMargin, PageMargin + RowHeight, 'Paste &into:', '');
  FPasteBox.OnChange := @PasteChanged;
  FPasteBox.Hint := 'Ctrl+V, or Paste in the right click''s menu';
  AddToEnabled(FPasteBox);
  WatchFocus(FPasteBox, 'paste box');
  FCaretBox := AddRow(PageMargin, PageMargin + 2 * RowHeight, 'Empty:', 'empty box');
  Box := AddRow(PageMargin, PageMargin + 3 * RowHeight, 'Pla&ceholder:', 'placeholder box');
  Box.Placeholder := 'Search';
  Box := AddRow(PageMargin, PageMargin + 4 * RowHeight, 'Read only:', 'read-only box');
  Box.Text := 'Selectable, not changeable';
  Box.ReadOnly := True;
  Box := AddRow(PageMargin, PageMargin + 5 * RowHeight, 'Disabled:', '');
  Box.Text := 'Greyed';
  Box.Enabled := False;
  SetLength(FPlainBoxes, 3);
  FPlainBoxes[0] := FCopyBox;
  FPlainBoxes[1] := FPasteBox;
  FPlainBoxes[2] := FCaretBox;
end;

procedure TEditBoxesPage.BuildRightColumn;
var
  Box: TEditBox;
  Password: TPasswordBox;
begin
  Box := AddRow(RightColumn, PageMargin, '&Digits only:', 'digits box');
  Box.NumbersOnly := True;
  Box.MaximumLength := 6;
  Box.Hint := 'Takes digits only, six at most';
  Box := AddRow(RightColumn, PageMargin + RowHeight, 'Ca&pitals:', 'capitals box');
  Box.CharacterCase := CaseUpper;
  Box := AddRow(RightColumn, PageMargin + 2 * RowHeight, 'Ali&gned right:', 'right box');
  Box.Alignment := AlignTextRight;
  Box.Text := '42.00';
  Box := AddRow(RightColumn, PageMargin + 3 * RowHeight, 'Hidden te&xt:', 'hidden box');
  Box.HidesText := True;
  Box.Text := 'secret';
  AddCaption(Self, 'Pass&word:', RightColumn, PageMargin + 4 * RowHeight + 3, CaptionWidth);
  Password := TPasswordBox.Create(Self);
  Password.SetBounds(RightColumn + CaptionWidth, PageMargin + 4 * RowHeight, BoxWidth, 22);
  Password.Hint := 'A password box: what is typed stays in its own buffer, never in a string';
  AddSubject(Password, 'password box');
  FSuggestBox := AddRow(RightColumn, PageMargin + 5 * RowHeight, '&Suggestions:', '');
  FSuggestBox.Placeholder := 'A fruit';
  FSuggestBox.Hint := 'Type a letter: matching fruit drop below';
  FSuggestBox.OnChange := @SuggestChanged;
  WatchFocus(FSuggestBox, 'suggestion box');
  AddToEnabled(FSuggestBox);
  FSuggestions := TSuggestionDropDown.Create(FSuggestBox, FSuggestBox);
  FSuggestions.OnAccept := @SuggestionAccepted;
end;

{ A field and a button in one frame: the edit box borderless in a
  sunken panel. }
procedure TEditBoxesPage.BuildAddressBar;
var
  Frame: TPanel;
  Field: TEditBox;
  Go: TButton;
begin
  AddCaption(Self, 'In a frame:', PageMargin, 186, CaptionWidth);
  Frame := TPanel.Create(Self);
  Frame.Edge := PanelSunken;
  Frame.SetBounds(PageMargin + CaptionWidth, 182, 424, 26);
  Go := TButton.Create(Frame);
  Go.Text := 'Go';
  Go.Flat := True;
  Go.SetBounds(0, 0, 40, 22);
  Go.Align := AlignRight;
  Go.OnClick := @GoClicked;
  Field := TEditBox.Create(Frame);
  Field.Borderless := True;
  Field.Text := '/home/user/Documents';
  Field.Align := AlignClient;
  Field.OnChange := @AddressChanged;
  Field.OnKeyDown := @AddressKeyDown;
  Field.Hint := 'Type: pages drop below with their addresses (Up, Down, Enter)';
  WatchFocus(Field, 'address box');
  AddToEnabled(Field);
  AddToEnabled(Go);
  FAddressBox := Field;
  FAddressPopup := TSuggestionPopup.Create(Field);
  FAddressPopup.Images := Context.Images;
  FAddressPopup.OnChoose := @AddressChosen;
end;

procedure TEditBoxesPage.BuildLabels;
var
  Group: TGroupBox;
  Caption: TLabel;
begin
  Group := AddSection('Labels', PageMargin, 218, 262, 96);
  AddNote(Group, 'A label that wraps its text onto as many rows as its width needs, here three or so.', 10, 20,
    242, 48);
  Caption := TLabel.Create(Group);
  Caption.ShowsMnemonic := False;
  Caption.Text := 'Aligned right';
  Caption.Alignment := AlignTextRight;
  Caption.SetBounds(10, 70, 242, 18);
end;

procedure TEditBoxesPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', RightColumn, 218, 254, 96);
  AddEnabledOption(Group, 10, 22);
  AddOption(Group, '&Read only (first three)', 10, 46, False, @ReadOnlyChanged);
end;

procedure TEditBoxesPage.PasteChanged(Sender: TControl);
begin
  Log('pasted ' + FPasteBox.Text);
end;

procedure TEditBoxesPage.SuggestChanged(Sender: TControl);
var
  Matches: TStringList;
  Index: LongInt;
  Typed: string;
begin
  if FAccepting then
    Exit;
  Typed := LowerCase(FSuggestBox.Text);
  if Typed = '' then
  begin
    FSuggestions.Close;
    Exit;
  end;
  Matches := TStringList.Create;
  try
    for Index := 0 to FWords.Count - 1 do
      if Copy(FWords[Index], 1, Length(Typed)) = Typed then
        Matches.Add(FWords[Index]);
    FSuggestions.Show(Matches);
  finally
    Matches.Free;
  end;
end;

procedure TEditBoxesPage.SuggestionAccepted(Index: LongInt);
begin
  FAccepting := True;
  try
    if Index >= 0 then
      FSuggestBox.Text := FSuggestions.ChosenText;
  finally
    FAccepting := False;
  end;
  FSuggestions.Close;
  Log('suggestion ' + FSuggestBox.Text);
end;

procedure TEditBoxesPage.GoClicked(Sender: TControl);
begin
  Log('go clicked');
end;

{ Rows of a title and an address, a star on the bookmarked one. }
procedure TEditBoxesPage.AddressChanged(Sender: TControl);
const
  Titles: array[0..3] of string = ('Documents', 'Downloads', 'Pictures', 'Projects');
var
  Rows: TSuggestionRows;
  Index: LongInt;
  Typed: string;
begin
  if FAccepting then
    Exit;
  Typed := LowerCase(FAddressBox.Text);
  Rows := nil;
  for Index := 0 to High(Titles) do
    if (Typed <> '') and (Pos(Typed, LowerCase('/home/user/' + Titles[Index])) > 0) then
    begin
      SetLength(Rows, Length(Rows) + 1);
      Rows[High(Rows)].Title := Titles[Index];
      Rows[High(Rows)].Detail := '/home/user/' + Titles[Index];
      Rows[High(Rows)].ImageIndex := -1;
      Rows[High(Rows)].Marked := Index = 0;
      if Index = 0 then
        Rows[High(Rows)].Note := 'work';
    end;
  FAddressPopup.ShowRows(Rows);
end;

procedure TEditBoxesPage.AddressKeyDown(Sender: TControl; Code, Character, Modifiers: LongWord;
  var Handled: Boolean);
begin
  if not FAddressPopup.IsOpen then
    Exit;
  Handled := True;
  if Code = KeyArrowUp then
    FAddressPopup.MoveHighlight(-1)
  else if Code = KeyArrowDown then
    FAddressPopup.MoveHighlight(1)
  else if IsEnterKey(Code) and (FAddressPopup.Highlighted >= 0) then
    AddressChosen(FAddressPopup, FAddressPopup.Highlighted)
  else if Code = KeyEscape then
    FAddressPopup.Close
  else
    Handled := False;
end;

procedure TEditBoxesPage.AddressChosen(Sender: TObject; Index: LongInt);
begin
  FAccepting := True;
  try
    FAddressBox.Text := FAddressPopup.Rows[Index].Detail;
  finally
    FAccepting := False;
  end;
  FAddressPopup.Close;
  Log('address ' + FAddressBox.Text);
end;

procedure TEditBoxesPage.ReadOnlyChanged(Sender: TControl);
var
  Index: LongInt;
begin
  for Index := 0 to High(FPlainBoxes) do
    FPlainBoxes[Index].ReadOnly := TCheckBox(Sender).Checked;
end;

procedure TEditBoxesPage.TellPlaces;
begin
  TellPlace('copy-box', FCopyBox, Scaled(30), RectangleHeight(FCopyBox.PixelBounds) div 2);
  TellPlace('paste-box', FPasteBox, Scaled(30), RectangleHeight(FPasteBox.PixelBounds) div 2);
  TellPlace('caret-box', FCaretBox, RectangleWidth(FCaretBox.PixelBounds) - Scaled(10),
    RectangleHeight(FCaretBox.PixelBounds) div 2);
  TellPlace('caret-box-inside', FCaretBox, 0, RectangleHeight(FCaretBox.PixelBounds) div 2);
end;

end.
