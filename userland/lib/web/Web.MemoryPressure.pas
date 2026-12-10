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
  The memory a process running pages may use, and what it gives up when
  close to it.

  A content process has a fixed memory limit (its sandbox). Every frame
  with scripts costs a realm (its built-ins, platform objects and the
  code it loads), and a page full of nested ad frames can need more
  realms than fit. Rather than run out (the process dies and the tab
  with it), a process that has used most of its memory starts new frame
  documents without scripts, as a frame sandboxed without allow-scripts
  is: the page and the frames already running go on, and the frames
  made later show their markup. The top-level document always runs its
  scripts. Like a browser's heavy ad intervention this is a resource
  limit, not a judgment of the frame's content.
}
unit Web.MemoryPressure;

{$mode objfpc}
{$H+}

interface

const
  { New frames run no scripts once this share (in eighths) of the limit
    is in use: the rest is for the documents and scripts already there. }
  FrameScriptShareEighths = 4;

var
  { The process's memory limit in bytes (0: none known, nothing refused). }
  ProcessMemoryLimit: Int64 = 0;
  { Frame documents started without scripts so far. }
  FrameScriptsRefusedCount: Integer = 0;

{ The bytes the process's heap has in use. }
function ProcessMemoryInUse: Int64;
{ Whether a new frame document starts without scripts (counted, and the
  first one logged). }
function RefuseFrameScripts: Boolean;

implementation

function ProcessMemoryInUse: Int64;
begin
  Result := GetFPCHeapStatus.CurrHeapUsed;
end;

function RefuseFrameScripts: Boolean;
var
  InUse: Int64;
begin
  Result := False;
  if ProcessMemoryLimit <= 0 then
    Exit;
  InUse := ProcessMemoryInUse;
  if InUse <= ProcessMemoryLimit div 8 * FrameScriptShareEighths then
    Exit;
  Result := True;
  Inc(FrameScriptsRefusedCount);
  if FrameScriptsRefusedCount = 1 then
    WriteLn(ErrOutput, '[memory] new frames start without scripts: ', InUse div (1024 * 1024), ' of ',
      ProcessMemoryLimit div (1024 * 1024), ' MiB in use');
end;

end.
