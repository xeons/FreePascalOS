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
  The target for libpdf: as PdfTest's own fuzzing, the document opened
  (with the password 'user' when it asks for one), every object
  resolved and every stream decoded, the first pages drawn small with
  their text, links and labels, the outline and the properties.
}
unit Fuzz.Pdf;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

procedure FuzzPdf(const Data: TBytes);

implementation

uses
  Pdf.Objects, Pdf.Document, Pdf.CrossReference, Pdf.Raster, Pdf.Renderer, Pdf.TextExtraction, Pdf.Navigation;

procedure FuzzPdf(const Data: TBytes);
var
  Document: TPdfDocument;
  Number: LongInt;
  Value: TPdfObject;
  Raster: TPdfRaster;
  Text: TPdfPageText;
  Outline: TPdfOutlineItem;
begin
  Document := TPdfDocument.Create;
  try
    Document.OpenData(Data);
    if Document.OpenResult = OpenNeedsPassword then
      Document.Authenticate('user');
    for Number := 1 to Document.CrossReference.Count - 1 do
    begin
      if Number > 5000 then
        Break;
      Value := Document.ResolveReference(Number, 0);
      if (Value <> nil) and (Value.Kind = PdfStream) then
        Document.StreamData(Value);
    end;
    for Number := 0 to Document.PageCount - 1 do
    begin
      if Number >= 3 then
        Break;
      Raster := RenderPageToRaster(Document, Document.Pages[Number], 0.25, 90 * Number);
      Raster.Free;
      Text := ExtractPageText(Document, Document.Pages[Number]);
      Text.Find('e', False);
      Text.Free;
      PageLinks(Document, Number);
      PageLabel(Document, Number);
    end;
    Outline := LoadOutline(Document);
    Outline.Free;
    DocumentProperties(Document);
  finally
    Document.Free;
  end;
end;

end.
