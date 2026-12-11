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
  PDF documents, which the browser does not show itself, handed to the
  PDF Viewer: a download that is a PDF (application/pdf, or a name
  ending in .pdf) may be fetched into a temporary file and opened there
  once it is complete (the download's OpenWith), instead of saved.
}
unit Browser.PdfHandoff;

{$mode objfpc}
{$H+}

interface

const
  PdfViewerProgram = 'pdfviewer';

{ Whether a download with this media type and file name is a PDF. }
function IsPdfDownload(const MimeType, FileName: string): Boolean;
{ Whether the PDF Viewer is installed. }
function PdfViewerInstalled: Boolean;
{ A new file to fetch FileName into, in the temporary folder. }
function TemporaryPdfPath(const FileName: string): string;

implementation

uses
  SysUtils,
  Sys.Processes,
  Browser.Downloads;

const
  TemporaryFolder = '/tmp';

function IsPdfDownload(const MimeType, FileName: string): Boolean;
begin
  Result := SameText(MimeType, 'application/pdf') or SameText(ExtractFileExt(FileName), '.pdf');
end;

function PdfViewerInstalled: Boolean;
var
  Path: string;
begin
  Result := FindProgramPath(PdfViewerProgram, Path);
end;

function TemporaryPdfPath(const FileName: string): string;
var
  Name: string;
begin
  Name := SafeFileName(FileName);
  if Name = '' then
    Name := 'document.pdf';
  if not SameText(ExtractFileExt(Name), '.pdf') then
    Name := Name + '.pdf';
  ForceDirectories(TemporaryFolder);
  Result := UniqueFilePath(TemporaryFolder, Name);
end;

end.
