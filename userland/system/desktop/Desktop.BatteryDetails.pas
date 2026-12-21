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
  One battery in the battery pop-up: its name (the model and chemistry)
  and its figures, a row each - the charge (remaining of full), the
  design capacity (in Wh or mAh), its health (full of design, Good,
  Fair or Poor), charge cycles, voltage and rate (charging or
  discharging, in W or A). Figures the battery does not know say so.
}
unit Desktop.BatteryDetails;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Controls.Base,
  Controls.Labels;

const
  BatteryDetailRows = 6;

type
  TBatteryDetails = class
  private
    FIndex: Integer;
    FTitle: TLabel;
    FValues: array[0..BatteryDetailRows - 1] of TLabel;
  public
    { Index: the battery's place in the list (its name without a model).
      At (Left, Top) of Parent, Width across (logical units). }
    constructor Create(Parent: TControl; Index: Integer; Left, Top, Width: LongInt);
    procedure Show(constref Battery: TAbiBattery);
    { The figures in one line, for the tests. }
    function Summary: string;
    { Logical units. }
    class function Height: LongInt;
  end;

implementation

uses
  SysUtils,
  Sys.BatteryFigures;

const
  TitleHeight = 19;
  RowHeight = 17;
  CaptionWidth = 100;
  Captions: array[0..BatteryDetailRows - 1] of string = ('Charge:', 'Design:', 'Health:', 'Charge cycles:',
    'Voltage:', 'Rate:');

function NewLabel(Parent: TControl; Left, Top, Width: LongInt; const Text: string): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.ShowsMnemonic := False;
  Result.Text := Text;
  Result.SetBounds(Left, Top, Width, RowHeight);
end;

constructor TBatteryDetails.Create(Parent: TControl; Index: Integer; Left, Top, Width: LongInt);
var
  Row: Integer;
  Font: TControlFont;
begin
  inherited Create;
  FIndex := Index;
  FTitle := NewLabel(Parent, Left, Top, Width, '');
  Font := FTitle.OwnFont;
  Font.Bold := True;
  FTitle.OwnFont := Font;
  for Row := 0 to BatteryDetailRows - 1 do
  begin
    NewLabel(Parent, Left + 8, Top + TitleHeight + Row * RowHeight, CaptionWidth, Captions[Row]);
    FValues[Row] := NewLabel(Parent, Left + 8 + CaptionWidth, Top + TitleHeight + Row * RowHeight,
      Width - 8 - CaptionWidth, '');
  end;
end;

procedure TBatteryDetails.Show(constref Battery: TAbiBattery);
var
  Row: Integer;
begin
  FTitle.Text := BatteryTitle(Battery, FIndex);
  if Battery.Present = 0 then
  begin
    FTitle.Text := FTitle.Text + ': not in its slot';
    for Row := 0 to BatteryDetailRows - 1 do
      FValues[Row].Text := '-';
    Exit;
  end;
  FValues[0].Text := BatteryChargeText(Battery);
  FValues[1].Text := BatteryCapacityText(Battery.DesignCapacity, Battery.PowerUnit);
  FValues[2].Text := BatteryHealthText(Battery);
  FValues[3].Text := BatteryCycleText(Battery.CycleCount);
  FValues[4].Text := BatteryVoltageText(Battery.PresentVoltage);
  FValues[5].Text := BatteryRateText(Battery);
end;

function TBatteryDetails.Summary: string;
var
  Row: Integer;
begin
  Result := FTitle.Text;
  for Row := 0 to BatteryDetailRows - 1 do
    Result := Result + ' | ' + FValues[Row].Text;
end;

class function TBatteryDetails.Height: LongInt;
begin
  Result := TitleHeight + BatteryDetailRows * RowHeight;
end;

end.
