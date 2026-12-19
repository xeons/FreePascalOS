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
  The AMD GPU's IP discovery binary (docs/architecture/amd-graphics.md, "Chip facts come
  from IP discovery"): what IP blocks the chip has, their versions and
  the base addresses of their register segments, which instances are
  harvested (fused off), and the GC table's shader engine counts and
  cache sizes. Pure: it parses bytes already read (AmdGpu.DiscoveryRead
  reads them from VRAM), so it is tested on the host
  (tools/AmdGpuLogicTest).

  Every offset in the binary is checked against its size before it is
  followed, and the signatures and byte-sum checksums of the binary and
  of each table must match: a damaged binary is refused, never walked.

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_discovery.c
  (amdgpu_discovery_init, amdgpu_discovery_table_check,
  amdgpu_discovery_reg_base_init, amdgpu_discovery_read_from_harvest_table,
  amdgpu_discovery_get_gfx_info) and the layouts of
  drivers/gpu/drm/amd/include/discovery.h and soc15_hw_ip.h, which carry
  this notice:

  Copyright 2018 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.Discovery;

{$mode objfpc}

interface

const
  { Where the binary is: this far below the top of VRAM, at most this
    long (DISCOVERY_TMR_OFFSET, DISCOVERY_TMR_SIZE). }
  AmdDiscoveryOffsetFromTop = 64 * 1024;
  AmdDiscoveryBytes = 10 * 1024;

  AmdDiscoveryBinarySignature = $28211407;
  AmdDiscoveryTableSignature = $53445049;  { "IPDS" }
  AmdGcTableId = $4347;                    { "GC" }
  AmdHarvestTableSignature = $56524148;    { "HARV" }
  AmdVcnInfoTableId = $004E4356;           { "VCN" }

  { The hardware ids of the IP blocks (soc15_hw_ip.h), those the driver
    names. }
  AmdHwIdMp1 = 1;
  AmdHwIdThm = 3;
  AmdHwIdSmuio = 4;
  AmdHwIdFuse = 5;
  AmdHwIdClka = 6;
  AmdHwIdPwr = 10;
  AmdHwIdGc = 11;
  AmdHwIdVcn = 12;
  AmdHwIdAudioAz = 13;
  AmdHwIdDci = 15;
  AmdHwIdDmu = 271;
  AmdHwIdDio = 272;
  AmdHwIdMmhub = 34;
  AmdHwIdAthub = 35;
  AmdHwIdOsssys = 40;
  AmdHwIdHdp = 41;
  AmdHwIdSdma0 = 42;
  AmdHwIdSdma1 = 43;
  AmdHwIdDf = 46;
  AmdHwIdSdma2 = 68;
  AmdHwIdSdma3 = 69;
  AmdHwIdPcie = 70;
  AmdHwIdLsdma = 91;
  AmdHwIdNbif = 108;
  AmdHwIdUmc = 150;
  AmdHwIdXgmi = 200;
  AmdHwIdMp0 = 255;
  AmdHwIdVpe = 21;
  AmdHwIdUmsch = 22;
  AmdHwIdWaflc = 66;

  MaximumAmdIpInstances = 16;
  MaximumAmdIpSegments = 8;
  MaximumAmdDiscoveryEntries = 160;
  MaximumAmdDies = 16;

type
  { The IP blocks the driver programs (Linux's HWIP enumeration, those
    these chips have). }
  TAmdIpBlock = (AmdIpGc, AmdIpHdp, AmdIpSdma0, AmdIpSdma1, AmdIpSdma2, AmdIpSdma3, AmdIpLsdma, AmdIpMmhub,
    AmdIpAthub, AmdIpNbio, AmdIpMp0, AmdIpMp1, AmdIpVcn, AmdIpDf, AmdIpDcn, AmdIpOsssys, AmdIpSmuio, AmdIpPwr,
    AmdIpThm, AmdIpClk, AmdIpUmc, AmdIpXgmi, AmdIpDci, AmdIpPcie, AmdIpVpe);

  { One instance of a block: its version and register segments. }
  TAmdIpInstance = record
    Present: Boolean;
    { AmdIpVersion(Major, Minor, Revision) with variant and sub-revision
      (Linux's IP_VERSION_FULL). }
    Version: LongWord;
    SegmentCount: Byte;
    { Dword addresses of its register segments in the MMIO BAR. }
    Segments: array[0..MaximumAmdIpSegments - 1] of LongWord;
  end;

  { Every IP entry as the binary lists it, for the log. }
  TAmdDiscoveryEntry = record
    Die: Byte;
    HardwareId: Word;
    Instance: Byte;
    Major: Byte;
    Minor: Byte;
    Revision: Byte;
    { Tables before version 3: the harvest nibble; later: the variant
      and sub-revision. }
    Variant: Byte;
    SubRevision: Byte;
    Harvest: Byte;
    SegmentCount: Byte;
    Segments: array[0..MaximumAmdIpSegments - 1] of LongWord;
  end;

  { The GC table (gc_info v1.x; v2 for older chips). }
  TAmdGcInfo = record
    VersionMajor: Word;
    VersionMinor: Word;
    ShaderEngines: LongWord;
    ComputeUnitsPerShaderArray: LongWord;
    ShaderArraysPerEngine: LongWord;
    RenderBackendsPerEngine: LongWord;
    TextureChannelCaches: LongWord;
    Gprs: LongWord;
    MaximumGsThreads: LongWord;
    GsTableDepth: LongWord;
    GsPrimitiveBufferDepth: LongWord;
    ParameterCacheDepth: LongWord;
    DoubleOffchipLdsBuffer: LongWord;
    WaveSize: LongWord;
    MaximumWavesPerSimd: LongWord;
    MaximumScratchSlotsPerComputeUnit: LongWord;
    LdsSize: LongWord;
    ScanConvertersPerShaderArray: LongWord;
    PackersPerScanConverter: LongWord;
    { GL2A (the L2 arbiters). }
    Gl2Arbiters: LongWord;
    TcpsPerShaderArray: LongWord;
    SdpInterfaces: LongWord;
    Tcps: LongWord;
    TcpL1Size: LongWord;
    Gl1CachesPerShaderArray: LongWord;
    Gl1CacheSizePerInstance: LongWord;
    Gl2CachesPerGpu: LongWord;
    TccSize: LongWord;
  end;

  TAmdDiscovery = record
    BinaryVersionMajor: Word;
    BinaryVersionMinor: Word;
    BinarySize: Word;
    TableVersion: Word;
    DieCount: Word;
    Uses64BitBases: Boolean;
    Entries: array[0..MaximumAmdDiscoveryEntries - 1] of TAmdDiscoveryEntry;
    EntryCount: LongInt;
    { Entries left out (more than MaximumAmdDiscoveryEntries, instances
      or segments beyond the driver's limits). }
    EntriesSkipped: LongInt;
    Blocks: array[TAmdIpBlock, 0..MaximumAmdIpInstances - 1] of TAmdIpInstance;
    { Instance counts and masks the way Linux keeps them. }
    SdmaInstances: LongWord;
    VcnInstances: LongWord;
    UmcInstances: LongWord;
    { Harvested instances (bits) from the harvest table. }
    HarvestedVcn: LongWord;
    HarvestedUmc: QWord;
    HarvestedGc: LongWord;
    HarvestedSdma: LongWord;
    DisplayHarvested: Boolean;
    HasGcInfo: Boolean;
    GcInfo: TAmdGcInfo;
  end;

  TAmdDiscoveryResult = (DiscoveryParsed, DiscoveryTooSmall, DiscoveryBadSignature, DiscoveryBadChecksum,
    DiscoveryUnknownVersion, DiscoveryBadTableSignature, DiscoveryBadTableChecksum, DiscoveryOutOfBounds,
    DiscoveryBadDie, DiscoveryNoIpTable);

{ IP_VERSION(Major, Minor, Revision), as the variant and sub-revision 0
  (compare with AmdIpVersionBase). }
function AmdIpVersion(Major, Minor, Revision: Byte): LongWord;
{ Version without its variant and sub-revision. }
function AmdIpVersionBase(Version: LongWord): LongWord;
function AmdIpMajor(Version: LongWord): Byte;
function AmdIpMinor(Version: LongWord): Byte;
function AmdIpRevision(Version: LongWord): Byte;

{ Parses Size bytes of a discovery binary. Discovery is filled as far as
  the binary was read even when the result is not DiscoveryParsed. }
function ParseAmdDiscovery(Data: PByte; Size: LongWord; out Discovery: TAmdDiscovery): TAmdDiscoveryResult;

function AmdDiscoveryResultText(Result_: TAmdDiscoveryResult): PChar;
{ The block's name in the log ("GC", "MP0"...). }
function AmdIpBlockName(Block: TAmdIpBlock): PChar;
{ The name of a hardware id (soc15_hw_ip.h's), or nil. }
function AmdHardwareIdName(HardwareId: Word): PChar;

{ The version of instance 0 of Block, 0 when there is none. }
function AmdIpVersionOf(constref Discovery: TAmdDiscovery; Block: TAmdIpBlock): LongWord;

{ The byte sum of Count bytes, as a 16-bit number. }
function AmdDiscoveryChecksum(Data: PByte; Count: LongWord): Word;

implementation

uses
  Runtime.Memory;

const
  { binary_header: the table list starts here in versions 0 and 1;
    version 2 adds num_tables and padding before it. }
  BinaryHeaderChecksumOffset = 8;
  BinaryHeaderSizeOffset = 10;
  BinaryHeaderTablesV1 = 12;
  BinaryHeaderTableCountV2 = 12;
  BinaryHeaderTablesV2 = 16;
  TableInfoBytes = 8;
  TableCountV1 = 6;

  TableIpDiscovery = 0;
  TableGc = 1;
  TableHarvest = 2;
  TableVcn = 3;

  { ip_discovery_header. }
  IpHeaderBytes = 80;
  IpHeaderDieInfo = 14;
  IpHeaderFlags = 78;
  DieHeaderBytes = 4;
  IpEntryBytes = 8;

  HarvestTableBytes = 8 + 32 * 4;
  GcInfoHeaderBytes = 12;

  BlockHardwareIds: array[TAmdIpBlock] of Word = (AmdHwIdGc, AmdHwIdHdp, AmdHwIdSdma0, AmdHwIdSdma1,
    AmdHwIdSdma2, AmdHwIdSdma3, AmdHwIdLsdma, AmdHwIdMmhub, AmdHwIdAthub, AmdHwIdNbif, AmdHwIdMp0, AmdHwIdMp1,
    AmdHwIdVcn, AmdHwIdDf, AmdHwIdDmu, AmdHwIdOsssys, AmdHwIdSmuio, AmdHwIdPwr, AmdHwIdThm, AmdHwIdClka,
    AmdHwIdUmc, AmdHwIdXgmi, AmdHwIdDci, AmdHwIdPcie, AmdHwIdVpe);

  BlockNames: array[TAmdIpBlock] of PChar = ('GC', 'HDP', 'SDMA0', 'SDMA1', 'SDMA2', 'SDMA3', 'LSDMA', 'MMHUB',
    'ATHUB', 'NBIO', 'MP0', 'MP1', 'VCN', 'DF', 'DCN', 'OSSSYS', 'SMUIO', 'PWR', 'THM', 'CLK', 'UMC', 'XGMI',
    'DCI', 'PCIE', 'VPE');

function AmdIpVersion(Major, Minor, Revision: Byte): LongWord;
begin
  Result := (LongWord(Major) shl 24) or (LongWord(Minor) shl 16) or (LongWord(Revision) shl 8);
end;

function AmdIpVersionBase(Version: LongWord): LongWord;
begin
  Result := Version and $FFFFFF00;
end;

function AmdIpMajor(Version: LongWord): Byte;
begin
  Result := (Version shr 24) and $FF;
end;

function AmdIpMinor(Version: LongWord): Byte;
begin
  Result := (Version shr 16) and $FF;
end;

function AmdIpRevision(Version: LongWord): Byte;
begin
  Result := (Version shr 8) and $FF;
end;

function Read16(Data: PByte; Offset: LongWord): Word;
begin
  Result := Word(Data[Offset]) or (Word(Data[Offset + 1]) shl 8);
end;

function Read32(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function AmdDiscoveryChecksum(Data: PByte; Count: LongWord): Word;
var
  Sum: LongWord;
  Index: LongWord;
begin
  Sum := 0;
  Index := 0;
  while Index < Count do
  begin
    Sum := (Sum + Data[Index]) and $FFFF;
    Inc(Index);
  end;
  Result := Word(Sum);
end;

{ Whether [Offset, Offset + Count) lies in the binary. }
function Fits(Offset, Count, Size: LongWord): Boolean;
begin
  Result := (QWord(Offset) + Count <= Size);
end;

{ Where table Table's information is (its offset, checksum, size), or
  False if the header's version has no such table. }
function FindTable(Data: PByte; Size: LongWord; Table: LongWord; out Offset, Checksum: Word): Boolean;
var
  VersionMajor: Word;
  TableCount: Word;
  InfoOffset: LongWord;
begin
  Result := False;
  Offset := 0;
  Checksum := 0;
  VersionMajor := Read16(Data, 4);
  case VersionMajor of
    0, 1:
      begin
        if Table >= TableCountV1 then
          Exit;
        InfoOffset := BinaryHeaderTablesV1 + Table * TableInfoBytes;
      end;
    2:
      begin
        if not Fits(BinaryHeaderTableCountV2, 2, Size) then
          Exit;
        TableCount := Read16(Data, BinaryHeaderTableCountV2);
        if Table >= TableCount then
          Exit;
        InfoOffset := BinaryHeaderTablesV2 + Table * TableInfoBytes;
      end;
  else
    Exit;
  end;
  if not Fits(InfoOffset, TableInfoBytes, Size) then
    Exit;
  Offset := Read16(Data, InfoOffset);
  Checksum := Read16(Data, InfoOffset + 2);
  Result := True;
end;

{ amdgpu_discovery_table_check: a table that is there has its signature
  and its checksum. }
function CheckTable(Data: PByte; Size: LongWord; Table: LongWord): TAmdDiscoveryResult;
var
  Offset: Word;
  Checksum: Word;
  Signature: LongWord;
  Expected: LongWord;
  TableSize: LongWord;
begin
  Result := DiscoveryParsed;
  if not FindTable(Data, Size, Table, Offset, Checksum) or (Offset = 0) then
    Exit;
  case Table of
    TableIpDiscovery:
      begin
        if not Fits(Offset, IpHeaderBytes, Size) then
          Exit(DiscoveryOutOfBounds);
        Signature := Read32(Data, Offset);
        Expected := AmdDiscoveryTableSignature;
        TableSize := Read16(Data, Offset + 6);
      end;
    TableGc:
      begin
        if not Fits(Offset, GcInfoHeaderBytes, Size) then
          Exit(DiscoveryOutOfBounds);
        Signature := Read32(Data, Offset);
        Expected := AmdGcTableId;
        { Linux reads the low half of the 32-bit size. }
        TableSize := Read16(Data, Offset + 8);
      end;
    TableHarvest:
      begin
        if not Fits(Offset, 4, Size) then
          Exit(DiscoveryOutOfBounds);
        Signature := Read32(Data, Offset);
        Expected := AmdHarvestTableSignature;
        TableSize := HarvestTableBytes;
      end;
    TableVcn:
      begin
        if not Fits(Offset, GcInfoHeaderBytes, Size) then
          Exit(DiscoveryOutOfBounds);
        Signature := Read32(Data, Offset);
        Expected := AmdVcnInfoTableId;
        TableSize := Read32(Data, Offset + 8);
      end;
  else
    Exit;
  end;
  if Signature <> Expected then
    Exit(DiscoveryBadTableSignature);
  if not Fits(Offset, TableSize, Size) then
    Exit(DiscoveryOutOfBounds);
  if AmdDiscoveryChecksum(Data + Offset, TableSize) <> Checksum then
    Exit(DiscoveryBadTableChecksum);
end;

function BlockOfHardwareId(HardwareId: Word; out Block: TAmdIpBlock): Boolean;
var
  Candidate: TAmdIpBlock;
begin
  for Candidate := Low(TAmdIpBlock) to High(TAmdIpBlock) do
    if BlockHardwareIds[Candidate] = HardwareId then
    begin
      Block := Candidate;
      Exit(True);
    end;
  Block := AmdIpGc;
  Result := False;
end;

procedure RecordEntry(var Discovery: TAmdDiscovery; const Entry: TAmdDiscoveryEntry);
var
  Block: TAmdIpBlock;
  Instance: ^TAmdIpInstance;
  Segment: LongInt;
  Version: LongWord;
begin
  case Entry.HardwareId of
    AmdHwIdVcn:
      Inc(Discovery.VcnInstances);
    AmdHwIdSdma0, AmdHwIdSdma1, AmdHwIdSdma2, AmdHwIdSdma3:
      Inc(Discovery.SdmaInstances);
    AmdHwIdUmc:
      Inc(Discovery.UmcInstances);
  end;
  if Discovery.EntryCount < MaximumAmdDiscoveryEntries then
  begin
    Discovery.Entries[Discovery.EntryCount] := Entry;
    Inc(Discovery.EntryCount);
  end
  else
    Inc(Discovery.EntriesSkipped);
  if not BlockOfHardwareId(Entry.HardwareId, Block) or (Entry.Instance >= MaximumAmdIpInstances) then
    Exit;
  Version := (LongWord(Entry.Major) shl 24) or (LongWord(Entry.Minor) shl 16) or (LongWord(Entry.Revision) shl 8) or
    (LongWord(Entry.Variant and $F) shl 4) or (Entry.SubRevision and $F);
  Instance := @Discovery.Blocks[Block, Entry.Instance];
  Instance^.Present := True;
  Instance^.Version := Version;
  Instance^.SegmentCount := Entry.SegmentCount;
  for Segment := 0 to MaximumAmdIpSegments - 1 do
    Instance^.Segments[Segment] := Entry.Segments[Segment];
end;

{ amdgpu_discovery_reg_base_init: the dies and their IP entries. }
function ParseIpTable(Data: PByte; Size: LongWord; var Discovery: TAmdDiscovery): TAmdDiscoveryResult;
var
  TableOffset: Word;
  Checksum: Word;
  Die: LongWord;
  DieOffset: LongWord;
  IpCount: Word;
  IpIndex: LongWord;
  EntryOffset: LongWord;
  AddressBytes: LongWord;
  Entry: TAmdDiscoveryEntry;
  Segment: LongWord;
  LastByte: Byte;
  SegmentsBytes: LongWord;
begin
  if not FindTable(Data, Size, TableIpDiscovery, TableOffset, Checksum) or (TableOffset = 0) then
    Exit(DiscoveryNoIpTable);
  if not Fits(TableOffset, IpHeaderBytes, Size) then
    Exit(DiscoveryOutOfBounds);
  Discovery.TableVersion := Read16(Data, TableOffset + 4);
  Discovery.DieCount := Read16(Data, TableOffset + 12);
  Discovery.Uses64BitBases := (Data[TableOffset + IpHeaderFlags] and 1) <> 0;
  if Discovery.DieCount > MaximumAmdDies then
    Exit(DiscoveryBadDie);
  if Discovery.Uses64BitBases then
    AddressBytes := 8
  else
    AddressBytes := 4;
  Die := 0;
  while Die < Discovery.DieCount do
  begin
    DieOffset := Read16(Data, TableOffset + IpHeaderDieInfo + Die * 4 + 2);
    if not Fits(DieOffset, DieHeaderBytes, Size) then
      Exit(DiscoveryOutOfBounds);
    if Read16(Data, DieOffset) <> Die then
      Exit(DiscoveryBadDie);
    IpCount := Read16(Data, DieOffset + 2);
    EntryOffset := DieOffset + DieHeaderBytes;
    IpIndex := 0;
    while IpIndex < IpCount do
    begin
      if not Fits(EntryOffset, IpEntryBytes, Size) then
        Exit(DiscoveryOutOfBounds);
      ZeroMemory(@Entry, SizeOf(Entry));
      Entry.Die := Die;
      Entry.HardwareId := Read16(Data, EntryOffset);
      Entry.Instance := Data[EntryOffset + 2];
      Entry.SegmentCount := Data[EntryOffset + 3];
      Entry.Major := Data[EntryOffset + 4];
      Entry.Minor := Data[EntryOffset + 5];
      Entry.Revision := Data[EntryOffset + 6];
      LastByte := Data[EntryOffset + 7];
      if Discovery.TableVersion < 3 then
        Entry.Harvest := LastByte and $F
      else
      begin
        Entry.SubRevision := LastByte and $F;
        Entry.Variant := LastByte shr 4;
      end;
      { VCN: bits 6-7 of the revision say whether encoding or decoding
        is disabled, not the version. }
      if Entry.HardwareId = AmdHwIdVcn then
        Entry.Revision := Entry.Revision and $3F;
      SegmentsBytes := LongWord(Entry.SegmentCount) * AddressBytes;
      if not Fits(EntryOffset + IpEntryBytes, SegmentsBytes, Size) then
        Exit(DiscoveryOutOfBounds);
      Segment := 0;
      while Segment < Entry.SegmentCount do
      begin
        if Segment < MaximumAmdIpSegments then
          { 64-bit bases: the low 32 bits, without the top two (the base
            is in dwords), as Linux keeps them. }
          if Discovery.Uses64BitBases then
            Entry.Segments[Segment] := Read32(Data, EntryOffset + IpEntryBytes + Segment * 8) and $3FFFFFFF
          else
            Entry.Segments[Segment] := Read32(Data, EntryOffset + IpEntryBytes + Segment * 4);
        Inc(Segment);
      end;
      if Entry.SegmentCount > MaximumAmdIpSegments then
        Entry.SegmentCount := MaximumAmdIpSegments;
      RecordEntry(Discovery, Entry);
      EntryOffset := EntryOffset + IpEntryBytes + SegmentsBytes;
      Inc(IpIndex);
    end;
    Inc(Die);
  end;
  Result := DiscoveryParsed;
end;

procedure ParseHarvestTable(Data: PByte; Size: LongWord; var Discovery: TAmdDiscovery);
var
  Offset: Word;
  Checksum: Word;
  Index: LongWord;
  HardwareId: Word;
  Instance: Byte;
begin
  if not FindTable(Data, Size, TableHarvest, Offset, Checksum) or (Offset = 0) or
     not Fits(Offset, HarvestTableBytes, Size) then
    Exit;
  Index := 0;
  while Index < 32 do
  begin
    HardwareId := Read16(Data, Offset + 8 + Index * 4);
    Instance := Data[Offset + 8 + Index * 4 + 2];
    if HardwareId = 0 then
      Break;
    if Instance < 32 then
      case HardwareId of
        AmdHwIdVcn:
          Discovery.HarvestedVcn := Discovery.HarvestedVcn or (LongWord(1) shl Instance);
        AmdHwIdDmu:
          Discovery.DisplayHarvested := True;
        AmdHwIdUmc:
          Discovery.HarvestedUmc := Discovery.HarvestedUmc or (QWord(1) shl Instance);
        AmdHwIdGc:
          Discovery.HarvestedGc := Discovery.HarvestedGc or (LongWord(1) shl Instance);
        AmdHwIdSdma0:
          Discovery.HarvestedSdma := Discovery.HarvestedSdma or (LongWord(1) shl Instance);
      end;
    Inc(Index);
  end;
end;

{ amdgpu_discovery_get_gfx_info, version 1 (GC 10 to 12). }
procedure ParseGcTable(Data: PByte; Size: LongWord; var Discovery: TAmdDiscovery);
var
  Offset: Word;
  Checksum: Word;
  Info: ^TAmdGcInfo;
  Base: LongWord;
  TableSize: LongWord;

  function Field(Index: LongWord): LongWord;
  begin
    if Index * 4 + 4 <= TableSize - GcInfoHeaderBytes then
      Result := Read32(Data, Base + GcInfoHeaderBytes + Index * 4)
    else
      Result := 0;
  end;

begin
  if not FindTable(Data, Size, TableGc, Offset, Checksum) or (Offset = 0) or
     not Fits(Offset, GcInfoHeaderBytes, Size) then
    Exit;
  Base := Offset;
  TableSize := Read32(Data, Base + 8);
  if (TableSize < GcInfoHeaderBytes) or not Fits(Base, TableSize, Size) then
    Exit;
  Info := @Discovery.GcInfo;
  Info^.VersionMajor := Read16(Data, Base + 4);
  Info^.VersionMinor := Read16(Data, Base + 6);
  if Info^.VersionMajor <> 1 then
    Exit;
  Info^.ShaderEngines := Field(0);
  { Two compute units a work group processor. }
  Info^.ComputeUnitsPerShaderArray := 2 * (Field(1) + Field(2));
  Info^.RenderBackendsPerEngine := Field(3);
  Info^.TextureChannelCaches := Field(4);
  Info^.Gprs := Field(5);
  Info^.MaximumGsThreads := Field(6);
  Info^.GsTableDepth := Field(7);
  Info^.GsPrimitiveBufferDepth := Field(8);
  Info^.ParameterCacheDepth := Field(9);
  Info^.DoubleOffchipLdsBuffer := Field(10);
  Info^.WaveSize := Field(11);
  Info^.MaximumWavesPerSimd := Field(12);
  Info^.MaximumScratchSlotsPerComputeUnit := Field(13);
  Info^.LdsSize := Field(14);
  Info^.ShaderArraysPerEngine := Field(16);
  if Info^.ShaderArraysPerEngine <> 0 then
    Info^.ScanConvertersPerShaderArray := Field(15) div Info^.ShaderArraysPerEngine;
  Info^.PackersPerScanConverter := Field(17);
  Info^.Gl2Arbiters := Field(18);
  if Info^.VersionMinor >= 1 then
  begin
    Info^.TcpsPerShaderArray := Field(19);
    Info^.SdpInterfaces := Field(20);
    Info^.Tcps := Field(21);
  end;
  if Info^.VersionMinor >= 2 then
  begin
    Info^.TcpL1Size := Field(23);
    Info^.Gl1CachesPerShaderArray := Field(27);
    Info^.Gl1CacheSizePerInstance := Field(28);
    Info^.Gl2CachesPerGpu := Field(29);
  end;
  if Info^.VersionMinor >= 3 then
    Info^.TccSize := Field(36);
  Discovery.HasGcInfo := True;
end;

function ParseAmdDiscovery(Data: PByte; Size: LongWord; out Discovery: TAmdDiscovery): TAmdDiscoveryResult;
var
  BinarySize: LongWord;
  Table: LongWord;
begin
  ZeroMemory(@Discovery, SizeOf(Discovery));
  if Size < BinaryHeaderTablesV1 then
    Exit(DiscoveryTooSmall);
  if Read32(Data, 0) <> AmdDiscoveryBinarySignature then
    Exit(DiscoveryBadSignature);
  Discovery.BinaryVersionMajor := Read16(Data, 4);
  Discovery.BinaryVersionMinor := Read16(Data, 6);
  BinarySize := Read16(Data, BinaryHeaderSizeOffset);
  Discovery.BinarySize := BinarySize;
  if Discovery.BinaryVersionMajor > 2 then
    Exit(DiscoveryUnknownVersion);
  if (BinarySize < BinaryHeaderTablesV1) or (BinarySize > Size) then
    Exit(DiscoveryOutOfBounds);
  if AmdDiscoveryChecksum(Data + BinaryHeaderSizeOffset, BinarySize - BinaryHeaderSizeOffset) <>
     Read16(Data, BinaryHeaderChecksumOffset) then
    Exit(DiscoveryBadChecksum);
  { From here on nothing past the binary's own size is read. }
  for Table := TableIpDiscovery to TableVcn do
  begin
    Result := CheckTable(Data, BinarySize, Table);
    if Result <> DiscoveryParsed then
      Exit;
  end;
  Result := ParseIpTable(Data, BinarySize, Discovery);
  if Result <> DiscoveryParsed then
    Exit;
  ParseHarvestTable(Data, BinarySize, Discovery);
  ParseGcTable(Data, BinarySize, Discovery);
end;

function AmdDiscoveryResultText(Result_: TAmdDiscoveryResult): PChar;
begin
  case Result_ of
    DiscoveryParsed: Result := 'parsed';
    DiscoveryTooSmall: Result := 'too small';
    DiscoveryBadSignature: Result := 'no discovery signature';
    DiscoveryBadChecksum: Result := 'the binary''s checksum is wrong';
    DiscoveryUnknownVersion: Result := 'a header version the driver does not know';
    DiscoveryBadTableSignature: Result := 'a table''s signature is wrong';
    DiscoveryBadTableChecksum: Result := 'a table''s checksum is wrong';
    DiscoveryOutOfBounds: Result := 'an offset points outside the binary';
    DiscoveryBadDie: Result := 'a die header is wrong';
    DiscoveryNoIpTable: Result := 'there is no IP table';
  else
    Result := '?';
  end;
end;

function AmdIpBlockName(Block: TAmdIpBlock): PChar;
begin
  Result := BlockNames[Block];
end;

function AmdHardwareIdName(HardwareId: Word): PChar;
begin
  case HardwareId of
    AmdHwIdMp1: Result := 'MP1';
    2: Result := 'MP2';
    AmdHwIdThm: Result := 'THM';
    AmdHwIdSmuio: Result := 'SMUIO';
    AmdHwIdFuse: Result := 'FUSE';
    AmdHwIdClka: Result := 'CLKA';
    AmdHwIdPwr: Result := 'PWR';
    AmdHwIdGc: Result := 'GC';
    AmdHwIdVcn: Result := 'VCN';
    AmdHwIdAudioAz: Result := 'AUDIO_AZ';
    14: Result := 'ACP';
    AmdHwIdDci: Result := 'DCI';
    AmdHwIdDmu: Result := 'DMU';
    16: Result := 'DCO';
    AmdHwIdDio: Result := 'DIO';
    17: Result := 'XDMA';
    18: Result := 'DCEAZ';
    274: Result := 'DAZ';
    19: Result := 'SDPMUX';
    20: Result := 'NTB';
    AmdHwIdVpe: Result := 'VPE';
    AmdHwIdUmsch: Result := 'UMSCH';
    24: Result := 'IOHC';
    28: Result := 'L2IMU';
    32: Result := 'VCE';
    AmdHwIdMmhub: Result := 'MMHUB';
    AmdHwIdAthub: Result := 'ATHUB';
    36: Result := 'DBGU_NBIO';
    37: Result := 'DFX';
    38: Result := 'DBGU0';
    39: Result := 'DBGU1';
    AmdHwIdOsssys: Result := 'OSSSYS';
    AmdHwIdHdp: Result := 'HDP';
    AmdHwIdSdma0: Result := 'SDMA0';
    AmdHwIdSdma1: Result := 'SDMA1';
    44: Result := 'ISP';
    45: Result := 'DBGU_IO';
    AmdHwIdDf: Result := 'DF';
    47: Result := 'CLKB';
    48: Result := 'FCH';
    49: Result := 'DFX_DAP';
    50: Result := 'L1IMU_PCIE';
    51: Result := 'L1IMU_NBIF';
    52: Result := 'L1IMU_IOAGR';
    AmdHwIdWaflc: Result := 'WAFLC';
    67: Result := 'FCH_USB_PD';
    AmdHwIdSdma2: Result := 'SDMA2';
    AmdHwIdSdma3: Result := 'SDMA3';
    AmdHwIdPcie: Result := 'PCIE';
    80: Result := 'PCS';
    89: Result := 'DDCL';
    90: Result := 'SST';
    AmdHwIdLsdma: Result := 'LSDMA';
    100: Result := 'IOAGR';
    AmdHwIdNbif: Result := 'NBIF';
    124: Result := 'IOAPIC';
    128: Result := 'SYSTEMHUB';
    144: Result := 'NTBCCP';
    AmdHwIdUmc: Result := 'UMC';
    168: Result := 'SATA';
    170: Result := 'USB';
    176: Result := 'CCXSEC';
    AmdHwIdXgmi: Result := 'XGMI';
    216: Result := 'XGBE';
    AmdHwIdMp0: Result := 'MP0';
    294: Result := 'ATU';
  else
    Result := nil;
  end;
end;

function AmdIpVersionOf(constref Discovery: TAmdDiscovery; Block: TAmdIpBlock): LongWord;
begin
  if Discovery.Blocks[Block, 0].Present then
    Result := Discovery.Blocks[Block, 0].Version
  else
    Result := 0;
end;

end.
