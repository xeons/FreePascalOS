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
  Disk quotas on ext4 volumes with the quota feature: what each user,
  group and project (the project feature: an id in every inode) uses,
  kept in the quota files (FileSystem.Ext.QuotaFile) as e2fsck counts
  it, and the limits there enforced.

  Charged are the inodes in use from the first ordinary one on, and the
  root, but not the quota files, the orphan file or extended attribute
  value inodes: one inode each, and the space their i_blocks gives (the
  clusters they own, tree and attribute blocks included).

  Use goes up and down with the change that causes it (written with it,
  in the same transaction). New inodes and new data blocks are checked
  first: past a hard limit, or past a soft limit once its grace time is
  over, they are refused (StatusNoSpace, as there is no status of its
  own). Crossing a soft limit starts its grace time; coming back under
  it stops it. Blocks for the extent tree and attributes, and changes
  of owner, are charged without a check.
}
unit FileSystem.Ext.Quota;

{$mode objfpc}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.Volume,
  FileSystem.Ext.QuotaFile;

type
  { The user, group and project of an inode. }
  TQuotaIds = array[0..QuotaKindCount - 1] of LongWord;

{ Opens the quota files of a volume that is written; StatusCorrupted
  (the volume then is not written) if one is damaged. }
function OpenQuotas(Volume: PVolume): TFileSystemStatus;
procedure CloseQuotas(Volume: PVolume);

{ Whether Node's use counts towards the quotas, and the ids it counts for. }
function NodeIsCharged(Node: PExtNode): Boolean;
procedure QuotaIdsOf(Node: PExtNode; out Ids: TQuotaIds);
function ProjectIdOf(Node: PExtNode): LongWord;
procedure SetProjectId(Node: PExtNode; ProjectId: LongWord);

{ A name of Node may go into Directory as far as projects go: a folder
  that hands its project down takes only its project's inodes (a move
  elsewhere is a copy, as between volumes). }
function ProjectAccepts(Directory, Node: PExtNode): Boolean;

{ May the ids use Space more bytes and Inodes more inodes? StatusNoSpace
  if a limit forbids it. }
function CheckQuota(Volume: PVolume; const Ids: TQuotaIds; Space: QWord; Inodes: QWord): TFileSystemStatus;
{ Adds the deltas to the ids' use. }
function ChargeQuota(Volume: PVolume; const Ids: TQuotaIds; SpaceDelta, InodeDelta: Int64): TFileSystemStatus;

{ The same for a node (nothing for nodes that are not charged). }
function CheckNodeSpace(Node: PExtNode; Space: QWord): TFileSystemStatus;
function ChargeNode(Node: PExtNode; SpaceDelta, InodeDelta: Int64): TFileSystemStatus;
{ Moves Node's use to the owner and group it is about to get. }
function TransferNodeQuota(Node: PExtNode; NewOwner, NewGroup: LongWord): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  FileSystem.Ext.Structures;

const
  SuperblockUserQuotaInode = $240;
  SuperblockGroupQuotaInode = $244;
  SuperblockProjectQuotaInode = $26C;
  SuperblockOrphanFileInode = $280;
  InodeProjectIdOffset = $9C;
  InodeFlagAttributeValueInode = $00200000;
  RootInode = 2;
  CompatibleOrphanFileFeature = $1000;

type
  PQuotas = ^TQuotas;
  TQuotas = record
    Files: array[0..QuotaKindCount - 1] of PQuotaFile;
    { Hidden inodes that are never charged. }
    Uncharged: array[0..3] of LongWord;
    { The last record used of each kind. }
    CachedId: array[0..QuotaKindCount - 1] of LongWord;
    CachedOffset: array[0..QuotaKindCount - 1] of QWord;
  end;

function QuotasOf(Volume: PVolume): PQuotas;
begin
  Result := PQuotas(PExtVolume(Volume^.DriverData)^.Quotas);
end;

function OpenQuotas(Volume: PVolume): TFileSystemStatus;
var
  Ext: PExtVolume;
  Quotas: PQuotas;
  Numbers: array[0..QuotaKindCount - 1] of LongWord;
  Kind: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  Ext^.Quotas := nil;
  if (Ext^.FeatureReadOnlyCompatible and ReadOnlyCompatibleQuota) = 0 then
    Exit(StatusSuccess);
  Quotas := PQuotas(AllocateZeroedKernelMemory(SizeOf(TQuotas)));
  if Quotas = nil then
    Exit(StatusOutOfMemory);
  if not ExtRead(Volume, SuperblockOffset + SuperblockUserQuotaInode, 4, @Numbers[QuotaKindUser]) or
     not ExtRead(Volume, SuperblockOffset + SuperblockGroupQuotaInode, 4, @Numbers[QuotaKindGroup]) or
     not ExtRead(Volume, SuperblockOffset + SuperblockProjectQuotaInode, 4, @Numbers[QuotaKindProject]) or
     not ExtRead(Volume, SuperblockOffset + SuperblockOrphanFileInode, 4, @Quotas^.Uncharged[3]) then
  begin
    FreeKernelMemory(Quotas);
    Exit(StatusIoError);
  end;
  { Project ids live in the inodes only with the project feature. }
  if (Ext^.FeatureReadOnlyCompatible and ReadOnlyCompatibleProjectQuota) = 0 then
    Numbers[QuotaKindProject] := 0;
  if (Ext^.FeatureCompatible and CompatibleOrphanFileFeature) = 0 then
    Quotas^.Uncharged[3] := 0;
  Ext^.Quotas := Quotas;
  Result := StatusSuccess;
  for Kind := 0 to QuotaKindCount - 1 do
  begin
    Quotas^.Uncharged[Kind] := Numbers[Kind];
    if (Numbers[Kind] <> 0) and (Result = StatusSuccess) then
      Result := OpenQuotaFile(Volume, Numbers[Kind], Kind, Quotas^.Files[Kind]);
  end;
  if Result <> StatusSuccess then
    CloseQuotas(Volume);
end;

procedure CloseQuotas(Volume: PVolume);
var
  Ext: PExtVolume;
  Quotas: PQuotas;
  Kind: LongWord;
begin
  Ext := PExtVolume(Volume^.DriverData);
  if (Ext = nil) or (Ext^.Quotas = nil) then
    Exit;
  Quotas := PQuotas(Ext^.Quotas);
  for Kind := 0 to QuotaKindCount - 1 do
    CloseQuotaFile(Quotas^.Files[Kind]);
  FreeKernelMemory(Quotas);
  Ext^.Quotas := nil;
end;

{ --- Inodes ----------------------------------------------------------------- }

function NodeIsCharged(Node: PExtNode): Boolean;
var
  Quotas: PQuotas;
  Index: Integer;
begin
  Quotas := QuotasOf(Node^.Common.Volume);
  if Quotas = nil then
    Exit(False);
  if (Node^.InodeNumber <> RootInode) and
     (Node^.InodeNumber < ExtVolumeOf(@Node^.Common)^.FirstNonReservedInode) then
    Exit(False);
  for Index := 0 to High(Quotas^.Uncharged) do
    if Node^.InodeNumber = Quotas^.Uncharged[Index] then
      Exit(False);
  Result := (InodeRecord(Node)^.Flags and InodeFlagAttributeValueInode) = 0;
end;

function ProjectIdOf(Node: PExtNode): LongWord;
var
  Ext: PExtVolume;
begin
  Ext := ExtVolumeOf(@Node^.Common);
  Result := 0;
  if ((Ext^.FeatureReadOnlyCompatible and ReadOnlyCompatibleProjectQuota) <> 0) and
     InodeHasField(Node, InodeProjectIdOffset) then
    Result := PLongWord(@Node^.InodeBytes[InodeProjectIdOffset])^;
end;

procedure SetProjectId(Node: PExtNode; ProjectId: LongWord);
begin
  if InodeHasField(Node, InodeProjectIdOffset) then
    PLongWord(@Node^.InodeBytes[InodeProjectIdOffset])^ := ProjectId;
end;

procedure QuotaIdsOf(Node: PExtNode; out Ids: TQuotaIds);
var
  Inode: PInode;
begin
  Inode := InodeRecord(Node);
  Ids[QuotaKindUser] := Inode^.UserId or (LongWord(Inode^.UserIdHigh) shl 16);
  Ids[QuotaKindGroup] := Inode^.GroupId or (LongWord(Inode^.GroupIdHigh) shl 16);
  Ids[QuotaKindProject] := ProjectIdOf(Node);
end;

function ProjectAccepts(Directory, Node: PExtNode): Boolean;
begin
  Result := ((InodeRecord(Directory)^.Flags and InodeFlagProjectInherit) = 0) or
    (ProjectIdOf(Directory) = ProjectIdOf(Node));
end;

{ --- Records ------------------------------------------------------------------ }

{ Where the record of Id is (made if Create and there is none; 0 if
  there is none and not Create). }
function LocateRecord(Quotas: PQuotas; Kind: LongWord; Id: LongWord; Create: Boolean;
  out Offset: QWord): TFileSystemStatus;
begin
  if (Quotas^.CachedOffset[Kind] <> 0) and (Quotas^.CachedId[Kind] = Id) then
  begin
    Offset := Quotas^.CachedOffset[Kind];
    Exit(StatusSuccess);
  end;
  Result := FindQuotaRecord(Quotas^.Files[Kind], Id, Offset);
  if (Result = StatusSuccess) and (Offset = 0) and Create then
    Result := AddQuotaRecord(Quotas^.Files[Kind], Id, Offset);
  if (Result = StatusSuccess) and (Offset <> 0) then
  begin
    Quotas^.CachedId[Kind] := Id;
    Quotas^.CachedOffset[Kind] := Offset;
  end;
end;

{ Use plus Delta, never below zero. }
function Added(Value: QWord; Delta: Int64): QWord;
begin
  if (Delta < 0) and (QWord(-Delta) > Value) then
    Result := 0
  else
    Result := QWord(Int64(Value) + Delta);
end;

{ Would Use more than Wanted break a limit? The soft limit counts once its
  grace time (GraceEnds, 0 when not running) is over. }
function LimitForbids(Use, Wanted, HardLimit, SoftLimit, GraceEnds: QWord; Now: Int64): Boolean;
begin
  if Wanted = 0 then
    Exit(False);
  if Use + Wanted < Use then
    Exit(True);
  Result := ((HardLimit <> 0) and (Use + Wanted > HardLimit)) or
    ((SoftLimit <> 0) and (Use + Wanted > SoftLimit) and (GraceEnds <> 0) and (Now >= Int64(GraceEnds)));
end;

function CheckQuota(Volume: PVolume; const Ids: TQuotaIds; Space: QWord; Inodes: QWord): TFileSystemStatus;
var
  Quotas: PQuotas;
  Kind: LongWord;
  Offset: QWord;
  QuotaRecord: TQuotaRecord;
  Now: Int64;
begin
  Quotas := QuotasOf(Volume);
  if (Quotas = nil) or ((Space = 0) and (Inodes = 0)) then
    Exit(StatusSuccess);
  Now := CurrentWallClockTime;
  for Kind := 0 to QuotaKindCount - 1 do
  begin
    if Quotas^.Files[Kind] = nil then
      Continue;
    Result := LocateRecord(Quotas, Kind, Ids[Kind], False, Offset);
    if Result <> StatusSuccess then
      Exit;
    { No record, no limits. }
    if Offset = 0 then
      Continue;
    Result := ReadQuotaRecord(Quotas^.Files[Kind], Offset, QuotaRecord);
    if Result <> StatusSuccess then
      Exit;
    { Limits on space are in blocks of 1 KiB; use is in bytes. }
    if LimitForbids(QuotaRecord.Space, Space, QuotaRecord.SpaceHardLimit * QuotaLimitUnit,
         QuotaRecord.SpaceSoftLimit * QuotaLimitUnit, QuotaRecord.SpaceGraceEnds, Now) or
       LimitForbids(QuotaRecord.Inodes, Inodes, QuotaRecord.InodeHardLimit, QuotaRecord.InodeSoftLimit,
         QuotaRecord.InodeGraceEnds, Now) then
      Exit(StatusNoSpace);
  end;
  Result := StatusSuccess;
end;

{ Starts the grace time when Use is past a soft limit, stops it when it
  is not. }
procedure UpdateGrace(Use, SoftLimit: QWord; var GraceEnds: QWord; Grace: LongWord; Now: Int64);
begin
  if (SoftLimit <> 0) and (Use > SoftLimit) then
  begin
    if (GraceEnds = 0) and (Now >= 0) then
      GraceEnds := QWord(Now) + Grace;
  end
  else
    GraceEnds := 0;
end;

function ChargeQuota(Volume: PVolume; const Ids: TQuotaIds; SpaceDelta, InodeDelta: Int64): TFileSystemStatus;
var
  Quotas: PQuotas;
  Kind: LongWord;
  Offset: QWord;
  QuotaRecord: TQuotaRecord;
  QuotaFile: PQuotaFile;
  Now: Int64;
  Status: TFileSystemStatus;
begin
  Quotas := QuotasOf(Volume);
  Result := StatusSuccess;
  if (Quotas = nil) or ((SpaceDelta = 0) and (InodeDelta = 0)) then
    Exit;
  Now := CurrentWallClockTime;
  for Kind := 0 to QuotaKindCount - 1 do
  begin
    QuotaFile := Quotas^.Files[Kind];
    if QuotaFile = nil then
      Continue;
    Status := LocateRecord(Quotas, Kind, Ids[Kind], True, Offset);
    if Status = StatusSuccess then
      Status := ReadQuotaRecord(QuotaFile, Offset, QuotaRecord);
    if Status = StatusSuccess then
    begin
      QuotaRecord.Space := Added(QuotaRecord.Space, SpaceDelta);
      QuotaRecord.Inodes := Added(QuotaRecord.Inodes, InodeDelta);
      UpdateGrace(QuotaRecord.Space, QuotaRecord.SpaceSoftLimit * QuotaLimitUnit, QuotaRecord.SpaceGraceEnds,
        QuotaFile^.SpaceGrace, Now);
      UpdateGrace(QuotaRecord.Inodes, QuotaRecord.InodeSoftLimit, QuotaRecord.InodeGraceEnds,
        QuotaFile^.InodeGrace, Now);
      Status := WriteQuotaRecord(QuotaFile, Offset, QuotaRecord);
    end;
    { The other kinds are still charged. }
    if Status <> StatusSuccess then
    begin
      Quotas^.CachedOffset[Kind] := 0;
      Result := Status;
    end;
  end;
end;

{ --- Nodes ------------------------------------------------------------------- }

function CheckNodeSpace(Node: PExtNode; Space: QWord): TFileSystemStatus;
var
  Ids: TQuotaIds;
begin
  if not NodeIsCharged(Node) then
    Exit(StatusSuccess);
  QuotaIdsOf(Node, Ids);
  Result := CheckQuota(Node^.Common.Volume, Ids, Space, 0);
end;

function ChargeNode(Node: PExtNode; SpaceDelta, InodeDelta: Int64): TFileSystemStatus;
var
  Ids: TQuotaIds;
begin
  if not NodeIsCharged(Node) then
    Exit(StatusSuccess);
  QuotaIdsOf(Node, Ids);
  Result := ChargeQuota(Node^.Common.Volume, Ids, SpaceDelta, InodeDelta);
end;

function TransferNodeQuota(Node: PExtNode; NewOwner, NewGroup: LongWord): TFileSystemStatus;
var
  OldIds, NewIds: TQuotaIds;
  Space: Int64;
begin
  if not NodeIsCharged(Node) then
    Exit(StatusSuccess);
  QuotaIdsOf(Node, OldIds);
  NewIds := OldIds;
  NewIds[QuotaKindUser] := NewOwner;
  NewIds[QuotaKindGroup] := NewGroup;
  if (NewIds[QuotaKindUser] = OldIds[QuotaKindUser]) and (NewIds[QuotaKindGroup] = OldIds[QuotaKindGroup]) then
    Exit(StatusSuccess);
  Space := Int64(AllocatedBytesOf(Node));
  { (The project's use goes out and comes back the same.) }
  Result := ChargeQuota(Node^.Common.Volume, OldIds, -Space, -1);
  if Result = StatusSuccess then
    Result := ChargeQuota(Node^.Common.Volume, NewIds, Space, 1);
end;

end.
