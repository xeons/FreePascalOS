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
  The disks as setup prints them (setup -l, and before the disk
  question): each disk with its size and model, then its partitions
  (number, size, type, file system, name, "mounted") and free regions;
  the running system's own disks are marked and never offered.
}
unit Setup.DiskListing;

{$mode objfpc}
{$H+}

interface

uses
  Installation.DiskSurvey;

procedure PrintDisk(constref Survey: TDiskSurvey);
procedure PrintDisks(const Disks: TDiskSurveys);

implementation

uses
  SysUtils,
  Partitions.Tables,
  Installation.Sizes;

procedure PrintDisk(constref Survey: TDiskSurvey);
var
  Partition: TPartitionSurvey;
  Region: TFreeRegion;
  Notes: string;
begin
  Notes := '';
  if Survey.IsLiveSystemDisk then
    Notes := '  (the running system: not offered)';
  WriteLn(Format('%-8s %10s  %s, %s table%s', [Survey.Information.Name, SizeToText(Survey.Information.SizeInBytes),
    Survey.Information.Model, TableKindName(Survey.TableKind), Notes]));
  for Partition in Survey.Partitions do
  begin
    Notes := '';
    if Partition.IsMounted then
      Notes := ', mounted';
    WriteLn(Format('  %3d  %10s  %-20s %-10s %s%s', [Partition.Number, SizeToText(Partition.SizeInBytes),
      Partition.TypeDescription, Partition.FileSystemName, Partition.Name, Notes]));
  end;
  for Region in Survey.FreeRegions do
    if (Region.LastSector - Region.FirstSector + 1) * Survey.Information.SectorSize >= 1024 * 1024 then
      WriteLn(Format('       %10s  free', [SizeToText((Region.LastSector - Region.FirstSector + 1) *
        Survey.Information.SectorSize)]));
end;

procedure PrintDisks(const Disks: TDiskSurveys);
var
  Survey: TDiskSurvey;
begin
  if Length(Disks) = 0 then
    WriteLn('No disks (setup needs root to open them).');
  for Survey in Disks do
    PrintDisk(Survey);
end;

end.
