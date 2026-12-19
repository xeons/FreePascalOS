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
  The Multi-line text page: a multi-line edit box with buttons that
  find and replace in it (the find and replace dialogs, modeless beside
  the window), undo and redo, select everything and choose its font
  (the font dialog), and a read-only text view under it. The options
  wrap the edit box's words, make it read-only, let Tab type a tab and
  enable or disable it all.

  It prints:

    edit LINES            the edit box changed (its line count)
    caret LINE COLUMN     its caret moved
    found TEXT | not-found TEXT   Find Next in the find dialog
    replaced N            Replace All replaced N matches
    font TENTHS WEIGHT    the font dialog's choice
    place text-edit X Y   a point in the edit box
}
unit Gallery.TextPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.Buttons,
  Controls.TextView,
  Controls.TextEdit,
  Controls.FindDialog,
  Gallery.PageBase;

type
  TTextPage = class(TGalleryPage)
  private
    FEdit: TTextEdit;
    FView: TTextView;
    FFindDialog: TFindDialog;
    FReplaceDialog: TFindDialog;
    procedure BuildCommands;
    procedure BuildOptions;
    procedure EditChanged(Sender: TControl);
    procedure CaretMoved(Sender: TControl);
    procedure FindClicked(Sender: TControl);
    procedure ReplaceClicked(Sender: TControl);
    procedure UndoClicked(Sender: TControl);
    procedure RedoClicked(Sender: TControl);
    procedure SelectAllClicked(Sender: TControl);
    procedure FontClicked(Sender: TControl);
    procedure FindNext(Dialog: TFindDialog);
    procedure ReplaceNext(Dialog: TFindDialog);
    procedure ReplaceEvery(Dialog: TFindDialog);
    procedure WrapChanged(Sender: TControl);
    procedure ReadOnlyChanged(Sender: TControl);
    procedure TabsChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    destructor Destroy; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Windowing.Connection,
  Windowing.Fonts,
  Controls.Toggles,
  Controls.MessageBoxes,
  Controls.FontDialog;

const
  ViewText = 'A text view shows text it does not let the user change: a log, a licence, the output of a ' +
    'command. It wraps its words to its width, scrolls, and its text can be selected and copied.'#10 +
    'The edit box above is the same with editing: typing, the clipboard, undo and redo, finding and ' +
    'replacing.';

procedure TTextPage.Build;
begin
  FEdit := TTextEdit.Create(Self);
  FEdit.SetBounds(PageMargin, PageMargin, 330, 170);
  FEdit.SetAllText('Lines of text'#10'to edit'#10'here');
  FEdit.OnChange := @EditChanged;
  FEdit.OnCaretMoved := @CaretMoved;
  FEdit.Hint := 'A multi-line edit box';
  WatchFocus(FEdit, 'edit box');
  AddToEnabled(FEdit);
  BuildCommands;
  BuildOptions;
  FView := TTextView.Create(Self);
  FView.SetBounds(PageMargin, 186, 524, 92);
  FView.WordWrap := True;
  FView.SetAllText(ViewText);
  FView.Hint := 'A read-only text view';
  AddSubject(FView, 'text view');
end;

destructor TTextPage.Destroy;
begin
  FFindDialog.Free;
  FReplaceDialog.Free;
  inherited Destroy;
end;

procedure TTextPage.BuildCommands;
const
  Left = 346;
  Width = 90;
begin
  AddToEnabled(AddCommand(Self, 'F&ind...', Left, PageMargin, Width, @FindClicked));
  AddToEnabled(AddCommand(Self, 'Re&place...', Left, PageMargin + 28, Width, @ReplaceClicked));
  AddToEnabled(AddCommand(Self, '&Undo', Left, PageMargin + 56, Width, @UndoClicked));
  AddToEnabled(AddCommand(Self, 'R&edo', Left, PageMargin + 84, Width, @RedoClicked));
  AddToEnabled(AddCommand(Self, 'Select &all', Left, PageMargin + 112, Width, @SelectAllClicked));
  AddToEnabled(AddCommand(Self, 'Fo&nt...', Left, PageMargin + 140, Width, @FontClicked));
end;

procedure TTextPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 442, PageMargin, 90, 170);
  AddEnabledOption(Group, 8, 22);
  AddOption(Group, '&Wrap', 8, 46, False, @WrapChanged);
  AddOption(Group, '&Read only', 8, 70, False, @ReadOnlyChanged);
  AddOption(Group, '&Tabs', 8, 94, False, @TabsChanged).Hint := 'Tab types a tab instead of moving on';
end;

procedure TTextPage.EditChanged(Sender: TControl);
begin
  Log('edit ' + IntToStr(FEdit.Lines.Count));
end;

procedure TTextPage.CaretMoved(Sender: TControl);
begin
  Log(Format('caret %d %d', [FEdit.CaretLine + 1, FEdit.CaretColumn + 1]));
end;

procedure TTextPage.FindClicked(Sender: TControl);
begin
  if FFindDialog = nil then
  begin
    FFindDialog := TFindDialog.CreateFindDialogWith('Find', False, Context.Window,
      DefaultFindDialogParts + [FindPartWrapAround]);
    FFindDialog.OnFindNext := @FindNext;
  end;
  FFindDialog.ExecuteModeless;
end;

procedure TTextPage.ReplaceClicked(Sender: TControl);
begin
  if FReplaceDialog = nil then
  begin
    FReplaceDialog := TFindDialog.CreateFindDialog('Replace', True, Context.Window);
    FReplaceDialog.OnFindNext := @FindNext;
    FReplaceDialog.OnReplace := @ReplaceNext;
    FReplaceDialog.OnReplaceAll := @ReplaceEvery;
  end;
  FReplaceDialog.ExecuteModeless;
end;

procedure TTextPage.FindNext(Dialog: TFindDialog);
begin
  if FEdit.FindText(Dialog.FindText, Dialog.Options) then
    Log('found ' + Dialog.FindText)
  else
  begin
    Log('not-found ' + Dialog.FindText);
    ShowMessageBox('Find', 'Cannot find "' + Dialog.FindText + '".', MessageOk, SignInformation, Dialog);
  end;
end;

procedure TTextPage.ReplaceNext(Dialog: TFindDialog);
begin
  if not FEdit.ReplaceNext(Dialog.FindText, Dialog.ReplaceText, Dialog.Options) then
    Log('not-found ' + Dialog.FindText);
end;

procedure TTextPage.ReplaceEvery(Dialog: TFindDialog);
begin
  Log('replaced ' + IntToStr(FEdit.ReplaceAll(Dialog.FindText, Dialog.ReplaceText, Dialog.Options)));
end;

procedure TTextPage.UndoClicked(Sender: TControl);
begin
  if FEdit.CanUndo then
    FEdit.Undo
  else
    Log('nothing to undo');
end;

procedure TTextPage.RedoClicked(Sender: TControl);
begin
  if FEdit.CanRedo then
    FEdit.Redo
  else
    Log('nothing to redo');
end;

procedure TTextPage.SelectAllClicked(Sender: TControl);
begin
  FEdit.SelectAll;
  FEdit.SetFocus;
end;

procedure TTextPage.FontClicked(Sender: TControl);
const
  Weights: array[Boolean] of string = ('regular', 'bold');
var
  Family: TFontFamily;
  PointTenths: LongWord;
  Bold: Boolean;
begin
  Family := FEdit.FontFamily;
  PointTenths := FEdit.FontPointTenths;
  Bold := FEdit.FontBold;
  if ChooseFontOfFamily(Family, PointTenths, Bold) then
  begin
    FEdit.SetFont(Family, PointTenths, Bold);
    Log('font ' + IntToStr(PointTenths) + ' ' + Weights[Bold]);
  end
  else
    Log('cancelled font');
end;

procedure TTextPage.WrapChanged(Sender: TControl);
begin
  FEdit.WordWrap := TCheckBox(Sender).Checked;
end;

procedure TTextPage.ReadOnlyChanged(Sender: TControl);
begin
  FEdit.ReadOnly := TCheckBox(Sender).Checked;
end;

procedure TTextPage.TabsChanged(Sender: TControl);
begin
  FEdit.AcceptTabs := TCheckBox(Sender).Checked;
end;

procedure TTextPage.TellPlaces;
begin
  TellPlace('text-edit', FEdit, Scaled(60), Scaled(10));
end;

end.
