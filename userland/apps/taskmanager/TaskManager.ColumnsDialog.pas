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
  View > Select Columns: a check box for every column the Processes tab
  can show (TaskManager.ProcessColumns), the shown ones ticked; the
  name is always shown. OK gives the columns chosen, in the order the
  boxes are in.
}
unit TaskManager.ColumnsDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  TaskManager.ProcessColumns;

{ True and the columns chosen if OK was pressed. }
function ChooseProcessColumns(Owner: TWindow; var Columns: TProcessColumns): Boolean;

implementation

uses
  SysUtils,
  Controls.Base,
  Controls.Labels,
  Controls.Toggles,
  Controls.CommonDialogs,
  TaskManager.Output;

const
  DialogWidth = 360;
  BoxWidth = 165;
  BoxHeight = 22;
  PerColumn = 11;

type
  TColumnsDialog = class(TCommonDialog)
  private
    FBoxes: array[TProcessColumn] of TCheckBox;
  protected
    procedure Showing; override;
  public
    constructor CreateFor(AOwner: TWindow; const Columns: TProcessColumns);
    function Chosen: TProcessColumns;
  end;

constructor TColumnsDialog.CreateFor(AOwner: TWindow; const Columns: TProcessColumns);
var
  Column: TProcessColumn;
  Index, Height: LongInt;
  Note: TLabel;
begin
  Height := DialogMargin + 24 + PerColumn * BoxHeight + 8 + DialogButtonHeight + DialogMargin;
  inherited CreateDialog('Select Columns', DialogWidth, Height, AOwner);
  Note := TLabel.Create(Root);
  Note.ShowsMnemonic := False;
  Note.Text := 'The columns the Processes tab shows:';
  Note.SetBounds(DialogMargin + 4, DialogMargin + 2, DialogWidth - 2 * DialogMargin, 18);
  Index := 0;
  for Column := Low(TProcessColumn) to High(TProcessColumn) do
  begin
    FBoxes[Column] := TCheckBox.Create(Root);
    FBoxes[Column].Text := ProcessColumnCaptions[Column];
    FBoxes[Column].SetBounds(DialogMargin + 4 + (Index div PerColumn) * (BoxWidth + 8),
      DialogMargin + 24 + (Index mod PerColumn) * BoxHeight, BoxWidth, BoxHeight - 4);
    FBoxes[Column].Checked := ProcessColumnPosition(Columns, Column) >= 0;
    Inc(Index);
  end;
  FBoxes[ColumnName].Checked := True;
  FBoxes[ColumnName].Enabled := False;
  AddOkAndCancel(DialogWidth, Height);
end;

function TColumnsDialog.Chosen: TProcessColumns;
var
  Column: TProcessColumn;
begin
  Result := nil;
  for Column := Low(TProcessColumn) to High(TProcessColumn) do
    if FBoxes[Column].Checked then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Column;
    end;
end;

procedure TColumnsDialog.Showing;
var
  Column: TProcessColumn;
begin
  inherited Showing;
  Say('dialog Select Columns');
  for Column := Low(TProcessColumn) to High(TProcessColumn) do
    SayControlPlace('column-' + ProcessColumnNames[Column], Self, FBoxes[Column]);
  SayControlPlace('columns-ok', Self, OkButton);
end;

function ChooseProcessColumns(Owner: TWindow; var Columns: TProcessColumns): Boolean;
var
  Dialog: TColumnsDialog;
begin
  Dialog := TColumnsDialog.CreateFor(Owner, Columns);
  try
    Result := Dialog.Execute;
    if Result then
      Columns := Dialog.Chosen;
  finally
    Dialog.Free;
  end;
end;

end.
