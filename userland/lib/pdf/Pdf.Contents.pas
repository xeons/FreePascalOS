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
  The contents of libpdf.so: PDF documents (objects, the cross-reference
  with repair, filters, encryption), their fonts, images, shadings and
  rendering onto rasters, text extraction and navigation.

  Compiling this unit compiles every unit of the library; programs use
  the individual units. The units build on the host too (tools/PdfTest).
}
unit Pdf.Contents;

{$mode objfpc}

interface

uses
  Pdf.ArithmeticDecoder,
  Pdf.ByteBuffers,
  Pdf.CMapRanges,
  Pdf.CMaps,
  Pdf.CffFonts,
  Pdf.CffStandardData,
  Pdf.ColorSpaces,
  Pdf.CompactCMaps,
  Pdf.CompressionFilters,
  Pdf.ContentParser,
  Pdf.CrossReference,
  Pdf.Document,
  Pdf.Encodings,
  Pdf.Filters,
  Pdf.FontPrograms,
  Pdf.FontSubstitution,
  Pdf.Fonts,
  Pdf.Functions,
  Pdf.Geometry,
  Pdf.GraphicsState,
  Pdf.ImageDrawing,
  Pdf.ImageModel,
  Pdf.ImageSamples,
  Pdf.Images,
  Pdf.Interpreter,
  Pdf.Jbig2,
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.Document,
  Pdf.Jbig2.GenericRegions,
  Pdf.Jbig2.Halftones,
  Pdf.Jbig2.Huffman,
  Pdf.Jbig2.IntegerDecoder,
  Pdf.Jbig2.Mmr,
  Pdf.Jbig2.Readers,
  Pdf.Jbig2.Refinement,
  Pdf.Jbig2.Regions,
  Pdf.Jbig2.Segments,
  Pdf.Jbig2.Symbols,
  Pdf.Jbig2.TextRegions,
  Pdf.Jbig2.TextSegments,
  Pdf.Jpx,
  Pdf.Jpx.Boxes,
  Pdf.Jpx.CodeBlocks,
  Pdf.Jpx.Codestream,
  Pdf.Jpx.Components,
  Pdf.Jpx.Geometry,
  Pdf.Jpx.Packets,
  Pdf.Jpx.Parameters,
  Pdf.Jpx.Progression,
  Pdf.Jpx.Tiles,
  Pdf.Jpx.Types,
  Pdf.Jpx.Wavelet,
  Pdf.Lexer,
  Pdf.Navigation,
  Pdf.Objects,
  Pdf.PageTree,
  Pdf.Parser,
  Pdf.PathPainting,
  Pdf.PostScriptCalculator,
  Pdf.Raster,
  Pdf.Renderer,
  Pdf.Security,
  Pdf.Shadings,
  Pdf.Shadings.Colors,
  Pdf.Shadings.Meshes,
  Pdf.Shadings.Triangles,
  Pdf.SimpleFilters,
  Pdf.TextExtraction,
  Pdf.TextStrings,
  Pdf.TrueTypeCharacterMaps,
  Pdf.TrueTypeFonts,
  Pdf.TrueTypeGlyphNames,
  Pdf.Type1CharStrings,
  Pdf.Type1Files,
  Pdf.Type1Fonts,
  Pdf.Writer,
  Pdf.WriterCanvas,
  Pdf.WriterFile,
  Pdf.WriterFontFiles,
  Pdf.WriterFonts,
  Pdf.WriterImages,
  Pdf.WriterOutlineFonts,
  Pdf.WriterSyntax;

implementation

end.
