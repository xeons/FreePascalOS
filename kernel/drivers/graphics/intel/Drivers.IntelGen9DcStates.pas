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

  The DC states, the DBUF and the display clock gating follow Linux's
  drivers/gpu/drm/i915/display/intel_display_power_well.c
  (gen9_write_dc_state, gen9_dc_mask, gen9_sanitize_dc_state,
  gen9_set_dc_state, assert_can_enable_dc5/dc9, gen9_enable_dc5,
  bxt_enable_dc9, bxt_disable_dc9), intel_display_power.c
  (intel_pch_reset_handshake, gen9_dbuf_enable/disable,
  gen9_dbuf_slices_update, gen9_dbuf_slice_set),
  intel_display_clock_gating.c (intel_display_bxt/glk_init_clock_gating)
  and intel_display_regs.h, skl_watermark_regs.h,
  include/drm/intel/intel_gmd_misc_regs.h:

  Copyright 2019-2026 Intel Corporation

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
  The display C states of Broxton and Gemini Lake (pure over a register
  access record, host-tested with a recorded register trace;
  docs/architecture/intel-graphics-gen9.md, "DC states"): DC5 (the DMC
  powers the display down while nothing needs it) and DC9 (the display
  off for suspend), the DBUF's power, the PCH reset handshake and the
  display clock gating workarounds.
}
unit Drivers.IntelGen9DcStates;

{$mode objfpc}

interface

uses
  Drivers.IntelGen9PowerMap;

const
  Gen9DcStateRegister = $45504;
  { gen9_dc_mask on GLK/BXT: DC_STATE_EN_UPTO_DC5 | DC_STATE_EN_DC9. }
  Gen9DcMask = Gen9DcStateUpToDc5 or Gen9DcStateDc9;
  { DC_STATE_EN_UPTO_DC3CO_DC5_DC6_MASK. }
  Gen9DcUpToMask = $3;
  { DBUF_CTL_S(0) (_DBUF_CTL_S0) and its bits. }
  Gen9DbufControl = $45008;
  Gen9DbufPowerRequest = LongWord(1) shl 31;
  Gen9DbufPowerState = LongWord(1) shl 30;
  { HSW_NDE_RSTWRN_OPT, RESET_PCH_HANDSHAKE_ENABLE. }
  Gen9ResetWarningOptions = $46408;
  Gen9ResetPchHandshakeEnable = 1 shl 4;
  { HSW_PWR_WELL_CTL1-4 (BIOS, driver, KVMR, debug) and their bits. }
  Gen9PowerWellBios = $45400;
  Gen9PowerWellDriver = $45404;
  Gen9PowerWellKvmr = $45408;
  Gen9PowerWellDebug = $4540C;
  Gen9PowerWell2Index = 15;
  { SKL_FUSE_STATUS. }
  Gen9FuseStatus = $42000;

type
  { The registers a pure sequence touches, and where it says what went
    wrong (the kernel's log, a test's record). }
  TGen9RegisterAccess = record
    Context: Pointer;
    Read: function(Context: Pointer; Offset: LongWord): LongWord;
    Write: procedure(Context: Pointer; Offset, Value: LongWord);
    { Polls until (Offset and Mask) = Value; False after Microseconds
      (0: one look). }
    Wait: function(Context: Pointer; Offset, Mask, Value, Microseconds: LongWord): Boolean;
    Delay: procedure(Context: Pointer; Microseconds: LongWord);
    { A problem Linux warns about, with the value it names. }
    Note: procedure(Context: Pointer; What: PChar; Value: LongWord);
  end;

function HswWellRequest(Index: LongInt): LongWord;
function HswWellState(Index: LongInt): LongWord;
procedure ModifyGen9Register(const Access: TGen9RegisterAccess; Offset, Clear, Set_: LongWord);
{ gen9_write_dc_state: written, then read back until it reads so seven
  times in a row (rewritten when it does not, at most 100 times). }
procedure WriteGen9DcState(const Access: TGen9RegisterAccess; State: LongWord);
{ gen9_sanitize_dc_state: the tracking set to what DC_STATE_EN says. }
procedure SanitizeGen9DcState(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess);
{ gen9_set_dc_state: State (DC_STATE_DISABLE, UPTO_DC5, DC9), limited to
  the allowed mask; a DMC that changed the state behind the driver's
  back is noted. }
procedure SetGen9DcState(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess; State: LongWord);
{ gen9_enable_dc5 (assert_can_enable_dc5's checks noted): PW_2 must be
  off and the DMC loaded. }
procedure EnableGen9Dc5(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess; DmcLoaded: Boolean);
{ bxt_enable_dc9 (the caller resets the panel power sequencers' state
  first, bxt_pps_reset_all) and bxt_disable_dc9. }
procedure EnableGen9Dc9(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess);
procedure DisableGen9Dc9(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess);
{ gen9_dbuf_enable (slice S1 on, with whatever was on) and
  gen9_dbuf_disable; Slices the slices now on (dbuf.enabled_slices). }
procedure EnableGen9Dbuf(const Access: TGen9RegisterAccess; var Slices: LongWord);
procedure DisableGen9Dbuf(const Access: TGen9RegisterAccess; var Slices: LongWord);
{ intel_pch_reset_handshake: off on GLK/BXT (there is no PCH to answer). }
procedure SetGen9PchResetHandshake(const Access: TGen9RegisterAccess; Enable: Boolean);
{ intel_display_bxt_init_clock_gating / intel_display_glk_init_clock_gating. }
procedure ApplyGen9DisplayClockGating(const Access: TGen9RegisterAccess; GeminiLake: Boolean);

implementation

const
  RewriteLimit = 100;
  MatchingRereads = 5;
  DbufSettleMicroseconds = 10;
  { CHICKEN_PAR1_1 SKL_EDP_PSR_FIX_RDWRAP; GEN8_CHICKEN_DCPR_1
    MASK_WAKEMEM; DISP_ARB_CTL DISP_FBC_MEMORY_WAKE and DISP_FBC_WM_DIS;
    GEN9_CLKGATE_DIS_0 PWM1/PWM2_GATING_DIS; RM_TIMEOUT. }
  ChickenPar1 = $42080;
  EdpPsrFixReadWrap = 1 shl 3;
  ChickenDcpr1 = $46430;
  MaskWakeMemory = 1 shl 13;
  DisplayArbitrationControl = $45000;
  FbcMemoryWake = LongWord(1) shl 31;
  FbcWatermarkDisable = 1 shl 15;
  ClockGateDisable0 = $46530;
  Pwm1GatingDisable = 1 shl 13;
  Pwm2GatingDisable = 1 shl 14;
  RegisterTimeout = $42060;
  RegisterTimeoutMicroseconds = 950;

function HswWellRequest(Index: LongInt): LongWord;
begin
  Result := LongWord(2) shl (Index * 2);
end;

function HswWellState(Index: LongInt): LongWord;
begin
  Result := LongWord(1) shl (Index * 2);
end;

procedure ModifyGen9Register(const Access: TGen9RegisterAccess; Offset, Clear, Set_: LongWord);
begin
  { intel_de_rmw (intel_uncore_rmw): read, then always written. }
  Access.Write(Access.Context, Offset, (Access.Read(Access.Context, Offset) and not Clear) or Set_);
end;

procedure WriteGen9DcState(const Access: TGen9RegisterAccess; State: LongWord);
var
  Rewrites: LongInt;
  Rereads: LongInt;
  Value: LongWord;
begin
  Rewrites := 0;
  Rereads := 0;
  Access.Write(Access.Context, Gen9DcStateRegister, State);
  { The DMC sometimes keeps returning the old value; the write must
    stick. (No read-only bits before display 13.) }
  repeat
    Value := Access.Read(Access.Context, Gen9DcStateRegister);
    if Value <> State then
    begin
      Access.Write(Access.Context, Gen9DcStateRegister, State);
      Inc(Rewrites);
      Rereads := 0;
    end
    else
    begin
      if Rereads > MatchingRereads then
        Break;
      Inc(Rereads);
    end;
  until Rewrites >= RewriteLimit;
  if Value <> State then
    Access.Note(Access.Context, 'writing the DC state failed, it reads', Value);
end;

procedure SanitizeGen9DcState(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess);
begin
  Map.DcState := Access.Read(Access.Context, Gen9DcStateRegister) and Gen9DcMask;
end;

procedure SetGen9DcState(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess; State: LongWord);
var
  Value: LongWord;
begin
  if (State and not Map.AllowedDcMask) <> 0 then
  begin
    Access.Note(Access.Context, 'a DC state not allowed was asked for', State);
    State := State and Map.AllowedDcMask;
  end;
  Value := Access.Read(Access.Context, Gen9DcStateRegister);
  if (Value and Gen9DcMask) <> Map.DcState then
    Access.Note(Access.Context, 'DC state mismatch (the DMC changed it), it reads', Value and Gen9DcMask);
  Value := (Value and not LongWord(Gen9DcMask)) or State;
  WriteGen9DcState(Access, Value);
  Map.DcState := Value and Gen9DcMask;
end;

procedure EnableGen9Dc5(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess; DmcLoaded: Boolean);
var
  Driver: LongWord;
begin
  { assert_can_enable_dc5: wells from PW_2 up off, DC5 not yet, the DMC
    loaded. }
  Driver := Access.Read(Access.Context, Gen9PowerWellDriver);
  if (Driver and (HswWellRequest(Gen9PowerWell2Index) or HswWellState(Gen9PowerWell2Index))) =
     (HswWellRequest(Gen9PowerWell2Index) or HswWellState(Gen9PowerWell2Index)) then
    Access.Note(Access.Context, 'DC5 asked for with power well 2 still on', Driver);
  if (Access.Read(Access.Context, Gen9DcStateRegister) and Gen9DcStateUpToDc5) <> 0 then
    Access.Note(Access.Context, 'DC5 already programmed to be enabled', Gen9DcStateUpToDc5);
  if not DmcLoaded then
    Access.Note(Access.Context, 'DC5 asked for without the DMC', 0);
  SetGen9DcState(Map, Access, Gen9DcStateUpToDc5);
end;

procedure EnableGen9Dc9(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess);
var
  Value: LongWord;
begin
  { assert_can_enable_dc9. }
  Value := Access.Read(Access.Context, Gen9DcStateRegister);
  if (Value and Gen9DcStateDc9) <> 0 then
    Access.Note(Access.Context, 'DC9 already programmed to be enabled', Value);
  if (Value and Gen9DcStateUpToDc5) <> 0 then
    Access.Note(Access.Context, 'DC5 still not disabled to enable DC9', Value);
  if (Access.Read(Access.Context, Gen9PowerWellDriver) and HswWellRequest(Gen9PowerWell2Index)) <> 0 then
    Access.Note(Access.Context, 'DC9 asked for with power well 2 on', 0);
  SetGen9DcState(Map, Access, Gen9DcStateDc9);
end;

procedure DisableGen9Dc9(var Map: TGen9PowerMap; const Access: TGen9RegisterAccess);
begin
  { assert_can_disable_dc9. }
  if (Access.Read(Access.Context, Gen9DcStateRegister) and Gen9DcStateUpToDc5) <> 0 then
    Access.Note(Access.Context, 'DC5 still not disabled', 0);
  SetGen9DcState(Map, Access, Gen9DcStateDisable);
  { intel_pps_unlock_regs_wa: not on DDI platforms. }
end;

procedure SetDbufSlice(const Access: TGen9RegisterAccess; Enable: Boolean);
var
  Wanted: LongWord;
begin
  Wanted := 0;
  if Enable then
    Wanted := Gen9DbufPowerRequest;
  ModifyGen9Register(Access, Gen9DbufControl, Gen9DbufPowerRequest, Wanted);
  Access.Read(Access.Context, Gen9DbufControl);
  Access.Delay(Access.Context, DbufSettleMicroseconds);
  if ((Access.Read(Access.Context, Gen9DbufControl) and Gen9DbufPowerState) <> 0) <> Enable then
    Access.Note(Access.Context, 'DBUF slice 1 power change timed out, enable', Ord(Enable));
end;

procedure EnableGen9Dbuf(const Access: TGen9RegisterAccess; var Slices: LongWord);
begin
  { intel_enabled_dbuf_slices_mask, then BIT(DBUF_S1) | it. }
  Slices := 0;
  if (Access.Read(Access.Context, Gen9DbufControl) and Gen9DbufPowerState) <> 0 then
    Slices := 1;
  Slices := Slices or 1;
  SetDbufSlice(Access, True);
end;

procedure DisableGen9Dbuf(const Access: TGen9RegisterAccess; var Slices: LongWord);
begin
  SetDbufSlice(Access, False);
  Slices := 0;
end;

procedure SetGen9PchResetHandshake(const Access: TGen9RegisterAccess; Enable: Boolean);
var
  Wanted: LongWord;
begin
  Wanted := 0;
  if Enable then
    Wanted := Gen9ResetPchHandshakeEnable;
  ModifyGen9Register(Access, Gen9ResetWarningOptions, Gen9ResetPchHandshakeEnable, Wanted);
end;

procedure ApplyGen9DisplayClockGating(const Access: TGen9RegisterAccess; GeminiLake: Boolean);
begin
  { intel_display_gen9_init_clock_gating: Wa#828, WaEnableChickenDCPR,
    WaFbcWakeMemOn (Display WA #0859). }
  ModifyGen9Register(Access, ChickenPar1, 0, EdpPsrFixReadWrap);
  ModifyGen9Register(Access, ChickenDcpr1, 0, MaskWakeMemory);
  ModifyGen9Register(Access, DisplayArbitrationControl, 0, FbcMemoryWake);
  { The backlight PWM may stop asserted (WaDisablePWMClockGating:glk). }
  Access.Write(Access.Context, ClockGateDisable0,
    Access.Read(Access.Context, ClockGateDisable0) or Pwm1GatingDisable or Pwm2GatingDisable);
  if GeminiLake then
    Exit;
  { Broxton: the display's internal timeout lowered, and
    WaFbcTurnOffFbcWatermark (Display WA #0562). }
  Access.Write(Access.Context, RegisterTimeout, RegisterTimeoutMicroseconds);
  ModifyGen9Register(Access, DisplayArbitrationControl, 0, FbcWatermarkDisable);
end;

end.
