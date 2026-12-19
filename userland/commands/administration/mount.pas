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
  mount - mount a volume at a directory, or list the mounted volumes

  mount                                   list every mounted volume
  mount [-t TYPE] [-o OPTIONS] SOURCE [DIRECTORY]
  mount -a                                mount what /etc/fstab says
  mount DIRECTORY                         mount what /etc/fstab says
                                          for DIRECTORY
  mount --bind|--rbind FOLDER DIRECTORY   show FOLDER at DIRECTORY too
                                          (-o ro, noexec, nosuid for
                                          this mount alone)
  mount -o remount,OPTIONS DIRECTORY      new options (ro <-> rw too)
  mount -o remount,bind,ro DIRECTORY      ro, noexec, nosuid for the
                                          mount at DIRECTORY alone
  mount --move MOUNT DIRECTORY            move a mount (and what is
                                          mounted inside it)
  mount --make-shared|--make-slave|--make-private|--make-unbindable
        [--make-rshared ...] DIRECTORY    the mount's propagation
  mount --allow-write|--deny-write TYPE   whether a format read-only
                                          by default (ntfs, hfsplus,
                                          apfs) may be written, until
                                          the next boot

  SOURCE is a device (/dev/disk1p2), a volume (/volumes/disk1p2), a
  label (LABEL=NAME) or, with -t tmpfs, any word. OPTIONS: ro, rw,
  noexec, nosuid, discard, uid=N, gid=N, umask=OCTAL, fmask=OCTAL,
  dmask=OCTAL (FAT and exFAT), size=N[k|m|g|%] and mode=OCTAL (tmpfs),
  commit=SECONDS (ext3, ext4: how often the journal commits, 5 s).
  Without a directory the volume is only mounted at /volumes/NAME; on
  the root of a mount, the new mount is stacked on it and covers it
  until it is unmounted. The
  -o words bind, rbind, remount, shared, slave, private and unbindable
  (and their "r" forms) do what the options of the same names do.
  Listing shows a bind mount's folder in brackets after its source,
  and shared or slave mounts (shared:N, master:N) after the options.

  NTFS, HFS+ (HFSX too) and APFS volumes are mounted read-only unless
  writing them is allowed: the setting FileSystems/NTFS/AllowWrite
  (FileSystems/HFSPlus/AllowWrite, FileSystems/APFS/AllowWrite; applied
  at boot), the kernel option fswrite=ntfs (hfsplus, apfs) or
  --allow-write ntfs (hfsplus, apfs). Without it "-o rw" is refused
  (FileSystem.WritePolicy in the kernel).
}
program mount;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Mounts,
  Sys.MountTable,
  Sys.MountAll,
  Sys.Streams,
  Util.CommandLine,
  Util.Messages;

const
  Usage = 'Usage: mount [-t TYPE] [-o OPTIONS] SOURCE [DIRECTORY]'#10 +
    '       mount -a | mount DIRECTORY | mount'#10 +
    'Mount a volume at a directory, or list the mounted volumes.'#10 +
    #10 +
    '  -a, --all             mount everything /etc/fstab lists (not noauto)'#10 +
    '  -t, --types=TYPE      the file system: tmpfs makes a memory volume'#10 +
    '  -o, --options=LIST    ro, rw, noexec, nosuid, discard, uid=N, gid=N,'#10 +
    '                        umask=, fmask=, dmask= (FAT, exFAT),'#10 +
    '                        size=N[k|m|g|%], mode= (tmpfs),'#10 +
    '                        commit=SECONDS (ext3, ext4)'#10 +
    '  -v, --verbose         say what was mounted'#10 +
    '      --bind            show the folder SOURCE at DIRECTORY too'#10 +
    '      --rbind           the same, with the mounts inside the folder'#10 +
    '  -o remount,OPTIONS    give the volume at DIRECTORY new options'#10 +
    '  -o remount,bind,ro    ro, noexec, nosuid for the mount at DIRECTORY alone'#10 +
    '      --move            move the mount at SOURCE to DIRECTORY'#10 +
    '      --make-shared, --make-slave, --make-private, --make-unbindable'#10 +
    '                        set the propagation of the mount at DIRECTORY'#10 +
    '      --make-rshared, --make-rslave, --make-rprivate, --make-runbindable'#10 +
    '                        the same for the mounts inside it too'#10 +
    '      --allow-write=TYPE, --deny-write=TYPE'#10 +
    '                        whether a format read-only by default (ntfs,'#10 +
    '                        hfsplus, apfs)'#10 +
    '                        may be written, until the next boot'#10;
  WritePolicyHint = 'writing %s is not allowed (setting FileSystems/%s/AllowWrite, ' +
    'kernel option fswrite=%s, or mount --allow-write %s)';

  OptionAll = 1;
  OptionType = 2;
  OptionOptions = 3;
  OptionVerbose = 4;
  OptionBind = 5;
  OptionRecursiveBind = 6;
  OptionMove = 7;
  OptionAllowWrite = 8;
  OptionDenyWrite = 9;
  { --make-shared and the rest: OptionPropagation + their place in
    PropagationWords. }
  OptionPropagation = 10;
  PropagationWords: array[0..7] of string = ('shared', 'slave', 'private', 'unbindable',
    'rshared', 'rslave', 'rprivate', 'runbindable');

procedure ListMounts;
var
  Index: Integer;
  Description: TMountDescription;
  Source: string;
  Propagation: string;
begin
  Index := 0;
  while GetMountDescription(Index, Description) do
  begin
    Source := Description.Source;
    if Description.IsBindMount then
      Source := Source + '[' + Description.Root + ']';
    Propagation := PropagationText(Description);
    if Propagation <> '' then
      Propagation := ' ' + Propagation;
    PrintStringLine(Format('%s on %s type %s (%s)%s', [Source, Description.MountPoint,
      Description.FileSystemType, Description.Options, Propagation]));
    Inc(Index);
  end;
end;

function MountAll(Verbose: Boolean): Integer;
var
  Messages: TMountMessages;
  Message: string;
begin
  Result := MountAllFromTable(MountTablePath, Messages);
  for Message in Messages do
    if Verbose or (Pos('cannot', Message) > 0) or (Pos(MountTablePath + ': line', Message) = 1) then
      PrintErrorStringLine('mount: ' + Message);
end;

{ "mount DIRECTORY": the table's entry for it. }
function MountFromTable(const Target: string): Integer;
var
  Text: string;
  Entries: TMountTableEntries;
  Problems: TMountTableProblems;
  Entry: TMountTableEntry;
  Error: LongInt;
begin
  if not ReadMountTableText(MountTablePath, Text) then
    Fail(1, 'cannot read ' + MountTablePath);
  ParseMountTable(Text, Entries, Problems);
  for Entry in Entries do
    if Entry.Target = Target then
    begin
      Error := MountTableEntry(Entry);
      if Error <> ErrorNone then
      begin
        ReportError(Error, Format('cannot mount %s at %s', [Entry.Source, Target]));
        Exit(1);
      end;
      Exit(0);
    end;
  Fail(1, Format('%s is not in %s', [Target, MountTablePath]));
  Result := 1;
end;

{ The type of the volume at Source (a device or /volumes/NAME), or ''. }
function TypeOfVolumeAt(const Source: string): string;
var
  Index: Integer;
  Description: TMountDescription;
begin
  Index := 0;
  while GetMountDescription(Index, Description) do
  begin
    if (Description.Source = Source) or (Description.MountPoint = Source) or
       ('/volumes/' + ExtractFileName(Description.Source) = Source) then
      Exit(Description.FileSystemType);
    Inc(Index);
  end;
  Result := '';
end;

{ The name the write policy knows the format of a volume of type
  TypeName by ('' for formats always writable). }
function WritePolicyNameOf(const TypeName: string): string;
begin
  Result := LowerCase(TypeName);
  if (Result = 'ntfs') or (Result = 'ntfs-3g') or (Result = 'ntfs3') then
    Result := 'ntfs'
  else if (Result = 'hfsplus') or (Result = 'hfsx') or (Result = 'hfs+') then
    Result := 'hfsplus'
  else if Result <> 'apfs' then
    Result := '';
end;

{ Why writing was refused, for a format the write policy keeps
  read-only. }
procedure FailWritingNotAllowed(const What, FileSystemType: string);
var
  Name: string;
begin
  Name := FileSystemType;
  if Name = '' then
    Name := 'this format';
  Fail(1, Format('cannot mount %s writable: ' + WritePolicyHint,
    [What, Name, UpperCase(Name), LowerCase(Name), LowerCase(Name)]));
end;

function ChangeWritePolicy(const FileSystemType: string; Allowed: Boolean; Verbose: Boolean): Integer;
const
  Verb: array[Boolean] of string = ('denied', 'allowed');
var
  Error: LongInt;
begin
  Error := SetFileSystemWritePolicy(LowerCase(FileSystemType), Allowed);
  if Error = ErrorNotFound then
    Fail(1, Format('%s is not a format kept read-only by default', [FileSystemType]));
  if Error <> ErrorNone then
    FailWithError(1, Error, Format('cannot change the write policy of %s', [FileSystemType]));
  if Verbose then
    PrintStringLine(Format('writing %s %s until the next boot', [FileSystemType, Verb[Allowed]]));
  Result := 0;
end;

function JoinOption(const Options, Option: string): string;
begin
  if Options = '' then
    Result := Option
  else
    Result := Options + ',' + Option;
end;

{ Bind mounts, remounting and propagation: "mount --bind FOLDER
  DIRECTORY", "mount -o remount,ro DIRECTORY", "mount --make-shared
  DIRECTORY". }
function MountWithRequest(CommandLine: TCommandLine; const VolumeOptions: string; Flags: QWord;
  Verbose: Boolean): Integer;
var
  Source: string;
  Target: string;
  Error: LongInt;
begin
  Result := 0;
  Source := '';
  if ((Flags and (MountBind or MountMove)) <> 0) and ((Flags and MountRemount) = 0) then
  begin
    if CommandLine.OperandCount <> 2 then
      FailWithUsageHint('give the folder (or mount) and the directory');
    Source := CommandLine.Operands[0];
    Target := CommandLine.Operands[1];
  end
  else
  begin
    if CommandLine.OperandCount <> 1 then
      FailWithUsageHint('give the directory of the mount alone');
    Target := CommandLine.Operands[0];
  end;
  Error := MountWithFlags(Source, Target, '', VolumeOptions, Flags);
  if Error = ErrorInvalidArgument then
    Fail(1, Format('cannot change %s: not the root of a mount, unbindable, inside the mount moved, ' +
      'in a shared mount, or wrong options', [Target]));
  if Error = ErrorBusy then
    Fail(1, Format('cannot change %s: busy (files open for writing, or something is mounted there)',
      [Target]));
  if (Error = ErrorReadOnly) and ((Flags and MountRemount) <> 0) and
     (WritePolicyNameOf(TypeOfVolumeAt(Target)) <> '') then
    FailWritingNotAllowed(Target, WritePolicyNameOf(TypeOfVolumeAt(Target)));
  if Error <> ErrorNone then
    FailWithError(1, Error, Format('cannot change %s', [Target]));
  if Verbose then
    PrintStringLine(Format('changed the mount at %s', [Target]));
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  All: Boolean;
  Move: Boolean;
  Verbose: Boolean;
  FileSystemType: string;
  Options: string;
  Source: string;
  Target: string;
  VolumeLabel: string;
  Error: LongInt;
  VolumeOptions: string;
  Flags: QWord;
  Problem: string;
  PolicyType: string;
  PolicyAllowed: Boolean;
begin
  PolicyType := '';
  PolicyAllowed := False;
  All := False;
  Move := False;
  Verbose := False;
  FileSystemType := '';
  Options := '';
  CommandLine := TCommandLine.Create([
    CommandOption('a', 'all', False, OptionAll),
    CommandOption('t', 'types', True, OptionType),
    CommandOption('o', 'options', True, OptionOptions),
    CommandOption('v', 'verbose', False, OptionVerbose),
    CommandOption(#0, 'bind', False, OptionBind),
    CommandOption(#0, 'rbind', False, OptionRecursiveBind),
    CommandOption(#0, 'move', False, OptionMove),
    CommandOption(#0, 'make-shared', False, OptionPropagation + 0),
    CommandOption(#0, 'make-slave', False, OptionPropagation + 1),
    CommandOption(#0, 'make-private', False, OptionPropagation + 2),
    CommandOption(#0, 'make-unbindable', False, OptionPropagation + 3),
    CommandOption(#0, 'make-rshared', False, OptionPropagation + 4),
    CommandOption(#0, 'make-rslave', False, OptionPropagation + 5),
    CommandOption(#0, 'make-rprivate', False, OptionPropagation + 6),
    CommandOption(#0, 'make-runbindable', False, OptionPropagation + 7),
    CommandOption(#0, 'allow-write', True, OptionAllowWrite),
    CommandOption(#0, 'deny-write', True, OptionDenyWrite)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionAll: All := True;
      OptionBind: Options := JoinOption(Options, 'bind');
      OptionRecursiveBind: Options := JoinOption(Options, 'rbind');
      OptionMove: Move := True;
      { --make-rshared stands for the -o word rshared. }
      OptionPropagation..OptionPropagation + 7:
        Options := JoinOption(Options, PropagationWords[Code - OptionPropagation]);
      OptionType: FileSystemType := Value;
      OptionOptions: Options := JoinOption(Options, Value);
      OptionVerbose: Verbose := True;
      OptionAllowWrite, OptionDenyWrite:
        begin
          PolicyType := Value;
          PolicyAllowed := Code = OptionAllowWrite;
        end;
    end;

  if PolicyType <> '' then
  begin
    if CommandLine.OperandCount <> 0 then
      FailWithUsageHint('--allow-write and --deny-write take only the type');
    Halt(ChangeWritePolicy(PolicyType, PolicyAllowed, Verbose));
  end;

  if All then
    Halt(Ord(MountAll(Verbose) > 0));
  if CommandLine.OperandCount = 0 then
  begin
    ListMounts;
    Halt(0);
  end;
  if CommandLine.OperandCount > 2 then
    FailWithUsageHint('too many operands');
  if not SeparateMountFlags(Options, VolumeOptions, Flags, Problem) then
    FailWithUsageHint(Format('%s cannot go with the other options', [Problem]));
  if Move then
  begin
    if (Flags <> 0) or (VolumeOptions <> '') then
      FailWithUsageHint('--move takes no options');
    Flags := MountMove;
  end;
  if Flags <> 0 then
    Halt(MountWithRequest(CommandLine, VolumeOptions, Flags, Verbose));

  Source := CommandLine.Operands[0];
  Target := '';
  if CommandLine.OperandCount = 2 then
    Target := CommandLine.Operands[1]
  else if (FileSystemType = '') and (Options = '') and (Copy(Source, 1, 5) <> '/dev/') and
          (Copy(Source, 1, 9) <> '/volumes/') and (Copy(Source, 1, 6) <> 'LABEL=') then
    Halt(MountFromTable(Source));

  if Copy(Source, 1, 6) = 'LABEL=' then
  begin
    VolumeLabel := Copy(Source, 7, Length(Source));
    if not FindLabelledVolume(VolumeLabel, Source) then
      Fail(1, Format('no volume is labelled %s', [VolumeLabel]));
  end;
  Error := MountVolume(Source, Target, FileSystemType, VolumeOptions);
  if Error = ErrorReadOnly then
  begin
    if FileSystemType = '' then
      FileSystemType := TypeOfVolumeAt(Source);
    if WritePolicyNameOf(FileSystemType) <> '' then
      FailWritingNotAllowed(Source, WritePolicyNameOf(FileSystemType));
    if FileSystemType = '' then
      Fail(1, Format('cannot mount %s writable: writing its format is not allowed (mount --allow-write ' +
        'ntfs, hfsplus or apfs)', [Source]));
  end;
  if Error = ErrorInvalidArgument then
    Fail(1, Format('cannot mount %s: wrong option, type or source', [Source]));
  if Error <> ErrorNone then
    FailWithError(1, Error, Format('cannot mount %s', [Source]));
  if Verbose then
    PrintStringLine(Format('mounted %s at %s', [Source, Target]));
  CommandLine.Free;
end.
