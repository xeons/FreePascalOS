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
  AmdGpu.DpMessages: AUX requests as the engine sends them (a DPCD
  read, a write with its data, an I2C address-only stop), reply codes,
  the receiver capabilities of an eDP 1.4 panel and of a DisplayPort
  monitor, and an eDP panel's backlight capabilities; DMCUB's ABM
  backlight command (AmdGpu.DmcubCommands).
}
unit DisplayPortTests;

{$mode objfpc}

interface

procedure RunDisplayPortTests;

implementation

uses
  AmdTestSupport,
  AmdGpu.DpMessages,
  AmdGpu.DmcubCommands;

procedure TestRequests;
var
  Message: TDpMessage;
  Data: array[0..1] of Byte;
begin
  Check(MakeDpRequest(DpAuxNativeRead, $00000, nil, 16, True, Message), 'DPCD read of 16 bytes');
  CheckNumber(Message.Count, 4, 'a read is 4 bytes');
  CheckNumber(Message.Bytes[0], $90, 'native read command');
  CheckNumber(Message.Bytes[3], 15, 'length less one');
  Data[0] := $12;
  Data[1] := $34;
  Check(MakeDpRequest(DpAuxNativeWrite, $00722, @Data[0], 2, False, Message), 'DPCD write of the brightness');
  CheckNumber(Message.Count, 6, 'a write carries its data');
  CheckNumber(Message.Bytes[0], $80, 'native write command');
  CheckNumber(Message.Bytes[1], $07, 'address middle byte');
  CheckNumber(Message.Bytes[2], $22, 'address low byte');
  CheckNumber(Message.Bytes[5], $34, 'the data''s last byte');
  Check(MakeDpRequest(DpAuxNativeRead, $F0001, nil, 1, True, Message) and (Message.Bytes[0] = $9F),
    'the address''s top four bits in the first byte');
  Check(MakeDpRequest(DpAuxI2cRead, DpEdidAddress, nil, 0, True, Message) and (Message.Count = 3),
    'an address-only I2C stop has no length byte');
  Check(not MakeDpRequest(DpAuxNativeRead, 0, nil, 17, True, Message), 'more than 16 bytes refused');
  CheckNumber(DpReplyCode($00), DpReplyAck, 'ACK');
  CheckNumber(DpReplyCode($20), DpReplyNativeDefer, 'native DEFER');
  Check(DpReplyIsDefer(DpReplyCode($80)), 'I2C DEFER is sent again');
  Check(not DpReplyIsDefer(DpReplyCode($10)), 'a NACK is not');
end;

procedure TestCaps;
const
  { An eDP 1.4b panel: DPCD 1.4, rates listed at 010h (max rate 0), 4
    lanes with enhanced framing, EDP_CONFIGURATION_CAP 0Bh. }
  Panel: array[0..15] of Byte = ($14, $00, $84, $01, $00, $00, $00, $00, $00, $00, $00, $00, $00, $0B, $00, $00);
  { A DisplayPort 1.2 monitor: HBR2, 4 lanes. }
  Monitor: array[0..15] of Byte = ($12, $14, $84, $01, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00);
  { eDP 1.4b (revision 4), TCON adjustment, AUX enable, brightness by
    AUX in two bytes. }
  PanelEdp: array[0..3] of Byte = ($04, $07, $06, $00);
  PwmPanel: array[0..3] of Byte = ($03, $00, $01, $00);
var
  Sink: TDpSinkCaps;
  Backlight: TEdpBacklightCaps;
  Most, Least: Byte;
begin
  ParseDpSinkCaps(@Panel[0], Sink);
  Check(Sink.IsEdp, 'the panel is eDP');
  CheckNumber(Sink.MajorRevision, 1, 'DPCD major');
  CheckNumber(Sink.MinorRevision, 4, 'DPCD minor');
  CheckNumber(Sink.MaximumLanes, 4, 'four lanes');
  Check(Sink.EnhancedFraming, 'enhanced framing');
  CheckNumber(Sink.MaximumLinkRate, 0, 'eDP 1.4 lists its rates instead');
  ParseDpSinkCaps(@Monitor[0], Sink);
  Check(not Sink.IsEdp, 'the monitor is not eDP');
  CheckNumber(DpLinkRateMegabits(Sink.MaximumLinkRate), 540, 'HBR2 is 5.4 Gb/s a lane');
  ParseEdpBacklightCaps(@PanelEdp[0], Backlight);
  Check(Backlight.AuxBrightness and Backlight.AuxEnable and Backlight.TwoBytes, 'brightness through the DPCD');
  EdpBrightnessBytes(Backlight, $ABCD, Most, Least);
  Check((Most = $AB) and (Least = $CD), 'two brightness bytes');
  ParseEdpBacklightCaps(@PwmPanel[0], Backlight);
  Check(not Backlight.AuxBrightness and Backlight.PwmPin, 'a PWM panel''s backlight is not the DPCD''s');
  EdpBrightnessBytes(Backlight, $ABCD, Most, Least);
  CheckNumber(Most, $AB, 'one byte: the level''s high byte');
end;

procedure TestDmcubCommands;
var
  Command: TDmcubCommand;
begin
  MakeDmcubBacklightCommand(Command, $8000, 1);
  CheckNumber(Command[0], 66, 'DMUB_CMD__ABM');
  CheckNumber(Command[1], 2, 'DMUB_CMD__ABM_SET_BACKLIGHT');
  CheckNumber(Command[3], 32, 'the payload is dmub_cmd_abm_set_backlight_data');
  CheckNumber(Command[4] or Command[5] or Command[6] or Command[7], 0, 'no frame ramp');
  CheckNumber(Command[8] or (Command[9] shl 8), $8000, 'the level, little-endian');
  CheckNumber(Command[12], 1, 'control version 1');
  CheckNumber(Command[13], 2, 'panel 1''s mask');
  CheckNumber(Command[63], 0, 'the rest zero');
end;

procedure RunDisplayPortTests;
begin
  TestRequests;
  TestCaps;
  TestDmcubCommands;
end;

end.
