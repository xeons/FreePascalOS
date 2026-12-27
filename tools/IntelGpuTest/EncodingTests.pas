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
  The Intel driver's encodings: platforms by device ID, south bridges,
  the stolen memory and GGTT size from GGC and BDSM, GGTT and PPGTT
  entries, and transcoder timings as modes (with the 1920x1080 144 Hz
  panel of an Alder Lake-P laptop, AUO B173HAN04.9, as the EDID gives
  it).
}
unit EncodingTests;

{$mode objfpc}

interface

procedure RunPlatformTests;
procedure RunStolenMemoryTests;
procedure RunGttEntryTests;
procedure RunModeTimingTests;
procedure RunTopologyTests;

implementation

uses
  SysUtils,
  Abi.Graphics,
  Drivers.Edid,
  Drivers.IntelPlatforms,
  Drivers.IntelStolen,
  Drivers.IntelGttEntries,
  Drivers.IntelModeTimings,
  Drivers.IntelGtTopology,
  IntelTestSupport;

const
  { The panel's EDID base block (AUO B173HAN04.9, 17.3" 1920x1080: 144
    Hz in the first detailed timing, 60 Hz in the second). }
  PanelEdid: array[0..127] of Byte = (
    $00, $FF, $FF, $FF, $FF, $FF, $FF, $00, $06, $AF, $8F, $97, $00, $00, $00, $00,
    $03, $1E, $01, $04, $A5, $26, $16, $78, $03, $70, $75, $93, $58, $5A, $94, $29,
    $20, $50, $54, $00, $00, $00, $01, $01, $01, $01, $01, $01, $01, $01, $01, $01,
    $01, $01, $01, $01, $01, $01, $CE, $8F, $80, $B6, $70, $38, $88, $40, $30, $20,
    $A5, $00, $7E, $D7, $10, $00, $00, $18, $EC, $3B, $80, $B6, $70, $38, $88, $40,
    $30, $20, $A5, $00, $7E, $D7, $10, $00, $00, $18, $00, $00, $00, $FD, $00, $3C,
    $90, $B0, $B0, $25, $01, $0A, $20, $20, $20, $20, $20, $20, $00, $00, $00, $FE,
    $00, $42, $31, $37, $33, $48, $41, $4E, $30, $34, $2E, $39, $20, $0A, $00, $7A);

procedure RunPlatformTests;
var
  Facts: TIntelPlatformFacts;
begin
  Check(FindIntelPlatform($46A6, Facts), '46A6 is known');
  Check(Facts.Platform = IntelPlatformAlderLakeP, '46A6 is Alder Lake-P');
  CheckNumber(Facts.GraphicsVersion, 12, 'Alder Lake-P''s graphics version');
  CheckNumber(Facts.DisplayVersion, 13, 'Alder Lake-P''s display version');
  Check(Facts.HasDisplayPageTable, 'Alder Lake-P scans tiled buffers through a display page table');
  Check(StrComp(Facts.DmcFirmware, 'i915/adlp_dmc.bin') = 0, 'Alder Lake-P''s DMC file');
  Check(FindIntelPlatform($9A49, Facts) and (Facts.Platform = IntelPlatformTigerLake) and (Facts.GtLevel = 2),
    '9A49 is Tiger Lake GT2');
  CheckNumber(Facts.DisplayVersion, 12, 'Tiger Lake''s display version');
  Check(FindIntelPlatform($9A60, Facts) and (Facts.GtLevel = 1), '9A60 is Tiger Lake GT1');
  Check(FindIntelPlatform($A7A0, Facts) and (Facts.Platform = IntelPlatformRaptorLakeP), 'A7A0 is Raptor Lake-P');
  Check(FindIntelPlatform($46D1, Facts) and (Facts.Platform = IntelPlatformAlderLakeN), '46D1 is Alder Lake-N');
  Check(not FindIntelPlatform($3E9B, Facts) and (Facts.Platform = IntelPlatformNone), 'Coffee Lake is not taken');
  Check(SouthBridgeOfDeviceId($5182) = IntelSouthBridgeAlderPoint, '5182 (Alder Lake PCH eSPI) is Alder Point');
  Check(SouthBridgeOfDeviceId($A082) = IntelSouthBridgeTigerPoint, 'A082 is Tiger Point');
  Check(SouthBridgeOfDeviceId($2918) = IntelSouthBridgeOther, 'QEMU''s ICH9 is another');
end;

procedure RunStolenMemoryTests;
var
  Stolen: TIntelStolenMemory;
begin
  { GMS 05h (160 MiB), GGMS 3 (8 MiB of entries). }
  DecodeIntelStolenMemory($05C0, $7C000001, $00000000, Stolen);
  CheckNumber(Stolen.Size, QWord(160) * 1024 * 1024, 'GMS 05h''s stolen memory');
  CheckNumber(Stolen.Base, $7C000000, 'BDSM''s base without its lock bit');
  CheckNumber(Stolen.GgttEntryBytes, 8 * 1024 * 1024, 'GGMS 3''s entries');
  CheckNumber(Stolen.GgttSpan, QWord(4) * 1024 * 1024 * 1024, 'the GGTT''s span');
  CheckNumber(DecodeDataStolenSize($F0C0), 4 * 1024 * 1024, 'GMS F0h''s 4 MiB');
  CheckNumber(DecodeDataStolenSize($F1C0), 8 * 1024 * 1024, 'GMS F1h''s 8 MiB');
  CheckNumber(DecodeGgttEntryBytes($0500), 0, 'GGMS 0: no GGTT');
  DecodeIntelStolenMemory($0240, $00100000, $00000001, Stolen);
  CheckNumber(Stolen.Base, $100100000, 'a stolen base above 4 GiB');
  CheckNumber(Stolen.GgttEntryBytes, 2 * 1024 * 1024, 'GGMS 1''s entries');
end;

procedure RunGttEntryTests;
begin
  CheckNumber(EncodeGgttEntry($12345678000), $12345678001, 'a GGTT entry');
  CheckNumber(EncodeGgttEntry(QWord($FFFF123456789FFF)), $0000123456789001, 'a GGTT entry keeps bits 45:12');
  CheckNumber(GgttEntryAddress($12345678001), $12345678000, 'a GGTT entry''s address');
  Check(GgttEntryIsPresent(1) and not GgttEntryIsPresent($1000), 'the present bit');
  CheckNumber(EncodePpgttEntry($1000, IntelPatWriteBack, False), $1003, 'a write-back PPGTT entry');
  CheckNumber(EncodePpgttEntry($1000, IntelPatUncached, False), $101B, 'an uncached PPGTT entry (PAT 3)');
  CheckNumber(EncodePpgttEntry($1000, IntelPatWriteThrough, True), $1011, 'a read-only write-through entry');
  CheckNumber(EncodePpgttEntry($1000, 4, False), $1083, 'PAT bit 2 is entry bit 7');
  CheckNumber(EncodePageDirectoryEntry($ABCDE000), $ABCDE003, 'a page directory entry');
  CheckNumber(PpgttTableIndex($0000FFFFFFFFF000, 0), 511, 'the last page table entry');
  CheckNumber(PpgttTableIndex($0000FFFFFFFFF000, 3), 511, 'the last PML4 entry of 48 bits');
  CheckNumber(PpgttTableIndex($0000008000000000, 3), 1, 'the second PML4 entry');
  CheckNumber(PpgttTableIndex($0000000040000000, 2), 1, 'the second page directory pointer');
  CheckNumber(PpgttTableIndex($0000000000201000, 1), 1, 'the second page directory');
  CheckNumber(PpgttTableIndex($0000000000201000, 0), 1, 'the second page table entry');
end;

procedure RunModeTimingTests;
var
  Timing: TEdidDetailedTiming;
  Registers: TIntelTimingRegisters;
  Mode: TDrmModeModeinfo;
  Back: TDrmModeModeinfo;
  Width: LongWord;
  Height: LongWord;
  Clock: LongWord;
begin
  Check(ReadEdidDetailedTiming(@PanelEdid[0], 0, Timing), 'the panel''s first detailed timing');
  CheckNumber(Timing.ClockKilohertz, 368140, 'its clock');
  CheckNumber(Timing.HorizontalActive, 1920, 'its width');
  CheckNumber(Timing.HorizontalBlank, 182, 'its horizontal blank');
  CheckNumber(Timing.HorizontalSyncOffset, 48, 'its horizontal sync offset');
  CheckNumber(Timing.HorizontalSyncWidth, 32, 'its horizontal sync width');
  CheckNumber(Timing.VerticalActive, 1080, 'its height');
  CheckNumber(Timing.VerticalBlank, 136, 'its vertical blank');
  CheckNumber(Timing.VerticalSyncOffset, 10, 'its vertical sync offset');
  CheckNumber(Timing.VerticalSyncWidth, 5, 'its vertical sync width');
  Check(not Timing.PositiveHorizontalSync and not Timing.PositiveVerticalSync, 'its negative syncs');
  Check(ReadEdidDetailedTiming(@PanelEdid[0], 1, Timing) and (Timing.ClockKilohertz = 153400),
    'the second timing is 60 Hz''s 153.4 MHz');
  Check(not ReadEdidDetailedTiming(@PanelEdid[0], 2, Timing), 'the range descriptor is not a timing');
  { The registers the firmware leaves for the 144 Hz timing (each field
    minus one), as hsw_get_pipe_config reads them. }
  Registers.Htotal := ((2102 - 1) shl 16) or (1920 - 1);
  Registers.Hblank := ((2102 - 1) shl 16) or (1920 - 1);
  Registers.Hsync := ((1920 + 48 + 32 - 1) shl 16) or (1920 + 48 - 1);
  Registers.Vtotal := ((1216 - 1) shl 16) or (1080 - 1);
  Registers.Vblank := ((1216 - 1) shl 16) or (1080 - 1);
  Registers.Vsync := ((1080 + 10 + 5 - 1) shl 16) or (1080 + 10 - 1);
  Registers.PipeSource := ((1920 - 1) shl 16) or (1080 - 1);
  TimingRegistersToMode(Registers, 0, 368140, Mode);
  CheckNumber(Mode.Hdisplay, 1920, 'the mode''s width');
  CheckNumber(Mode.Htotal, 2102, 'the mode''s horizontal total');
  CheckNumber(Mode.HsyncStart, 1968, 'the mode''s horizontal sync start');
  CheckNumber(Mode.HsyncEnd, 2000, 'the mode''s horizontal sync end');
  CheckNumber(Mode.Vdisplay, 1080, 'the mode''s height');
  CheckNumber(Mode.Vtotal, 1216, 'the mode''s vertical total');
  CheckNumber(Mode.VsyncStart, 1090, 'the mode''s vertical sync start');
  CheckNumber(Mode.VsyncEnd, 1095, 'the mode''s vertical sync end');
  CheckNumber(Mode.Vrefresh, 144, 'the mode''s refresh');
  Check((Mode.Flags and DrmModeFlagNhsync) <> 0, 'no positive sync bits: negative syncs');
  Check(StrComp(@Mode.Name[0], '1920x1080') = 0, 'the mode''s name');
  TimingRegistersToMode(Registers, $00030000, 368140, Mode);
  Check((Mode.Flags and (DrmModeFlagPhsync or DrmModeFlagPvsync)) = (DrmModeFlagPhsync or DrmModeFlagPvsync),
    'the DDI function''s sync polarities');
  ModeToTimingRegisters(Mode, Registers);
  TimingRegistersToMode(Registers, 0, Mode.Clock, Back);
  Check((Back.Htotal = Mode.Htotal) and (Back.HsyncStart = Mode.HsyncStart) and (Back.VsyncEnd = Mode.VsyncEnd) and
    (Back.Vdisplay = Mode.Vdisplay), 'a mode through the registers and back');
  DecodePipeSource(Registers.PipeSource, Width, Height);
  Check((Width = 1920) and (Height = 1080), 'the pipe source size');
  { A clock measured at 144.03 Hz is within 0.1% of the EDID's. }
  Clock := ClockFromRefresh(2102, 1216, 144030);
  Check(Abs(Int64(Clock) - 368140) < 370, 'the clock of a measured refresh is ' + IntToStr(Clock));
  CheckNumber(ClockFromLinkMn(270000, 0, 0), 0, 'no link N: no clock');
end;

procedure RunTopologyTests;
var
  Topology: TIntelGtTopology;
  Answer: array[0..63] of Byte;
  Header: ^TDrmI915QueryTopologyInfo;
  Data: PByte;
begin
  { GT2: six DSS, all EU pairs enabled: 96 EUs. }
  DecodeGtTopology($3F, $00, Topology);
  CheckNumber(Topology.SubsliceCount, 6, 'GT2''s dual subslices');
  CheckNumber(Topology.EuMask, $FFFF, 'GT2''s EUs per DSS');
  CheckNumber(Topology.EuTotal, 96, 'GT2''s EUs');
  { Two DSS fused off, one EU pair off: 4 * 14. }
  DecodeGtTopology($0F, $80, Topology);
  CheckNumber(Topology.EuTotal, 56, 'a fused GT''s EUs');
  CheckNumber(Topology.EuMask, $3FFF, 'the last pair off');
  CheckNumber(TopologyQueryBytes(Topology), 16 + 14, 'the topology answer''s bytes');
  BuildTopologyQuery(Topology, @Answer[0]);
  Header := @Answer[0];
  Check((Header^.MaxSlices = 1) and (Header^.MaxSubslices = 6) and (Header^.MaxEusPerSubslice = 16),
    'the topology answer''s maxima');
  Check((Header^.SubsliceOffset = 1) and (Header^.SubsliceStride = 1) and (Header^.EuOffset = 2) and
    (Header^.EuStride = 2), 'the topology answer''s offsets');
  Data := @Answer[16];
  Check((Data[0] = 1) and (Data[1] = $0F), 'the slice and DSS masks');
  Check((Data[2] = $FF) and (Data[3] = $3F) and (Data[2 + 4 * 2] = 0), 'DSS 0''s EUs, DSS 4 fused off');
  { RPM_CONFIG0: crystal 19.2 MHz (1 in bits 5:3), CTC shift 3: no division. }
  CheckNumber(DecodeTimestampFrequency((1 shl 3) or (3 shl 1), 0, 0), 19200000, 'a 19.2 MHz timestamp');
  CheckNumber(DecodeTimestampFrequency((2 shl 3) or (2 shl 1), 0, 0), 19200000, '38.4 MHz halved');
  CheckNumber(DecodeTimestampFrequency(0, 1, 23), 24000000 + 1000000, 'the divider: 24 MHz plus 1/1');
  CheckNumber(ClockFromLinkMn(270000, 371811, 524288), 191477, 'a DP link''s pixel clock from M/N');
end;

end.
