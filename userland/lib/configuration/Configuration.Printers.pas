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
  The printers a program can print to, and what a print asks for.

  The first printer is "Save as PDF", which writes the pages as a PDF
  document to a file the user names (a program draws them with libpdf's
  writer); the others are the print service's (printservice: network
  IPP printers and USB printers), to which a program sends the same PDF
  document (SendToPrintService) and the service makes it what the
  printer takes. The print dialog lists the
  printers with their status, kind, place and comment; the default is
  the user's setting

    Printing/DefaultPrinter = "Save as PDF"

  (the first printer when unset or not there).

  A print's settings (TPrintJobSettings): the printer, whether to print
  to a file, which pages (all, the selection, the current page or a
  list of ranges, Configuration.PageRanges), how many copies and
  whether they are collated, the order of the pages, and the page's
  setup (Configuration.PageSetup: the printer's preferences change its
  paper, source and orientation). PagesToPrint turns them into the
  pages in the order they come out.
}
unit Configuration.Printers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Configuration.Settings,
  Configuration.PaperSizes,
  Configuration.PageSetup,
  Configuration.PageRanges;

type
  TPrinterOutput = (OutputPdfFile, OutputPrintService);
  TPaperKinds = set of TPaperKind;

  TPrinterInfo = record
    Name: string;
    { "Ready", ... }
    Status: string;
    { The kind of printer (its driver, on other systems). }
    Kind: string;
    { Where it is. }
    Location: string;
    Comment: string;
    Output: TPrinterOutput;
    Papers: TPaperKinds;
    Sources: TPaperSources;
    MaximumCopies: LongInt;
    { What its output file is called: "pdf". }
    FileExtension: string;
  end;
  TPrinterInfos = array of TPrinterInfo;

  TPrintRangeKind = (RangeAll, RangeSelection, RangeCurrentPage, RangePages);
  TPageOrder = (OrderFrontToBack, OrderBackToFront);

  TPrintJobSettings = record
    PrinterName: string;
    PrintToFile: Boolean;
    Range: TPrintRangeKind;
    { RangePages: the ranges (PagesText as typed). }
    Pages: TPageRanges;
    PagesText: string;
    Copies: LongInt;
    Collate: Boolean;
    Order: TPageOrder;
    Page: TPageSetup;
  end;

const
  PdfPrinterName = 'Save as PDF';
  DefaultPrinterSetting = 'Printing/DefaultPrinter';
  AllPaperKinds = [Low(TPaperKind)..High(TPaperKind)];

{ Every printer, the built-in PDF printer first, then the print
  service's (none when it does not run). }
function SystemPrinters: TPrinterInfos;
{ Sends a document (PDF, an image, text) to a print service printer as
  a job titled Title; False with Problem if it was not taken. }
function SendToPrintService(const PrinterName, Title: string; const Document: TBytes; Copies: LongInt;
  out Problem: string): Boolean;
{ The printer named Name (case ignored); False if there is none. }
function FindPrinter(const Name: string; out Printer: TPrinterInfo): Boolean;
function ReadDefaultPrinterName(Store: TSettings): string;
{ The user's default printer's name, from their settings. }
function DefaultPrinterName: string;
{ The user's units (Regional/Measurement), from their settings. }
function UserMeasurementUnits: TMeasurementUnits;
{ A print of every page, one copy, collated, on the default printer,
  with Page as the page's setup. }
function DefaultPrintJobSettings(constref Page: TPageSetup): TPrintJobSettings;
{ The pages printed, in order, for a document of PageCount pages whose
  current page is CurrentPage. For RangeSelection the program lays out
  only the selection, so every page of that is printed. }
function PagesToPrint(constref Job: TPrintJobSettings; PageCount, CurrentPage: LongInt): TPageNumbers;

implementation

uses
  Abi.SystemCalls,
  Print.Client,
  Configuration.Locations;

function PdfPrinter: TPrinterInfo;
begin
  Result.Name := PdfPrinterName;
  Result.Status := 'Ready';
  Result.Kind := 'PDF document writer';
  Result.Location := 'A PDF file you name';
  Result.Comment := 'Writes the pages as a PDF document';
  Result.Output := OutputPdfFile;
  Result.Papers := AllPaperKinds;
  Result.Sources := [SourceAutomatic];
  Result.MaximumCopies := 999;
  Result.FileExtension := 'pdf';
end;

{ The print service's printers ("name\turi\tkind\tstate\tformats\tdevice id"
  lines). }
procedure AddServicePrinters(var Printers: TPrinterInfos);
var
  Client: TPrintClient;
  Text: string;
  Lines, Fields: TStringArray;
  Index: LongInt;
  Printer: TPrinterInfo;
begin
  Client := TPrintClient.Create;
  try
    if (Client.Connect <> ErrorNone) or (Client.ListPrinters(Text) <> ErrorNone) then
      Exit;
    Lines := Text.Split([#10]);
    for Index := 0 to High(Lines) do
    begin
      Fields := Lines[Index].Split([#9]);
      if Length(Fields) < 4 then
        Continue;
      Printer := PdfPrinter;
      Printer.Name := Fields[0];
      Printer.Status := Fields[3];
      if Fields[3] = 'idle' then
        Printer.Status := 'Ready';
      if Fields[2] = 'network' then
        Printer.Kind := 'IPP printer'
      else if Fields[2] = 'usb-ipp' then
        Printer.Kind := 'USB printer (IPP over USB)'
      else
        Printer.Kind := 'USB printer';
      Printer.Location := Fields[1];
      if Length(Fields) > 5 then
        Printer.Comment := Fields[5]
      else
        Printer.Comment := '';
      Printer.Output := OutputPrintService;
      Insert(Printer, Printers, Length(Printers));
    end;
  finally
    Client.Free;
  end;
end;

function SystemPrinters: TPrinterInfos;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := PdfPrinter;
  AddServicePrinters(Result);
end;

function SendToPrintService(const PrinterName, Title: string; const Document: TBytes; Copies: LongInt;
  out Problem: string): Boolean;
var
  Client: TPrintClient;
  JobId: LongInt;
  Used: string;
  Status: LongInt;
begin
  Problem := '';
  Client := TPrintClient.Create;
  try
    Status := Client.Connect;
    if Status <> ErrorNone then
    begin
      Problem := 'the print service does not run';
      Exit(False);
    end;
    Status := Client.PrintData(PrinterName, Title, '', Copies, Document, JobId, Used);
    Result := Status = ErrorNone;
    if not Result then
      if Client.Problem <> '' then
        Problem := Client.Problem
      else
        Problem := Format('error %d', [Status]);
  finally
    Client.Free;
  end;
end;

function FindPrinter(const Name: string; out Printer: TPrinterInfo): Boolean;
var
  Printers: TPrinterInfos;
  Index: LongInt;
begin
  Printers := SystemPrinters;
  for Index := 0 to High(Printers) do
    if SameText(Printers[Index].Name, Name) then
    begin
      Printer := Printers[Index];
      Exit(True);
    end;
  Printer := Default(TPrinterInfo);
  Result := False;
end;

function ReadDefaultPrinterName(Store: TSettings): string;
var
  Printer: TPrinterInfo;
begin
  Result := Store.ReadString(DefaultPrinterSetting, '');
  if not FindPrinter(Result, Printer) then
    Result := SystemPrinters[0].Name
  else
    Result := Printer.Name;
end;

function DefaultPrinterName: string;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := ReadDefaultPrinterName(Store);
  finally
    Store.Free;
  end;
end;

function UserMeasurementUnits: TMeasurementUnits;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := ReadMeasurementUnits(Store);
  finally
    Store.Free;
  end;
end;

function DefaultPrintJobSettings(constref Page: TPageSetup): TPrintJobSettings;
begin
  Result := Default(TPrintJobSettings);
  Result.PrinterName := DefaultPrinterName;
  Result.Range := RangeAll;
  Result.Copies := 1;
  Result.Collate := True;
  Result.Order := OrderFrontToBack;
  Result.Page := Page;
end;

function Reversed(const Pages: TPageNumbers): TPageNumbers;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Pages));
  for Index := 0 to High(Pages) do
    Result[High(Pages) - Index] := Pages[Index];
end;

function PagesToPrint(constref Job: TPrintJobSettings; PageCount, CurrentPage: LongInt): TPageNumbers;
var
  Pages: TPageNumbers;
begin
  case Job.Range of
    RangePages: Pages := PagesInRanges(Job.Pages, PageCount);
    RangeCurrentPage:
      begin
        Pages := nil;
        if (CurrentPage >= 1) and (CurrentPage <= PageCount) then
        begin
          SetLength(Pages, 1);
          Pages[0] := CurrentPage;
        end;
      end;
  else
    Pages := PagesInRanges(nil, PageCount);
  end;
  if Job.Order = OrderBackToFront then
    Pages := Reversed(Pages);
  Result := PrintedPageOrder(Pages, Job.Copies, Job.Collate);
end;

end.
