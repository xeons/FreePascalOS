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
  HDMI and DisplayPort audio of a GPU: two drivers, as Linux splits it
  between the HDMI codec driver and the display driver's audio
  component.

  hda-codec-hdmi binds to an HDMI codec (Intel's display codecs, AMD's
  aa01h, every NVIDIA codec: Linux's intelhdmi, atihdmi and nvhdmi
  tables). It finds the codec's digital pins and converters (on Intel,
  after enabling every pin with the vendor verb), keeps the pins' jacks
  as properties of its node (jack.hdmi = "monitor with audio" when the
  pin senses a monitor and its ELD is valid), and registers the
  composite display-audio below its node with two parts: the codec,
  and the GPU's display (the PCI display function of the same GPU: for
  AMD and NVIDIA the function 0 of the controller's slot, for Intel the
  integrated GPU).

  display-audio, the composite's driver, starts once both parts run.
  It needs the display driver's side (Graphics.DisplayAudio: the GPU's
  connectors, their monitors' ELDs, turning a port's audio on); without
  it the composite does not start and says why. It shows each
  connector's monitor as a property, and registers an audio output
  (16-bit stereo at 48 kHz, no hardware volume) for each pin a monitor
  is on, taking it away when the monitor goes. A part stopping takes
  the composite down first (Io.DeviceComposites).
}
unit Drivers.HdAudio.HdmiCodec;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterHdmiCodecDriver;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Mutex,
  Runtime.Text,
  Io.TextBuffers,
  Io.Pci,
  Io.PciBus,
  Io.AudioOutput,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Io.DeviceComposites,
  Graphics.Eld,
  Graphics.DisplayAudio,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs,
  Drivers.HdAudio.Jacks,
  Drivers.HdAudio.JackWatch,
  Drivers.HdAudio.HdmiPorts,
  Drivers.HdAudio.HdmiStream,
  Drivers.HdAudio.Bus,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager;

const
  MaximumHdmiPins = 9;
  MaximumHdmiConverters = 9;
  DisplayAudioKind = 'display-audio';
  { The display part's test argument: bits 0-15 the segment, 16-23 the
    bus, 24-31 the slot, 32-39 how the GPU is found. }
  FindIntegratedIntel = 1;
  FindSameSlot = 2;
  PciClassDisplay = $03;

type
  PHdmiCodec = ^THdmiCodec;
  PDisplayAudio = ^TDisplayAudio;

  PHdmiPin = ^THdmiPin;
  THdmiPin = record
    Codec: PHdmiCodec;
    Node: LongWord;
    Port: LongInt;
    IsDisplayPort: Boolean;
    { Its jack among the codec's (-1: none). }
    Jack: LongInt;
    Converter: LongWord;
    Stream: PHdAudioStreamHandle;
    Output: PAudioOutput;
    { The display driver's port at Port (-1: none), its monitor and
      ELD, and whether the port's audio was turned on. }
    ProviderPort: LongInt;
    Present: Boolean;
    PortIsDisplayPort: Boolean;
    Eld: TEld;
    PortEnabled: Boolean;
  end;

  THdmiCodec = record
    Node: PDeviceNode;
    Bus: PHdAudioBus;
    Access: THdAudioCodecAccess;
    Model: THdmiModel;
    Kind: THdmiCodecKind;
    AmdRevision3: Boolean;
    PinCount: LongInt;
    Pins: array[0..MaximumHdmiPins - 1] of THdmiPin;
    ConverterCount: LongInt;
    Converters: array[0..MaximumHdmiConverters - 1] of LongWord;
    ConverterUsed: array[0..MaximumHdmiConverters - 1] of Boolean;
    Jacks: TJackWatch;
    { Guards Running and the pins' outputs. }
    Lock: TMutex;
    Running: PDisplayAudio;
  end;

  TDisplayAudio = record
    Node: PDeviceNode;
    Codec: PHdmiCodec;
    Provider: PDisplayAudioProvider;
  end;

var
  HdmiDescription: TDriverDescription;
  CompositeDescription: TDriverDescription;

{ --- The pins' outputs ------------------------------------------------------------ }

procedure StartPin(Context: Pointer);
var
  Pin: PHdmiPin;
begin
  Pin := PHdmiPin(Context);
  if Pin^.Stream <> nil then
    Pin^.Codec^.Bus^.RunStream(Pin^.Codec^.Bus^.Controller, Pin^.Stream);
end;

procedure StopPin(Context: Pointer);
var
  Pin: PHdmiPin;
begin
  Pin := PHdmiPin(Context);
  if Pin^.Stream <> nil then
    Pin^.Codec^.Bus^.HaltStream(Pin^.Codec^.Bus^.Controller, Pin^.Stream);
end;

function PinPosition(Context: Pointer): LongWord;
var
  Pin: PHdmiPin;
begin
  Pin := PHdmiPin(Context);
  if Pin^.Stream = nil then
    Exit(0);
  Result := Pin^.Codec^.Bus^.StreamPosition(Pin^.Stream);
end;

procedure PinElapsed(Context: Pointer);
var
  Output: PAudioOutput;
begin
  Output := PHdmiPin(Context)^.Output;
  if Output <> nil then
    AudioPeriodsElapsed(Output);
end;

function ConnectionIndexOf(constref Access: THdAudioCodecAccess; Pin, Converter: LongWord): LongInt;
var
  Position: LongWord;
begin
  Position := 0;
  while Position < ConnectionCount(Access, Pin) do
  begin
    if Connection(Access, Pin, Position) = Converter then
      Exit(LongInt(Position));
    Inc(Position);
  end;
  Result := -1;
end;

{ A free converter the pin connects to; its index in the codec's list,
  -1 if none. }
function PickConverter(Codec: PHdmiCodec; Pin: PHdmiPin; out Connection_: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Codec^.ConverterCount - 1 do
  begin
    if Codec^.ConverterUsed[Index] then
      Continue;
    Connection_ := ConnectionIndexOf(Codec^.Access, Pin^.Node, Codec^.Converters[Index]);
    if Connection_ >= 0 then
      Exit(Index);
  end;
  Connection_ := -1;
  Result := -1;
end;

{ Linux's hdmi_setup_stream for two channels: the pin on the converter,
  out and unmuted; the converter's channel count, digital output and
  stream. }
function StartPinOutput(Codec: PHdmiCodec; Pin: PHdmiPin): Boolean;
var
  Routines: TAudioDriverRoutines;
  ConverterIndex: LongInt;
  Connection_: LongInt;
  Stream: THdmiPinStream;
  Pcm: TMonitorPcm;
begin
  Result := False;
  MonitorPcmOf(Pin^.Eld, Pcm);
  if not MonitorTakes(Pcm, 48000, 2, 16) then
    Exit;
  ConverterIndex := PickConverter(Codec, Pin, Connection_);
  if ConverterIndex < 0 then
    Exit;
  Pin^.Codec := Codec;
  Pin^.Converter := Codec^.Converters[ConverterIndex];
  Routines.Start := @StartPin;
  Routines.Stop := @StopPin;
  Routines.Position := @PinPosition;
  Routines.SetVolume := nil;
  Routines.Kind := AudioOutputKindHdmi;
  Routines.PeriodWritten := nil;
  Pin^.Output := RegisterAudioOutput(Routines, Pin, Codec^.Bus^.Dma);
  if Pin^.Output = nil then
    Exit;
  Pin^.Stream := Codec^.Bus^.OpenStream(Codec^.Bus^.Controller, False, Pin^.Output^.PeriodsDeviceAddress,
    @PinElapsed, Pin);
  if Pin^.Stream = nil then
  begin
    UnregisterAudioOutput(Pin^.Output);
    Pin^.Output := nil;
    Exit;
  end;
  Codec^.ConverterUsed[ConverterIndex] := True;
  { The display's side first (i915's and amdgpu's audio enable, the
    rate synced), then the codec's. }
  Pin^.PortEnabled := EnableDisplayAudioPort(Codec^.Running^.Provider, Pin^.ProviderPort, 48000, 2);
  CodecVerb(Codec^.Access, Pin^.Converter, VerbSetPowerState, 0);
  CodecVerb(Codec^.Access, Pin^.Node, VerbSetPowerState, 0);
  CodecVerb(Codec^.Access, Pin^.Node, VerbSetConnectionSelect, LongWord(Connection_));
  if Codec^.Kind <> HdmiCodecStandard then
    CodecVerb(Codec^.Access, Pin^.Node, VerbSetPinControl, PinControlOutput);
  CodecVerb(Codec^.Access, Pin^.Converter, VerbSetDigitalConverter, DigitalConverterEnable);
  Stream.Pin := Pin^.Node;
  Stream.Converter := Pin^.Converter;
  Stream.DisplayPort := Pin^.PortIsDisplayPort;
  Stream.Kind := Codec^.Kind;
  Stream.AmdRevision3 := Codec^.AmdRevision3;
  Stream.StreamTag := Codec^.Bus^.StreamTag(Pin^.Stream);
  PrepareHdmiStream(Codec^.Access, Stream);
  Result := True;
end;

procedure StopPinOutput(Codec: PHdmiCodec; Pin: PHdmiPin);
var
  Index: LongInt;
begin
  if Pin^.Output <> nil then
    UnregisterAudioOutput(Pin^.Output);
  Pin^.Output := nil;
  if Pin^.Stream <> nil then
    Codec^.Bus^.CloseStream(Codec^.Bus^.Controller, Pin^.Stream);
  Pin^.Stream := nil;
  if Pin^.PortEnabled and (Codec^.Running <> nil) then
    DisableDisplayAudioPort(Codec^.Running^.Provider, Pin^.ProviderPort);
  Pin^.PortEnabled := False;
  if Pin^.Converter = 0 then
    Exit;
  CodecVerb(Codec^.Access, Pin^.Converter, VerbSetDigitalConverter, 0);
  CodecVerb(Codec^.Access, Pin^.Converter, VerbSetStream, 0);
  CodecVerb(Codec^.Access, Pin^.Node, VerbSetPinControl, 0);
  for Index := 0 to Codec^.ConverterCount - 1 do
    if Codec^.Converters[Index] = Pin^.Converter then
      Codec^.ConverterUsed[Index] := False;
  Pin^.Converter := 0;
end;

{ A monitor with audio on the pin's port (Linux: monitor_present and
  eld_valid from the audio component). }
function PinHasMonitor(Codec: PHdmiCodec; Pin: PHdmiPin): Boolean;
begin
  Result := (Codec^.Running <> nil) and (Pin^.ProviderPort >= 0) and Pin^.Present and (Pin^.Eld.Length > 0);
end;

{ Under the codec's lock: an output on each pin with a monitor. }
procedure UpdatePinOutputs(Codec: PHdmiCodec);
var
  Index: LongInt;
  Pin: PHdmiPin;
begin
  for Index := 0 to Codec^.PinCount - 1 do
  begin
    Pin := @Codec^.Pins[Index];
    if PinHasMonitor(Codec, Pin) and (Pin^.Output = nil) then
      StartPinOutput(Codec, Pin)
    else if not PinHasMonitor(Codec, Pin) and (Pin^.Output <> nil) then
      StopPinOutput(Codec, Pin);
  end;
end;

procedure PublishRunning(Codec: PHdmiCodec); forward;

{ Under the codec's lock: each pin's port, monitor and ELD from the
  display driver, and the pins' jacks set from them. }
procedure RefreshPorts(Codec: PHdmiCodec);
var
  Index: LongInt;
  PortIndex: LongInt;
  Port: TDisplayAudioPort;
  Pin: PHdmiPin;
begin
  for Index := 0 to Codec^.PinCount - 1 do
  begin
    Pin := @Codec^.Pins[Index];
    Pin^.ProviderPort := -1;
    Pin^.Present := False;
    Pin^.Eld.Length := 0;
    if Codec^.Running = nil then
      Continue;
    for PortIndex := 0 to DisplayAudioPortCount(Codec^.Running^.Provider) - 1 do
      if ReadDisplayAudioPort(Codec^.Running^.Provider, PortIndex, Port) and (Port.CodecPort >= 0) and
         (Port.CodecPort = Pin^.Port) then
      begin
        Pin^.ProviderPort := PortIndex;
        Pin^.Present := Port.Present;
        Pin^.PortIsDisplayPort := Port.IsDisplayPort;
        Pin^.Eld := Port.Eld;
      end;
    SetJackPresence(Codec^.Jacks, Pin^.Jack, Pin^.Present, Pin^.Eld.Length > 0);
  end;
end;

{ The jack thread, each second: the display driver asked whether a
  monitor came or went. }
procedure HdmiPolled(Context: Pointer);
var
  Codec: PHdmiCodec;
begin
  Codec := PHdmiCodec(Context);
  AcquireMutex(Codec^.Lock);
  if (Codec^.Running <> nil) and PollDisplayAudio(Codec^.Running^.Provider) then
  begin
    RefreshPorts(Codec);
    UpdatePinOutputs(Codec);
    PublishRunning(Codec);
  end;
  ReleaseMutex(Codec^.Lock);
end;

{ --- The codec ------------------------------------------------------------------- }

procedure EnableIntelPins(Codec: PHdmiCodec);
var
  Vendor: LongWord;
  Value: LongWord;
begin
  Vendor := IntelVendorNode(Codec^.Model);
  if Vendor = 0 then
    Exit;
  Value := CodecVerb(Codec^.Access, Vendor, IntelGetVendorVerb, 0);
  if (Value = $FFFFFFFF) or ((Value and IntelEnableAllPins) <> 0) then
    Exit;
  CodecVerb(Codec^.Access, Vendor, IntelSetVendorVerb, Value or IntelEnableAllPins);
end;

procedure FindDigitalWidgets(Codec: PHdmiCodec);
var
  Group: LongWord;
  Nodes: LongWord;
  Step: LongWord;
  Node: LongWord;
  Capabilities: LongWord;
  Pin: PHdmiPin;
begin
  Group := AudioFunctionGroup(Codec^.Access);
  if Group = 0 then
    Exit;
  CodecVerb(Codec^.Access, Group, VerbSetPowerState, 0);
  Nodes := CodecParameter(Codec^.Access, Group, ParameterNodeCount);
  for Step := 1 to SubordinateCount(Nodes) do
  begin
    Node := FirstSubordinate(Nodes) + Step - 1;
    if (WidgetCapabilities(Codec^.Access, Node) and WidgetIsDigital) = 0 then
      Continue;
    case WidgetType(Codec^.Access, Node) of
      WidgetTypeOutput:
        if Codec^.ConverterCount < MaximumHdmiConverters then
        begin
          Codec^.Converters[Codec^.ConverterCount] := Node;
          Inc(Codec^.ConverterCount);
        end;
      WidgetTypePin:
        begin
          Capabilities := PinCapabilities(Codec^.Access, Node);
          if ((Capabilities and (PinIsHdmi or PinIsDisplayPort)) = 0) or (Codec^.PinCount >= MaximumHdmiPins) or
             (PortConnectivity(PinConfiguration(Codec^.Access, Node)) = PortNone) then
            Continue;
          Pin := @Codec^.Pins[Codec^.PinCount];
          Pin^.Codec := Codec;
          Pin^.Node := Node;
          Pin^.IsDisplayPort := (Capabilities and PinIsDisplayPort) <> 0;
          Pin^.Port := HdmiPinPort(Codec^.Model, Codec^.Node^.SubFunction.DeviceId, Node, Codec^.PinCount);
          Pin^.Jack := -1;
          Pin^.ProviderPort := -1;
          Inc(Codec^.PinCount);
        end;
    end;
  end;
end;

{ Each pin's jack (FindCodecJacks lists the same pins). }
procedure MapPinJacks(Codec: PHdmiCodec);
var
  Index: LongInt;
  Jack: LongInt;
begin
  for Index := 0 to Codec^.PinCount - 1 do
    for Jack := 0 to Codec^.Jacks.Jacks.Count - 1 do
      if Codec^.Jacks.Jacks.Items[Jack].Pin = Codec^.Pins[Index].Node then
        Codec^.Pins[Index].Jack := Jack;
end;

{ The display part: the GPU of the controller's slot (AMD, NVIDIA), or
  Intel's integrated GPU. }
function IsDisplayForAudio(Node: PDeviceNode; Argument: QWord): Boolean;
var
  Pci: PPciDevice;
begin
  Result := False;
  if (Node^.Bus <> DeviceBusPci) or ((Node^.Pci.ClassCode shr 16) <> PciClassDisplay) then
    Exit;
  Pci := PciOfNode(Node);
  if Pci = nil then
    Exit;
  case (Argument shr 32) and $FF of
    FindIntegratedIntel:
      Result := (Pci^.VendorId = $8086) and (Pci^.Segment = (Argument and $FFFF)) and (Pci^.Bus = 0);
    FindSameSlot:
      Result := (Pci^.Segment = (Argument and $FFFF)) and (Pci^.Bus = ((Argument shr 16) and $FF)) and
        (Pci^.Device = ((Argument shr 24) and $FF));
  end;
end;

function DisplayArgument(Codec: PHdmiCodec): QWord;
var
  Controller: PPciDevice;
begin
  Result := 0;
  Controller := PciOfNode(SubFunctionParent(Codec^.Node));
  if Controller = nil then
    Exit;
  Result := QWord(Controller^.Segment) or (QWord(Controller^.Bus) shl 16) or (QWord(Controller^.Device) shl 24);
  if Codec^.Model in [HdmiModelIntelHaswell, HdmiModelIntelGeminiLake, HdmiModelIntelIceLake, HdmiModelIntelTigerLake] then
    Result := Result or (QWord(FindIntegratedIntel) shl 32)
  else
    Result := Result or (QWord(FindSameSlot) shl 32);
end;

procedure RegisterDisplayAudio(Codec: PHdmiCodec);
var
  Description: TCompositeDescription;
  Location: array[0..DeviceLocationLength - 1] of Char;
  Name: array[0..DeviceNameTextLength - 1] of Char;
begin
  Location[0] := #0;
  AppendText(@Location[0], SizeOf(Location), @Codec^.Node^.Location[0]);
  AppendText(@Location[0], SizeOf(Location), '/display-audio');
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'HDMI/DP audio (');
  AppendText(@Name[0], SizeOf(Name), HdmiModelName(Codec^.Model));
  AppendText(@Name[0], SizeOf(Name), ')');
  InitializeCompositeDescription(Description, DisplayAudioKind, @Location[0], @Name[0], Codec^.Node);
  AddCompositePart(Description, 'codec', 'the HD Audio HDMI codec', True, Codec^.Node, nil, 0);
  AddCompositePart(Description, 'display', 'the GPU''s display driver', True, nil, @IsDisplayForAudio,
    DisplayArgument(Codec));
  RegisterCompositeNode(Description);
end;

function StartHdmiCodec(Node: PDeviceNode): TDeviceStartStatus;
var
  Codec: PHdmiCodec;
  Bus: PHdAudioBus;
  Index: LongInt;
begin
  Bus := HdAudioBusOf(Node);
  if Bus = nil then
  begin
    SetNodeReason(Node, 'its controller is not running');
    Exit(DeviceStartFailed);
  end;
  Codec := PHdmiCodec(AllocateZeroedKernelMemory(SizeOf(THdmiCodec)));
  if Codec = nil then
    Exit(DeviceStartFailed);
  Codec^.Node := Node;
  Codec^.Bus := Bus;
  Codec^.Access := Bus^.Access;
  Codec^.Model := HdmiModelOf(Node^.SubFunction.VendorId, Node^.SubFunction.DeviceId);
  InitializeMutex(Codec^.Lock);
  Codec^.Kind := HdmiCodecStandard;
  if Codec^.Model = HdmiModelAmd then
  begin
    Codec^.Kind := HdmiCodecAmd;
    Codec^.AmdRevision3 := (Node^.SubFunction.DeviceId = $AA01) and
      IsAmdRevision3(CodecParameter(Codec^.Access, 0, ParameterRevisionId));
  end
  else if IntelVendorNode(Codec^.Model) <> 0 then
    Codec^.Kind := HdmiCodecIntel;
  EnableIntelPins(Codec);
  FindDigitalWidgets(Codec);
  if (Codec^.PinCount = 0) or (Codec^.ConverterCount = 0) then
  begin
    FreeKernelMemory(Codec);
    SetNodeReason(Node, 'no HDMI or DisplayPort pin and converter');
    Exit(DeviceStartFailed);
  end;
  Node^.DriverContext := Codec;
  if Codec^.Kind = HdmiCodecAmd then
    for Index := 0 to Codec^.PinCount - 1 do
      InitializeAmdHdmiPin(Codec^.Access, Codec^.Pins[Index].Node, Codec^.AmdRevision3);
  { The display driver tells where the monitors are (the pins' sense is
    read once). }
  Codec^.Jacks.External := True;
  StartJackWatch(Codec^.Jacks, Node, Codec^.Access, nil, nil, Codec, @HdmiPolled);
  MapPinJacks(Codec);
  SetNodeTextProperty(Node, 'hdmi.model', HdmiModelName(Codec^.Model));
  SetNodeIntegerProperty(Node, 'hdmi.pins', Codec^.PinCount);
  SetNodeIntegerProperty(Node, 'hdmi.converters', Codec^.ConverterCount);
  RegisterDisplayAudio(Codec);
  Result := DeviceStartOk;
end;

function StopHdmiCodec(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Codec: PHdmiCodec;
  Index: LongInt;
begin
  Codec := PHdmiCodec(Node^.DriverContext);
  if not StopJackWatch(Codec^.Jacks) then
    Exit(False);
  { The composite stopped before (the codec is its part); anything left
    goes now. }
  AcquireMutex(Codec^.Lock);
  for Index := 0 to Codec^.PinCount - 1 do
    StopPinOutput(Codec, @Codec^.Pins[Index]);
  Codec^.Running := nil;
  ReleaseMutex(Codec^.Lock);
  Result := True;
end;

procedure RemoveHdmiCodec(Node: PDeviceNode);
begin
  FreeKernelMemory(Node^.DriverContext);
  Node^.DriverContext := nil;
end;

{ --- The composite ------------------------------------------------------------------ }

procedure PublishDisplayPorts(Audio: PDisplayAudio);
var
  Index: LongInt;
  Port: TDisplayAudioPort;
  Name: array[0..23] of Char;
  Text: array[0..DeviceEventTextLength - 1] of Char;
  Monitor: array[0..15] of Char;
begin
  for Index := 0 to DisplayAudioPortCount(Audio^.Provider) - 1 do
  begin
    if not ReadDisplayAudioPort(Audio^.Provider, Index, Port) then
      Continue;
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), 'display.port');
    AppendDecimalText(@Name[0], SizeOf(Name), LongWord(Port.CodecPort));
    Text[0] := #0;
    if Port.IsDisplayPort then
      AppendText(@Text[0], SizeOf(Text), 'DisplayPort, ')
    else
      AppendText(@Text[0], SizeOf(Text), 'HDMI, ');
    if not Port.Present then
      AppendText(@Text[0], SizeOf(Text), 'no monitor')
    else if Port.Eld.Length = 0 then
      AppendText(@Text[0], SizeOf(Text), 'a monitor without audio')
    else
    begin
      EldMonitorName(Port.Eld, @Monitor[0], SizeOf(Monitor));
      AppendText(@Text[0], SizeOf(Text), @Monitor[0]);
      AppendText(@Text[0], SizeOf(Text), ', ');
      AppendDecimalText(@Text[0], SizeOf(Text), EldSadCount(Port.Eld));
      AppendText(@Text[0], SizeOf(Text), ' audio formats');
    end;
    if Port.Connector >= 0 then
    begin
      AppendText(@Text[0], SizeOf(Text), ', connector ');
      AppendDecimalText(@Text[0], SizeOf(Text), LongWord(Port.Connector));
    end;
    SetNodeTextProperty(Audio^.Node, @Name[0], @Text[0]);
  end;
end;

procedure PublishPins(Audio: PDisplayAudio);
var
  Index: LongInt;
  Name: array[0..23] of Char;
  Text: array[0..47] of Char;
  Pin: PHdmiPin;
begin
  for Index := 0 to Audio^.Codec^.PinCount - 1 do
  begin
    Pin := @Audio^.Codec^.Pins[Index];
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), 'pin');
    AppendHexText(@Name[0], SizeOf(Name), Pin^.Node, 2);
    Text[0] := #0;
    if Pin^.IsDisplayPort then
      AppendText(@Text[0], SizeOf(Text), 'DisplayPort')
    else
      AppendText(@Text[0], SizeOf(Text), 'HDMI');
    AppendText(@Text[0], SizeOf(Text), ', port ');
    if Pin^.Port >= 0 then
      AppendDecimalText(@Text[0], SizeOf(Text), LongWord(Pin^.Port))
    else
      AppendText(@Text[0], SizeOf(Text), 'unknown');
    if Pin^.Output <> nil then
      AppendText(@Text[0], SizeOf(Text), ', playing to its monitor');
    SetNodeTextProperty(Audio^.Node, @Name[0], @Text[0]);
  end;
end;

procedure PublishRunning(Codec: PHdmiCodec);
begin
  if Codec^.Running = nil then
    Exit;
  PublishDisplayPorts(Codec^.Running);
  PublishPins(Codec^.Running);
end;

function StartDisplayAudio(Node: PDeviceNode): TDeviceStartStatus;
var
  CodecNode: PDeviceNode;
  DisplayNode: PDeviceNode;
  Audio: PDisplayAudio;
  Provider: PDisplayAudioProvider;
  Reason: PChar;
begin
  CodecNode := GetCompositePart(Node, 'codec');
  DisplayNode := GetCompositePart(Node, 'display');
  if (CodecNode = nil) or (DisplayNode = nil) or (ChosenDriverOf(CodecNode) <> @HdmiDescription) or
     (CodecNode^.DriverContext = nil) then
  begin
    SetNodeReason(Node, 'its HDMI codec is not running');
    Exit(DeviceStartFailed);
  end;
  Provider := FindDisplayAudioProvider(PciOfNode(DisplayNode));
  if Provider = nil then
  begin
    SetNodeReason(Node, 'the display driver does not offer its side of HDMI/DP audio (ELD, port audio)');
    Exit(DeviceStartFailed);
  end;
  Reason := PowerUpDisplayAudio(Provider);
  if Reason <> nil then
  begin
    SetNodeReason(Node, Reason);
    Exit(DeviceStartFailed);
  end;
  Audio := PDisplayAudio(AllocateZeroedKernelMemory(SizeOf(TDisplayAudio)));
  if Audio = nil then
    Exit(DeviceStartFailed);
  Audio^.Node := Node;
  Audio^.Codec := PHdmiCodec(CodecNode^.DriverContext);
  Audio^.Provider := Provider;
  Node^.DriverContext := Audio;
  SetNodeIntegerProperty(Node, 'display.ports', DisplayAudioPortCount(Provider));
  AcquireMutex(Audio^.Codec^.Lock);
  Audio^.Codec^.Running := Audio;
  RefreshPorts(Audio^.Codec);
  UpdatePinOutputs(Audio^.Codec);
  PublishRunning(Audio^.Codec);
  ReleaseMutex(Audio^.Codec^.Lock);
  Result := DeviceStartOk;
end;

function StopDisplayAudio(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Audio: PDisplayAudio;
  Index: LongInt;
begin
  Audio := PDisplayAudio(Node^.DriverContext);
  AcquireMutex(Audio^.Codec^.Lock);
  for Index := 0 to Audio^.Codec^.PinCount - 1 do
    StopPinOutput(Audio^.Codec, @Audio^.Codec^.Pins[Index]);
  Audio^.Codec^.Running := nil;
  RefreshPorts(Audio^.Codec);
  ReleaseMutex(Audio^.Codec^.Lock);
  Result := True;
end;

procedure RemoveDisplayAudio(Node: PDeviceNode);
begin
  FreeKernelMemory(Node^.DriverContext);
  Node^.DriverContext := nil;
end;

var
  HdmiMatches: array[0..6] of TDeviceMatch;
  CompositeMatches: array[0..1] of TDeviceMatch;

procedure RegisterHdmiCodecDriver;
begin
  { Intel's display codecs 2800h-28FFh, Ibex Peak, Crestline; AMD's;
    NVIDIA's. }
  HdmiMatches[0] := HdAudioCodecMatch($8086, $2800, 0, nil);
  HdmiMatches[0].DeviceIdLast := $28FF;
  HdmiMatches[1] := HdAudioCodecMatch($8086, $0054, 0, nil);
  HdmiMatches[2] := HdAudioCodecMatch($8086, $29FB, 0, nil);
  HdmiMatches[3] := HdAudioCodecMatch($1002, $AA01, 0, nil);
  HdmiMatches[4] := HdAudioCodecMatch($1002, $791A, 0, nil);
  HdmiMatches[5] := HdAudioVendorMatch($10DE, nil);
  HdmiMatches[6] := EndOfMatches;
  RegisterBusDriver(HdmiDescription, DeviceBusSubFunction, 'hda-codec-hdmi', @HdmiMatches[0], DeviceServiceIoSystem,
    @StartHdmiCodec);
  HdmiDescription.StopDevice := @StopHdmiCodec;
  HdmiDescription.RemoveDevice := @RemoveHdmiCodec;

  CompositeMatches[0] := SubFunctionNameMatch(DeviceBusComposite, DisplayAudioKind, 0, nil);
  CompositeMatches[1] := EndOfMatches;
  RegisterBusDriver(CompositeDescription, DeviceBusComposite, 'display-audio', @CompositeMatches[0],
    DeviceServiceIoSystem, @StartDisplayAudio);
  CompositeDescription.StopDevice := @StopDisplayAudio;
  CompositeDescription.RemoveDevice := @RemoveDisplayAudio;
end;

end.
