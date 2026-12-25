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
  The Problem Reports page: whether the desktop shows a dialog when a
  program stops working (Desktop/CrashDialogs, on at first; off, the
  crashes are only recorded), and the reports kept of the crashes the
  user may read (the log service's /var/crash, the newest first: a
  user's own programs; root sees every one). Choosing one shows the
  whole report, as the crash dialog's Save report writes it.
}
unit ControlPanel.ProblemReportsPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Toggles,
  Controls.ListBox,
  Controls.TextView,
  ControlPanel.Pages;

type
  TProblemReportsPage = class(TSettingsPage)
  private
    FShowDialogs: TCheckBox;
    FReports: TListBox;
    FReport: TTextView;
    FEmpty: TLabel;
    FFiles: TStringList;
    procedure ReportChosen(Sender: TControl);
    procedure ListReports;
  protected
    procedure LoadSettings; override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    destructor Destroy; override;
    function PageName: string; override;
    function SettingsGroups: TStringArray; override;
    function Apply: Boolean; override;
    procedure Shown; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  Windowing.Fonts,
  Configuration.Settings,
  Configuration.Locations,
  Controls.MessageBoxes,
  Sys.CrashReports,
  ControlPanel.Report;

const
  CrashDirectory = '/var/crash';
  CrashDialogsSetting = 'Desktop/CrashDialogs';
  OnOff: array[Boolean] of string = ('off', 'on');

function ReadReport(const Path: string; Report: TCrashReport): Boolean;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
    except
      Exit(False);
    end;
    Result := Report.Parse(Lines.Text);
  finally
    Lines.Free;
  end;
end;

constructor TProblemReportsPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Caption: TLabel;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  FFiles := TStringList.Create;
  FShowDialogs := TCheckBox.Create(Self);
  FShowDialogs.Text := '&Show a dialog when a program stops working';
  FShowDialogs.SetBounds(PageMargin, 30, PageWidth - 2 * PageMargin, 20);
  FShowDialogs.Anchors := StretchAcross;
  FShowDialogs.OnChange := @ControlChanged;
  Caption := TLabel.Create(Self);
  Caption.Text := 'Off, crashes are only recorded here and in the log.';
  Caption.SetBounds(PageMargin + 24, 52, PageWidth - 2 * PageMargin - 24, 18);
  Caption.Anchors := StretchAcross;
  Caption := TLabel.Create(Self);
  Caption.Text := '&Reports of programs that stopped:';
  Caption.SetBounds(PageMargin, 82, PageWidth - 2 * PageMargin, 18);
  Caption.Anchors := StretchAcross;
  FReports := TListBox.Create(Self);
  FReports.SetBounds(PageMargin, 102, PageWidth - 2 * PageMargin, 96);
  FReports.Anchors := StretchAcross;
  FReports.OnChange := @ReportChosen;
  FReports.Hint := 'The newest first';
  FEmpty := TLabel.Create(Self);
  FEmpty.Text := 'No program has stopped working.';
  FEmpty.SetBounds(PageMargin + 8, 110, PageWidth - 2 * PageMargin - 16, 18);
  FEmpty.Visible := False;
  FReport := TTextView.Create(Self);
  FReport.SetBounds(PageMargin, 206, PageWidth - 2 * PageMargin, PageHeight - 206 - PageMargin);
  FReport.Anchors := StretchBoth;
  FReport.SetFont(FontFamilyMono, 85, False);
  FReport.Hint := 'The report chosen';
end;

destructor TProblemReportsPage.Destroy;
begin
  FFiles.Free;
  inherited Destroy;
end;

function TProblemReportsPage.PageName: string;
begin
  Result := 'problems';
end;

function TProblemReportsPage.SettingsGroups: TStringArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := 'Desktop';
end;

procedure TProblemReportsPage.ListReports;
var
  Found: TSearchRec;
  Names: TStringList;
  Index: LongInt;
  Report: TCrashReport;
  Path: string;
begin
  FReports.Items.Clear;
  FFiles.Clear;
  Names := TStringList.Create;
  Report := TCrashReport.Create;
  try
    if FindFirst(CrashDirectory + '/*.crash', faAnyFile, Found) = 0 then
    begin
      repeat
        Names.Add(Found.Name);
      until FindNext(Found) <> 0;
      FindClose(Found);
    end;
    Names.Sort;
    { The names start with the record's number: the newest last. }
    for Index := Names.Count - 1 downto 0 do
    begin
      Path := CrashDirectory + '/' + Names[Index];
      if not ReadReport(Path, Report) then
        Continue;
      FFiles.Add(Path);
      FReports.Items.Add(Format('%s  %s - %s', [TimeText(Report.Time), ReadableProgramName(Report.ProgramName),
        ReasonText(Report)]));
    end;
  finally
    Report.Free;
    Names.Free;
  end;
  FEmpty.Visible := FFiles.Count = 0;
  FReport.SetAllText('');
  Say(Format('problem reports %d', [FFiles.Count]));
end;

procedure TProblemReportsPage.ReportChosen(Sender: TControl);
var
  Report: TCrashReport;
begin
  if (FReports.ItemIndex < 0) or (FReports.ItemIndex >= FFiles.Count) then
    Exit;
  Report := TCrashReport.Create;
  try
    if not ReadReport(FFiles[FReports.ItemIndex], Report) then
    begin
      FReport.SetAllText('The report cannot be read.');
      Exit;
    end;
    Report.FindSourceLines;
    FReport.SetAllText(FormatCrashReport(Report, ReadableProgramName(Report.ProgramName)));
  finally
    Report.Free;
  end;
end;

procedure TProblemReportsPage.LoadSettings;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    FShowDialogs.Checked := Store.ReadBoolean(CrashDialogsSetting, True);
  finally
    Store.Free;
  end;
end;

procedure TProblemReportsPage.Shown;
begin
  ListReports;
end;

function TProblemReportsPage.Apply: Boolean;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  Result := Store.HasScope(ScopeUser);
  if Result then
  begin
    Store.WriteBoolean(CrashDialogsSetting, FShowDialogs.Checked);
    Store.Flush;
  end;
  Store.Free;
  if not Result then
  begin
    ShowMessageBox('Problem Reports', 'There is no home folder to keep your settings in.', MessageOk, SignError, Window);
    Exit;
  end;
  Say('applied crash dialogs ' + OnOff[FShowDialogs.Checked]);
  inherited Apply;
end;

procedure TProblemReportsPage.TellPlaces;
begin
  SayControlPlace('problems-show-dialogs', Window, FShowDialogs);
  SayControlPlace('problems-list', Window, FReports);
end;

end.
