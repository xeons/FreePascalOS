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
  Printing in the browser. There are no printers on the system, so a
  print is saved as a PDF: File > Print... (Ctrl+P, and the page's
  window.print()) shows the print dialog (Browser.PrintDialog), the page
  prints itself to a PDF (TWebView.PrintToPdf, in its content process or
  in the browser) and a save dialog chooses where it goes. Print Preview
  (Browser.PrintPreview) asks for the same PDF and shows its pages.

  The settings are the session's, shared by the windows: Page Setup and
  the print dialog change them.

  What a view answers comes back here (PrintArrived) and goes to the one
  that asked; the dialogs that follow wait for the event that brought
  the answer to end (a content process's message, a script calling
  window.print()).
}
unit Browser.Printing;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Windowing.Windows,
  WebView.Control,
  WebView.PrintSettings;

type
  { A view's PDF (nil: nothing printed) and its document's pages. }
  TPrintReceiver = procedure(View: TWebView; const Pdf: TBytes; PageCount: Integer) of object;
  TDeferredCall = procedure of object;
  { Told when a view goes (its tab closed): a preview of it closes. }
  TPrintViewGoneEvent = procedure(View: TWebView) of object;

var
  { The session's print settings. }
  BrowserPrintSettings: TPrintSettings;

{ File > Print...: the print dialog, then the PDF saved. }
procedure PrintView(View: TWebView; Owner: TWindow);
{ The page called window.print(): the same, once its script is done. }
procedure PrintRequestedBy(View: TWebView; Owner: TWindow);
{ File > Page Setup... }
procedure ShowPageSetup(Owner: TWindow);
{ Asks View for its PDF with Settings; Receiver hears (once). }
procedure RequestPdf(View: TWebView; constref Settings: TPrintSettings; Receiver: TPrintReceiver);
{ Receiver's requests are forgotten (its window closed). }
procedure ForgetPdfRequests(Receiver: TObject);
{ What View answered (TWebView.OnPrinted). }
procedure PrintArrived(View: TWebView; const Pdf: TBytes; PageCount: Integer);
{ View is going: its requests are dropped (their jobs given up), jobs
  waiting to ask for its PDF forget it and the watchers hear. }
procedure PrintViewGone(View: TWebView);
procedure AddPrintViewWatcher(Handler: TPrintViewGoneEvent);
procedure RemovePrintViewWatcher(Handler: TPrintViewGoneEvent);
{ The save dialog for a PDF, then it is written; False if not saved. }
function SavePdfAs(Owner: TWindow; const Pdf: TBytes; const Title: string): Boolean;
{ Call runs from the event loop, after the event being handled. }
procedure RunSoon(Call: TDeferredCall);

implementation

uses
  Classes,
  Configuration.PaperSizes,
  Controls.Timers,
  Controls.FileDialog,
  Controls.MessageBoxes,
  Browser.Downloads,
  Browser.Output,
  Browser.PrintDialog;

type
  TPdfRequest = record
    View: TWebView;
    Receiver: TPrintReceiver;
  end;

  { A print on its way to a file: the dialog, the PDF, the save. }
  TPrintJob = class
  public
    View: TWebView;
    Owner: TWindow;
    Title: string;
    Pdf: TBytes;
    procedure AskSettings;
    procedure Printed(Sender: TWebView; const Data: TBytes; PageCount: Integer);
    procedure Save;
  end;

  TSoonRunner = class
  public
    Timer: TTimer;
    Calls: array of TDeferredCall;
    procedure Ticked(Sender: TTimer);
  end;

var
  Requests: array of TPdfRequest;
  Watchers: array of TPrintViewGoneEvent;
  { Jobs not finished yet (their view may go meanwhile). }
  LiveJobs: TList;
  Runner: TSoonRunner;
  { Jobs live until saved or given up (freed from the next job's start,
    never inside their own handlers). }
  FinishedJobs: TList;

procedure FreeFinishedJobs;
var
  Index: Integer;
begin
  for Index := 0 to FinishedJobs.Count - 1 do
    TObject(FinishedJobs[Index]).Free;
  FinishedJobs.Clear;
end;

procedure TSoonRunner.Ticked(Sender: TTimer);
var
  Pending: array of TDeferredCall;
  Index: Integer;
begin
  Timer.Stop;
  Pending := Calls;
  Calls := nil;
  for Index := 0 to High(Pending) do
    Pending[Index]();
end;

procedure RunSoon(Call: TDeferredCall);
begin
  if Runner = nil then
  begin
    Runner := TSoonRunner.Create;
    Runner.Timer := TTimer.Create;
    Runner.Timer.Stop;
    Runner.Timer.OnTimer := @Runner.Ticked;
  end;
  SetLength(Runner.Calls, Length(Runner.Calls) + 1);
  Runner.Calls[High(Runner.Calls)] := Call;
  Runner.Timer.Interval := 1;
  Runner.Timer.Start;
end;

procedure RequestPdf(View: TWebView; constref Settings: TPrintSettings; Receiver: TPrintReceiver);
begin
  SetLength(Requests, Length(Requests) + 1);
  Requests[High(Requests)].View := View;
  Requests[High(Requests)].Receiver := Receiver;
  Say('print requested ' + PaperName(Settings.Paper));
  { In the browser the answer comes at once, inside this call. }
  View.PrintToPdf(Settings);
end;

procedure ForgetPdfRequests(Receiver: TObject);
var
  Index: Integer;
begin
  for Index := High(Requests) downto 0 do
    if TMethod(Requests[Index].Receiver).Data = Pointer(Receiver) then
      Delete(Requests, Index, 1);
end;

procedure PrintArrived(View: TWebView; const Pdf: TBytes; PageCount: Integer);
var
  Index: Integer;
  Receiver: TPrintReceiver;
begin
  for Index := 0 to High(Requests) do
    if Requests[Index].View = View then
    begin
      Receiver := Requests[Index].Receiver;
      Delete(Requests, Index, 1);
      Say('print arrived ' + IntToStr(PageCount) + ' pages ' + IntToStr(Length(Pdf)) + ' bytes');
      Receiver(View, Pdf, PageCount);
      Exit;
    end;
end;

function SafeFileName(const Title: string): string;
var
  Index: Integer;
begin
  Result := Trim(Title);
  for Index := 1 to Length(Result) do
    if Result[Index] in ['/', '\', ':', '*', '?', '"', '<', '>', '|', #0..#31] then
      Result[Index] := '_';
  if Length(Result) > 80 then
    Result := Copy(Result, 1, 80);
  if Result = '' then
    Result := 'page';
  Result := Result + '.pdf';
end;

function SavePdfAs(Owner: TWindow; const Pdf: TBytes; const Title: string): Boolean;
var
  Path: string;
  Stream: TFileStream;
begin
  Result := False;
  if not ChooseFileToSave('Save as PDF', DownloadsFolder, '*.pdf', Path, SafeFileName(Title)) then
    Exit;
  if LowerCase(ExtractFileExt(Path)) <> '.pdf' then
    Path := Path + '.pdf';
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Length(Pdf) > 0 then
        Stream.WriteBuffer(Pdf[0], Length(Pdf));
    finally
      Stream.Free;
    end;
    Result := True;
    Say('print saved ' + Path);
  except
    on E: Exception do
      ShowMessageBox('Save as PDF', 'The PDF could not be saved to ' + Path + ': ' + E.Message, MessageOk, SignError,
        Owner);
  end;
end;

procedure FinishJob(Job: TPrintJob);
begin
  LiveJobs.Remove(Job);
  FinishedJobs.Add(Job);
end;

{ The settings kept for the session: the pages and copies are one
  print's. }
procedure KeepSessionSettings(constref Settings: TPrintSettings);
begin
  BrowserPrintSettings := Settings;
  BrowserPrintSettings.PageRanges := '';
  BrowserPrintSettings.FirstPage := 0;
  BrowserPrintSettings.LastPage := 0;
  BrowserPrintSettings.Copies := 1;
  BrowserPrintSettings.Collate := True;
  BrowserPrintSettings.BackToFront := False;
end;

procedure TPrintJob.AskSettings;
var
  Settings: TPrintSettings;
  Chosen: Boolean;
begin
  Settings := BrowserPrintSettings;
  Chosen := (View <> nil) and EditPrintSettings(Owner, Settings);
  { Apply keeps the choices even when the dialog is cancelled. }
  KeepSessionSettings(Settings);
  if Chosen and (View <> nil) then
    RequestPdf(View, Settings, @Printed)
  else
    FinishJob(Self);
end;

procedure TPrintJob.Printed(Sender: TWebView; const Data: TBytes; PageCount: Integer);
begin
  Pdf := Data;
  if Length(Pdf) = 0 then
  begin
    FinishJob(Self);
    ShowMessageBox('Print', 'This page could not be printed.', MessageOk, SignError, Owner);
    Exit;
  end;
  RunSoon(@Save);
end;

procedure TPrintJob.Save;
begin
  SavePdfAs(Owner, Pdf, Title);
  FinishJob(Self);
end;

function NewJob(View: TWebView; Owner: TWindow): TPrintJob;
begin
  FreeFinishedJobs;
  Result := TPrintJob.Create;
  Result.View := View;
  Result.Owner := Owner;
  Result.Title := View.Title;
  if Result.Title = '' then
    Result.Title := View.Url;
  LiveJobs.Add(Result);
end;

procedure PrintViewGone(View: TWebView);
var
  Index: Integer;
  Receiver: TObject;
  Pending: array of TPrintViewGoneEvent;
begin
  for Index := High(Requests) downto 0 do
    if Requests[Index].View = View then
    begin
      Receiver := TObject(TMethod(Requests[Index].Receiver).Data);
      Delete(Requests, Index, 1);
      if LiveJobs.IndexOf(Receiver) >= 0 then
        FinishJob(TPrintJob(Receiver));
    end;
  for Index := 0 to LiveJobs.Count - 1 do
    if TPrintJob(LiveJobs[Index]).View = View then
      TPrintJob(LiveJobs[Index]).View := nil;
  Pending := Copy(Watchers);
  for Index := 0 to High(Pending) do
    Pending[Index](View);
end;

procedure AddPrintViewWatcher(Handler: TPrintViewGoneEvent);
begin
  SetLength(Watchers, Length(Watchers) + 1);
  Watchers[High(Watchers)] := Handler;
end;

procedure RemovePrintViewWatcher(Handler: TPrintViewGoneEvent);
var
  Index: Integer;
begin
  for Index := High(Watchers) downto 0 do
    if (TMethod(Watchers[Index]).Code = TMethod(Handler).Code) and
      (TMethod(Watchers[Index]).Data = TMethod(Handler).Data) then
      Delete(Watchers, Index, 1);
end;

procedure PrintView(View: TWebView; Owner: TWindow);
begin
  NewJob(View, Owner).AskSettings;
end;

procedure PrintRequestedBy(View: TWebView; Owner: TWindow);
begin
  Say('print requested by the page');
  RunSoon(@NewJob(View, Owner).AskSettings);
end;

procedure ShowPageSetup(Owner: TWindow);
begin
  EditPageSetup(Owner, BrowserPrintSettings);
end;

initialization
  BrowserPrintSettings := DefaultPrintSettings;
  FinishedJobs := TList.Create;
  LiveJobs := TList.Create;
finalization
  FreeFinishedJobs;
  FinishedJobs.Free;
  LiveJobs.Free;
end.
