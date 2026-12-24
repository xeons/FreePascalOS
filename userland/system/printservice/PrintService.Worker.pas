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
  A printer's worker: the one thread that talks to the printer. It
  takes the printer's tasks (its attributes, an HTTP exchange for a
  client: eSCL scanning through the same device) before its next
  pending job, and between them waits on the printer's wake event and,
  for a USB printer, the driver's channel (which tells it the printer
  was unplugged: the worker ends, the printer stays known).

  A job: the printer's attributes (Get-Printer-Attributes, once), the
  document made into what it takes (PrintService.Formats), Print-Job,
  then Get-Job-Attributes every second until the printer's job ends
  (two minutes at most: then it is taken as printed). A cancel asked
  while it prints becomes Cancel-Job. A failure to reach the printer
  puts the job back to pending (after five seconds) up to
  MaximumAttempts times; a refusal by the printer aborts it.
}
unit PrintService.Worker;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Ipp.Messages,
  Ipp.Http,
  Ipp.Transports,
  PrintService.Printers;

type
  TPrinterWorker = class(TThread)
  private
    FPrinter: TPrinter;
    FUsbTransport: TUsbPipeTransport;
    FUsbConnection: THttpConnection;
    FTcpTransport: TTcpTransport;
    FRequestId: LongWord;
    FUnplugged: Boolean;
    function OpenConnection(out Connection: THttpConnection; out Path: string): LongInt;
    procedure CloseConnection(Failed: Boolean);
    function StartSecure(const Host: string): LongInt;
    function HttpExchange(const Method, Path, ContentType: string; const Body: TBytes; Timeout: LongInt;
      out Response: THttpResponse): LongInt;
    function IppCall(Request: TIppMessage; out Response: TIppMessage; out Problem: string): LongInt;
    function NewRequest(Operation: Word): TIppMessage;
    function FetchAttributes(out Problem: string): LongInt;
    procedure RunJob(Job: TPrintJob);
    procedure RunTask(const Task: TPrinterTask);
    procedure EndJob(Job: TPrintJob; State: LongInt; const Reason: string);
    procedure SetState(const Text: string);
    procedure Idle(Milliseconds: LongInt);
  protected
    procedure Execute; override;
  public
    constructor Create(Printer: TPrinter);
    destructor Destroy; override;
  end;

{ The printer URI a request names. }
function PrinterUriOf(Printer: TPrinter): string;

implementation

uses
  Sys.Objects,
  Sys.Time,
  Print.Protocol,
  PrintService.Formats;

const
  ExchangeTimeout = 60000;
  JobWatchMilliseconds = 120000;
  RetryMilliseconds = 5000;

function PrinterUriOf(Printer: TPrinter): string;
begin
  if Printer.Kind = PrinterNetwork then
    Result := Printer.Uri
  else
    Result := 'ipp://localhost/ipp/print';
end;

constructor TPrinterWorker.Create(Printer: TPrinter);
begin
  FPrinter := Printer;
  FRequestId := 1;
  if Printer.IsUsb then
  begin
    FUsbTransport := TUsbPipeTransport.Create(Printer.Channel);
    FUsbConnection := THttpConnection.Create(FUsbTransport, 'localhost');
  end;
  inherited Create(False);
end;

destructor TPrinterWorker.Destroy;
begin
  FUsbConnection.Free;
  FUsbTransport.Free;
  FTcpTransport.Free;
  inherited Destroy;
end;

procedure TPrinterWorker.SetState(const Text: string);
begin
  EnterCriticalSection(PrintLock);
  FPrinter.StateText := Text;
  LeaveCriticalSection(PrintLock);
end;

function TPrinterWorker.OpenConnection(out Connection: THttpConnection; out Path: string): LongInt;
var
  Parsed: TPrinterUri;
begin
  Connection := nil;
  Path := '/ipp/print';
  if FPrinter.IsUsb then
  begin
    if FUnplugged then
      Exit(ErrorNoDevice);
    Connection := FUsbConnection;
    Exit(ErrorNone);
  end;
  if not ParsePrinterUri(FPrinter.Uri, Parsed) then
    Exit(ErrorInvalidArgument);
  Path := Parsed.Path;
  FreeAndNil(FTcpTransport);
  FTcpTransport := TTcpTransport.Create;
  Result := FTcpTransport.Connect(Parsed.Host, Parsed.Port);
  if (Result = ErrorNone) and Parsed.Secure then
    Result := StartSecure(Parsed.Host);
  if Result = ErrorNone then
    Connection := THttpConnection.Create(FTcpTransport, Parsed.Host + ':' + IntToStr(Parsed.Port));
end;

{ TLS to a network printer: its certificate learnt the first time and
  kept with it (SavePrinterList), the same one asked for after. }
function TPrinterWorker.StartSecure(const Host: string): LongInt;
var
  Pin: string;
begin
  EnterCriticalSection(PrintLock);
  Pin := FPrinter.CertificatePin;
  LeaveCriticalSection(PrintLock);
  Result := FTcpTransport.StartTls(Host, Pin);
  if Result <> ErrorNone then
  begin
    SetState('TLS: ' + FTcpTransport.TlsError);
    Exit;
  end;
  if (Pin = '') and (FTcpTransport.PeerPin <> '') then
  begin
    EnterCriticalSection(PrintLock);
    FPrinter.CertificatePin := FTcpTransport.PeerPin;
    SavePrinterList;
    LeaveCriticalSection(PrintLock);
  end;
end;

procedure TPrinterWorker.CloseConnection(Failed: Boolean);
begin
  if FPrinter.IsUsb then
  begin
    if Failed and not FUnplugged then
    begin
      { What the printer still sends of a broken answer must not start
        the next one. }
      FUsbTransport.Reset;
      FUsbConnection.Free;
      FUsbConnection := THttpConnection.Create(FUsbTransport, 'localhost');
    end;
    Exit;
  end;
  FreeAndNil(FTcpTransport);
end;

function TPrinterWorker.HttpExchange(const Method, Path, ContentType: string; const Body: TBytes; Timeout: LongInt;
  out Response: THttpResponse): LongInt;
var
  Connection: THttpConnection;
  UriPath: string;
begin
  Response := Default(THttpResponse);
  Result := OpenConnection(Connection, UriPath);
  if Result <> ErrorNone then
    Exit;
  if Path <> '' then
    UriPath := Path;
  try
    Result := Connection.Exchange(Method, UriPath, ContentType, Body, Timeout, Response);
    if FPrinter.IsUsb and ((Result = ErrorNotConnected) or (Result = ErrorBrokenPipe) or (Result = ErrorNoDevice)) then
      FUnplugged := True;
  finally
    if not FPrinter.IsUsb then
      Connection.Free;
    CloseConnection(Result <> ErrorNone);
  end;
end;

function TPrinterWorker.NewRequest(Operation: Word): TIppMessage;
begin
  Result := TIppMessage.Create(Operation, FRequestId);
  Inc(FRequestId);
  Result.AddRequestHeader(PrinterUriOf(FPrinter), '');
end;

function TPrinterWorker.IppCall(Request: TIppMessage; out Response: TIppMessage; out Problem: string): LongInt;
var
  Http: THttpResponse;
begin
  Response := nil;
  Problem := '';
  Result := HttpExchange('POST', '', 'application/ipp', Request.Encode, ExchangeTimeout, Http);
  if Result <> ErrorNone then
  begin
    Problem := Format('the printer cannot be reached (error %d)', [Result]);
    Exit;
  end;
  if Http.Status <> 200 then
  begin
    Problem := Format('the printer answered HTTP %d %s', [Http.Status, Http.Reason]);
    Exit(ErrorIo);
  end;
  try
    Response := TIppMessage.Decode(Http.Body);
  except
    on Error: EIppMessage do
    begin
      Problem := 'the printer''s answer is no IPP message: ' + Error.Message;
      Exit(ErrorInvalidArgument);
    end;
  end;
end;

function TPrinterWorker.FetchAttributes(out Problem: string): LongInt;
var
  Request, Response: TIppMessage;
begin
  Request := NewRequest(IppGetPrinterAttributes);
  try
    Request.AddText(IppTagOperation, 'requested-attributes', IppTagKeyword, 'all');
    Result := IppCall(Request, Response, Problem);
  finally
    Request.Free;
  end;
  if Result <> ErrorNone then
    Exit;
  if Response.Code >= $0400 then
  begin
    Problem := 'Get-Printer-Attributes: ' + IppStatusText(Response.Code);
    Response.Free;
    Exit(ErrorIo);
  end;
  EnterCriticalSection(PrintLock);
  FPrinter.Attributes.Free;
  FPrinter.Attributes := Response;
  LeaveCriticalSection(PrintLock);
end;

procedure TPrinterWorker.EndJob(Job: TPrintJob; State: LongInt; const Reason: string);
begin
  EnterCriticalSection(PrintLock);
  Job.State := State;
  Job.Reason := Reason;
  LeaveCriticalSection(PrintLock);
  if State in [IppJobCanceled, IppJobAborted, IppJobCompleted] then
    DeleteFile(Job.SpoolPath);
end;

procedure TPrinterWorker.Idle(Milliseconds: LongInt);
var
  Handles: array of Int64;
  Which: Int64;
  Message: TPrintMessage;
  Status: LongInt;
begin
  Handles := nil;
  Insert(FPrinter.Wake, Handles, 0);
  if FPrinter.IsUsb and not FUnplugged then
    Insert(FPrinter.Channel, Handles, 1);
  Which := WaitForHandles(Handles, Milliseconds);
  if (Which = 1) and FPrinter.IsUsb then
  begin
    { Nothing is asked of the printer: what comes is stray, or the
      channel's end. }
    Status := ReceivePrintMessage(FPrinter.Channel, 0, Message);
    if (Status <> ErrorNone) and (Status <> ErrorTimedOut) and (Status <> ErrorWouldBlock) then
      FUnplugged := True;
  end;
end;

procedure TPrinterWorker.RunJob(Job: TPrintJob);
var
  Data: TBytes;
  Stream: TFileStream;
  Plan: TPrintPlan;
  Request, Response: TIppMessage;
  Problem: string;
  Status: LongInt;
  Attribute: TIppAttribute;
  Deadline: QWord;
  State: LongInt;

  procedure Retry(const Why: string);
  begin
    EnterCriticalSection(PrintLock);
    Inc(Job.Attempts);
    if Job.Attempts >= MaximumAttempts then
    begin
      LeaveCriticalSection(PrintLock);
      EndJob(Job, IppJobAborted, Why);
      Exit;
    end;
    Job.State := IppJobPending;
    Job.Reason := Why + '; will try again';
    LeaveCriticalSection(PrintLock);
    Idle(RetryMilliseconds);
  end;

begin
  SetState('processing job ' + IntToStr(Job.Id));
  try
    Data := nil;
    try
      Stream := TFileStream.Create(Job.SpoolPath, fmOpenRead);
      try
        SetLength(Data, Stream.Size);
        if Length(Data) > 0 then
          Stream.ReadBuffer(Data[0], Length(Data));
      finally
        Stream.Free;
      end;
    except
      on Error: Exception do
      begin
        EndJob(Job, IppJobAborted, 'the spooled document cannot be read: ' + Error.Message);
        Exit;
      end;
    end;
    if FPrinter.Kind = PrinterUsbLegacy then
    begin
      if not PlanForLegacyPrinter(Data, Job.Format, FPrinter.DeviceId, Plan) then
      begin
        EndJob(Job, IppJobAborted, Plan.Problem);
        Exit;
      end;
      Status := FUsbTransport.Write(Plan.Data);
      if Status = ErrorNone then
        EndJob(Job, IppJobCompleted, Format('%d bytes sent', [Length(Plan.Data)]))
      else
        Retry(Format('the printer took no data (error %d)', [Status]));
      Exit;
    end;
    if FPrinter.Attributes = nil then
      if FetchAttributes(Problem) <> ErrorNone then
      begin
        Retry(Problem);
        Exit;
      end;
    if not PlanForIppPrinter(Data, Job.Format, FPrinter.Attributes, Plan) then
    begin
      EndJob(Job, IppJobAborted, Plan.Problem);
      Exit;
    end;
    Data := nil;
    Request := NewRequest(IppPrintJob);
    try
      Request.AddText(IppTagOperation, 'requesting-user-name', IppTagName, Job.UserName);
      Request.AddText(IppTagOperation, 'job-name', IppTagName, Job.Title);
      Request.AddText(IppTagOperation, 'document-format', IppTagMimeType, Plan.Format);
      if Job.Copies > 1 then
        Request.AddInteger(IppTagJob, 'copies', IppTagInteger, Job.Copies);
      Request.Data := Plan.Data;
      Status := IppCall(Request, Response, Problem);
    finally
      Request.Free;
    end;
    if Status <> ErrorNone then
    begin
      Retry(Problem);
      Exit;
    end;
    try
      if Response.Code >= $0400 then
      begin
        EndJob(Job, IppJobAborted, 'Print-Job: ' + IppStatusText(Response.Code));
        Exit;
      end;
      Attribute := Response.Find('job-id');
      if Attribute <> nil then
        Job.RemoteJobId := Attribute.AsInteger;
      Attribute := Response.Find('job-state');
      if Attribute <> nil then
        State := Attribute.AsInteger
      else
        State := IppJobProcessing;
    finally
      FreeAndNil(Response);
    end;
    EnterCriticalSection(PrintLock);
    Job.Reason := Format('sent as %s (%d bytes), printer job %d', [Plan.Format, Length(Plan.Data), Job.RemoteJobId]);
    LeaveCriticalSection(PrintLock);
    Deadline := UptimeMilliseconds + JobWatchMilliseconds;
    while (State < IppJobCanceled) and (Job.RemoteJobId > 0) and (UptimeMilliseconds < Deadline) and
          not Terminated do
    begin
      if Job.CancelAsked then
      begin
        Request := NewRequest(IppCancelJob);
        try
          Request.AddInteger(IppTagOperation, 'job-id', IppTagInteger, Job.RemoteJobId);
          if IppCall(Request, Response, Problem) = ErrorNone then
            FreeAndNil(Response);
        finally
          Request.Free;
        end;
        EndJob(Job, IppJobCanceled, 'canceled while printing');
        Exit;
      end;
      Idle(1000);
      Request := NewRequest(IppGetJobAttributes);
      try
        Request.AddInteger(IppTagOperation, 'job-id', IppTagInteger, Job.RemoteJobId);
        Request.AddText(IppTagOperation, 'requested-attributes', IppTagKeyword, 'job-state');
        Status := IppCall(Request, Response, Problem);
      finally
        Request.Free;
      end;
      if Status <> ErrorNone then
        Break;
      Attribute := Response.Find('job-state');
      if Attribute <> nil then
        State := Attribute.AsInteger;
      FreeAndNil(Response);
    end;
    case State of
      IppJobCanceled: EndJob(Job, IppJobCanceled, 'canceled at the printer');
      IppJobAborted: EndJob(Job, IppJobAborted, 'aborted by the printer');
    else
      EndJob(Job, IppJobCompleted, Job.Reason);
    end;
  finally
    SetState('idle');
  end;
end;

procedure TPrinterWorker.RunTask(const Task: TPrinterTask);
var
  Problem, Text, Head: string;
  Status, Index: LongInt;
  Answer: TPrintMessage;
  Http: THttpResponse;
  Offset, Piece: LongInt;
begin
  case Task.Kind of
    TaskAttributes:
      begin
        Status := FetchAttributes(Problem);
        Text := '';
        if Status = ErrorNone then
        begin
          EnterCriticalSection(PrintLock);
          for Index := 0 to FPrinter.Attributes.Count - 1 do
            if FPrinter.Attributes[Index].Group = IppTagPrinter then
              Text := Text + FPrinter.Attributes[Index].Name + '=' + FPrinter.Attributes[Index].Texts(',') + #10;
          LeaveCriticalSection(PrintLock);
        end
        else
          Text := Problem;
        if Length(Text) > PrintPayloadBytes then
          SetLength(Text, PrintPayloadBytes);
        Answer := MakePrintMessage(PrintPrinterAttributes, 0, TextBytes(Text));
        Answer.Header.Status := Status;
        SendPrintMessage(Task.Client, Answer);
      end;
    TaskHttp:
      begin
        Status := HttpExchange(Task.Method, Task.Path, Task.ContentType, Task.Body, ExchangeTimeout, Http);
        Head := Format('%d'#10'%s'#10'%s'#10, [Http.Status, HttpField(Http, 'content-type'),
          HttpField(Http, 'location')]);
        Answer := MakePrintMessage(PrintHttp, Length(Http.Body), TextBytes(Head));
        Answer.Header.Status := Status;
        if SendPrintMessage(Task.Client, Answer) <> ErrorNone then
          Exit;
        Offset := 0;
        while (Status = ErrorNone) and (Offset < Length(Http.Body)) do
        begin
          Piece := Length(Http.Body) - Offset;
          if Piece > PrintPayloadBytes then
            Piece := PrintPayloadBytes;
          Answer := MakePrintMessage(PrintHttp, Length(Http.Body), Copy(Http.Body, Offset, Piece));
          Answer.Header.Value2 := 1;
          if SendPrintMessage(Task.Client, Answer) <> ErrorNone then
            Exit;
          Inc(Offset, Piece);
        end;
      end;
  end;
end;

procedure TPrinterWorker.Execute;
var
  Task: TPrinterTask;
  HasTask: Boolean;
  Job: TPrintJob;
  Problem: string;
  Answer: TPrintMessage;
begin
  { A printer just come: its attributes, for the listing. }
  if FPrinter.Kind <> PrinterUsbLegacy then
    FetchAttributes(Problem);
  while not Terminated and not FPrinter.Removed and not FUnplugged do
  begin
    HasTask := False;
    Job := nil;
    EnterCriticalSection(PrintLock);
    if Length(FPrinter.Tasks) > 0 then
    begin
      Task := FPrinter.Tasks[0];
      Delete(FPrinter.Tasks, 0, 1);
      HasTask := True;
    end
    else
    begin
      Job := NextPendingJob(FPrinter);
      if Job <> nil then
        Job.State := IppJobProcessing;
    end;
    LeaveCriticalSection(PrintLock);
    if HasTask then
      RunTask(Task)
    else if Job <> nil then
      RunJob(Job)
    else
      Idle(2000);
  end;
  if FUnplugged then
  begin
    EnterCriticalSection(PrintLock);
    { Tasks no one will answer: their clients hear it now. }
    while Length(FPrinter.Tasks) > 0 do
    begin
      if FPrinter.Tasks[0].Kind = TaskHttp then
        Answer := MakePrintMessage(PrintHttp, 0, nil)
      else
        Answer := MakePrintMessage(PrintPrinterAttributes, 0, nil);
      Answer.Header.Status := ErrorNoDevice;
      SendPrintMessage(FPrinter.Tasks[0].Client, Answer);
      Delete(FPrinter.Tasks, 0, 1);
    end;
    if FPrinter.Channel >= 0 then
      CloseHandle(FPrinter.Channel);
    FPrinter.Channel := -1;
    FPrinter.StateText := 'unplugged';
    LeaveCriticalSection(PrintLock);
  end;
end;

end.
