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
  AmdGpu.Discovery against binaries built here in the layout of
  include/discovery.h: binary headers v1 and v2, IP tables v3 (32-bit
  base addresses) and v4 (64-bit), the harvest and GC tables, and damaged
  binaries (checksums, signatures, offsets out of range, truncation).
  Samples from real boards (tools/AmdGpuLogicTest/samples/*-discovery.bin,
  from the hardware report) are parsed too when they are there.
}
unit DiscoveryTests;

{$mode objfpc}

interface

procedure RunDiscoveryTests;

implementation

uses
  SysUtils,
  AmdTestSupport,
  AmdGpu.Discovery;

type
  TTestIp = record
    HardwareId: Word;
    Instance: Byte;
    Major, Minor, Revision: Byte;
    LastByte: Byte;
    Bases: array of QWord;
  end;

  TBuiltBinary = record
    Data: TBytes;
    Size: LongWord;
    IpTableOffset: LongWord;
    DieOffset: LongWord;
    HarvestOffset: LongWord;
    GcOffset: LongWord;
  end;

function MakeIp(HardwareId: Word; Instance, Major, Minor, Revision, LastByte: Byte;
  const Bases: array of QWord): TTestIp;
var
  Index: Integer;
begin
  Result.HardwareId := HardwareId;
  Result.Instance := Instance;
  Result.Major := Major;
  Result.Minor := Minor;
  Result.Revision := Revision;
  Result.LastByte := LastByte;
  SetLength(Result.Bases, Length(Bases));
  for Index := 0 to High(Bases) do
    Result.Bases[Index] := Bases[Index];
end;

{ A Navi 22-like chip's IP list. }
function SampleIps: specialize TArray<TTestIp>;
begin
  Result := nil;
  SetLength(Result, 12);
  Result[0] := MakeIp(AmdHwIdGc, 0, 10, 3, 2, 0, [$1260, $A000, $1C000, $2402C00]);
  Result[1] := MakeIp(AmdHwIdMmhub, 0, 2, 1, 0, 0, [$1A000, $2408800]);
  Result[2] := MakeIp(AmdHwIdOsssys, 0, 5, 2, 1, 0, [$10A0, $240A000]);
  Result[3] := MakeIp(AmdHwIdMp0, 0, 11, 0, 12, 0, [$16000, $243FC00, $DC0000, $E00000, $E40000]);
  Result[4] := MakeIp(AmdHwIdMp1, 0, 11, 0, 12, 0, [$16000, $243FC00, $DC0000, $E00000, $E40000]);
  Result[5] := MakeIp(AmdHwIdNbif, 0, 3, 3, 0, 0, [$0, $14, $D20, $10400, $241B000]);
  Result[6] := MakeIp(AmdHwIdDmu, 0, 3, 0, 2, 0, [$12, $C0, $34C0, $9000, $2403C00]);
  { VCN: encoding disabled (bit 7 of the revision). }
  Result[7] := MakeIp(AmdHwIdVcn, 0, 3, 0, $80 or 33, 0, [$7800, $7E00, $2403000]);
  Result[8] := MakeIp(AmdHwIdUmc, 0, 8, 7, 0, 0, [$14000, $2425800]);
  Result[9] := MakeIp(AmdHwIdUmc, 1, 8, 7, 0, 0, [$54000, $2465800]);
  Result[10] := MakeIp(AmdHwIdSdma0, 0, 5, 2, 2, $21, [$1260, $A000, $1C000, $2402C00]);
  { A hardware id the driver has no block for. }
  Result[11] := MakeIp(999, 0, 1, 2, 3, 0, [$100]);
end;

procedure Finish(var Binary: TBuiltBinary; HeaderVersion: Word);
var
  Data: PByte;
  TableList: LongWord;
begin
  Data := @Binary.Data[0];
  if HeaderVersion = 2 then
    TableList := 16
  else
    TableList := 12;
  { Table checksums (IP discovery, GC, harvest). }
  Put16(Data, TableList + 0 * 8 + 2, AmdDiscoveryChecksum(Data + Binary.IpTableOffset,
    PWord(Data + Binary.IpTableOffset + 6)^));
  Put16(Data, TableList + 1 * 8 + 2, AmdDiscoveryChecksum(Data + Binary.GcOffset, PWord(Data + Binary.GcOffset + 8)^));
  Put16(Data, TableList + 2 * 8 + 2, AmdDiscoveryChecksum(Data + Binary.HarvestOffset, 8 + 32 * 4));
  Put16(Data, 8, AmdDiscoveryChecksum(Data + 10, Binary.Size - 10));
end;

function BuildBinary(HeaderVersion, TableVersion: Word; const Ips: array of TTestIp): TBuiltBinary;
var
  Data: PByte;
  TableList: LongWord;
  Offset: LongWord;
  IpIndex: Integer;
  Base: Integer;
  GcFields: LongWord;
begin
  Result.Data := nil;
  SetLength(Result.Data, AmdDiscoveryBytes);
  FillChar(Result.Data[0], AmdDiscoveryBytes, 0);
  Data := @Result.Data[0];
  Put32(Data, 0, AmdDiscoveryBinarySignature);
  Put16(Data, 4, HeaderVersion);
  Put16(Data, 6, 0);
  if HeaderVersion = 2 then
  begin
    Put16(Data, 12, 6);
    TableList := 16;
  end
  else
    TableList := 12;
  Offset := TableList + 6 * 8;
  { The IP discovery table. }
  Result.IpTableOffset := Offset;
  Put16(Data, TableList + 0 * 8, Offset);
  Put32(Data, Offset, AmdDiscoveryTableSignature);
  Put16(Data, Offset + 4, TableVersion);
  Put16(Data, Offset + 12, 1);
  if TableVersion >= 4 then
    Data[Offset + 78] := 1;
  Result.DieOffset := Offset + 80;
  Put16(Data, Offset + 14, 0);
  Put16(Data, Offset + 16, Result.DieOffset);
  Put16(Data, Result.DieOffset, 0);
  Put16(Data, Result.DieOffset + 2, Length(Ips));
  Offset := Result.DieOffset + 4;
  for IpIndex := 0 to High(Ips) do
  begin
    Put16(Data, Offset, Ips[IpIndex].HardwareId);
    Data[Offset + 2] := Ips[IpIndex].Instance;
    Data[Offset + 3] := Length(Ips[IpIndex].Bases);
    Data[Offset + 4] := Ips[IpIndex].Major;
    Data[Offset + 5] := Ips[IpIndex].Minor;
    Data[Offset + 6] := Ips[IpIndex].Revision;
    Data[Offset + 7] := Ips[IpIndex].LastByte;
    Offset := Offset + 8;
    for Base := 0 to High(Ips[IpIndex].Bases) do
      if TableVersion >= 4 then
      begin
        Put64(Data, Offset, Ips[IpIndex].Bases[Base]);
        Offset := Offset + 8;
      end
      else
      begin
        Put32(Data, Offset, Ips[IpIndex].Bases[Base]);
        Offset := Offset + 4;
      end;
  end;
  Put16(Data, Result.IpTableOffset + 6, Offset - Result.IpTableOffset);
  { The harvest table: VCN instance 1 and UMC instance 3 fused off. }
  Result.HarvestOffset := Offset;
  Put16(Data, TableList + 2 * 8, Offset);
  Put32(Data, Offset, AmdHarvestTableSignature);
  Put32(Data, Offset + 4, 1);
  Put16(Data, Offset + 8, AmdHwIdVcn);
  Data[Offset + 10] := 1;
  Put16(Data, Offset + 12, AmdHwIdUmc);
  Data[Offset + 14] := 3;
  Offset := Offset + 8 + 32 * 4;
  { The GC table, v1.1: 40 shader arrays of fields. }
  Result.GcOffset := Offset;
  Put16(Data, TableList + 1 * 8, Offset);
  GcFields := 22;
  Put32(Data, Offset, AmdGcTableId);
  Put16(Data, Offset + 4, 1);
  Put16(Data, Offset + 6, 1);
  Put32(Data, Offset + 8, 12 + GcFields * 4);
  Put32(Data, Offset + 12 + 0 * 4, 2);    { shader engines }
  Put32(Data, Offset + 12 + 1 * 4, 5);    { WGPs (0) a shader array }
  Put32(Data, Offset + 12 + 2 * 4, 0);
  Put32(Data, Offset + 12 + 3 * 4, 4);    { render backends an engine }
  Put32(Data, Offset + 12 + 4 * 4, 12);   { GL2 channels }
  Put32(Data, Offset + 12 + 11 * 4, 32);  { wave size }
  Put32(Data, Offset + 12 + 14 * 4, 64);  { LDS }
  Put32(Data, Offset + 12 + 15 * 4, 4);   { scan converters an engine }
  Put32(Data, Offset + 12 + 16 * 4, 2);   { shader arrays an engine }
  Put32(Data, Offset + 12 + 21 * 4, 40);  { TCPs }
  Offset := Offset + 12 + GcFields * 4;
  Result.Size := Offset;
  Put16(Data, 10, Offset);
  Finish(Result, HeaderVersion);
end;

procedure CheckParsedSample(constref Discovery: TAmdDiscovery; const Name: string);
var
  Gc: TAmdIpInstance;
begin
  CheckNumber(AmdIpVersionOf(Discovery, AmdIpGc), AmdIpVersion(10, 3, 2), Name + ': GC version');
  CheckNumber(AmdIpVersionOf(Discovery, AmdIpMp0), AmdIpVersion(11, 0, 12), Name + ': MP0 version');
  CheckNumber(AmdIpVersionOf(Discovery, AmdIpNbio), AmdIpVersion(3, 3, 0), Name + ': NBIO (NBIF) version');
  CheckNumber(AmdIpVersionOf(Discovery, AmdIpDcn), AmdIpVersion(3, 0, 2), Name + ': DCN version');
  CheckNumber(AmdIpVersionBase(AmdIpVersionOf(Discovery, AmdIpVcn)), AmdIpVersion(3, 0, 33),
    Name + ': VCN version without the encode/decode bits');
  Gc := Discovery.Blocks[AmdIpGc, 0];
  CheckNumber(Gc.SegmentCount, 4, Name + ': GC segments');
  CheckNumber(Gc.Segments[0], $1260, Name + ': GC segment 0');
  CheckNumber(Gc.Segments[3], $2402C00, Name + ': GC segment 3');
  Check(Discovery.Blocks[AmdIpUmc, 1].Present, Name + ': UMC instance 1');
  CheckNumber(Discovery.UmcInstances, 2, Name + ': UMC instances');
  CheckNumber(Discovery.VcnInstances, 1, Name + ': VCN instances');
  CheckNumber(Discovery.SdmaInstances, 1, Name + ': SDMA instances');
  CheckNumber(Discovery.EntryCount, 12, Name + ': entries, the unknown hardware id included');
  CheckNumber(Discovery.HarvestedVcn, 2, Name + ': harvested VCN');
  CheckNumber(Discovery.HarvestedUmc, 8, Name + ': harvested UMC');
  Check(Discovery.HasGcInfo, Name + ': the GC table');
  CheckNumber(Discovery.GcInfo.ShaderEngines, 2, Name + ': shader engines');
  CheckNumber(Discovery.GcInfo.ComputeUnitsPerShaderArray, 10, Name + ': compute units a shader array');
  CheckNumber(Discovery.GcInfo.ScanConvertersPerShaderArray, 2, Name + ': scan converters a shader array');
  CheckNumber(Discovery.GcInfo.WaveSize, 32, Name + ': wave size');
  CheckNumber(Discovery.GcInfo.Tcps, 40, Name + ': TCPs (v1.1)');
  CheckNumber(Discovery.GcInfo.TextureChannelCaches, 12, Name + ': GL2 channels');
end;

procedure TestGoodBinaries;
var
  Binary: TBuiltBinary;
  Discovery: TAmdDiscovery;
  Ips: specialize TArray<TTestIp>;
begin
  Ips := SampleIps;
  Binary := BuildBinary(2, 3, Ips);
  CheckNumber(Ord(ParseAmdDiscovery(@Binary.Data[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryParsed),
    'v2 header, v3 table parses');
  CheckParsedSample(Discovery, 'v2/v3');
  CheckNumber(Discovery.Entries[10].SubRevision, 1, 'v3 table: the sub-revision nibble');
  CheckNumber(Discovery.Entries[10].Variant, 2, 'v3 table: the variant nibble');
  CheckNumber(AmdIpVersionOf(Discovery, AmdIpSdma0), AmdIpVersion(5, 2, 2) or $21, 'SDMA0 full version');

  Binary := BuildBinary(1, 2, Ips);
  CheckNumber(Ord(ParseAmdDiscovery(@Binary.Data[0], Binary.Size, Discovery)), Ord(DiscoveryParsed),
    'v1 header, v2 table parses (exactly its size)');
  CheckParsedSample(Discovery, 'v1/v2');
  CheckNumber(Discovery.Entries[10].Harvest, 1, 'v2 table: the harvest nibble');

  { 64-bit bases: the top bits are dropped, as Linux keeps the low 30. }
  Ips[0].Bases[1] := QWord($1234567800000000) or $A000 or $C0000000;
  Binary := BuildBinary(2, 4, Ips);
  CheckNumber(Ord(ParseAmdDiscovery(@Binary.Data[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryParsed),
    'v4 table with 64-bit bases parses');
  Check(Discovery.Uses64BitBases, 'v4: 64-bit bases noticed');
  CheckNumber(Discovery.Blocks[AmdIpGc, 0].Segments[1], $A000, 'v4: base truncated to 30 bits');
  CheckNumber(Discovery.Blocks[AmdIpMp1, 0].Segments[4], $E40000, 'v4: the fifth base of MP1');
end;

procedure TestDamagedBinaries;
var
  Binary: TBuiltBinary;
  Discovery: TAmdDiscovery;
  Copy: TBytes;
begin
  Binary := BuildBinary(2, 3, SampleIps);
  Copy := System.Copy(Binary.Data);
  Copy[0] := 0;
  CheckNumber(Ord(ParseAmdDiscovery(@Copy[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryBadSignature),
    'no signature');

  Copy := System.Copy(Binary.Data);
  Copy[Binary.DieOffset + 4 + 5] := Copy[Binary.DieOffset + 4 + 5] xor $FF;
  CheckNumber(Ord(ParseAmdDiscovery(@Copy[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryBadChecksum),
    'a changed byte breaks the binary''s checksum');

  { The binary's checksum made right again: the table's catches it. }
  Put16(@Copy[0], 8, AmdDiscoveryChecksum(@Copy[10], Binary.Size - 10));
  CheckNumber(Ord(ParseAmdDiscovery(@Copy[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryBadTableChecksum),
    'the IP table''s checksum');

  Copy := System.Copy(Binary.Data);
  CheckNumber(Ord(ParseAmdDiscovery(@Copy[0], Binary.Size - 1, Discovery)), Ord(DiscoveryOutOfBounds),
    'a buffer shorter than the binary''s size');
  CheckNumber(Ord(ParseAmdDiscovery(@Copy[0], 8, Discovery)), Ord(DiscoveryTooSmall), 'eight bytes');

  { The die's offset beyond the binary (checksums made right). }
  Copy := System.Copy(Binary.Data);
  Put16(@Copy[0], Binary.IpTableOffset + 16, $2000);
  Binary.Data := Copy;
  Finish(Binary, 2);
  CheckNumber(Ord(ParseAmdDiscovery(@Binary.Data[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryOutOfBounds),
    'a die offset beyond the binary');

  { Too many IPs for the binary: the walk stops at its end. }
  Binary := BuildBinary(2, 3, SampleIps);
  Put16(@Binary.Data[0], Binary.DieOffset + 2, 5000);
  Finish(Binary, 2);
  CheckNumber(Ord(ParseAmdDiscovery(@Binary.Data[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryOutOfBounds),
    'an IP count running past the binary');

  { A wrong die id. }
  Binary := BuildBinary(2, 3, SampleIps);
  Put16(@Binary.Data[0], Binary.DieOffset, 1);
  Finish(Binary, 2);
  CheckNumber(Ord(ParseAmdDiscovery(@Binary.Data[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryBadDie),
    'a die numbered wrong');

  { An unknown header version. }
  Binary := BuildBinary(2, 3, SampleIps);
  Put16(@Binary.Data[0], 4, 7);
  CheckNumber(Ord(ParseAmdDiscovery(@Binary.Data[0], AmdDiscoveryBytes, Discovery)), Ord(DiscoveryUnknownVersion),
    'header version 7');
end;

procedure TestSamples;
var
  Found: TSearchRec;
  Directory: string;
  Data: TBytes;
  Discovery: TAmdDiscovery;
begin
  Directory := ExtractFilePath(ParamStr(0)) + '../../tools/AmdGpuLogicTest/samples/';
  if FindFirst(Directory + '*-discovery.bin', faAnyFile, Found) <> 0 then
    Exit;
  repeat
    if ReadWholeFile(Directory + Found.Name, Data) and (Length(Data) > 0) then
    begin
      CheckNumber(Ord(ParseAmdDiscovery(@Data[0], Length(Data), Discovery)), Ord(DiscoveryParsed),
        'sample ' + Found.Name);
      Check(AmdIpVersionOf(Discovery, AmdIpGc) <> 0, 'sample ' + Found.Name + ' has a GC');
    end;
  until FindNext(Found) <> 0;
  FindClose(Found);
end;

procedure RunDiscoveryTests;
begin
  CheckNumber(AmdIpVersion(10, 3, 2), $0A030200, 'IP_VERSION(10, 3, 2)');
  CheckNumber(AmdIpMinor(AmdIpVersion(12, 0, 1)), 0, 'minor of 12.0.1');
  CheckNumber(AmdIpRevision(AmdIpVersion(12, 0, 1)), 1, 'revision of 12.0.1');
  Check(StrComp(AmdHardwareIdName(AmdHwIdMp0), 'MP0') = 0, 'hardware id 255 is MP0');
  TestGoodBinaries;
  TestDamagedBinaries;
  TestSamples;
end;

end.
