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
  The print service's server: the port "print", its clients' requests
  (Print.Protocol) answered as they come, and the USB printer drivers'
  registrations, whose channels go to their printers' workers
  (PrintService.Worker). Adding and removing printers is for root and
  the wheel group; a job is cancelled by its owner or them. Waiting
  clients (PrintWaitJob) are answered when their job ends.
}
unit PrintService.Server;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Print.Protocol,
  PrintService.Printers,
  PrintService.Worker;

type
  TJobWait = record
    JobId: LongInt;
    Deadline: QWord;
  end;

  TPrintClient = class
  public
    Channel: Int64;
    UserId: LongWord;
    UserName: string;
    IsAdministrator: Boolean;
    Waits: array of TJobWait;
  end;

  TPrintServer = class
  private
    FPort: Int64;
    FClients: TList;
    procedure Accept;
    procedure Drop(Client: TPrintClient; CloseChannel: Boolean);
    { False when the client is gone (or became a printer's). }
    function Serve(Client: TPrintClient): Boolean;
    function Handle(Client: TPrintClient; const Message: TPrintMessage): Boolean;
    procedure Answer(Client: TPrintClient; Kind: LongWord; Status: LongInt; Value: Int64; const Text: string);
    procedure ListPrinters(Client: TPrintClient);
    procedure AddPrinter(Client: TPrintClient; const Lines: TStringArray);
    procedure RemovePrinter(Client: TPrintClient; const Name: string);
    procedure QueueTask(Client: TPrintClient; const Lines: TStringArray; const Message: TPrintMessage;
      Kind: TPrinterTaskKind);
    procedure StartJob(Client: TPrintClient; const Lines: TStringArray);
    procedure JobData(Client: TPrintClient; const Message: TPrintMessage);
    procedure EndJob(Client: TPrintClient; JobId: LongInt);
    procedure ListJobs(Client: TPrintClient);
    procedure CancelJob(Client: TPrintClient; JobId: LongInt);
    procedure WaitJob(Client: TPrintClient; const Message: TPrintMessage);
    procedure RegisterUsbPrinter(Client: TPrintClient; const Lines: TStringArray);
    procedure AnswerWaits;
    function DefaultPrinter: TPrinter;
  public
    constructor Create;
    destructor Destroy; override;
    function OpenPort: Boolean;
    procedure StartWorkers;
    procedure Run;
  end;

implementation

uses
  Sys.Objects,
  Sys.Time,
  Util.Accounts,
  Ipp.Messages,
  Ipp.Http;

const
  MaximumClients = MaximumWaitHandles - 1;
  TickMilliseconds = 250;

constructor TPrintServer.Create;
begin
  inherited Create;
  FPort := -1;
  FClients := TList.Create;
end;

destructor TPrintServer.Destroy;
begin
  while FClients.Count > 0 do
    Drop(TPrintClient(FClients[0]), True);
  FClients.Free;
  if FPort >= 0 then
    CloseHandle(FPort);
  inherited Destroy;
end;

function TPrintServer.OpenPort: Boolean;
begin
  FPort := CreatePort(PrintPortName);
  Result := FPort >= 0;
end;

procedure TPrintServer.StartWorkers;
var
  Index: LongInt;
  Printer: TPrinter;
begin
  for Index := 0 to Printers.Count - 1 do
  begin
    Printer := TPrinter(Printers[Index]);
    if (Printer.Worker = nil) and Printer.Connected then
      Printer.Worker := TPrinterWorker.Create(Printer);
  end;
end;

function IsInWheel(UserId: LongWord): Boolean;
var
  GroupId: LongWord;
  Groups: TIdArray;
  Index: LongInt;
begin
  Result := UserId = 0;
  if Result or not FindGroupId('wheel', GroupId) then
    Exit;
  Groups := GroupsOfUser(UserId);
  for Index := 0 to High(Groups) do
    if Groups[Index] = GroupId then
      Exit(True);
end;

procedure TPrintServer.Accept;
var
  Channel: Int64;
  Client: TPrintClient;
  Peer: TAbiChannelPeer;
begin
  Channel := AcceptConnection(FPort);
  if Channel < 0 then
    Exit;
  if FClients.Count >= MaximumClients then
  begin
    CloseHandle(Channel);
    Exit;
  end;
  Client := TPrintClient.Create;
  Client.Channel := Channel;
  if GetChannelPeer(Channel, Peer) = ErrorNone then
    Client.UserId := Peer.UserId
  else
    Client.UserId := 65534;
  Client.UserName := UserNameOrNumber(Client.UserId);
  Client.IsAdministrator := IsInWheel(Client.UserId);
  FClients.Add(Client);
end;

procedure TPrintServer.Drop(Client: TPrintClient; CloseChannel: Boolean);
var
  Index: LongInt;
  Job: TPrintJob;
begin
  FClients.Remove(Client);
  if CloseChannel then
  begin
    EnterCriticalSection(PrintLock);
    { A document it did not finish sending is no job. }
    for Index := 0 to Jobs.Count - 1 do
    begin
      Job := TPrintJob(Jobs[Index]);
      if (Job.State = JobReceiving) and (Job.Owner = Client.Channel) then
      begin
        FreeAndNil(Job.Spool);
        DeleteFile(Job.SpoolPath);
        Job.State := IppJobAborted;
        Job.Reason := 'the program sending it went away';
      end;
    end;
    LeaveCriticalSection(PrintLock);
    CloseHandle(Client.Channel);
  end;
  Client.Free;
end;

procedure TPrintServer.Answer(Client: TPrintClient; Kind: LongWord; Status: LongInt; Value: Int64; const Text: string);
var
  Message: TPrintMessage;
  Bytes: TBytes;
begin
  Bytes := TextBytes(Text);
  if Length(Bytes) > PrintPayloadBytes then
    SetLength(Bytes, PrintPayloadBytes);
  Message := MakePrintMessage(Kind, Value, Bytes);
  Message.Header.Status := Status;
  SendPrintMessage(Client.Channel, Message);
end;

function TPrintServer.DefaultPrinter: TPrinter;
var
  Index: LongInt;
begin
  for Index := 0 to Printers.Count - 1 do
  begin
    Result := TPrinter(Printers[Index]);
    if not Result.Removed and Result.Connected then
      Exit;
  end;
  Result := nil;
end;

procedure TPrintServer.ListPrinters(Client: TPrintClient);
var
  Text: string;
  Index: LongInt;
  Printer: TPrinter;
begin
  Text := '';
  EnterCriticalSection(PrintLock);
  for Index := 0 to Printers.Count - 1 do
  begin
    Printer := TPrinter(Printers[Index]);
    if Printer.Removed then
      Continue;
    Text := Text + Printer.Name + #9 + Printer.Uri + #9 + Printer.KindText + #9 + Printer.StateText + #9 +
      Printer.Formats + #9 + Printer.DeviceId + #10;
  end;
  LeaveCriticalSection(PrintLock);
  Answer(Client, PrintListPrinters, ErrorNone, 0, Text);
end;

procedure TPrintServer.AddPrinter(Client: TPrintClient; const Lines: TStringArray);
var
  Printer: TPrinter;
  Parsed: TPrinterUri;
begin
  if not Client.IsAdministrator then
  begin
    Answer(Client, PrintAddPrinter, ErrorAccessDenied, 0, 'adding a printer is for root and wheel');
    Exit;
  end;
  if (Length(Lines) < 2) or (Trim(Lines[0]) = '') or not ParsePrinterUri(Lines[1], Parsed) or
     (Parsed.Scheme = 'usb') then
  begin
    Answer(Client, PrintAddPrinter, ErrorInvalidArgument, 0, 'give a name and an ipp://host[:port]/path URI');
    Exit;
  end;
  EnterCriticalSection(PrintLock);
  try
    if FindPrinter(Lines[0]) <> nil then
    begin
      Answer(Client, PrintAddPrinter, ErrorExists, 0, 'a printer of that name exists');
      Exit;
    end;
    Printer := TPrinter.Create;
    Printer.Name := Trim(Lines[0]);
    Printer.Uri := Trim(Lines[1]);
    Printer.Kind := PrinterNetwork;
    Printers.Add(Printer);
    SavePrinterList;
  finally
    LeaveCriticalSection(PrintLock);
  end;
  Printer.Worker := TPrinterWorker.Create(Printer);
  Answer(Client, PrintAddPrinter, ErrorNone, 0, '');
end;

procedure TPrintServer.RemovePrinter(Client: TPrintClient; const Name: string);
var
  Printer: TPrinter;
  Index: LongInt;
  Job: TPrintJob;
begin
  if not Client.IsAdministrator then
  begin
    Answer(Client, PrintRemovePrinter, ErrorAccessDenied, 0, 'removing a printer is for root and wheel');
    Exit;
  end;
  EnterCriticalSection(PrintLock);
  try
    Printer := FindPrinter(Name);
    if Printer = nil then
    begin
      Answer(Client, PrintRemovePrinter, ErrorNotFound, 0, 'no such printer');
      Exit;
    end;
    Printer.Removed := True;
    for Index := 0 to Jobs.Count - 1 do
    begin
      Job := TPrintJob(Jobs[Index]);
      if SameText(Job.PrinterName, Printer.Name) and (Job.State = IppJobPending) then
      begin
        Job.State := IppJobCanceled;
        Job.Reason := 'the printer was removed';
        DeleteFile(Job.SpoolPath);
      end;
    end;
    SavePrinterList;
  finally
    LeaveCriticalSection(PrintLock);
  end;
  { The worker ends at its next turn; the printer object stays (the
    worker uses it) until the service ends. }
  WakePrinter(Printer);
  Answer(Client, PrintRemovePrinter, ErrorNone, 0, '');
end;

procedure TPrintServer.QueueTask(Client: TPrintClient; const Lines: TStringArray; const Message: TPrintMessage;
  Kind: TPrinterTaskKind);
var
  Printer: TPrinter;
  Task: TPrinterTask;
  Text: string;
  Index, Line: LongInt;
  AnswerKind: LongWord;
begin
  if Kind = TaskHttp then
    AnswerKind := PrintHttp
  else
    AnswerKind := PrintPrinterAttributes;
  EnterCriticalSection(PrintLock);
  try
    if (Length(Lines) = 0) or (Lines[0] = '') then
      Printer := DefaultPrinter
    else
      Printer := FindPrinter(Lines[0]);
    if (Printer = nil) or not Printer.Connected or (Printer.Kind = PrinterUsbLegacy) then
    begin
      Answer(Client, AnswerKind, ErrorNotFound, 0, 'no such printer, or it is not connected');
      Exit;
    end;
    Task := Default(TPrinterTask);
    Task.Kind := Kind;
    Task.Client := Client.Channel;
    if Kind = TaskHttp then
    begin
      if Length(Lines) < 4 then
      begin
        Answer(Client, AnswerKind, ErrorInvalidArgument, 0, 'printer, method, path and content type');
        Exit;
      end;
      Task.Method := Lines[1];
      Task.Path := Lines[2];
      Task.ContentType := Lines[3];
      { The body follows the fourth line feed. }
      Text := BytesText(Message.Payload);
      Line := 0;
      Index := 1;
      while (Index <= Length(Text)) and (Line < 4) do
      begin
        if Text[Index] = #10 then
          Inc(Line);
        Inc(Index);
      end;
      Task.Body := Copy(Message.Payload, Index - 1, MaxInt);
    end;
    Insert(Task, Printer.Tasks, Length(Printer.Tasks));
  finally
    LeaveCriticalSection(PrintLock);
  end;
  WakePrinter(Printer);
end;

procedure TPrintServer.StartJob(Client: TPrintClient; const Lines: TStringArray);
var
  Printer: TPrinter;
  Job: TPrintJob;
begin
  EnterCriticalSection(PrintLock);
  try
    if (Length(Lines) = 0) or (Lines[0] = '') then
      Printer := DefaultPrinter
    else
      Printer := FindPrinter(Lines[0]);
    if Printer = nil then
    begin
      Answer(Client, PrintStartJob, ErrorNotFound, 0, 'no such printer');
      Exit;
    end;
    Job := TPrintJob.Create;
    Job.Id := NextJobId;
    Inc(NextJobId);
    Job.PrinterName := Printer.Name;
    Job.Title := 'untitled';
    if (Length(Lines) > 1) and (Lines[1] <> '') then
      Job.Title := Lines[1];
    if Length(Lines) > 2 then
      Job.Format := Lines[2];
    Job.Copies := 1;
    if Length(Lines) > 3 then
      Job.Copies := StrToIntDef(Lines[3], 1);
    if (Job.Copies < 1) or (Job.Copies > 999) then
      Job.Copies := 1;
    Job.UserId := Client.UserId;
    Job.UserName := Client.UserName;
    Job.State := JobReceiving;
    Job.Owner := Client.Channel;
    try
      ForceDirectories(SpoolDirectory);
      Job.Spool := TFileStream.Create(Job.SpoolPath, fmCreate);
    except
      on Error: Exception do
      begin
        Job.Free;
        begin
      Answer(Client, PrintStartJob, ErrorIo, 0, 'the spool cannot be written: ' + Error.Message);
      Exit;
    end;
      end;
    end;
    Jobs.Add(Job);
    TrimEndedJobs;
  finally
    LeaveCriticalSection(PrintLock);
  end;
  Answer(Client, PrintStartJob, ErrorNone, Job.Id, Job.PrinterName);
end;

procedure TPrintServer.JobData(Client: TPrintClient; const Message: TPrintMessage);
var
  Job: TPrintJob;
  Status: LongInt;
begin
  Status := ErrorNone;
  EnterCriticalSection(PrintLock);
  try
    Job := FindJob(Message.Header.Value);
    if (Job = nil) or (Job.State <> JobReceiving) or (Job.Owner <> Client.Channel) then
      Status := ErrorNotFound
    else if Job.Size + Length(Message.Payload) > MaximumJobBytes then
      Status := ErrorNoSpace
    else if Length(Message.Payload) > 0 then
      try
        Job.Spool.WriteBuffer(Message.Payload[0], Length(Message.Payload));
        Inc(Job.Size, Length(Message.Payload));
      except
        Status := ErrorIo;
      end;
  finally
    LeaveCriticalSection(PrintLock);
  end;
  Answer(Client, PrintJobData, Status, Message.Header.Value, '');
end;

procedure TPrintServer.EndJob(Client: TPrintClient; JobId: LongInt);
var
  Job: TPrintJob;
  Printer: TPrinter;
begin
  Printer := nil;
  EnterCriticalSection(PrintLock);
  try
    Job := FindJob(JobId);
    if (Job = nil) or (Job.State <> JobReceiving) or (Job.Owner <> Client.Channel) then
    begin
      Answer(Client, PrintEndJob, ErrorNotFound, JobId, 'no job of yours being sent');
      Exit;
    end;
    FreeAndNil(Job.Spool);
    Job.Owner := -1;
    Job.State := IppJobPending;
    Printer := FindPrinter(Job.PrinterName);
    if Printer <> nil then
    begin
      if not Printer.Connected then
        Job.Reason := 'waiting for the printer';
      WakePrinter(Printer);
    end;
  finally
    LeaveCriticalSection(PrintLock);
  end;
  Answer(Client, PrintEndJob, ErrorNone, JobId, '');
end;

procedure TPrintServer.ListJobs(Client: TPrintClient);
var
  Text: string;
  Index: LongInt;
  Job: TPrintJob;
begin
  Text := '';
  EnterCriticalSection(PrintLock);
  for Index := 0 to Jobs.Count - 1 do
  begin
    Job := TPrintJob(Jobs[Index]);
    Text := Text + Format('%d'#9'%s'#9'%s'#9'%s'#9'%s'#9'%d'#9'%s'#10, [Job.Id, Job.PrinterName,
      JobStateName(Job.State), Job.UserName, Job.Title, Job.Size, Job.Reason]);
  end;
  LeaveCriticalSection(PrintLock);
  Answer(Client, PrintListJobs, ErrorNone, 0, Text);
end;

procedure TPrintServer.CancelJob(Client: TPrintClient; JobId: LongInt);
var
  Job: TPrintJob;
  Status: LongInt;
begin
  Status := ErrorNone;
  EnterCriticalSection(PrintLock);
  try
    Job := FindJob(JobId);
    if Job = nil then
      Status := ErrorNotFound
    else if (Job.UserId <> Client.UserId) and not Client.IsAdministrator then
      Status := ErrorAccessDenied
    else if Job.Ended then
      Status := ErrorInvalidArgument
    else if Job.State = IppJobProcessing then
      Job.CancelAsked := True
    else
    begin
      FreeAndNil(Job.Spool);
      DeleteFile(Job.SpoolPath);
      Job.State := IppJobCanceled;
      Job.Reason := 'canceled by ' + Client.UserName;
    end;
  finally
    LeaveCriticalSection(PrintLock);
  end;
  Answer(Client, PrintCancelJob, Status, JobId, '');
end;

procedure TPrintServer.WaitJob(Client: TPrintClient; const Message: TPrintMessage);
var
  Wait: TJobWait;
begin
  Wait.JobId := Message.Header.Value;
  if Message.Header.Value2 <= 0 then
    Wait.Deadline := High(QWord)
  else
    Wait.Deadline := UptimeMilliseconds + QWord(Message.Header.Value2);
  Insert(Wait, Client.Waits, Length(Client.Waits));
  AnswerWaits;
end;

procedure TPrintServer.AnswerWaits;
var
  ClientIndex, WaitIndex: LongInt;
  Client: TPrintClient;
  Job: TPrintJob;
  Now: QWord;
  Status: LongInt;
  Text: string;
  Done: Boolean;
begin
  Now := UptimeMilliseconds;
  for ClientIndex := 0 to FClients.Count - 1 do
  begin
    Client := TPrintClient(FClients[ClientIndex]);
    WaitIndex := 0;
    while WaitIndex < Length(Client.Waits) do
    begin
      Done := True;
      EnterCriticalSection(PrintLock);
      Job := FindJob(Client.Waits[WaitIndex].JobId);
      Text := '';
      if Job = nil then
        Status := ErrorNotFound
      else
      begin
        Text := JobStateName(Job.State) + #10 + Job.Reason;
        if Job.State = IppJobCompleted then
          Status := ErrorNone
        else if Job.State = IppJobCanceled then
          Status := ErrorInterrupted
        else if Job.State = IppJobAborted then
          Status := ErrorIo
        else if Now >= Client.Waits[WaitIndex].Deadline then
          Status := ErrorTimedOut
        else
          Done := False;
      end;
      LeaveCriticalSection(PrintLock);
      if Done then
      begin
        Answer(Client, PrintWaitJob, Status, Client.Waits[WaitIndex].JobId, Text);
        Delete(Client.Waits, WaitIndex, 1);
      end
      else
        Inc(WaitIndex);
    end;
  end;
end;

procedure TPrintServer.RegisterUsbPrinter(Client: TPrintClient; const Lines: TStringArray);
var
  DeviceId, Kind, Model: string;
  Index: LongInt;
  Printer, Candidate: TPrinter;
begin
  if Length(Lines) < 2 then
    Exit;
  DeviceId := Lines[0];
  Kind := Lines[1];
  Printer := nil;
  EnterCriticalSection(PrintLock);
  try
    for Index := 0 to Printers.Count - 1 do
    begin
      Candidate := TPrinter(Printers[Index]);
      if not Candidate.Removed and Candidate.IsUsb and (Candidate.Channel < 0) and
         (Candidate.DeviceId = DeviceId) then
        Printer := Candidate;
    end;
    if Printer = nil then
    begin
      Printer := TPrinter.Create;
      Model := '';
      Index := Pos('MDL:', UpperCase(DeviceId));
      if Index > 0 then
      begin
        Model := Copy(DeviceId, Index + 4, MaxInt);
        if Pos(';', Model) > 0 then
          Model := Copy(Model, 1, Pos(';', Model) - 1);
      end;
      Printer.Name := NewPrinterName(Model);
      Printer.DeviceId := DeviceId;
      Printers.Add(Printer);
    end;
    if Kind = 'ipp-usb' then
      Printer.Kind := PrinterUsbIpp
    else
      Printer.Kind := PrinterUsbLegacy;
    if Length(Lines) > 2 then
      Printer.Location := Lines[2];
    Printer.Uri := 'usb://' + Printer.Location;
    Printer.Channel := Client.Channel;
    Printer.StateText := 'idle';
  finally
    LeaveCriticalSection(PrintLock);
  end;
  if Printer.Worker <> nil then
  begin
    TPrinterWorker(Printer.Worker).WaitFor;
    Printer.Worker.Free;
  end;
  Printer.Worker := TPrinterWorker.Create(Printer);
end;

function TPrintServer.Handle(Client: TPrintClient; const Message: TPrintMessage): Boolean;
var
  Lines: TStringArray;
begin
  Result := True;
  Lines := PayloadLines(Message);
  case Message.Header.Kind of
    PrintListPrinters: ListPrinters(Client);
    PrintAddPrinter: AddPrinter(Client, Lines);
    PrintRemovePrinter:
      if Length(Lines) > 0 then
        RemovePrinter(Client, Lines[0])
      else
        Answer(Client, PrintRemovePrinter, ErrorInvalidArgument, 0, 'which printer?');
    PrintPrinterAttributes: QueueTask(Client, Lines, Message, TaskAttributes);
    PrintHttp: QueueTask(Client, Lines, Message, TaskHttp);
    PrintStartJob: StartJob(Client, Lines);
    PrintJobData: JobData(Client, Message);
    PrintEndJob: EndJob(Client, Message.Header.Value);
    PrintListJobs: ListJobs(Client);
    PrintCancelJob: CancelJob(Client, Message.Header.Value);
    PrintWaitJob: WaitJob(Client, Message);
    PrintUsbRegister:
      begin
        { Only a driver host (user "driver") registers a printer. }
        if (Client.UserId <> 0) and (Client.UserName <> 'driver') then
          Exit(True);
        RegisterUsbPrinter(Client, Lines);
        Drop(Client, False);
        Exit(False);
      end;
  else
    Answer(Client, Message.Header.Kind, ErrorUnsupported, 0, 'unknown request');
  end;
end;

function TPrintServer.Serve(Client: TPrintClient): Boolean;
var
  Message: TPrintMessage;
  Status: LongInt;
begin
  repeat
    Status := ReceivePrintMessage(Client.Channel, 0, Message);
    if (Status = ErrorTimedOut) or (Status = ErrorWouldBlock) then
      Exit(True);
    if Status <> ErrorNone then
    begin
      Drop(Client, True);
      Exit(False);
    end;
    if not Handle(Client, Message) then
      Exit(False);
  until False;
end;

procedure TPrintServer.Run;
var
  Handles: array of Int64;
  Which: Int64;
  Index: LongInt;
begin
  repeat
    Handles := nil;
    SetLength(Handles, FClients.Count + 1);
    Handles[0] := FPort;
    for Index := 0 to FClients.Count - 1 do
      Handles[Index + 1] := TPrintClient(FClients[Index]).Channel;
    Which := WaitForHandles(Handles, TickMilliseconds);
    if Which = 0 then
      Accept
    else if (Which > 0) and (Which <= FClients.Count) then
      Serve(TPrintClient(FClients[Which - 1]));
    AnswerWaits;
  until False;
end;

end.
