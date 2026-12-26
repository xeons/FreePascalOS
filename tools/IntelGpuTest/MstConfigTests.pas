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
  An MST stream's link configuration (Drivers.IntelDpMstConfig) against
  Linux 7.3.7's intel_dp_mtp_tu_compute_config, with the values its
  formulas give (drm_dp_bw_overhead, intel_link_compute_m_n,
  intel_dp_mst_calc_pbn, drm_dp_get_vc_payload_bw), and the atomic
  check of two streams on one link.
}
unit MstConfigTests;

{$mode objfpc}

interface

procedure RunMstConfigTests;

implementation

uses
  Graphics.DpMstMessages,
  Graphics.DpMstTopology,
  Graphics.DpMstAtomic,
  Drivers.IntelDpMstConfig,
  IntelTestSupport;

procedure CheckConfig(PixelClock, Hdisplay, LinkRate, Lanes: LongInt; Bpp, Tu, Pbn, DataM, DataN, LinkM, LinkN: LongWord;
  const What: string);
var
  State: TDpMstAtomicState;
  Config: TIntelMstLinkConfig;
begin
  FillChar(State, SizeOf(State), 0);
  DpMstAtomicSetLink(State, LinkRate, Lanes, 1);
  CheckNumber(IntelDpMstComputeConfig(State, 0, 1, 0, PixelClock, Hdisplay, LinkRate, Lanes, 18, 24, Config), 0,
    What + ': fits');
  CheckNumber(Config.Bpp, Bpp, What + ': bpp');
  CheckNumber(Config.Tu, Tu, What + ': TU');
  CheckNumber(Config.TimeSlots, Tu, What + ': time slots = TU');
  CheckNumber(Config.Pbn, Pbn, What + ': PBN (the TU''s)');
  CheckNumber(Config.DataM, DataM, What + ': data M');
  CheckNumber(Config.DataN, DataN, What + ': data N');
  CheckNumber(Config.LinkM, LinkM, What + ': link M');
  CheckNumber(Config.LinkN, LinkN, What + ': link N');
  CheckNumber(DpMstAtomicPayloadOf(State, 0, 1)^.TimeSlots, Tu, What + ': the payload in the state');
end;

procedure RunMstConfigTests;
var
  State: TDpMstAtomicState;
  Config: TIntelMstLinkConfig;
  Manager: TDpMstManager;
  Aux: TDpMstAux;
  FailingBranch: LongInt;
  FailingPort: Byte;
begin
  CheckNumber(IntelDpLinkSymbolClock(540000), 540000, 'symbol clock of HBR2');
  CheckNumber(IntelDpLinkSymbolClock(1000000), 312500, 'symbol clock of UHBR10');
  CheckNumber(IntelDpMaxDataRate(540000, 4), 2160000, 'HBR2 x4 data rate (kB/s)');
  CheckNumber(IntelDpLinkBandwidthOverhead(540000, 4, 1920, 24 * 16, DpOverheadMst), 1000000, 'MST overhead, no SSC');
  CheckNumber(IntelDpLinkBandwidthOverhead(540000, 4, 1920, 24 * 16, DpOverheadMst or DpOverheadSscReferenceClock),
    1006000, 'MST overhead with SSC');
  CheckNumber(IntelDpLinkBandwidthOverhead(540000, 4, 1920, 24 * 16, DpOverheadFec), 1028530,
    'the FEC overhead''s minimum');
  CheckConfig(148500, 1920, 540000, 4, 24, 14, 560, 1730150, 8388608, 144179, 524288, '1080p60 on HBR2 x4');
  CheckConfig(533250, 3840, 540000, 4, 24, 48, 1920, 6212812, 8388608, 517734, 524288, '2160p60 on HBR2 x4');
  CheckConfig(241500, 2560, 270000, 4, 24, 44, 880, 5627357, 8388608, 468946, 524288, '1440p60 on HBR x4');
  CheckConfig(148500, 1920, 270000, 2, 24, 54, 540, 6920601, 8388608, 288358, 524288, '1080p60 on HBR x2 (TU aligned to 2)');
  { 4K at HBR x4 fits at no bpp from 24 down to 18. }
  FillChar(State, SizeOf(State), 0);
  DpMstAtomicSetLink(State, 270000, 4, 1);
  Check(IntelDpMstComputeConfig(State, 0, 1, 0, 533250, 3840, 270000, 4, 18, 24, Config) < 0,
    '2160p60 on HBR x4: no slots at any bpp');
  { Two 4K streams on HBR2 x4: 48 + 48 slots of 63. The check runs on a
    one-branch topology with two sinks of 2560 PBN. }
  FillChar(Manager, SizeOf(Manager), 0);
  FillChar(Aux, SizeOf(Aux), 0);
  InitializeDpMstManager(@Manager, Aux);
  Manager.MstState := True;
  Manager.Branches[0].InUse := True;
  Manager.Branches[0].Lct := 1;
  Manager.Branches[0].ParentBranch := DpMstNoBranch;
  Manager.Branches[0].Ports[0].InUse := True;
  Manager.Branches[0].Ports[0].PortNumber := 1;
  Manager.Branches[0].Ports[0].PeerDeviceType := DpPeerDeviceSstSink;
  Manager.Branches[0].Ports[0].DisplayPortPlugged := True;
  Manager.Branches[0].Ports[0].FullPbn := 2560;
  Manager.Branches[0].Ports[0].Branch := DpMstNoBranch;
  Manager.Branches[0].Ports[1] := Manager.Branches[0].Ports[0];
  Manager.Branches[0].Ports[1].PortNumber := 2;
  DpMstBeginAtomicState(@Manager, State);
  DpMstAtomicSetLink(State, 540000, 4, 1);
  CheckNumber(IntelDpMstComputeConfig(State, 0, 1, 0, 533250, 3840, 540000, 4, 18, 24, Config), 0, 'first 4K stream');
  CheckNumber(IntelDpMstComputeConfig(State, 0, 2, 1, 148500, 1920, 540000, 4, 18, 24, Config), 0, 'a 1080p stream');
  CheckNumber(DpMstAtomicCheck(@Manager, State, 4, FailingBranch, FailingPort), 0, '48 + 14 slots of 63 pass');
  CheckNumber(DpMstAtomicPayloadOf(State, 0, 2)^.Vcpi, 2, 'VCPI 2 for the second');
  CheckNumber(IntelDpMstComputeConfig(State, 0, 2, 1, 533250, 3840, 540000, 4, 18, 24, Config), 0,
    'the second stream as 4K (48 slots alone)');
  Check(DpMstAtomicCheck(@Manager, State, 4, FailingBranch, FailingPort) = DpMstErrorNoSpace,
    'two 4K streams: 96 slots of 63 refused (-ENOSPC)');
end;

end.
