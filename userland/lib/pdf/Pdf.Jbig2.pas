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
  JBIG2 (ITU-T T.88 | ISO/IEC 14492) decoding for the JBIG2Decode filter
  of PDF: bi-level images, typically scanned pages, coded as generic
  regions (arithmetic or MMR), text regions drawn from symbol
  dictionaries, refinements and halftones.

  The units under Pdf.Jbig2.* hold the parts: Document (segments and the
  page), Regions and TextSegments (each segment type), GenericRegions,
  Mmr, Refinement, TextRegions, Symbols and Halftones (the decoding
  procedures), IntegerDecoder and Huffman (the entropy codes) and
  Bitmaps (bitmaps and the limits on what a stream may make). Written
  from the standard.
}
unit Pdf.Jbig2;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

{ Decodes the embedded JBIG2 stream of a PDF JBIG2Decode filter: Data is
  the stream (segments without the file header, as PDF embeds them), Globals
  the JBIG2Globals stream's bytes (empty if none). Output is the page bitmap,
  Width x Height (from the page information segment), packed rows of
  (Width + 7) div 8 bytes, most significant bit first, 1 = black (JBIG2's own
  convention; the caller inverts for PDF). False if nothing could be decoded;
  a truncated or partly broken stream keeps what was decoded. }
function DecodeJbig2(const Data, Globals: TBytes; out Width, Height: LongInt; out Bits: TBytes): Boolean;

implementation

uses
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.Document;

function DecodeJbig2(const Data, Globals: TBytes; out Width, Height: LongInt; out Bits: TBytes): Boolean;
var
  Document: TJbig2Document;
begin
  Width := 0;
  Height := 0;
  Bits := nil;
  Result := False;
  ResetPixelBudget;
  Document := nil;
  try
    try
      Document := TJbig2Document.Create;
      if Length(Globals) > 0 then
        Document.Decode(Globals);
      Document.Decode(Data);
    except
      on Failure: Exception do
        NoteFailure(Failure);
    end;
    if (Document <> nil) and Document.HasPage and (Document.Page.Width > 0) and (Document.Page.Height > 0) then
    begin
      Width := Document.Page.Width;
      Height := Document.Page.Height;
      Bits := Document.Page.Bits;
      Result := True;
    end;
  finally
    Document.Free;
  end;
end;

end.
