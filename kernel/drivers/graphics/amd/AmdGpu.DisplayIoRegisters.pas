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
  The display's input and output registers of each DCN version the
  driver knows (docs/architecture/amd-graphics.md, "Display audio"): the
  AUX engines (dce_aux.c), the azalia endpoints and audio DTOs
  (dce_audio.c), and per DIG its front and back end, the DisplayPort
  secondary packets (dcn30_dio_stream_encoder.c), the AFMT
  (dcn30_afmt.c, dcn31_afmt.c) and its HPD pin, with the fields in them
  and what differs between the chips: DCN 4.1's back end keeps its mode
  and clock in DIG_BE_CLK_CNTL (dcn401_dio_link_encoder.c), DCN 3.0's
  and 4.1's DCCG_AUDIO_DTO_SEL is two bits, only DCN 3.1.4's AFMT has the
  memory power routines (afmt31_poweron, the others' setup takes the
  forced power-off away instead), and the DisplayPort reference clock
  each clock manager starts from: a constant on DCN 3.0 and 3.1.4
  (dcn3_clk_mgr_construct, dcn314_clk_mgr_construct), on DCN 3.2, 3.2.1
  and 4.0.1 the DFS slice 2 divider over the DENTIST VCO
  (dcn32_dump_clk_registers, dcn401_dump_clk_registers: the boot
  snapshot). The counts are the resource pools' (num_ddc, num_audio,
  num_stream_encoder). Pure, for the host tests.

  Translated from Linux's drivers/gpu/drm/amd/display/dc/resource and
  dc/clk_mgr (dcn30_resource.c, dcn302_resource.c, dcn303_resource.c, dcn314_resource.c, dcn32_resource.c,
  dcn321_resource.c, dcn401_resource.c, dcn30_clk_mgr.c, dcn32_clk_mgr.c,
  dcn401_clk_mgr.c, dcn10_clk_mgr.c's dentist_get_divider_from_did),
  which carry this notice:

  Copyright 2012-17 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.DisplayIoRegisters;

{$mode objfpc}

interface

uses
  AmdGpu.RegisterTypes;

const
  MaximumAmdAuxEngines = 6;
  MaximumAmdDigs = 6;
  MaximumAmdAzaliaEndpoints = 8;

type
  TAmdAuxEngineRegisters = record
    Control: TAmdRegister;
    ArbControl: TAmdRegister;
    SwControl: TAmdRegister;
    SwData: TAmdRegister;
    SwStatus: TAmdRegister;
    InterruptControl: TAmdRegister;
  end;

  TAmdAzaliaEndpointRegisters = record
    Index: TAmdRegister;
    Data: TAmdRegister;
  end;

  TAmdDigRegisters = record
    FrontEndControl: TAmdRegister;
    BackEndControl: TAmdRegister;
    { Where the back end's mode (and on DCN 4.1 its clock) is. }
    BackEndModeControl: TAmdRegister;
    BackEndEnableControl: TAmdRegister;
    AfmtControl: TAmdRegister;
    DpSecControl: TAmdRegister;
    DpSecAudioN: TAmdRegister;
    DpSecTimestamp: TAmdRegister;
    AfmtAudioPacketControl: TAmdRegister;
    AfmtAudioPacketControl2: TAmdRegister;
    AfmtInfoframeControl0: TAmdRegister;
    Afmt60958Control0: TAmdRegister;
    AfmtAudioSourceControl: TAmdRegister;
    AfmtMemoryPower: TAmdRegister;
    { The HPD pin of the same number. }
    HotPlugStatus: TAmdRegister;
  end;

  { How the DisplayPort reference clock is found. }
  TAmdDpReferenceClock = (
    { DpReferenceClockKhz as it is. }
    AmdDpReferenceFixed,
    { 4 x the VCO (ClockPllRequest's FbMult times 100 MHz) over the
      divider of ClockDpReferenceDivider's DID. }
    AmdDpReferenceFromDfs);

  TAmdDisplayIoRegisters = record
    AuxCount: LongInt;
    DigCount: LongInt;
    { Audio endpoints the resource pool makes (num_audio). }
    AudioCount: LongInt;
    Aux: array[0..MaximumAmdAuxEngines - 1] of TAmdAuxEngineRegisters;
    Endpoints: array[0..MaximumAmdAzaliaEndpoints - 1] of TAmdAzaliaEndpointRegisters;
    Digs: array[0..MaximumAmdDigs - 1] of TAmdDigRegisters;
    SupportedSizeRates: TAmdRegister;
    StreamFormats: TAmdRegister;
    PowerStates: TAmdRegister;
    DtoSource: TAmdRegister;
    Dto0Phase: TAmdRegister;
    Dto0Module: TAmdRegister;
    Dto1Phase: TAmdRegister;
    Dto1Module: TAmdRegister;

    AuxEnable: TAmdRegisterField;
    AuxReset: TAmdRegisterField;
    AuxResetDone: TAmdRegisterField;
    ArbAccessStatus: TAmdRegisterField;
    ArbSoftwareRequest: TAmdRegisterField;
    ArbSoftwareDone: TAmdRegisterField;
    SwGo: TAmdRegisterField;
    SwStartDelay: TAmdRegisterField;
    SwWriteBytes: TAmdRegisterField;
    SwDataRead: TAmdRegisterField;
    SwDataByte: TAmdRegisterField;
    SwDataIndex: TAmdRegisterField;
    SwDataNoIncrement: TAmdRegisterField;
    StatusDone: TAmdRegisterField;
    StatusHotPlugGone: TAmdRegisterField;
    StatusReplyBytes: TAmdRegisterField;
    StatusTimeout: TAmdRegisterField;
    StatusTimeoutState: TAmdRegisterField;
    InterruptDoneAck: TAmdRegisterField;

    FrontEndSource: TAmdRegisterField;
    BackEndFrontEnds: TAmdRegisterField;
    BackEndHotPlug: TAmdRegisterField;
    BackEndMode: TAmdRegisterField;
    BackEndEnable: TAmdRegisterField;
    { DCN 4.1's DIG_BE_CLK_EN, which dcn401_is_dig_enabled also wants
      on (in BackEndModeControl); mask 0 elsewhere. }
    BackEndClockEnable: TAmdRegisterField;
    HotPlugSense: TAmdRegisterField;

    { DCCG_AUDIO_DTO_SEL's mask. }
    DtoSelectMask: LongWord;
    { The AFMT has afmt31_poweron and afmt31_powerdown (DCN 3.1.4, whose
      resource sets the AFMT's memory low power option). }
    AfmtPowerRoutines: Boolean;
    DpReferenceClockKhz: LongWord;
    DpReferenceClock: TAmdDpReferenceClock;
    { Absolute dword offsets of the clock block's PLL request and DFS
      slice 2 control, and the VCO taken when the request reads 0. }
    ClockPllRequest: LongWord;
    ClockDpReferenceDivider: LongWord;
    DefaultVcoKhz: LongWord;
  end;

{ The registers of the DCN (DcnVersion as AmdIpVersionOf gives it):
  DCN 3.0.0, 3.0.2, 3.0.3 (dcn_3_0_2's offsets), 3.1.4, 3.2.0, 3.2.1,
  and 4.0.1 (dcn_4_1_0's registers);
  False for another. }
function ChooseAmdDisplayIoRegisters(DcnVersion: LongWord; out Io: TAmdDisplayIoRegisters): Boolean;
{ dentist_get_divider_from_did: the divider (in quarters) of a DID. }
function AmdDentistDivider(Did: LongWord): LongWord;
{ The VCO in kHz from CLKn_CLK_PLL_REQ (FbMult_int.FbMult_frac times the
  100 MHz DFS reference, floored); DefaultKhz when that is 0. }
function AmdDentistVcoKhz(PllRequest, DefaultKhz: LongWord): LongWord;
{ The DisplayPort reference clock in kHz: Io's constant, or the boot
  snapshot from the PLL request and the DFS slice's DID. }
function AmdDpReferenceClockKhz(constref Io: TAmdDisplayIoRegisters; PllRequest, DfsControl: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  AmdGpu.Discovery,
  AmdGpu.Reg.Dcn300,
  AmdGpu.Reg.Dcn302,
  AmdGpu.Reg.Dcn314,
  AmdGpu.Reg.Dcn320,
  AmdGpu.Reg.Dcn321,
  AmdGpu.Reg.Dcn410;

const
  { clk_mgr_internal.h's DENTIST_* values. }
  DentistBaseDid1 = $08;
  DentistBaseDid2 = $40;
  DentistBaseDid3 = $60;
  DentistBaseDid4 = $7E;
  DentistMaximumDid = $7F;
  DentistRange1Start = 8;
  DentistRange1Step = 1;
  DentistRange2Start = 64;
  DentistRange2Step = 2;
  DentistRange3Start = 128;
  DentistRange3Step = 4;
  DentistRange4Start = 248;
  DentistRange4Step = 264;
  DentistScaleFactor = 4;
  DfsReferenceKhz = 100000;
  FbMultIntegerMask = $000001FF;
  FbMultFractionMask = $FFFF0000;

function AmdDentistDivider(Did: LongWord): LongWord;
begin
  if Did < DentistBaseDid1 then
    Did := DentistBaseDid1;
  if Did > DentistMaximumDid then
    Did := DentistMaximumDid;
  if Did < DentistBaseDid2 then
    Result := DentistRange1Start + DentistRange1Step * (Did - DentistBaseDid1)
  else if Did < DentistBaseDid3 then
    Result := DentistRange2Start + DentistRange2Step * (Did - DentistBaseDid2)
  else if Did < DentistBaseDid4 then
    Result := DentistRange3Start + DentistRange3Step * (Did - DentistBaseDid3)
  else
    Result := DentistRange4Start + DentistRange4Step * (Did - DentistBaseDid4);
end;

function AmdDentistVcoKhz(PllRequest, DefaultKhz: LongWord): LongWord;
var
  Fixed: QWord;
begin
  { dc_fixpt_from_int, the fraction or'ed into the low 32 bits, times
    the reference, dc_fixpt_floor. }
  Fixed := (QWord(PllRequest and FbMultIntegerMask) shl 32) or QWord(PllRequest and FbMultFractionMask);
  Result := LongWord((Fixed * DfsReferenceKhz) shr 32);
  if Result = 0 then
    Result := DefaultKhz;
end;

function AmdDpReferenceClockKhz(constref Io: TAmdDisplayIoRegisters; PllRequest, DfsControl: LongWord): LongWord;
var
  Snapshot: LongWord;
begin
  Result := Io.DpReferenceClockKhz;
  if Io.DpReferenceClock = AmdDpReferenceFixed then
    Exit;
  Snapshot := LongWord((QWord(DentistScaleFactor) * AmdDentistVcoKhz(PllRequest, Io.DefaultVcoKhz)) div
    AmdDentistDivider(DfsControl));
  if Snapshot <> 0 then
    Result := Snapshot;
end;

{ dcn30_resource and dcn30_clk_mgr (Navi 21): six of each; 730000, the dump that would replace it not written. }
procedure Choose300Io(out Io: TAmdDisplayIoRegisters);
var
  Index: LongInt;
begin
  ZeroMemory(@Io, SizeOf(Io));
  Io.AuxCount := 6;
  Io.DigCount := 6;
  Io.AudioCount := 6;
  for Index := 0 to Io.AuxCount - 1 do
  begin
    Io.Aux[Index].Control := AmdGpu.Reg.Dcn300.RegDpAuxAuxControl[Index];
    Io.Aux[Index].ArbControl := AmdGpu.Reg.Dcn300.RegDpAuxAuxArbControl[Index];
    Io.Aux[Index].SwControl := AmdGpu.Reg.Dcn300.RegDpAuxAuxSwControl[Index];
    Io.Aux[Index].SwData := AmdGpu.Reg.Dcn300.RegDpAuxAuxSwData[Index];
    Io.Aux[Index].SwStatus := AmdGpu.Reg.Dcn300.RegDpAuxAuxSwStatus[Index];
    Io.Aux[Index].InterruptControl := AmdGpu.Reg.Dcn300.RegDpAuxAuxInterruptControl[Index];
  end;
  for Index := 0 to MaximumAmdAzaliaEndpoints - 1 do
  begin
    Io.Endpoints[Index].Index := AmdGpu.Reg.Dcn300.RegAzf0endpointAzaliaF0CodecEndpointIndex[Index];
    Io.Endpoints[Index].Data := AmdGpu.Reg.Dcn300.RegAzf0endpointAzaliaF0CodecEndpointData[Index];
  end;
  for Index := 0 to Io.DigCount - 1 do
  begin
    Io.Digs[Index].FrontEndControl := AmdGpu.Reg.Dcn300.RegDigDigFeCntl[Index];
    Io.Digs[Index].BackEndControl := AmdGpu.Reg.Dcn300.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndModeControl := AmdGpu.Reg.Dcn300.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndEnableControl := AmdGpu.Reg.Dcn300.RegDigDigBeEnCntl[Index];
    Io.Digs[Index].AfmtControl := AmdGpu.Reg.Dcn300.RegDigAfmtCntl[Index];
    Io.Digs[Index].DpSecControl := AmdGpu.Reg.Dcn300.RegDpDpSecCntl[Index];
    Io.Digs[Index].DpSecAudioN := AmdGpu.Reg.Dcn300.RegDpDpSecAudN[Index];
    Io.Digs[Index].DpSecTimestamp := AmdGpu.Reg.Dcn300.RegDpDpSecTimestamp[Index];
    Io.Digs[Index].AfmtAudioPacketControl := AmdGpu.Reg.Dcn300.RegAfmtAfmtAudioPacketControl[Index];
    Io.Digs[Index].AfmtAudioPacketControl2 := AmdGpu.Reg.Dcn300.RegAfmtAfmtAudioPacketControl2[Index];
    Io.Digs[Index].AfmtInfoframeControl0 := AmdGpu.Reg.Dcn300.RegAfmtAfmtInfoframeControl0[Index];
    Io.Digs[Index].Afmt60958Control0 := AmdGpu.Reg.Dcn300.RegAfmtAfmt609580[Index];
    Io.Digs[Index].AfmtAudioSourceControl := AmdGpu.Reg.Dcn300.RegAfmtAfmtAudioSrcControl[Index];
    Io.Digs[Index].AfmtMemoryPower := AmdGpu.Reg.Dcn300.RegAfmtAfmtMemPwr[Index];
    Io.Digs[Index].HotPlugStatus := AmdGpu.Reg.Dcn300.RegHpdDcHpdIntStatus[Index];
  end;
  Io.SupportedSizeRates := AmdGpu.Reg.Dcn300.RegAzaliaF0CodecFunctionParameterSupportedSizeRates;
  Io.StreamFormats := AmdGpu.Reg.Dcn300.RegAzaliaF0CodecFunctionParameterStreamFormats;
  Io.PowerStates := AmdGpu.Reg.Dcn300.RegAzaliaF0CodecFunctionParameterPowerStates;
  Io.DtoSource := AmdGpu.Reg.Dcn300.RegDccgAudioDtoSource;
  Io.Dto0Phase := AmdGpu.Reg.Dcn300.RegDccgAudioDto0Phase;
  Io.Dto0Module := AmdGpu.Reg.Dcn300.RegDccgAudioDto0Module;
  Io.Dto1Phase := AmdGpu.Reg.Dcn300.RegDccgAudioDto1Phase;
  Io.Dto1Module := AmdGpu.Reg.Dcn300.RegDccgAudioDto1Module;
  Io.AuxEnable := AmdGpu.Reg.Dcn300.FieldDpAuxAuxControlAuxEn;
  Io.AuxReset := AmdGpu.Reg.Dcn300.FieldDpAuxAuxControlAuxReset;
  Io.AuxResetDone := AmdGpu.Reg.Dcn300.FieldDpAuxAuxControlAuxResetDone;
  Io.ArbAccessStatus := AmdGpu.Reg.Dcn300.FieldDpAuxAuxArbControlAuxRegRwCntlStatus;
  Io.ArbSoftwareRequest := AmdGpu.Reg.Dcn300.FieldDpAuxAuxArbControlAuxSwUseAuxRegReq;
  Io.ArbSoftwareDone := AmdGpu.Reg.Dcn300.FieldDpAuxAuxArbControlAuxSwDoneUsingAuxReg;
  Io.SwGo := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwControlAuxSwGo;
  Io.SwStartDelay := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwControlAuxSwStartDelay;
  Io.SwWriteBytes := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwControlAuxSwWrBytes;
  Io.SwDataRead := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwDataAuxSwDataRw;
  Io.SwDataByte := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwDataAuxSwData;
  Io.SwDataIndex := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwDataAuxSwIndex;
  Io.SwDataNoIncrement := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwDataAuxSwAutoincrementDisable;
  Io.StatusDone := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwStatusAuxSwDone;
  Io.StatusHotPlugGone := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwStatusAuxSwHpdDiscon;
  Io.StatusReplyBytes := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwStatusAuxSwReplyByteCount;
  Io.StatusTimeout := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwStatusAuxSwRxTimeout;
  Io.StatusTimeoutState := AmdGpu.Reg.Dcn300.FieldDpAuxAuxSwStatusAuxSwRxTimeoutState;
  Io.InterruptDoneAck := AmdGpu.Reg.Dcn300.FieldDpAuxAuxInterruptControlAuxSwDoneAck;
  Io.FrontEndSource := AmdGpu.Reg.Dcn300.FieldDigDigFeCntlDigSourceSelect;
  Io.BackEndFrontEnds := AmdGpu.Reg.Dcn300.FieldDigDigBeCntlDigFeSourceSelect;
  Io.BackEndHotPlug := AmdGpu.Reg.Dcn300.FieldDigDigBeCntlDigHpdSelect;
  Io.HotPlugSense := AmdGpu.Reg.Dcn300.FieldHpdDcHpdIntStatusDcHpdSense;
  Io.BackEndMode := AmdGpu.Reg.Dcn300.FieldDigDigBeCntlDigMode;
  Io.BackEndEnable := AmdGpu.Reg.Dcn300.FieldDigDigBeEnCntlDigEnable;
  Io.DtoSelectMask := $30;
  Io.AfmtPowerRoutines := False;
  Io.DpReferenceClockKhz := 730000;
  Io.DpReferenceClock := AmdDpReferenceFixed;
end;

{ dcn303_resource (Navi 24, dcn_3_0_3: the same offsets as dcn_3_0_2): two of each; dcn30_clk_mgr: 730000. }
procedure Choose303Io(out Io: TAmdDisplayIoRegisters);
var
  Index: LongInt;
begin
  ZeroMemory(@Io, SizeOf(Io));
  Io.AuxCount := 2;
  Io.DigCount := 2;
  Io.AudioCount := 2;
  for Index := 0 to Io.AuxCount - 1 do
  begin
    Io.Aux[Index].Control := AmdGpu.Reg.Dcn302.RegDpAuxAuxControl[Index];
    Io.Aux[Index].ArbControl := AmdGpu.Reg.Dcn302.RegDpAuxAuxArbControl[Index];
    Io.Aux[Index].SwControl := AmdGpu.Reg.Dcn302.RegDpAuxAuxSwControl[Index];
    Io.Aux[Index].SwData := AmdGpu.Reg.Dcn302.RegDpAuxAuxSwData[Index];
    Io.Aux[Index].SwStatus := AmdGpu.Reg.Dcn302.RegDpAuxAuxSwStatus[Index];
    Io.Aux[Index].InterruptControl := AmdGpu.Reg.Dcn302.RegDpAuxAuxInterruptControl[Index];
  end;
  for Index := 0 to MaximumAmdAzaliaEndpoints - 1 do
  begin
    Io.Endpoints[Index].Index := AmdGpu.Reg.Dcn302.RegAzf0endpointAzaliaF0CodecEndpointIndex[Index];
    Io.Endpoints[Index].Data := AmdGpu.Reg.Dcn302.RegAzf0endpointAzaliaF0CodecEndpointData[Index];
  end;
  for Index := 0 to Io.DigCount - 1 do
  begin
    Io.Digs[Index].FrontEndControl := AmdGpu.Reg.Dcn302.RegDigDigFeCntl[Index];
    Io.Digs[Index].BackEndControl := AmdGpu.Reg.Dcn302.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndModeControl := AmdGpu.Reg.Dcn302.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndEnableControl := AmdGpu.Reg.Dcn302.RegDigDigBeEnCntl[Index];
    Io.Digs[Index].AfmtControl := AmdGpu.Reg.Dcn302.RegDigAfmtCntl[Index];
    Io.Digs[Index].DpSecControl := AmdGpu.Reg.Dcn302.RegDpDpSecCntl[Index];
    Io.Digs[Index].DpSecAudioN := AmdGpu.Reg.Dcn302.RegDpDpSecAudN[Index];
    Io.Digs[Index].DpSecTimestamp := AmdGpu.Reg.Dcn302.RegDpDpSecTimestamp[Index];
    Io.Digs[Index].AfmtAudioPacketControl := AmdGpu.Reg.Dcn302.RegAfmtAfmtAudioPacketControl[Index];
    Io.Digs[Index].AfmtAudioPacketControl2 := AmdGpu.Reg.Dcn302.RegAfmtAfmtAudioPacketControl2[Index];
    Io.Digs[Index].AfmtInfoframeControl0 := AmdGpu.Reg.Dcn302.RegAfmtAfmtInfoframeControl0[Index];
    Io.Digs[Index].Afmt60958Control0 := AmdGpu.Reg.Dcn302.RegAfmtAfmt609580[Index];
    Io.Digs[Index].AfmtAudioSourceControl := AmdGpu.Reg.Dcn302.RegAfmtAfmtAudioSrcControl[Index];
    Io.Digs[Index].AfmtMemoryPower := AmdGpu.Reg.Dcn302.RegAfmtAfmtMemPwr[Index];
    Io.Digs[Index].HotPlugStatus := AmdGpu.Reg.Dcn302.RegHpdDcHpdIntStatus[Index];
  end;
  Io.SupportedSizeRates := AmdGpu.Reg.Dcn302.RegAzaliaF0CodecFunctionParameterSupportedSizeRates;
  Io.StreamFormats := AmdGpu.Reg.Dcn302.RegAzaliaF0CodecFunctionParameterStreamFormats;
  Io.PowerStates := AmdGpu.Reg.Dcn302.RegAzaliaF0CodecFunctionParameterPowerStates;
  Io.DtoSource := AmdGpu.Reg.Dcn302.RegDccgAudioDtoSource;
  Io.Dto0Phase := AmdGpu.Reg.Dcn302.RegDccgAudioDto0Phase;
  Io.Dto0Module := AmdGpu.Reg.Dcn302.RegDccgAudioDto0Module;
  Io.Dto1Phase := AmdGpu.Reg.Dcn302.RegDccgAudioDto1Phase;
  Io.Dto1Module := AmdGpu.Reg.Dcn302.RegDccgAudioDto1Module;
  Io.AuxEnable := AmdGpu.Reg.Dcn302.FieldDpAuxAuxControlAuxEn;
  Io.AuxReset := AmdGpu.Reg.Dcn302.FieldDpAuxAuxControlAuxReset;
  Io.AuxResetDone := AmdGpu.Reg.Dcn302.FieldDpAuxAuxControlAuxResetDone;
  Io.ArbAccessStatus := AmdGpu.Reg.Dcn302.FieldDpAuxAuxArbControlAuxRegRwCntlStatus;
  Io.ArbSoftwareRequest := AmdGpu.Reg.Dcn302.FieldDpAuxAuxArbControlAuxSwUseAuxRegReq;
  Io.ArbSoftwareDone := AmdGpu.Reg.Dcn302.FieldDpAuxAuxArbControlAuxSwDoneUsingAuxReg;
  Io.SwGo := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwControlAuxSwGo;
  Io.SwStartDelay := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwControlAuxSwStartDelay;
  Io.SwWriteBytes := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwControlAuxSwWrBytes;
  Io.SwDataRead := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwDataAuxSwDataRw;
  Io.SwDataByte := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwDataAuxSwData;
  Io.SwDataIndex := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwDataAuxSwIndex;
  Io.SwDataNoIncrement := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwDataAuxSwAutoincrementDisable;
  Io.StatusDone := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwDone;
  Io.StatusHotPlugGone := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwHpdDiscon;
  Io.StatusReplyBytes := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwReplyByteCount;
  Io.StatusTimeout := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwRxTimeout;
  Io.StatusTimeoutState := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwRxTimeoutState;
  Io.InterruptDoneAck := AmdGpu.Reg.Dcn302.FieldDpAuxAuxInterruptControlAuxSwDoneAck;
  Io.FrontEndSource := AmdGpu.Reg.Dcn302.FieldDigDigFeCntlDigSourceSelect;
  Io.BackEndFrontEnds := AmdGpu.Reg.Dcn302.FieldDigDigBeCntlDigFeSourceSelect;
  Io.BackEndHotPlug := AmdGpu.Reg.Dcn302.FieldDigDigBeCntlDigHpdSelect;
  Io.HotPlugSense := AmdGpu.Reg.Dcn302.FieldHpdDcHpdIntStatusDcHpdSense;
  Io.BackEndMode := AmdGpu.Reg.Dcn302.FieldDigDigBeCntlDigMode;
  Io.BackEndEnable := AmdGpu.Reg.Dcn302.FieldDigDigBeEnCntlDigEnable;
  Io.DtoSelectMask := $30;
  Io.AfmtPowerRoutines := False;
  Io.DpReferenceClockKhz := 730000;
  Io.DpReferenceClock := AmdDpReferenceFixed;
end;

{ dcn302_resource and dcn30_clk_mgr (Navi 22 and 23): five of each; 730000, the dump that would replace it not written. }
procedure Choose302Io(out Io: TAmdDisplayIoRegisters);
var
  Index: LongInt;
begin
  ZeroMemory(@Io, SizeOf(Io));
  Io.AuxCount := 5;
  Io.DigCount := 5;
  Io.AudioCount := 5;
  for Index := 0 to Io.AuxCount - 1 do
  begin
    Io.Aux[Index].Control := AmdGpu.Reg.Dcn302.RegDpAuxAuxControl[Index];
    Io.Aux[Index].ArbControl := AmdGpu.Reg.Dcn302.RegDpAuxAuxArbControl[Index];
    Io.Aux[Index].SwControl := AmdGpu.Reg.Dcn302.RegDpAuxAuxSwControl[Index];
    Io.Aux[Index].SwData := AmdGpu.Reg.Dcn302.RegDpAuxAuxSwData[Index];
    Io.Aux[Index].SwStatus := AmdGpu.Reg.Dcn302.RegDpAuxAuxSwStatus[Index];
    Io.Aux[Index].InterruptControl := AmdGpu.Reg.Dcn302.RegDpAuxAuxInterruptControl[Index];
  end;
  for Index := 0 to MaximumAmdAzaliaEndpoints - 1 do
  begin
    Io.Endpoints[Index].Index := AmdGpu.Reg.Dcn302.RegAzf0endpointAzaliaF0CodecEndpointIndex[Index];
    Io.Endpoints[Index].Data := AmdGpu.Reg.Dcn302.RegAzf0endpointAzaliaF0CodecEndpointData[Index];
  end;
  for Index := 0 to Io.DigCount - 1 do
  begin
    Io.Digs[Index].FrontEndControl := AmdGpu.Reg.Dcn302.RegDigDigFeCntl[Index];
    Io.Digs[Index].BackEndControl := AmdGpu.Reg.Dcn302.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndModeControl := AmdGpu.Reg.Dcn302.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndEnableControl := AmdGpu.Reg.Dcn302.RegDigDigBeEnCntl[Index];
    Io.Digs[Index].AfmtControl := AmdGpu.Reg.Dcn302.RegDigAfmtCntl[Index];
    Io.Digs[Index].DpSecControl := AmdGpu.Reg.Dcn302.RegDpDpSecCntl[Index];
    Io.Digs[Index].DpSecAudioN := AmdGpu.Reg.Dcn302.RegDpDpSecAudN[Index];
    Io.Digs[Index].DpSecTimestamp := AmdGpu.Reg.Dcn302.RegDpDpSecTimestamp[Index];
    Io.Digs[Index].AfmtAudioPacketControl := AmdGpu.Reg.Dcn302.RegAfmtAfmtAudioPacketControl[Index];
    Io.Digs[Index].AfmtAudioPacketControl2 := AmdGpu.Reg.Dcn302.RegAfmtAfmtAudioPacketControl2[Index];
    Io.Digs[Index].AfmtInfoframeControl0 := AmdGpu.Reg.Dcn302.RegAfmtAfmtInfoframeControl0[Index];
    Io.Digs[Index].Afmt60958Control0 := AmdGpu.Reg.Dcn302.RegAfmtAfmt609580[Index];
    Io.Digs[Index].AfmtAudioSourceControl := AmdGpu.Reg.Dcn302.RegAfmtAfmtAudioSrcControl[Index];
    Io.Digs[Index].AfmtMemoryPower := AmdGpu.Reg.Dcn302.RegAfmtAfmtMemPwr[Index];
    Io.Digs[Index].HotPlugStatus := AmdGpu.Reg.Dcn302.RegHpdDcHpdIntStatus[Index];
  end;
  Io.SupportedSizeRates := AmdGpu.Reg.Dcn302.RegAzaliaF0CodecFunctionParameterSupportedSizeRates;
  Io.StreamFormats := AmdGpu.Reg.Dcn302.RegAzaliaF0CodecFunctionParameterStreamFormats;
  Io.PowerStates := AmdGpu.Reg.Dcn302.RegAzaliaF0CodecFunctionParameterPowerStates;
  Io.DtoSource := AmdGpu.Reg.Dcn302.RegDccgAudioDtoSource;
  Io.Dto0Phase := AmdGpu.Reg.Dcn302.RegDccgAudioDto0Phase;
  Io.Dto0Module := AmdGpu.Reg.Dcn302.RegDccgAudioDto0Module;
  Io.Dto1Phase := AmdGpu.Reg.Dcn302.RegDccgAudioDto1Phase;
  Io.Dto1Module := AmdGpu.Reg.Dcn302.RegDccgAudioDto1Module;
  Io.AuxEnable := AmdGpu.Reg.Dcn302.FieldDpAuxAuxControlAuxEn;
  Io.AuxReset := AmdGpu.Reg.Dcn302.FieldDpAuxAuxControlAuxReset;
  Io.AuxResetDone := AmdGpu.Reg.Dcn302.FieldDpAuxAuxControlAuxResetDone;
  Io.ArbAccessStatus := AmdGpu.Reg.Dcn302.FieldDpAuxAuxArbControlAuxRegRwCntlStatus;
  Io.ArbSoftwareRequest := AmdGpu.Reg.Dcn302.FieldDpAuxAuxArbControlAuxSwUseAuxRegReq;
  Io.ArbSoftwareDone := AmdGpu.Reg.Dcn302.FieldDpAuxAuxArbControlAuxSwDoneUsingAuxReg;
  Io.SwGo := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwControlAuxSwGo;
  Io.SwStartDelay := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwControlAuxSwStartDelay;
  Io.SwWriteBytes := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwControlAuxSwWrBytes;
  Io.SwDataRead := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwDataAuxSwDataRw;
  Io.SwDataByte := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwDataAuxSwData;
  Io.SwDataIndex := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwDataAuxSwIndex;
  Io.SwDataNoIncrement := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwDataAuxSwAutoincrementDisable;
  Io.StatusDone := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwDone;
  Io.StatusHotPlugGone := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwHpdDiscon;
  Io.StatusReplyBytes := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwReplyByteCount;
  Io.StatusTimeout := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwRxTimeout;
  Io.StatusTimeoutState := AmdGpu.Reg.Dcn302.FieldDpAuxAuxSwStatusAuxSwRxTimeoutState;
  Io.InterruptDoneAck := AmdGpu.Reg.Dcn302.FieldDpAuxAuxInterruptControlAuxSwDoneAck;
  Io.FrontEndSource := AmdGpu.Reg.Dcn302.FieldDigDigFeCntlDigSourceSelect;
  Io.BackEndFrontEnds := AmdGpu.Reg.Dcn302.FieldDigDigBeCntlDigFeSourceSelect;
  Io.BackEndHotPlug := AmdGpu.Reg.Dcn302.FieldDigDigBeCntlDigHpdSelect;
  Io.HotPlugSense := AmdGpu.Reg.Dcn302.FieldHpdDcHpdIntStatusDcHpdSense;
  Io.BackEndMode := AmdGpu.Reg.Dcn302.FieldDigDigBeCntlDigMode;
  Io.BackEndEnable := AmdGpu.Reg.Dcn302.FieldDigDigBeEnCntlDigEnable;
  Io.DtoSelectMask := $30;
  Io.AfmtPowerRoutines := False;
  Io.DpReferenceClockKhz := 730000;
  Io.DpReferenceClock := AmdDpReferenceFixed;
end;

{ dcn314_clk_mgr: 600000. }
procedure Choose314Io(out Io: TAmdDisplayIoRegisters);
var
  Index: LongInt;
begin
  ZeroMemory(@Io, SizeOf(Io));
  Io.AuxCount := 5;
  Io.DigCount := 5;
  Io.AudioCount := 5;
  for Index := 0 to Io.AuxCount - 1 do
  begin
    Io.Aux[Index].Control := AmdGpu.Reg.Dcn314.RegDpAuxAuxControl[Index];
    Io.Aux[Index].ArbControl := AmdGpu.Reg.Dcn314.RegDpAuxAuxArbControl[Index];
    Io.Aux[Index].SwControl := AmdGpu.Reg.Dcn314.RegDpAuxAuxSwControl[Index];
    Io.Aux[Index].SwData := AmdGpu.Reg.Dcn314.RegDpAuxAuxSwData[Index];
    Io.Aux[Index].SwStatus := AmdGpu.Reg.Dcn314.RegDpAuxAuxSwStatus[Index];
    Io.Aux[Index].InterruptControl := AmdGpu.Reg.Dcn314.RegDpAuxAuxInterruptControl[Index];
  end;
  for Index := 0 to MaximumAmdAzaliaEndpoints - 1 do
  begin
    Io.Endpoints[Index].Index := AmdGpu.Reg.Dcn314.RegAzf0endpointAzaliaF0CodecEndpointIndex[Index];
    Io.Endpoints[Index].Data := AmdGpu.Reg.Dcn314.RegAzf0endpointAzaliaF0CodecEndpointData[Index];
  end;
  for Index := 0 to Io.DigCount - 1 do
  begin
    Io.Digs[Index].FrontEndControl := AmdGpu.Reg.Dcn314.RegDigDigFeCntl[Index];
    Io.Digs[Index].BackEndControl := AmdGpu.Reg.Dcn314.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndModeControl := AmdGpu.Reg.Dcn314.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndEnableControl := AmdGpu.Reg.Dcn314.RegDigDigBeEnCntl[Index];
    Io.Digs[Index].AfmtControl := AmdGpu.Reg.Dcn314.RegDigAfmtCntl[Index];
    Io.Digs[Index].DpSecControl := AmdGpu.Reg.Dcn314.RegDpDpSecCntl[Index];
    Io.Digs[Index].DpSecAudioN := AmdGpu.Reg.Dcn314.RegDpDpSecAudN[Index];
    Io.Digs[Index].DpSecTimestamp := AmdGpu.Reg.Dcn314.RegDpDpSecTimestamp[Index];
    Io.Digs[Index].AfmtAudioPacketControl := AmdGpu.Reg.Dcn314.RegAfmtAfmtAudioPacketControl[Index];
    Io.Digs[Index].AfmtAudioPacketControl2 := AmdGpu.Reg.Dcn314.RegAfmtAfmtAudioPacketControl2[Index];
    Io.Digs[Index].AfmtInfoframeControl0 := AmdGpu.Reg.Dcn314.RegAfmtAfmtInfoframeControl0[Index];
    Io.Digs[Index].Afmt60958Control0 := AmdGpu.Reg.Dcn314.RegAfmtAfmt609580[Index];
    Io.Digs[Index].AfmtAudioSourceControl := AmdGpu.Reg.Dcn314.RegAfmtAfmtAudioSrcControl[Index];
    Io.Digs[Index].AfmtMemoryPower := AmdGpu.Reg.Dcn314.RegAfmtAfmtMemPwr[Index];
    Io.Digs[Index].HotPlugStatus := AmdGpu.Reg.Dcn314.RegHpdDcHpdIntStatus[Index];
  end;
  Io.SupportedSizeRates := AmdGpu.Reg.Dcn314.RegAzaliaF0CodecFunctionParameterSupportedSizeRates;
  Io.StreamFormats := AmdGpu.Reg.Dcn314.RegAzaliaF0CodecFunctionParameterStreamFormats;
  Io.PowerStates := AmdGpu.Reg.Dcn314.RegAzaliaF0CodecFunctionParameterPowerStates;
  Io.DtoSource := AmdGpu.Reg.Dcn314.RegDccgAudioDtoSource;
  Io.Dto0Phase := AmdGpu.Reg.Dcn314.RegDccgAudioDto0Phase;
  Io.Dto0Module := AmdGpu.Reg.Dcn314.RegDccgAudioDto0Module;
  Io.Dto1Phase := AmdGpu.Reg.Dcn314.RegDccgAudioDto1Phase;
  Io.Dto1Module := AmdGpu.Reg.Dcn314.RegDccgAudioDto1Module;
  Io.AuxEnable := AmdGpu.Reg.Dcn314.FieldDpAuxAuxControlAuxEn;
  Io.AuxReset := AmdGpu.Reg.Dcn314.FieldDpAuxAuxControlAuxReset;
  Io.AuxResetDone := AmdGpu.Reg.Dcn314.FieldDpAuxAuxControlAuxResetDone;
  Io.ArbAccessStatus := AmdGpu.Reg.Dcn314.FieldDpAuxAuxArbControlAuxRegRwCntlStatus;
  Io.ArbSoftwareRequest := AmdGpu.Reg.Dcn314.FieldDpAuxAuxArbControlAuxSwUseAuxRegReq;
  Io.ArbSoftwareDone := AmdGpu.Reg.Dcn314.FieldDpAuxAuxArbControlAuxSwDoneUsingAuxReg;
  Io.SwGo := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwControlAuxSwGo;
  Io.SwStartDelay := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwControlAuxSwStartDelay;
  Io.SwWriteBytes := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwControlAuxSwWrBytes;
  Io.SwDataRead := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwDataAuxSwDataRw;
  Io.SwDataByte := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwDataAuxSwData;
  Io.SwDataIndex := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwDataAuxSwIndex;
  Io.SwDataNoIncrement := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwDataAuxSwAutoincrementDisable;
  Io.StatusDone := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwStatusAuxSwDone;
  Io.StatusHotPlugGone := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwStatusAuxSwHpdDiscon;
  Io.StatusReplyBytes := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwStatusAuxSwReplyByteCount;
  Io.StatusTimeout := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwStatusAuxSwRxTimeout;
  Io.StatusTimeoutState := AmdGpu.Reg.Dcn314.FieldDpAuxAuxSwStatusAuxSwRxTimeoutState;
  Io.InterruptDoneAck := AmdGpu.Reg.Dcn314.FieldDpAuxAuxInterruptControlAuxSwDoneAck;
  Io.FrontEndSource := AmdGpu.Reg.Dcn314.FieldDigDigFeCntlDigSourceSelect;
  Io.BackEndFrontEnds := AmdGpu.Reg.Dcn314.FieldDigDigBeCntlDigFeSourceSelect;
  Io.BackEndHotPlug := AmdGpu.Reg.Dcn314.FieldDigDigBeCntlDigHpdSelect;
  Io.HotPlugSense := AmdGpu.Reg.Dcn314.FieldHpdDcHpdIntStatusDcHpdSense;
  Io.BackEndMode := AmdGpu.Reg.Dcn314.FieldDigDigBeCntlDigMode;
  Io.BackEndEnable := AmdGpu.Reg.Dcn314.FieldDigDigBeEnCntlDigEnable;
  Io.DtoSelectMask := $70;
  Io.AfmtPowerRoutines := True;
  Io.DpReferenceClockKhz := 600000;
  Io.DpReferenceClock := AmdDpReferenceFixed;
end;

{ dcn32_clk_mgr: 716666, then CLK1_CLK2_DFS_CNTL over CLK1_CLK_PLL_REQ. }
procedure Choose320Io(out Io: TAmdDisplayIoRegisters);
var
  Index: LongInt;
begin
  ZeroMemory(@Io, SizeOf(Io));
  Io.AuxCount := 5;
  Io.DigCount := 5;
  Io.AudioCount := 5;
  for Index := 0 to Io.AuxCount - 1 do
  begin
    Io.Aux[Index].Control := AmdGpu.Reg.Dcn320.RegDpAuxAuxControl[Index];
    Io.Aux[Index].ArbControl := AmdGpu.Reg.Dcn320.RegDpAuxAuxArbControl[Index];
    Io.Aux[Index].SwControl := AmdGpu.Reg.Dcn320.RegDpAuxAuxSwControl[Index];
    Io.Aux[Index].SwData := AmdGpu.Reg.Dcn320.RegDpAuxAuxSwData[Index];
    Io.Aux[Index].SwStatus := AmdGpu.Reg.Dcn320.RegDpAuxAuxSwStatus[Index];
    Io.Aux[Index].InterruptControl := AmdGpu.Reg.Dcn320.RegDpAuxAuxInterruptControl[Index];
  end;
  for Index := 0 to MaximumAmdAzaliaEndpoints - 1 do
  begin
    Io.Endpoints[Index].Index := AmdGpu.Reg.Dcn320.RegAzf0endpointAzaliaF0CodecEndpointIndex[Index];
    Io.Endpoints[Index].Data := AmdGpu.Reg.Dcn320.RegAzf0endpointAzaliaF0CodecEndpointData[Index];
  end;
  for Index := 0 to Io.DigCount - 1 do
  begin
    Io.Digs[Index].FrontEndControl := AmdGpu.Reg.Dcn320.RegDigDigFeCntl[Index];
    Io.Digs[Index].BackEndControl := AmdGpu.Reg.Dcn320.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndModeControl := AmdGpu.Reg.Dcn320.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndEnableControl := AmdGpu.Reg.Dcn320.RegDigDigBeEnCntl[Index];
    Io.Digs[Index].AfmtControl := AmdGpu.Reg.Dcn320.RegDigAfmtCntl[Index];
    Io.Digs[Index].DpSecControl := AmdGpu.Reg.Dcn320.RegDpDpSecCntl[Index];
    Io.Digs[Index].DpSecAudioN := AmdGpu.Reg.Dcn320.RegDpDpSecAudN[Index];
    Io.Digs[Index].DpSecTimestamp := AmdGpu.Reg.Dcn320.RegDpDpSecTimestamp[Index];
    Io.Digs[Index].AfmtAudioPacketControl := AmdGpu.Reg.Dcn320.RegAfmtAfmtAudioPacketControl[Index];
    Io.Digs[Index].AfmtAudioPacketControl2 := AmdGpu.Reg.Dcn320.RegAfmtAfmtAudioPacketControl2[Index];
    Io.Digs[Index].AfmtInfoframeControl0 := AmdGpu.Reg.Dcn320.RegAfmtAfmtInfoframeControl0[Index];
    Io.Digs[Index].Afmt60958Control0 := AmdGpu.Reg.Dcn320.RegAfmtAfmt609580[Index];
    Io.Digs[Index].AfmtAudioSourceControl := AmdGpu.Reg.Dcn320.RegAfmtAfmtAudioSrcControl[Index];
    Io.Digs[Index].AfmtMemoryPower := AmdGpu.Reg.Dcn320.RegAfmtAfmtMemPwr[Index];
    Io.Digs[Index].HotPlugStatus := AmdGpu.Reg.Dcn320.RegHpdDcHpdIntStatus[Index];
  end;
  Io.SupportedSizeRates := AmdGpu.Reg.Dcn320.RegAzaliaF0CodecFunctionParameterSupportedSizeRates;
  Io.StreamFormats := AmdGpu.Reg.Dcn320.RegAzaliaF0CodecFunctionParameterStreamFormats;
  Io.PowerStates := AmdGpu.Reg.Dcn320.RegAzaliaF0CodecFunctionParameterPowerStates;
  Io.DtoSource := AmdGpu.Reg.Dcn320.RegDccgAudioDtoSource;
  Io.Dto0Phase := AmdGpu.Reg.Dcn320.RegDccgAudioDto0Phase;
  Io.Dto0Module := AmdGpu.Reg.Dcn320.RegDccgAudioDto0Module;
  Io.Dto1Phase := AmdGpu.Reg.Dcn320.RegDccgAudioDto1Phase;
  Io.Dto1Module := AmdGpu.Reg.Dcn320.RegDccgAudioDto1Module;
  Io.AuxEnable := AmdGpu.Reg.Dcn320.FieldDpAuxAuxControlAuxEn;
  Io.AuxReset := AmdGpu.Reg.Dcn320.FieldDpAuxAuxControlAuxReset;
  Io.AuxResetDone := AmdGpu.Reg.Dcn320.FieldDpAuxAuxControlAuxResetDone;
  Io.ArbAccessStatus := AmdGpu.Reg.Dcn320.FieldDpAuxAuxArbControlAuxRegRwCntlStatus;
  Io.ArbSoftwareRequest := AmdGpu.Reg.Dcn320.FieldDpAuxAuxArbControlAuxSwUseAuxRegReq;
  Io.ArbSoftwareDone := AmdGpu.Reg.Dcn320.FieldDpAuxAuxArbControlAuxSwDoneUsingAuxReg;
  Io.SwGo := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwControlAuxSwGo;
  Io.SwStartDelay := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwControlAuxSwStartDelay;
  Io.SwWriteBytes := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwControlAuxSwWrBytes;
  Io.SwDataRead := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwDataAuxSwDataRw;
  Io.SwDataByte := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwDataAuxSwData;
  Io.SwDataIndex := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwDataAuxSwIndex;
  Io.SwDataNoIncrement := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwDataAuxSwAutoincrementDisable;
  Io.StatusDone := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwStatusAuxSwDone;
  Io.StatusHotPlugGone := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwStatusAuxSwHpdDiscon;
  Io.StatusReplyBytes := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwStatusAuxSwReplyByteCount;
  Io.StatusTimeout := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwStatusAuxSwRxTimeout;
  Io.StatusTimeoutState := AmdGpu.Reg.Dcn320.FieldDpAuxAuxSwStatusAuxSwRxTimeoutState;
  Io.InterruptDoneAck := AmdGpu.Reg.Dcn320.FieldDpAuxAuxInterruptControlAuxSwDoneAck;
  Io.FrontEndSource := AmdGpu.Reg.Dcn320.FieldDigDigFeCntlDigSourceSelect;
  Io.BackEndFrontEnds := AmdGpu.Reg.Dcn320.FieldDigDigBeCntlDigFeSourceSelect;
  Io.BackEndHotPlug := AmdGpu.Reg.Dcn320.FieldDigDigBeCntlDigHpdSelect;
  Io.HotPlugSense := AmdGpu.Reg.Dcn320.FieldHpdDcHpdIntStatusDcHpdSense;
  Io.BackEndMode := AmdGpu.Reg.Dcn320.FieldDigDigBeCntlDigMode;
  Io.BackEndEnable := AmdGpu.Reg.Dcn320.FieldDigDigBeEnCntlDigEnable;
  Io.DtoSelectMask := $70;
  Io.AfmtPowerRoutines := False;
  Io.DpReferenceClockKhz := 716666;
  Io.DpReferenceClock := AmdDpReferenceFromDfs;
  Io.ClockPllRequest := $16E37;
  Io.ClockDpReferenceDivider := $16E6F;
  Io.DefaultVcoKhz := 4300000;
end;

{ dcn32_clk_mgr on GC 11.0.2: 716666, then CLK01_CLK0_CLK2_DFS_CNTL over CLK01_CLK0_CLK_PLL_REQ. }
procedure Choose321Io(out Io: TAmdDisplayIoRegisters);
var
  Index: LongInt;
begin
  ZeroMemory(@Io, SizeOf(Io));
  Io.AuxCount := 5;
  Io.DigCount := 5;
  Io.AudioCount := 5;
  for Index := 0 to Io.AuxCount - 1 do
  begin
    Io.Aux[Index].Control := AmdGpu.Reg.Dcn321.RegDpAuxAuxControl[Index];
    Io.Aux[Index].ArbControl := AmdGpu.Reg.Dcn321.RegDpAuxAuxArbControl[Index];
    Io.Aux[Index].SwControl := AmdGpu.Reg.Dcn321.RegDpAuxAuxSwControl[Index];
    Io.Aux[Index].SwData := AmdGpu.Reg.Dcn321.RegDpAuxAuxSwData[Index];
    Io.Aux[Index].SwStatus := AmdGpu.Reg.Dcn321.RegDpAuxAuxSwStatus[Index];
    Io.Aux[Index].InterruptControl := AmdGpu.Reg.Dcn321.RegDpAuxAuxInterruptControl[Index];
  end;
  for Index := 0 to MaximumAmdAzaliaEndpoints - 1 do
  begin
    Io.Endpoints[Index].Index := AmdGpu.Reg.Dcn321.RegAzf0endpointAzaliaF0CodecEndpointIndex[Index];
    Io.Endpoints[Index].Data := AmdGpu.Reg.Dcn321.RegAzf0endpointAzaliaF0CodecEndpointData[Index];
  end;
  for Index := 0 to Io.DigCount - 1 do
  begin
    Io.Digs[Index].FrontEndControl := AmdGpu.Reg.Dcn321.RegDigDigFeCntl[Index];
    Io.Digs[Index].BackEndControl := AmdGpu.Reg.Dcn321.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndModeControl := AmdGpu.Reg.Dcn321.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndEnableControl := AmdGpu.Reg.Dcn321.RegDigDigBeEnCntl[Index];
    Io.Digs[Index].AfmtControl := AmdGpu.Reg.Dcn321.RegDigAfmtCntl[Index];
    Io.Digs[Index].DpSecControl := AmdGpu.Reg.Dcn321.RegDpDpSecCntl[Index];
    Io.Digs[Index].DpSecAudioN := AmdGpu.Reg.Dcn321.RegDpDpSecAudN[Index];
    Io.Digs[Index].DpSecTimestamp := AmdGpu.Reg.Dcn321.RegDpDpSecTimestamp[Index];
    Io.Digs[Index].AfmtAudioPacketControl := AmdGpu.Reg.Dcn321.RegAfmtAfmtAudioPacketControl[Index];
    Io.Digs[Index].AfmtAudioPacketControl2 := AmdGpu.Reg.Dcn321.RegAfmtAfmtAudioPacketControl2[Index];
    Io.Digs[Index].AfmtInfoframeControl0 := AmdGpu.Reg.Dcn321.RegAfmtAfmtInfoframeControl0[Index];
    Io.Digs[Index].Afmt60958Control0 := AmdGpu.Reg.Dcn321.RegAfmtAfmt609580[Index];
    Io.Digs[Index].AfmtAudioSourceControl := AmdGpu.Reg.Dcn321.RegAfmtAfmtAudioSrcControl[Index];
    Io.Digs[Index].AfmtMemoryPower := AmdGpu.Reg.Dcn321.RegAfmtAfmtMemPwr[Index];
    Io.Digs[Index].HotPlugStatus := AmdGpu.Reg.Dcn321.RegHpdDcHpdIntStatus[Index];
  end;
  Io.SupportedSizeRates := AmdGpu.Reg.Dcn321.RegAzaliaF0CodecFunctionParameterSupportedSizeRates;
  Io.StreamFormats := AmdGpu.Reg.Dcn321.RegAzaliaF0CodecFunctionParameterStreamFormats;
  Io.PowerStates := AmdGpu.Reg.Dcn321.RegAzaliaF0CodecFunctionParameterPowerStates;
  Io.DtoSource := AmdGpu.Reg.Dcn321.RegDccgAudioDtoSource;
  Io.Dto0Phase := AmdGpu.Reg.Dcn321.RegDccgAudioDto0Phase;
  Io.Dto0Module := AmdGpu.Reg.Dcn321.RegDccgAudioDto0Module;
  Io.Dto1Phase := AmdGpu.Reg.Dcn321.RegDccgAudioDto1Phase;
  Io.Dto1Module := AmdGpu.Reg.Dcn321.RegDccgAudioDto1Module;
  Io.AuxEnable := AmdGpu.Reg.Dcn321.FieldDpAuxAuxControlAuxEn;
  Io.AuxReset := AmdGpu.Reg.Dcn321.FieldDpAuxAuxControlAuxReset;
  Io.AuxResetDone := AmdGpu.Reg.Dcn321.FieldDpAuxAuxControlAuxResetDone;
  Io.ArbAccessStatus := AmdGpu.Reg.Dcn321.FieldDpAuxAuxArbControlAuxRegRwCntlStatus;
  Io.ArbSoftwareRequest := AmdGpu.Reg.Dcn321.FieldDpAuxAuxArbControlAuxSwUseAuxRegReq;
  Io.ArbSoftwareDone := AmdGpu.Reg.Dcn321.FieldDpAuxAuxArbControlAuxSwDoneUsingAuxReg;
  Io.SwGo := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwControlAuxSwGo;
  Io.SwStartDelay := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwControlAuxSwStartDelay;
  Io.SwWriteBytes := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwControlAuxSwWrBytes;
  Io.SwDataRead := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwDataAuxSwDataRw;
  Io.SwDataByte := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwDataAuxSwData;
  Io.SwDataIndex := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwDataAuxSwIndex;
  Io.SwDataNoIncrement := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwDataAuxSwAutoincrementDisable;
  Io.StatusDone := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwStatusAuxSwDone;
  Io.StatusHotPlugGone := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwStatusAuxSwHpdDiscon;
  Io.StatusReplyBytes := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwStatusAuxSwReplyByteCount;
  Io.StatusTimeout := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwStatusAuxSwRxTimeout;
  Io.StatusTimeoutState := AmdGpu.Reg.Dcn321.FieldDpAuxAuxSwStatusAuxSwRxTimeoutState;
  Io.InterruptDoneAck := AmdGpu.Reg.Dcn321.FieldDpAuxAuxInterruptControlAuxSwDoneAck;
  Io.FrontEndSource := AmdGpu.Reg.Dcn321.FieldDigDigFeCntlDigSourceSelect;
  Io.BackEndFrontEnds := AmdGpu.Reg.Dcn321.FieldDigDigBeCntlDigFeSourceSelect;
  Io.BackEndHotPlug := AmdGpu.Reg.Dcn321.FieldDigDigBeCntlDigHpdSelect;
  Io.HotPlugSense := AmdGpu.Reg.Dcn321.FieldHpdDcHpdIntStatusDcHpdSense;
  Io.BackEndMode := AmdGpu.Reg.Dcn321.FieldDigDigBeCntlDigMode;
  Io.BackEndEnable := AmdGpu.Reg.Dcn321.FieldDigDigBeEnCntlDigEnable;
  Io.DtoSelectMask := $70;
  Io.AfmtPowerRoutines := False;
  Io.DpReferenceClockKhz := 716666;
  Io.DpReferenceClock := AmdDpReferenceFromDfs;
  Io.ClockPllRequest := $16E37;
  Io.ClockDpReferenceDivider := $16E6A;
  Io.DefaultVcoKhz := 4300000;
end;

{ dcn401_clk_mgr: 720000, then CLK01_CLK0_CLK2_DFS_CNTL over CLK01_CLK0_CLK_PLL_REQ. }
procedure Choose410Io(out Io: TAmdDisplayIoRegisters);
var
  Index: LongInt;
begin
  ZeroMemory(@Io, SizeOf(Io));
  Io.AuxCount := 4;
  Io.DigCount := 4;
  Io.AudioCount := 4;
  for Index := 0 to Io.AuxCount - 1 do
  begin
    Io.Aux[Index].Control := AmdGpu.Reg.Dcn410.RegDpAuxAuxControl[Index];
    Io.Aux[Index].ArbControl := AmdGpu.Reg.Dcn410.RegDpAuxAuxArbControl[Index];
    Io.Aux[Index].SwControl := AmdGpu.Reg.Dcn410.RegDpAuxAuxSwControl[Index];
    Io.Aux[Index].SwData := AmdGpu.Reg.Dcn410.RegDpAuxAuxSwData[Index];
    Io.Aux[Index].SwStatus := AmdGpu.Reg.Dcn410.RegDpAuxAuxSwStatus[Index];
    Io.Aux[Index].InterruptControl := AmdGpu.Reg.Dcn410.RegDpAuxAuxInterruptControl[Index];
  end;
  for Index := 0 to MaximumAmdAzaliaEndpoints - 1 do
  begin
    Io.Endpoints[Index].Index := AmdGpu.Reg.Dcn410.RegAzf0endpointAzaliaF0CodecEndpointIndex[Index];
    Io.Endpoints[Index].Data := AmdGpu.Reg.Dcn410.RegAzf0endpointAzaliaF0CodecEndpointData[Index];
  end;
  for Index := 0 to Io.DigCount - 1 do
  begin
    Io.Digs[Index].FrontEndControl := AmdGpu.Reg.Dcn410.RegDigDigFeCntl[Index];
    Io.Digs[Index].BackEndControl := AmdGpu.Reg.Dcn410.RegDigDigBeCntl[Index];
    Io.Digs[Index].BackEndModeControl := AmdGpu.Reg.Dcn410.RegDigDigBeClkCntl[Index];
    Io.Digs[Index].BackEndEnableControl := AmdGpu.Reg.Dcn410.RegDigDigBeEnCntl[Index];
    Io.Digs[Index].AfmtControl := AmdGpu.Reg.Dcn410.RegDigAfmtCntl[Index];
    Io.Digs[Index].DpSecControl := AmdGpu.Reg.Dcn410.RegDpDpSecCntl[Index];
    Io.Digs[Index].DpSecAudioN := AmdGpu.Reg.Dcn410.RegDpDpSecAudN[Index];
    Io.Digs[Index].DpSecTimestamp := AmdGpu.Reg.Dcn410.RegDpDpSecTimestamp[Index];
    Io.Digs[Index].AfmtAudioPacketControl := AmdGpu.Reg.Dcn410.RegAfmtAfmtAudioPacketControl[Index];
    Io.Digs[Index].AfmtAudioPacketControl2 := AmdGpu.Reg.Dcn410.RegAfmtAfmtAudioPacketControl2[Index];
    Io.Digs[Index].AfmtInfoframeControl0 := AmdGpu.Reg.Dcn410.RegAfmtAfmtInfoframeControl0[Index];
    Io.Digs[Index].Afmt60958Control0 := AmdGpu.Reg.Dcn410.RegAfmtAfmt609580[Index];
    Io.Digs[Index].AfmtAudioSourceControl := AmdGpu.Reg.Dcn410.RegAfmtAfmtAudioSrcControl[Index];
    Io.Digs[Index].AfmtMemoryPower := AmdGpu.Reg.Dcn410.RegAfmtAfmtMemPwr[Index];
    Io.Digs[Index].HotPlugStatus := AmdGpu.Reg.Dcn410.RegHpdDcHpdIntStatus[Index];
  end;
  Io.SupportedSizeRates := AmdGpu.Reg.Dcn410.RegAzaliaF0CodecFunctionParameterSupportedSizeRates;
  Io.StreamFormats := AmdGpu.Reg.Dcn410.RegAzaliaF0CodecFunctionParameterStreamFormats;
  Io.PowerStates := AmdGpu.Reg.Dcn410.RegAzaliaF0CodecFunctionParameterPowerStates;
  Io.DtoSource := AmdGpu.Reg.Dcn410.RegDccgAudioDtoSource;
  Io.Dto0Phase := AmdGpu.Reg.Dcn410.RegDccgAudioDto0Phase;
  Io.Dto0Module := AmdGpu.Reg.Dcn410.RegDccgAudioDto0Module;
  Io.Dto1Phase := AmdGpu.Reg.Dcn410.RegDccgAudioDto1Phase;
  Io.Dto1Module := AmdGpu.Reg.Dcn410.RegDccgAudioDto1Module;
  Io.AuxEnable := AmdGpu.Reg.Dcn410.FieldDpAuxAuxControlAuxEn;
  Io.AuxReset := AmdGpu.Reg.Dcn410.FieldDpAuxAuxControlAuxReset;
  Io.AuxResetDone := AmdGpu.Reg.Dcn410.FieldDpAuxAuxControlAuxResetDone;
  Io.ArbAccessStatus := AmdGpu.Reg.Dcn410.FieldDpAuxAuxArbControlAuxRegRwCntlStatus;
  Io.ArbSoftwareRequest := AmdGpu.Reg.Dcn410.FieldDpAuxAuxArbControlAuxSwUseAuxRegReq;
  Io.ArbSoftwareDone := AmdGpu.Reg.Dcn410.FieldDpAuxAuxArbControlAuxSwDoneUsingAuxReg;
  Io.SwGo := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwControlAuxSwGo;
  Io.SwStartDelay := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwControlAuxSwStartDelay;
  Io.SwWriteBytes := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwControlAuxSwWrBytes;
  Io.SwDataRead := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwDataAuxSwDataRw;
  Io.SwDataByte := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwDataAuxSwData;
  Io.SwDataIndex := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwDataAuxSwIndex;
  Io.SwDataNoIncrement := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwDataAuxSwAutoincrementDisable;
  Io.StatusDone := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwStatusAuxSwDone;
  Io.StatusHotPlugGone := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwStatusAuxSwHpdDiscon;
  Io.StatusReplyBytes := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwStatusAuxSwReplyByteCount;
  Io.StatusTimeout := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwStatusAuxSwRxTimeout;
  Io.StatusTimeoutState := AmdGpu.Reg.Dcn410.FieldDpAuxAuxSwStatusAuxSwRxTimeoutState;
  Io.InterruptDoneAck := AmdGpu.Reg.Dcn410.FieldDpAuxAuxInterruptControlAuxSwDoneAck;
  Io.FrontEndSource := AmdGpu.Reg.Dcn410.FieldDigDigFeCntlDigSourceSelect;
  Io.BackEndFrontEnds := AmdGpu.Reg.Dcn410.FieldDigDigBeCntlDigFeSourceSelect;
  Io.BackEndHotPlug := AmdGpu.Reg.Dcn410.FieldDigDigBeCntlDigHpdSelect;
  Io.HotPlugSense := AmdGpu.Reg.Dcn410.FieldHpdDcHpdIntStatusDcHpdSense;
  Io.BackEndMode := AmdGpu.Reg.Dcn410.FieldDigDigBeClkCntlDigBeMode;
  Io.BackEndEnable := AmdGpu.Reg.Dcn410.FieldDigDigBeEnCntlDigBeEnable;
  Io.BackEndClockEnable := AmdGpu.Reg.Dcn410.FieldDigDigBeClkCntlDigBeClkEn;
  Io.DtoSelectMask := $30;
  Io.AfmtPowerRoutines := False;
  Io.DpReferenceClockKhz := 720000;
  Io.DpReferenceClock := AmdDpReferenceFromDfs;
  Io.ClockPllRequest := $16E37;
  Io.ClockDpReferenceDivider := $16E6F;
  Io.DefaultVcoKhz := 4500000;
end;

function ChooseAmdDisplayIoRegisters(DcnVersion: LongWord; out Io: TAmdDisplayIoRegisters): Boolean;
var
  Base: LongWord;
begin
  Result := True;
  Base := AmdIpVersionBase(DcnVersion);
  if Base = AmdIpVersion(3, 0, 0) then
    Choose300Io(Io)
  else if Base = AmdIpVersion(3, 0, 2) then
    Choose302Io(Io)
  else if Base = AmdIpVersion(3, 0, 3) then
    Choose303Io(Io)
  else if Base = AmdIpVersion(3, 1, 4) then
    Choose314Io(Io)
  else if Base = AmdIpVersion(3, 2, 0) then
    Choose320Io(Io)
  else if Base = AmdIpVersion(3, 2, 1) then
    Choose321Io(Io)
  else if Base = AmdIpVersion(4, 0, 1) then
    Choose410Io(Io)
  else
  begin
    ZeroMemory(@Io, SizeOf(Io));
    Result := False;
  end;
end;

end.
