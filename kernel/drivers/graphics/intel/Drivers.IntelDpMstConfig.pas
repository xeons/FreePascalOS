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
  An MST stream's link configuration in the atomic check (Linux
  7.3.7's intel_dp_mst.c, intel_dp_mtp_tu_compute_config without DSC,
  and the helpers it uses from intel_dp.c and intel_display.c): from the
  highest bpp down in steps of 6, the data and link M/N with the MST
  overhead (intel_link_compute_m_n: data N 0x8000000, link N 0x80000,
  both reduced under 24 bits), the TU from the data M/N, the PBN with
  the SSC overhead the remote branches see, the TU aligned to 4 / lanes,
  and the time slots drm_dp_atomic_find_time_slots gives that PBN; the
  first bpp whose slots fit the link's is taken. Plain Pascal (make
  intel-gpu-test).
}
unit Drivers.IntelDpMstConfig;

{$mode objfpc}

interface

uses
  Graphics.DpMstMessages,
  Graphics.DpMstTopology,
  Graphics.DpMstAtomic;

const
  { DP_DSC_FEC_OVERHEAD_FACTOR. }
  IntelFecOverheadFactor = 1028530;
  { fxp_q4_from_int(2 * 3). }
  IntelMstBppStep = 6;

type
  TIntelMstLinkConfig = record
    Bpp: LongInt;
    Tu: LongInt;
    Pbn: LongInt;
    TimeSlots: LongInt;
    DataM: LongWord;
    DataN: LongWord;
    LinkM: LongWord;
    LinkN: LongWord;
  end;

function IntelDpLinkSymbolClock(LinkRate: LongInt): LongInt;
{ intel_dp_link_bw_overhead (no DSC). }
function IntelDpLinkBandwidthOverhead(LinkRate, Lanes, Hdisplay, BppX16: LongInt; Flags: LongWord): LongInt;
function IntelDpEffectiveDataRate(PixelClock, BppX16, Overhead: LongInt): LongWord;
{ drm_dp_max_dprx_data_rate. }
function IntelDpMaxDataRate(LinkRate, Lanes: LongInt): LongWord;
{ compute_m_n with a constant N. }
procedure IntelComputeMN(M, N, ConstantN: LongWord; out ResultM, ResultN: LongWord);
{ intel_dp_mst_calc_pbn. }
function IntelDpMstCalculatePbn(PixelClock, BppX16, Overhead: LongInt): LongInt;
{ intel_dp_mtp_tu_compute_config for an MST stream without DSC: 0 and
  Config, or a negative error (no bpp fits). }
function IntelDpMstComputeConfig(var State: TDpMstAtomicState; Branch: LongInt; PortNumber: Byte; Crtc: LongInt;
  PixelClock, Hdisplay, LinkRate, Lanes, MinimumBpp, MaximumBpp: LongInt; out Config: TIntelMstLinkConfig): LongInt;

implementation

uses
  Runtime.Memory;

function IntelDpLinkSymbolClock(LinkRate: LongInt): LongInt;
var
  SymbolSize: LongInt;
begin
  if DpIsUhbrRate(LinkRate) then
    SymbolSize := 32
  else
    SymbolSize := 10;
  Result := (LinkRate * 10 + SymbolSize div 2) div SymbolSize;
end;

function IntelDpLinkBandwidthOverhead(LinkRate, Lanes, Hdisplay, BppX16: LongInt; Flags: LongWord): LongInt;
var
  Minimum: LongInt;
begin
  if DpIsUhbrRate(LinkRate) then
    Flags := Flags or DpOverheadUhbr;
  Result := DpBandwidthOverhead(Lanes, Hdisplay, 0, BppX16, Flags);
  { intel_dp_bw_fec_overhead. }
  if (Flags and DpOverheadFec) <> 0 then
    Minimum := IntelFecOverheadFactor
  else
    Minimum := 1000000;
  if Result < Minimum then
    Result := Minimum;
end;

function IntelDpEffectiveDataRate(PixelClock, BppX16, Overhead: LongInt): LongWord;
var
  Denominator: QWord;
begin
  Denominator := QWord(1000000) * 16 * 8;
  Result := LongWord((QWord(LongWord(PixelClock * BppX16)) * QWord(Overhead) + Denominator - 1) div Denominator);
end;

function IntelDpMaxDataRate(LinkRate, Lanes: LongInt): LongWord;
begin
  Result := LongWord(QWord(LongWord(LinkRate * 10 * Lanes)) * QWord(DpChannelCodingEfficiency(DpIsUhbrRate(LinkRate)))
    div (QWord(1000000) * 8));
end;

procedure IntelComputeMN(M, N, ConstantN: LongWord; out ResultM, ResultN: LongWord);
begin
  ResultN := ConstantN;
  ResultM := LongWord(QWord(M) * QWord(ResultN) div N);
  { intel_reduce_m_n_ratio: under DATA_LINK_M_N_MASK. }
  while (ResultM > $FFFFFF) or (ResultN > $FFFFFF) do
  begin
    ResultM := ResultM shr 1;
    ResultN := ResultN shr 1;
  end;
end;

function IntelDpMstCalculatePbn(PixelClock, BppX16, Overhead: LongInt): LongInt;
begin
  Result := LongInt((QWord(IntelDpEffectiveDataRate(PixelClock, BppX16, Overhead)) * 64 + 54 * 1000 - 1) div (54 * 1000));
end;

function IntelDpMstComputeConfig(var State: TDpMstAtomicState; Branch: LongInt; PortNumber: Byte; Crtc: LongInt;
  PixelClock, Hdisplay, LinkRate, Lanes, MinimumBpp, MaximumBpp: LongInt; out Config: TIntelMstLinkConfig): LongInt;
var
  Bpp: LongInt;
  BppX16: LongInt;
  LocalOverhead: LongInt;
  RemoteOverhead: LongInt;
  Pbn: LongInt;
  PbnFull: QWord;
  RemoteTu: LongInt;
  Alignment: LongInt;
  Slots: LongInt;
begin
  ZeroMemory(@Config, SizeOf(Config));
  Result := DpMstErrorInvalid;
  if (Lanes <= 0) or (State.PbnDivider = 0) then
    Exit;
  Slots := DpMstErrorInvalid;
  Bpp := MaximumBpp;
  while Bpp >= MinimumBpp do
  begin
    BppX16 := Bpp * 16;
    LocalOverhead := IntelDpLinkBandwidthOverhead(LinkRate, Lanes, Hdisplay, BppX16, DpOverheadMst);
    { intel_dp_mst_compute_m_n. }
    IntelComputeMN(IntelDpEffectiveDataRate(PixelClock, BppX16, LocalOverhead), IntelDpMaxDataRate(LinkRate, Lanes),
      $8000000, Config.DataM, Config.DataN);
    IntelComputeMN(LongWord(PixelClock), LongWord(IntelDpLinkSymbolClock(LinkRate)), $80000, Config.LinkM,
      Config.LinkN);
    Config.Tu := LongInt((QWord(Config.DataM) * 64 + Config.DataN - 1) div Config.DataN);
    RemoteOverhead := IntelDpLinkBandwidthOverhead(LinkRate, Lanes, Hdisplay, BppX16,
      DpOverheadMst or DpOverheadSscReferenceClock);
    Pbn := IntelDpMstCalculatePbn(PixelClock, BppX16, RemoteOverhead);
    RemoteTu := LongInt((QWord(Pbn) shl 12 + State.PbnDivider - 1) div State.PbnDivider);
    { ALIGN(remote_tu, 4 / lane_count). }
    Alignment := 4 div Lanes;
    if Alignment > 1 then
      RemoteTu := ((RemoteTu + Alignment - 1) div Alignment) * Alignment;
    PbnFull := QWord(RemoteTu) * State.PbnDivider;
    Config.Tu := RemoteTu;
    Config.Pbn := LongInt(PbnFull shr 12);
    Slots := DpMstAtomicFindTimeSlots(State, Branch, PortNumber, Crtc, Config.Pbn);
    if Slots > State.TotalSlots then
      Slots := DpMstErrorInvalid;
    if Slots >= 0 then
    begin
      Config.Bpp := Bpp;
      Config.TimeSlots := Slots;
      Break;
    end;
    Dec(Bpp, IntelMstBppStep);
  end;
  Result := Slots;
  if Result > 0 then
    Result := 0;
end;

end.
