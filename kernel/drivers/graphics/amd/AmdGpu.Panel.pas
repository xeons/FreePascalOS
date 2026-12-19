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
  The sinks behind the display's AUX engines (docs/architecture/
  amd-laptop-graphics.md, "Phoenix (RDNA3 integrated)"): each engine is asked for
  the DPCD's receiver capabilities; one that answers has a sink (the
  eDP panel, a DisplayPort monitor on a USB-C port in DP alt mode the
  firmware set up), whose EDID is read over I2C over AUX. A sink whose
  EDP_CONFIGURATION_CAP is set is the panel; its eDP registers say
  whether the backlight can be set through the DPCD (eDP 1.4), which
  SetAmdPanelBrightness does. An engine with nothing behind it times
  out within milliseconds. Everything is logged.
}
unit AmdGpu.Panel;

{$mode objfpc}
{$pointermath on}

interface

uses
  AmdGpu.Device;

{ Asks every AUX engine; fills Gpu^.Sinks and Gpu^.PanelSink. }
procedure FindAmdSinks(Gpu: PAmdGpu);

{ The panel's backlight, Level 0..65535: through the DPCD when the
  panel takes it so, else through DMCUB's ABM (the PWM pin) when the
  firmware left DMCUB running; False if neither can. }
function SetAmdPanelBrightness(Gpu: PAmdGpu; Level: Word): Boolean;

implementation

uses
  Runtime.Memory,
  Debug.Output,
  Drivers.Edid,
  AmdGpu.Log,
  AmdGpu.DpMessages,
  AmdGpu.DisplayAux,
  AmdGpu.Dmcub;

procedure LogSink(Gpu: PAmdGpu; const Sink: TAmdSink);
var
  Caps: TDpSinkCaps;
  Backlight: TEdpBacklightCaps;
  Size: TEdidSize;
begin
  ParseDpSinkCaps(@Sink.Caps[0], Caps);
  AmdLogBegin(Gpu);
  DebugWrite('AUX ');
  DebugWriteDecimal(Sink.AuxEngine);
  if Caps.IsEdp then
    DebugWrite(': an eDP panel, DPCD ')
  else
    DebugWrite(': a DisplayPort sink, DPCD ');
  DebugWriteDecimal(Caps.MajorRevision);
  DebugWrite('.');
  DebugWriteDecimal(Caps.MinorRevision);
  DebugWrite(', up to ');
  DebugWriteDecimal(Caps.MaximumLanes);
  DebugWrite(' lanes at ');
  if Caps.MaximumLinkRate = 0 then
    DebugWrite('the rates it lists (eDP 1.4)')
  else
  begin
    DebugWriteDecimal(DpLinkRateMegabits(Caps.MaximumLinkRate) div 100);
    DebugWrite('.');
    DebugWriteDecimal(DpLinkRateMegabits(Caps.MaximumLinkRate) mod 100);
    DebugWrite(' Gb/s');
  end;
  if Sink.HasEdid and ParseEdid(@Sink.Edid[0], Size) then
  begin
    DebugWrite(', EDID: ');
    DebugWriteDecimal(Size.PreferredWidth);
    DebugWrite('x');
    DebugWriteDecimal(Size.PreferredHeight);
    DebugWrite(', ');
    DebugWriteDecimal(Size.WidthMillimetres);
    DebugWrite('x');
    DebugWriteDecimal(Size.HeightMillimetres);
    DebugWrite(' mm');
  end
  else
    DebugWrite(', no EDID');
  if Caps.IsEdp then
  begin
    ParseEdpBacklightCaps(@Sink.EdpCaps[0], Backlight);
    DebugWrite('; eDP revision ');
    DebugWriteDecimal(Backlight.EdpRevision);
    if Backlight.AuxBrightness then
      DebugWrite(', backlight set through the DPCD')
    else if Backlight.PwmPin then
      DebugWrite(', backlight through the PWM pin (DMCUB''s ABM)')
    else
      DebugWrite(', backlight not controllable through the DPCD');
  end;
  DebugWriteLine('');
  AmdLogEnd;
end;

procedure FindAmdSinks(Gpu: PAmdGpu);
var
  Engine: LongInt;
  Sink: ^TAmdSink;
begin
  Gpu^.SinkCount := 0;
  Gpu^.PanelSink := -1;
  if AmdAuxEngineCount(Gpu) = 0 then
  begin
    AmdLog(Gpu, 'display: no AUX engine the driver knows on this DCN; sinks not looked for');
    Exit;
  end;
  for Engine := 0 to AmdAuxEngineCount(Gpu) - 1 do
  begin
    if Gpu^.SinkCount >= MaximumAmdSinks then
      Break;
    Sink := @Gpu^.Sinks[Gpu^.SinkCount];
    ZeroMemory(Sink, SizeOf(Sink^));
    Sink^.AuxEngine := Engine;
    if not ReadAmdDpcd(Gpu, Engine, DpcdRevision, @Sink^.Caps[0], DpcdReceiverCapsBytes) or (Sink^.Caps[0] = 0) then
      Continue;
    Sink^.IsEdp := Sink^.Caps[DpcdEdpConfigurationCap] <> 0;
    if Sink^.IsEdp then
      ReadAmdDpcd(Gpu, Engine, DpcdEdpRevision, @Sink^.EdpCaps[0], Length(Sink^.EdpCaps));
    Sink^.HasEdid := ReadAmdEdidOverAux(Gpu, Engine, 0, @Sink^.Edid[0]);
    LogSink(Gpu, Sink^);
    if Sink^.IsEdp and (Gpu^.PanelSink < 0) then
      Gpu^.PanelSink := Gpu^.SinkCount;
    Inc(Gpu^.SinkCount);
  end;
  if Gpu^.SinkCount = 0 then
    AmdLog(Gpu, 'display: no AUX engine answered (no DisplayPort or eDP sink, or the firmware left the pads ' +
      'in another mode)');
end;

function SetAmdPanelBrightness(Gpu: PAmdGpu; Level: Word): Boolean;
var
  Sink: ^TAmdSink;
  Backlight: TEdpBacklightCaps;
  Mode: Byte;
  Bytes: array[0..1] of Byte;
begin
  Result := False;
  if Gpu^.PanelSink < 0 then
    Exit;
  Sink := @Gpu^.Sinks[Gpu^.PanelSink];
  ParseEdpBacklightCaps(@Sink^.EdpCaps[0], Backlight);
  if not Backlight.AuxBrightness then
    Exit(OpenAmdDmcub(Gpu) and SetAmdDmcubBacklight(Gpu, Level, 0));
  { Brightness from the DPCD rather than the PWM pin, then the level. }
  if not ReadAmdDpcd(Gpu, Sink^.AuxEngine, DpcdEdpBacklightModeSet, @Mode, 1) then
    Exit;
  if (Mode and EdpBacklightControlModeMask) <> EdpBacklightControlModeDpcd then
  begin
    Mode := (Mode and not EdpBacklightControlModeMask) or EdpBacklightControlModeDpcd;
    if not WriteAmdDpcd(Gpu, Sink^.AuxEngine, DpcdEdpBacklightModeSet, @Mode, 1) then
      Exit;
  end;
  EdpBrightnessBytes(Backlight, Level, Bytes[0], Bytes[1]);
  if Backlight.TwoBytes then
    Result := WriteAmdDpcd(Gpu, Sink^.AuxEngine, DpcdEdpBacklightBrightnessMsb, @Bytes[0], 2)
  else
    Result := WriteAmdDpcd(Gpu, Sink^.AuxEngine, DpcdEdpBacklightBrightnessMsb, @Bytes[0], 1);
end;

end.
