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
  The rows of the Start menu's program pane, in its three views: the
  programs (pinned ones, a separator, the frequent ones), All Programs
  (folders and, inline under an open one, their programs) and the
  search's results (a heading for each group, its results, then "See
  more results"). Desktop.StartRowBuilder makes them;
  Desktop.StartProgramPane shows them.
}
unit Desktop.StartRows;

{$mode objfpc}
{$H+}

interface

type
  TStartRowKind = (StartRowProgram, StartRowSeparator, StartRowFolder, StartRowHeading, StartRowResult,
    StartRowSeeMore, StartRowMessage);

  TStartRow = record
    Kind: TStartRowKind;
    Caption: string;
    { The icon drawn (a theme name or an icon file's path), and the
      theme's name to fall back on. }
    IconName: string;
    FallbackIcon: string;
    { A program's command (programs, All Programs' programs, programs
      found), '' otherwise. }
    Command: string;
    { What a result opens (Desktop.StartTargets). }
    Target: string;
    { A folder's name (All Programs). }
    Folder: string;
    { Steps in (a program in an open folder). }
    Depth: LongInt;
    Expanded: Boolean;
    { Newly installed (or a folder holding such a program). }
    Highlighted: Boolean;
    { Pinned to the top of the menu (the first rows of the programs). }
    Pinned: Boolean;
    { Has a recent item list: an arrow at its right opens it. }
    HasList: Boolean;
  end;
  TStartRows = array of TStartRow;

  TStartPaneView = (PaneViewPrograms, PaneViewAllPrograms, PaneViewSearch);

{ Rows that can be pointed at and chosen (not separators, headings or
  messages). }
function IsChoosableRow(Kind: TStartRowKind): Boolean;
{ How many rows at the top are pinned. }
function PinnedRowCount(const Rows: TStartRows): LongInt;

implementation

function IsChoosableRow(Kind: TStartRowKind): Boolean;
begin
  Result := Kind in [StartRowProgram, StartRowFolder, StartRowResult, StartRowSeeMore];
end;

function PinnedRowCount(const Rows: TStartRows): LongInt;
begin
  Result := 0;
  while (Result < Length(Rows)) and Rows[Result].Pinned do
    Inc(Result);
end;

end.
