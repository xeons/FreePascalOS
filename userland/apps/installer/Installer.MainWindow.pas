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
  The installer's window, a wizard: the steps listed at the left (the
  current one picked out with the accent), the page's title above it,
  and Back, Next (Install on the summary) and Cancel at the bottom.
  Each page reads the plan when it shows and writes it back on Next,
  which a page may refuse (a message box says why). The pages, in
  order: welcome and language, region and time zone, keyboard, network,
  disk, user, computer name, packages, summary, progress, finish.
  Cancel is refused while the installation runs. For a first boot
  (installer --first-boot) the same wizard without the disk and the
  packages sets the running system up (Installation.FirstBootSetup).
}
unit Installer.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  Controls.ListBox,
  Controls.Panels,
  Controls.FlowPanel,
  Installation.Plan,
  Installer.Pages,
  Installer.ProgressPage,
  Installer.FinishPage;

type
  TInstallerWindow = class(TControlWindow)
  private
    FPlan: TInstallationPlan;
    FSteps: TListBox;
    FHeading: TLabel;
    FPageArea: TPanel;
    FButtonRow: TFlowLayoutPanel;
    FBack: TButton;
    FNext: TButton;
    FCancel: TButton;
    FPages: array of TInstallerPage;
    FCurrent: LongInt;
    FSummaryIndex: LongInt;
    FProgress: TProgressPage;
    FFinish: TFinishPage;
    procedure BuildFrame;
    procedure BuildPages;
    procedure AddPage(Page: TInstallerPage);
    procedure ShowPage(Index: LongInt);
    procedure BackClicked(Sender: TControl);
    procedure NextClicked(Sender: TControl);
    procedure CancelClicked(Sender: TControl);
    procedure StepClicked(Sender: TControl);
    procedure InstallationFinished(Sender: TControl);
  protected
    procedure CloseRequested; override;
  public
    constructor Create(FirstBoot: Boolean);
    { "place" lines for the frame's buttons and the page's controls. }
    procedure TellPlaces;
  end;

implementation

uses
  SysUtils,
  Windowing.Windows,
  Controls.LayoutRules,
  Controls.FlowArrangement,
  Controls.MessageBoxes,
  Controls.Dialogs,
  Installation.FirstBootSetup,
  Installer.Output,
  Installer.LanguagePage,
  Installer.RegionPage,
  Installer.KeyboardPage,
  Installer.NetworkPage,
  Installer.DiskPage,
  Installer.UserPage,
  Installer.ComputerPage,
  Installer.PackagesPage,
  Installer.SummaryPage;

const
  ProgramName = 'Install FreePascalOS';
  FirstBootProgramName = 'Set Up FreePascalOS';
  WindowWidth = 880;
  WindowHeight = 600;
  StepListWidth = 180;
  Padding = 12;
  HeadingPointTenths = 140;

constructor TInstallerWindow.Create(FirstBoot: Boolean);
begin
  if FirstBoot then
    inherited Create(FirstBootProgramName, 60, 40, WindowWidth, WindowHeight)
  else
    inherited Create(ProgramName, 60, 40, WindowWidth, WindowHeight);
  IconName := 'drive-harddisk';
  if FirstBoot then
  begin
    DefaultFirstBootPlan(FPlan);
    FPlan.LogPath := '/var/log/first-boot.log';
  end
  else
  begin
    DefaultInstallationPlan(FPlan);
    FPlan.LogPath := '/tmp/installation.log';
  end;
  BuildFrame;
  BuildPages;
  ShowPage(0);
end;

procedure TInstallerWindow.BuildFrame;
var
  HeadingFont: TControlFont;
begin
  Root.ContentPadding := MakeSpacing(0, 0, 0, 0);
  FSteps := TListBox.Create(Root);
  FSteps.Align := AlignLeft;
  FSteps.SetBounds(0, 0, StepListWidth, WindowHeight);
  FSteps.Margins := MakeSpacing(Padding, Padding, 0, Padding);
  FSteps.OnChange := @StepClicked;
  FSteps.StopsAtTab := False;
  FButtonRow := TFlowLayoutPanel.Create(Root);
  FButtonRow.Align := AlignBottom;
  FButtonRow.AutoSize := True;
  FButtonRow.FlowDirection := FlowRightToLeft;
  FButtonRow.ContentPadding := MakeSpacing(Padding, Padding, Padding, Padding);
  FCancel := TButton.Create(FButtonRow);
  FCancel.Text := 'Cancel';
  FCancel.SetBounds(0, 0, 88, 26);
  FCancel.Margins := MakeSpacing(12, 0, 0, 0);
  FCancel.OnClick := @CancelClicked;
  CancelControl := FCancel;
  FNext := TButton.Create(FButtonRow);
  FNext.Text := '&Next';
  FNext.SetBounds(0, 0, 88, 26);
  FNext.Margins := MakeSpacing(6, 0, 0, 0);
  FNext.OnClick := @NextClicked;
  DefaultControl := FNext;
  FBack := TButton.Create(FButtonRow);
  FBack.Text := '&Back';
  FBack.SetBounds(0, 0, 88, 26);
  FBack.OnClick := @BackClicked;
  FHeading := TLabel.Create(Root);
  FHeading.Align := AlignTop;
  FHeading.SetBounds(0, 0, 400, 32);
  FHeading.ShowsMnemonic := False;
  FHeading.Margins := MakeSpacing(Padding + 4, Padding, Padding, 0);
  HeadingFont := FHeading.OwnFont;
  HeadingFont.PointTenths := HeadingPointTenths;
  HeadingFont.Bold := True;
  FHeading.OwnFont := HeadingFont;
  FPageArea := TPanel.Create(Root);
  FPageArea.Align := AlignClient;
end;

procedure TInstallerWindow.AddPage(Page: TInstallerPage);
begin
  SetLength(FPages, Length(FPages) + 1);
  FPages[High(FPages)] := Page;
  FSteps.Items.Add(Page.Title);
end;

procedure TInstallerWindow.BuildPages;
var
  Language: TLanguagePage;
  Region: TRegionPage;
  Keyboard: TKeyboardPage;
  Network: TNetworkPage;
  Disk: TDiskPage;
  User: TUserPage;
  Computer: TComputerPage;
  Packages: TPackagesPage;
  Summary: TSummaryPage;
begin
  Language := TLanguagePage.CreatePage(FPageArea, Self, @FPlan);
  Language.Build;
  AddPage(Language);
  Region := TRegionPage.CreatePage(FPageArea, Self, @FPlan);
  Region.Build;
  AddPage(Region);
  Keyboard := TKeyboardPage.CreatePage(FPageArea, Self, @FPlan);
  Keyboard.Build;
  AddPage(Keyboard);
  Network := TNetworkPage.CreatePage(FPageArea, Self, @FPlan);
  Network.Build;
  AddPage(Network);
  if not FPlan.IsFirstBoot then
  begin
    Disk := TDiskPage.CreatePage(FPageArea, Self, @FPlan);
    Disk.Build;
    AddPage(Disk);
  end;
  User := TUserPage.CreatePage(FPageArea, Self, @FPlan);
  User.Build;
  AddPage(User);
  Computer := TComputerPage.CreatePage(FPageArea, Self, @FPlan);
  Computer.Build;
  AddPage(Computer);
  if not FPlan.IsFirstBoot then
  begin
    Packages := TPackagesPage.CreatePage(FPageArea, Self, @FPlan);
    Packages.Build;
    AddPage(Packages);
  end;
  Summary := TSummaryPage.CreatePage(FPageArea, Self, @FPlan);
  Summary.Build;
  AddPage(Summary);
  FSummaryIndex := High(FPages);
  FProgress := TProgressPage.CreatePage(FPageArea, Self, @FPlan);
  FProgress.Build;
  FProgress.OnFinished := @InstallationFinished;
  AddPage(FProgress);
  FFinish := TFinishPage.CreatePage(FPageArea, Self, @FPlan);
  FFinish.Build;
  AddPage(FFinish);
end;

procedure TInstallerWindow.ShowPage(Index: LongInt);
var
  Page: TInstallerPage;
begin
  if (Index < 0) or (Index > High(FPages)) then
    Exit;
  for Page in FPages do
    Page.Visible := False;
  FCurrent := Index;
  Page := FPages[Index];
  Page.Enter;
  Page.Visible := True;
  FHeading.Text := Page.Title;
  FSteps.ItemIndex := Index;
  FBack.Enabled := (Index > 0) and Page.AllowsBack;
  FNext.Visible := Page.AllowsNext;
  if (Index = FSummaryIndex) and FPlan.IsFirstBoot then
    FNext.Text := '&Set Up'
  else if Index = FSummaryIndex then
    FNext.Text := '&Install'
  else
    FNext.Text := '&Next';
  FCancel.Visible := Index <> High(FPages);
  FCancel.Enabled := not FProgress.IsRunning;
  Say('page ' + Page.Name);
  TellPlaces;
end;

procedure TInstallerWindow.TellPlaces;
begin
  TellMiddle(Self, 'next', FNext);
  TellMiddle(Self, 'back', FBack);
  TellMiddle(Self, 'cancel', FCancel);
  FPages[FCurrent].TellPlaces;
end;

procedure TInstallerWindow.BackClicked(Sender: TControl);
begin
  if FCurrent > 0 then
    ShowPage(FCurrent - 1);
end;

procedure TInstallerWindow.NextClicked(Sender: TControl);
var
  Problem: string;
begin
  if not FPages[FCurrent].AllowsNext then
    Exit;
  if not FPages[FCurrent].Leave(Problem) then
  begin
    Say('refused ' + StringReplace(Problem, LineEnding, ' ', [rfReplaceAll]));
    ShowMessageBox(ProgramName, Problem, MessageOk, SignWarning, Self);
    Exit;
  end;
  if (FCurrent = FSummaryIndex) and not FPlan.IsFirstBoot and (ShowMessageBox(ProgramName,
    'Install FreePascalOS on ' + FPlan.Disk.DiskName + ' now? What the summary says is erased is lost.',
    MessageYesNo, SignWarning, Self) <> ResultYes) then
    Exit;
  ShowPage(FCurrent + 1);
end;

procedure TInstallerWindow.StepClicked(Sender: TControl);
begin
  { The list shows where the wizard is; going there is by Back and Next. }
  if FSteps.ItemIndex <> FCurrent then
    FSteps.ItemIndex := FCurrent;
end;

procedure TInstallerWindow.InstallationFinished(Sender: TControl);
begin
  FFinish.ShowOutcome(FProgress.Final);
  ShowPage(High(FPages));
end;

procedure TInstallerWindow.CancelClicked(Sender: TControl);
begin
  CloseRequested;
end;

procedure TInstallerWindow.CloseRequested;
begin
  if FProgress.IsRunning then
  begin
    ShowMessageBox(ProgramName, 'The installation is running; it cannot be stopped halfway.', MessageOk,
      SignInformation, Self);
    Exit;
  end;
  Say('exit');
  QuitMessageLoop(0);
end;

end.
