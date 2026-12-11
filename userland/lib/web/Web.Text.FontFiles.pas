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
  Installed font files mapped read-only instead of read into the heap.

  The fallback fonts are big (a CJK collection is tens of megabytes, the
  colour emoji ten) and a page that shows a few such characters made
  each content process keep a heap copy of them. Mapped shared and
  read-only, their pages are the file cache's: they do not count against
  the process's commit limit and every process shares them. Where
  mapping is not available MapFontFile says so and the caller reads the
  file.
}
unit Web.Text.FontFiles;

{$mode objfpc}
{$H+}

interface

{ Maps the whole file at Path; False when it cannot (then nothing is
  mapped). }
function MapFontFile(const Path: string; out Data: PByte; out Size: QWord): Boolean;
{ Unmaps what MapFontFile gave. }
procedure ReleaseFontFile(Data: PByte; Size: QWord);

implementation

uses
  {$ifdef FREEPASCALOS}
  Abi.SystemCalls,
  Sys.Files,
  Sys.Memory;
  {$else}
  {$ifdef LINUX}
  BaseUnix;
  {$else}
  SysUtils;
  {$endif}
  {$endif}

{$ifdef FREEPASCALOS}
function MapFontFile(const Path: string; out Data: PByte; out Size: QWord): Boolean;
var
  Handle: Int64;
  Information: TFileInformation;
  Address: Pointer;
begin
  Data := nil;
  Size := 0;
  Result := False;
  Handle := OpenFile(PChar(Path), OpenRead);
  if Handle < 0 then
    Exit;
  try
    if (GetHandleInformation(Handle, Information) <> 0) or (Information.SizeInBytes = 0) or
       (MapFile(Handle, 0, Information.SizeInBytes, 0, Address) <> 0) then
      Exit;
    Data := Address;
    Size := Information.SizeInBytes;
    Result := True;
  finally
    CloseFile(Handle);
  end;
end;

procedure ReleaseFontFile(Data: PByte; Size: QWord);
begin
  if Data <> nil then
    ReleaseMemory(Data);
end;
{$else}
{$ifdef LINUX}
function MapFontFile(const Path: string; out Data: PByte; out Size: QWord): Boolean;
var
  Handle: cint;
  Status: Stat;
  Address: Pointer;
begin
  Data := nil;
  Size := 0;
  Result := False;
  Handle := FpOpen(Path, O_RDONLY);
  if Handle < 0 then
    Exit;
  try
    if (FpFStat(Handle, Status) <> 0) or (Status.st_size <= 0) then
      Exit;
    Address := FpMmap(nil, Status.st_size, PROT_READ, MAP_SHARED, Handle, 0);
    if (Address = nil) or (Address = MAP_FAILED) then
      Exit;
    Data := Address;
    Size := Status.st_size;
    Result := True;
  finally
    FpClose(Handle);
  end;
end;

procedure ReleaseFontFile(Data: PByte; Size: QWord);
begin
  if Data <> nil then
    FpMunmap(Data, Size);
end;
{$else}
function MapFontFile(const Path: string; out Data: PByte; out Size: QWord): Boolean;
begin
  Data := nil;
  Size := 0;
  Result := False;
end;

procedure ReleaseFontFile(Data: PByte; Size: QWord);
begin
end;
{$endif}
{$endif}

end.
