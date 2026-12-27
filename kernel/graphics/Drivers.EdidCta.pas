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

  The parsing follows Linux's drivers/gpu/drm/drm_edid.c
  (edid_block_check, edid_filter_invalid_blocks, the cea_db iterator,
  drm_parse_cea_ext, drm_parse_hdmi_vsdb_video, drm_parse_hdmi_forum_scds,
  drm_parse_vcdb, parse_cta_vdb, parse_cta_y420vdb, _drm_detect_hdmi_monitor,
  _drm_detect_monitor_audio):

  Copyright (c) 2006 Luc Verhaegen (quirks list)
  Copyright (c) 2007-2008 Intel Corporation
    Jesse Barnes <jesse.barnes@intel.com>
  Copyright 2010 Red Hat, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sub license,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the
  next paragraph) shall be included in all copies or substantial portions
  of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NON-INFRINGEMENT. IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
  DEALINGS IN THE SOFTWARE.
}

{
  What a sink's CTA-861 extension blocks say about it
  (docs/architecture/intel-graphics-gen9.md, "EDID extension blocks"):
  whether it is HDMI, takes audio and infoframes, can select the RGB
  quantization range, has SCDC and scrambling, and which VICs its video
  data blocks list. Pure: tested on the host.
}
unit Drivers.EdidCta;

{$mode objfpc}

interface

const
  EdidBlockBytes = 128;
  { The most blocks read (the base and seven extensions). }
  EdidMostBlocks = 8;
  CtaExtensionTag = $02;
  { The CTA data block tags. }
  CtaBlockAudio = 1;
  CtaBlockVideo = 2;
  CtaBlockVendor = 3;
  CtaBlockSpeaker = 4;
  CtaBlockExtended = 7;
  CtaExtendedVideoCapability = 0;
  CtaExtendedYcbcr420Video = 14;
  CtaExtendedYcbcr420CapabilityMap = 15;
  CtaExtendedHdmiForumScdb = $79;
  HdmiIeeeOui = $000C03;
  HdmiForumIeeeOui = $C45DD8;
  { Byte 3 of a CTA extension. }
  CtaBasicAudio = 1 shl 6;
  CtaYcbcr444 = 1 shl 5;
  CtaYcbcr422 = 1 shl 4;
  { EDID_CEA_VCDB_QS. }
  CtaVcdbQuantizationSelectable = 1 shl 6;
  CtaMostVics = 64;

type
  TCtaSinkInfo = record
    { A CTA extension was there (its revision, the first one's). }
    HasCta: Boolean;
    CtaRevision: Byte;
    IsHdmi: Boolean;
    HasAudio: Boolean;
    HasHdmiInfoframe: Boolean;
    RgbQuantizationSelectable: Boolean;
    Ycbcr444, Ycbcr422, Ycbcr420: Boolean;
    DviDual: Boolean;
    { Kilohertz, 0 when the sink gave none. }
    MaximumTmdsClock: LongWord;
    ScdcSupported: Boolean;
    ScdcReadRequest: Boolean;
    ScramblingSupported: Boolean;
    ScramblingLowRates: Boolean;
    SourcePhysicalAddress: Word;
    VicCount: LongInt;
    Vics: array[0..CtaMostVics - 1] of Byte;
  end;

{ edid_block_check of one block (Base: the header too). }
function EdidBlockChecksumValid(Block: PByte): Boolean;
function EdidBlockValid(Block: PByte; Base: Boolean): Boolean;
{ The blocks the base block says follow it (at most EdidMostBlocks - 1). }
function EdidExtensionCount(Base: PByte): LongInt;
{ edid_filter_invalid_blocks: moves the valid blocks down over the
  invalid ones, fixes the extension count and checksum of the base, and
  gives how many are left. A CTA block with a bad checksum stays, as in
  edid_block_status_valid. }
function FilterEdidBlocks(Edid: PByte; Blocks: LongInt): LongInt;
type
  { Reads one 128-byte block; False when the transfer failed. }
  TEdidBlockReader = function(Context: Pointer; Block: LongWord; Data: PByte): Boolean;

{ The extension part of _drm_do_get_edid and edid_block_read: with a
  valid base block at Edid[0..127], reads each extension (up to four
  tries until it is valid), fails when a read fails, and drops the
  invalid blocks. Blocks is how many are left (1 when there are none). }
function ReadEdidExtensions(Reader: TEdidBlockReader; Context: Pointer; Edid: PByte; out Blocks: LongInt): Boolean;
{ drm_parse_cea_ext and the detection helpers over every block. }
procedure ParseCtaExtensions(Edid: PByte; Blocks: LongInt; out Info: TCtaSinkInfo);
{ is_hdmi2_sink. }
function IsHdmi2Sink(constref Info: TCtaSinkInfo): Boolean;
{ cta_vdb_has_vic. }
function CtaListsVic(constref Info: TCtaSinkInfo; Vic: Byte): Boolean;

implementation

uses
  Runtime.Memory,
  Drivers.CeaModes;

function EdidBlockChecksumValid(Block: PByte): Boolean;
var
  Index: LongInt;
  Sum: Byte;
begin
  Sum := 0;
  for Index := 0 to EdidBlockBytes - 1 do
    Sum := Byte(Sum + Block[Index]);
  Result := Sum = 0;
end;

function HeaderValid(Block: PByte): Boolean;
const
  Header: array[0..7] of Byte = (0, $FF, $FF, $FF, $FF, $FF, $FF, 0);
var
  Index: LongInt;
begin
  for Index := 0 to 7 do
    if Block[Index] <> Header[Index] then
      Exit(False);
  Result := True;
end;

function EdidBlockValid(Block: PByte; Base: Boolean): Boolean;
begin
  if Base then
    Exit(HeaderValid(Block) and EdidBlockChecksumValid(Block) and (Block[18] = 1));
  Result := EdidBlockChecksumValid(Block) or (Block[0] = CtaExtensionTag);
end;

function EdidExtensionCount(Base: PByte): LongInt;
begin
  Result := Base[126];
  if Result > EdidMostBlocks - 1 then
    Result := EdidMostBlocks - 1;
end;

function FilterEdidBlocks(Edid: PByte; Blocks: LongInt): LongInt;
var
  Index: LongInt;
  Sum: Byte;
begin
  Result := 0;
  { The base block was trusted already, as in Linux. }
  for Index := 0 to Blocks - 1 do
    if (Index = 0) or EdidBlockValid(@Edid[Index * EdidBlockBytes], False) then
    begin
      if Index <> Result then
        CopyMemory(@Edid[Result * EdidBlockBytes], @Edid[Index * EdidBlockBytes], EdidBlockBytes);
      Inc(Result);
    end;
  if (Result = 0) or (Result = Blocks) and (Edid[126] = Blocks - 1) then
    Exit;
  Edid[126] := Byte(Result - 1);
  Sum := 0;
  for Index := 0 to EdidBlockBytes - 2 do
    Sum := Byte(Sum + Edid[Index]);
  Edid[127] := Byte(-Sum);
end;

function ReadEdidExtensions(Reader: TEdidBlockReader; Context: Pointer; Edid: PByte; out Blocks: LongInt): Boolean;
var
  Count, Block, Try_: LongInt;
  Invalid: Boolean;
  Valid: Boolean;
begin
  Blocks := 1;
  Count := EdidExtensionCount(Edid);
  Invalid := False;
  for Block := 1 to Count do
  begin
    Valid := False;
    for Try_ := 0 to 3 do
    begin
      if not Reader(Context, Block, @Edid[Block * EdidBlockBytes]) then
        Exit(False);
      Valid := EdidBlockValid(@Edid[Block * EdidBlockBytes], False);
      if Valid then
        Break;
    end;
    if not Valid then
      Invalid := True;
  end;
  Blocks := Count + 1;
  if Invalid then
    Blocks := FilterEdidBlocks(Edid, Blocks);
  Result := True;
end;

function IsHdmi2Sink(constref Info: TCtaSinkInfo): Boolean;
begin
  Result := Info.ScdcSupported or Info.Ycbcr420;
end;

function CtaListsVic(constref Info: TCtaSinkInfo; Vic: Byte): Boolean;
var
  Index: LongInt;
begin
  if Vic = 0 then
    Exit(False);
  for Index := 0 to Info.VicCount - 1 do
    if Info.Vics[Index] = Vic then
      Exit(True);
  Result := False;
end;

{ One data block: Data points at its tag byte, Length is its payload. }
function VendorOui(Data: PByte; Length: LongInt): LongWord;
begin
  if Length < 3 then
    Exit($FFFFFFFF);
  Result := Data[1] or (LongWord(Data[2]) shl 8) or (LongWord(Data[3]) shl 16);
end;

function ExtendedTag(Data: PByte; Length: LongInt): LongInt;
begin
  if Length < 1 then
    Exit(-1);
  Result := Data[1];
end;

{ drm_parse_hdmi_vsdb_video. }
procedure ParseHdmiVsdb(Data: PByte; Length: LongInt; var Info: TCtaSinkInfo);
begin
  Info.SourcePhysicalAddress := (Word(Data[4]) shl 8) or Data[5];
  if Length >= 6 then
    Info.DviDual := (Data[6] and 1) <> 0;
  if Length >= 7 then
    Info.MaximumTmdsClock := LongWord(Data[7]) * 5000;
  if (Length >= 8) and ((Data[8] and (1 shl 5)) <> 0) then
    Info.HasHdmiInfoframe := True;
end;

{ drm_parse_hdmi_forum_scds (the TMDS and SCDC parts). }
procedure ParseHdmiForumScds(Data: PByte; var Info: TCtaSinkInfo);
var
  MaximumTmds: LongWord;
begin
  Info.HasHdmiInfoframe := True;
  if (Data[6] and $80) <> 0 then
  begin
    Info.ScdcSupported := True;
    if (Data[6] and $40) <> 0 then
      Info.ScdcReadRequest := True;
  end;
  if Data[5] <> 0 then
  begin
    MaximumTmds := LongWord(Data[5]) * 5000;
    if MaximumTmds > 340000 then
      Info.MaximumTmdsClock := MaximumTmds;
    if Info.ScdcSupported then
    begin
      Info.ScramblingSupported := True;
      if (Data[6] and $08) <> 0 then
        Info.ScramblingLowRates := True;
    end;
  end;
end;

{ parse_cta_vdb. }
procedure ParseVideoBlock(Data: PByte; Length: LongInt; var Info: TCtaSinkInfo);
var
  Index: LongInt;
  Vic: Byte;
  Entry: TCeaModeEntry;
begin
  for Index := 1 to Length do
  begin
    if Info.VicCount >= CtaMostVics then
      Exit;
    Vic := SvdToVic(Data[Index]);
    if not CeaModeOfVic(Vic, Entry) then
      Vic := 0;
    Info.Vics[Info.VicCount] := Vic;
    Inc(Info.VicCount);
  end;
end;

{ parse_cta_y420cmdb: an empty map (every format) or any bit set in
  its first 8 bytes means 4:2:0. }
procedure ParseYcbcr420CapabilityMap(Data: PByte; Length: LongInt; var Info: TCtaSinkInfo);
var
  Index: LongInt;
  MapLength: LongInt;
begin
  MapLength := Length - 1;
  if MapLength <= 0 then
  begin
    Info.Ycbcr420 := True;
    Exit;
  end;
  if MapLength > 8 then
    MapLength := 8;
  for Index := 0 to MapLength - 1 do
    if Data[2 + Index] <> 0 then
      Info.Ycbcr420 := True;
end;

{ parse_cta_y420vdb: any valid VIC there means 4:2:0. }
procedure ParseYcbcr420Block(Data: PByte; Length: LongInt; var Info: TCtaSinkInfo);
var
  Index: LongInt;
  Entry: TCeaModeEntry;
begin
  for Index := 2 to Length do
    if CeaModeOfVic(SvdToVic(Data[Index]), Entry) then
      Info.Ycbcr420 := True;
end;

procedure ParseDataBlock(Data: PByte; Length: LongInt; var Info: TCtaSinkInfo);
var
  Tag: LongInt;
begin
  Tag := Data[0] shr 5;
  if (Tag = CtaBlockVendor) and (VendorOui(Data, Length) = HdmiIeeeOui) and (Length >= 5) then
  begin
    { _drm_detect_hdmi_monitor. }
    Info.IsHdmi := True;
    ParseHdmiVsdb(Data, Length, Info);
  end
  else if ((Tag = CtaBlockVendor) and (VendorOui(Data, Length) = HdmiForumIeeeOui) and (Length >= 7)) or
    ((Tag = CtaBlockExtended) and (ExtendedTag(Data, Length) = CtaExtendedHdmiForumScdb) and (Length >= 7)) then
    ParseHdmiForumScds(Data, Info)
  else if (Tag = CtaBlockExtended) and (ExtendedTag(Data, Length) = CtaExtendedYcbcr420CapabilityMap) then
    ParseYcbcr420CapabilityMap(Data, Length, Info)
  else if (Tag = CtaBlockExtended) and (ExtendedTag(Data, Length) = CtaExtendedYcbcr420Video) then
    ParseYcbcr420Block(Data, Length, Info)
  else if (Tag = CtaBlockExtended) and (ExtendedTag(Data, Length) = CtaExtendedVideoCapability) and
    (Length = 2) then
  begin
    if (Data[2] and CtaVcdbQuantizationSelectable) <> 0 then
      Info.RgbQuantizationSelectable := True;
  end
  else if Tag = CtaBlockVideo then
    ParseVideoBlock(Data, Length, Info)
  else if Tag = CtaBlockAudio then
    Info.HasAudio := True;
end;

{ __cea_db_iter_edid_next and __cea_db_iter_current_block over one CTA
  extension (revision 3 or later, a data block collection of d - 4
  bytes). }
procedure ParseDataBlocks(Extension: PByte; var Info: TCtaSinkInfo);
var
  Index, Finish, Length: LongInt;
begin
  if Extension[1] < 3 then
    Exit;
  if (Extension[2] < 4) or (Extension[2] > 127) then
    Exit;
  Index := 4;
  Finish := Index + Extension[2] - 4;
  while Index + 1 <= Finish do
  begin
    Length := Extension[Index] and $1F;
    if Index + 1 + Length > Finish then
      Exit;
    ParseDataBlock(@Extension[Index], Length, Info);
    Inc(Index, 1 + Length);
  end;
end;

procedure ParseCtaExtensions(Edid: PByte; Blocks: LongInt; out Info: TCtaSinkInfo);
var
  Block: LongInt;
  Extension: PByte;
begin
  ZeroMemory(@Info, SizeOf(Info));
  for Block := 1 to Blocks - 1 do
  begin
    Extension := @Edid[Block * EdidBlockBytes];
    if Extension[0] <> CtaExtensionTag then
      Continue;
    if not Info.HasCta then
    begin
      Info.HasCta := True;
      Info.CtaRevision := Extension[1];
    end;
    Info.Ycbcr444 := (Extension[3] and CtaYcbcr444) <> 0;
    Info.Ycbcr422 := (Extension[3] and CtaYcbcr422) <> 0;
    if (Extension[3] and CtaBasicAudio) <> 0 then
      Info.HasAudio := True;
  end;
  for Block := 1 to Blocks - 1 do
  begin
    Extension := @Edid[Block * EdidBlockBytes];
    if Extension[0] = CtaExtensionTag then
      ParseDataBlocks(Extension, Info);
  end;
end;

end.
