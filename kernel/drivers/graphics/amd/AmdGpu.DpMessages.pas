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
  DisplayPort AUX messages and the sink's capabilities, as the AMD
  driver's AUX engine (AmdGpu.DisplayAux) sends and reads them
  (docs/architecture/amd-laptop-graphics.md, "Phoenix (RDNA3 integrated)"): a
  request is a 4-bit command and a 20-bit address in three bytes, then
  the length less one when there is data, then the data of a write; a
  reply's first byte carries the native (bits 5:4) and I2C (bits 7:6)
  reply codes in its high nibble. The receiver capabilities are the
  DPCD's first 16 bytes and the eDP registers at 700h (eDP 1.4: the
  backlight's DPCD control). Pure, for the host tests.

  The layouts are the DisplayPort and eDP standards', as Linux's
  include/drm/display/drm_dp.h names them.
}
unit AmdGpu.DpMessages;

{$mode objfpc}

interface

const
  { Request commands (the high nibble of the first byte). }
  DpAuxI2cWrite = $0;
  DpAuxI2cRead = $1;
  DpAuxI2cMiddleOfTransaction = $4;
  DpAuxNativeWrite = $8;
  DpAuxNativeRead = $9;
  { At most 16 data bytes a transaction. }
  DpAuxMaximumData = 16;
  DpAuxMaximumMessage = 4 + DpAuxMaximumData;
  { The reply code (first byte shr 4). }
  DpReplyAck = 0;
  DpReplyNativeNack = 1;
  DpReplyNativeDefer = 2;
  DpReplyI2cNack = 4;
  DpReplyI2cDefer = 8;
  { EDID's I2C address. }
  DpEdidAddress = $50;

  { DPCD addresses. }
  DpcdRevision = $000;
  DpcdMaximumLinkRate = $001;
  DpcdMaximumLaneCount = $002;
  DpcdEdpConfigurationCap = $00D;
  DpcdReceiverCapsBytes = 16;
  DpcdSupportedLinkRates = $010;
  DpcdPsrSupport = $070;
  DpcdSinkCount = $200;
  DpcdLaneStatus01 = $202;
  DpcdSetPower = $600;
  DpcdEdpRevision = $700;
  DpcdEdpGeneralCap1 = $701;
  DpcdEdpBacklightAdjustmentCap = $702;
  DpcdEdpGeneralCap2 = $703;
  DpcdEdpDisplayControl = $720;
  DpcdEdpBacklightModeSet = $721;
  DpcdEdpBacklightBrightnessMsb = $722;
  DpcdEdpBacklightBrightnessLsb = $723;

  { EDP_GENERAL_CAP_1 }
  EdpTconBacklightAdjustmentCapable = $01;
  EdpBacklightPinEnableCapable = $02;
  EdpBacklightAuxEnableCapable = $04;
  { EDP_BACKLIGHT_ADJUSTMENT_CAP }
  EdpBacklightBrightnessPwmPinCapable = $01;
  EdpBacklightBrightnessAuxSetCapable = $02;
  EdpBacklightBrightnessByteCount = $04;
  { EDP_DISPLAY_CONTROL_REGISTER }
  EdpBacklightEnable = $01;
  { EDP_BACKLIGHT_MODE_SET_REGISTER: brightness through the DPCD. }
  EdpBacklightControlModeDpcd = $02;
  EdpBacklightControlModeMask = $03;

type
  TDpMessage = record
    Bytes: array[0..DpAuxMaximumMessage - 1] of Byte;
    Count: LongWord;
  end;

  { What the DPCD says of the sink. }
  TDpSinkCaps = record
    MajorRevision: Byte;
    MinorRevision: Byte;
    { Link rate in units of 0.27 Gb/s (6 RBR, 10 HBR, 20 HBR2, 30 HBR3);
      0 for an eDP 1.4 panel that lists its rates at 010h instead. }
    MaximumLinkRate: Byte;
    MaximumLanes: Byte;
    EnhancedFraming: Boolean;
    { EDP_CONFIGURATION_CAP is not zero: an eDP panel. }
    IsEdp: Boolean;
  end;

  { An eDP panel's backlight through the DPCD (eDP 1.4, 720h-723h). }
  TEdpBacklightCaps = record
    EdpRevision: Byte;
    AuxEnable: Boolean;
    AuxBrightness: Boolean;
    { Brightness is two bytes (MSB, LSB) rather than one. }
    TwoBytes: Boolean;
    PwmPin: Boolean;
  end;

{ A request: Command (DpAux*), its 20-bit Address and Count bytes of
  Data (a write's), or Count to read. False if Count is over 16. }
function MakeDpRequest(Command: Byte; Address: LongWord; Data: PByte; Count: LongWord; IsRead: Boolean;
  out Message: TDpMessage): Boolean;
{ The reply code of a reply's first byte. }
function DpReplyCode(FirstByte: Byte): Byte;
{ Whether a reply code asks to send again (native or I2C defer). }
function DpReplyIsDefer(Code: Byte): Boolean;

{ The first 16 DPCD bytes. }
procedure ParseDpSinkCaps(Caps: PByte; out Sink: TDpSinkCaps);
{ The eDP registers 700h to 703h. }
procedure ParseEdpBacklightCaps(Registers: PByte; out Backlight: TEdpBacklightCaps);
{ A link rate code in units of 10 Mb/s per lane (270 = 2.7 Gb/s). }
function DpLinkRateMegabits(Code: Byte): LongWord;
{ The brightness (0..65535) as the panel takes it: one or two bytes. }
procedure EdpBrightnessBytes(const Backlight: TEdpBacklightCaps; Level: Word; out MostSignificant,
  LeastSignificant: Byte);

implementation

function MakeDpRequest(Command: Byte; Address: LongWord; Data: PByte; Count: LongWord; IsRead: Boolean;
  out Message: TDpMessage): Boolean;
var
  Index: LongWord;
begin
  for Index := 0 to High(Message.Bytes) do
    Message.Bytes[Index] := 0;
  Message.Count := 0;
  if Count > DpAuxMaximumData then
    Exit(False);
  Message.Bytes[0] := Byte((Command shl 4) or ((Address shr 16) and $F));
  Message.Bytes[1] := Byte((Address shr 8) and $FF);
  Message.Bytes[2] := Byte(Address and $FF);
  Message.Count := 3;
  if Count > 0 then
  begin
    Message.Bytes[3] := Byte(Count - 1);
    Message.Count := 4;
    if not IsRead then
    begin
      for Index := 0 to Count - 1 do
        Message.Bytes[4 + Index] := Data[Index];
      Inc(Message.Count, Count);
    end;
  end;
  Result := True;
end;

function DpReplyCode(FirstByte: Byte): Byte;
begin
  Result := FirstByte shr 4;
end;

function DpReplyIsDefer(Code: Byte): Boolean;
begin
  Result := (Code = DpReplyNativeDefer) or (Code = DpReplyI2cDefer);
end;

procedure ParseDpSinkCaps(Caps: PByte; out Sink: TDpSinkCaps);
begin
  Sink.MajorRevision := Caps[DpcdRevision] shr 4;
  Sink.MinorRevision := Caps[DpcdRevision] and $F;
  Sink.MaximumLinkRate := Caps[DpcdMaximumLinkRate];
  Sink.MaximumLanes := Caps[DpcdMaximumLaneCount] and $1F;
  Sink.EnhancedFraming := (Caps[DpcdMaximumLaneCount] and $80) <> 0;
  Sink.IsEdp := Caps[DpcdEdpConfigurationCap] <> 0;
end;

procedure ParseEdpBacklightCaps(Registers: PByte; out Backlight: TEdpBacklightCaps);
begin
  Backlight.EdpRevision := Registers[0];
  Backlight.AuxEnable := ((Registers[1] and EdpTconBacklightAdjustmentCapable) <> 0) and
    ((Registers[1] and EdpBacklightAuxEnableCapable) <> 0);
  Backlight.AuxBrightness := ((Registers[1] and EdpTconBacklightAdjustmentCapable) <> 0) and
    ((Registers[2] and EdpBacklightBrightnessAuxSetCapable) <> 0);
  Backlight.TwoBytes := (Registers[2] and EdpBacklightBrightnessByteCount) <> 0;
  Backlight.PwmPin := (Registers[2] and EdpBacklightBrightnessPwmPinCapable) <> 0;
end;

function DpLinkRateMegabits(Code: Byte): LongWord;
begin
  Result := LongWord(Code) * 27;
end;

procedure EdpBrightnessBytes(const Backlight: TEdpBacklightCaps; Level: Word; out MostSignificant,
  LeastSignificant: Byte);
begin
  if Backlight.TwoBytes then
  begin
    MostSignificant := Byte(Level shr 8);
    LeastSignificant := Byte(Level and $FF);
  end
  else
  begin
    MostSignificant := Byte(Level shr 8);
    LeastSignificant := 0;
  end;
end;

end.
