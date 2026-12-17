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
  The find and replace dialogs, as a user knows them: what to look for
  (and what to put instead), Match whole word only, Match case, and Up
  or Down (find).

  The dialog stays open while the user finds one match after another:
  its buttons do not end it but tell the program (OnFindNext, OnReplace,
  OnReplaceAll), which searches its own text (a multi-line edit box's
  FindText, ReplaceNext and ReplaceAll with Options, say) and can tell
  the user it found nothing in a message box owned by the dialog.
  Cancel, Escape or the close button end it. Enter presses Find Next;
  Find Next, Replace and Replace All are greyed while there is nothing
  to look for.

  ExecuteModeless is the usual way: the dialog shows beside the window
  searched, which still takes input (F3 finding again, say), until it
  is closed (OnClosed); the program keeps it and shows it again.
  Execute shows it modally instead.

  The boxes are combo boxes holding what was looked for (and put
  instead) before, most recent first: the program's session's and its
  earlier runs' (Controls.SearchHistory). A text is remembered when a
  button uses it.

  The parts below the boxes are the program's choice (CreateFindDialogWith):
  match case, whole word, direction (the replace dialog's too, when
  asked), Wrap around (the search going on from the other end) and a
  Help button (OnHelp); each shown part can be greyed (EnablePart).
}
unit Controls.FindDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Controls.Base,
  Controls.EditBox,
  Controls.ComboBox,
  Controls.Toggles,
  Controls.Buttons,
  Controls.Dialogs,
  Controls.TextSearch;

type
  TFindDialog = class;
  TFindDialogEvent = procedure(Dialog: TFindDialog) of object;

  { The parts of the dialog the program may show. }
  TFindDialogPart = (FindPartMatchCase, FindPartWholeWord, FindPartDirection, FindPartWrapAround, FindPartHelp);
  TFindDialogParts = set of TFindDialogPart;

const
  { What CreateFindDialog shows: whole word and match case, and the
    find dialog's direction. }
  DefaultFindDialogParts = [FindPartMatchCase, FindPartWholeWord, FindPartDirection];
  DefaultReplaceDialogParts = [FindPartMatchCase, FindPartWholeWord];

type

  TFindDialog = class(TDialog)
  private
    FReplacing: Boolean;
    FFindCombo: TComboBox;
    FReplaceCombo: TComboBox;
    FParts: TFindDialogParts;
    FMatchCaseBox: TCheckBox;
    FWholeWordBox: TCheckBox;
    FWrapAroundBox: TCheckBox;
    FDirectionBox: TControl;
    FUpButton: TRadioButton;
    FDownButton: TRadioButton;
    FFindNextButton: TButton;
    FReplaceButton: TButton;
    FReplaceAllButton: TButton;
    FHelpButton: TButton;
    FOnFindNext: TFindDialogEvent;
    FOnReplace: TFindDialogEvent;
    FOnReplaceAll: TFindDialogEvent;
    FOnHelp: TFindDialogEvent;
    procedure BuildControls;
    function BuildOptions(Top: LongInt): LongInt;
    function AddCommandButton(const Caption: string; Top: LongInt; Handler: TControlEvent): TButton;
    function AddHistoryCombo(const Caption: string; Top: LongInt): TComboBox;
    procedure FillHistory;
    procedure RememberTexts;
    procedure FindTextChanged(Sender: TControl);
    procedure FindNextClicked(Sender: TControl);
    procedure ReplaceClicked(Sender: TControl);
    procedure ReplaceAllClicked(Sender: TControl);
    procedure HelpClicked(Sender: TControl);
    procedure PrepareToShow;
    function GetFindText: string;
    procedure SetFindText(const Value: string);
    function GetReplaceText: string;
    procedure SetReplaceText(const Value: string);
    function GetMatchCase: Boolean;
    procedure SetMatchCase(Value: Boolean);
    function GetDirection: TSearchDirection;
    procedure SetDirection(Value: TSearchDirection);
    function GetWholeWord: Boolean;
    procedure SetWholeWord(Value: Boolean);
    function GetWrapAround: Boolean;
    procedure SetWrapAround(Value: Boolean);
    function GetFindEdit: TEditBox;
    function GetReplaceEdit: TEditBox;
  public
    { Replacing: the replace dialog (else the find dialog), with the
      default parts. AOwner: the window searched. }
    constructor CreateFindDialog(const ATitle: string; Replacing: Boolean; AOwner: TWindow);
    { The same with the parts given shown (the replace dialog gets a
      direction only when asked). }
    constructor CreateFindDialogWith(const ATitle: string; Replacing: Boolean; AOwner: TWindow;
      Parts: TFindDialogParts);
    { Shows it modally until it is closed (the text to find selected). }
    procedure Execute;
    { Shows it (the text to find selected) and returns at once; the
      window searched still takes input. Shown already: brought forward. }
    procedure ExecuteModeless;
    { Greys a part out (it keeps its value). }
    procedure EnablePart(Part: TFindDialogPart; IsEnabled: Boolean);
    { The options as Controls.TextSearch takes them (always down when
      replacing without a direction). }
    function Options: TSearchOptions;
    property FindText: string read GetFindText write SetFindText;
    property ReplaceText: string read GetReplaceText write SetReplaceText;
    property MatchCase: Boolean read GetMatchCase write SetMatchCase;
    { Only whole words match (False without the box). }
    property WholeWord: Boolean read GetWholeWord write SetWholeWord;
    { The search goes on from the other end (False without the box). }
    property WrapAround: Boolean read GetWrapAround write SetWrapAround;
    property Direction: TSearchDirection read GetDirection write SetDirection;
    property Parts: TFindDialogParts read FParts;
    property Replacing: Boolean read FReplacing;
    { The boxes' edit boxes (nil: the find dialog's replace box). }
    property FindEdit: TEditBox read GetFindEdit;
    property ReplaceEdit: TEditBox read GetReplaceEdit;
    property FindCombo: TComboBox read FFindCombo;
    property ReplaceCombo: TComboBox read FReplaceCombo;
    property FindNextButton: TButton read FFindNextButton;
    property HelpButton: TButton read FHelpButton;
    property OnFindNext: TFindDialogEvent read FOnFindNext write FOnFindNext;
    property OnReplace: TFindDialogEvent read FOnReplace write FOnReplace;
    property OnReplaceAll: TFindDialogEvent read FOnReplaceAll write FOnReplaceAll;
    property OnHelp: TFindDialogEvent read FOnHelp write FOnHelp;
  end;

implementation

uses
  SysUtils,
  Controls.Labels,
  Controls.Panels,
  Controls.CommonDialogs,
  Controls.SearchHistory;

const
  DialogWidth = 384;
  LabelWidth = 84;
  FieldLeft = 96;
  FieldWidth = 184;
  FieldHeight = 22;
  FieldStep = 28;
  ButtonLeft = 292;
  ButtonStep = 28;
  OptionRowHeight = 22;
  OptionWidth = 164;
  DirectionLeft = 172;
  DirectionWidth = 108;
  DirectionHeight = 46;

constructor TFindDialog.CreateFindDialog(const ATitle: string; Replacing: Boolean; AOwner: TWindow);
begin
  if Replacing then
    CreateFindDialogWith(ATitle, Replacing, AOwner, DefaultReplaceDialogParts)
  else
    CreateFindDialogWith(ATitle, Replacing, AOwner, DefaultFindDialogParts);
end;

{ The rows the check boxes take. }
function OptionRows(Parts: TFindDialogParts): LongInt;
begin
  Result := 0;
  if FindPartWholeWord in Parts then
    Inc(Result);
  if FindPartMatchCase in Parts then
    Inc(Result);
  if FindPartWrapAround in Parts then
    Inc(Result);
end;

{ Height of the client area: the options under the boxes, or the column
  of buttons, whichever reaches further. }
function DialogHeightFor(Replacing: Boolean; Parts: TFindDialogParts): LongInt;
var
  Fields: LongInt;
  Options: LongInt;
  Buttons: LongInt;
begin
  Fields := 1;
  if Replacing then
    Fields := 2;
  Options := DialogMargin + Fields * FieldStep + 6 + OptionRows(Parts) * OptionRowHeight;
  if (FindPartDirection in Parts) and (Options < DialogMargin + Fields * FieldStep + DirectionHeight) then
    Options := DialogMargin + Fields * FieldStep + DirectionHeight;
  Buttons := 2;
  if Replacing then
    Inc(Buttons, 2);
  if FindPartHelp in Parts then
    Inc(Buttons);
  Buttons := DialogMargin + Buttons * ButtonStep - (ButtonStep - DialogButtonHeight);
  if Buttons > Options then
    Result := Buttons + DialogMargin
  else
    Result := Options + DialogMargin;
end;

constructor TFindDialog.CreateFindDialogWith(const ATitle: string; Replacing: Boolean; AOwner: TWindow;
  Parts: TFindDialogParts);
begin
  inherited CreateDialog(ATitle, DialogWidth, DialogHeightFor(Replacing, Parts), AOwner);
  FReplacing := Replacing;
  FParts := Parts;
  BuildControls;
  FillHistory;
  FindTextChanged(nil);
end;

function TFindDialog.AddCommandButton(const Caption: string; Top: LongInt; Handler: TControlEvent): TButton;
begin
  Result := TButton.Create(Root);
  Result.Text := Caption;
  Result.SetBounds(ButtonLeft, Top, DialogButtonWidth + 8, DialogButtonHeight);
  Result.OnClick := Handler;
end;

function TFindDialog.AddHistoryCombo(const Caption: string; Top: LongInt): TComboBox;
var
  Heading: TLabel;
begin
  Heading := TLabel.Create(Root);
  Heading.Text := Caption;
  Heading.SetBounds(DialogMargin, Top + 3, LabelWidth, 16);
  Result := TComboBox.Create(Root);
  Result.Editable := True;
  Result.SetBounds(FieldLeft, Top, FieldWidth, FieldHeight);
end;

{ The check boxes in a column from Top, the direction beside them;
  where they end. }
function TFindDialog.BuildOptions(Top: LongInt): LongInt;
var
  Row: LongInt;
  DirectionGroup: TGroupBox;

  function AddOption(const Caption: string; Part: TFindDialogPart): TCheckBox;
  begin
    Result := TCheckBox.Create(Root);
    Result.Text := Caption;
    Result.SetBounds(DialogMargin, Top + 6 + Row * OptionRowHeight, OptionWidth, 20);
    Result.Visible := Part in FParts;
    if Part in FParts then
      Inc(Row);
  end;

begin
  Row := 0;
  FWholeWordBox := AddOption('Match &whole word only', FindPartWholeWord);
  FMatchCaseBox := AddOption('Match &case', FindPartMatchCase);
  FWrapAroundBox := AddOption('Wrap ar&ound', FindPartWrapAround);
  Result := Top + 6 + Row * OptionRowHeight;
  if FindPartDirection in FParts then
  begin
    DirectionGroup := TGroupBox.Create(Root);
    FDirectionBox := DirectionGroup;
    DirectionGroup.Text := 'Direction';
    DirectionGroup.SetBounds(DirectionLeft, Top, DirectionWidth, DirectionHeight);
    FUpButton := TRadioButton.Create(DirectionGroup);
    FUpButton.Text := '&Up';
    FUpButton.SetBounds(8, 20, 44, 20);
    FDownButton := TRadioButton.Create(DirectionGroup);
    FDownButton.Text := '&Down';
    FDownButton.SetBounds(52, 20, 52, 20);
    FDownButton.Checked := True;
    if Result < Top + DirectionHeight then
      Result := Top + DirectionHeight;
  end;
end;

procedure TFindDialog.BuildControls;
var
  Top: LongInt;
  ButtonTop: LongInt;
begin
  Top := DialogMargin;
  FFindCombo := AddHistoryCombo('Fi&nd what:', Top);
  FFindCombo.OnChange := @FindTextChanged;
  Inc(Top, FieldStep);
  if FReplacing then
  begin
    FReplaceCombo := AddHistoryCombo('Re&place with:', Top);
    Inc(Top, FieldStep);
  end;
  BuildOptions(Top);
  ButtonTop := DialogMargin;
  FFindNextButton := AddCommandButton('&Find Next', ButtonTop, @FindNextClicked);
  FFindNextButton.IsDefault := True;
  DefaultControl := FFindNextButton;
  if FReplacing then
  begin
    Inc(ButtonTop, ButtonStep);
    FReplaceButton := AddCommandButton('&Replace', ButtonTop, @ReplaceClicked);
    Inc(ButtonTop, ButtonStep);
    FReplaceAllButton := AddCommandButton('Replace &All', ButtonTop, @ReplaceAllClicked);
  end;
  Inc(ButtonTop, ButtonStep);
  AddButton('Cancel', ResultCancel, ButtonLeft, ButtonTop, DialogButtonWidth + 8, DialogButtonHeight, False, True);
  if FindPartHelp in FParts then
  begin
    Inc(ButtonTop, ButtonStep);
    FHelpButton := AddCommandButton('&Help', ButtonTop, @HelpClicked);
  end;
end;

procedure TFindDialog.FillHistory;
var
  Texts: TStringArray;
  Index: LongInt;
begin
  Texts := SearchHistory(HistoryFind);
  for Index := 0 to High(Texts) do
    FFindCombo.Items.Add(Texts[Index]);
  if FReplaceCombo = nil then
    Exit;
  Texts := SearchHistory(HistoryReplace);
  for Index := 0 to High(Texts) do
    FReplaceCombo.Items.Add(Texts[Index]);
end;

{ The texts a button used go first in the history, and in the lists. }
procedure TFindDialog.RememberTexts;

  procedure PutFirst(Combo: TComboBox; Kind: TSearchHistoryKind);
  var
    Text: string;
    Index: LongInt;
  begin
    Text := Combo.EditBox.Text;
    if Text = '' then
      Exit;
    RememberSearchText(Kind, Text);
    if (Combo.Items.Count > 0) and (Combo.Items[0] = Text) then
      Exit;
    Index := Combo.Items.IndexOf(Text);
    if Index >= 0 then
      Combo.Items.Delete(Index);
    Combo.Items.Insert(0, Text);
    while Combo.Items.Count > SearchHistoryLength do
      Combo.Items.Delete(Combo.Items.Count - 1);
    { The box keeps showing the text (changing the list may choose an
      item). }
    if Combo.EditBox.Text <> Text then
      Combo.EditBox.Text := Text;
  end;

begin
  PutFirst(FFindCombo, HistoryFind);
  if FReplaceCombo <> nil then
    PutFirst(FReplaceCombo, HistoryReplace);
end;

procedure TFindDialog.FindTextChanged(Sender: TControl);
var
  HasText: Boolean;
begin
  HasText := FindText <> '';
  FFindNextButton.Enabled := HasText;
  if FReplaceButton <> nil then
  begin
    FReplaceButton.Enabled := HasText;
    FReplaceAllButton.Enabled := HasText;
  end;
end;

procedure TFindDialog.PrepareToShow;
begin
  FindTextChanged(nil);
  FocusControl(FFindCombo.EditBox);
  FFindCombo.EditBox.SelectAll;
end;

procedure TFindDialog.Execute;
begin
  PrepareToShow;
  ShowModal;
end;

procedure TFindDialog.ExecuteModeless;
begin
  PrepareToShow;
  if Modeless then
    Activate
  else
    ShowModeless;
end;

procedure TFindDialog.EnablePart(Part: TFindDialogPart; IsEnabled: Boolean);
begin
  case Part of
    FindPartMatchCase: FMatchCaseBox.Enabled := IsEnabled;
    FindPartWholeWord: FWholeWordBox.Enabled := IsEnabled;
    FindPartWrapAround: FWrapAroundBox.Enabled := IsEnabled;
    FindPartHelp: if FHelpButton <> nil then FHelpButton.Enabled := IsEnabled;
    FindPartDirection:
      if FDirectionBox <> nil then
      begin
        FDirectionBox.Enabled := IsEnabled;
        FUpButton.Enabled := IsEnabled;
        FDownButton.Enabled := IsEnabled;
      end;
  end;
end;

procedure TFindDialog.FindNextClicked(Sender: TControl);
begin
  if FindText = '' then
    Exit;
  RememberTexts;
  if Assigned(FOnFindNext) then
    FOnFindNext(Self);
end;

procedure TFindDialog.ReplaceClicked(Sender: TControl);
begin
  if FindText = '' then
    Exit;
  RememberTexts;
  if Assigned(FOnReplace) then
    FOnReplace(Self);
end;

procedure TFindDialog.ReplaceAllClicked(Sender: TControl);
begin
  if FindText = '' then
    Exit;
  RememberTexts;
  if Assigned(FOnReplaceAll) then
    FOnReplaceAll(Self);
end;

procedure TFindDialog.HelpClicked(Sender: TControl);
begin
  if Assigned(FOnHelp) then
    FOnHelp(Self);
end;

function TFindDialog.Options: TSearchOptions;
begin
  Result := MakeSearchOptions(MatchCase, Direction, WholeWord, WrapAround);
end;

function TFindDialog.GetFindEdit: TEditBox;
begin
  Result := FFindCombo.EditBox;
end;

function TFindDialog.GetReplaceEdit: TEditBox;
begin
  if FReplaceCombo = nil then
    Exit(nil);
  Result := FReplaceCombo.EditBox;
end;

function TFindDialog.GetFindText: string;
begin
  Result := FFindCombo.EditBox.Text;
end;

procedure TFindDialog.SetFindText(const Value: string);
begin
  FFindCombo.EditBox.Text := Value;
  FindTextChanged(nil);
end;

function TFindDialog.GetReplaceText: string;
begin
  if FReplaceCombo = nil then
    Exit('');
  Result := FReplaceCombo.EditBox.Text;
end;

procedure TFindDialog.SetReplaceText(const Value: string);
begin
  if FReplaceCombo <> nil then
    FReplaceCombo.EditBox.Text := Value;
end;

function TFindDialog.GetMatchCase: Boolean;
begin
  Result := (FindPartMatchCase in FParts) and FMatchCaseBox.Checked;
end;

procedure TFindDialog.SetMatchCase(Value: Boolean);
begin
  FMatchCaseBox.Checked := Value;
end;

function TFindDialog.GetWholeWord: Boolean;
begin
  Result := (FindPartWholeWord in FParts) and FWholeWordBox.Checked;
end;

procedure TFindDialog.SetWholeWord(Value: Boolean);
begin
  FWholeWordBox.Checked := Value;
end;

function TFindDialog.GetWrapAround: Boolean;
begin
  Result := (FindPartWrapAround in FParts) and FWrapAroundBox.Checked;
end;

procedure TFindDialog.SetWrapAround(Value: Boolean);
begin
  FWrapAroundBox.Checked := Value;
end;

function TFindDialog.GetDirection: TSearchDirection;
begin
  if (FUpButton <> nil) and FUpButton.Checked then
    Result := SearchUp
  else
    Result := SearchDown;
end;

procedure TFindDialog.SetDirection(Value: TSearchDirection);
begin
  if FUpButton = nil then
    Exit;
  FUpButton.Checked := Value = SearchUp;
  FDownButton.Checked := Value = SearchDown;
end;

end.
