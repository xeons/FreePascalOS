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
  What the print dialogs say about a printer: its status, its kind, where
  it is and its comment, a row each (caption on the left, the value
  beside it). The print dialog, the Page Setup dialog's printer choice
  and the printer search show it.
}
unit Controls.PrinterDetails;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.Printers,
  Controls.Base,
  Controls.Labels;

const
  { Logical units: a row's height, and the four rows'. }
  PrinterDetailRowHeight = 18;
  PrinterDetailsHeight = 4 * PrinterDetailRowHeight;

type
  TPrinterDetails = class(TControl)
  private
    FValues: array[0..3] of TLabel;
  protected
    procedure Layout; override;
  public
    constructor Create(AParent: TControl); override;
    procedure ShowPrinter(constref Printer: TPrinterInfo);
    { Status, Type, Where, Comment as shown. }
    function ValueText(Row: LongInt): string;
  end;

implementation

uses
  Drawing.Rectangles;

const
  CaptionWidth = 64;
  Captions: array[0..3] of string = ('Status:', 'Type:', 'Where:', 'Comment:');

constructor TPrinterDetails.Create(AParent: TControl);
var
  Row: LongInt;
  Caption: TLabel;
begin
  inherited Create(AParent);
  CanFocus := False;
  for Row := 0 to 3 do
  begin
    Caption := TLabel.Create(Self);
    Caption.Text := Captions[Row];
    Caption.SetBounds(0, Row * PrinterDetailRowHeight, CaptionWidth, PrinterDetailRowHeight);
    FValues[Row] := TLabel.Create(Self);
    FValues[Row].ShowsMnemonic := False;
    FValues[Row].Tag := Row;
  end;
end;

procedure TPrinterDetails.Layout;
var
  Row: LongInt;
begin
  inherited Layout;
  for Row := 0 to 3 do
    FValues[Row].SetBounds(CaptionWidth, Row * PrinterDetailRowHeight, RectangleWidth(Bounds) - CaptionWidth,
      PrinterDetailRowHeight);
end;

procedure TPrinterDetails.ShowPrinter(constref Printer: TPrinterInfo);
begin
  FValues[0].Text := Printer.Status;
  FValues[1].Text := Printer.Kind;
  FValues[2].Text := Printer.Location;
  FValues[3].Text := Printer.Comment;
end;

function TPrinterDetails.ValueText(Row: LongInt): string;
begin
  Result := FValues[Row].Text;
end;

end.
