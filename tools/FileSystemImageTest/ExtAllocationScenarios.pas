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
  Ext scenarios about where space goes (see ExtScenarios):

    bigalloc  a volume with clusters of 16 blocks of 1 KiB: blocks of a
              file in the same cluster share it (the free space drops by
              a cluster for the first only), a file cut short in the
              middle of a cluster keeps that cluster, a file of hundreds
              of clusters (an extent tree whose blocks take a cluster
              each) is cut short and another removed, giving all back
}
unit ExtAllocationScenarios;

{$mode objfpc}
{$H+}

interface

uses
  FileSystem.Types,
  ImageHarness;

procedure BigAllocationScenario(Volume: PVolume; var Outcome: TImageOutcome);

implementation

uses
  SysUtils;

const
  BlockBytes = 1024;
  ClusterBlocks = 16;
  ClusterBytes = BlockBytes * ClusterBlocks;

procedure Expect(var Outcome: TImageOutcome; Condition: Boolean; const What: string);
begin
  if Condition then
    Exit;
  WriteLn('  scenario: ', What);
  NoteOutcomeStatus(Outcome, StatusCorrupted);
end;

function FreeBytes(Volume: PVolume; var Outcome: TImageOutcome): QWord;
begin
  Result := 0;
  NoteOutcomeStatus(Outcome, Volume^.Driver^.GetFreeSpace(Volume, Result));
end;

procedure FillBlock(var Buffer: array of Byte; Block: Integer);
var
  Index: Integer;
begin
  for Index := 0 to High(Buffer) do
    Buffer[Index] := Byte((Block * 13 + Index * 3 + 1) and $FF);
end;

procedure WriteBlock(Volume: PVolume; Node: PNode; Block: Integer; var Outcome: TImageOutcome);
var
  Buffer: array[0..BlockBytes - 1] of Byte;
  Written: QWord;
begin
  FillBlock(Buffer, Block);
  NoteOutcomeStatus(Outcome, Volume^.Driver^.WriteFile(Node, QWord(Block) * BlockBytes, @Buffer[0],
    BlockBytes, Written));
end;

{ Block reads back as written (Written) or as zeros. }
procedure CheckBlock(Volume: PVolume; Node: PNode; Block: Integer; Written: Boolean; var Outcome: TImageOutcome);
var
  Buffer, Expected: array[0..BlockBytes - 1] of Byte;
  BytesRead: QWord;
begin
  NoteOutcomeStatus(Outcome, Volume^.Driver^.ReadFile(Node, QWord(Block) * BlockBytes, @Buffer[0], BlockBytes,
    BytesRead));
  if Written then
    FillBlock(Expected, Block)
  else
    FillChar(Expected, SizeOf(Expected), 0);
  Expect(Outcome, (BytesRead = BlockBytes) and CompareMem(@Buffer[0], @Expected[0], BlockBytes),
    Format('block %d reads back wrong', [Block]));
end;

procedure ExpectFree(Volume: PVolume; Expected: QWord; const When: string; var Outcome: TImageOutcome);
var
  Actual: QWord;
begin
  Actual := FreeBytes(Volume, Outcome);
  Expect(Outcome, Actual = Expected, Format('%s: %d bytes free, expected %d', [When, Actual, Expected]));
end;

procedure SharedClusters(Volume: PVolume; var Outcome: TImageOutcome);
var
  Driver: PFileSystemDriver;
  Node: PNode;
  Start: QWord;
begin
  Driver := Volume^.Driver;
  Start := FreeBytes(Volume, Outcome);
  Node := nil;
  NoteOutcomeStatus(Outcome, Driver^.CreateNode(Volume^.RootNode, 'shared.bin', NodeKindFile, nil, Node));
  if Node = nil then
    Exit;
  WriteBlock(Volume, Node, 0, Outcome);
  ExpectFree(Volume, Start - ClusterBytes, 'one block written', Outcome);
  WriteBlock(Volume, Node, 5, Outcome);
  ExpectFree(Volume, Start - ClusterBytes, 'a second block in the same cluster', Outcome);
  WriteBlock(Volume, Node, 16, Outcome);
  WriteBlock(Volume, Node, 40, Outcome);
  ExpectFree(Volume, Start - 3 * ClusterBytes, 'blocks in two more clusters', Outcome);
  CheckBlock(Volume, Node, 0, True, Outcome);
  CheckBlock(Volume, Node, 3, False, Outcome);
  CheckBlock(Volume, Node, 5, True, Outcome);
  CheckBlock(Volume, Node, 16, True, Outcome);
  CheckBlock(Volume, Node, 40, True, Outcome);
  { Cut in the middle of the first cluster: it stays, the others go. }
  NoteOutcomeStatus(Outcome, Driver^.SetFileSize(Node, 3 * BlockBytes));
  ExpectFree(Volume, Start - ClusterBytes, 'cut short to three blocks', Outcome);
  WriteBlock(Volume, Node, 1, Outcome);
  ExpectFree(Volume, Start - ClusterBytes, 'a block written back into the kept cluster', Outcome);
  CheckBlock(Volume, Node, 0, True, Outcome);
  CheckBlock(Volume, Node, 1, True, Outcome);
  Driver^.ReleaseNode(Node);
end;

{ Every other cluster gets one block: Count extents. }
procedure WriteSpreadFile(Volume: PVolume; const Name: string; Count: Integer; var Outcome: TImageOutcome;
  out Node: PNode);
var
  Index: Integer;
begin
  Node := nil;
  NoteOutcomeStatus(Outcome, Volume^.Driver^.CreateNode(Volume^.RootNode, PChar(Name), NodeKindFile, nil, Node));
  if Node = nil then
    Exit;
  for Index := 0 to Count - 1 do
    WriteBlock(Volume, Node, Index * 2 * ClusterBlocks + (Index mod ClusterBlocks), Outcome);
end;

procedure SpreadFiles(Volume: PVolume; var Outcome: TImageOutcome);
const
  Spread = 300;
  Kept = 100;
var
  Driver: PFileSystemDriver;
  Node: PNode;
  Index: Integer;
  Start, AfterFirst: QWord;
begin
  Driver := Volume^.Driver;
  Start := FreeBytes(Volume, Outcome);
  WriteSpreadFile(Volume, 'spread.bin', Spread, Outcome, Node);
  if Node = nil then
    Exit;
  AfterFirst := FreeBytes(Volume, Outcome);
  { The clusters of the data and at least one of the tree. }
  Expect(Outcome, Start - AfterFirst > QWord(Spread) * ClusterBytes, 'the extent tree took no cluster');
  for Index := 0 to Spread - 1 do
    CheckBlock(Volume, Node, Index * 2 * ClusterBlocks + (Index mod ClusterBlocks), True, Outcome);
  CheckBlock(Volume, Node, 2 * ClusterBlocks + 7, False, Outcome);
  NoteOutcomeStatus(Outcome, Driver^.SetFileSize(Node, QWord(Kept) * 2 * ClusterBytes));
  for Index := 0 to Kept - 1 do
    CheckBlock(Volume, Node, Index * 2 * ClusterBlocks + (Index mod ClusterBlocks), True, Outcome);
  Driver^.ReleaseNode(Node);

  WriteSpreadFile(Volume, 'gone.bin', Spread, Outcome, Node);
  if Node = nil then
    Exit;
  Start := FreeBytes(Volume, Outcome);
  NoteOutcomeStatus(Outcome, Driver^.RemoveNode(Volume^.RootNode, 'gone.bin', Node));
  Driver^.ReleaseNode(Node);
  Expect(Outcome, FreeBytes(Volume, Outcome) - Start > QWord(Spread) * ClusterBytes,
    'removing a file gave back less than its clusters');
end;

procedure BigAllocationScenario(Volume: PVolume; var Outcome: TImageOutcome);
begin
  SharedClusters(Volume, Outcome);
  SpreadFiles(Volume, Outcome);
  NoteOutcomeStatus(Outcome, Volume^.Driver^.Sync(Volume));
end;

end.
