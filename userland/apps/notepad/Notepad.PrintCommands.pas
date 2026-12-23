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
  Notepad's File > Page Setup... and File > Print... (Ctrl+P).

  The page setup is the user's, kept in their settings (Notepad/
  PageSetup: paper, source, orientation, margins, header "&f" and
  footer "Page &p" unless changed; Configuration.PageSetup) and shown
  in the system's Page Setup dialog. Print lays the text out with it
  (Notepad.Printing), so the print dialog knows how many pages there
  are; its Selection prints only what is selected. The system's printer
  writes PDF: a save dialog names the file (in the document's folder,
  named after it).
}
unit Notepad.PrintCommands;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Controls.TextEdit;

procedure ShowNotepadPageSetup(Owner: TWindow);
{ Prints Editor's text (FileName: what "&f" prints; Folder: where the
  PDF is offered). }
procedure PrintNotepadText(Owner: TWindow; Editor: TTextEdit; const FileName, Folder: string);

implementation

uses
  Classes,
  SysUtils,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.PageSetup,
  Configuration.PageRanges,
  Configuration.Printers,
  Controls.MessageBoxes,
  Controls.FileDialog,
  Controls.PageSetupDialog,
  Controls.PrintDialog,
  Notepad.Settings,
  Notepad.Printing,
  Notepad.Output;

function RememberedPageSetup: TPageSetup;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := ReadPageSetup(Store, NotepadSettingsGroup, DefaultPageSetup(ReadMeasurementUnits(Store)));
  finally
    Store.Free;
  end;
end;

procedure RememberPageSetup(constref Setup: TPageSetup);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    WritePageSetup(Store, NotepadSettingsGroup, Setup);
  finally
    Store.Free;
  end;
end;

procedure ShowNotepadPageSetup(Owner: TWindow);
var
  Setup: TPageSetup;
begin
  Setup := RememberedPageSetup;
  if not EditPageSetup(Setup, Owner, [PageSetupHeaderFooter]) then
    Exit;
  RememberPageSetup(Setup);
  Say('page-setup ' + Setup.Header + ' | ' + Setup.Footer);
end;

function PdfName(const FileName: string): string;
begin
  Result := ChangeFileExt(FileName, '') + '.pdf';
end;

function WriteBytes(const Path: string; const Data: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Result := False;
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Length(Data) > 0 then
        Stream.WriteBuffer(Data[0], Length(Data));
    finally
      Stream.Free;
    end;
    Result := True;
  except
    on E: Exception do
      Result := False;
  end;
end;

{ The lines printed: the whole text, or the selection's. }
function LinesToPrint(Editor: TTextEdit; SelectionOnly: Boolean): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  if SelectionOnly then
    Exit(Editor.SelectedText.Split([#10]));
  SetLength(Result, Editor.Lines.Count);
  for Index := 0 to Editor.Lines.Count - 1 do
    Result[Index] := Editor.Lines[Index];
end;

procedure PrintNotepadText(Owner: TWindow; Editor: TTextEdit; const FileName, Folder: string);
var
  Job: TPrintJobSettings;
  Printer: TTextPrinter;
  Options: TPrintDialogOptions;
  Path, Title: string;
  Pdf: TBytes;
  Order: TPageNumbers;
  Destination: TPrinterInfo;
  Problem: string;
begin
  Job := DefaultPrintJobSettings(RememberedPageSetup);
  Options := [PrintShowFindPrinter];
  if Editor.HasSelection then
    Include(Options, PrintEnableSelection);
  Printer := TTextPrinter.Create(LinesToPrint(Editor, False), Job.Page, Editor.FontFamily, Editor.FontPointTenths,
    Editor.FontBold, FileName);
  try
    if not ChoosePrintJob(Job, Options, Owner, 1, Printer.PageCount) then
      Exit;
  finally
    Printer.Free;
  end;
  { Laid out again: the printer's preferences may have turned the page,
    and Selection prints only that. }
  Printer := TTextPrinter.Create(LinesToPrint(Editor, Job.Range = RangeSelection), Job.Page, Editor.FontFamily,
    Editor.FontPointTenths, Editor.FontBold, FileName);
  try
    Order := PagesToPrint(Job, Printer.PageCount, 1);
    Pdf := Printer.WritePdf(Order);
  finally
    Printer.Free;
  end;
  { A print service printer takes the PDF document (the copies are in
    it, PagesToPrint's). }
  if not Job.PrintToFile and FindPrinter(Job.PrinterName, Destination) and
     (Destination.Output = OutputPrintService) then
  begin
    if SendToPrintService(Destination.Name, ExtractFileName(FileName), Pdf, 1, Problem) then
      Say('printed to ' + Destination.Name + ' ' + IntToStr(Length(Order)))
    else
      ShowMessageBox('Notepad', 'The pages could not be printed on ' + Destination.Name + ': ' + Problem + '.', MessageOk,
        SignError, Owner);
    Exit;
  end;
  if Job.PrintToFile then
    Title := 'Print to File'
  else
    Title := 'Save Print Output As';
  if not ChooseFileToSave(Title, Folder, '*.pdf', Path, PdfName(FileName)) then
    Exit;
  if LowerCase(ExtractFileExt(Path)) <> '.pdf' then
    Path := Path + '.pdf';
  if WriteBytes(Path, Pdf) then
    Say('printed ' + Path + ' ' + IntToStr(Length(Order)))
  else
    ShowMessageBox('Notepad', 'The pages could not be written to ' + Path + '.', MessageOk, SignError, Owner);
end;

end.
