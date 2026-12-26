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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}


{
  Safely removing a device (devices eject, Device Manager's Eject), the
  user side of DeviceActionEject, as udisks' power-off: the volumes
  mounted from its disks (the action's impact lists them) are
  unmounted, bind mounts and the innermost first, everything written
  out (sync), then the kernel flushes the disks' caches, stops the
  drivers with a shutdown and powers a hot plug slot off. A volume
  that will not unmount (in use) stops it: the text says which.
}
unit Sys.SafeRemoval;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Abi.SystemCalls;

{ The volume names the impact lists as mounted ("/volumes/NAME on
  disk1p1" gives NAME). }
function MountedVolumesOf(constref Action: TAbiDeviceAction): TStringList;
{ Unmounts each mount of those volumes; '' when all went, else what
  stayed and why. Unmounted gets the mount points that went. }
function UnmountVolumesForRemoval(constref Action: TAbiDeviceAction; Unmounted: TStrings): string;

implementation

uses
  SysUtils,
  Sys.Mounts,
  Sys.Kernel,
  Sys.Errors;

function FieldText(const Field: array of Char): string;
begin
  Result := StrPas(PChar(@Field[0]));
end;

function MountedVolumesOf(constref Action: TAbiDeviceAction): TStringList;
var
  Index: Integer;
  Text: string;
  Start, Stop: Integer;
begin
  Result := TStringList.Create;
  Result.Duplicates := dupIgnore;
  Result.Sorted := True;
  for Index := 0 to Integer(Action.UserCount) - 1 do
    if Action.Users[Index].Kind = DeviceUserMountedVolume then
    begin
      Text := FieldText(Action.Users[Index].Text);
      Start := Pos('/volumes/', Text);
      if Start = 0 then
        Continue;
      Inc(Start, Length('/volumes/'));
      Stop := Pos(' on ', Text);
      if Stop = 0 then
        Stop := Length(Text) + 1;
      Result.Add(Copy(Text, Start, Stop - Start));
    end;
end;

function UnmountVolumesForRemoval(constref Action: TAbiDeviceAction; Unmounted: TStrings): string;
var
  Volumes: TStringList;
  Points: TStringList;
  Description: TMountDescription;
  Index: Integer;
  Error: LongInt;
begin
  Result := '';
  Volumes := MountedVolumesOf(Action);
  Points := TStringList.Create;
  try
    if Volumes.Count = 0 then
      Exit;
    Index := 0;
    while GetMountDescription(Index, Description) do
    begin
      if (Volumes.IndexOf(Description.Name) >= 0) or
         (Volumes.IndexOf(ExtractFileName(ExcludeTrailingPathDelimiter(Description.MountPoint))) >= 0) and
         (Copy(Description.MountPoint, 1, Length('/volumes/')) = '/volumes/') then
        Points.Add(Description.MountPoint);
      Inc(Index);
    end;
    KernelSync;
    { The innermost (longest) first: a mount inside another goes before it. }
    Points.Sort;
    for Index := Points.Count - 1 downto 0 do
    begin
      Error := UnmountVolume(Points[Index], False);
      if Error = ErrorNone then
        Unmounted.Add(Points[Index])
      else if Result = '' then
        Result := Format('%s could not be unmounted (%s): a program uses it', [Points[Index],
          StrPas(ErrorMessage(Error))]);
    end;
    KernelSync;
  finally
    Points.Free;
    Volumes.Free;
  end;
end;

end.
