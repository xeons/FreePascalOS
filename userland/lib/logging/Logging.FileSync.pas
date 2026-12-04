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
  Making what was written to a journal's file reach the disk: the
  kernel's CallSyncHandle on FreePascalOS, fsync on the host the tests
  run on (tools/LoggingTest).
}
unit Logging.FileSync;

{$mode objfpc}
{$H+}

interface

{ Waits until what was written through Handle (a SysUtils file handle)
  is on the disk; False if it could not be. }
function SyncFileHandle(Handle: THandle): Boolean;

implementation

{$ifdef FREEPASCALOS}
uses
  Abi.SystemCalls,
  Sys.Files;

function SyncFileHandle(Handle: THandle): Boolean;
begin
  Result := SyncFile(Int64(Handle), True) = ErrorNone;
end;
{$else}
uses
  Unix;

function SyncFileHandle(Handle: THandle): Boolean;
begin
  Result := FpFsync(Handle) = 0;
end;
{$endif}

end.
