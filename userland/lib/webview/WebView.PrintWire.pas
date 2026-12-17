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

{ Print settings to and from the content process's wire record
  (IpcPrintToPdf). }
unit WebView.PrintWire;

{$mode objfpc}
{$H+}

interface

uses
  WebIpc.ViewMessages,
  Configuration.PaperSizes,
  WebView.PrintSettings;

function PrintSettingsToWire(constref Settings: TPrintSettings): TIpcPrintRequest;
function PrintSettingsFromWire(constref Wire: TIpcPrintRequest): TPrintSettings;

implementation

function PrintSettingsToWire(constref Settings: TPrintSettings): TIpcPrintRequest;
var
  Index: Integer;
begin
  Result := Default(TIpcPrintRequest);
  Result.Paper := Ord(Settings.Paper);
  Result.Landscape := Settings.Landscape;
  Result.MarginTop := Settings.MarginTop;
  Result.MarginRight := Settings.MarginRight;
  Result.MarginBottom := Settings.MarginBottom;
  Result.MarginLeft := Settings.MarginLeft;
  Result.Scale := Settings.Scale;
  Result.PrintBackgrounds := Settings.PrintBackgrounds;
  Result.UsePageRules := Settings.UsePageRules;
  for Index := 0 to 2 do
  begin
    Result.Header[Index] := Ord(Settings.Header[Index]);
    Result.Footer[Index] := Ord(Settings.Footer[Index]);
  end;
  Result.FirstPage := Settings.FirstPage;
  Result.LastPage := Settings.LastPage;
  Result.PageRanges := Settings.PageRanges;
  Result.Copies := Settings.Copies;
  if Result.Copies < 1 then
    Result.Copies := 1;
  Result.Collate := Settings.Collate;
  Result.BackToFront := Settings.BackToFront;
end;

function FieldOf(Value: Byte): THeaderFooterField;
begin
  if Value <= Ord(High(THeaderFooterField)) then
    Result := THeaderFooterField(Value)
  else
    Result := FieldBlank;
end;

function PrintSettingsFromWire(constref Wire: TIpcPrintRequest): TPrintSettings;
var
  Index: Integer;
begin
  Result := DefaultPrintSettings;
  if Wire.Paper <= Ord(High(TPaperKind)) then
    Result.Paper := TPaperKind(Wire.Paper);
  Result.Landscape := Wire.Landscape;
  Result.MarginTop := Wire.MarginTop;
  Result.MarginRight := Wire.MarginRight;
  Result.MarginBottom := Wire.MarginBottom;
  Result.MarginLeft := Wire.MarginLeft;
  Result.Scale := Round(Wire.Scale);
  Result.PrintBackgrounds := Wire.PrintBackgrounds;
  Result.UsePageRules := Wire.UsePageRules;
  for Index := 0 to 2 do
  begin
    Result.Header[Index] := FieldOf(Wire.Header[Index]);
    Result.Footer[Index] := FieldOf(Wire.Footer[Index]);
  end;
  Result.FirstPage := Wire.FirstPage;
  Result.LastPage := Wire.LastPage;
  Result.PageRanges := Wire.PageRanges;
  Result.Copies := Wire.Copies;
  Result.Collate := Wire.Collate;
  Result.BackToFront := Wire.BackToFront;
end;

end.
