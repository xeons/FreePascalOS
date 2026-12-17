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

{ WebIpcTest: the printing messages of protocol version 7 (print to PDF
  with its settings, its PDF and page count; the page asking to print):
  both ways, through WebView.PrintWire's conversions, and refused when
  cut short or lying. }
unit WebIpcTest.Printing;

{$mode objfpc}
{$H+}

interface

procedure RunPrintingChecks;

implementation

uses
  SysUtils,
  TestChecks,
  WebIpc.Wire,
  WebIpc.Messages,
  WebIpc.ViewMessages,
  Configuration.PaperSizes,
  WebView.PrintSettings,
  WebView.PrintWire;

type
  TPayloadDecoder = procedure(const Payload: TBytes);

procedure DecodeRequestOnly(const Payload: TBytes);
begin
  DecodePrintRequest(Payload);
end;

procedure DecodeResultOnly(const Payload: TBytes);
begin
  DecodePrintResult(Payload);
end;

function Refuses(Decoder: TPayloadDecoder; const Payload: TBytes): Boolean;
begin
  Result := False;
  try
    Decoder(Payload);
  except
    on EIpcMalformed do
      Result := True;
  end;
end;

function RefusesEveryCut(Decoder: TPayloadDecoder; const Payload: TBytes): Boolean;
var
  Size: Integer;
begin
  Result := True;
  for Size := 0 to Length(Payload) - 1 do
    if not Refuses(Decoder, Copy(Payload, 0, Size)) then
      Exit(False);
end;

procedure CheckRequest;
var
  Settings, Back: TPrintSettings;
  Wire: TIpcPrintRequest;
  Payload: TBytes;
begin
  Settings := DefaultPrintSettings;
  Settings.Paper := PaperLetter;
  Settings.Landscape := True;
  Settings.MarginTop := 18;
  Settings.MarginLeft := 72;
  Settings.Scale := 80;
  Settings.PrintBackgrounds := True;
  Settings.UsePageRules := False;
  Settings.Header[1] := FieldDate;
  Settings.Footer[2] := FieldPageNumber;
  Settings.FirstPage := 2;
  Settings.LastPage := 5;
  Settings.PageRanges := '1-3,5';
  Settings.Copies := 3;
  Settings.Collate := False;
  Settings.BackToFront := True;
  Payload := EncodePrintRequest(PrintSettingsToWire(Settings));
  Back := PrintSettingsFromWire(DecodePrintRequest(Payload));
  Check((Back.Paper = PaperLetter) and Back.Landscape and (Back.MarginTop = 18) and (Back.MarginLeft = 72) and
    (Back.Scale = 80) and Back.PrintBackgrounds and not Back.UsePageRules and (Back.Header[1] = FieldDate) and
    (Back.Footer[2] = FieldPageNumber) and (Back.FirstPage = 2) and (Back.LastPage = 5) and
    (Back.PageRanges = '1-3,5') and (Back.Copies = 3) and not Back.Collate and Back.BackToFront,
    'printing: print settings both ways');
  Check(PageInRange(Back, 5) and not PageInRange(Back, 4), 'printing: page ranges choose the pages');
  Check(Length(PrintedPages(Back, 6)) = 12, 'printing: copies of the pages in range');
  Check((PrintedPages(Back, 6)[0] = 5) and (PrintedPages(Back, 6)[2] = 5) and (PrintedPages(Back, 6)[3] = 3),
    'printing: last page first, each page three times (not collated)');
  Check(RefusesEveryCut(@DecodeRequestOnly, Payload), 'printing: print settings cut short are refused');

  Wire := PrintSettingsToWire(Settings);
  Wire.Paper := 200;
  Wire.Header[0] := 99;
  Back := PrintSettingsFromWire(DecodePrintRequest(EncodePrintRequest(Wire)));
  Check((Back.Paper = DefaultPrintSettings.Paper) and (Back.Header[0] = FieldBlank),
    'printing: an unknown paper or field becomes the default');
  Wire := PrintSettingsToWire(Settings);
  Wire.FirstPage := -1;
  Check(Refuses(@DecodeRequestOnly, EncodePrintRequest(Wire)), 'printing: a negative page is refused');
  Wire := PrintSettingsToWire(Settings);
  Wire.Copies := 0;
  Check(Refuses(@DecodeRequestOnly, EncodePrintRequest(Wire)), 'printing: no copies is refused');
  Wire := PrintSettingsToWire(Settings);
  Wire.Scale := 0;
  Check(Refuses(@DecodeRequestOnly, EncodePrintRequest(Wire)), 'printing: a scale of 0 is refused');
end;

procedure CheckResult;
var
  Answer, Back: TIpcPrintResult;
  Payload: TBytes;
begin
  Answer.PageCount := 3;
  Answer.Pdf := TBytes.Create(37, 80, 68, 70, 45);
  Payload := EncodePrintResult(Answer);
  Back := DecodePrintResult(Payload);
  Check((Back.PageCount = 3) and (Length(Back.Pdf) = 5) and (Back.Pdf[1] = 80), 'printing: a PDF and its pages');
  Check(RefusesEveryCut(@DecodeResultOnly, Payload), 'printing: a print result cut short is refused');
  Answer.PageCount := 0;
  Answer.Pdf := nil;
  Back := DecodePrintResult(EncodePrintResult(Answer));
  Check((Back.PageCount = 0) and (Length(Back.Pdf) = 0), 'printing: nothing printed');
  Answer.PageCount := -1;
  Check(Refuses(@DecodeResultOnly, EncodePrintResult(Answer)), 'printing: a negative page count is refused');
end;

procedure RunPrintingChecks;
begin
  Check((IpcKindName(IpcPrintToPdf) = 'print-to-pdf') and (IpcKindName(IpcPrintRequested) = 'print-requested'),
    'printing: the kinds are named');
  Check(WebIpcProtocolVersion >= 7, 'printing: the protocol version counts the printing messages');
  CheckRequest;
  CheckResult;
end;

end.
