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

{ Written by tools/Vc4Test/make-vc4-values.py from Linux 7.3.7's vc4 driver: do not edit. }

const
  { vc6_hdmi_phy_settings: TMDS rates from, to, and the four lanes' words
    (TX_PHY_CTL_0, _1, _2, _CK) vc6_hdmi_phy_init writes for them. }
  PhyRangeCount = 3;
  PhyRanges: array[0..PhyRangeCount - 1] of TPhyRange = (
    (MinimumHertz: 0; MaximumHertz: 222000000; Lanes: ($80828700, $80828700, $80828700, $80828700)),
    (MinimumHertz: 222000001; MaximumHertz: 297000000; Lanes: ($C0870000, $C0870000, $C0870000, $C0870800)),
    (MinimumHertz: 297000001; MaximumHertz: 597000044; Lanes: ($848F8700, $848F8700, $848F8700, $849F8F00)));
  { csc_coeffs[range][colour space], three rows of five, for the C
    stepping's converters 0-5 (range limited first). }
  HvsCscCoefficients: array[0..5, 0..14] of LongWord = (
    ($004A8542, $00000000, $0066254A, $00000000, $FF908A0D, $004A8542, $FFE6ED5D, $FFCBF856, $00000000, $0043C9A3, $004A8542, $00811A54, $00000000, $00000000, $FF759502),
    ($004A8542, $00000000, $0072BC44, $00000000, $FF83F312, $004A8542, $FFF25A22, $FFDDE4D0, $00000000, $00267064, $004A8542, $00873197, $00000000, $00000000, $FF6F7DC0),
    ($004A8542, $00000000, $006B4A17, $00000000, $FF8B653F, $004A8542, $FFF402D9, $FFDDE4D0, $00000000, $0024C7AE, $004A8542, $008912CC, $00000000, $00000000, $FF6D9C8B),
    ($00400000, $00000000, $0059BA5E, $00000000, $FFA645A1, $00400000, $FFE9F9AC, $FFD24B97, $00000000, $0043BABB, $00400000, $00716872, $00000000, $00000000, $FF8E978D),
    ($00400000, $00000000, $0064C985, $00000000, $FF9B367A, $00400000, $FFF402E1, $FFE20A40, $00000000, $0029F2DE, $00400000, $0076C226, $00000000, $00000000, $FF893DD9),
    ($00400000, $00000000, $005E3F14, $00000000, $FFA1C0EB, $00400000, $FFF577F6, $FFDB580F, $00000000, $002F2FFA, $00400000, $007868DB, $00000000, $00000000, $FF879724));
  { mitchell_netravali_1_3_1_3_kernel (its six words; the upload mirrors
    five of them after). }
  HvsKernelHalfWords = 6;
  HvsFilterKernel: array[0..HvsKernelHalfWords - 1] of LongWord = ($07EBFC00, $07E3EDF8, $004805FD, $01DCA432, $0355769B, $0001C6E3);
  { vc5_hdmi_csc_full_rgb_to_rgb[limited range]. }
  HdmiRgbCsc: array[0..1, 0..11] of Word = (
    ($2000, $0000, $0000, $0000, $0000, $2000, $0000, $0000, $0000, $0000, $2000, $0000),
    ($1B80, $0000, $0000, $0400, $0000, $1B80, $0000, $0400, $0000, $0000, $1B80, $0400));
  { hvs_formats's one-plane RGB formats: DRM_FORMAT_*, HVS_PIXEL_FORMAT_*,
    pixel_order_hvs5, and drm_fourcc.c's cpp and has_alpha. }
  HvsFormatCount = 24;
  HvsFormats: array[0..HvsFormatCount - 1] of TVc4Format = (
    (Drm: $34325258; Hvs: 7; Order: 2; BytesPerPixel: 4; HasAlpha: False),
    (Drm: $34325241; Hvs: 7; Order: 2; BytesPerPixel: 4; HasAlpha: True),
    (Drm: $34324241; Hvs: 7; Order: 3; BytesPerPixel: 4; HasAlpha: True),
    (Drm: $34324258; Hvs: 7; Order: 3; BytesPerPixel: 4; HasAlpha: False),
    (Drm: $36314752; Hvs: 4; Order: 2; BytesPerPixel: 2; HasAlpha: False),
    (Drm: $36314742; Hvs: 4; Order: 3; BytesPerPixel: 2; HasAlpha: False),
    (Drm: $35315241; Hvs: 3; Order: 2; BytesPerPixel: 2; HasAlpha: True),
    (Drm: $35315258; Hvs: 3; Order: 2; BytesPerPixel: 2; HasAlpha: False),
    (Drm: $34324752; Hvs: 5; Order: 2; BytesPerPixel: 3; HasAlpha: False),
    (Drm: $34324742; Hvs: 5; Order: 3; BytesPerPixel: 3; HasAlpha: False),
    (Drm: $30335258; Hvs: 16; Order: 2; BytesPerPixel: 4; HasAlpha: False),
    (Drm: $30335241; Hvs: 16; Order: 2; BytesPerPixel: 4; HasAlpha: True),
    (Drm: $30334241; Hvs: 16; Order: 3; BytesPerPixel: 4; HasAlpha: True),
    (Drm: $30334258; Hvs: 16; Order: 3; BytesPerPixel: 4; HasAlpha: False),
    (Drm: $38424752; Hvs: 0; Order: 2; BytesPerPixel: 1; HasAlpha: False),
    (Drm: $38524742; Hvs: 0; Order: 3; BytesPerPixel: 1; HasAlpha: False),
    (Drm: $32315258; Hvs: 1; Order: 2; BytesPerPixel: 2; HasAlpha: False),
    (Drm: $32315241; Hvs: 1; Order: 2; BytesPerPixel: 2; HasAlpha: True),
    (Drm: $32314258; Hvs: 1; Order: 3; BytesPerPixel: 2; HasAlpha: False),
    (Drm: $32314241; Hvs: 1; Order: 3; BytesPerPixel: 2; HasAlpha: True),
    (Drm: $32315842; Hvs: 1; Order: 1; BytesPerPixel: 2; HasAlpha: False),
    (Drm: $32314142; Hvs: 1; Order: 1; BytesPerPixel: 2; HasAlpha: True),
    (Drm: $32315852; Hvs: 1; Order: 0; BytesPerPixel: 2; HasAlpha: False),
    (Drm: $32314152; Hvs: 1; Order: 0; BytesPerPixel: 2; HasAlpha: True));
