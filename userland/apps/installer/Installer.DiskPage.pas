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
  The disk: which one (the running system's own are not offered), and
  guided partitioning - the disk erased and given an EFI system
  partition and a system partition, as the shipped disks are laid out
  - or manual partitioning (Installer.ManualPartitioning). The map
  shows the disk as the plan will leave it (Installation.DiskPreview);
  what the plan cannot do is written under it, and Next refuses until
  it can.
}
unit Installer.DiskPage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Base,
  Controls.Labels,
  Controls.ComboBox,
  Controls.Toggles,
  Installation.Plan,
  Installation.DiskSurvey,
  Installer.Pages,
  Installer.PartitionMap,
  Installer.ManualPartitioning;

type
  TDiskPage = class(TInstallerPage)
  private
    FDisks: TDiskSurveys;
    FDiskBox: TComboBox;
    FGuided: TRadioButton;
    FManual: TRadioButton;
    FMap: TPartitionMap;
    FProblems: TLabel;
    FManualPanel: TManualPartitioningPanel;
    FPlanProblems: TStringArray;
    procedure ListDisks;
    procedure DiskChosen(Sender: TControl);
    procedure ModeClicked(Sender: TControl);
    procedure PlanChanged(Sender: TControl);
    procedure Preview;
  public
    procedure Build;
    function Title: string; override;
    function Name: string; override;
    procedure Enter; override;
    function Leave(out Problem: string): Boolean; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  Controls.Panels,
  Installation.Sizes,
  Installation.DiskPreview,
  Installation.GuidedLayout,
  Installer.Output;

procedure TDiskPage.Build;
var
  Modes: TPanel;
begin
  AddText('Where should FreePascalOS go? Guided partitioning erases the whole disk; manual partitioning ' +
    'keeps what you choose (a data partition, another system).');
  AddCaption('&Disk:');
  FDiskBox := TComboBox.Create(Self);
  PlaceNext(FDiskBox, FieldWidth + 100, FieldHeight);
  FDiskBox.OnChange := @DiskChosen;
  Modes := TPanel.Create(Self);
  PlaceNext(Modes, 2 * FieldWidth, 2 * FieldHeight);
  FGuided := TRadioButton.Create(Modes);
  FGuided.Text := '&Erase the disk and install FreePascalOS';
  FGuided.SetBounds(0, 0, 2 * FieldWidth, FieldHeight);
  FGuided.OnClick := @ModeClicked;
  FManual := TRadioButton.Create(Modes);
  FManual.Text := '&Manual partitioning';
  FManual.SetBounds(0, FieldHeight, 2 * FieldWidth, FieldHeight);
  FManual.OnClick := @ModeClicked;
  FMap := TPartitionMap.Create(Self);
  PlaceNext(FMap, 2 * FieldWidth, 56);
  FProblems := TLabel.Create(Self);
  FProblems.ShowsMnemonic := False;
  FProblems.WordWrap := True;
  PlaceNext(FProblems, 2 * FieldWidth, 36);
  FManualPanel := TManualPartitioningPanel.CreatePanel(Self, @FPlan^.Disk);
  PlaceNext(FManualPanel, 2 * FieldWidth, 6 * 28 + 8);
  FManualPanel.OnChanged := @PlanChanged;
end;

function TDiskPage.Title: string;
begin
  Result := 'Disk';
end;

function TDiskPage.Name: string;
begin
  Result := 'disk';
end;

procedure TDiskPage.ListDisks;
var
  Survey: TDiskSurvey;
begin
  SurveyDisks(FDisks);
  FDiskBox.Items.Clear;
  for Survey in FDisks do
    if Survey.IsLiveSystemDisk then
      FDiskBox.Items.Add(Survey.Information.Name + ' - the running system (not offered)')
    else
      FDiskBox.Items.Add(Format('%s - %s %s', [Survey.Information.Name, SizeToText(Survey.Information.SizeInBytes),
        Survey.Information.Model]));
end;

procedure TDiskPage.Preview;
var
  Survey: TDiskSurvey;
  Problems: TStringArray;
  Line: string;
  Expanded: TDiskPlan;
begin
  FPlanProblems := nil;
  if FPlan^.Disk.DiskName = '' then
    Exit;
  PreviewDiskPlan(FPlan^.Disk, Survey, Problems);
  FPlanProblems := Problems;
  FMap.SelectedNumber := 0;
  FManualPanel.ShowDisk(Survey);
  if FManualPanel.List.ItemIndex >= 0 then
    FMap.SelectedNumber := Survey.Partitions[FManualPanel.List.ItemIndex].Number;
  { Guided partitioning's roles are those of the layout it means. }
  Expanded := FPlan^.Disk;
  ExpandGuidedPlan(Expanded);
  FMap.ShowDisk(Survey, Expanded);
  Line := '';
  if Length(Problems) > 0 then
    Line := String.Join(' ', Problems)
  else if FPlan^.Disk.Mode = DiskSetupGuided then
    Line := 'Everything on ' + FPlan^.Disk.DiskName + ' is erased.';
  FProblems.Text := Line;
end;

procedure TDiskPage.DiskChosen(Sender: TControl);
begin
  if (FDiskBox.ItemIndex < 0) or FDisks[FDiskBox.ItemIndex].IsLiveSystemDisk then
    FPlan^.Disk.DiskName := ''
  else if FPlan^.Disk.DiskName <> FDisks[FDiskBox.ItemIndex].Information.Name then
  begin
    FPlan^.Disk.DiskName := FDisks[FDiskBox.ItemIndex].Information.Name;
    FPlan^.Disk.Changes := nil;
    FPlan^.Disk.Formats := nil;
    FPlan^.Disk.MountPoints := nil;
    FPlan^.Disk.NewTable := False;
    FPlan^.Disk.EspNumber := 0;
    FPlan^.Disk.SystemNumber := 0;
  end;
  Preview;
end;

procedure TDiskPage.ModeClicked(Sender: TControl);
begin
  if FManual.Checked then
    FPlan^.Disk.Mode := DiskSetupManual
  else
    FPlan^.Disk.Mode := DiskSetupGuided;
  FManualPanel.Visible := FManual.Checked;
  Preview;
end;

procedure TDiskPage.PlanChanged(Sender: TControl);
begin
  Preview;
end;

procedure TDiskPage.Enter;
var
  Index: Integer;
begin
  ListDisks;
  FDiskBox.ItemIndex := -1;
  for Index := 0 to High(FDisks) do
    if (FDisks[Index].Information.Name = FPlan^.Disk.DiskName) or
       ((FPlan^.Disk.DiskName = '') and (FDiskBox.ItemIndex < 0) and not FDisks[Index].IsLiveSystemDisk) then
      FDiskBox.ItemIndex := Index;
  FGuided.Checked := FPlan^.Disk.Mode = DiskSetupGuided;
  FManual.Checked := FPlan^.Disk.Mode = DiskSetupManual;
  FManualPanel.Visible := FManual.Checked;
  DiskChosen(nil);
end;

function TDiskPage.Leave(out Problem: string): Boolean;
begin
  Result := inherited Leave(Problem);
  if FPlan^.Disk.DiskName = '' then
    Problem := 'Choose the disk to install to.'
  else if Length(FPlanProblems) > 0 then
    Problem := String.Join(LineEnding, FPlanProblems)
  else if (FPlan^.Disk.Mode = DiskSetupManual) and ((FPlan^.Disk.EspNumber = 0) or (FPlan^.Disk.SystemNumber = 0))
  then
    Problem := 'Choose an EFI system partition and a system partition.';
  Result := Problem = '';
end;

procedure TDiskPage.TellPlaces;
begin
  TellMiddle(FWindow, 'disk-box', FDiskBox);
  TellMiddle(FWindow, 'disk-guided', FGuided);
  TellMiddle(FWindow, 'disk-manual', FManual);
end;

end.
