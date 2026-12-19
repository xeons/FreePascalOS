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
  mkfs - make a file system

  mkfs -t TYPE [-L LABEL] [-c BYTES] [-s SIZE] [-z] [-J] [-q] TARGET
  mkfs --bounds TARGET

  TYPE is ext4, fat (FAT12, FAT16 or FAT32 by size), fat12, fat16,
  fat32 or exfat. TARGET is a disk or partition (disk1, disk1p2,
  /dev/disk1p2) or an image file; with -s SIZE an image file that does
  not exist is made that large (k, m, g, t suffixes). Everything on the
  target is lost. Writing to a disk needs root, and the kernel refuses
  a disk or partition that holds a mounted volume.

  -L LABEL   the volume's label (ext4: 16 bytes, FAT and exFAT: 11
             characters)
  -c BYTES   cluster (ext4: block) size instead of the default by size
  -z         ext4: zero the inode tables now (slow on large disks)
  -J         ext4: no journal
  -q         print nothing but errors
  --bounds   instead of making anything, print how far the volume on
             TARGET could shrink and grow (libformatting's
             Formatting.Resizing)

  The identifiers (ext4's UUID, FAT's and exFAT's serial number) come
  from the kernel's random source. libformatting does the work.
}
program mkfs;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Util.CommandLine,
  Util.Sizes,
  Formatting.Targets,
  Formatting.DiskTargets,
  Formatting.Options,
  Formatting.Creation,
  Formatting.Bounds,
  Formatting.Resizing;

const
  Usage = 'Usage: mkfs -t TYPE [OPTION]... TARGET'#10 +
    '       mkfs --bounds TARGET'#10 +
    'Make a file system on TARGET, a disk, a partition or an image file.'#10 +
    #10 +
    '  -t, --type TYPE          ext4, fat, fat12, fat16, fat32 or exfat'#10 +
    '  -L, --label LABEL        the volume''s label'#10 +
    '  -c, --cluster-size BYTES cluster (ext4: block) size'#10 +
    '  -s, --size SIZE          make an image file of SIZE if TARGET does not exist'#10 +
    '  -z, --zero-inode-tables  ext4: zero the inode tables now'#10 +
    '  -J, --no-journal         ext4: no journal'#10 +
    '  -q, --quiet              print nothing but errors'#10 +
    '      --bounds             print how far the volume could shrink and grow'#10;

  OptionType = 1;
  OptionLabel = 2;
  OptionClusterSize = 3;
  OptionSize = 4;
  OptionZero = 5;
  OptionNoJournal = 6;
  OptionQuiet = 7;
  OptionBounds = 8;

{ A disk or partition ("disk1p2", "/dev/disk1p2") through Sys.Disks,
  anything else an image file (made NewSize bytes when it does not
  exist and NewSize > 0). }
function OpenTarget(const Name: string; NewSize: QWord; Writable: Boolean): TBlockTarget;
begin
  if (not FileExists(Name) and IsDiskName(Name)) or (Copy(Name, 1, 9) = '/dev/disk') then
    Result := TDiskBlockTarget.Create(Name, Writable)
  else
    Result := TFileBlockTarget.Create(Name, NewSize);
end;

procedure PrintBounds(const Path: string);
var
  Target: TBlockTarget;
  Bounds: TResizeBounds;
begin
  Target := OpenTarget(Path, 0, False);
  try
    Bounds := GetResizeBounds(Target);
  finally
    Target.Free;
  end;
  WriteLn(Bounds.FormatName, ' on ', Path);
  WriteLn('  size:                    ', Bounds.CurrentBytes, ' (', FormatHumanSize(Bounds.CurrentBytes), ')');
  WriteLn('  used:                    ', Bounds.UsedBytes, ' (', FormatHumanSize(Bounds.UsedBytes), ')');
  WriteLn('  shrinks to (moving data): ', Bounds.MinimumBytes, ' (', FormatHumanSize(Bounds.MinimumBytes), ')');
  WriteLn('  shrinks to in place:     ', Bounds.MinimumInPlaceBytes, ' (',
    FormatHumanSize(Bounds.MinimumInPlaceBytes), ')');
  WriteLn('  grows to in place:       ', Bounds.MaximumInPlaceBytes, ' (',
    FormatHumanSize(Bounds.MaximumInPlaceBytes), ')');
  WriteLn('  grows to at most:        ', Bounds.MaximumBytes, ' (', FormatHumanSize(Bounds.MaximumBytes), ')');
end;

procedure MakeFileSystem(const Path: string; Kind: TFileSystemKind; const Options: TFormatOptions;
  NewSize: QWord; Quiet: Boolean);
var
  Target: TBlockTarget;
  Report: TFormatReport;
begin
  Target := OpenTarget(Path, NewSize, True);
  try
    if not Quiet then
      WriteLn('mkfs: making ', FileSystemKindName(Kind), ' on ', Path, ' (',
        FormatHumanSize(Target.SizeInBytes), ')');
    CreateFileSystem(Target, Kind, Options, Report);
  finally
    Target.Free;
  end;
  if Quiet then
    Exit;
  WriteLn('  format:   ', Report.FormatName);
  if Report.VolumeLabel <> '' then
    WriteLn('  label:    ', Report.VolumeLabel);
  WriteLn('  id:       ', Report.Identifier);
  WriteLn('  clusters: ', Report.ClusterCount, ' of ', Report.ClusterSize, ' bytes');
  if Report.Kind = FileSystemExt4 then
  begin
    WriteLn('  inodes:   ', Report.InodeCount, ' in ', Report.GroupCount, ' groups');
    if Report.JournalBlocks > 0 then
      WriteLn('  journal:  ', Report.JournalBlocks, ' blocks')
    else
      WriteLn('  journal:  none');
  end;
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  Kind: TFileSystemKind;
  HasKind, Quiet, ShowBounds: Boolean;
  Options: TFormatOptions;
  NewSize, Number: QWord;
begin
  DefaultFormatOptions(Options);
  HasKind := False;
  Quiet := False;
  ShowBounds := False;
  NewSize := 0;
  Kind := FileSystemExt4;
  CommandLine := TCommandLine.Create([
    CommandOption('t', 'type', True, OptionType),
    CommandOption('L', 'label', True, OptionLabel),
    CommandOption('c', 'cluster-size', True, OptionClusterSize),
    CommandOption('s', 'size', True, OptionSize),
    CommandOption('z', 'zero-inode-tables', False, OptionZero),
    CommandOption('J', 'no-journal', False, OptionNoJournal),
    CommandOption('q', 'quiet', False, OptionQuiet),
    CommandOption(#0, 'bounds', False, OptionBounds)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionType:
        begin
          if not ParseFileSystemKind(Value, Kind) then
          begin
            WriteLn(StdErr, 'mkfs: unknown file system type "', Value, '"');
            Halt(1);
          end;
          HasKind := True;
        end;
      OptionLabel:
        Options.VolumeLabel := Value;
      OptionClusterSize:
        begin
          if not ParseSize(Value, Number) or (Number = 0) or (Number > High(LongWord)) then
          begin
            WriteLn(StdErr, 'mkfs: not a cluster size: ', Value);
            Halt(1);
          end;
          Options.ClusterSize := LongWord(Number);
        end;
      OptionSize:
        if not ParseSize(Value, NewSize) or (NewSize = 0) then
        begin
          WriteLn(StdErr, 'mkfs: not a size: ', Value);
          Halt(1);
        end;
      OptionZero:
        Options.ZeroInodeTables := True;
      OptionNoJournal:
        Options.WithoutJournal := True;
      OptionQuiet:
        Quiet := True;
      OptionBounds:
        ShowBounds := True;
    end;
  if (CommandLine.OperandCount <> 1) or not (HasKind or ShowBounds) then
  begin
    Write(StdErr, Usage);
    Halt(1);
  end;
  try
    if ShowBounds then
      PrintBounds(CommandLine.Operands[0])
    else
      MakeFileSystem(CommandLine.Operands[0], Kind, Options, NewSize, Quiet);
  except
    on Error: Exception do
    begin
      WriteLn(StdErr, 'mkfs: ', Error.Message);
      Halt(1);
    end;
  end;
end.
