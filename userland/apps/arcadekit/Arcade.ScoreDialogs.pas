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
  The arcade games' score dialogs: asking the name for a new high score,
  and showing the table of best scores (Configuration.ScoreTables), the
  newest entry marked. Shared by Shardfield and Stackwell (their
  folders' programs build with this folder's units too).
}
unit Arcade.ScoreDialogs;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Configuration.ScoreTables;

{ "You placed N": the name for Score, offered as Name; True on OK with
  a name (Name changed). }
function AskHighScoreName(Owner: TWindow; const GameName: string; Score: Int64; Rank: LongInt;
  var Name: string): Boolean;
{ The table, Marked (-1: none) shown as just entered; True if the
  player asked to clear the table (and confirmed it). }
function ShowHighScoreTable(Owner: TWindow; const GameName: string; const Table: TScoreTable;
  Marked: LongInt): Boolean;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Font.Faces,
  Windowing.Connection,
  Windowing.Theme,
  Controls.Base,
  Controls.Text,
  Controls.Labels,
  Controls.EditBox,
  Controls.Buttons,
  Controls.Dialogs,
  Controls.CommonDialogs,
  Controls.MessageBoxes;

const
  NameDialogWidth = 360;
  NameDialogHeight = 128;
  TableDialogWidth = 440;
  TableRowHeight = 22;
  TableHeaderHeight = 24;
  ResultClear = 100;

type
  TNameDialog = class(TCommonDialog)
  private
    FEdit: TEditBox;
  protected
    procedure Showing; override;
    function Accept: Boolean; override;
  end;

  { The rows of a score table, painted. }
  TScoreGrid = class(TControl)
  private
    FTable: TScoreTable;
    FMarked: LongInt;
  protected
    procedure Paint(var Canvas: TCanvas); override;
  end;

procedure TNameDialog.Showing;
begin
  FocusControl(FEdit);
  FEdit.SelectAll;
  inherited Showing;
end;

function TNameDialog.Accept: Boolean;
begin
  Result := CleanScoreName(FEdit.Text) <> '';
end;

function OrdinalOf(Rank: LongInt): string;
begin
  case Rank mod 10 of
    1: if Rank mod 100 <> 11 then Exit(IntToStr(Rank) + 'st');
    2: if Rank mod 100 <> 12 then Exit(IntToStr(Rank) + 'nd');
    3: if Rank mod 100 <> 13 then Exit(IntToStr(Rank) + 'rd');
  end;
  Result := IntToStr(Rank) + 'th';
end;

function AskHighScoreName(Owner: TWindow; const GameName: string; Score: Int64; Rank: LongInt;
  var Name: string): Boolean;
var
  Dialog: TNameDialog;
  Caption: TLabel;
begin
  Dialog := TNameDialog.CreateDialog(GameName + ' - New High Score', NameDialogWidth, NameDialogHeight, Owner);
  try
    Caption := TLabel.Create(Dialog.Root);
    Caption.Text := Format('%d points: %s place on the table. Your name:', [Score, OrdinalOf(Rank + 1)]);
    Caption.SetBounds(DialogMargin, DialogMargin, NameDialogWidth - 2 * DialogMargin, 36);
    Caption.WordWrap := True;
    Dialog.FEdit := TEditBox.Create(Dialog.Root);
    Dialog.FEdit.SetBounds(DialogMargin, DialogMargin + 40, NameDialogWidth - 2 * DialogMargin, 24);
    Dialog.FEdit.Text := Name;
    Dialog.AddOkAndCancel(NameDialogWidth, NameDialogHeight);
    Result := Dialog.Execute;
    if Result then
      Name := CleanScoreName(Dialog.FEdit.Text);
  finally
    Dialog.Free;
  end;
end;

{ --- The table ---------------------------------------------------------------- }

procedure TScoreGrid.Paint(var Canvas: TCanvas);
const
  { Fractions of the width where the columns start. }
  RankColumn = 0.02;
  NameColumn = 0.12;
  ScoreColumn = 0.52;
  LevelColumn = 0.70;
  DateColumn = 0.80;
var
  Width: LongInt;
  Row: LongInt;
  Top: LongInt;
  RowHeight: LongInt;
  HeaderHeight: LongInt;
  TextColor: TColor;
  Entry: TScoreEntry;

  function Column(Fraction: Double): LongInt;
  begin
    Result := Round(Width * Fraction);
  end;

  procedure Cell(Left, Right: Double; const Text: string; Alignment: THorizontalAlignment; Face: PFontFace);
  begin
    DrawTextInBox(Canvas, Face, Text, MakeRectangle(Column(Left), Top, Column(Right) - Column(Left) - Scaled(6),
      RowHeight), Alignment, TextColor);
  end;

begin
  Width := RectangleWidth(PixelBounds);
  RowHeight := Scaled(TableRowHeight);
  HeaderHeight := Scaled(TableHeaderHeight);
  FillRectangle(Canvas, MakeRectangle(0, 0, Width, RectangleHeight(PixelBounds)), Theme.Field);
  DrawRectangleOutline(Canvas, MakeRectangle(0, 0, Width, RectangleHeight(PixelBounds)), Theme.Shadow);
  Top := 0;
  TextColor := Theme.DisabledText;
  Cell(RankColumn, NameColumn, '#', AlignTextLeft, ControlBoldFace);
  Cell(NameColumn, ScoreColumn, 'Name', AlignTextLeft, ControlBoldFace);
  Cell(ScoreColumn, LevelColumn, 'Score', AlignTextRight, ControlBoldFace);
  Cell(LevelColumn, DateColumn, 'Level', AlignTextRight, ControlBoldFace);
  Cell(DateColumn, 1.0, 'Date', AlignTextLeft, ControlBoldFace);
  DrawHorizontalLine(Canvas, Scaled(4), Width - Scaled(4), HeaderHeight - 1, Theme.Shadow);
  if Length(FTable.Entries) = 0 then
  begin
    Top := HeaderHeight + RowHeight;
    DrawTextInBox(Canvas, ControlFace, 'No scores yet: play a game!', MakeRectangle(0, Top, Width, RowHeight),
      AlignTextCenter, Theme.DisabledText);
    Exit;
  end;
  for Row := 0 to High(FTable.Entries) do
  begin
    Entry := FTable.Entries[Row];
    Top := HeaderHeight + Row * RowHeight;
    TextColor := Theme.FieldText;
    if Row = FMarked then
    begin
      FillRectangle(Canvas, MakeRectangle(Scaled(2), Top, Width - Scaled(4), RowHeight), Theme.Selection);
      TextColor := Theme.SelectionText;
    end;
    Cell(RankColumn, NameColumn, IntToStr(Row + 1), AlignTextLeft, ControlFace);
    Cell(NameColumn, ScoreColumn, Entry.Name, AlignTextLeft, ControlFace);
    Cell(ScoreColumn, LevelColumn, IntToStr(Entry.Score), AlignTextRight, ControlBoldFace);
    Cell(LevelColumn, DateColumn, IntToStr(Entry.Level), AlignTextRight, ControlFace);
    Cell(DateColumn, 1.0, Entry.Date, AlignTextLeft, ControlFace);
  end;
end;

function ShowHighScoreTable(Owner: TWindow; const GameName: string; const Table: TScoreTable;
  Marked: LongInt): Boolean;
var
  Dialog: TDialog;
  Grid: TScoreGrid;
  Height: LongInt;
  GridHeight: LongInt;
  Left: LongInt;
begin
  GridHeight := TableHeaderHeight + Table.Capacity * TableRowHeight + 4;
  Height := DialogMargin * 3 + GridHeight + DialogButtonHeight;
  Dialog := TDialog.CreateDialog(GameName + ' - High Scores', TableDialogWidth, Height, Owner);
  try
    Grid := TScoreGrid.Create(Dialog.Root);
    Grid.FTable := Table;
    Grid.FMarked := Marked;
    Grid.SetBounds(DialogMargin, DialogMargin, TableDialogWidth - 2 * DialogMargin, GridHeight);
    Left := TableDialogWidth - DialogMargin - DialogButtonWidth;
    Dialog.AddButton('Close', ResultOk, Left, Height - DialogMargin - DialogButtonHeight, DialogButtonWidth,
      DialogButtonHeight, True, True);
    Dialog.AddButton('C&lear', ResultClear, DialogMargin, Height - DialogMargin - DialogButtonHeight,
      DialogButtonWidth, DialogButtonHeight);
    Result := (Dialog.ShowModal = ResultClear) and
      (ShowMessageBox(GameName, 'Clear the table of high scores?', MessageYesNo, SignQuestion, Owner) = ResultYes);
  finally
    Dialog.Free;
  end;
end;

end.
