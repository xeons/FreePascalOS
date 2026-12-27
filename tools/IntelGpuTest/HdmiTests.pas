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
  EDID extension blocks, the CTA-861 formats, the HDMI infoframes and the
  Intel HDMI plan (Drivers.EdidCta, Drivers.CeaModes,
  Drivers.HdmiInfoframes, Drivers.IntelHdmiPlan) against what Linux
  7.3.7's drm_edid.c, hdmi.c and intel_hdmi.c give; the Asus E210MA's
  panel EDID when the hardware report is there.
}
unit HdmiTests;

{$mode objfpc}

interface

{ ReportFolder: the hardware report's folder ('' to skip its EDID). }
procedure RunHdmiTests(const ReportFolder: string);

implementation

uses
  SysUtils,
  Abi.Graphics,
  Drivers.CeaModes,
  Drivers.EdidCta,
  Drivers.HdmiInfoframes,
  Drivers.IntelHdmiPlan,
  Drivers.IntelGen9Dpll,
  IntelTestSupport;

type
  TTestEdid = array[0..EdidMostBlocks * EdidBlockBytes - 1] of Byte;

function CeaMode(Vic: Byte): TDrmModeModeinfo;
var
  Entry: TCeaModeEntry;
begin
  CeaModeOfVic(Vic, Entry);
  Result := ModeOfCeaEntry(Entry);
  { As a monitor's mode comes: no picture aspect in the flags. }
  Result.Flags := Result.Flags and not DrmModeFlagPictureAspectMask;
end;

procedure FixChecksum(var Edid: TTestEdid; Block: LongInt);
var
  Index: LongInt;
  Sum: Byte;
begin
  Sum := 0;
  for Index := 0 to EdidBlockBytes - 2 do
    Sum := Byte(Sum + Edid[Block * EdidBlockBytes + Index]);
  Edid[Block * EdidBlockBytes + EdidBlockBytes - 1] := Byte(-Sum);
end;

procedure MakeBase(var Edid: TTestEdid; Extensions: Byte);
const
  Header: array[0..7] of Byte = (0, $FF, $FF, $FF, $FF, $FF, $FF, 0);
begin
  FillChar(Edid, SizeOf(Edid), 0);
  Move(Header, Edid[0], 8);
  Edid[18] := 1;
  Edid[19] := 3;
  Edid[126] := Extensions;
  FixChecksum(Edid, 0);
end;

{ A CTA block: SVDs 16 (native), 4 and 95; an audio block; HDMI's
  vendor block (300 MHz); the HDMI Forum's (600 MHz, SCDC, scrambling
  under 340 MHz); a VCDB with QS. }
procedure MakeCta(var Edid: TTestEdid; Block: LongInt);
const
  Blocks: array[0..26] of Byte = (
    (2 shl 5) or 3, $90, $04, $5F,
    (1 shl 5) or 3, $09, $07, $07,
    (3 shl 5) or 7, $03, $0C, $00, $10, $00, $00, $3C,
    (3 shl 5) or 7, $D8, $5D, $C4, $01, $78, $88, $00,
    (7 shl 5) or 2, $00, $40);
var
  Base: LongInt;
begin
  Base := Block * EdidBlockBytes;
  Edid[Base] := CtaExtensionTag;
  Edid[Base + 1] := 3;
  Edid[Base + 2] := 4 + Length(Blocks);
  Edid[Base + 3] := CtaBasicAudio or CtaYcbcr444 or CtaYcbcr422;
  Move(Blocks, Edid[Base + 4], Length(Blocks));
  FixChecksum(Edid, Block);
end;

procedure TestCeaModes;
var
  From1, From193, Hdmi: LongInt;
  Mode: TDrmModeModeinfo;
  Entry: TCeaModeEntry;
begin
  CeaFormatCounts(From1, From193, Hdmi);
  CheckNumber(From1, 127, 'drm_edid.c: VICs 1-127');
  CheckNumber(From193, 27, 'and 193-219');
  CheckNumber(Hdmi, 4, 'and HDMI VICs 1-4');
  Check(CeaModeOfVic(16, Entry) and (Entry.Clock = 148500) and (Entry.HorizontalTotal = 2200) and
    (Entry.VerticalTotal = 1125) and (Entry.Aspect = HdmiPictureAspect16By9), 'VIC 16 is 1080p60 16:9');
  Check(not CeaModeOfVic(128, Entry) and not CeaModeOfVic(0, Entry) and not CeaModeOfVic(220, Entry),
    'VICs 0, 128 and 220 have no format');
  CheckNumber(MatchCeaMode(CeaMode(16)), 16, 'drm_match_cea_mode: 1080p60');
  CheckNumber(MatchCeaMode(CeaMode(1)), 1, '640x480 is VIC 1');
  Mode := CeaMode(16);
  Mode.Clock := 148352;
  CheckNumber(MatchCeaMode(Mode), 16, 'the 59.94 Hz clock matches through cea_mode_alternate_clock');
  Mode := CeaMode(2);
  Mode.Clock := 27027;
  CheckNumber(MatchCeaMode(Mode), 2, '480p''s table clock is the 59.94 Hz one; 60 Hz matches too');
  Mode := CeaMode(8);
  Inc(Mode.VsyncStart);
  Inc(Mode.VsyncEnd);
  Inc(Mode.Vtotal);
  CheckNumber(MatchCeaMode(Mode), 8, 'cea_mode_alternate_timings: VIC 8 with a 263-line frame');
  Mode := CeaMode(16);
  Mode.Flags := Mode.Flags or (LongWord(HdmiPictureAspect4By3) shl DrmModeFlagPictureAspectShift);
  CheckNumber(MatchCeaMode(Mode), 0, 'a 4:3 aspect asked of 1080p matches nothing');
  Mode := CeaMode(16);
  Mode.Htotal := 2201;
  CheckNumber(MatchCeaMode(Mode), 0, 'other timings match nothing');
  CheckNumber(MatchCeaMode(CeaMode(95)), 95, 'VIC 95 is 3840x2160@30');
  CheckNumber(MatchHdmiMode(CeaMode(95)), 1, 'drm_match_hdmi_mode: and HDMI VIC 1');
  CheckNumber(MatchCeaMode(CeaMode(97)), 97, '3840x2160@60 is VIC 97');
  CheckNumber(MatchHdmiMode(CeaMode(97)), 0, 'which has no HDMI VIC');
  CheckNumber(SvdToVic($90), 16, 'svd_to_vic: bit 7 is the native flag below 65');
  CheckNumber(SvdToVic(193), 193, 'but part of VICs 193 on');
end;

procedure TestCtaParsing;
var
  Edid: TTestEdid;
  Info: TCtaSinkInfo;
begin
  MakeBase(Edid, 1);
  MakeCta(Edid, 1);
  ParseCtaExtensions(@Edid[0], 2, Info);
  Check(Info.HasCta and (Info.CtaRevision = 3), 'a CTA extension, revision 3');
  Check(Info.IsHdmi, 'HDMI''s vendor block: an HDMI sink');
  Check(Info.HasAudio, 'basic audio and an audio block');
  Check(Info.HasHdmiInfoframe, 'the HDMI Forum block: infoframes');
  Check(Info.RgbQuantizationSelectable, 'the VCDB''s QS bit');
  Check(Info.ScdcSupported and Info.ScramblingSupported and Info.ScramblingLowRates,
    'drm_parse_hdmi_forum_scds: SCDC, scrambling, under 340 MHz too');
  CheckNumber(Info.MaximumTmdsClock, 600000, 'the HDMI Forum''s 600 MHz over the vendor block''s 300');
  Check(Info.Ycbcr444 and Info.Ycbcr422 and not Info.Ycbcr420, 'YCbCr 4:4:4 and 4:2:2 from byte 3');
  Check((Info.VicCount = 3) and (Info.Vics[0] = 16) and (Info.Vics[1] = 4) and (Info.Vics[2] = 95),
    'parse_cta_vdb: VICs 16, 4, 95');
  Check(IsHdmi2Sink(Info) and CtaListsVic(Info, 95) and not CtaListsVic(Info, 97), 'an HDMI 2.0 sink listing 95');
  { A CTA block with a bad checksum is kept (edid_block_status_valid). }
  Inc(Edid[EdidBlockBytes + 127]);
  Check(EdidBlockValid(@Edid[EdidBlockBytes], False), 'a CTA block with a bad checksum stays valid');
  Edid[EdidBlockBytes] := $F0;
  Check(not EdidBlockValid(@Edid[EdidBlockBytes], False), 'another kind does not');
  { Revision 2 has no data block collection Linux reads. }
  MakeBase(Edid, 1);
  MakeCta(Edid, 1);
  Edid[EdidBlockBytes + 1] := 2;
  ParseCtaExtensions(@Edid[0], 2, Info);
  Check(Info.HasCta and Info.HasAudio and not Info.IsHdmi, 'revision 2: byte 3''s audio, no data blocks');
  { No extension: a DVI monitor. }
  MakeBase(Edid, 0);
  ParseCtaExtensions(@Edid[0], 1, Info);
  Check(not Info.HasCta and not Info.IsHdmi and not Info.HasAudio, 'no extension: not HDMI, no audio');
end;

{ One revision 3 CTA extension at block 1 holding the data blocks. }
procedure MakeCtaWith(var Edid: TTestEdid; const Blocks: array of Byte);
var
  Base: LongInt;
begin
  MakeBase(Edid, 1);
  Base := EdidBlockBytes;
  FillChar(Edid[Base], EdidBlockBytes, 0);
  Edid[Base] := CtaExtensionTag;
  Edid[Base + 1] := 3;
  Edid[Base + 2] := 4 + Length(Blocks);
  Move(Blocks[0], Edid[Base + 4], Length(Blocks));
  FixChecksum(Edid, 1);
end;

{ parse_cta_y420cmdb: an empty map is every format, else any bit. }
procedure TestYcbcr420CapabilityMap;
var
  Edid: TTestEdid;
  Info: TCtaSinkInfo;
begin
  MakeCtaWith(Edid, [(7 shl 5) or 1, $0F]);
  ParseCtaExtensions(@Edid[0], 2, Info);
  Check(Info.Ycbcr420 and IsHdmi2Sink(Info), 'Y420CMDB without a map: every format 4:2:0, an HDMI 2.0 sink');
  MakeCtaWith(Edid, [(7 shl 5) or 2, $0F, $00]);
  ParseCtaExtensions(@Edid[0], 2, Info);
  Check(not Info.Ycbcr420, 'Y420CMDB with an empty bitmap: no 4:2:0');
  MakeCtaWith(Edid, [(7 shl 5) or 3, $0F, $00, $02]);
  ParseCtaExtensions(@Edid[0], 2, Info);
  Check(Info.Ycbcr420, 'Y420CMDB with the second SVD''s bit: 4:2:0');
end;

var
  ReaderEdid: TTestEdid;
  ReaderCalls: LongInt;
  ReaderFailBlock: LongInt;

function ReadTestBlock(Context: Pointer; Block: LongWord; Data: PByte): Boolean;
begin
  Inc(ReaderCalls);
  if LongInt(Block) = ReaderFailBlock then
    Exit(False);
  Move(ReaderEdid[Block * EdidBlockBytes], Data^, EdidBlockBytes);
  Result := True;
end;

procedure TestExtensionReading;
var
  Edid: TTestEdid;
  Blocks: LongInt;
begin
  { Blocks 1 (bad, not CTA) and 2 (CTA: read through the segment). }
  MakeBase(ReaderEdid, 2);
  ReaderEdid[EdidBlockBytes] := $F0;
  ReaderEdid[EdidBlockBytes + 5] := 1;
  MakeCta(ReaderEdid, 2);
  Move(ReaderEdid, Edid, EdidBlockBytes);
  ReaderCalls := 0;
  ReaderFailBlock := -1;
  Check(ReadEdidExtensions(@ReadTestBlock, nil, @Edid[0], Blocks), 'two extensions read');
  CheckNumber(ReaderCalls, 4 + 1, 'edid_block_read: four tries of the bad block, one of the good');
  CheckNumber(Blocks, 2, 'edid_filter_invalid_blocks: the bad block dropped');
  Check((Edid[EdidBlockBytes] = CtaExtensionTag) and (Edid[126] = 1) and EdidBlockChecksumValid(@Edid[0]),
    'the CTA block moved down, the count and checksum fixed');
  ReaderFailBlock := 2;
  Move(ReaderEdid, Edid, EdidBlockBytes);
  Check(not ReadEdidExtensions(@ReadTestBlock, nil, @Edid[0], Blocks), 'a block that does not read loses the EDID');
  CheckNumber(EdidExtensionCount(@ReaderEdid[0]), 2, 'the extension count');
  ReaderEdid[126] := 200;
  CheckNumber(EdidExtensionCount(@ReaderEdid[0]), 7, 'at most seven extensions are read');
end;

procedure TestInfoframes;
var
  Edid: TTestEdid;
  Sink, Dvi: TCtaSinkInfo;
  Avi: THdmiAviInfoframe;
  Vendor: THdmiVendorInfoframe;
  Bytes: THdmiFrameBytes;
  Length: LongInt;
  Frame: TIntelDipFrame;
  Mode: TDrmModeModeinfo;
begin
  { An HDMI 1.4 sink (the vendor block only). }
  MakeBase(Edid, 1);
  MakeCta(Edid, 1);
  { The HDMI Forum block's OUI spoilt. }
  Edid[EdidBlockBytes + 4 + 17] := 0;
  FixChecksum(Edid, 1);
  ParseCtaExtensions(@Edid[0], 2, Sink);
  Check(Sink.IsHdmi and not Sink.ScdcSupported and not Sink.HasHdmiInfoframe, 'an HDMI 1.4 sink');
  FillChar(Dvi, SizeOf(Dvi), 0);
  CheckNumber(HdmiDefaultRgbQuantization(CeaMode(16)), HdmiQuantizationLimited, 'CTA formats are limited range');
  CheckNumber(HdmiDefaultRgbQuantization(CeaMode(1)), HdmiQuantizationFull, 'but VIC 1');
  Check(BuildHdmiAviInfoframe(CeaMode(16), Sink, True, Avi), 'the AVI frame of 1080p60');
  Length := PackHdmiAviInfoframe(Avi, Bytes);
  CheckNumber(Length, 17, 'hdmi_avi_infoframe_pack: 4 + 13 bytes');
  Check((Bytes[0] = $82) and (Bytes[1] = 2) and (Bytes[2] = 13), 'AVI version 2, 13 bytes');
  Check((Bytes[4] = $12) and (Bytes[5] = $28) and (Bytes[6] = $04) and (Bytes[7] = 16) and (Bytes[8] = 0),
    'RGB underscan, 16:9 with the active aspect, limited, VIC 16');
  CheckNumber(Bytes[3], $21, 'the checksum');
  Check(HdmiInfoframeSumsToZero(Bytes, Length), 'which makes the bytes add up to 0');
  IntelDipFrameOf(VideoDipEnableAviHsw, HswVideoDipAviData, Bytes, Length, Frame);
  Check((Frame.Dwords[0] = $000D0282) and (Frame.Dwords[1] = $04281221) and (Frame.Dwords[2] = $10) and
    (Frame.Dwords[7] = 0), 'intel_write_infoframe: the hole at byte 3, padded to 32 bytes');
  Mode := CeaMode(16);
  Mode.Hdisplay := 1024;
  Check(BuildHdmiAviInfoframe(Mode, Sink, False, Avi) and (Avi.VideoCode = 0) and
    (Avi.PictureAspect = HdmiPictureAspectNone) and (Avi.Quantization = HdmiQuantizationFull),
    'a mode that is no CTA format: no VIC or aspect, full range');
  Check(BuildHdmiAviInfoframe(CeaMode(16), Dvi, False, Avi) and (Avi.Quantization = HdmiQuantizationDefault),
    'full range for a limited format without QS: the default Q');
  Check(BuildHdmiAviInfoframe(CeaMode(97), Sink, True, Avi) and (Avi.VideoCode = 0),
    'vic_for_avi_infoframe: VIC 97 not to an HDMI 1.4 sink that does not list it');
  Mode := CeaMode(16);
  Mode.Flags := Mode.Flags or (LongWord(HdmiPictureAspect64By27) shl DrmModeFlagPictureAspectShift);
  Check(BuildHdmiAviInfoframe(Mode, Sink, True, Avi) and (Avi.PictureAspect = HdmiPictureAspectNone) and
    (Avi.VideoCode = 0), '1080p at 64:27 is VIC 76: the aspect only by the VIC, which is over 64');
  Mode := CeaMode(16);
  Mode.Flags := Mode.Flags or (LongWord(HdmiPictureAspect256By135) shl DrmModeFlagPictureAspectShift);
  Check(not BuildHdmiAviInfoframe(Mode, Sink, True, Avi), 'a 256:135 1080p is no format: refused');
  Length := PackHdmiSpdInfoframe('Intel', 'Integrated gfx', HdmiSpdSourcePc, Bytes);
  Check((Length = 29) and (Bytes[0] = $83) and (Bytes[1] = 1) and (Bytes[2] = 25) and (Bytes[4] = Ord('I')) and
    (Bytes[12] = Ord('I')) and (Bytes[25] = Ord('x')) and (Bytes[26] = 0) and (Bytes[28] = 9) and HdmiInfoframeSumsToZero(Bytes, Length),
    'the SPD: "Intel", "Integrated gfx", a PC');
  { HDMI 2.0 sink: the vendor frame and HDMI VIC 1 for 4K30. }
  MakeBase(Edid, 1);
  MakeCta(Edid, 1);
  ParseCtaExtensions(@Edid[0], 2, Sink);
  Check(BuildHdmiVendorInfoframe(CeaMode(95), Sink, Vendor) and (Vendor.HdmiVic = 1), 'HDMI VIC 1 for 4K30');
  Length := PackHdmiVendorInfoframe(Vendor, Bytes);
  Check((Length = 9) and (Bytes[0] = $81) and (Bytes[2] = 5) and (Bytes[4] = 3) and (Bytes[5] = $0C) and
    (Bytes[7] = $20) and (Bytes[8] = 1) and HdmiInfoframeSumsToZero(Bytes, Length), 'packed with the OUI, length 5');
  Check(BuildHdmiAviInfoframe(CeaMode(95), Sink, True, Avi) and (Avi.VideoCode = 0) and
    (Avi.PictureAspect = HdmiPictureAspect16By9), 'and no VIC in the AVI frame');
  Check(BuildHdmiVendorInfoframe(CeaMode(16), Sink, Vendor) and (Vendor.HdmiVic = 0), '1080p: no HDMI VIC');
  Length := PackHdmiVendorInfoframe(Vendor, Bytes);
  Check((Length = 8) and (Bytes[7] = 0), 'a 2D vendor frame of length 4');
  Check(BuildHdmiAviInfoframe(CeaMode(16), Sink, False, Avi) and (Avi.YccQuantization = HdmiYccQuantizationFull),
    'YQ full only to an HDMI 2.0 sink at full range');
end;

procedure TestIntelPlan;
var
  Edid: TTestEdid;
  Sink, Dvi: TCtaSinkInfo;
  Plan: TIntelHdmiPlan;
  Mode: TDrmModeModeinfo;
  Dividers: TBroxtonDividers;
begin
  CheckNumber(IntelHdmiSourceMaximumTmds(10, 0), 594000, 'Gemini Lake: 594 MHz');
  CheckNumber(IntelHdmiSourceMaximumTmds(9, 0), 300000, 'Broxton: 300 MHz');
  CheckNumber(IntelHdmiSourceMaximumTmds(10, 340000), 340000, 'under the VBT''s limit');
  MakeBase(Edid, 1);
  MakeCta(Edid, 1);
  ParseCtaExtensions(@Edid[0], 2, Sink);
  FillChar(Dvi, SizeOf(Dvi), 0);
  CheckNumber(IntelHdmiPortClockLimit(594000, Sink, True), 594000, 'the source''s under the sink''s 600 MHz');
  CheckNumber(IntelHdmiPortClockLimit(594000, Dvi, False), 165000, 'a DVI sink: single link');
  Check(IntelHdmiPortClockProblem(594000, 594000, True) = nil, '594 MHz on Gemini Lake');
  Check(IntelHdmiPortClockProblem(460000, 594000, True) <> nil, 'not 446-480 MHz there');
  Check(IntelHdmiPortClockProblem(230000, 594000, False) <> nil, 'nor 223-240 MHz anywhere');
  Check(IntelHdmiPortClockProblem(24000, 594000, False) <> nil, 'nor under 25 MHz');
  Check(FindBroxtonHdmiDividers(594000, Dividers), 'the port PLL makes 594 MHz');
  Check(PlanIntelHdmi(CeaMode(97), Sink, 24, 594000, 594000, Plan), 'planning 4K60 on Gemini Lake');
  Check(Plan.HasHdmiSink and Plan.HasInfoframe and Plan.HasAudio and Plan.LimitedColorRange,
    'HDMI with infoframes, audio, limited range');
  Check(Plan.Scrambling and Plan.HighTmdsClockRatio, 'above 340 MHz: scrambling at the 1/40 ratio');
  Check((Plan.Avi.Enable = VideoDipEnableAviHsw) and (Plan.Spd.Enable = VideoDipEnableSpdHsw) and
    (Plan.Vendor.Enable = VideoDipEnableVendorHsw) and Plan.SendGcp and (Plan.Gcp = 0),
    'AVI, SPD, the vendor frame and GCP (8 bpc: no colour indication)');
  Check(PlanIntelHdmi(CeaMode(16), Sink, 24, 148500, 594000, Plan) and Plan.Scrambling and
    not Plan.HighTmdsClockRatio, 'a sink scrambling under 340 MHz scrambles 1080p at 1/10');
  Check(PlanIntelHdmi(CeaMode(16), Sink, 24, 148500, 300000, Plan) and not Plan.Scrambling,
    'Broxton (300 MHz) never scrambles');
  Check(PlanIntelHdmi(CeaMode(16), Dvi, 24, 148500, 594000, Plan) and not Plan.HasHdmiSink and
    not Plan.HasInfoframe and not Plan.HasAudio and not Plan.LimitedColorRange and (Plan.Avi.Enable = 0),
    'a DVI sink: nothing sent, full range');
  Mode := CeaMode(16);
  Check(not IntelGcpDefaultPhasePossible(24, Mode) and IntelGcpDefaultPhasePossible(36, Mode),
    'gcp_default_phase_possible: not at 8 bpc, at 12 bpc for 1080p');
  Mode.Hdisplay := 1366;
  Check(not IntelGcpDefaultPhasePossible(30, Mode), 'not at 10 bpc for an unaligned width');
  CheckNumber(IntelDipRegister(HswVideoDipControl, 1), $61200, 'transcoder B''s VIDEO_DIP_CTL');
  CheckNumber(IntelDipRegister(HswVideoDipGcp, $F), $6F210, 'the eDP transcoder''s GCP');
end;

procedure TestReportEdid(const ReportFolder: string);
var
  Name: string;
  Handle: THandle;
  Edid: TTestEdid;
  Info: TCtaSinkInfo;
begin
  Name := IncludeTrailingPathDelimiter(ReportFolder) + 'edid-display0.bin';
  if (ReportFolder = '') or not FileExists(Name) then
  begin
    WriteLn('  (no hardware report EDID: skipped)');
    Exit;
  end;
  FillChar(Edid, SizeOf(Edid), 0);
  Handle := FileOpen(Name, fmOpenRead);
  FileRead(Handle, Edid[0], EdidBlockBytes);
  FileClose(Handle);
  Check(EdidBlockValid(@Edid[0], True), 'the Asus E210MA''s panel EDID is valid');
  CheckNumber(EdidExtensionCount(@Edid[0]), 0, 'with no extension blocks');
  ParseCtaExtensions(@Edid[0], 1, Info);
  Check(not Info.HasCta and not Info.IsHdmi and not Info.HasAudio, 'so no CTA data: an eDP panel without audio');
end;

procedure RunHdmiTests(const ReportFolder: string);
begin
  TestCeaModes;
  TestCtaParsing;
  TestYcbcr420CapabilityMap;
  TestExtensionReading;
  TestInfoframes;
  TestIntelPlan;
  TestReportEdid(ReportFolder);
end;

end.
