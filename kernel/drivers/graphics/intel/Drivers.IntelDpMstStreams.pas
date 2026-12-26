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
  An MST stream on an Intel display (Linux 7.3.7's intel_dp_mst.c and
  intel_ddi.c, display 11 to 13): the transcoder's TRANS_DDI_FUNC_CTL in
  MST mode (intel_ddi_transcoder_func_reg_val_get: DP_MST, the port
  width, the MST transport's master transcoder from display 12), and
  the steps of mst_stream_pre_enable / mst_stream_enable /
  mst_stream_post_disable around the payload table: part 1, the ACT
  (DP_TP_STATUS ACT_SENT cleared, TRANS_DDI_DP_VC_PAYLOAD_ALLOC set or
  cleared, ACT_SENT awaited 1 ms, the sink's ACT handled), part 2, and
  removal; DP_TP_CTL in MST mode for the link. The link training, the
  PLLs, the transcoder timings and its enable are the modeset's own
  (TIntelMstStreamAccess's callbacks), as Linux's primary encoder does
  them.
}
unit Drivers.IntelDpMstStreams;

{$mode objfpc}

interface

const
  TranscoderDdiFunctionControlA = $60400;
  TranscoderDdiFunctionControl2A = $60404;
  TranscoderStride = $1000;
  TigerLakeDpTransportControlA = $60540;
  TigerLakeDpTransportStatusA = $60544;
  DpTransportControlA = $64040;
  DpTransportStatusA = $64044;
  DpTransportPortStride = $100;

  TransDdiFunctionEnable = LongWord(1) shl 31;
  TransDdiModeSelectMask = LongWord(7) shl 24;
  TransDdiModeSelectDpSst = LongWord(2) shl 24;
  TransDdiModeSelectDpMst = LongWord(3) shl 24;
  TransDdiModeSelect128b132b = LongWord(4) shl 24;
  TransDdiPortMask = LongWord(7) shl 28;
  TigerLakeTransDdiPortMask = LongWord($F) shl 27;
  TransDdiBpcMask = LongWord(7) shl 20;
  TransDdiPvsync = LongWord(1) shl 17;
  TransDdiPhsync = LongWord(1) shl 16;
  TransDdiMstTransportSelectMask = LongWord(3) shl 10;
  TransDdiDpVcPayloadAllocate = LongWord(1) shl 8;
  { CHICKEN_TRANS (A, B, C, D; display 11 to 13) and its FEC stall bit. }
  ChickenTransA = $420C0;
  ChickenTransD = $420D8;
  FecStallDisableDpStreamDpTg = LongWord(1) shl 23;
  DdiPortWidthMask = LongWord(7) shl 1;

  DpTransportControlEnable = LongWord(1) shl 31;
  DpTransportControlModeMst = LongWord(1) shl 27;
  DpTransportStatusActSent = LongWord(1) shl 24;
  DpTransportStatusModeMst = LongWord(1) shl 23;

type
  TIntelMstStream = record
    DisplayVersion: LongWord;
    { enum transcoder: A = 0 ... D = 3. }
    Transcoder: LongInt;
    MasterTranscoder: LongInt;
    { enum port: A = 0. }
    Port: LongInt;
    PipeBpp: LongInt;
    LaneCount: LongInt;
    PositiveVsync: Boolean;
    PositiveHsync: Boolean;
    Uhbr: Boolean;
  end;

  { What the stream steps call. A negative result fails the step (and
    Linux queues a modeset retry; the owner decides). }
  TIntelMstStreamAccess = record
    Context: Pointer;
    Read: function(Context: Pointer; Address: LongWord): LongWord;
    Write: procedure(Context: Pointer; Address, Value: LongWord);
    { Microseconds. }
    Delay: procedure(Context: Pointer; Microseconds: LongWord);
    { The topology manager's payload calls (Graphics.DpMstTopology). }
    PayloadPart1: function(Context: Pointer): LongInt;
    CheckAct: function(Context: Pointer): LongInt;
    PayloadPart2: function(Context: Pointer): LongInt;
    RemovePart1: procedure(Context: Pointer);
    RemovePart2: procedure(Context: Pointer);
    PowerUpDownPhy: procedure(Context: Pointer; PowerUp: Boolean);
    { The modeset's own: the primary encoder's pre_enable on the first
      stream (link training in MST mode), TRANS_CLK_SEL, the transcoder
      timings, its enable and disable. }
    PrimaryPreEnable: procedure(Context: Pointer);
    PrimaryPostDisable: procedure(Context: Pointer);
    EnableTranscoderClock: procedure(Context: Pointer; Enable: Boolean);
    EnableTranscoder: procedure(Context: Pointer; Enable: Boolean);
  end;

function IntelTranscoderDdiFunctionControl(Transcoder: LongInt): LongWord;
function IntelDpTransportStatus(DisplayVersion: LongWord; Transcoder, Port: LongInt): LongWord;
function IntelDpTransportControl(DisplayVersion: LongWord; Transcoder, Port: LongInt): LongWord;
{ DDI_PORT_WIDTH: 3 lanes encode as 4. }
function IntelDdiPortWidth(Lanes: LongInt): LongWord;
function IntelChickenTranscoder(Transcoder: LongInt): LongWord;
{ intel_ddi_transcoder_func_reg_val_get for an MST (or UHBR) stream. }
function IntelMstTranscoderFunction(constref Stream: TIntelMstStream): LongWord;
{ The stream steps; FirstStream / LastStream as Linux's active stream
  count says. ActSent False: ACT_SENT did not come in 1 ms (the caller
  logs it, as Linux's "Timed out waiting for ACT sent"). }
function IntelMstStreamPreEnable(constref Stream: TIntelMstStream; constref Access: TIntelMstStreamAccess;
  FirstStream: Boolean): LongInt;
function IntelMstStreamEnable(constref Stream: TIntelMstStream; constref Access: TIntelMstStreamAccess;
  out ActSent: Boolean): LongInt;
procedure IntelMstStreamPostDisable(constref Stream: TIntelMstStream; constref Access: TIntelMstStreamAccess;
  LastStream: Boolean; out ActSent: Boolean);

implementation

function IntelTranscoderDdiFunctionControl(Transcoder: LongInt): LongWord;
begin
  Result := TranscoderDdiFunctionControlA + LongWord(Transcoder) * TranscoderStride;
end;

function IntelDpTransportStatus(DisplayVersion: LongWord; Transcoder, Port: LongInt): LongWord;
begin
  if DisplayVersion >= 12 then
    Result := TigerLakeDpTransportStatusA + LongWord(Transcoder) * TranscoderStride
  else
    Result := DpTransportStatusA + LongWord(Port) * DpTransportPortStride;
end;

function IntelDpTransportControl(DisplayVersion: LongWord; Transcoder, Port: LongInt): LongWord;
begin
  if DisplayVersion >= 12 then
    Result := TigerLakeDpTransportControlA + LongWord(Transcoder) * TranscoderStride
  else
    Result := DpTransportControlA + LongWord(Port) * DpTransportPortStride;
end;

function IntelChickenTranscoder(Transcoder: LongInt): LongWord;
begin
  if Transcoder >= 3 then
    Result := ChickenTransD
  else
    Result := ChickenTransA + LongWord(Transcoder) * 4;
end;

function IntelDdiPortWidth(Lanes: LongInt): LongWord;
begin
  if Lanes = 3 then
    Result := LongWord(4) shl 1
  else
    Result := LongWord(Lanes - 1) shl 1;
end;

function IntelMstTranscoderFunction(constref Stream: TIntelMstStream): LongWord;
var
  Master: LongInt;
begin
  Result := TransDdiFunctionEnable;
  if Stream.DisplayVersion >= 12 then
    Result := Result or (LongWord(Stream.Port + 1) shl 27)
  else
    Result := Result or (LongWord(Stream.Port) shl 28);
  case Stream.PipeBpp of
    24: ;
    30: Result := Result or (LongWord(1) shl 20);
    36: Result := Result or (LongWord(3) shl 20);
  else
    { 18, and the MISSING_CASE that falls through to it: 6 bpc. }
    Result := Result or (LongWord(2) shl 20);
  end;
  if Stream.PositiveVsync then
    Result := Result or TransDdiPvsync;
  if Stream.PositiveHsync then
    Result := Result or TransDdiPhsync;
  if Stream.Uhbr then
    Result := Result or TransDdiModeSelect128b132b
  else
    Result := Result or TransDdiModeSelectDpMst;
  Result := Result or IntelDdiPortWidth(Stream.LaneCount);
  if Stream.DisplayVersion >= 12 then
  begin
    Master := Stream.MasterTranscoder;
    if Master < 0 then
      Master := 0;
    Result := Result or ((LongWord(Master) shl 10) and TransDdiMstTransportSelectMask);
  end;
end;

function WaitForActSent(constref Stream: TIntelMstStream; constref Access: TIntelMstStreamAccess): Boolean;
var
  Waited: LongWord;
  Address: LongWord;
begin
  { intel_de_wait_for_set_ms(..., ACT_SENT, 1). }
  Address := IntelDpTransportStatus(Stream.DisplayVersion, Stream.Transcoder, Stream.Port);
  Waited := 0;
  repeat
    if (Access.Read(Access.Context, Address) and DpTransportStatusActSent) <> 0 then
      Exit(True);
    if Assigned(Access.Delay) then
      Access.Delay(Access.Context, 10);
    Inc(Waited, 10);
  until Waited > 1000;
  Result := False;
end;

function IntelMstStreamPreEnable(constref Stream: TIntelMstStream; constref Access: TIntelMstStreamAccess;
  FirstStream: Boolean): LongInt;
begin
  Access.PowerUpDownPhy(Access.Context, True);
  if FirstStream and Assigned(Access.PrimaryPreEnable) then
    Access.PrimaryPreEnable(Access.Context);
  Result := Access.PayloadPart1(Access.Context);
  if ((Stream.DisplayVersion < 12) or not FirstStream) and Assigned(Access.EnableTranscoderClock) then
    Access.EnableTranscoderClock(Access.Context, True);
  { intel_ddi_config_transcoder_func: the value without the enable. }
  if (Stream.DisplayVersion >= 13) and not FirstStream then
    Access.Write(Access.Context, IntelTranscoderDdiFunctionControl(Stream.Transcoder),
      IntelMstTranscoderFunction(Stream) and not TransDdiFunctionEnable);
end;

function IntelMstStreamEnable(constref Stream: TIntelMstStream; constref Access: TIntelMstStreamAccess;
  out ActSent: Boolean): LongInt;
var
  Control: LongWord;
begin
  Control := IntelTranscoderDdiFunctionControl(Stream.Transcoder);
  Access.Write(Access.Context, Control, IntelMstTranscoderFunction(Stream));
  Access.Write(Access.Context, IntelDpTransportStatus(Stream.DisplayVersion, Stream.Transcoder, Stream.Port),
    DpTransportStatusActSent);
  Access.Write(Access.Context, Control, Access.Read(Access.Context, Control) or TransDdiDpVcPayloadAllocate);
  ActSent := WaitForActSent(Stream, Access);
  Access.CheckAct(Access.Context);
  Result := Access.PayloadPart2(Access.Context);
  { mst_stream_enable: FECSTALL_DIS_DPTSTREAM_DPTTG follows fec_enable;
    these streams have no FEC (no DSC), so it is cleared. }
  if Stream.DisplayVersion >= 12 then
    Access.Write(Access.Context, IntelChickenTranscoder(Stream.Transcoder),
      Access.Read(Access.Context, IntelChickenTranscoder(Stream.Transcoder)) and not FecStallDisableDpStreamDpTg);
  if Assigned(Access.EnableTranscoder) then
    Access.EnableTranscoder(Access.Context, True);
end;

procedure IntelMstStreamPostDisable(constref Stream: TIntelMstStream; constref Access: TIntelMstStreamAccess;
  LastStream: Boolean; out ActSent: Boolean);
var
  Control: LongWord;
  Value: LongWord;
begin
  Control := IntelTranscoderDdiFunctionControl(Stream.Transcoder);
  if Assigned(Access.EnableTranscoder) then
    Access.EnableTranscoder(Access.Context, False);
  Access.RemovePart1(Access.Context);
  Access.Write(Access.Context, IntelDpTransportStatus(Stream.DisplayVersion, Stream.Transcoder, Stream.Port),
    DpTransportStatusActSent);
  Access.Write(Access.Context, Control, Access.Read(Access.Context, Control) and not TransDdiDpVcPayloadAllocate);
  ActSent := WaitForActSent(Stream, Access);
  Access.CheckAct(Access.Context);
  Access.RemovePart2(Access.Context);
  { intel_ddi_disable_transcoder_func. }
  if Stream.DisplayVersion >= 11 then
    Access.Write(Access.Context, TranscoderDdiFunctionControl2A + LongWord(Stream.Transcoder) * TranscoderStride, 0);
  Value := Access.Read(Access.Context, Control) and not TransDdiFunctionEnable;
  if Stream.DisplayVersion >= 12 then
  begin
    if Stream.Transcoder <> Stream.MasterTranscoder then
      Value := Value and not (TigerLakeTransDdiPortMask or TransDdiModeSelectMask);
  end
  else
    Value := Value and not (TransDdiPortMask or TransDdiModeSelectMask);
  Access.Write(Access.Context, Control, Value);
  Access.PowerUpDownPhy(Access.Context, False);
  if ((Stream.DisplayVersion < 12) or not LastStream) and Assigned(Access.EnableTranscoderClock) then
    Access.EnableTranscoderClock(Access.Context, False);
  if LastStream and Assigned(Access.PrimaryPostDisable) then
    Access.PrimaryPostDisable(Access.Context);
end;

end.
