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
  The print service's printers and jobs, shared by the server (which
  takes requests) and each printer's worker (which talks to the
  printer), under PrintLock.

  A printer is a network one (ipp://host:port/path, added by hand,
  kept in /var/lib/print/printers) or a USB one (registered by the
  usb-printer driver over its channel, named from its device ID's
  model; it stays known while unplugged so a replug takes its name and
  its waiting jobs again). Its attributes are what Get-Printer-
  Attributes last answered.

  A job is spooled to /var/spool/print/<id> while it is received, then
  pending until the printer's worker takes it; it ends completed,
  canceled or aborted (Reason says why). A job interrupted by the
  printer going away goes back to pending, up to three attempts.
}
unit PrintService.Printers;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Ipp.Messages;

const
  SpoolDirectory = '/var/spool/print';
  PrinterListFile = '/var/lib/print/printers';
  MaximumJobBytes = 256 * 1024 * 1024;
  MaximumAttempts = 3;
  { Ended jobs kept for the queue's listing. }
  EndedJobsKept = 50;

  JobReceiving = 0;

type
  TPrinterKind = (PrinterNetwork, PrinterUsbIpp, PrinterUsbLegacy);

  TPrinterTaskKind = (TaskAttributes, TaskHttp);

  { Something a client asked of the printer that its worker answers on
    the client's channel. }
  TPrinterTask = record
    Kind: TPrinterTaskKind;
    Client: Int64;
    Method, Path, ContentType: string;
    Body: TBytes;
  end;

  TPrintJob = class
  public
    Id: LongInt;
    PrinterName, Title, Format, UserName: string;
    UserId: LongWord;
    Copies: LongInt;
    State: LongInt;
    Reason: string;
    Size: Int64;
    Attempts: LongInt;
    CancelAsked: Boolean;
    RemoteJobId: LongInt;
    Spool: TFileStream;
    { The channel it is received on (while JobReceiving). }
    Owner: Int64;
    function SpoolPath: string;
    function Ended: Boolean;
  end;

  TPrinter = class
  public
    Name, Uri, DeviceId, Location: string;
    { ipps: the fingerprint its certificate had the first time
      (Ipp.Transports), '' until then. }
    CertificatePin: string;
    Kind: TPrinterKind;
    { USB: the driver's channel (-1 while unplugged). }
    Channel: Int64;
    Attributes: TIppMessage;
    StateText: string;
    Tasks: array of TPrinterTask;
    Wake: Int64;
    Worker: TObject;
    Removed: Boolean;
    constructor Create;
    destructor Destroy; override;
    function IsUsb: Boolean;
    function Connected: Boolean;
    { The formats it takes ("" before its attributes are known). }
    function Formats: string;
    function KindText: string;
  end;

var
  PrintLock: TRTLCriticalSection;
  Printers: TList;
  Jobs: TList;
  NextJobId: LongInt = 1;

function FindPrinter(const Name: string): TPrinter;
function FindJob(Id: LongInt): TPrintJob;
{ The printer's next pending job (lowest id), nil if none. }
function NextPendingJob(Printer: TPrinter): TPrintJob;
{ A name for a printer of that model not yet taken: "lowercase-model",
  then "-2"... }
function NewPrinterName(const Model: string): string;
procedure SavePrinterList;
procedure LoadPrinterList;
{ Ended jobs past EndedJobsKept go (and their spool files). }
procedure TrimEndedJobs;
procedure WakePrinter(Printer: TPrinter);
function JobStateName(State: LongInt): string;

implementation

uses
  Sys.Objects;

function TPrintJob.SpoolPath: string;
begin
  Result := SpoolDirectory + '/' + IntToStr(Id);
end;

function TPrintJob.Ended: Boolean;
begin
  Result := State in [IppJobCanceled, IppJobAborted, IppJobCompleted];
end;

constructor TPrinter.Create;
begin
  inherited Create;
  Channel := -1;
  Wake := CreateEvent(False, False);
  StateText := 'idle';
end;

destructor TPrinter.Destroy;
begin
  Attributes.Free;
  if Wake >= 0 then
    CloseHandle(Wake);
  inherited Destroy;
end;

function TPrinter.IsUsb: Boolean;
begin
  Result := Kind <> PrinterNetwork;
end;

function TPrinter.Connected: Boolean;
begin
  Result := (Kind = PrinterNetwork) or (Channel >= 0);
end;

function TPrinter.Formats: string;
var
  Attribute: TIppAttribute;
begin
  Result := '';
  if Kind = PrinterUsbLegacy then
    Exit('raw');
  if Attributes = nil then
    Exit;
  Attribute := Attributes.Find('document-format-supported');
  if Attribute <> nil then
    Result := Attribute.Texts(',');
end;

function TPrinter.KindText: string;
begin
  case Kind of
    PrinterNetwork: Result := 'network';
    PrinterUsbIpp: Result := 'usb-ipp';
  else
    Result := 'usb-legacy';
  end;
end;

function FindPrinter(const Name: string): TPrinter;
var
  Index: LongInt;
begin
  for Index := 0 to Printers.Count - 1 do
  begin
    Result := TPrinter(Printers[Index]);
    if not Result.Removed and SameText(Result.Name, Name) then
      Exit;
  end;
  Result := nil;
end;

function FindJob(Id: LongInt): TPrintJob;
var
  Index: LongInt;
begin
  for Index := 0 to Jobs.Count - 1 do
  begin
    Result := TPrintJob(Jobs[Index]);
    if Result.Id = Id then
      Exit;
  end;
  Result := nil;
end;

function NextPendingJob(Printer: TPrinter): TPrintJob;
var
  Index: LongInt;
begin
  for Index := 0 to Jobs.Count - 1 do
  begin
    Result := TPrintJob(Jobs[Index]);
    if (Result.State = IppJobPending) and SameText(Result.PrinterName, Printer.Name) then
      Exit;
  end;
  Result := nil;
end;

function NewPrinterName(const Model: string): string;
var
  Base: string;
  Index, Number: LongInt;
begin
  Base := '';
  for Index := 1 to Length(Model) do
    case Model[Index] of
      'a'..'z', '0'..'9': Base := Base + Model[Index];
      'A'..'Z': Base := Base + Chr(Ord(Model[Index]) + 32);
      ' ', '-', '_', '.':
        if (Base <> '') and (Base[Length(Base)] <> '-') then
          Base := Base + '-';
    end;
  while (Base <> '') and (Base[Length(Base)] = '-') do
    Delete(Base, Length(Base), 1);
  if Base = '' then
    Base := 'usb-printer';
  Result := Base;
  Number := 2;
  while FindPrinter(Result) <> nil do
  begin
    Result := Base + '-' + IntToStr(Number);
    Inc(Number);
  end;
end;

procedure SavePrinterList;
var
  Lines: TStringList;
  Index: LongInt;
  Printer: TPrinter;
begin
  Lines := TStringList.Create;
  try
    Lines.Add('# The print service''s network printers: name<TAB>uri[<TAB>certificate pin].');
    for Index := 0 to Printers.Count - 1 do
    begin
      Printer := TPrinter(Printers[Index]);
      if not Printer.Removed and (Printer.Kind = PrinterNetwork) then
        if Printer.CertificatePin <> '' then
          Lines.Add(Printer.Name + #9 + Printer.Uri + #9 + Printer.CertificatePin)
        else
          Lines.Add(Printer.Name + #9 + Printer.Uri);
    end;
    ForceDirectories(ExtractFileDir(PrinterListFile));
    try
      Lines.SaveToFile(PrinterListFile);
    except
      on EStreamError do ;
    end;
  finally
    Lines.Free;
  end;
end;

procedure LoadPrinterList;
var
  Lines: TStringList;
  Index, Tab: LongInt;
  Printer: TPrinter;
begin
  if not FileExists(PrinterListFile) then
    Exit;
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(PrinterListFile);
    for Index := 0 to Lines.Count - 1 do
    begin
      Tab := Pos(#9, Lines[Index]);
      if (Lines[Index] = '') or (Lines[Index][1] = '#') or (Tab = 0) then
        Continue;
      if FindPrinter(Copy(Lines[Index], 1, Tab - 1)) <> nil then
        Continue;
      Printer := TPrinter.Create;
      Printer.Name := Copy(Lines[Index], 1, Tab - 1);
      Printer.Uri := Copy(Lines[Index], Tab + 1, MaxInt);
      Tab := Pos(#9, Printer.Uri);
      if Tab > 0 then
      begin
        Printer.CertificatePin := Copy(Printer.Uri, Tab + 1, MaxInt);
        Printer.Uri := Copy(Printer.Uri, 1, Tab - 1);
      end;
      Printer.Kind := PrinterNetwork;
      Printers.Add(Printer);
    end;
  finally
    Lines.Free;
  end;
end;

procedure TrimEndedJobs;
var
  Index, EndedCount: LongInt;
  Job: TPrintJob;
begin
  EndedCount := 0;
  for Index := Jobs.Count - 1 downto 0 do
  begin
    Job := TPrintJob(Jobs[Index]);
    if not Job.Ended then
      Continue;
    Inc(EndedCount);
    if EndedCount > EndedJobsKept then
    begin
      Jobs.Delete(Index);
      Job.Free;
    end;
  end;
end;

procedure WakePrinter(Printer: TPrinter);
begin
  if Printer.Wake >= 0 then
    SetEvent(Printer.Wake);
end;

function JobStateName(State: LongInt): string;
begin
  if State = JobReceiving then
    Result := 'receiving'
  else
    Result := IppJobStateText(State);
end;

initialization
  InitCriticalSection(PrintLock);
  Printers := TList.Create;
  Jobs := TList.Create;
end.
