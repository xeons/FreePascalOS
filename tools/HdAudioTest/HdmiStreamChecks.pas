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
  An HDMI pin's stream prepared (Drivers.HdAudio.HdmiStream) on the
  modelled codec: the verbs to the pin and the converter compared with
  what Linux's generic_hdmi_pcm_prepare sends for stereo PCM (Intel's
  codec, AMD's with and without full channel remapping, a DisplayPort
  monitor's infoframe), and what an ELD lets a monitor take.
}
unit HdmiStreamChecks;

{$mode objfpc}{$H+}

interface

procedure TestHdmiStream;

implementation

uses
  SysUtils,
  Graphics.Eld,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.HdmiStream,
  HdAudioModel;

const
  Pin = $04;
  AmdPin = $03;
  Converter = $02;

procedure BuildHdmiCodec;
begin
  FillChar(Model, SizeOf(Model), 0);
  Model.VendorId := $8086281C;
  SetWidget(Converter, WidgetTypeOutput, 0, 0, []);
  SetWidget(Pin, WidgetTypePin, PinIsHdmi or PinIsDisplayPort, $18560010, [Converter]);
  SetWidget(AmdPin, WidgetTypePin, PinIsHdmi or PinIsDisplayPort, $18560010, [Converter]);
  Model.Widgets[Pin].Capabilities := Model.Widgets[Pin].Capabilities or WidgetHasOutputAmplifier;
  Model.Widgets[AmdPin].Capabilities := Model.Widgets[AmdPin].Capabilities or WidgetHasOutputAmplifier;
end;

function StreamOn(Node: LongWord; Kind: THdmiCodecKind; DisplayPort, Revision3: Boolean): THdmiPinStream;
begin
  Result.Pin := Node;
  Result.Converter := Converter;
  Result.DisplayPort := DisplayPort;
  Result.Kind := Kind;
  Result.AmdRevision3 := Revision3;
  Result.StreamTag := 1;
end;

procedure TestInfoframes;
var
  Frame: array[0..InfoframeBytes - 1] of Byte;
  Text: string;
  Index: Integer;
begin
  BuildAudioInfoframe(False, 2, 0, Frame);
  Text := '';
  for Index := 0 to High(Frame) do
    Text := Text + IntToHex(Frame[Index], 2);
  { 84h 01h 0Ah, the checksum making the nine bytes sum to 0, CC 1. }
  Check(Text = '84010A700100000000', 'HDMI stream: the HDMI infoframe (' + Text + ')');
  BuildAudioInfoframe(True, 2, 0, Frame);
  Text := '';
  for Index := 0 to High(Frame) do
    Text := Text + IntToHex(Frame[Index], 2);
  Check(Text = '841B44010000000000', 'HDMI stream: the DisplayPort infoframe (' + Text + ')');
end;

procedure TestIntelPrepare;
const
  InfoframeVerbs = '730=00 730=00 732=00 730=00 731=84 731=01 731=0A 731=70 731=01 731=00 731=00 731=00 ' +
    '731=00 730=00 732=C0';
begin
  BuildHdmiCodec;
  ClearLog;
  PrepareHdmiStream(Access, StreamOn(Pin, HdmiCodecIntel, False, False));
  Check(LoggedVerbsTo(Pin) = '003=B000 734=00 734=11 734=F2 734=F3 734=F4 734=F5 734=F6 734=F7 ' + InfoframeVerbs,
    'HDMI stream: Intel''s pin gets the amplifier, the stereo slots and the infoframe (' + LoggedVerbsTo(Pin) + ')');
  Check(LoggedVerbsTo(Converter) = '72D=01 73E=00 706=10 002=11',
    'HDMI stream: Intel''s converter gets two channels, the coding type, the stream (' +
    LoggedVerbsTo(Converter) + ')');
end;

procedure TestStandardDisplayPort;
begin
  BuildHdmiCodec;
  ClearLog;
  PrepareHdmiStream(Access, StreamOn(Pin, HdmiCodecStandard, True, False));
  Check(Pos('731=84 731=1B 731=44 731=01 731=00 731=00 731=00 731=00 731=00 730=00 732=C0 707=40',
    LoggedVerbsTo(Pin)) > 0, 'HDMI stream: a DisplayPort monitor''s infoframe, then the pin out (dyn_pin_out) (' +
    LoggedVerbsTo(Pin) + ')');
  Check(LoggedVerbsTo(Converter) = '72D=01 706=10 002=11', 'HDMI stream: no coding type off Intel');
end;

procedure TestAmdPrepare;
begin
  BuildHdmiCodec;
  ClearLog;
  PrepareHdmiStream(Access, StreamOn(AmdPin, HdmiCodecAmd, False, True));
  Check(LoggedVerbsTo(AmdPin) = '003=B000 777=01 785=11 778=00 786=00 779=00 787=00 77A=00 788=00 771=00',
    'HDMI stream: AMD (revision 3) slots through its multichannel verbs, the CA by 771h (' +
    LoggedVerbsTo(AmdPin) + ')');
  Check(LoggedVerbsTo(Converter) = '72D=01 770=B4 706=10 002=11',
    'HDMI stream: AMD''s converter ramp rate 180 (' + LoggedVerbsTo(Converter) + ')');
  BuildHdmiCodec;
  ClearLog;
  PrepareHdmiStream(Access, StreamOn(AmdPin, HdmiCodecAmd, False, False));
  Check(LoggedVerbsTo(AmdPin) = '003=B000 777=01 777=01 778=00 779=00 77A=00 771=00',
    'HDMI stream: AMD before revision 3 maps channel pairs (' + LoggedVerbsTo(AmdPin) + ')');
  Check(LoggedVerbsTo(Converter) = '72D=01 706=10 002=11', 'HDMI stream: no ramp rate before revision 3');
  BuildHdmiCodec;
  ClearLog;
  InitializeAmdHdmiPin(Access, AmdPin, True);
  Check(LoggedVerbsTo(AmdPin) = '772=00 789=01', 'HDMI stream: AMD''s pins get no downmix and the single mode');
  Check(IsAmdRevision3($00100700) and not IsAmdRevision3($00100200), 'HDMI stream: AMD''s revision 3');
end;

procedure TestMonitorPcm;
var
  Eld: TEld;
  Pcm: TMonitorPcm;
begin
  FillChar(Eld, SizeOf(Eld), 0);
  MonitorPcmOf(Eld, Pcm);
  Check(MonitorTakes(Pcm, 48000, 2, 16) and MonitorTakes(Pcm, 32000, 2, 16) and
    not MonitorTakes(Pcm, 96000, 2, 16) and not MonitorTakes(Pcm, 48000, 2, 24) and
    not MonitorTakes(Pcm, 48000, 6, 16), 'HDMI stream: without an ELD, 32-48 kHz 16-bit stereo only');
  Eld.Length := 40;
  Eld.Bytes[EldEdidVersionAndNameLengthOffset] := 4;
  Eld.Bytes[EldSadCountAndConnectionOffset] := 2 shl 4;
  Eld.Bytes[EldMonitorNameOffset + 4] := (1 shl 3) or 7;
  Eld.Bytes[EldMonitorNameOffset + 5] := $7F;
  Eld.Bytes[EldMonitorNameOffset + 6] := $07;
  Eld.Bytes[EldMonitorNameOffset + 7] := (2 shl 3) or 5;
  Eld.Bytes[EldMonitorNameOffset + 8] := $07;
  Eld.Bytes[EldMonitorNameOffset + 9] := $50;
  MonitorPcmOf(Eld, Pcm);
  Check((Pcm.MaximumChannels = 8) and (Pcm.Rates = $7F) and (Pcm.SampleSizes = 7) and
    MonitorTakes(Pcm, 192000, 8, 24), 'HDMI stream: an eight-channel PCM descriptor (AC-3''s not counted)');
end;

procedure TestHdmiStream;
begin
  TestInfoframes;
  TestIntelPrepare;
  TestStandardDisplayPort;
  TestAmdPrepare;
  TestMonitorPcm;
end;

end.
