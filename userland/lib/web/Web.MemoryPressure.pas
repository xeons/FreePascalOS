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
  made later show their markup. Closer still, frames navigate no more
  and stay empty (their documents, styles and images cost too). The
  top-level document always loads and runs its scripts. Like a
  browser's heavy ad intervention this is a resource limit, not a
  judgment of the frame's content.

  What is in use is what the process has committed, as its system counts
  it against the limit (ProcessMemoryQuery: thread stacks, buffers, the
  heap's free blocks too); without that, what the heap holds from the
  system.

  Past the frames' share, caches that can be made again are let go
  (the releasers registered here: media players' pictures, at most
  once a second); past seven eighths, no new media players start.
}
unit Web.MemoryPressure;

{$mode objfpc}
{$H+}

interface

type
  TProcessMemoryQuery = function: Int64;
  { Lets go of memory that can be made again (page thread). }
  TMemoryReleaser = procedure;

var
  { The bytes the process has committed (nil, or under 0: not known). }
  ProcessMemoryQuery: TProcessMemoryQuery = nil;
  { New frames run no scripts once this share (in eighths) of the limit
    is in use: the rest is for the documents and scripts already there. }
  FrameScriptShareEighths: Integer = 3;
  { Frames navigate no more (they keep their initial empty document) past
    this share. }
  FrameLoadShareEighths: Integer = 4;
  { No new media players start past this share (a player's decoders,
    pictures and threads need room the page may not have left). }
  MediaPlayerShareEighths: Integer = 7;
  { The process's memory limit in bytes (0: none known, nothing refused). }
  ProcessMemoryLimit: Int64 = 0;
  { Frame documents started without scripts so far. }
  FrameScriptsRefusedCount: Integer = 0;
  { Frame navigations not made so far. }
  FrameLoadsRefusedCount: Integer = 0;

{ The bytes the process has in use against its limit: ProcessMemoryQuery,
  or what the heap holds from the system (in use and free). }
function ProcessMemoryInUse: Int64;
{ Whether a new frame document starts without scripts (counted, and the
  first one logged). }
function RefuseFrameScripts: Boolean;
{ Whether a frame's navigation is not made (counted, the first logged). }
function RefuseFrameLoad: Boolean;
{ Whether a new media player is refused (past MediaPlayerShareEighths;
  the releasers run first). }
function RefuseMediaPlayer: Boolean;

procedure AddMemoryReleaser(Releaser: TMemoryReleaser);
{ Page thread, as often as it likes: past the frames' share the
  releasers run, at most once a second. }
procedure ReleaseMemoryWhenLow;

implementation

uses
  SysUtils,
  Js.Heap;

var
  Releasers: array of TMemoryReleaser;
  LastReleaseCheck: QWord;

function OverShare(Eighths: Integer; out InUse: Int64): Boolean;
begin
  InUse := 0;
  if ProcessMemoryLimit <= 0 then
    Exit(False);
  InUse := ProcessMemoryInUse;
  Result := InUse > ProcessMemoryLimit * Eighths div 8;
end;

procedure LogFirst(Count: Integer; const What: string; InUse: Int64);
begin
  if Count = 1 then
    WriteLn(ErrOutput, '[memory] ', What, ': ', InUse div (1024 * 1024), ' of ',
      ProcessMemoryLimit div (1024 * 1024), ' MiB in use (heap ', GetFPCHeapStatus.CurrHeapSize div (1024 * 1024),
      ' MiB)');
end;

function RefuseFrameLoad: Boolean;
var
  InUse: Int64;
begin
  Result := OverShare(FrameLoadShareEighths, InUse);
  if not Result then
    Exit;
  Inc(FrameLoadsRefusedCount);
  LogFirst(FrameLoadsRefusedCount, 'frames navigate no more', InUse);
end;

function ProcessMemoryInUse: Int64;
begin
  Result := -1;
  if Assigned(ProcessMemoryQuery) then
    Result := ProcessMemoryQuery();
  if Result < 0 then
    Result := GetFPCHeapStatus.CurrHeapSize;
end;

function RefuseFrameScripts: Boolean;
var
  InUse: Int64;
begin
  Result := OverShare(FrameScriptShareEighths, InUse);
  if not Result then
    Exit;
  Inc(FrameScriptsRefusedCount);
  LogFirst(FrameScriptsRefusedCount, 'new frames start without scripts', InUse);
end;

procedure AddMemoryReleaser(Releaser: TMemoryReleaser);
begin
  SetLength(Releasers, Length(Releasers) + 1);
  Releasers[High(Releasers)] := Releaser;
end;

procedure RunReleasers;
var
  Index: Integer;
begin
  for Index := 0 to High(Releasers) do
    Releasers[Index]();
end;

procedure ReleaseMemoryWhenLow;
var
  Now: QWord;
  InUse: Int64;
begin
  if (ProcessMemoryLimit <= 0) or (Length(Releasers) = 0) then
    Exit;
  Now := GetTickCount64;
  if Now - LastReleaseCheck < 1000 then
    Exit;
  LastReleaseCheck := Now;
  if OverShare(FrameScriptShareEighths, InUse) then
    RunReleasers;
end;

function RefuseMediaPlayer: Boolean;
var
  InUse: Int64;
begin
  if not OverShare(FrameScriptShareEighths, InUse) then
    Exit(False);
  RunReleasers;
  Result := OverShare(MediaPlayerShareEighths, InUse);
  if Result then
    WriteLn(ErrOutput, '[memory] a media player was not started: ', InUse div (1024 * 1024), ' of ',
      ProcessMemoryLimit div (1024 * 1024), ' MiB in use');
end;

{ Script heaps collect before they take more than a third of what is
  left under the process's limit (at least 8 MiB): the garbage between
  collections is memory the documents, images and the other heaps
  need. }
function ScriptCollectionRoom(Live: Int64): Int64;
const
  SmallestRoom = 8 * 1024 * 1024;
begin
  if ProcessMemoryLimit <= 0 then
    Exit(0);
  Result := (ProcessMemoryLimit - ProcessMemoryInUse) div 3;
  if Result < SmallestRoom then
    Result := SmallestRoom;
end;

initialization
  JsCollectionRoomQuery := @ScriptCollectionRoom;

end.
