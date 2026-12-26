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
  DMCUB's commands as the inbox ring takes them (AmdGpu.Dmcub): 64
  bytes, a 4-byte header (type, sub-type, flags, payload length) and
  the payload, little-endian. Pure, for the host tests.

  The layouts are those of Linux's drivers/gpu/drm/amd/display/dmub/
  inc/dmub_cmd.h (dmub_cmd_header, dmub_cmd_abm_set_backlight_data) and
  dc/dce/dmub_abm_lcd.c (dmub_abm_set_backlight_level), which carry
  this notice:

  Copyright 2019 Advanced Micro Devices, Inc.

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
unit AmdGpu.DmcubCommands;

{$mode objfpc}

interface

const
  DmcubCommandBytes = 64;
  { dmub_cmd.h }
  DmcubCommandAbm = 66;
  DmcubAbmSetBacklight = 2;
  DmcubAbmControlVersion1 = 1;
  { dmub_cmd_abm_set_backlight_data: frame_ramp, backlight_user_level,
    version, panel_mask, aux_inst, pad, backlight_control_type,
    min_luminance, max_luminance, min_backlight_pwm, max_backlight_pwm. }
  AbmSetBacklightPayloadBytes = 32;
  { DMUB_CMD__VBIOS, DMUB_CMD__VBIOS_TRANSMITTER_QUERY_DP_ALT and
    dmub_rb_cmd_transmitter_query_dp_alt_data: phy_id, is_usb,
    is_dp_alt_disable, is_dp4. }
  DmcubCommandVbios = 128;
  DmcubVbiosTransmitterQueryDpAlt = 26;
  QueryDpAltPayloadBytes = 4;
  DmcubHeaderReturnStatus = $10000;

type
  TDmcubCommand = array[0..DmcubCommandBytes - 1] of Byte;

procedure MakeDmcubHeader(out Command: TDmcubCommand; CommandType, SubType, PayloadBytes: Byte);
{ ABM's backlight: Level 0..65535 of the PWM's range, panel Panel. }
procedure MakeDmcubBacklightCommand(out Command: TDmcubCommand; Level: Word; Panel: LongWord);
{ query_dp_alt_from_dmub's command for PHY PhyId (UNIPHY A = 0). }
procedure MakeDmcubQueryDpAltCommand(out Command: TDmcubCommand; PhyId: Byte);
{ The reply DMCUB wrote over the command. }
procedure ReadDmcubQueryDpAltReply(constref Command: TDmcubCommand; out IsUsb, IsDpAltDisable, IsDp4: Boolean);

implementation

procedure MakeDmcubHeader(out Command: TDmcubCommand; CommandType, SubType, PayloadBytes: Byte);
var
  Index: LongInt;
begin
  for Index := 0 to High(Command) do
    Command[Index] := 0;
  { type : 8, sub_type : 8, ret_status, multi_cmd_pending, is_reg_based,
    reserved : 5, payload_bytes : 6, reserved : 2. }
  Command[0] := CommandType;
  Command[1] := SubType;
  Command[2] := 0;
  Command[3] := PayloadBytes and $3F;
end;

procedure PutLongWord(var Command: TDmcubCommand; Offset: LongInt; Value: LongWord);
begin
  Command[Offset] := Byte(Value);
  Command[Offset + 1] := Byte(Value shr 8);
  Command[Offset + 2] := Byte(Value shr 16);
  Command[Offset + 3] := Byte(Value shr 24);
end;

procedure MakeDmcubBacklightCommand(out Command: TDmcubCommand; Level: Word; Panel: LongWord);
const
  Payload = 4;
begin
  MakeDmcubHeader(Command, DmcubCommandAbm, DmcubAbmSetBacklight, AbmSetBacklightPayloadBytes);
  { No frame ramp (amdgpu_dm gives none either); the level as DC's
    backlight_pwm_u16_16, 0FFFFh being the PWM's whole range. }
  PutLongWord(Command, Payload, 0);
  PutLongWord(Command, Payload + 4, Level);
  Command[Payload + 8] := DmcubAbmControlVersion1;
  Command[Payload + 9] := Byte(1 shl (Panel and 7));
end;

procedure MakeDmcubQueryDpAltCommand(out Command: TDmcubCommand; PhyId: Byte);
begin
  MakeDmcubHeader(Command, DmcubCommandVbios, DmcubVbiosTransmitterQueryDpAlt, QueryDpAltPayloadBytes);
  Command[4] := PhyId;
end;

procedure ReadDmcubQueryDpAltReply(constref Command: TDmcubCommand; out IsUsb, IsDpAltDisable, IsDp4: Boolean);
begin
  IsUsb := Command[5] <> 0;
  IsDpAltDisable := Command[6] <> 0;
  IsDp4 := Command[7] <> 0;
end;

end.
