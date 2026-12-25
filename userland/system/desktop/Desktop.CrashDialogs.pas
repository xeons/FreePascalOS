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
  The crash dialog: when a program on the desktop ends because it went
  wrong, the desktop says so ("Notepad has stopped working", with its
  icon and why in one sentence) and offers to close, restart it with
  its arguments, copy the details or save them as a report; a Details
  section shows the exception, the back trace (routines, module
  offsets, source lines where there is debug information), the
  registers, the modules and the program's last log lines.

  The desktop reads every crash record (Sys.CrashReports; the kernel
  makes them, docs/architecture/diagnostics.md, "Crash records") and
  decides who hears of it:

    a program with windows, or one the desktop started   the dialog
    a system service (the service manager's child)       a quieter
                                                         notification
    a driver host, a command line program, another       nothing: the log
    user's program                                       and /var/crash
                                                         keep it

  Several crashes in a row go into the one dialog (a list to choose
  from); one that comes while a full-screen window has the keyboard (a
  game) becomes a notification instead, which opens the dialog when
  clicked, so nothing jumps in front of the game. A program that has
  crashed three times in a few minutes, or again soon after the dialog
  restarted it, "keeps stopping": Close is then the default and Restart
  asks to be pressed on purpose ("Restart anyway"). The Control Panel's
  Problem Reports page turns the dialog off (Desktop/CrashDialogs), so
  crashes are only recorded.

  A program the user ended because it stopped responding
  (Desktop.EndTask) gets a record too (ReportEndedProgram), but no
  dialog: the user chose it.
}
unit Desktop.CrashDialogs;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.WindowList;

const
  CrashDialogsSetting = 'Desktop/CrashDialogs';

{ Starts hearing of crashes (the shell, once). }
procedure StartCrashMonitor(WindowList: TWindowList);
procedure StopCrashMonitor;
{ Writes the record of a program the user is about to end because it
  stopped responding (Desktop.EndTask). }
procedure ReportEndedProgram(ProcessId: QWord; const Title: string);

implementation

uses
  SysUtils,
  Classes,
  Contnrs,
  Abi.SystemCalls,
  Drawing.Rectangles,
  Drawing.Canvas,
  Sys.CrashReports,
  Sys.Files,
  Sys.Processes,
  Sys.Objects,
  Sys.Time,
  Sys.LogRecords,
  Logging.Client,
  Logging.Filters,
  Util.Commands,
  Configuration.Settings,
  Configuration.Locations,
  Windowing.Protocol,
  Windowing.Fonts,
  Windowing.Windows,
  Windowing.HandleWatches,
  Windowing.Notifications,
  Controls.Base,
  Controls.ControlLooks,
  Controls.Window,
  Controls.Dialogs,
  Controls.Labels,
  Controls.Buttons,
  Controls.ComboBox,
  Controls.TabControl,
  Controls.TextView,
  Controls.DisclosureButton,
  Controls.IconTheme,
  Controls.Clipboard,
  Controls.FileDialog,
  Controls.MessageBoxes,
  Desktop.Programs,
  Desktop.Report;

const
  DialogWidth = 580;
  CollapsedHeight = 136;
  DetailsHeight = 300;
  IconSize = 48;
  Margin = 16;
  ButtonHeight = 26;
  { A program crashing this often "keeps stopping". }
  RepeatedCrashCount = 3;
  RepeatedCrashWindow = 5 * 60 * 1000;
  { Crashing this soon after the dialog restarted it does too. }
  CrashAfterRestartWindow = 60 * 1000;
  { The program's log lines a report shows. }
  LogLineCount = 20;
  { Notification codes: the service notice's, then one per crash shown
    as a notification. }
  ServiceNotificationCode = $C0000;
  FirstCrashNotificationCode = $C0001;
  DefaultProgramIcon = 'app-generic';
  ServiceManagerName = 'servicemanager';
  DriverHostName = 'driverhost';

type
  { A crash the dialog shows, with how the desktop names it. }
  TShownCrash = class
  public
    Report: TCrashReport;
    DisplayName: string;
    IconName: string;
    KeepsStopping: Boolean;
    StoppedCount: LongInt;
    { Its notification's, while it waits for a click. }
    NotificationCode: LongWord;
    { Source lines and log lines were looked up. }
    Completed: Boolean;
    destructor Destroy; override;
  end;

  TCrashMonitor = class;

  TCrashDialog = class(TDialog)
  private
    FMonitor: TCrashMonitor;
    FCrashes: TObjectList;
    FShown: TShownCrash;
    FIcon: TControl;
    FHeading: TLabel;
    FReason: TLabel;
    FNote: TLabel;
    FChooser: TComboBox;
    FDetailsToggle: TDisclosureButton;
    FSaveButton: TButton;
    FCopyButton: TButton;
    FRestartButton: TButton;
    FCloseButton: TButton;
    FTabs: TTabControl;
    FViews: array[0..4] of TTextView;
    procedure PaintIcon(Sender: TControl; var Canvas: TCanvas);
    procedure ChooserChanged(Sender: TControl);
    procedure DetailsToggled(Sender: TControl);
    procedure SaveClicked(Sender: TControl);
    procedure CopyClicked(Sender: TControl);
    procedure RestartClicked(Sender: TControl);
    procedure CloseClicked(Sender: TControl);
    procedure ShowCrash(Crash: TShownCrash);
    procedure FillDetails;
    procedure LayOutControls;
    procedure TellPlaces;
  public
    constructor CreateCrashDialog(Monitor: TCrashMonitor);
    destructor Destroy; override;
    { Adds a crash (the dialog owns it) and shows it. }
    procedure AddCrash(Crash: TShownCrash);
  end;

  TProgramHistory = record
    Path: string;
    Times: array of QWord;
    RestartedAt: QWord;
  end;

  TCrashMonitor = class
  private
    FFeed: Int64;
    FWindowList: TWindowList;
    FDialog: TCrashDialog;
    FRetired: TCrashDialog;
    FHistory: array of TProgramHistory;
    { Crashes shown as notifications while a full-screen window had the
      keyboard, waiting for a click. }
    FWaiting: TObjectList;
    FNextNotificationCode: LongWord;
    FPreviousAnswered: TNotificationAnsweredEvent;
    procedure FeedReady(Handle: Int64);
    procedure Consider(const Text: string);
    procedure NotificationAnswered(Code: LongWord; Answer: LongWord);
    function HistoryIndex(const Path: string): LongInt;
    procedure NoteCrash(Crash: TShownCrash);
    procedure Name(Crash: TShownCrash);
    procedure ShowInDialog(Crash: TShownCrash);
    procedure DialogClosed(Dialog: TDialog);
  public
    constructor Create(WindowList: TWindowList);
    destructor Destroy; override;
    procedure Restart(Crash: TShownCrash);
  end;

var
  Monitor: TCrashMonitor = nil;

destructor TShownCrash.Destroy;
begin
  Report.Free;
  inherited Destroy;
end;

{ --- Words and lookups --------------------------------------------------- }

function DialogsWanted: Boolean;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result := Store.ReadBoolean(CrashDialogsSetting, True);
  finally
    Store.Free;
  end;
end;

{ The program's last log lines, from the log service (nothing if it
  does not answer). }
procedure FetchLogLines(Report: TCrashReport);
var
  Client: TLogClient;
  Filter: TLogFilter;
  Count, First: LongWord;
  Records: TLogRecords;
  Index: LongInt;
begin
  Client := TLogClient.Create;
  try
    Filter := EmptyFilter;
    Filter.HasProcessId := True;
    Filter.ProcessId := Report.ProcessId;
    if Client.Query(Filter, Count) <> ErrorNone then
      Exit;
    First := 0;
    if Count > LogLineCount then
      First := Count - LogLineCount;
    if (Count = 0) or (Client.Fetch(First, Count - First, Records) <> ErrorNone) then
      Exit;
    for Index := 0 to High(Records) do
      Report.LogLines.Add(Records[Index].Source + ': ' + Records[Index].Message);
  finally
    Client.Free;
  end;
end;

procedure CompleteCrash(Crash: TShownCrash);
begin
  if Crash.Completed then
    Exit;
  Crash.Completed := True;
  Crash.Report.FindSourceLines;
  FetchLogLines(Crash.Report);
end;

procedure ReportEndedProgram(ProcessId: QWord; const Title: string);
var
  Error: LongInt;
begin
  Error := SubmitCrashReport(ProcessId, CrashKindNotResponding, ['Window: ' + Title,
    'Message: it stopped responding and the user ended it']);
  if Error <> ErrorNone then
    Say(Format('crash: no record of not responding process %d (%d)', [ProcessId, Error]));
end;

{ --- The dialog --------------------------------------------------------- }

constructor TCrashDialog.CreateCrashDialog(Monitor: TCrashMonitor);
const
  TabCaptions: array[0..4] of string = ('Exception', 'Back trace', 'Registers', 'Modules', 'Log');
var
  Index: LongInt;
  Font: TControlFont;
  Page: TControl;
begin
  inherited CreateDialog('Problem report', DialogWidth, CollapsedHeight);
  FMonitor := Monitor;
  FCrashes := TObjectList.Create(True);
  IconName := 'dialog-error';
  FIcon := TControl.Create(Root);
  FIcon.SetBounds(Margin, Margin, IconSize, IconSize);
  FIcon.OnPaint := @PaintIcon;
  FHeading := TLabel.Create(Root);
  Font := FHeading.OwnFont;
  Font.Bold := True;
  Font.PointTenths := 120;
  FHeading.OwnFont := Font;
  FHeading.WordWrap := True;
  FReason := TLabel.Create(Root);
  FReason.WordWrap := True;
  FNote := TLabel.Create(Root);
  FNote.WordWrap := True;
  FChooser := TComboBox.Create(Root);
  FChooser.OnChange := @ChooserChanged;
  FChooser.Hint := 'The programs that stopped, the latest first';
  FDetailsToggle := TDisclosureButton.Create(Root);
  FDetailsToggle.CollapsedText := 'Details';
  FDetailsToggle.ExpandedText := 'Hide details';
  FDetailsToggle.OnChange := @DetailsToggled;
  FSaveButton := TButton.Create(Root);
  FSaveButton.Text := '&Save report...';
  FSaveButton.Hint := 'Save everything known about the crash as a text file to send with a bug report';
  FSaveButton.OnClick := @SaveClicked;
  FCopyButton := TButton.Create(Root);
  FCopyButton.Text := 'C&opy details';
  FCopyButton.OnClick := @CopyClicked;
  FRestartButton := TButton.Create(Root);
  FRestartButton.Text := '&Restart';
  FRestartButton.OnClick := @RestartClicked;
  FCloseButton := TButton.Create(Root);
  FCloseButton.Text := '&Close';
  FCloseButton.OnClick := @CloseClicked;
  CancelControl := FCloseButton;
  FTabs := TTabControl.Create(Root);
  FTabs.Visible := False;
  for Index := 0 to High(TabCaptions) do
  begin
    Page := FTabs.AddPage(TabCaptions[Index]);
    FViews[Index] := TTextView.Create(Page);
    FViews[Index].Align := AlignClient;
    FViews[Index].SetFont(FontFamilyMono, 90, False);
  end;
  LayOutControls;
end;

destructor TCrashDialog.Destroy;
begin
  FCrashes.Free;
  inherited Destroy;
end;

procedure TCrashDialog.PaintIcon(Sender: TControl; var Canvas: TCanvas);
var
  Box: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(Sender.PixelBounds), RectangleHeight(Sender.PixelBounds));
  if (FShown <> nil) and DrawThemeIcon(Canvas, FShown.IconName, Box) then
    Exit;
  DrawThemeIcon(Canvas, 'dialog-error', Box);
end;

procedure TCrashDialog.LayOutControls;
var
  Left, Top, Width, ButtonTop, ButtonLeft: LongInt;
  Height: LongInt;
begin
  Left := Margin + IconSize + 14;
  Width := DialogWidth - Left - Margin;
  Top := Margin;
  FHeading.SetBounds(Left, Top, Width, 22);
  Top := Top + 26;
  FReason.SetBounds(Left, Top, Width, 36);
  Top := Top + 38;
  FNote.Visible := FNote.Text <> '';
  if FNote.Visible then
  begin
    FNote.SetBounds(Left, Top, Width, 18);
    Top := Top + 20;
  end;
  FChooser.Visible := FCrashes.Count > 1;
  if FChooser.Visible then
  begin
    FChooser.SetBounds(Left, Top, Width, 24);
    Top := Top + 30;
  end;
  ButtonTop := Top + 8;
  if ButtonTop < CollapsedHeight - Margin - ButtonHeight then
    ButtonTop := CollapsedHeight - Margin - ButtonHeight;
  FDetailsToggle.SetBounds(Margin, ButtonTop, 120, ButtonHeight);
  ButtonLeft := DialogWidth - Margin - 80;
  FCloseButton.SetBounds(ButtonLeft, ButtonTop, 80, ButtonHeight);
  ButtonLeft := ButtonLeft - 6 - 120;
  FRestartButton.SetBounds(ButtonLeft, ButtonTop, 120, ButtonHeight);
  ButtonLeft := ButtonLeft - 6 - 96;
  FCopyButton.SetBounds(ButtonLeft, ButtonTop, 96, ButtonHeight);
  ButtonLeft := ButtonLeft - 6 - 104;
  FSaveButton.SetBounds(ButtonLeft, ButtonTop, 104, ButtonHeight);
  Height := ButtonTop + ButtonHeight + Margin;
  FTabs.Visible := FDetailsToggle.Expanded;
  if FTabs.Visible then
  begin
    FTabs.SetBounds(Margin, Height, DialogWidth - 2 * Margin, DetailsHeight - Margin);
    Height := Height + DetailsHeight;
  end;
  if (ClientWidth <> DialogWidth) or (ClientHeight <> Height) then
    SetClientSize(DialogWidth, Height);
end;

procedure TCrashDialog.TellPlaces;
begin
  SayPlace('crash-close', Self, FCloseButton.PixelBounds.Left + RectangleWidth(FCloseButton.PixelBounds) div 2,
    FCloseButton.PixelBounds.Top + RectangleHeight(FCloseButton.PixelBounds) div 2);
  SayPlace('crash-restart', Self, FRestartButton.PixelBounds.Left + RectangleWidth(FRestartButton.PixelBounds) div 2,
    FRestartButton.PixelBounds.Top + RectangleHeight(FRestartButton.PixelBounds) div 2);
  SayPlace('crash-copy', Self, FCopyButton.PixelBounds.Left + RectangleWidth(FCopyButton.PixelBounds) div 2,
    FCopyButton.PixelBounds.Top + RectangleHeight(FCopyButton.PixelBounds) div 2);
  SayPlace('crash-save', Self, FSaveButton.PixelBounds.Left + RectangleWidth(FSaveButton.PixelBounds) div 2,
    FSaveButton.PixelBounds.Top + RectangleHeight(FSaveButton.PixelBounds) div 2);
  SayPlace('crash-details', Self, FDetailsToggle.PixelBounds.Left + RectangleWidth(FDetailsToggle.PixelBounds) div 2,
    FDetailsToggle.PixelBounds.Top + RectangleHeight(FDetailsToggle.PixelBounds) div 2);
end;

procedure TCrashDialog.FillDetails;
var
  Report: TCrashReport;
  LogText, Names: string;
  Index: LongInt;
begin
  if FShown = nil then
    Exit;
  CompleteCrash(FShown);
  Report := FShown.Report;
  FViews[0].SetAllText(ExceptionText(Report));
  FViews[1].SetAllText(BackTraceText(Report));
  FViews[2].SetAllText(RegistersText(Report));
  FViews[3].SetAllText(ModulesText(Report));
  LogText := TrimRight(Report.LogLines.Text);
  if LogText = '' then
    LogText := '(the log has nothing from it)';
  FViews[4].SetAllText(LogText);
  { The routines named, for the tests (scripts/test-crash-dialog.py). }
  Names := '';
  for Index := 0 to Report.FrameCount - 1 do
    if Report.Frames[Index].Symbol <> '' then
      Names := Names + ' ' + Report.Frames[Index].Symbol;
  SayInfo(Format('crash-backtrace %d frames:%s', [Report.FrameCount, Names]));
end;

procedure TCrashDialog.ShowCrash(Crash: TShownCrash);
var
  Restartable: Boolean;
begin
  FShown := Crash;
  if Crash.KeepsStopping then
  begin
    FHeading.Text := Crash.DisplayName + ' keeps stopping';
    FNote.Text := Format('It has stopped %d times in the last few minutes.', [Crash.StoppedCount]);
  end
  else
  begin
    FHeading.Text := Crash.DisplayName + ' has stopped working';
    FNote.Text := '';
  end;
  FReason.Text := ReasonText(Crash.Report);
  Title := Crash.DisplayName;
  Restartable := (Crash.Report.ProgramPath <> '') and not Crash.Report.Restricted;
  FRestartButton.Enabled := Restartable;
  if Crash.KeepsStopping then
  begin
    FRestartButton.Text := '&Restart anyway';
    FCloseButton.IsDefault := True;
    FRestartButton.IsDefault := False;
    DefaultControl := FCloseButton;
  end
  else
  begin
    FRestartButton.Text := '&Restart';
    FRestartButton.IsDefault := Restartable;
    FCloseButton.IsDefault := not Restartable;
    if Restartable then
      DefaultControl := FRestartButton
    else
      DefaultControl := FCloseButton;
  end;
  FIcon.Invalidate;
  LayOutControls;
  if FDetailsToggle.Expanded then
    FillDetails;
  SayInfo(Format('crash-dialog %s pid %d: %s', [Crash.DisplayName, Crash.Report.ProcessId, FHeading.Text]));
  SayInfo('crash-reason ' + FReason.Text);
  TellPlaces;
end;

procedure TCrashDialog.AddCrash(Crash: TShownCrash);
var
  Index: LongInt;
  Item: TShownCrash;
begin
  FCrashes.Insert(0, Crash);
  FChooser.Items.Clear;
  for Index := 0 to FCrashes.Count - 1 do
  begin
    Item := TShownCrash(FCrashes[Index]);
    FChooser.Items.Add(Format('%s (process %d)', [Item.DisplayName, Item.Report.ProcessId]));
  end;
  FChooser.ItemIndex := 0;
  ShowCrash(Crash);
end;

procedure TCrashDialog.ChooserChanged(Sender: TControl);
begin
  if (FChooser.ItemIndex >= 0) and (FChooser.ItemIndex < FCrashes.Count) then
    ShowCrash(TShownCrash(FCrashes[FChooser.ItemIndex]));
end;

procedure TCrashDialog.DetailsToggled(Sender: TControl);
begin
  if FDetailsToggle.Expanded then
    FillDetails;
  LayOutControls;
  Say('crash-details ' + BoolToStr(FDetailsToggle.Expanded, 'shown', 'hidden'));
  TellPlaces;
end;

procedure TCrashDialog.SaveClicked(Sender: TControl);
var
  Path, Text, Folder: string;
  Stream: TFileStream;
begin
  if FShown = nil then
    Exit;
  CompleteCrash(FShown);
  Folder := IncludeTrailingPathDelimiter(GetUserDir) + 'Documents';
  if not DirectoryExists(Folder) then
    Folder := GetUserDir;
  if not ChooseFileToSave('Save problem report', Folder, '*.txt', Path,
     CrashReportFileName(FShown.Report, FShown.DisplayName)) then
    Exit;
  Text := FormatCrashReport(FShown.Report, FShown.DisplayName);
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      Stream.WriteBuffer(Text[1], Length(Text));
    finally
      Stream.Free;
    end;
  except
    on Problem: Exception do
    begin
      ShowMessageBox('Save problem report', 'The report could not be saved: ' + Problem.Message, MessageOk,
        SignError, Self);
      Exit;
    end;
  end;
  SayInfo('crash-saved ' + Path);
end;

procedure TCrashDialog.CopyClicked(Sender: TControl);
begin
  if FShown = nil then
    Exit;
  CompleteCrash(FShown);
  SetClipboardText(FormatCrashReport(FShown.Report, FShown.DisplayName));
  Say('crash-copied');
end;

procedure TCrashDialog.RestartClicked(Sender: TControl);
var
  Crash: TShownCrash;
begin
  if FShown = nil then
    Exit;
  Crash := FShown;
  FMonitor.Restart(Crash);
  { What is restarted leaves the list; the dialog goes with the last. }
  FShown := nil;
  FCrashes.Remove(Crash);
  if FCrashes.Count = 0 then
    EndModal(ResultOk)
  else
    AddCrash(TShownCrash(FCrashes.Extract(FCrashes[0])));
end;

procedure TCrashDialog.CloseClicked(Sender: TControl);
begin
  EndModal(ResultCancel);
end;

{ --- The monitor --------------------------------------------------------- }

constructor TCrashMonitor.Create(WindowList: TWindowList);
begin
  inherited Create;
  FWindowList := WindowList;
  FWaiting := TObjectList.Create(True);
  FNextNotificationCode := FirstCrashNotificationCode;
  FFeed := OpenCrashFeed;
  if FFeed < 0 then
    Say(Format('crash: /dev/crashes cannot be opened (%d)', [FFeed]))
  else if not WatchHandle(FFeed, @FeedReady) then
    Say('crash: too many handles watched');
  FPreviousAnswered := OnNotificationAnswered;
  OnNotificationAnswered := @NotificationAnswered;
end;

destructor TCrashMonitor.Destroy;
begin
  OnNotificationAnswered := FPreviousAnswered;
  if FFeed >= 0 then
  begin
    StopWatchingHandle(FFeed);
    CloseHandle(FFeed);
  end;
  FDialog.Free;
  FRetired.Free;
  FWaiting.Free;
  inherited Destroy;
end;

procedure TCrashMonitor.FeedReady(Handle: Int64);
var
  Text: string;
begin
  while ReadCrashRecord(Handle, Text) do
    Consider(Text);
end;

function TCrashMonitor.HistoryIndex(const Path: string): LongInt;
var
  Entry: TProgramHistory;
begin
  for Result := 0 to High(FHistory) do
    if FHistory[Result].Path = Path then
      Exit;
  Entry.Path := Path;
  Entry.Times := nil;
  Entry.RestartedAt := 0;
  Insert(Entry, FHistory, Length(FHistory));
  Result := High(FHistory);
end;

procedure TCrashMonitor.NoteCrash(Crash: TShownCrash);
var
  Index, Kept: LongInt;
  Now: QWord;
  Times: array of QWord;
begin
  Index := HistoryIndex(Crash.Report.ProgramPath);
  Now := UptimeMilliseconds;
  Times := nil;
  for Kept := 0 to High(FHistory[Index].Times) do
    if Now - FHistory[Index].Times[Kept] < RepeatedCrashWindow then
      Insert(FHistory[Index].Times[Kept], Times, Length(Times));
  Insert(Now, Times, Length(Times));
  FHistory[Index].Times := Times;
  Crash.StoppedCount := Length(Times);
  Crash.KeepsStopping := (Length(Times) >= RepeatedCrashCount) or
    ((FHistory[Index].RestartedAt <> 0) and (Now - FHistory[Index].RestartedAt < CrashAfterRestartWindow));
  if Crash.KeepsStopping and (Crash.StoppedCount < 2) then
    Crash.StoppedCount := 2;
end;

{ The name and icon the desktop gives the program: its entry among the
  installed programs, else its own name. }
procedure TCrashMonitor.Name(Crash: TShownCrash);
var
  Index: LongInt;
  Path, Command: string;
begin
  Path := Crash.Report.ProgramPath;
  Command := Crash.Report.ProgramName;
  for Index := 0 to DesktopProgramCount - 1 do
    if ((Path <> '') and (DesktopPrograms[Index].Path = Path)) or (DesktopPrograms[Index].Command = Command) then
    begin
      Crash.DisplayName := DesktopPrograms[Index].Caption;
      Crash.IconName := DesktopPrograms[Index].IconName;
      Exit;
    end;
  Crash.DisplayName := ReadableProgramName(Command);
  Crash.IconName := DefaultProgramIcon;
end;

procedure TCrashMonitor.Consider(const Text: string);
var
  Report: TCrashReport;
  Crash: TShownCrash;
  Title, ProgramName: string;
  HadWindow, StartedHere: Boolean;
begin
  Report := TCrashReport.Create;
  if not Report.Parse(Text) or (Report.ProcessId = QWord(CurrentProcessId)) then
  begin
    Report.Free;
    Exit;
  end;
  SayInfo(Format('crash: %s (%d) %s', [Report.ProgramName, Report.ProcessId, Report.Kind]));
  { Nobody sees a driver host: the log and /var/crash keep it. }
  if (Report.ProgramName = DriverHostName) or (Report.ParentName = 'driverservice') then
  begin
    Say(Format('crash: driver host %d, recorded only', [Report.ProcessId]));
    Report.Free;
    Exit;
  end;
  { A system service: a quieter word. }
  if Report.ParentName = ServiceManagerName then
  begin
    SayInfo('crash-notification service ' + Report.ProgramName);
    ShowNotification(ServiceNotificationCode, NotificationPictureWarning, 'A system service stopped',
      Format('%s stopped working: %s The system may start it again.', [Report.ProgramName, ReasonText(Report)]));
    Report.Free;
    Exit;
  end;
  HadWindow := FWindowList.ProcessHadWindow(Report.ProcessId, Title, ProgramName);
  StartedHere := QWord(Report.NumberValue('ParentProcessId')) = QWord(CurrentProcessId);
  if Report.Restricted or not (HadWindow or StartedHere) then
  begin
    Say(Format('crash: %s (%d) is no desktop program: no dialog', [Report.ProgramName, Report.ProcessId]));
    Report.Free;
    Exit;
  end;
  { The user chose to end it. }
  if Report.Kind = CrashKindNotResponding then
  begin
    Report.Free;
    Exit;
  end;
  Crash := TShownCrash.Create;
  Crash.Report := Report;
  Name(Crash);
  NoteCrash(Crash);
  if not DialogsWanted then
  begin
    SayInfo(Format('crash: %s, dialogs are off: recorded only', [Crash.DisplayName]));
    Crash.Free;
    Exit;
  end;
  { A game or a film has the screen: nothing in front of it. }
  if FWindowList.FullScreenIsActive then
  begin
    Crash.NotificationCode := FNextNotificationCode;
    Inc(FNextNotificationCode);
    FWaiting.Add(Crash);
    SayInfo('crash-notification ' + Crash.DisplayName);
    ShowNotification(Crash.NotificationCode, NotificationPictureWarning,
      Crash.DisplayName + ' has stopped working', ReasonText(Crash.Report) + ' Click for details.');
    Exit;
  end;
  ShowInDialog(Crash);
end;

procedure TCrashMonitor.NotificationAnswered(Code: LongWord; Answer: LongWord);
var
  Index: LongInt;
begin
  for Index := 0 to FWaiting.Count - 1 do
    if TShownCrash(FWaiting[Index]).NotificationCode = Code then
    begin
      { Dismissed, it stays recorded (the log, /var/crash) only. }
      if Answer = NotificationAnswerClicked then
        ShowInDialog(TShownCrash(FWaiting.Extract(FWaiting[Index])))
      else
        FWaiting.Delete(Index);
      Exit;
    end;
  if Code = ServiceNotificationCode then
    Exit;
  if Assigned(FPreviousAnswered) then
    FPreviousAnswered(Code, Answer);
end;

procedure TCrashMonitor.ShowInDialog(Crash: TShownCrash);
begin
  if FDialog = nil then
  begin
    FDialog := TCrashDialog.CreateCrashDialog(Self);
    FDialog.OnClosed := @DialogClosed;
    FDialog.AddCrash(Crash);
    FDialog.ShowModeless;
  end
  else
  begin
    FDialog.AddCrash(Crash);
    { Its window comes forward, but says so rather than taking the keys
      from what the user is typing in. }
    FDialog.Show;
  end;
end;

procedure TCrashMonitor.DialogClosed(Dialog: TDialog);
begin
  if Dialog <> FDialog then
    Exit;
  Say('crash-dialog closed');
  { This runs inside the dialog's own event: it is freed later. }
  FRetired.Free;
  FRetired := FDialog;
  FDialog := nil;
end;

procedure TCrashMonitor.Restart(Crash: TShownCrash);
var
  Arguments: TStringArray;
  Vector: TTextVector;
  Options: TProcessOptions;
  Process: Int64;
  Folder, ProgramPath: string;
begin
  ProgramPath := Crash.Report.ProgramPath;
  Arguments := Crash.Report.Arguments;
  if Length(Arguments) = 0 then
    Arguments := [ProgramPath];
  Vector := TextVector(Arguments);
  DefaultProcessOptions(Options);
  Options.GroupId := GroupNew;
  Folder := Crash.Report.WorkingDirectory;
  if (Folder <> '') and IsDirectory(PChar(Folder)) then
    Options.WorkingDirectory := PChar(Folder);
  Process := StartProgram(PChar(ProgramPath), @Vector[0], Options);
  if Process < 0 then
  begin
    ShowMessageBox('Restart', Crash.DisplayName + ' could not be started again.', MessageOk, SignError);
    Exit;
  end;
  FHistory[HistoryIndex(ProgramPath)].RestartedAt := UptimeMilliseconds;
  SayInfo(Format('crash-restart %s pid %d: %s', [Crash.DisplayName, ProcessIdOf(Process), Crash.Report.CommandLine]));
  CloseHandle(Process);
end;

procedure StartCrashMonitor(WindowList: TWindowList);
begin
  if Monitor = nil then
    Monitor := TCrashMonitor.Create(WindowList);
end;

procedure StopCrashMonitor;
begin
  FreeAndNil(Monitor);
end;

end.
