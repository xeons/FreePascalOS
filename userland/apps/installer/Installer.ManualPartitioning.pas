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
  Manual partitioning's controls, under the partition map: the
  partitions as the plan will leave them, and what can be done to the
  one selected - delete it, resize it (within what its file system
  allows: Installation.DiskPreparation refuses the rest), format it,
  make it the EFI system partition or the system partition, mount it
  at a folder - or a new partition made in the free space (a type and
  a size, "max" for all of it). Each change goes into the plan and
  the page draws the disk again (OnChanged); Undo takes the last
  partition change back.
}
unit Installer.ManualPartitioning;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.ListBox,
  Controls.Buttons,
  Controls.ComboBox,
  Controls.EditBox,
  Installation.Plan,
  Installation.DiskSurvey;

type
  TManualPartitioningPanel = class(TPanel)
  private
    FDisk: PDiskPlan;
    FSurvey: TDiskSurvey;
    FList: TListBox;
    FSizeField: TEditBox;
    FTypeBox: TComboBox;
    FFormatBox: TComboBox;
    FFolderField: TEditBox;
    FOnChanged: TControlEvent;
    function AddButton(const Caption: string; Left, Top, Width: LongInt; Handler: TControlEvent): TButton;
    function SelectedNumber: LongWord;
    procedure PlanChanged;
    procedure ListSelected(Sender: TControl);
    procedure DeleteClicked(Sender: TControl);
    procedure CreateClicked(Sender: TControl);
    procedure ResizeClicked(Sender: TControl);
    procedure FormatClicked(Sender: TControl);
    procedure EspClicked(Sender: TControl);
    procedure SystemClicked(Sender: TControl);
    procedure MountClicked(Sender: TControl);
    procedure NewTableClicked(Sender: TControl);
    procedure UndoClicked(Sender: TControl);
  public
    constructor CreatePanel(AParent: TControl; Disk: PDiskPlan);
    procedure ShowDisk(constref Survey: TDiskSurvey);
    property OnChanged: TControlEvent read FOnChanged write FOnChanged;
    property List: TListBox read FList;
  end;

implementation

uses
  SysUtils,
  Installation.Sizes;

const
  ListWidth = 330;
  ButtonWidth = 104;
  RowHeight = 28;
  FormatNames: array[0..2] of string = ('ext4', 'fat32', 'exfat');
  TypeNames: array[0..2] of string = ('linux', 'efi', 'basic-data');

constructor TManualPartitioningPanel.CreatePanel(AParent: TControl; Disk: PDiskPlan);
var
  Name: string;
  Column: LongInt;
begin
  inherited Create(AParent);
  FDisk := Disk;
  FList := TListBox.Create(Self);
  FList.SetBounds(0, 0, ListWidth, 5 * RowHeight);
  FList.OnChange := @ListSelected;
  Column := ListWidth + 8;
  AddButton('&Delete', Column, 0, ButtonWidth, @DeleteClicked);
  AddButton('&EFI system', Column + ButtonWidth + 4, 0, ButtonWidth, @EspClicked);
  AddButton('S&ystem', Column, RowHeight, ButtonWidth, @SystemClicked);
  AddButton('New &table', Column + ButtonWidth + 4, RowHeight, ButtonWidth, @NewTableClicked);
  FFormatBox := TComboBox.Create(Self);
  FFormatBox.SetBounds(Column, 2 * RowHeight, ButtonWidth, 24);
  for Name in FormatNames do
    FFormatBox.Items.Add(Name);
  FFormatBox.ItemIndex := 0;
  AddButton('&Format', Column + ButtonWidth + 4, 2 * RowHeight, ButtonWidth, @FormatClicked);
  FFolderField := TEditBox.Create(Self);
  FFolderField.SetBounds(Column, 3 * RowHeight, ButtonWidth, 24);
  FFolderField.Placeholder := '/data';
  AddButton('&Mount at', Column + ButtonWidth + 4, 3 * RowHeight, ButtonWidth, @MountClicked);
  AddButton('&Undo', Column, 4 * RowHeight, ButtonWidth, @UndoClicked);

  FTypeBox := TComboBox.Create(Self);
  FTypeBox.SetBounds(0, 5 * RowHeight + 4, 110, 24);
  for Name in TypeNames do
    FTypeBox.Items.Add(Name);
  FTypeBox.ItemIndex := 0;
  FSizeField := TEditBox.Create(Self);
  FSizeField.SetBounds(116, 5 * RowHeight + 4, 100, 24);
  FSizeField.Text := 'max';
  AddButton('&New', 222, 5 * RowHeight + 4, 52, @CreateClicked);
  AddButton('&Resize', 280, 5 * RowHeight + 4, 64, @ResizeClicked);
end;

function TManualPartitioningPanel.AddButton(const Caption: string; Left, Top, Width: LongInt;
  Handler: TControlEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Text := Caption;
  Result.SetBounds(Left, Top, Width, 24);
  Result.OnClick := Handler;
end;

procedure TManualPartitioningPanel.ShowDisk(constref Survey: TDiskSurvey);
var
  Partition: TPartitionSurvey;
  Selected: LongWord;
  Line: string;
begin
  Selected := SelectedNumber;
  FSurvey := Survey;
  FList.Items.Clear;
  for Partition in Survey.Partitions do
  begin
    Line := Format('%d  %s  %s  %s', [Partition.Number, SizeToText(Partition.SizeInBytes), Partition.TypeName,
      Partition.FileSystemName]);
    if Partition.Number = FDisk^.EspNumber then
      Line := Line + '  [EFI system]';
    if Partition.Number = FDisk^.SystemNumber then
      Line := Line + '  [system]';
    FList.Items.Add(Line);
    if Partition.Number = Selected then
      FList.ItemIndex := FList.Items.Count - 1;
  end;
end;

function TManualPartitioningPanel.SelectedNumber: LongWord;
begin
  Result := 0;
  if (FList.ItemIndex >= 0) and (FList.ItemIndex <= High(FSurvey.Partitions)) then
    Result := FSurvey.Partitions[FList.ItemIndex].Number;
end;

procedure TManualPartitioningPanel.PlanChanged;
begin
  if Assigned(FOnChanged) then
    FOnChanged(Self);
end;

procedure TManualPartitioningPanel.ListSelected(Sender: TControl);
begin
  PlanChanged;
end;

procedure TManualPartitioningPanel.DeleteClicked(Sender: TControl);
var
  Change: TPartitionChange;
begin
  if SelectedNumber = 0 then
    Exit;
  Change := Default(TPartitionChange);
  Change.Kind := ChangeDelete;
  Change.Number := SelectedNumber;
  AddPartitionChange(FDisk^, Change);
  PlanChanged;
end;

procedure TManualPartitioningPanel.CreateClicked(Sender: TControl);
var
  Change: TPartitionChange;
begin
  Change := Default(TPartitionChange);
  Change.Kind := ChangeCreate;
  Change.TypeName := TypeNames[FTypeBox.ItemIndex];
  if not ParseSize(FSizeField.Text, Change.SizeInBytes) then
    Exit;
  AddPartitionChange(FDisk^, Change);
  PlanChanged;
end;

procedure TManualPartitioningPanel.ResizeClicked(Sender: TControl);
var
  Change: TPartitionChange;
begin
  if (SelectedNumber = 0) or not ParseSize(FSizeField.Text, Change.SizeInBytes) then
    Exit;
  Change.Kind := ChangeResize;
  Change.Number := SelectedNumber;
  Change.TypeName := '';
  Change.Name := '';
  AddPartitionChange(FDisk^, Change);
  PlanChanged;
end;

procedure TManualPartitioningPanel.FormatClicked(Sender: TControl);
var
  Choice: TFormatChoice;
begin
  if (SelectedNumber = 0) or not ParseFormatChoice(FormatNames[FFormatBox.ItemIndex], Choice) then
    Exit;
  AddPartitionFormat(FDisk^, SelectedNumber, Choice, '');
  PlanChanged;
end;

procedure TManualPartitioningPanel.EspClicked(Sender: TControl);
begin
  if SelectedNumber = 0 then
    Exit;
  FDisk^.EspNumber := SelectedNumber;
  PlanChanged;
end;

procedure TManualPartitioningPanel.SystemClicked(Sender: TControl);
begin
  if SelectedNumber = 0 then
    Exit;
  FDisk^.SystemNumber := SelectedNumber;
  PlanChanged;
end;

procedure TManualPartitioningPanel.MountClicked(Sender: TControl);
begin
  if (SelectedNumber = 0) or (Copy(FFolderField.Text, 1, 1) <> '/') then
    Exit;
  AddMountPoint(FDisk^, SelectedNumber, FFolderField.Text, '');
  PlanChanged;
end;

procedure TManualPartitioningPanel.NewTableClicked(Sender: TControl);
begin
  FDisk^.NewTable := True;
  FDisk^.Changes := nil;
  FDisk^.Formats := nil;
  FDisk^.MountPoints := nil;
  FDisk^.EspNumber := 0;
  FDisk^.SystemNumber := 0;
  PlanChanged;
end;

procedure TManualPartitioningPanel.UndoClicked(Sender: TControl);
begin
  if Length(FDisk^.Changes) > 0 then
    SetLength(FDisk^.Changes, Length(FDisk^.Changes) - 1)
  else
    FDisk^.NewTable := False;
  PlanChanged;
end;

end.
