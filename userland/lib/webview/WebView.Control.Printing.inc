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

{ Printing to PDF, in the program or in the content process
  (IpcPrintToPdf, answered with the PDF), and window.print() told to the
  host. }

procedure TWebView.PrintToPdf(constref Settings: TPrintSettings);
var
  Pdf: TBytes;
  PageCount: Integer;
begin
  if FEngine <> nil then
  begin
    Pdf := FEngine.PrintToPdf(Settings, PageCount);
    TellPrinted(Pdf, PageCount);
    Exit;
  end;
  if FProcess = nil then
  begin
    TellPrinted(nil, 0);
    Exit;
  end;
  FPrintRequestId := NextRequestId;
  SendToProcess(IpcPrintToPdf, EncodePrintRequest(PrintSettingsToWire(Settings)), FPrintRequestId);
end;

procedure TWebView.TakePrintResult(Message: TIpcMessage);
var
  Answer: TIpcPrintResult;
begin
  FPrintRequestId := 0;
  Answer := DecodePrintResult(Message.Payload);
  TellPrinted(Answer.Pdf, Answer.PageCount);
end;

procedure TWebView.TellPrinted(const Pdf: TBytes; PageCount: Integer);
begin
  if Assigned(FOnPrinted) then
    FOnPrinted(Self, Pdf, PageCount);
end;

procedure TWebView.TellPrintRequested;
begin
  if Assigned(FOnPrintRequested) then
    FOnPrintRequested(Self);
end;

procedure TWebView.EnginePrintRequested(Sender: TWebEngineView);
begin
  TellPrintRequested;
end;
