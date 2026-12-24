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

  The packing follows Linux's drivers/video/hdmi.c (hdmi_avi_infoframe_*,
  hdmi_spd_infoframe_*, hdmi_vendor_infoframe_*), and the frames' contents
  drivers/gpu/drm/drm_edid.c (drm_hdmi_avi_infoframe_from_display_mode,
  drm_hdmi_avi_infoframe_quant_range, drm_hdmi_vendor_infoframe_from_display_mode,
  drm_default_rgb_quant_range):

  Copyright (C) 2012 Avionic Design GmbH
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
  The HDMI infoframes a source sends (docs/architecture/intel-graphics-gen9.md,
  "HDMI infoframes"): the AVI frame from the mode and the sink, the source
  product description, and HDMI's vendor frame, packed with their
  checksums. Pure: tested on the host.
}
unit Drivers.HdmiInfoframes;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Drivers.EdidCta;

const
  HdmiInfoframeVendor = $81;
  HdmiInfoframeAvi = $82;
  HdmiInfoframeSpd = $83;
  HdmiInfoframeHeaderBytes = 4;
  HdmiAviBytes = 13;
  HdmiSpdBytes = 25;
  HdmiVendorBytes = 4;
  { The largest packed frame (the SPD: header and 25 bytes). }
  HdmiMostFrameBytes = HdmiInfoframeHeaderBytes + HdmiSpdBytes;
  { enum hdmi_colorspace, hdmi_scan_mode, hdmi_active_aspect,
    hdmi_quantization_range, hdmi_ycc_quantization_range,
    hdmi_content_type, hdmi_spd_sdi. }
  HdmiColorspaceRgb = 0;
  HdmiScanUnderscan = 2;
  HdmiActiveAspectPicture = 8;
  HdmiQuantizationDefault = 0;
  HdmiQuantizationLimited = 1;
  HdmiQuantizationFull = 2;
  HdmiYccQuantizationLimited = 0;
  HdmiYccQuantizationFull = 1;
  HdmiContentGraphics = 0;
  HdmiSpdSourcePc = 9;
  HdmiNo3dStructure = -1;

type
  THdmiAviInfoframe = record
    Colorspace: Byte;
    ScanMode: Byte;
    Colorimetry: Byte;
    PictureAspect: Byte;
    ActiveAspect: Byte;
    ExtendedColorimetry: Byte;
    Quantization: Byte;
    NonUniformScaling: Byte;
    ItContent: Boolean;
    VideoCode: Byte;
    YccQuantization: Byte;
    ContentType: Byte;
    PixelRepeat: Byte;
    TopBar, BottomBar, LeftBar, RightBar: Word;
  end;

  THdmiVendorInfoframe = record
    HdmiVic: Byte;
    { -1: none (HDMI_3D_STRUCTURE_INVALID). }
    Structure3d: LongInt;
  end;

  THdmiFrameBytes = array[0..HdmiMostFrameBytes - 1] of Byte;

{ drm_default_rgb_quant_range: limited for every CTA format but VIC 1. }
function HdmiDefaultRgbQuantization(const Mode: TDrmModeModeinfo): Byte;
{ drm_hdmi_avi_infoframe_from_display_mode with the RGB colour space,
  then drm_hdmi_avi_infoframe_quant_range for LimitedRange; False for a
  picture aspect the frame cannot carry. }
function BuildHdmiAviInfoframe(const Mode: TDrmModeModeinfo; constref Sink: TCtaSinkInfo; LimitedRange: Boolean;
  out Frame: THdmiAviInfoframe): Boolean;
{ drm_hdmi_vendor_infoframe_from_display_mode (2D: no 3D structure). }
function BuildHdmiVendorInfoframe(const Mode: TDrmModeModeinfo; constref Sink: TCtaSinkInfo;
  out Frame: THdmiVendorInfoframe): Boolean;
{ The packers (header, checksum in byte 3, payload); the frame's length
  in bytes. }
function PackHdmiAviInfoframe(constref Frame: THdmiAviInfoframe; out Bytes: THdmiFrameBytes): LongInt;
function PackHdmiSpdInfoframe(Vendor, Product: PChar; SourceKind: Byte; out Bytes: THdmiFrameBytes): LongInt;
function PackHdmiVendorInfoframe(constref Frame: THdmiVendorInfoframe; out Bytes: THdmiFrameBytes): LongInt;
{ The bytes of a packed frame add up to 0. }
function HdmiInfoframeSumsToZero(constref Bytes: THdmiFrameBytes; Length: LongInt): Boolean;

implementation

uses
  Runtime.Memory,
  Drivers.CeaModes;

function HdmiDefaultRgbQuantization(const Mode: TDrmModeModeinfo): Byte;
begin
  if MatchCeaMode(Mode) > 1 then
    Result := HdmiQuantizationLimited
  else
    Result := HdmiQuantizationFull;
end;

{ drm_mode_hdmi_vic. }
function HdmiVicOf(const Mode: TDrmModeModeinfo; constref Sink: TCtaSinkInfo): Byte;
begin
  if not Sink.HasHdmiInfoframe or ((Mode.Flags and DrmModeFlag3dMask) <> 0) then
    Exit(0);
  Result := MatchHdmiMode(Mode);
end;

function BuildHdmiAviInfoframe(const Mode: TDrmModeModeinfo; constref Sink: TCtaSinkInfo; LimitedRange: Boolean;
  out Frame: THdmiAviInfoframe): Boolean;
var
  Vic, HdmiVic: Byte;
  Aspect: Byte;
  Range: Byte;
begin
  ZeroMemory(@Frame, SizeOf(Frame));
  if (Mode.Flags and DrmModeFlagDoubleClock) <> 0 then
    Frame.PixelRepeat := 1;
  HdmiVic := HdmiVicOf(Mode, Sink);
  { drm_mode_cea_vic: a 4K format goes in the vendor frame instead. }
  Vic := 0;
  if HdmiVic = 0 then
    Vic := MatchCeaMode(Mode);
  Frame.ContentType := HdmiContentGraphics;
  Aspect := (Mode.Flags and DrmModeFlagPictureAspectMask) shr DrmModeFlagPictureAspectShift;
  if Aspect = HdmiPictureAspectNone then
  begin
    if Vic <> 0 then
      Aspect := CeaAspectOfVic(Vic)
    else if HdmiVic <> 0 then
      Aspect := HdmiAspectOfVic(HdmiVic);
  end;
  if Aspect > HdmiPictureAspect16By9 then
  begin
    if Vic <> 0 then
    begin
      if Aspect <> CeaAspectOfVic(Vic) then
        Exit(False);
    end
    else if HdmiVic <> 0 then
    begin
      if Aspect <> HdmiAspectOfVic(HdmiVic) then
        Exit(False);
    end
    else
      Exit(False);
    Aspect := HdmiPictureAspectNone;
  end;
  { vic_for_avi_infoframe: VICs over 64 only to an HDMI 2.0 sink or one
    that lists them. }
  if not IsHdmi2Sink(Sink) and (Vic > 64) and not CtaListsVic(Sink, Vic) then
    Frame.VideoCode := 0
  else
    Frame.VideoCode := Vic;
  Frame.PictureAspect := Aspect;
  Frame.ActiveAspect := HdmiActiveAspectPicture;
  Frame.ScanMode := HdmiScanUnderscan;
  Frame.Colorspace := HdmiColorspaceRgb;
  { drm_hdmi_avi_infoframe_quant_range. }
  if LimitedRange then
    Range := HdmiQuantizationLimited
  else
    Range := HdmiQuantizationFull;
  if Sink.RgbQuantizationSelectable or (Range = HdmiDefaultRgbQuantization(Mode)) then
    Frame.Quantization := Range
  else
    Frame.Quantization := HdmiQuantizationDefault;
  if not IsHdmi2Sink(Sink) or (Range = HdmiQuantizationLimited) then
    Frame.YccQuantization := HdmiYccQuantizationLimited
  else
    Frame.YccQuantization := HdmiYccQuantizationFull;
  Result := True;
end;

function BuildHdmiVendorInfoframe(const Mode: TDrmModeModeinfo; constref Sink: TCtaSinkInfo;
  out Frame: THdmiVendorInfoframe): Boolean;
begin
  Frame.HdmiVic := 0;
  Frame.Structure3d := HdmiNo3dStructure;
  if not Sink.HasHdmiInfoframe then
    Exit(False);
  Frame.HdmiVic := HdmiVicOf(Mode, Sink);
  Result := True;
end;

procedure SetChecksum(var Bytes: THdmiFrameBytes; Length: LongInt);
var
  Index: LongInt;
  Sum: Byte;
begin
  Sum := 0;
  for Index := 0 to Length - 1 do
    Sum := Byte(Sum + Bytes[Index]);
  Bytes[3] := Byte(256 - Sum);
end;

function HdmiInfoframeSumsToZero(constref Bytes: THdmiFrameBytes; Length: LongInt): Boolean;
var
  Index: LongInt;
  Sum: Byte;
begin
  Sum := 0;
  for Index := 0 to Length - 1 do
    Sum := Byte(Sum + Bytes[Index]);
  Result := Sum = 0;
end;

procedure PutHeader(var Bytes: THdmiFrameBytes; FrameType, Version, Length: Byte);
begin
  ZeroMemory(@Bytes, SizeOf(Bytes));
  Bytes[0] := FrameType;
  Bytes[1] := Version;
  Bytes[2] := Length;
  Bytes[3] := 0;
end;

function PackHdmiAviInfoframe(constref Frame: THdmiAviInfoframe; out Bytes: THdmiFrameBytes): LongInt;
var
  Payload: LongInt;
begin
  PutHeader(Bytes, HdmiInfoframeAvi, 2, HdmiAviBytes);
  Payload := HdmiInfoframeHeaderBytes;
  Bytes[Payload] := ((Frame.Colorspace and 3) shl 5) or (Frame.ScanMode and 3);
  if (Frame.ActiveAspect and $F) <> 0 then
    Bytes[Payload] := Bytes[Payload] or (1 shl 4);
  if (Frame.TopBar <> 0) or (Frame.BottomBar <> 0) then
    Bytes[Payload] := Bytes[Payload] or (1 shl 3);
  if (Frame.LeftBar <> 0) or (Frame.RightBar <> 0) then
    Bytes[Payload] := Bytes[Payload] or (1 shl 2);
  Bytes[Payload + 1] := ((Frame.Colorimetry and 3) shl 6) or ((Frame.PictureAspect and 3) shl 4) or
    (Frame.ActiveAspect and $F);
  Bytes[Payload + 2] := ((Frame.ExtendedColorimetry and 7) shl 4) or ((Frame.Quantization and 3) shl 2) or
    (Frame.NonUniformScaling and 3);
  if Frame.ItContent then
    Bytes[Payload + 2] := Bytes[Payload + 2] or (1 shl 7);
  Bytes[Payload + 3] := Frame.VideoCode and $7F;
  Bytes[Payload + 4] := ((Frame.YccQuantization and 3) shl 6) or ((Frame.ContentType and 3) shl 4) or
    (Frame.PixelRepeat and $F);
  Bytes[Payload + 5] := Byte(Frame.TopBar and $FF);
  Bytes[Payload + 6] := Byte(Frame.TopBar shr 8);
  Bytes[Payload + 7] := Byte(Frame.BottomBar and $FF);
  Bytes[Payload + 8] := Byte(Frame.BottomBar shr 8);
  Bytes[Payload + 9] := Byte(Frame.LeftBar and $FF);
  Bytes[Payload + 10] := Byte(Frame.LeftBar shr 8);
  Bytes[Payload + 11] := Byte(Frame.RightBar and $FF);
  Bytes[Payload + 12] := Byte(Frame.RightBar shr 8);
  Result := HdmiInfoframeHeaderBytes + HdmiAviBytes;
  SetChecksum(Bytes, Result);
end;

{ hdmi_spd_infoframe_init: the names cut to 8 and 16 bytes. }
function PackHdmiSpdInfoframe(Vendor, Product: PChar; SourceKind: Byte; out Bytes: THdmiFrameBytes): LongInt;
var
  Index: LongInt;
begin
  PutHeader(Bytes, HdmiInfoframeSpd, 1, HdmiSpdBytes);
  Index := 0;
  while (Index < 8) and (Vendor[Index] <> #0) do
  begin
    Bytes[HdmiInfoframeHeaderBytes + Index] := Ord(Vendor[Index]);
    Inc(Index);
  end;
  Index := 0;
  while (Index < 16) and (Product[Index] <> #0) do
  begin
    Bytes[HdmiInfoframeHeaderBytes + 8 + Index] := Ord(Product[Index]);
    Inc(Index);
  end;
  Bytes[HdmiInfoframeHeaderBytes + 24] := SourceKind;
  Result := HdmiInfoframeHeaderBytes + HdmiSpdBytes;
  SetChecksum(Bytes, Result);
end;

{ hdmi_vendor_infoframe_length, then the pack. }
function PackHdmiVendorInfoframe(constref Frame: THdmiVendorInfoframe; out Bytes: THdmiFrameBytes): LongInt;
var
  Length: Byte;
begin
  { HDMI_3D_STRUCTURE_SIDE_BY_SIDE_HALF is 8. }
  if Frame.Structure3d >= 8 then
    Length := 6
  else if (Frame.HdmiVic <> 0) or (Frame.Structure3d <> HdmiNo3dStructure) then
    Length := 5
  else
    Length := HdmiVendorBytes;
  PutHeader(Bytes, HdmiInfoframeVendor, 1, Length);
  Bytes[4] := $03;
  Bytes[5] := $0C;
  Bytes[6] := $00;
  if Frame.Structure3d <> HdmiNo3dStructure then
  begin
    Bytes[7] := 2 shl 5;
    Bytes[8] := (Frame.Structure3d and $F) shl 4;
  end
  else if Frame.HdmiVic <> 0 then
  begin
    Bytes[7] := 1 shl 5;
    Bytes[8] := Frame.HdmiVic;
  end
  else
    Bytes[7] := 0;
  Result := HdmiInfoframeHeaderBytes + Length;
  SetChecksum(Bytes, Result);
end;

end.
