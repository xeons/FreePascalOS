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
  The HD Audio codec drivers' logic without the hardware (make
  hda-codec-test): a modelled Realtek ALC295 as on the Framework Laptop
  16 (its widgets, pin configurations and pin sense answer the verbs
  the drivers send) and an ALC1220 as on an MSI board. Checked: the
  codec's identity and name, Linux's fix-ups (the Framework microphone
  pin, the MSI coefficient), the output and input path search, jacks
  and their presence; the HDMI codecs' models and Intel's pin to port
  maps; ELD from a monitor's EDID (Graphics.Eld).
}
program HdAudioTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Io.SubFunctionMatching,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs,
  Drivers.HdAudio.Jacks,
  Drivers.HdAudio.CodecIds,
  Drivers.HdAudio.Fixups,
  Drivers.HdAudio.HdmiPorts,
  Graphics.Eld;

var
  Checks: Integer = 0;
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('HD AUDIO TEST: failed: ', What);
  end;
end;

{ --- The modelled codec --------------------------------------------------------------- }

const
  FunctionGroupNode = 1;
  FirstWidget = 2;
  LastWidget = $21;

type
  TModelWidget = record
    Capabilities: LongWord;
    PinCapabilities: LongWord;
    Configuration: LongWord;
    Connections: array[0..3] of Byte;
    ConnectionCount: LongWord;
    Sense: LongWord;
    { What the driver set. }
    PinControl: LongWord;
    Stream: LongWord;
    Format: LongWord;
    Selected: LongWord;
  end;

  TModelCodec = record
    VendorId: LongWord;
    Subsystem: LongWord;
    Widgets: array[0..LastWidget] of TModelWidget;
    Coefficients: array[0..15] of Word;
    CoefficientIndex: LongWord;
    GpioData: LongWord;
    Commands: Integer;
  end;

var
  Model: TModelCodec;

function WidgetCapability(WidgetType: LongWord; Digital: Boolean): LongWord;
begin
  Result := WidgetType shl 20;
  if Digital then
    Result := Result or WidgetIsDigital;
end;

procedure SetWidget(Node, WidgetType, PinCaps, Configuration: LongWord; const Connections: array of Byte);
var
  Index: Integer;
begin
  FillChar(Model.Widgets[Node], SizeOf(TModelWidget), 0);
  Model.Widgets[Node].Capabilities := WidgetCapability(WidgetType, False);
  Model.Widgets[Node].PinCapabilities := PinCaps;
  Model.Widgets[Node].Configuration := Configuration;
  for Index := 0 to High(Connections) do
    Model.Widgets[Node].Connections[Index] := Connections[Index];
  Model.Widgets[Node].ConnectionCount := Length(Connections);
end;

function Parameter(Node, Which: LongWord): LongWord;
begin
  Result := 0;
  if Node = 0 then
    case Which of
      ParameterVendorId: Result := Model.VendorId;
      ParameterRevisionId: Result := $100002;
      ParameterNodeCount: Result := (FunctionGroupNode shl 16) or 1;
    end
  else if Node = FunctionGroupNode then
    case Which of
      ParameterFunctionType: Result := FunctionTypeAudio;
      ParameterNodeCount: Result := (FirstWidget shl 16) or (LastWidget - FirstWidget + 1);
      ParameterPcmRates: Result := $E0560;
      ParameterOutputAmplifier: Result := $80057F57;
    end
  else if Node <= LastWidget then
    case Which of
      ParameterWidgetCapabilities: Result := Model.Widgets[Node].Capabilities;
      ParameterPinCapabilities: Result := Model.Widgets[Node].PinCapabilities;
      ParameterConnectionListLength: Result := Model.Widgets[Node].ConnectionCount;
    end;
end;

function Answer(Context: Pointer; Command: LongWord; out Response: LongWord): Boolean;
var
  Node: LongWord;
  Verb: LongWord;
  Payload: LongWord;
  Short: LongWord;
  Index: Integer;
begin
  Inc(Model.Commands);
  Response := 0;
  Result := True;
  Node := (Command shr 20) and $FF;
  Short := (Command shr 16) and $F;
  { Four-bit verbs: 2 (format), 3 (amplifier), 4, 5, C (coefficients). }
  if Short in [VerbSetFormat, VerbSetAmplifier, VerbSetProcessingCoefficient, VerbSetCoefficientIndex,
     VerbGetProcessingCoefficient] then
  begin
    Payload := Command and $FFFF;
    case Short of
      VerbSetFormat: if Node <= LastWidget then Model.Widgets[Node].Format := Payload;
      VerbSetCoefficientIndex: if Node = RealtekVendorNode then Model.CoefficientIndex := Payload and $F;
      VerbGetProcessingCoefficient: if Node = RealtekVendorNode then
        Response := Model.Coefficients[Model.CoefficientIndex];
      VerbSetProcessingCoefficient: if Node = RealtekVendorNode then
        Model.Coefficients[Model.CoefficientIndex] := Word(Payload);
    end;
    Exit;
  end;
  Verb := (Command shr 8) and $FFF;
  Payload := Command and $FF;
  case Verb of
    VerbGetParameter: Response := Parameter(Node, Payload);
    VerbGetConfiguration: if Node <= LastWidget then Response := Model.Widgets[Node].Configuration;
    VerbGetSubsystemId: if Node = FunctionGroupNode then Response := Model.Subsystem;
    VerbGetPinSense: if Node <= LastWidget then Response := Model.Widgets[Node].Sense;
    VerbGetConnectionList:
      if Node <= LastWidget then
        for Index := 0 to 3 do
          if Payload + LongWord(Index) < Model.Widgets[Node].ConnectionCount then
            Response := Response or (LongWord(Model.Widgets[Node].Connections[Payload + LongWord(Index)]) shl
              (8 * Index));
    VerbSetPinControl: if Node <= LastWidget then Model.Widgets[Node].PinControl := Payload;
    VerbSetStream: if Node <= LastWidget then Model.Widgets[Node].Stream := Payload;
    VerbSetConnectionSelect: if Node <= LastWidget then Model.Widgets[Node].Selected := Payload;
    VerbSetGpioData: if Node = FunctionGroupNode then Model.GpioData := Payload;
  end;
end;

const
  PinSpeaker = $14;
  PinMicrophoneJack = $19;
  PinHeadphone = $21;
  PinInternalMicrophone = $12;
  PinUnused = $1B;
  ConverterFront = $02;
  ConverterHeadphone = $03;
  ConverterCapture = $08;
  { Unconnected (port connectivity 1), as the Framework's BIOS leaves
    the headset microphone pin. }
  ConfigurationNone = $411111F0;

{ The Framework 16's ALC295 as its BIOS leaves it. }
procedure BuildFrameworkCodec;
var
  Node: LongWord;
begin
  FillChar(Model, SizeOf(Model), 0);
  Model.VendorId := $10EC0295;
  Model.Subsystem := $F1110006;
  for Node := FirstWidget to LastWidget do
    SetWidget(Node, $F, 0, 0, []);
  SetWidget(ConverterFront, WidgetTypeOutput, 0, 0, []);
  SetWidget(ConverterHeadphone, WidgetTypeOutput, 0, 0, []);
  SetWidget(ConverterCapture, WidgetTypeInput, 0, 0, [PinMicrophoneJack, PinInternalMicrophone]);
  SetWidget(PinSpeaker, WidgetTypePin, PinCanOutput, $90170110, [ConverterFront]);
  SetWidget(PinHeadphone, WidgetTypePin, PinCanOutput or PinCanDriveHeadphones or PinCanDetectPresence, $03211020,
    [ConverterHeadphone]);
  SetWidget(PinMicrophoneJack, WidgetTypePin, PinCanInput or PinCanDetectPresence, ConfigurationNone, []);
  SetWidget(PinInternalMicrophone, WidgetTypePin, PinCanInput, $90A60130, []);
  SetWidget(PinUnused, WidgetTypePin, PinCanOutput, ConfigurationNone, [ConverterFront]);
end;

function Access: THdAudioCodecAccess;
begin
  Result.Context := nil;
  Result.Command := @Answer;
  Result.Address := 0;
end;

{ --- Checks ------------------------------------------------------------------------- }

procedure TestIdentity;
var
  Identity: TSubFunctionIdentity;
  Name: array[0..63] of Char;
begin
  BuildFrameworkCodec;
  Check(ReadCodecIdentity(Access, Identity), 'identity: read');
  Check(Identity.HasCodecIdentity and (Identity.VendorId = $10EC) and (Identity.DeviceId = $0295),
    'identity: 10EC:0295');
  Check((Identity.SubsystemVendorId = $F111) and (Identity.SubsystemId = $0006), 'identity: subsystem f111:0006');
  Check(StrPas(@Identity.Name[0]) = HdAudioCodecFunction, 'identity: the codec function''s name');
  FormatCodecName(Identity, @Name[0], SizeOf(Name));
  Check(Pos('ALC295', StrPas(@Name[0])) > 0, 'name: ' + StrPas(@Name[0]));
  Check(CodecIsDisplayAudio($8086, $281C), 'display audio: Intel Alder Lake HDMI');
  Check(CodecIsDisplayAudio($1002, $AA01), 'display audio: AMD HDMI');
  Check(CodecIsDisplayAudio($10DE, $00A3), 'display audio: NVIDIA');
  Check(not CodecIsDisplayAudio($10EC, $0295), 'display audio: not a Realtek analog codec');
end;

procedure TestFixups;
var
  Identity: TSubFunctionIdentity;
  Fixup: TCodecFixup;
begin
  BuildFrameworkCodec;
  ReadCodecIdentity(Access, Identity);
  Check(FindCodecFixup(Identity, Fixup), 'Framework: a fix-up');
  Check(StrPas(Fixup.Name) = 'ALC295_FIXUP_FRAMEWORK_LAPTOP_MIC_NO_PRESENCE', 'Framework fix-up: ' + StrPas(Fixup.Name));
  Check((Fixup.Pins.Count = 1) and (Fixup.Pins.Items[0].Pin = $19) and
    (Fixup.Pins.Items[0].Configuration = $02A1112C), 'Framework fix-up: pin 19h is 02a1112c');
  Check(EffectivePinConfiguration(Access, PinMicrophoneJack, @Fixup.Pins) = $02A1112C,
    'Framework: the override replaces the BIOS''s configuration');
  Identity.SubsystemId := $0002;
  Check(not FindCodecFixup(Identity, Fixup), 'Framework: a board not in the list has none');

  { An MSI ALC1220 board (Clevo P950 fix-up): coefficient 7 |= 3c3. }
  Identity.DeviceId := $1220;
  Identity.SubsystemVendorId := $1462;
  Identity.SubsystemId := $1228;
  Check(FindCodecFixup(Identity, Fixup) and (StrPas(Fixup.Name) = 'ALC1220_FIXUP_CLEVO_P950'),
    'MSI ALC1220 1462:1228: the Clevo P950 fix-up');
  Model.Coefficients[7] := $0010;
  ApplyCodecFixup(Access, Fixup);
  Check(Model.Coefficients[7] = $03D3, 'MSI ALC1220: coefficient 7 read, 3c3 set: ' + IntToHex(Model.Coefficients[7], 4));
  Identity.SubsystemId := $7350;
  Check(not FindCodecFixup(Identity, Fixup), 'MSI 1462:7350: Linux has another fix-up, none here');
  Identity.SubsystemId := $1234;
  Check(FindCodecFixup(Identity, Fixup) and (Fixup.GpioMask = 3), 'MSI other ALC882 board: GPIO3');
  ApplyCodecFixup(Access, Fixup);
  Check(Model.GpioData = 3, 'MSI GPIO3: lines driven high');
  Identity.DeviceId := $0295;
  Check(not FindCodecFixup(Identity, Fixup), 'MSI with an ALC269-family codec: no ALC882 fix-up');
end;

procedure TestPaths;
var
  Path: TCodecPath;
  Fixup: TCodecFixup;
  Identity: TSubFunctionIdentity;
begin
  BuildFrameworkCodec;
  Check(FindOutputPath(Access, 1, nil, Path), 'output: a path');
  Check((Path.Pin = PinSpeaker) and (Path.Converter = ConverterFront), 'output: the speaker through the front DAC');
  Check(Model.Widgets[ConverterFront].Stream = 1 shl 4, 'output: the DAC on stream 1');
  Check(Model.Widgets[PinSpeaker].PinControl = PinControlOutput, 'output: the speaker pin driven');
  Check((Path.AmplifierSteps = $7F) and (Path.AmplifierZeroStep = $57), 'output: the group''s amplifier');
  Check((Path.SupportedRates and RateBit48000) <> 0, 'output: 48 kHz');

  { The headphone pin: digital pins and unconnected pins are skipped;
    with the speaker pin unconnected the headphone is next. }
  Model.Widgets[PinSpeaker].Configuration := ConfigurationNone;
  Check(FindOutputPath(Access, 2, nil, Path) and (Path.Pin = PinHeadphone), 'output: the headphone when no speaker');
  Check(Model.Widgets[PinHeadphone].PinControl = PinControlOutput or PinControlHeadphone,
    'output: the headphone amplifier on');

  { Input: the BIOS leaves the headset microphone unconnected, so the
    internal microphone; with Framework's fix-up the jack comes first. }
  BuildFrameworkCodec;
  Check(FindInputPath(Access, 1, nil, Path), 'input: a path without the fix-up');
  Check((Path.Converter = ConverterCapture) and (Path.Pin = PinInternalMicrophone),
    'input: the internal microphone, the unconnected jack skipped');
  Check(Path.ConnectionIndex = 1, 'input: the converter takes its second connection');
  ReadCodecIdentity(Access, Identity);
  FindCodecFixup(Identity, Fixup);
  Check(FindInputPath(Access, 1, @Fixup.Pins, Path) and (Path.Pin = PinMicrophoneJack),
    'input: the headset jack with the fix-up');
  Check(Model.Widgets[PinMicrophoneJack].PinControl = PinControlInput, 'input: the jack pin set to input');
  Check(Model.Widgets[ConverterCapture].Stream = 1 shl 4, 'input: the ADC on input stream 1');
  SetConverterStream(Access, Path, 3);
  Check((Model.Widgets[ConverterCapture].Stream = 3 shl 4) and
    (Model.Widgets[ConverterCapture].Format = FormatStereo16Bit48000), 'input: the stream set again');

  { A codec without input converters. }
  Model.Widgets[ConverterCapture].Capabilities := WidgetCapability($F, False);
  Check(not FindInputPath(Access, 1, nil, Path), 'input: none without an input converter');
end;

function FindJack(constref Jacks: TCodecJacks; Pin: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Jacks.Count - 1 do
    if Jacks.Items[Index].Pin = Pin then
      Exit(Index);
  Result := -1;
end;

procedure TestJacks;
var
  Jacks: TCodecJacks;
  Fixup: TCodecFixup;
  Identity: TSubFunctionIdentity;
  Headphone: Integer;
  Microphone: Integer;
  Speaker: Integer;
begin
  BuildFrameworkCodec;
  ReadCodecIdentity(Access, Identity);
  FindCodecFixup(Identity, Fixup);
  FindCodecJacks(Access, @Fixup.Pins, Jacks);
  Headphone := FindJack(Jacks, PinHeadphone);
  Microphone := FindJack(Jacks, PinMicrophoneJack);
  Speaker := FindJack(Jacks, PinSpeaker);
  Check(FindJack(Jacks, PinUnused) = -1, 'jacks: an unconnected pin is not one');
  Check((Headphone >= 0) and (Microphone >= 0) and (Speaker >= 0) and (FindJack(Jacks, PinInternalMicrophone) >= 0),
    'jacks: headphone, microphone, speaker and internal microphone');
  if (Headphone < 0) or (Microphone < 0) or (Speaker < 0) then
    Exit;
  Check(Jacks.Items[Headphone].Kind = JackHeadphone, 'jacks: the headphone''s kind');
  Check(StrPas(@Jacks.Items[Headphone].Name[0]) = 'jack.headphone', 'jacks: ' + StrPas(@Jacks.Items[Headphone].Name[0]));
  Check(Jacks.Items[Headphone].Detectable, 'jacks: the headphone detects presence');
  { 02a1112c: misc bit 0, no presence detect (the headset jack's
    detection is the headphone pin's on these boards). }
  Check(not Jacks.Items[Microphone].Detectable, 'jacks: the fixed-up microphone jack has no presence detect');
  Check(StrPas(JackStateText(Jacks.Items[Microphone])) = 'always on (no presence detect)',
    'jacks: ' + StrPas(JackStateText(Jacks.Items[Microphone])));
  Check(not Jacks.Items[Speaker].IsJack and (Jacks.Items[Speaker].Kind = JackSpeaker), 'jacks: the speaker is built in');
  ReadJackPresence(Access, Jacks.Items[Speaker]);
  Check(StrPas(JackStateText(Jacks.Items[Speaker])) = 'built in', 'jacks: the speaker''s state');
  Check(DetectableJackCount(Jacks) = 1, 'jacks: one to poll');

  Check(ReadJackPresence(Access, Jacks.Items[Headphone]), 'presence: the first read is a change');
  Check(StrPas(JackStateText(Jacks.Items[Headphone])) = 'unplugged', 'presence: unplugged');
  Check(not ReadJackPresence(Access, Jacks.Items[Headphone]), 'presence: no change read again');
  Model.Widgets[PinHeadphone].Sense := PinSensePresence;
  Check(ReadJackPresence(Access, Jacks.Items[Headphone]), 'presence: plugged in is a change');
  Check(StrPas(JackStateText(Jacks.Items[Headphone])) = 'plugged in', 'presence: plugged in');
  Model.Widgets[PinHeadphone].Sense := 0;
  Check(ReadJackPresence(Access, Jacks.Items[Headphone]) and (Jacks.Items[Headphone].Presence = JackAbsent),
    'presence: pulled out again');

  Check(not JackIsDetectable($03211120, PinCanDetectPresence), 'detectable: not with misc bit 0');
  Check(not JackIsDetectable($03211020, 0), 'detectable: not without the capability');
  Check(not JackIsDetectable($90170110, PinCanDetectPresence), 'detectable: not a fixed device');
  Check(JackIsDetectable($03211020, PinCanDetectPresence), 'detectable: a headphone jack');
end;

procedure TestHdmiPorts;
var
  Model: THdmiModel;
begin
  Model := HdmiModelOf($8086, $281C);
  Check(Model = HdmiModelIntelTigerLake, 'HDMI: 8086:281c is Tiger Lake''s model');
  Check(IntelVendorNode(Model) = $02, 'HDMI: its vendor verbs on node 02h');
  Check((HdmiPinPort(Model, $281C, $04, 0) = 0) and (HdmiPinPort(Model, $281C, $0F, 8) = 8),
    'HDMI: Tiger Lake pins 04h..0Fh are ports 0..8');
  Check(HdmiPinPort(Model, $281C, $05, 1) = -1, 'HDMI: pin 05h has no port');
  Check(HdmiModelOf($8086, $2809) = HdmiModelIntelHaswell, 'HDMI: Skylake is Haswell''s model');
  Check((HdmiPinPort(HdmiModelIntelHaswell, $2809, $05, 0) = 1) and
    (HdmiPinPort(HdmiModelIntelHaswell, $2809, $07, 2) = 3), 'HDMI: Haswell pins 05h..07h are ports 1..3');
  Check(HdmiModelOf($1002, $AA01) = HdmiModelAmd, 'HDMI: AMD');
  Check((HdmiModelOf($10DE, $00A3) = HdmiModelNvidia) and (IntelVendorNode(HdmiModelNvidia) = 0), 'HDMI: NVIDIA');
  Check(HdmiPinPort(HdmiModelAmd, $AA01, $03, 2) = 2, 'HDMI: AMD ports in pin order');
end;

procedure TestEld;
var
  Edid: array[0..255] of Byte;
  Eld: TEld;
  Name: array[0..31] of Char;
  Position: Integer;
const
  MonitorName = 'TEST MONITOR';
begin
  FillChar(Edid, SizeOf(Edid), 0);
  Edid[8] := $10;
  Edid[9] := $AC;
  Edid[10] := $34;
  Edid[11] := $12;
  { Descriptor 1 (byte 72): the monitor name. }
  Edid[72 + 3] := $FC;
  for Position := 1 to Length(MonitorName) do
    Edid[72 + 4 + Position] := Ord(MonitorName[Position]);
  Edid[72 + 5 + Length(MonitorName)] := $0A;
  Edid[126] := 1;
  { The CTA extension: revision 3, an audio block with two SADs, a
    speaker block. }
  Edid[128] := $02;
  Edid[129] := $03;
  Edid[128 + 4] := (1 shl 5) or 6;
  Edid[128 + 5] := $09;
  Edid[128 + 6] := $07;
  Edid[128 + 7] := $07;
  Edid[128 + 8] := $11;
  Edid[128 + 9] := $07;
  Edid[128 + 10] := $50;
  Edid[128 + 11] := (4 shl 5) or 3;
  Edid[128 + 12] := $01;
  Edid[130] := 128 + 15 - 128;
  Check(BuildEld(@Edid[0], 256, False, Eld), 'ELD: a monitor with audio');
  Check(EldSadCount(Eld) = 2, 'ELD: two short audio descriptors');
  Check(EldMonitorNameLength(Eld) = Length(MonitorName), 'ELD: the name''s length');
  EldMonitorName(Eld, @Name[0], SizeOf(Name));
  Check(StrPas(@Name[0]) = MonitorName, 'ELD: the name ' + StrPas(@Name[0]));
  Check((Eld.Bytes[EldVersionOffset] = EldVersionCea861D) and ((Eld.Bytes[EldSpeakerOffset]) = 1),
    'ELD: version and speakers');
  Check((Eld.Bytes[EldEdidVersionAndNameLengthOffset] shr 5) = 3, 'ELD: the CTA revision');
  Check((Eld.Bytes[EldManufacturerOffset] = $10) and (Eld.Bytes[EldProductOffset + 1] = $12),
    'ELD: manufacturer and product');
  Check(Eld.Bytes[EldMonitorNameOffset + Length(MonitorName)] = $09, 'ELD: the first SAD after the name');
  Check((Eld.Length mod 4 = 0) and (Eld.Length >= EldMonitorNameOffset + Length(MonitorName) + 6),
    'ELD: its length in whole words');
  Check((Eld.Bytes[EldSadCountAndConnectionOffset] and EldConnectionDisplayPort) = 0, 'ELD: HDMI');
  Check(BuildEld(@Edid[0], 256, True, Eld) and
    ((Eld.Bytes[EldSadCountAndConnectionOffset] and EldConnectionDisplayPort) <> 0), 'ELD: DisplayPort');
  { No audio block: no ELD (the monitor takes no audio). }
  Edid[128 + 4] := (4 shl 5) or 3;
  Check(not BuildEld(@Edid[0], 256, False, Eld) and (Eld.Length = 0), 'ELD: none without an audio block');
  Edid[126] := 0;
  Check(not BuildEld(@Edid[0], 128, False, Eld), 'ELD: none from a base block alone');
end;

begin
  TestIdentity;
  TestFixups;
  TestPaths;
  TestJacks;
  TestHdmiPorts;
  TestEld;
  if Failures > 0 then
  begin
    WriteLn('hd audio codec test: ', Failures, ' of ', Checks, ' checks FAILED');
    Halt(1);
  end;
  WriteLn('hd audio codec test: passed (', Checks, ' checks)');
end.
