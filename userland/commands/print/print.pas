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
  print: prints files through the print service and looks after its
  printers and queue.

    print [-P printer] [-t title] [-n copies] [-T type] [--raw] [-w] [file...]
        prints the files (standard input with none): PDF, images, text
        or what the printer takes as it is; -w waits for each job to
        end; --raw sends the bytes untouched (a legacy printer's own
        language)
    print printers                the printers, their state and formats
    print queue                   the jobs
    print cancel JOB...           cancels jobs
    print add NAME URI            a network printer (ipp[s]://host[:port]/path)
    print discover [-s HOST:PORT] [-t SECONDS]
                                  the network's printers by DNS-SD (multicast
                                  DNS, or the server given)
    print remove NAME
    print info PRINTER            what the printer says of itself
    print wait JOB [SECONDS]      waits for a job to end
}
program print;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Dnssd.Messages,
  Dnssd.Browser,
  Print.Client;

var
  Client: TPrintClient;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'print: ', Text);
  Halt(1);
end;

procedure Usage;
begin
  WriteLn('usage: print [-P printer] [-t title] [-n copies] [-T type] [--raw] [-w] [file...]');
  WriteLn('       print printers | queue | cancel JOB... | add NAME URI | remove NAME | info PRINTER | wait JOB [SECONDS]');
  WriteLn('       print discover [-s HOST:PORT] [-t SECONDS]');
  Halt(2);
end;

procedure Check(Status: LongInt; const What: string);
begin
  if Status = ErrorNone then
    Exit;
  if Client.Problem <> '' then
    Fail(What + ': ' + Client.Problem)
  else
    Fail(Format('%s: error %d', [What, Status]));
end;

procedure ShowTable(const Text: string; const Heading: string);
var
  Lines: TStringArray;
  Index: LongInt;
begin
  WriteLn(Heading);
  Lines := Text.Split([#10]);
  for Index := 0 to High(Lines) do
    if Lines[Index] <> '' then
      WriteLn(StringReplace(Lines[Index], #9, '  ', [rfReplaceAll]));
end;

{ print discover: no print service needed. }
procedure Discover;
var
  Server: string;
  Seconds, Index, Status: LongInt;
  Lines: TStringArray;
begin
  Server := '';
  Seconds := 3;
  Index := 2;
  while Index <= ParamCount do
  begin
    if (ParamStr(Index) = '-s') and (Index < ParamCount) then
      Server := ParamStr(Index + 1)
    else if (ParamStr(Index) = '-t') and (Index < ParamCount) then
      Seconds := StrToIntDef(ParamStr(Index + 1), 3)
    else
      Usage;
    Inc(Index, 2);
  end;
  Lines := DiscoveredLines(BrowseServices(PrinterServiceTypes, Server, Seconds * 1000, Status));
  if Status <> ErrorNone then
    Fail(Format('discover: no query could be sent (error %d)', [Status]));
  if Length(Lines) = 0 then
  begin
    WriteLn('no printers answered');
    Exit;
  end;
  WriteLn('NAME  URI  MODEL');
  for Index := 0 to High(Lines) do
    WriteLn(StringReplace(Lines[Index], #9, '  ', [rfReplaceAll]));
end;

function ReadAll(const Path: string): TBytes;
var
  Stream: TStream;
  Piece: array[0..65535] of Byte;
  Count: LongInt;
begin
  Result := nil;
  if Path = '-' then
    Stream := THandleStream.Create(StdInputHandle)
  else
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    repeat
      Count := Stream.Read(Piece, SizeOf(Piece));
      if Count > 0 then
      begin
        SetLength(Result, Length(Result) + Count);
        Move(Piece, Result[Length(Result) - Count], Count);
      end;
    until Count <= 0;
  finally
    Stream.Free;
  end;
end;

procedure WaitFor(JobId: LongInt; Seconds: LongInt);
var
  Status: LongInt;
  Text: string;
begin
  Status := Client.WaitJob(JobId, Int64(Seconds) * 1000, Text);
  Text := StringReplace(Trim(Text), #10, ': ', []);
  case Status of
    ErrorNone: WriteLn(Format('job %d: %s', [JobId, Text]));
    ErrorTimedOut: Fail(Format('job %d has not ended: %s', [JobId, Text]));
  else
    Fail(Format('job %d: %s', [JobId, Text]));
  end;
end;

procedure PrintFiles;
var
  Index, Copies, JobId: LongInt;
  Printer, Title, DocumentType, Argument, PrinterName: string;
  Wait: Boolean;
  Files: TStringList;
  Data: TBytes;
begin
  Printer := '';
  Title := '';
  DocumentType := '';
  Copies := 1;
  Wait := False;
  Files := TStringList.Create;
  try
    Index := 1;
    while Index <= ParamCount do
    begin
      Argument := ParamStr(Index);
      if ((Argument = '-P') or (Argument = '-t') or (Argument = '-n') or (Argument = '-T')) and
         (Index < ParamCount) then
      begin
        Inc(Index);
        case Argument[2] of
          'P': Printer := ParamStr(Index);
          't': Title := ParamStr(Index);
          'n': Copies := StrToIntDef(ParamStr(Index), 1);
          'T': DocumentType := ParamStr(Index);
        end;
      end
      else if Argument = '--raw' then
        DocumentType := 'application/octet-stream'
      else if Argument = '-w' then
        Wait := True
      else if (Argument <> '-') and (Copy(Argument, 1, 1) = '-') then
        Usage
      else
        Files.Add(Argument);
      Inc(Index);
    end;
    if Files.Count = 0 then
      Files.Add('-');
    for Index := 0 to Files.Count - 1 do
    begin
      try
        Data := ReadAll(Files[Index]);
      except
        on Error: Exception do
          Fail(Files[Index] + ': ' + Error.Message);
      end;
      if Title = '' then
        if Files[Index] = '-' then
          Argument := 'standard input'
        else
          Argument := ExtractFileName(Files[Index])
      else
        Argument := Title;
      Check(Client.PrintData(Printer, Argument, DocumentType, Copies, Data, JobId, PrinterName), Files[Index]);
      WriteLn(Format('job %d: %s to %s (%d bytes)', [JobId, Argument, PrinterName, Length(Data)]));
      if Wait then
        WaitFor(JobId, 300);
    end;
  finally
    Files.Free;
  end;
end;

var
  Command, Text: string;
  Index: LongInt;

begin
  if ParamStr(1) = 'discover' then
  begin
    Discover;
    Halt(0);
  end;
  Client := TPrintClient.Create;
  if Client.Connect <> ErrorNone then
    Fail('the print service does not run (service start printservice)');
  Command := ParamStr(1);
  if (Command = 'printers') or (Command = 'list') then
  begin
    Check(Client.ListPrinters(Text), 'printers');
    if Text = '' then
      WriteLn('no printers (print add NAME ipp://host/ipp/print, or plug one in)')
    else
      ShowTable(Text, 'NAME  URI  KIND  STATE  FORMATS  DEVICE ID');
  end
  else if (Command = 'queue') or (Command = 'jobs') then
  begin
    Check(Client.ListJobs(Text), 'queue');
    if Text = '' then
      WriteLn('no jobs')
    else
      ShowTable(Text, 'JOB  PRINTER  STATE  USER  TITLE  BYTES  REASON');
  end
  else if Command = 'cancel' then
  begin
    if ParamCount < 2 then
      Usage;
    for Index := 2 to ParamCount do
    begin
      Check(Client.CancelJob(StrToIntDef(ParamStr(Index), 0)), 'cancel ' + ParamStr(Index));
      WriteLn('job ', ParamStr(Index), ' canceled');
    end;
  end
  else if Command = 'add' then
  begin
    if ParamCount <> 3 then
      Usage;
    Check(Client.AddPrinter(ParamStr(2), ParamStr(3)), 'add');
    WriteLn('printer ', ParamStr(2), ' added');
  end
  else if Command = 'remove' then
  begin
    if ParamCount <> 2 then
      Usage;
    Check(Client.RemovePrinter(ParamStr(2)), 'remove');
    WriteLn('printer ', ParamStr(2), ' removed');
  end
  else if Command = 'info' then
  begin
    Check(Client.PrinterAttributes(ParamStr(2), Text), 'info');
    Write(Text);
  end
  else if Command = 'wait' then
  begin
    if ParamCount < 2 then
      Usage;
    WaitFor(StrToIntDef(ParamStr(2), 0), StrToIntDef(ParamStr(3), 300));
  end
  else if (Command = '-h') or (Command = '--help') then
    Usage
  else
    PrintFiles;
  Client.Free;
end.
