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
  A disk drawn as a bar: each partition a rounded block as wide as its
  share of the disk (at least a little, so a small one still shows),
  coloured by its role in the plan - the EFI system partition, the
  system partition, one to be mounted, one kept as it is - and free
  space as an outline; under each its number, size and file system.
  The selected one has the accent's outline.
}
unit Installer.PartitionMap;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Controls.Base,
  Controls.PaintBox,
  Installation.Plan,
  Installation.DiskSurvey;

type
  TPartitionMap = class(TPaintBox)
  private
    FSurvey: TDiskSurvey;
    FDisk: TDiskPlan;
    FSelectedNumber: LongWord;
    procedure PaintMap(Sender: TControl; var Canvas: TCanvas);
  public
    constructor Create(AParent: TControl); override;
    { The disk as the plan will leave it (Installation.DiskPreview). }
    procedure ShowDisk(constref Survey: TDiskSurvey; constref Disk: TDiskPlan);
    { 0: none. }
    property SelectedNumber: LongWord read FSelectedNumber write FSelectedNumber;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Windowing.Theme,
  Windowing.Connection,
  Partitions.Tables,
  Controls.Text,
  Controls.OutlinedParts,
  Installation.Sizes;

const
  EspColor = $FF4A90D9;
  SystemColor = $FF3FA34D;
  MountedColor = $FFE0A030;
  KeptColor = $FF9A9A9A;
  MinimumBlockWidth = 36;
  BarHeight = 34;
  Gap = 3;

type
  TMapItem = record
    FirstSector: QWord;
    SectorCount: QWord;
    Number: LongWord;
    Caption: string;
    Color: TColor;
    IsFree: Boolean;
  end;

constructor TPartitionMap.Create(AParent: TControl);
begin
  inherited Create(AParent);
  OnPaint := @PaintMap;
end;

procedure TPartitionMap.ShowDisk(constref Survey: TDiskSurvey; constref Disk: TDiskPlan);
begin
  FSurvey := Survey;
  FDisk := Disk;
  Invalidate;
end;

function RoleColor(constref Disk: TDiskPlan; Number: LongWord): TColor;
var
  Mount: TMountPointChoice;
begin
  if Number = Disk.EspNumber then
    Exit(EspColor);
  if Number = Disk.SystemNumber then
    Exit(SystemColor);
  for Mount in Disk.MountPoints do
    if Mount.Number = Number then
      Exit(MountedColor);
  Result := KeptColor;
end;

procedure SortItems(var Items: array of TMapItem);
var
  Index, Other: Integer;
  Swap: TMapItem;
begin
  for Index := 1 to High(Items) do
    for Other := Index downto 1 do
      if Items[Other].FirstSector < Items[Other - 1].FirstSector then
      begin
        Swap := Items[Other];
        Items[Other] := Items[Other - 1];
        Items[Other - 1] := Swap;
      end;
end;

procedure TPartitionMap.PaintMap(Sender: TControl; var Canvas: TCanvas);
var
  Items: array of TMapItem;
  Partition: TPartitionSurvey;
  Region: TFreeRegion;
  Index, Left, Width, Available, Height, TextTop: LongInt;
  Total: QWord;
  Box: TRectangle;
  SectorSize: QWord;
begin
  Items := nil;
  SectorSize := FSurvey.Information.SectorSize;
  if SectorSize = 0 then
    SectorSize := 512;
  for Partition in FSurvey.Partitions do
  begin
    SetLength(Items, Length(Items) + 1);
    Items[High(Items)].FirstSector := Partition.FirstSector;
    Items[High(Items)].SectorCount := Partition.LastSector - Partition.FirstSector + 1;
    Items[High(Items)].Number := Partition.Number;
    Items[High(Items)].Caption := Format('%d  %s  %s', [Partition.Number, SizeToText(Partition.SizeInBytes),
      Partition.FileSystemName]);
    Items[High(Items)].Color := RoleColor(FDisk, Partition.Number);
  end;
  for Region in FSurvey.FreeRegions do
    if (Region.LastSector - Region.FirstSector + 1) * SectorSize >= 1024 * 1024 then
    begin
      SetLength(Items, Length(Items) + 1);
      Items[High(Items)].FirstSector := Region.FirstSector;
      Items[High(Items)].SectorCount := Region.LastSector - Region.FirstSector + 1;
      Items[High(Items)].Caption := 'free ' + SizeToText(Items[High(Items)].SectorCount * SectorSize);
      Items[High(Items)].IsFree := True;
    end;
  SortItems(Items);
  Total := 0;
  for Index := 0 to High(Items) do
    Inc(Total, Items[Index].SectorCount);
  Height := Scaled(BarHeight);
  if Length(Items) = 0 then
  begin
    DrawRoundedOutline(Canvas, MakeRectangle(0, 0, PixelWidth, Height), Scaled(5), OutlineWidth, Theme.Outline);
    DrawTextInBox(Canvas, ControlFace, 'This disk is empty', MakeRectangle(0, 0, PixelWidth, Height),
      AlignTextCenter, Theme.FaceText);
    Exit;
  end;
  Available := PixelWidth - Scaled(Gap) * (Length(Items) - 1) - Scaled(MinimumBlockWidth) * Length(Items);
  if Available < 0 then
    Available := 0;
  Left := 0;
  TextTop := Height + Scaled(4);
  for Index := 0 to High(Items) do
  begin
    Width := Scaled(MinimumBlockWidth) + Round(Available * (Items[Index].SectorCount / Total));
    if Index = High(Items) then
      Width := PixelWidth - Left;
    Box := MakeRectangle(Left, 0, Width, Height);
    if Items[Index].IsFree then
      DrawRoundedOutline(Canvas, Box, Scaled(5), OutlineWidth, Theme.Outline)
    else
      FillRoundedBox(Canvas, Box, Scaled(5), Items[Index].Color);
    if (not Items[Index].IsFree) and (Items[Index].Number = FSelectedNumber) then
      DrawRoundedOutline(Canvas, Box, Scaled(5), Scaled(2), Theme.Accent);
    DrawTextInBox(Canvas, ControlFace, Items[Index].Caption, MakeRectangle(Left + Scaled(2), TextTop, Width -
      Scaled(4), Scaled(18)), AlignTextLeft, Theme.FaceText);
    Inc(Left, Width + Scaled(Gap));
  end;
end;

end.
