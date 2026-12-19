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
  Whether formats that are read-only by default may be written.

  Some drivers can write their format but are not trusted to by default:
  the formats of other systems, known from their documentation and
  other implementations rather than their makers' (NTFS; APFS and HFS+
  later). Such a driver sets TFileSystemDriver.IsReadOnlyByDefault, and
  its volumes are mounted read-only unless writing is allowed for it,
  by either

    the kernel option   fswrite=NAME[,NAME...] (or fswrite=all), NAME a
                        driver's name as mount shows the type (ntfs)
    the setting         FileSystems/NAME/AllowWrite = true in the
                        system's settings (/etc/settings), which the
                        settings service hands to the kernel when it
                        starts (CallMountVolume with MountWritePolicy;
                        "mount --allow-write NAME" does the same until
                        the next boot)

  Without either a volume is mounted read-only quietly; asking for
  writing explicitly (mount -o rw, a remount rw) is refused
  (FileSystem.Volumes). Allowing writing later makes the volumes held
  read-only this way writable at once; denying it again leaves mounted
  volumes as they are.
}
unit FileSystem.WritePolicy;

{$mode objfpc}

interface

uses
  FileSystem.Types;

const
  { Formats whose policy the settings can set at once. }
  MaximumWritePolicies = 8;
  WritePolicyNameLength = 16;
  WriteOptionName = 'fswrite';

procedure InitializeWritePolicy;

{ Whether Driver's volumes may be written. True for every driver not
  read-only by default. }
function WritingAllowed(Driver: PFileSystemDriver): Boolean;

{ Records the setting for the driver called Name (case ignored). }
procedure SetWritingAllowed(Name: PChar; Allowed: Boolean);

{ Whether Name (case ignored) names Driver. }
function DriverHasName(Driver: PFileSystemDriver; Name: PChar): Boolean;

implementation

uses
  Kernel.Mutex,
  Kernel.Options,
  Runtime.Text;

type
  TWritePolicy = record
    Name: array[0..WritePolicyNameLength - 1] of Char;
    Allowed: Boolean;
  end;

var
  Policies: array[0..MaximumWritePolicies - 1] of TWritePolicy;
  PolicyCount: Integer;
  PolicyLock: TMutex;

function LowerCase(Character: Char): Char; inline;
begin
  if (Character >= 'A') and (Character <= 'Z') then
    Result := Char(Ord(Character) + 32)
  else
    Result := Character;
end;

{ Whether First (Count characters) equals Second ignoring case. }
function SameName(First: PChar; Count: PtrUInt; Second: PChar): Boolean;
var
  Index: PtrUInt;
begin
  for Index := 0 to Count do
  begin
    if Index = Count then
      Exit(Second[Index] = #0);
    if (Second[Index] = #0) or (LowerCase(First[Index]) <> LowerCase(Second[Index])) then
      Exit(False);
  end;
  Result := False;
end;

function DriverHasName(Driver: PFileSystemDriver; Name: PChar): Boolean;
begin
  Result := (Driver <> nil) and (Driver^.Name <> nil) and SameName(Name, TextLength(Name), Driver^.Name);
end;

{ fswrite=NAME[,NAME...] or fswrite=all names the driver. }
function OptionAllows(Driver: PFileSystemDriver): Boolean;
var
  Value: array[0..127] of Char;
  Start: PtrUInt;
  Finish: PtrUInt;
begin
  Result := False;
  if not GetKernelOptionValue(WriteOptionName, @Value[0], SizeOf(Value)) then
    Exit;
  Start := 0;
  while Value[Start] <> #0 do
  begin
    Finish := Start;
    while (Value[Finish] <> #0) and (Value[Finish] <> ',') do
      Inc(Finish);
    if SameName(@Value[Start], Finish - Start, 'all') or SameName(@Value[Start], Finish - Start, Driver^.Name) then
      Exit(True);
    Start := Finish;
    if Value[Start] = ',' then
      Inc(Start);
  end;
end;

procedure InitializeWritePolicy;
begin
  PolicyCount := 0;
  InitializeMutex(PolicyLock);
end;

function SettingAllows(Driver: PFileSystemDriver): Boolean;
var
  Index: Integer;
begin
  Result := False;
  AcquireMutex(PolicyLock);
  for Index := 0 to PolicyCount - 1 do
    if SameName(@Policies[Index].Name[0], TextLength(@Policies[Index].Name[0]), Driver^.Name) then
      Result := Policies[Index].Allowed;
  ReleaseMutex(PolicyLock);
end;

function WritingAllowed(Driver: PFileSystemDriver): Boolean;
begin
  if not Driver^.IsReadOnlyByDefault then
    Exit(True);
  Result := OptionAllows(Driver) or SettingAllows(Driver);
end;

procedure SetWritingAllowed(Name: PChar; Allowed: Boolean);
var
  Index: Integer;
begin
  AcquireMutex(PolicyLock);
  Index := 0;
  while (Index < PolicyCount) and
        not SameName(@Policies[Index].Name[0], TextLength(@Policies[Index].Name[0]), Name) do
    Inc(Index);
  if Index = PolicyCount then
  begin
    if PolicyCount < MaximumWritePolicies then
    begin
      CopyText(@Policies[Index].Name[0], Name, WritePolicyNameLength);
      Inc(PolicyCount);
    end
    else
      Index := -1;
  end;
  if Index >= 0 then
    Policies[Index].Allowed := Allowed;
  ReleaseMutex(PolicyLock);
end;

end.
