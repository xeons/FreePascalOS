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
  libpdf on the host: the parser, the filters, decryption, the image
  decoders (JPEG 2000, JBIG2), the font programs, rendering probed pixel
  by pixel, text extraction, the document structure, and mutated files
  for crashes.

  PdfTest TESTFOLDER FONTFOLDER         runs the checks (tools/PdfTest and
                                        userland/data/fonts)
  PdfTest render FONTFOLDER IN.pdf PAGE DPI OUT.png
                                        renders one page, for looking and
                                        for comparing with a reference
  PdfTest text IN.pdf PAGE              prints a page's text
  PdfTest fuzz IN.pdf COUNT             renders COUNT mutations of a file
}
program PdfTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  TestChecks,
  PdfTest.Parser,
  PdfTest.FontPrograms,
  PdfTest.Jbig2,
  PdfTest.Rendering,
  PdfTest.Shadings,
  PdfTest.Images,
  PdfTest.Jpx,
  PdfTest.CMaps,
  PdfTest.CompactCMaps,
  PdfTest.TrueTypeFonts,
  PdfTest.Tools,
  PdfTest.Writer;

var
  TestFolder: string;

begin
  if (ParamCount >= 1) and (ParamStr(1) = 'render') then
  begin
    Halt(RenderCommand);
  end;
  if (ParamCount >= 1) and (ParamStr(1) = 'text') then
  begin
    Halt(TextCommand);
  end;
  if (ParamCount >= 1) and (ParamStr(1) = 'fuzz') then
  begin
    Halt(FuzzCommand);
  end;
  if ParamCount < 2 then
  begin
    WriteLn('usage: PdfTest TESTFOLDER FONTFOLDER');
    Halt(2);
  end;
  TestFolder := IncludeTrailingPathDelimiter(ParamStr(1));
  RunParserChecks(TestFolder + 'files');
  RunFontProgramChecks(TestFolder, ParamStr(2));
  RunJbig2Checks(TestFolder);
  RunCMapChecks(TestFolder);
  RunCompactCMapChecks(TestFolder, ParamStr(2));
  RunTrueTypeChecks(TestFolder, ParamStr(2));
  RunShadingChecks(TestFolder);
  RunImageChecks(TestFolder);
  RunJpxChecks(TestFolder);
  RunRenderingChecks(TestFolder, ParamStr(2));
  RunToolChecks(TestFolder, ParamStr(2));
  RunWriterChecks(ParamStr(2));
  FinishChecks('PDF TEST');
end.
