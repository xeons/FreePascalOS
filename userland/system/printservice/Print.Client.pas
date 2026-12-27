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
  A program's side of the print service (Print.Protocol): connect,
  list printers and jobs, print a document (sent in pieces), wait for
  a job, cancel one, ask for a printer's attributes, and an HTTP
  exchange with a printer (the scan command's eSCL).
}
unit Print.Client;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Print.Protocol;

type
  TPrintClient = class
  private
    FChannel: Int64;
    FProblem: string;
    function Call(Kind: LongWord; Value: Int64; const Text: string; Timeout: Int64; out Answer: TPrintMessage): LongInt;
  public
    destructor Destroy; override;
    { ErrorNotFound when the service does not run. }
    function Connect: LongInt;
    function ListPrinters(out Text: string): LongInt;
    function AddPrinter(const Name, Uri: string): LongInt;
    function RemovePrinter(const Name: string): LongInt;
    function PrinterAttributes(const Name: string; out Text: string): LongInt;
    function ListJobs(out Text: string): LongInt;
    function CancelJob(JobId: LongInt): LongInt;
    { Spools Data as a job; JobId its number, PrinterName the printer
      it went to ('' Printer: the default one). }
    function PrintData(const Printer, Title, Format: string; Copies: LongInt; const Data: TBytes;
      out JobId: LongInt; out PrinterName: string): LongInt;
    { Waits up to Timeout ms for the job to end: ErrorNone completed,
      ErrorInterrupted canceled, ErrorIo aborted (Text: its state and
      reason), ErrorTimedOut. }
    function WaitJob(JobId: LongInt; Timeout: Int64; out Text: string): LongInt;
    function HttpExchange(const Printer, Method, Path, ContentType: string; const Body: TBytes;
      out HttpStatus: LongInt; out ResponseType, Location: string; out ResponseBody: TBytes): LongInt;
    { The service's words for the last refusal. }
    property Problem: string read FProblem;
  end;

implementation

uses
  Abi.SystemCalls,
  Sys.Objects;

const
  CallTimeout = 30000;
  HttpTimeout = 180000;

destructor TPrintClient.Destroy;
begin
  if FChannel > 0 then
    CloseHandle(FChannel);
  inherited Destroy;
end;

function TPrintClient.Connect: LongInt;
begin
  FChannel := ConnectPort(PrintPortName);
  if FChannel < 0 then
  begin
    Result := LongInt(-FChannel);
    FChannel := 0;
  end
  else
    Result := ErrorNone;
end;

function TPrintClient.Call(Kind: LongWord; Value: Int64; const Text: string; Timeout: Int64;
  out Answer: TPrintMessage): LongInt;
begin
  Result := CallPrintService(FChannel, MakePrintMessage(Kind, Value, TextBytes(Text)), Timeout, Answer);
  if Result = ErrorNone then
  begin
    Result := Answer.Header.Status;
    FProblem := BytesText(Answer.Payload);
  end;
end;

function TPrintClient.ListPrinters(out Text: string): LongInt;
var
  Answer: TPrintMessage;
begin
  { Asked by the print dialog as it opens: not long. }
  Result := Call(PrintListPrinters, 0, '', 3000, Answer);
  Text := BytesText(Answer.Payload);
end;

function TPrintClient.AddPrinter(const Name, Uri: string): LongInt;
var
  Answer: TPrintMessage;
begin
  Result := Call(PrintAddPrinter, 0, Name + #10 + Uri, CallTimeout, Answer);
end;

function TPrintClient.RemovePrinter(const Name: string): LongInt;
var
  Answer: TPrintMessage;
begin
  Result := Call(PrintRemovePrinter, 0, Name, CallTimeout, Answer);
end;

function TPrintClient.PrinterAttributes(const Name: string; out Text: string): LongInt;
var
  Answer: TPrintMessage;
begin
  Result := Call(PrintPrinterAttributes, 0, Name, HttpTimeout, Answer);
  Text := BytesText(Answer.Payload);
end;

function TPrintClient.ListJobs(out Text: string): LongInt;
var
  Answer: TPrintMessage;
begin
  Result := Call(PrintListJobs, 0, '', CallTimeout, Answer);
  Text := BytesText(Answer.Payload);
end;

function TPrintClient.CancelJob(JobId: LongInt): LongInt;
var
  Answer: TPrintMessage;
begin
  Result := Call(PrintCancelJob, JobId, '', CallTimeout, Answer);
end;

function TPrintClient.PrintData(const Printer, Title, Format: string; Copies: LongInt; const Data: TBytes;
  out JobId: LongInt; out PrinterName: string): LongInt;
var
  Answer: TPrintMessage;
  Offset, Piece: LongInt;
begin
  JobId := 0;
  PrinterName := '';
  Result := Call(PrintStartJob, 0, Printer + #10 + Title + #10 + Format + #10 + IntToStr(Copies), CallTimeout, Answer);
  if Result <> ErrorNone then
    Exit;
  JobId := Answer.Header.Value;
  PrinterName := BytesText(Answer.Payload);
  Offset := 0;
  while Offset < Length(Data) do
  begin
    Piece := Length(Data) - Offset;
    if Piece > PrintPayloadBytes then
      Piece := PrintPayloadBytes;
    Result := CallPrintService(FChannel, MakePrintMessage(PrintJobData, JobId, Copy(Data, Offset, Piece)), CallTimeout,
      Answer);
    if Result = ErrorNone then
      Result := Answer.Header.Status;
    if Result <> ErrorNone then
      Exit;
    Inc(Offset, Piece);
  end;
  Result := Call(PrintEndJob, JobId, '', CallTimeout, Answer);
end;

function TPrintClient.WaitJob(JobId: LongInt; Timeout: Int64; out Text: string): LongInt;
var
  Request, Answer: TPrintMessage;
  Wait: Int64;
begin
  Request := MakePrintMessage(PrintWaitJob, JobId, nil);
  Request.Header.Value2 := Timeout;
  if Timeout <= 0 then
    Wait := InfiniteWait
  else
    Wait := Timeout + CallTimeout;
  Result := CallPrintService(FChannel, Request, Wait, Answer);
  Text := '';
  if Result = ErrorNone then
  begin
    Result := Answer.Header.Status;
    Text := BytesText(Answer.Payload);
  end;
end;

function TPrintClient.HttpExchange(const Printer, Method, Path, ContentType: string; const Body: TBytes;
  out HttpStatus: LongInt; out ResponseType, Location: string; out ResponseBody: TBytes): LongInt;
var
  Answer: TPrintMessage;
  Head: TBytes;
  Lines: TStringArray;
  Total: Int64;
begin
  HttpStatus := 0;
  ResponseType := '';
  Location := '';
  ResponseBody := nil;
  Head := TextBytes(Printer + #10 + Method + #10 + Path + #10 + ContentType + #10);
  if Length(Head) + Length(Body) > PrintPayloadBytes then
    Exit(ErrorInvalidArgument);
  Result := CallPrintService(FChannel, MakePrintMessage(PrintHttp, 0, Concat(Head, Body)), HttpTimeout, Answer);
  if Result <> ErrorNone then
    Exit;
  Result := Answer.Header.Status;
  if Result <> ErrorNone then
  begin
    FProblem := BytesText(Answer.Payload);
    Exit;
  end;
  Lines := PayloadLines(Answer);
  if Length(Lines) >= 3 then
  begin
    HttpStatus := StrToIntDef(Lines[0], 0);
    ResponseType := Lines[1];
    Location := Lines[2];
  end;
  Total := Answer.Header.Value;
  while Length(ResponseBody) < Total do
  begin
    Result := ReceivePrintMessage(FChannel, HttpTimeout, Answer);
    if Result <> ErrorNone then
      Exit;
    if (Answer.Header.Kind <> PrintHttp) or (Answer.Header.Value2 <> 1) then
      Continue;
    ResponseBody := Concat(ResponseBody, Answer.Payload);
  end;
end;

end.
