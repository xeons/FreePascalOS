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

  The computations follow Linux's drivers/gpu/drm/i915/display/
  intel_dpll_mgr.c (icl_dp_combo_pll_*_values, icl_calc_wrpll,
  icl_wrpll_get_multipliers, icl_wrpll_params_populate,
  icl_calc_dpll_state, icl_ddi_combo_pll_get_freq, Display WA
  #22010492432), intel_cdclk.c (adlp_cdclk_table, bxt_calc_cdclk,
  cdclk_divider, bxt_cdclk_ctl, skl_cdclk_decimal, the pixel rate's
  minimum CDCLK) and intel_display.c (intel_link_compute_m_n):

  Copyright 2006-2017 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The display's clocks for modesetting (docs/architecture/intel-graphics.md, "Full
  modesetting"): the combo PHY ports' DPLL settings for a DisplayPort
  link rate (i915's tables) or an HDMI port clock (the DCO divider
  search), as DPLL_CFGCR0/1 values and read back; the CDCLK a mode needs
  on display 13 (ADL-P's table) and its CDCLK_CTL; the DisplayPort data
  and link M/N of a mode on a link. All clocks in kHz. Pure: tested on
  the host.
}
unit Drivers.IntelDisplayClocks;

{$mode objfpc}

interface

type
  TComboPllParameters = record
    DcoInteger: LongWord;
    DcoFraction: LongWord;
    { As written: PDIV 1 (2), 2 (3), 4 (5), 8 (7); KDIV 1, 2, 4 (3). }
    Pdiv: LongWord;
    Kdiv: LongWord;
    QdivMode: LongWord;
    QdivRatio: LongWord;
  end;

  TCdclkChoice = record
    Cdclk: LongWord;
    Vco: LongWord;
    Ratio: LongWord;
  end;

  TLinkMN = record
    DataM: LongWord;
    DataN: LongWord;
    LinkM: LongWord;
    LinkN: LongWord;
    TransferUnit: LongWord;
  end;

{ A DisplayPort link rate's combo PLL settings (162000 .. 810000) for the
  reference clock (19200, 24000 or 38400); False for a rate not in the
  tables. }
function ComputeComboDpPll(LinkRate, ReferenceClock: LongWord; out Parameters: TComboPllParameters): Boolean;
{ An HDMI port clock's (the TMDS character rate) settings; False if no
  divider puts the DCO in its range. }
function ComputeComboHdmiPll(PortClock, ReferenceClock: LongWord; out Parameters: TComboPllParameters): Boolean;
{ DPLL_CFGCR0/1 (display 12+), with WA #22010492432 at 38.4 MHz. }
procedure EncodeComboPll(const Parameters: TComboPllParameters; ReferenceClock: LongWord;
  out Cfgcr0, Cfgcr1: LongWord);
{ The port clock DPLL_CFGCR0/1 give (icl_ddi_combo_pll_get_freq). }
function ComboPllPortClock(Cfgcr0, Cfgcr1, ReferenceClock: LongWord): LongWord;
{ The lowest CDCLK of display 13's table for ReferenceClock at least
  MinimumCdclk; False if none is. }
function ChooseAdlpCdclk(MinimumCdclk, ReferenceClock: LongWord; out Choice: TCdclkChoice): Boolean;
{ The CDCLK a pipe needs for PixelRate (two pixels a clock, 90%). }
function MinimumCdclkForPixelRate(PixelRate: LongWord): LongWord;
{ CDCLK_CTL for a choice, on Pipe (-1: none). }
function EncodeCdclkControl(const Choice: TCdclkChoice; Pipe: LongInt): LongWord;
{ The M/N values of a mode (PixelClock, 24-bit colour: BitsPerPixel) on
  Lanes lanes at LinkRate (8b/10b, no FEC or DSC). }
procedure ComputeLinkMN(BitsPerPixel, Lanes, PixelClock, LinkRate: LongWord; out Values: TLinkMN);
{ Whether a mode fits a link (8b/10b): its data rate within the link's. }
function ModeFitsLink(BitsPerPixel, PixelClock, Lanes, LinkRate: LongWord): Boolean;

implementation

type
  TDpPllEntry = record
    Rate: LongWord;
    Parameters: TComboPllParameters;
  end;

  TCdclkEntry = record
    Reference: LongWord;
    Cdclk: LongWord;
    Ratio: LongWord;
  end;

const
  Dp24MHz: array[0..7] of TDpPllEntry = (
    (Rate: 540000; Parameters: (DcoInteger: $151; DcoFraction: $4000; Pdiv: 2; Kdiv: 1; QdivMode: 0; QdivRatio: 0)),
    (Rate: 270000; Parameters: (DcoInteger: $151; DcoFraction: $4000; Pdiv: 2; Kdiv: 2; QdivMode: 0; QdivRatio: 0)),
    (Rate: 162000; Parameters: (DcoInteger: $151; DcoFraction: $4000; Pdiv: 4; Kdiv: 2; QdivMode: 0; QdivRatio: 0)),
    (Rate: 324000; Parameters: (DcoInteger: $151; DcoFraction: $4000; Pdiv: 4; Kdiv: 1; QdivMode: 0; QdivRatio: 0)),
    (Rate: 216000; Parameters: (DcoInteger: $168; DcoFraction: $0000; Pdiv: 1; Kdiv: 2; QdivMode: 1; QdivRatio: 2)),
    (Rate: 432000; Parameters: (DcoInteger: $168; DcoFraction: $0000; Pdiv: 1; Kdiv: 2; QdivMode: 0; QdivRatio: 0)),
    (Rate: 648000; Parameters: (DcoInteger: $195; DcoFraction: $0000; Pdiv: 2; Kdiv: 1; QdivMode: 0; QdivRatio: 0)),
    (Rate: 810000; Parameters: (DcoInteger: $151; DcoFraction: $4000; Pdiv: 1; Kdiv: 1; QdivMode: 0; QdivRatio: 0)));
  { Also the 38.4 MHz values (the PLL halves that reference). }
  Dp19MHz: array[0..7] of TDpPllEntry = (
    (Rate: 540000; Parameters: (DcoInteger: $1A5; DcoFraction: $7000; Pdiv: 2; Kdiv: 1; QdivMode: 0; QdivRatio: 0)),
    (Rate: 270000; Parameters: (DcoInteger: $1A5; DcoFraction: $7000; Pdiv: 2; Kdiv: 2; QdivMode: 0; QdivRatio: 0)),
    (Rate: 162000; Parameters: (DcoInteger: $1A5; DcoFraction: $7000; Pdiv: 4; Kdiv: 2; QdivMode: 0; QdivRatio: 0)),
    (Rate: 324000; Parameters: (DcoInteger: $1A5; DcoFraction: $7000; Pdiv: 4; Kdiv: 1; QdivMode: 0; QdivRatio: 0)),
    (Rate: 216000; Parameters: (DcoInteger: $1C2; DcoFraction: $0000; Pdiv: 1; Kdiv: 2; QdivMode: 1; QdivRatio: 2)),
    (Rate: 432000; Parameters: (DcoInteger: $1C2; DcoFraction: $0000; Pdiv: 1; Kdiv: 2; QdivMode: 0; QdivRatio: 0)),
    (Rate: 648000; Parameters: (DcoInteger: $1FA; DcoFraction: $2000; Pdiv: 2; Kdiv: 1; QdivMode: 0; QdivRatio: 0)),
    (Rate: 810000; Parameters: (DcoInteger: $1A5; DcoFraction: $7000; Pdiv: 1; Kdiv: 1; QdivMode: 0; QdivRatio: 0)));

  AdlpCdclk: array[0..14] of TCdclkEntry = (
    (Reference: 19200; Cdclk: 172800; Ratio: 27), (Reference: 19200; Cdclk: 192000; Ratio: 20),
    (Reference: 19200; Cdclk: 307200; Ratio: 32), (Reference: 19200; Cdclk: 556800; Ratio: 58),
    (Reference: 19200; Cdclk: 652800; Ratio: 68),
    (Reference: 24000; Cdclk: 176000; Ratio: 22), (Reference: 24000; Cdclk: 192000; Ratio: 16),
    (Reference: 24000; Cdclk: 312000; Ratio: 26), (Reference: 24000; Cdclk: 552000; Ratio: 46),
    (Reference: 24000; Cdclk: 648000; Ratio: 54),
    (Reference: 38400; Cdclk: 179200; Ratio: 14), (Reference: 38400; Cdclk: 192000; Ratio: 10),
    (Reference: 38400; Cdclk: 307200; Ratio: 16), (Reference: 38400; Cdclk: 556800; Ratio: 29),
    (Reference: 38400; Cdclk: 652800; Ratio: 34));

  HdmiDividers: array[0..45] of LongWord = (2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28, 30, 32, 36, 40, 42, 44, 48,
    50, 52, 54, 56, 60, 64, 66, 68, 70, 72, 76, 78, 80, 84, 88, 90, 92, 96, 98, 100, 102, 3, 5, 7, 9, 15, 21);

  DcoMinimum = 7998000;
  DcoMaximum = 10000000;
  DataLinkMNMask = $FFFFFF;
  DataLinkNMaximum = $800000;

function ComputeComboDpPll(LinkRate, ReferenceClock: LongWord; out Parameters: TComboPllParameters): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to 7 do
  begin
    if ReferenceClock = 24000 then
    begin
      if Dp24MHz[Index].Rate = LinkRate then
      begin
        Parameters := Dp24MHz[Index].Parameters;
        Exit(True);
      end;
    end
    else if Dp19MHz[Index].Rate = LinkRate then
    begin
      Parameters := Dp19MHz[Index].Parameters;
      Exit(True);
    end;
  end;
end;

{ icl_wrpll_ref_clock: 38.4 MHz is used as 19.2 (the PLL divides it). }
function WrpllReference(ReferenceClock: LongWord): LongWord;
begin
  if ReferenceClock = 38400 then
    Result := 19200
  else
    Result := ReferenceClock;
end;

procedure GetMultipliers(BestDivider: LongWord; out Pdiv, Qdiv, Kdiv: LongWord);
begin
  Pdiv := 0;
  Qdiv := 0;
  Kdiv := 0;
  if (BestDivider mod 2) = 0 then
  begin
    if BestDivider = 2 then
    begin
      Pdiv := 2;
      Qdiv := 1;
      Kdiv := 1;
    end
    else if (BestDivider mod 4) = 0 then
    begin
      Pdiv := 2;
      Qdiv := BestDivider div 4;
      Kdiv := 2;
    end
    else if (BestDivider mod 6) = 0 then
    begin
      Pdiv := 3;
      Qdiv := BestDivider div 6;
      Kdiv := 2;
    end
    else if (BestDivider mod 5) = 0 then
    begin
      Pdiv := 5;
      Qdiv := BestDivider div 10;
      Kdiv := 2;
    end
    else if (BestDivider mod 14) = 0 then
    begin
      Pdiv := 7;
      Qdiv := BestDivider div 14;
      Kdiv := 2;
    end;
  end
  else if (BestDivider = 3) or (BestDivider = 5) or (BestDivider = 7) then
  begin
    Pdiv := BestDivider;
    Qdiv := 1;
    Kdiv := 1;
  end
  else
  begin
    Pdiv := BestDivider div 3;
    Qdiv := 1;
    Kdiv := 3;
  end;
end;

function ComputeComboHdmiPll(PortClock, ReferenceClock: LongWord; out Parameters: TComboPllParameters): Boolean;
var
  AfeClock: QWord;
  Middle: QWord;
  Index: LongInt;
  Dco: QWord;
  Centrality: QWord;
  BestCentrality: QWord;
  BestDivider: LongWord;
  BestDco: QWord;
  Pdiv: LongWord;
  Qdiv: LongWord;
  Kdiv: LongWord;
  Scaled: QWord;
begin
  AfeClock := QWord(PortClock) * 5;
  Middle := (DcoMinimum + DcoMaximum) div 2;
  BestCentrality := High(QWord);
  BestDivider := 0;
  BestDco := 0;
  for Index := 0 to High(HdmiDividers) do
  begin
    Dco := AfeClock * HdmiDividers[Index];
    if (Dco <= DcoMaximum) and (Dco >= DcoMinimum) then
    begin
      if Dco > Middle then
        Centrality := Dco - Middle
      else
        Centrality := Middle - Dco;
      if Centrality < BestCentrality then
      begin
        BestCentrality := Centrality;
        BestDivider := HdmiDividers[Index];
        BestDco := Dco;
      end;
    end;
  end;
  Result := BestDivider <> 0;
  if not Result then
    Exit;
  GetMultipliers(BestDivider, Pdiv, Qdiv, Kdiv);
  case Kdiv of
    1: Parameters.Kdiv := 1;
    2: Parameters.Kdiv := 2;
  else
    Parameters.Kdiv := 4;
  end;
  case Pdiv of
    2: Parameters.Pdiv := 1;
    3: Parameters.Pdiv := 2;
    5: Parameters.Pdiv := 4;
  else
    Parameters.Pdiv := 8;
  end;
  Parameters.QdivRatio := Qdiv;
  if Qdiv = 1 then
    Parameters.QdivMode := 0
  else
    Parameters.QdivMode := 1;
  Scaled := (BestDco shl 15) div WrpllReference(ReferenceClock);
  Parameters.DcoInteger := LongWord(Scaled shr 15);
  Parameters.DcoFraction := LongWord(Scaled and $7FFF);
end;

procedure EncodeComboPll(const Parameters: TComboPllParameters; ReferenceClock: LongWord;
  out Cfgcr0, Cfgcr1: LongWord);
var
  Fraction: LongWord;
begin
  Fraction := Parameters.DcoFraction;
  { Display WA #22010492432: half the fraction at a 38.4 MHz reference. }
  if ReferenceClock = 38400 then
    Fraction := (Fraction + 1) div 2;
  Cfgcr0 := (Fraction shl 10) or Parameters.DcoInteger;
  { TGL_DPLL_CFGCR1_CFSELOVRD_NORMAL_XTAL is 0. }
  Cfgcr1 := (Parameters.QdivRatio shl 10) or (Parameters.QdivMode shl 9) or (Parameters.Kdiv shl 6) or
    (Parameters.Pdiv shl 2);
end;

function ComboPllPortClock(Cfgcr0, Cfgcr1, ReferenceClock: LongWord): LongWord;
var
  Reference: QWord;
  P0: LongWord;
  P1: LongWord;
  P2: LongWord;
  Fraction: QWord;
  Dco: QWord;
begin
  Reference := WrpllReference(ReferenceClock);
  case (Cfgcr1 shr 2) and $F of
    1: P0 := 2;
    2: P0 := 3;
    4: P0 := 5;
    8: P0 := 7;
  else
    P0 := 0;
  end;
  case (Cfgcr1 shr 6) and 7 of
    1: P2 := 1;
    2: P2 := 2;
    4: P2 := 3;
  else
    P2 := 0;
  end;
  if (Cfgcr1 and (1 shl 9)) <> 0 then
    P1 := (Cfgcr1 shr 10) and $FF
  else
    P1 := 1;
  if (P0 = 0) or (P1 = 0) or (P2 = 0) then
    Exit(0);
  Dco := QWord(Cfgcr0 and $3FF) * Reference;
  Fraction := (Cfgcr0 shr 10) and $7FFF;
  if ReferenceClock = 38400 then
    Fraction := Fraction * 2;
  Dco := Dco + (Fraction * Reference) div $8000;
  Result := LongWord(Dco div (P0 * P1 * P2 * 5));
end;

function ChooseAdlpCdclk(MinimumCdclk, ReferenceClock: LongWord; out Choice: TCdclkChoice): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(AdlpCdclk) do
    if (AdlpCdclk[Index].Reference = ReferenceClock) and (AdlpCdclk[Index].Cdclk >= MinimumCdclk) then
    begin
      Choice.Cdclk := AdlpCdclk[Index].Cdclk;
      Choice.Ratio := AdlpCdclk[Index].Ratio;
      Choice.Vco := AdlpCdclk[Index].Ratio * ReferenceClock;
      Exit(True);
    end;
  Result := False;
end;

function MinimumCdclkForPixelRate(PixelRate: LongWord): LongWord;
const
  Guardband = 90;
  PixelsPerClock = 2;
begin
  Result := LongWord((QWord(PixelRate) * 100 + Guardband * PixelsPerClock - 1) div (Guardband * PixelsPerClock));
end;

function EncodeCdclkControl(const Choice: TCdclkChoice; Pipe: LongInt): LongWord;
var
  Divider: LongWord;
begin
  (* cdclk = vco / 2 / {1, 1.5, 2, 4}: 2 x the divider, rounded. *)
  Divider := (Choice.Vco + Choice.Cdclk div 2) div Choice.Cdclk;
  case Divider of
    3: Result := 1 shl 22;
    4: Result := 2 shl 22;
    8: Result := 3 shl 22;
  else
    Result := 0;
  end;
  if Pipe < 0 then
    Result := Result or (7 shl 19)
  else
    Result := Result or ((LongWord(Pipe) shl 1) shl 19);
  { skl_cdclk_decimal: (MHz - 1) in halves. }
  Result := Result or (((Choice.Cdclk - 1000) + 250) div 500);
end;

function RoundUpPowerOfTwo(Value: LongWord): LongWord;
begin
  Result := 1;
  while Result < Value do
    Result := Result shl 1;
end;

procedure ComputeMN(M, N, ConstantN: QWord; out ResultM, ResultN: LongWord);
var
  NewN: QWord;
  NewM: QWord;
begin
  if ConstantN <> 0 then
    NewN := ConstantN
  else
  begin
    NewN := RoundUpPowerOfTwo(LongWord(N));
    if NewN > DataLinkNMaximum then
      NewN := DataLinkNMaximum;
  end;
  NewM := (M * NewN) div N;
  while (NewM > DataLinkMNMask) or (NewN > DataLinkMNMask) do
  begin
    NewM := NewM shr 1;
    NewN := NewN shr 1;
  end;
  ResultM := LongWord(NewM);
  ResultN := LongWord(NewN);
end;

procedure ComputeLinkMN(BitsPerPixel, Lanes, PixelClock, LinkRate: LongWord; out Values: TLinkMN);
var
  DataM: QWord;
  DataN: QWord;
begin
  { intel_dp_effective_data_rate with no overhead: kB/s of the stream;
    drm_dp_max_dprx_data_rate: the link's at 80% (8b/10b). }
  DataM := (QWord(PixelClock) * BitsPerPixel + 7) div 8;
  DataN := (QWord(LinkRate) * 10 * Lanes * 800000) div (1000000 * 8);
  Values.TransferUnit := 64;
  ComputeMN(DataM, DataN, $8000000, Values.DataM, Values.DataN);
  ComputeMN(PixelClock, LinkRate, $80000, Values.LinkM, Values.LinkN);
end;

function ModeFitsLink(BitsPerPixel, PixelClock, Lanes, LinkRate: LongWord): Boolean;
begin
  Result := (QWord(PixelClock) * BitsPerPixel + 7) div 8 <= (QWord(LinkRate) * 10 * Lanes * 800000) div (1000000 * 8);
end;

end.
