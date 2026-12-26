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
  A USB audio function (audio class 1, 2 and 3) as Linux 7.3.7's
  sound/usb reads it, before any sound plays:
  - the configuration indexed by interface and alternate setting, with
    each setting's class-specific descriptors and endpoints (the
    usb_host_interface extra bytes Linux keeps), and the interface
    associations;
  - the audio control interface's protocol and the streaming interfaces
    it governs (card.c snd_usb_create_streams: UAC1's baInterfaceNr,
    UAC2/3's interface association, with the NuForce UDH-100 look at the
    next interface; a UAC3 function's BADD profile from the
    association's subclass);
  - each streaming setting's format (stream.c
    snd_usb_get_audioformat_uac12 and _uac3, format.c's type I parsing
    and rates, the UAC3 cluster descriptor through the high capability
    request, the BADD profiles' fixed formats from wMaxPacketSize), its
    endpoint attributes (parse_uac_endpoint_attributes), its channel map
    (convert_chmap, convert_chmap_v3), its packet payload
    (usb_endpoint_max_periodic_payload) and data interval
    (snd_usb_parse_datainterval), its sync or implicit feedback endpoint
    (pcm.c snd_usb_audioformat_set_sync_ep, implicit.c and its tables)
    and its UAC3 power domain (power.c);
  - the clock tree (clock.c): the clock source behind a terminal through
    selectors and multipliers, with the validity checks, automatic
    selection, Linux's quirks (Denon DJ single-rate sources, the MOTU AVB
    wait, SKIP_CLOCK_SELECTOR, IGNORE_CLOCK_SOURCE), the rates from
    GET_RANGE (with the Presonus, Focusrite and Line6/Rodecaster
    filters and VALIDATE_RATES) and setting a rate (UAC1 per endpoint,
    UAC2/3 through the clock source, ALWAYS_SET_RATE, the TEAC 48 kHz
    family switch);
  - starting a setting (endpoint.c snd_usb_endpoint_prepare's order:
    alternate 0, the setting first for UAC1 and SET_IFACE_FIRST, the
    pitch, the rate, the setting last for UAC2/3; the interface delay
    and the EPROTO retries of endpoint_set_interface) and UAC3 power
    domain changes (snd_usb_power_domain_set).

  The device is reached through TUsbAudioBus (class requests, the set
  interface request, sleeping), so the host test (tools/UsbAudioTest)
  replays real devices' descriptors and answers against it.
}
unit Drivers.UsbAudioFunction;

{$mode objfpc}
{$pointermath on}

interface

uses
  Runtime.Memory,
  Drivers.UsbTopology,
  Drivers.UsbAudioQuirks;

const
  UsbAudioVersion1 = $00;
  UsbAudioVersion2 = $20;
  UsbAudioVersion3 = $30;

  UsbClassAudio = $01;
  UsbClassVendor = $FF;
  UsbSubclassAudioControl = $01;
  UsbSubclassAudioStreaming = $02;

  UsbDescriptorTypeInterface = $04;
  UsbDescriptorTypeEndpoint = $05;
  UsbDescriptorTypeAssociation = $0B;
  UsbDescriptorTypeCompanion = $30;
  UsbDescriptorTypeClassInterface = $24;
  UsbDescriptorTypeClassEndpoint = $25;

  { Audio control descriptor subtypes. }
  AudioHeader = $01;
  AudioInputTerminal = $02;
  AudioOutputTerminal = $03;
  AudioMixerUnit = $04;
  AudioSelectorUnit = $05;
  AudioFeatureUnit = $06;
  Audio1ProcessingUnit = $07;
  Audio1ExtensionUnit = $08;
  Audio2EffectUnit = $07;
  Audio2ProcessingUnit = $08;
  Audio2ExtensionUnit = $09;
  Audio2ClockSource = $0A;
  Audio2ClockSelector = $0B;
  Audio2ClockMultiplier = $0C;
  Audio2SampleRateConverter = $0D;
  Audio3ExtendedTerminal = $04;
  Audio3MixerUnit = $05;
  Audio3SelectorUnit = $06;
  Audio3FeatureUnit = $07;
  Audio3EffectUnit = $08;
  Audio3ProcessingUnit = $09;
  Audio3ExtensionUnit = $0A;
  Audio3ClockSource = $0B;
  Audio3ClockSelector = $0C;
  Audio3ClockMultiplier = $0D;
  Audio3SampleRateConverter = $0E;
  Audio3Connectors = $0F;
  Audio3PowerDomain = $10;
  { Audio streaming subtypes. }
  AudioStreamingGeneral = $01;
  AudioFormatTypeDescriptor = $02;
  AudioEndpointGeneral = $01;

  AudioFormatTypeOne = 1;
  AudioFormatTypeTwo = 2;
  AudioFormatTypeThree = 3;

  { Requests. }
  AudioSetCurrent = $01;
  AudioGetCurrent = $81;
  AudioGetMinimum = $82;
  AudioGetMaximum = $83;
  AudioGetResolution = $84;
  AudioSetResolution = $04;
  Audio2Current = $01;
  Audio2Range = $02;
  Audio3HighCapabilityDescriptor = $06;
  { bmRequestType: class, to an interface or an endpoint. }
  AudioRequestInterfaceIn = $A1;
  AudioRequestInterfaceOut = $21;
  AudioRequestEndpointIn = $A2;
  AudioRequestEndpointOut = $22;

  { Control selectors. }
  Audio2ClockSourceSampleRate = $01;
  Audio2ClockSourceValid = $02;
  Audio2ClockSelectorControl = $01;
  Audio2EndpointPitch = $01;
  Audio2ValidAlternates = $02;
  Audio3PowerDomainControl = $02;

  { UAC3 BADD profiles (function subclasses). }
  Audio3BaddFull = $01;
  Audio3BaddGenericIo = $20;
  Audio3BaddHeadphone = $21;
  Audio3BaddSpeaker = $22;
  Audio3BaddMicrophone = $23;
  Audio3BaddHeadset = $24;
  Audio3BaddHeadsetAdapter = $25;
  Audio3BaddSpeakerphone = $26;
  Audio3BaddClockSource = 9;
  Audio3BaddPlaybackPowerDomain = 10;
  Audio3BaddCapturePowerDomain = 11;
  Audio3BaddRecoveryD1D0 = $0258;
  Audio3BaddRecoveryD2D0 = $1770;
  Audio3BaddRate = 48000;
  Audio3PowerD0 = 0;
  Audio3PowerD1 = 1;
  Audio3PowerD2 = 2;

  { The sample formats a setting takes (Linux's SNDRV_PCM_FMTBIT_*). }
  AudioSampleS8 = $0001;
  AudioSampleU8 = $0002;
  AudioSampleS16 = $0004;
  AudioSampleS16BigEndian = $0008;
  AudioSampleS24In3 = $0010;
  AudioSampleS24In3BigEndian = $0020;
  AudioSampleS32 = $0040;
  AudioSampleFloat = $0080;
  AudioSampleALaw = $0100;
  AudioSampleMuLaw = $0200;
  AudioSampleSpecial = $0400;

  { ALSA channel positions (SNDRV_CHMAP_*). }
  ChannelUnknown = 0;
  ChannelMono = 2;
  ChannelFrontLeft = 3;
  ChannelFrontRight = 4;

  MaximumAudioAlternates = 64;
  MaximumAudioAssociations = 8;
  MaximumAudioFormats = 32;
  { Linux keeps up to MAX_NR_RATES (1024) a setting; the rates past
    this many are dropped. }
  MaximumAudioRates = 128;
  MaximumAudioChannels = 16;
  { snd_pcm_chmap_elem's map[]. }
  MaximumChannelMap = 15;
  AudioScratchBytes = 4096;

type
  TUsbAudioRequestRoutine = function(Context: Pointer; RequestType, Request: Byte; Value, Index: Word;
    Data: Pointer; Length: Word): Boolean;
  TUsbAudioSetInterfaceRoutine = function(Context: Pointer; InterfaceNumber, Alternate: Byte): Boolean;
  TUsbAudioSleepRoutine = procedure(Context: Pointer; Milliseconds: LongWord);

  { How the function reaches its device. }
  TUsbAudioBus = record
    Context: Pointer;
    Request: TUsbAudioRequestRoutine;
    SetInterface: TUsbAudioSetInterfaceRoutine;
    Sleep: TUsbAudioSleepRoutine;
  end;

  TUsbAudioEndpointPlace = record
    Offset: LongWord;
    ExtraOffset: LongWord;
    ExtraLength: LongWord;
  end;

  TUsbAudioAlternate = record
    InterfaceNumber: Byte;
    Alternate: Byte;
    InterfaceClass: Byte;
    Subclass: Byte;
    Protocol: Byte;
    EndpointCount: Byte;
    { The interface descriptor, and what follows it up to its first
      endpoint (Linux's extra bytes). }
    Offset: LongWord;
    ExtraOffset: LongWord;
    ExtraLength: LongWord;
    Endpoints: array[0..1] of TUsbAudioEndpointPlace;
  end;

  TUsbAudioAssociation = record
    FirstInterface: Byte;
    InterfaceCount: Byte;
    FunctionClass: Byte;
    FunctionSubclass: Byte;
    FunctionProtocol: Byte;
  end;

  TUsbAudioPowerDomain = record
    Present: Boolean;
    Id: Byte;
    RecoveryD1D0: Word;
    RecoveryD2D0: Word;
  end;

  PUsbAudioFormat = ^TUsbAudioFormat;
  TUsbAudioFormat = record
    InterfaceNumber: Byte;
    Alternate: Byte;
    AlternateIndex: Integer;
    Protocol: Byte;
    IsCapture: Boolean;
    Endpoint: Byte;
    EndpointAttributes: Byte;
    RawMaximumPacket: Word;
    Interval: Byte;
    DataInterval: Byte;
    { usb_endpoint_max_periodic_payload: bytes a service interval. }
    MaximumPacketBytes: LongWord;
    Attributes: Byte;
    FormatType: Byte;
    Formats: LongWord;
    SampleBytes: Byte;
    SampleBits: Byte;
    Channels: Byte;
    ChannelMap: array[0..MaximumChannelMap - 1] of Byte;
    HasChannelMap: Boolean;
    Clock: Byte;
    { The rates: a table, or a continuous range (RateCount 0). }
    RateCount: Integer;
    Rates: array[0..MaximumAudioRates - 1] of LongWord;
    RateMinimum: LongWord;
    RateMaximum: LongWord;
    { The sync endpoint: an explicit feedback IN endpoint, or with
      ImplicitFeedback another stream's data endpoint. }
    SyncEndpoint: Byte;
    SyncInterface: Byte;
    SyncAlternate: Byte;
    SyncEndpointIndex: Byte;
    ImplicitFeedback: Boolean;
    PowerDomain: TUsbAudioPowerDomain;
  end;

  PUsbAudioFunction = ^TUsbAudioFunction;
  TUsbAudioFunction = record
    Bus: TUsbAudioBus;
    Configuration: PByte;
    ConfigurationLength: LongWord;
    Speed: LongWord;
    Id: LongWord;
    QuirkFlags: QWord;
    { The autoclock module option (on by default). }
    AutoClock: Boolean;
    Alternates: array[0..MaximumAudioAlternates - 1] of TUsbAudioAlternate;
    AlternateCount: Integer;
    Associations: array[0..MaximumAudioAssociations - 1] of TUsbAudioAssociation;
    AssociationCount: Integer;
    ControlInterface: Byte;
    { The control interface's first setting (index into Alternates). }
    ControlAlternate: Integer;
    { Its bInterfaceProtocol (the mixer's protocol). }
    Protocol: Byte;
    BaddProfile: Byte;
    Streams: array[0..MaximumAudioAlternates - 1] of Byte;
    StreamCount: Integer;
    Formats: array[0..MaximumAudioFormats - 1] of TUsbAudioFormat;
    FormatCount: Integer;
    SampleRateReadErrors: Integer;
    { What the request last sent asked (for the tests' log) and a
      buffer for the larger answers. }
    Scratch: array[0..AudioScratchBytes - 1] of Byte;
  end;

{ --- The configuration ------------------------------------------------------- }

{ Indexes Configuration (its settings, endpoints and associations). False
  if it has more settings than MaximumAudioAlternates or none. }
function IndexAudioConfiguration(var Audio: TUsbAudioFunction; Configuration: PByte; Length: LongWord): Boolean;
{ The setting's index, -1 if there is none. }
function FindAudioAlternate(const Audio: TUsbAudioFunction; InterfaceNumber, Alternate: Byte): Integer;
{ How many settings interface InterfaceNumber has. }
function AudioAlternateCount(const Audio: TUsbAudioFunction; InterfaceNumber: Byte): Integer;
{ snd_usb_find_csint_desc: the next class-specific interface descriptor
  of Subtype (any when Subtype is $FF) after After (0: from the start)
  in Offset..Offset+Length, 0 if none. }
function FindClassDescriptor(const Audio: TUsbAudioFunction; Offset, Length, After: LongWord; Subtype: Byte): LongWord;
{ snd_usb_validate_audio_desc. }
function ValidAudioDescriptor(Descriptor: PByte; Protocol: Byte): Boolean;
{ The unit or terminal Id in the control interface (validated), 0 if none:
  find_audio_control_unit. }
function FindAudioUnit(const Audio: TUsbAudioFunction; Id: Byte): LongWord;
function ReadLittle16(Data: PByte): Word;
function ReadLittle32(Data: PByte): LongWord;
{ uac_v2v3_control_is_readable / _writeable. }
function AudioControlReadable(Controls: LongWord; Control: Byte): Boolean;
function AudioControlWriteable(Controls: LongWord; Control: Byte): Boolean;

{ --- The function's streams and formats ----------------------------------------- }

{ Sets the function up on control interface ControlInterface: its
  protocol, BADD profile and streaming interfaces (snd_usb_create_streams),
  then every streaming setting's format (snd_usb_parse_audio_interface),
  each set up as Linux does at the end of parsing (alternate 0, the pitch
  and the highest rate, the setting) unless SKIP_IFACE_SETUP. False if
  the control interface is not usable. }
function ParseAudioFunction(var Audio: TUsbAudioFunction; ControlInterface: Byte): Boolean;
{ Whether Format takes Rate. }
function AudioFormatHasRate(const Format: TUsbAudioFormat; Rate: LongWord): Boolean;

{ --- Clocks and rates ------------------------------------------------------------ }

{ snd_usb_clock_find_source: the clock source behind Format's terminal
  (selectors chosen, valid sources tried with autoclock), or a negative
  error (-1 invalid, -2 no valid source). }
function FindAudioClockSource(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Validate: Boolean): Integer;
{ snd_usb_init_sample_rate: 0, or negative on failure. }
function SetAudioSampleRate(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Rate: LongWord): Integer;
{ The clock source's current rate (get_sample_rate_v2v3), 0 if unread. }
function ReadAudioClockRate(var Audio: TUsbAudioFunction; Clock: Byte): LongWord;

{ --- Starting and stopping ------------------------------------------------------- }

{ snd_usb_endpoint_prepare for Format at Rate: alternate 0, then the
  setting, pitch and rate in Linux's order. False if a step failed. }
function PrepareAudioFormat(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Rate: LongWord): Boolean;
{ endpoint_set_interface: the request retried as on EPROTO (5, 10, 20,
  40, 80 ms), the interface delay after. }
function SetAudioInterface(var Audio: TUsbAudioFunction; InterfaceNumber, Alternate: Byte): Boolean;
{ snd_usb_power_domain_set. }
function SetAudioPowerDomain(var Audio: TUsbAudioFunction; const Domain: TUsbAudioPowerDomain; State: Byte): Boolean;
{ A class request with the control delay quirk (snd_usb_ctl_msg). }
function AudioClassRequest(var Audio: TUsbAudioFunction; RequestType, Request: Byte; Value, Index: Word;
  Data: Pointer; Length: Word): Boolean;

implementation

const
  InvalidClock = -1;
  NoValidClock = -2;

function ReadLittle16(Data: PByte): Word;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function ReadLittle24(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16);
end;

function ReadLittle32(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

function ReadLittle64(Data: PByte): QWord;
begin
  Result := ReadLittle32(Data) or (QWord(ReadLittle32(Data + 4)) shl 32);
end;

function AudioControlReadable(Controls: LongWord; Control: Byte): Boolean;
begin
  Result := Control > 0;
  if Result then
    Result := ((Controls shr ((Control - 1) * 2)) and 1) <> 0;
end;

function AudioControlWriteable(Controls: LongWord; Control: Byte): Boolean;
begin
  Result := Control > 0;
  if Result then
    Result := ((Controls shr ((Control - 1) * 2)) and 2) <> 0;
end;

{ --- The configuration ------------------------------------------------------- }

function IndexAudioConfiguration(var Audio: TUsbAudioFunction; Configuration: PByte; Length: LongWord): Boolean;
var
  Offset: LongWord;
  Size: LongWord;
  Kind: Byte;
  Current: Integer;
  Endpoint: Integer;
begin
  Audio.Configuration := Configuration;
  Audio.ConfigurationLength := Length;
  Audio.AlternateCount := 0;
  Audio.AssociationCount := 0;
  Current := -1;
  Endpoint := -1;
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    Size := Configuration[Offset];
    Kind := Configuration[Offset + 1];
    if (Size < 2) or (Offset + Size > Length) then
      Break;
    if (Kind = UsbDescriptorTypeInterface) and (Size >= 9) then
    begin
      if Audio.AlternateCount = MaximumAudioAlternates then
        Exit(False);
      Current := Audio.AlternateCount;
      Inc(Audio.AlternateCount);
      Endpoint := -1;
      ZeroMemory(@Audio.Alternates[Current], SizeOf(TUsbAudioAlternate));
      Audio.Alternates[Current].InterfaceNumber := Configuration[Offset + 2];
      Audio.Alternates[Current].Alternate := Configuration[Offset + 3];
      Audio.Alternates[Current].EndpointCount := Configuration[Offset + 4];
      Audio.Alternates[Current].InterfaceClass := Configuration[Offset + 5];
      Audio.Alternates[Current].Subclass := Configuration[Offset + 6];
      Audio.Alternates[Current].Protocol := Configuration[Offset + 7];
      Audio.Alternates[Current].Offset := Offset;
      Audio.Alternates[Current].ExtraOffset := Offset + Size;
    end
    else if (Kind = UsbDescriptorTypeAssociation) and (Size >= 8) then
    begin
      if Audio.AssociationCount < MaximumAudioAssociations then
      begin
        with Audio.Associations[Audio.AssociationCount] do
        begin
          FirstInterface := Configuration[Offset + 2];
          InterfaceCount := Configuration[Offset + 3];
          FunctionClass := Configuration[Offset + 4];
          FunctionSubclass := Configuration[Offset + 5];
          FunctionProtocol := Configuration[Offset + 6];
        end;
        Inc(Audio.AssociationCount);
      end;
      Current := -1;
    end
    else if Current >= 0 then
    begin
      if (Kind = UsbDescriptorTypeEndpoint) and (Size >= 7) then
      begin
        Inc(Endpoint);
        if Endpoint <= 1 then
        begin
          Audio.Alternates[Current].Endpoints[Endpoint].Offset := Offset;
          Audio.Alternates[Current].Endpoints[Endpoint].ExtraOffset := Offset + Size;
        end;
      end
      else if Endpoint < 0 then
        Audio.Alternates[Current].ExtraLength := Offset + Size - Audio.Alternates[Current].ExtraOffset
      else if Endpoint <= 1 then
        Audio.Alternates[Current].Endpoints[Endpoint].ExtraLength :=
          Offset + Size - Audio.Alternates[Current].Endpoints[Endpoint].ExtraOffset;
    end;
    Offset := Offset + Size;
  end;
  Result := Audio.AlternateCount > 0;
end;

function FindAudioAlternate(const Audio: TUsbAudioFunction; InterfaceNumber, Alternate: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Audio.AlternateCount - 1 do
    if (Audio.Alternates[Index].InterfaceNumber = InterfaceNumber) and
       (Audio.Alternates[Index].Alternate = Alternate) then
      Exit(Index);
  Result := -1;
end;

{ The interface's setting at position Position (usb_interface's
  altsetting[Position], in descriptor order), -1 if none. }
function AlternateAtPosition(const Audio: TUsbAudioFunction; InterfaceNumber: Byte; Position: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Audio.AlternateCount - 1 do
    if Audio.Alternates[Index].InterfaceNumber = InterfaceNumber then
    begin
      if Position = 0 then
        Exit(Index);
      Dec(Position);
    end;
  Result := -1;
end;

function AudioAlternateCount(const Audio: TUsbAudioFunction; InterfaceNumber: Byte): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to Audio.AlternateCount - 1 do
    if Audio.Alternates[Index].InterfaceNumber = InterfaceNumber then
      Inc(Result);
end;

function FindClassDescriptor(const Audio: TUsbAudioFunction; Offset, Length, After: LongWord; Subtype: Byte): LongWord;
var
  Position: LongWord;
  Size: LongWord;
begin
  Result := 0;
  Position := Offset;
  if After <> 0 then
    Position := After + Audio.Configuration[After];
  while (Position + 3 <= Offset + Length) and (Position + 3 <= Audio.ConfigurationLength) do
  begin
    Size := Audio.Configuration[Position];
    if (Size < 2) or (Position + Size > Offset + Length) then
      Exit;
    if (Audio.Configuration[Position + 1] = UsbDescriptorTypeClassInterface) and
       ((Subtype = $FF) or (Audio.Configuration[Position + 2] = Subtype)) then
      Exit(Position);
    Position := Position + Size;
  end;
end;

{ snd_usb_find_desc: a descriptor of Kind in the range. }
function FindDescriptorOfKind(const Audio: TUsbAudioFunction; Offset, Length: LongWord; Kind: Byte): LongWord;
var
  Position: LongWord;
  Size: LongWord;
begin
  Result := 0;
  Position := Offset;
  while Position + 2 <= Offset + Length do
  begin
    Size := Audio.Configuration[Position];
    if (Size < 2) or (Position + Size > Offset + Length) then
      Exit;
    if Audio.Configuration[Position + 1] = Kind then
      Exit(Position);
    Position := Position + Size;
  end;
end;

function ValidateMixerUnit(Descriptor: PByte; Protocol: Byte): Boolean;
var
  Length: LongWord;
begin
  if (Descriptor[0] < 5) or (Descriptor[4] = 0) then
    Exit(False);
  Length := 5 + Descriptor[4];
  case Protocol of
    UsbAudioVersion2: Length := Length + 4 + 1 + 1 + 1;
    UsbAudioVersion3: Length := Length + 2;
  else
    Length := Length + 2 + 1 + 1;
  end;
  Result := Descriptor[0] >= Length;
end;

function ValidateProcessingUnit(Descriptor: PByte; Protocol, Kind: Byte): Boolean;
var
  Length: LongWord;
  Count: LongWord;
begin
  if Descriptor[0] < 7 then
    Exit(False);
  Length := 7 + Descriptor[6];
  if Descriptor[0] < Length then
    Exit(False);
  case Protocol of
    UsbAudioVersion2:
      begin
        Length := Length + 1 + 4 + 1;
        if Kind = Audio2ProcessingUnit then
          Length := Length + 2
        else
          Length := Length + 1;
        Length := Length + 1;
      end;
    UsbAudioVersion3:
      Length := Length + 2 + 4;
  else
    begin
      Length := Length + 1 + 2 + 1;
      if Descriptor[0] < Length + 1 then
        Exit(False);
      Count := Descriptor[Length];
      Length := Length + 1 + Count + 1;
    end;
  end;
  if Descriptor[0] < Length then
    Exit(False);
  case Protocol of
    UsbAudioVersion2:
      begin
        if Kind = Audio2ExtensionUnit then
          Exit(True);
        case ReadLittle16(Descriptor + 4) of
          1, 2:
            begin
              if Descriptor[0] < Length + 1 then
                Exit(False);
              Length := Length + 1 + LongWord(Descriptor[Length]) * 4;
            end;
        end;
      end;
    UsbAudioVersion3:
      if Kind = Audio3ExtensionUnit then
        Length := Length + 2
      else
        case ReadLittle16(Descriptor + 4) of
          1:
            begin
              if Descriptor[0] < Length + 1 then
                Exit(False);
              Length := Length + 1 + LongWord(Descriptor[Length]) * 2;
            end;
          3: Length := Length + 2 + 4;
        end;
  else
    begin
      if Kind = Audio1ExtensionUnit then
        Exit(True);
      case ReadLittle16(Descriptor + 4) of
        1, 2:
          begin
            if Descriptor[0] < Length + 1 then
              Exit(False);
            Length := Length + 1 + LongWord(Descriptor[Length]) * 2;
          end;
      end;
    end;
  end;
  Result := Descriptor[0] >= Length;
end;

function ValidateSelectorUnit(Descriptor: PByte; Protocol: Byte): Boolean;
var
  Length: LongWord;
begin
  if Descriptor[0] < 5 then
    Exit(False);
  Length := 5 + Descriptor[4];
  case Protocol of
    UsbAudioVersion2: Length := Length + 2;
    UsbAudioVersion3: Length := Length + 6;
  else
    Length := Length + 1;
  end;
  Result := Descriptor[0] >= Length;
end;

function ValidAudioDescriptor(Descriptor: PByte; Protocol: Byte): Boolean;
var
  Size: Byte;
begin
  Result := True;
  if Descriptor[1] <> UsbDescriptorTypeClassInterface then
    Exit;
  Size := Descriptor[0];
  case Protocol of
    UsbAudioVersion2:
      case Descriptor[2] of
        AudioHeader: Result := Size >= 9;
        AudioInputTerminal: Result := Size >= 17;
        AudioOutputTerminal: Result := Size >= 12;
        AudioMixerUnit: Result := ValidateMixerUnit(Descriptor, Protocol);
        AudioSelectorUnit, Audio2ClockSelector: Result := ValidateSelectorUnit(Descriptor, Protocol);
        AudioFeatureUnit: Result := (Size >= 5) and (Size >= 5 + 4 + 1);
        Audio2EffectUnit: Result := Size >= 7;
        Audio2ProcessingUnit, Audio2ExtensionUnit:
          Result := ValidateProcessingUnit(Descriptor, Protocol, Descriptor[2]);
        Audio2ClockSource: Result := Size >= 8;
        Audio2ClockMultiplier: Result := Size >= 7;
      end;
    UsbAudioVersion3:
      case Descriptor[2] of
        AudioHeader: Result := Size >= 7;
        AudioInputTerminal: Result := Size >= 20;
        AudioOutputTerminal: Result := Size >= 19;
        Audio3MixerUnit: Result := ValidateMixerUnit(Descriptor, Protocol);
        Audio3SelectorUnit, Audio3ClockSelector: Result := ValidateSelectorUnit(Descriptor, Protocol);
        Audio3FeatureUnit: Result := (Size >= 5) and (Size >= 5 + 4 + 2);
        Audio3EffectUnit: Result := Size >= 7;
        Audio3ProcessingUnit, Audio3ExtensionUnit:
          Result := ValidateProcessingUnit(Descriptor, Protocol, Descriptor[2]);
        Audio3ClockSource: Result := Size >= 12;
        Audio3ClockMultiplier: Result := Size >= 11;
        Audio3PowerDomain: Result := (Size >= 9) and (Size >= 9 + LongWord(Descriptor[8]) + 2);
      end;
  else
    case Descriptor[2] of
      AudioHeader: Result := (Size >= 8) and (Size >= 8 + LongWord(Descriptor[7]));
      AudioInputTerminal: Result := Size >= 12;
      AudioOutputTerminal: Result := Size >= 9;
      AudioMixerUnit: Result := ValidateMixerUnit(Descriptor, Protocol);
      AudioSelectorUnit: Result := ValidateSelectorUnit(Descriptor, Protocol);
      AudioFeatureUnit: Result := (Size >= 6) and (Descriptor[5] <> 0) and (Size >= 6 + LongWord(Descriptor[5]) + 1);
      Audio1ProcessingUnit, Audio1ExtensionUnit:
        Result := ValidateProcessingUnit(Descriptor, Protocol, Descriptor[2]);
    end;
  end;
end;

function ControlExtraOffset(const Audio: TUsbAudioFunction): LongWord;
begin
  Result := Audio.Alternates[Audio.ControlAlternate].ExtraOffset;
end;

function ControlExtraLength(const Audio: TUsbAudioFunction): LongWord;
begin
  Result := Audio.Alternates[Audio.ControlAlternate].ExtraLength;
end;

function FindAudioUnit(const Audio: TUsbAudioFunction; Id: Byte): LongWord;
var
  Position: LongWord;
begin
  Position := 0;
  repeat
    Position := FindClassDescriptor(Audio, ControlExtraOffset(Audio), ControlExtraLength(Audio), Position, $FF);
    if (Position <> 0) and (Audio.Configuration[Position] >= 4) and (Audio.Configuration[Position + 2] >= 2) and
       (Audio.Configuration[Position + 2] <= Audio3SampleRateConverter) and (Audio.Configuration[Position + 3] = Id) then
      Exit(Position);
  until Position = 0;
  Result := 0;
end;

{ A control interface descriptor of Subtype whose entity ID (byte 3) is
  Id, long enough for MinimumLength, with Validate's further check. }
function FindControlEntity(const Audio: TUsbAudioFunction; Subtype, Id: Byte; MinimumLength: Byte): LongWord;
var
  Position: LongWord;
begin
  Position := 0;
  repeat
    Position := FindClassDescriptor(Audio, ControlExtraOffset(Audio), ControlExtraLength(Audio), Position, Subtype);
    if (Position <> 0) and (Audio.Configuration[Position] >= MinimumLength) and
       (Audio.Configuration[Position + 3] = Id) then
      Exit(Position);
  until Position = 0;
  Result := 0;
end;

{ A terminal of Subtype with bTerminalID Id that validates. }
function FindTerminal(const Audio: TUsbAudioFunction; Subtype, Id, Protocol: Byte): LongWord;
var
  Position: LongWord;
begin
  Position := 0;
  repeat
    Position := FindClassDescriptor(Audio, ControlExtraOffset(Audio), ControlExtraLength(Audio), Position, Subtype);
    if (Position <> 0) and ValidAudioDescriptor(Audio.Configuration + Position, Protocol) and
       (Audio.Configuration[Position + 3] = Id) then
      Exit(Position);
  until Position = 0;
  Result := 0;
end;

{ --- Requests ----------------------------------------------------------------- }

function AudioClassRequest(var Audio: TUsbAudioFunction; RequestType, Request: Byte; Value, Index: Word;
  Data: Pointer; Length: Word): Boolean;
var
  Delay: LongWord;
begin
  Result := Audio.Bus.Request(Audio.Bus.Context, RequestType, Request, Value, Index, Data, Length);
  { snd_usb_ctl_msg_quirk runs after each class request. }
  Delay := UsbAudioControlDelay(Audio.QuirkFlags);
  if (Delay > 0) and ((RequestType and $60) = $20) then
    Audio.Bus.Sleep(Audio.Bus.Context, Delay);
end;

function ControlIndex(const Audio: TUsbAudioFunction; Entity: Byte): Word;
begin
  Result := Audio.ControlInterface or (Word(Entity) shl 8);
end;

{ --- Clocks (clock.c) ------------------------------------------------------- }

function ClockSourceSubtype(Protocol: Byte): Byte;
begin
  if Protocol = UsbAudioVersion3 then
    Result := Audio3ClockSource
  else
    Result := Audio2ClockSource;
end;

function FindClockSourceDescriptor(const Audio: TUsbAudioFunction; Id, Protocol: Byte): LongWord;
begin
  if Protocol = UsbAudioVersion3 then
    Result := FindControlEntity(Audio, Audio3ClockSource, Id, 12)
  else
    Result := FindControlEntity(Audio, Audio2ClockSource, Id, 8);
end;

function FindClockSelectorDescriptor(const Audio: TUsbAudioFunction; Id, Protocol: Byte): LongWord;
var
  Position: LongWord;
  Pins: LongWord;
  Subtype: Byte;
begin
  if Protocol = UsbAudioVersion3 then
    Subtype := Audio3ClockSelector
  else
    Subtype := Audio2ClockSelector;
  Position := 0;
  repeat
    Position := FindClassDescriptor(Audio, ControlExtraOffset(Audio), ControlExtraLength(Audio), Position, Subtype);
    if (Position <> 0) and (Audio.Configuration[Position] >= 5) and (Audio.Configuration[Position + 3] = Id) then
    begin
      Pins := Audio.Configuration[Position + 4];
      if Protocol = UsbAudioVersion3 then
      begin
        if Audio.Configuration[Position] >= 5 + Pins + 4 + 2 then
          Exit(Position);
      end
      else if Audio.Configuration[Position] >= 5 + Pins + 1 + 1 then
        Exit(Position);
    end;
  until Position = 0;
  Result := 0;
end;

function FindClockMultiplierDescriptor(const Audio: TUsbAudioFunction; Id, Protocol: Byte): LongWord;
begin
  if Protocol = UsbAudioVersion3 then
    Result := FindControlEntity(Audio, Audio3ClockMultiplier, Id, 7)
  else
    Result := FindControlEntity(Audio, Audio2ClockMultiplier, Id, 7);
end;

function ClockSourceControls(const Audio: TUsbAudioFunction; Position: LongWord; Protocol: Byte): LongWord;
begin
  if Protocol = UsbAudioVersion3 then
    Result := ReadLittle32(Audio.Configuration + Position + 5)
  else
    Result := Audio.Configuration[Position + 5];
end;

function ReadClockSelector(var Audio: TUsbAudioFunction; Selector: Byte): Integer;
var
  Value: Byte;
begin
  Value := 0;
  if not AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Current, Audio2ClockSelectorControl shl 8,
    ControlIndex(Audio, Selector), @Value, 1) then
    Exit(InvalidClock);
  Result := Value;
end;

function WriteClockSelector(var Audio: TUsbAudioFunction; Selector, Pin: Byte): Integer;
begin
  if not AudioClassRequest(Audio, AudioRequestInterfaceOut, Audio2Current, Audio2ClockSelectorControl shl 8,
    ControlIndex(Audio, Selector), @Pin, 1) then
    Exit(InvalidClock);
  Result := ReadClockSelector(Audio, Selector);
  if Result < 0 then
    Exit;
  if Result <> Pin then
    Result := InvalidClock;
end;

function ReadClockValid(var Audio: TUsbAudioFunction; Source: Byte; out Valid: Boolean): Boolean;
var
  Value: Byte;
begin
  Value := 0;
  Result := AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Current, Audio2ClockSourceValid shl 8,
    ControlIndex(Audio, Source), @Value, 1);
  Valid := Value <> 0;
end;

function ClockSourceIsValidQuirk(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Source: Byte): Boolean;
var
  Position: LongWord;
  Count: Integer;
begin
  Result := False;
  Position := FindClockSourceDescriptor(Audio, Source, Format.Protocol);
  if Position = 0 then
    Exit;
  if Format.Protocol = UsbAudioVersion2 then
    { A Denon DJ controller's single internal rate, wired straight to
      the terminal, says it is never valid. }
    if (Format.RateCount = 1) and (Format.Clock = Audio.Configuration[Position + 3]) and
       ((Audio.Configuration[Position + 4] and 3) <> 0) then
      Exit(True);
  { MOTU MicroBook IIc and the AVB interfaces take over 2 s to switch. }
  if (Audio.Id = $07FD0004) or (Audio.Id = $07FD0005) then
  begin
    Count := 0;
    while not Result and (Count < 50) do
    begin
      Audio.Bus.Sleep(Audio.Bus.Context, 100);
      if not ReadClockValid(Audio, Source, Result) then
        Exit(False);
      Inc(Count);
    end;
  end;
end;

function ClockSourceIsValid(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Source: Byte): Boolean;
var
  Position: LongWord;
begin
  Position := FindClockSourceDescriptor(Audio, Source, Format.Protocol);
  if Position = 0 then
    Exit(False);
  if not AudioControlReadable(ClockSourceControls(Audio, Position, Format.Protocol), Audio2ClockSourceValid) then
    Exit(True);
  if not ReadClockValid(Audio, Source, Result) then
    Exit(False);
  if not Result then
    Result := ClockSourceIsValidQuirk(Audio, Format, Source);
end;

type
  TClockVisited = array[0..7] of LongWord;

function FindClockSourceFrom(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Entity: Byte;
  var Visited: TClockVisited; Validate: Boolean): Integer;
var
  Position: LongWord;
  Pins: Integer;
  ClockId: Byte;
  Controls: LongWord;
  Readable: Boolean;
  Writeable: Boolean;
  Current: Integer;
  Pin: Integer;
  Error: Integer;
  Protocol: Byte;

  function SourceOfPin(Number: Integer): Byte;
  begin
    Result := Audio.Configuration[Position + 5 + LongWord(Number) - 1];
  end;

begin
  Protocol := Format.Protocol;
  if (Visited[Entity shr 5] and (LongWord(1) shl (Entity and 31))) <> 0 then
    Exit(InvalidClock);
  Visited[Entity shr 5] := Visited[Entity shr 5] or (LongWord(1) shl (Entity and 31));

  Position := FindClockSourceDescriptor(Audio, Entity, Protocol);
  if Position <> 0 then
  begin
    if Validate and not ClockSourceIsValid(Audio, Format, Entity) then
      Exit(NoValidClock);
    Exit(Entity);
  end;

  Position := FindClockSelectorDescriptor(Audio, Entity, Protocol);
  if Position <> 0 then
  begin
    Pins := Audio.Configuration[Position + 4];
    ClockId := Audio.Configuration[Position + 3];
    if Protocol = UsbAudioVersion3 then
      Controls := ReadLittle32(Audio.Configuration + Position + 5 + LongWord(Pins))
    else
      Controls := Audio.Configuration[Position + 5 + LongWord(Pins)];
    Readable := AudioControlReadable(Controls, Audio2ClockSelectorControl);
    Writeable := AudioControlWriteable(Controls, Audio2ClockSelectorControl);
    Current := 0;
    if Pins = 1 then
      Result := 1
    else
    begin
      { Not readable: Linux warns and reads it all the same. }
      if not Readable then
        ;
      Result := ReadClockSelector(Audio, ClockId);
      if Result < 0 then
      begin
        if not Audio.AutoClock then
          Exit;
        Result := 0;
      end
      else if (Result > Pins) or (Result < 1) then
      begin
        if not Audio.AutoClock then
          Exit(InvalidClock);
        Result := 0;
      end;
    end;
    if Result > 0 then
    begin
      Current := Result;
      Result := FindClockSourceFrom(Audio, Format, SourceOfPin(Result), Visited, Validate);
      if Result > 0 then
      begin
        if ((Audio.QuirkFlags and UsbAudioQuirkSkipClockSelector) <> 0) or not Writeable then
          Exit;
        Error := WriteClockSelector(Audio, Entity, Current);
        if Error < 0 then
        begin
          if Pins = 1 then
            { A firmware bug: the single pin's selector refused. }
            Exit;
          Exit(Error);
        end;
      end;
      if not Validate or (Result > 0) or not Audio.AutoClock then
        Exit;
    end;
    { find_others: another pin with a valid source. }
    if not Writeable then
      Exit(NoValidClock);
    for Pin := 1 to Pins do
    begin
      if Pin = Current then
        Continue;
      Result := FindClockSourceFrom(Audio, Format, SourceOfPin(Pin), Visited, True);
      if Result < 0 then
        Continue;
      if WriteClockSelector(Audio, Entity, Pin) < 0 then
        Continue;
      Exit;
    end;
    Exit(NoValidClock);
  end;

  Position := FindClockMultiplierDescriptor(Audio, Entity, Protocol);
  if Position <> 0 then
    Exit(FindClockSourceFrom(Audio, Format, Audio.Configuration[Position + 4], Visited, Validate));
  Result := InvalidClock;
end;

function FindAudioClockSource(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Validate: Boolean): Integer;
var
  Visited: TClockVisited;
begin
  ZeroMemory(@Visited, SizeOf(Visited));
  if (Format.Protocol = UsbAudioVersion2) or (Format.Protocol = UsbAudioVersion3) then
    Result := FindClockSourceFrom(Audio, Format, Format.Clock, Visited, Validate)
  else
    Result := InvalidClock;
end;

function ReadAudioClockRate(var Audio: TUsbAudioFunction; Clock: Byte): LongWord;
var
  Data: array[0..3] of Byte;
begin
  ZeroMemory(@Data, SizeOf(Data));
  if not AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Current, Audio2ClockSourceSampleRate shl 8,
    ControlIndex(Audio, Clock), @Data[0], 4) then
    Exit(0);
  Result := ReadLittle32(@Data[0]);
end;

{ snd_usb_set_sample_rate_v2v3: the rate the clock runs at after, 0 if
  it cannot be set or read, negative if the request failed. }
function WriteClockRate(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Clock: Byte;
  Rate: LongWord): Int64;
var
  Position: LongWord;
  Data: array[0..3] of Byte;
begin
  Position := FindClockSourceDescriptor(Audio, Clock, Format.Protocol);
  if Position = 0 then
    Exit(0);
  if not AudioControlWriteable(ClockSourceControls(Audio, Position, Format.Protocol), Audio2ClockSourceSampleRate) then
    Exit(0);
  Data[0] := Byte(Rate);
  Data[1] := Byte(Rate shr 8);
  Data[2] := Byte(Rate shr 16);
  Data[3] := Byte(Rate shr 24);
  if not AudioClassRequest(Audio, AudioRequestInterfaceOut, Audio2Current, Audio2ClockSourceSampleRate shl 8,
    ControlIndex(Audio, Clock), @Data[0], 4) then
    Exit(-1);
  Result := ReadAudioClockRate(Audio, Clock);
end;

function SetRateVersion1(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Rate: LongWord): Integer;
var
  Data: array[0..2] of Byte;
begin
  Result := 0;
  if (Format.Attributes and UsbAudioAttributeSampleRate) = 0 then
    Exit;
  Data[0] := Byte(Rate);
  Data[1] := Byte(Rate shr 8);
  Data[2] := Byte(Rate shr 16);
  if not AudioClassRequest(Audio, AudioRequestEndpointOut, AudioSetCurrent, Audio2ClockSourceSampleRate shl 8,
    Format.Endpoint, @Data[0], 3) then
    Exit(-1);
  if (Audio.QuirkFlags and UsbAudioQuirkGetSampleRate) <> 0 then
    Exit;
  if Audio.SampleRateReadErrors > 2 then
    Exit;
  ZeroMemory(@Data, SizeOf(Data));
  if not AudioClassRequest(Audio, AudioRequestEndpointIn, AudioGetCurrent, Audio2ClockSourceSampleRate shl 8,
    Format.Endpoint, @Data[0], 3) then
    Inc(Audio.SampleRateReadErrors);
  { A rate read back that differs is only reported by Linux. }
end;

function SetRateVersion2(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Rate: LongWord): Integer;
var
  Clock: Integer;
  Current: Int64;
  Previous: LongWord;
  SetRate: Boolean;
begin
  Clock := FindAudioClockSource(Audio, Format, True);
  if Clock < 0 then
  begin
    { No valid clock: perhaps the rate does not match an external
      source; try again without validating, and validate after. }
    Clock := FindAudioClockSource(Audio, Format, False);
    if (Audio.QuirkFlags and UsbAudioQuirkIgnoreClockSource) <> 0 then
      Exit(0);
    if Clock < 0 then
      Exit(Clock);
  end;
  Previous := 0;
  SetRate := True;
  if (Audio.QuirkFlags and UsbAudioQuirkAlwaysSetRate) = 0 then
  begin
    Previous := ReadAudioClockRate(Audio, Clock);
    SetRate := Previous <> Rate;
  end;
  if SetRate then
  begin
    Current := WriteClockRate(Audio, Format, Clock, Rate);
    if Current < 0 then
      Exit(-1);
    if Current = 0 then
      Current := Previous;
    { TEAC (vendor 0644h): moving between the 44.1 and 48 kHz families
      needs the setting selected again. }
    if (Audio.Id shr 16) = $0644 then
      if ((Rate mod 48000) = 0) <> ((Previous mod 48000) = 0) then
      begin
        Audio.Bus.SetInterface(Audio.Bus.Context, Format.InterfaceNumber, Format.Alternate);
        if (Audio.QuirkFlags and UsbAudioQuirkInterfaceDelay) <> 0 then
          Audio.Bus.Sleep(Audio.Bus.Context, 50);
      end;
  end;
  if not ClockSourceIsValid(Audio, Format, Clock) then
    Exit(NoValidClock);
  Result := 0;
end;

function SetAudioSampleRate(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Rate: LongWord): Integer;
begin
  case Format.Protocol of
    UsbAudioVersion3:
      if Audio.BaddProfile >= Audio3BaddGenericIo then
      begin
        if Rate <> Audio3BaddRate then
          Exit(NoValidClock);
        Exit(0);
      end
      else
        Result := SetRateVersion2(Audio, Format, Rate);
    UsbAudioVersion2:
      Result := SetRateVersion2(Audio, Format, Rate);
  else
    Result := SetRateVersion1(Audio, Format, Rate);
  end;
end;

{ --- Rates (format.c) ------------------------------------------------------- }

procedure SetRateTableBounds(var Format: TUsbAudioFormat);
var
  Index: Integer;
begin
  Format.RateMinimum := High(LongWord);
  Format.RateMaximum := 0;
  for Index := 0 to Format.RateCount - 1 do
  begin
    if Format.Rates[Index] < Format.RateMinimum then
      Format.RateMinimum := Format.Rates[Index];
    if Format.Rates[Index] > Format.RateMaximum then
      Format.RateMaximum := Format.Rates[Index];
  end;
end;

procedure SetFixedRate(var Format: TUsbAudioFormat; Rate: LongWord);
begin
  Format.RateCount := 1;
  Format.Rates[0] := Rate;
  Format.RateMinimum := Rate;
  Format.RateMaximum := Rate;
end;

function AudioFormatHasRate(const Format: TUsbAudioFormat; Rate: LongWord): Boolean;
var
  Index: Integer;
begin
  if Format.RateCount = 0 then
    Exit((Rate >= Format.RateMinimum) and (Rate <= Format.RateMaximum));
  for Index := 0 to Format.RateCount - 1 do
    if Format.Rates[Index] = Rate then
      Exit(True);
  Result := False;
end;

function ParseRatesVersion1(var Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Descriptor: PByte;
  Offset: Integer): Boolean;
var
  Count: Integer;
  Index: Integer;
  Rate: LongWord;
  Needed: Integer;
begin
  Count := Descriptor[Offset];
  if Count = 0 then
    Needed := Offset + 1 + 3 * 2
  else
    Needed := Offset + 1 + 3 * Count;
  if Descriptor[0] < Needed then
    Exit(False);
  if Count > 0 then
  begin
    Format.RateCount := 0;
    for Index := 0 to Count - 1 do
    begin
      Rate := ReadLittle24(Descriptor + Offset + 1 + Index * 3);
      if Rate = 0 then
        Continue;
      { C-Media CM6501, Terratec Aureon 7.1, Ozone Z90: 96 kHz labelled 48. }
      if (Rate = 48000) and (Count = 1) and
         ((Audio.Id = $0D8C0201) or (Audio.Id = $0D8C0102) or (Audio.Id = $0D8C0078) or (Audio.Id = $0CCD00B1)) and
         (Format.Alternate = 5) and (Format.MaximumPacketBytes = 392) then
        Rate := 96000;
      { Creative VF0420/VF0470: 8 kHz reported as 16. }
      if (Rate = 16000) and ((Audio.Id = $041E4064) or (Audio.Id = $041E4068)) then
        Rate := 8000;
      if Format.RateCount < MaximumAudioRates then
      begin
        Format.Rates[Format.RateCount] := Rate;
        Inc(Format.RateCount);
      end;
    end;
    if Format.RateCount = 0 then
      Exit(False);
    SetRateTableBounds(Format);
  end
  else
  begin
    Format.RateCount := 0;
    Format.RateMinimum := ReadLittle24(Descriptor + Offset + 1);
    Format.RateMaximum := ReadLittle24(Descriptor + Offset + 4);
  end;
  { Jabra Evolve 65: 48 kHz alone for playback. }
  if ((Audio.Id = $0B0E030B) or (Audio.Id = $0B0E030C)) and (Format.RateCount <> 1) then
    SetFixedRate(Format, 48000);
  Result := True;
end;

function Studio1810ValidRate(const Format: TUsbAudioFormat; Rate: LongWord): Boolean;
begin
  case Format.Alternate of
    1: Result := Rate <= 48000;
    2: Result := (Rate = 88200) or (Rate = 96000);
    3: Result := Rate >= 176400;
  else
    Result := False;
  end;
end;

function FocusriteRatePair(Rate, MaximumRate: LongWord): Boolean;
begin
  case MaximumRate of
    48000: Result := (Rate = 44100) or (Rate = 48000);
    96000: Result := (Rate = 88200) or (Rate = 96000);
    192000: Result := (Rate = 176400) or (Rate = 192000);
  else
    Result := True;
  end;
end;

function FocusriteValidRate(const Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Rate: LongWord): Boolean;
var
  Alternate: Integer;
  FormatPosition: LongWord;
  General: LongWord;
  MaximumRate: LongWord;
  ValidAlternates: Boolean;
begin
  Result := True;
  Alternate := Format.AlternateIndex;
  FormatPosition := FindClassDescriptor(Audio, Audio.Alternates[Alternate].ExtraOffset,
    Audio.Alternates[Alternate].ExtraLength, 0, AudioFormatTypeDescriptor);
  if FormatPosition = 0 then
    Exit;
  General := FindClassDescriptor(Audio, Audio.Alternates[Alternate].ExtraOffset,
    Audio.Alternates[Alternate].ExtraLength, 0, AudioStreamingGeneral);
  if General = 0 then
    Exit;
  ValidAlternates := AudioControlReadable(Audio.Configuration[General + 4], Audio2ValidAlternates);
  if Audio.Configuration[FormatPosition] = 10 then
  begin
    MaximumRate := ReadLittle32(Audio.Configuration + FormatPosition + 6);
    if ValidAlternates then
      Exit(FocusriteRatePair(Rate, MaximumRate));
    case MaximumRate of
      192000: Exit((Rate = 176400) or (Rate = 192000) or (Rate = 88200) or (Rate = 96000) or (Rate = 44100) or
        (Rate = 48000));
      96000: Exit((Rate = 88200) or (Rate = 96000) or (Rate = 44100) or (Rate = 48000));
      48000: Exit((Rate = 44100) or (Rate = 48000));
    else
      Exit(True);
    end;
  end;
  if not ValidAlternates then
    Exit;
  if AudioAlternateCount(Audio, Format.InterfaceNumber) <= 2 then
    Exit;
  case Format.Alternate of
    1: MaximumRate := 48000;
    2: MaximumRate := 96000;
    3: MaximumRate := 192000;
  else
    Exit;
  end;
  Result := FocusriteRatePair(Rate, MaximumRate);
end;

{ parse_uac2_sample_rate_range: the rates of the triplets in Data; False
  for a continuous range (resolution 1: Format's bounds set). }
function ParseRateRanges(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Triplets: Integer;
  Data: PByte): Boolean;
var
  Index: Integer;
  Minimum: LongInt;
  Maximum: LongInt;
  Resolution: LongInt;
  Rate: Int64;
begin
  Result := True;
  Format.RateCount := 0;
  for Index := 0 to Triplets - 1 do
  begin
    Minimum := LongInt(ReadLittle32(Data + 2 + 12 * Index));
    Maximum := LongInt(ReadLittle32(Data + 6 + 12 * Index));
    Resolution := LongInt(ReadLittle32(Data + 10 + 12 * Index));
    if (Maximum < 0) or (Minimum < 0) or (Resolution < 0) or (Maximum < Minimum) then
      Continue;
    if Resolution = 1 then
    begin
      Format.RateMinimum := LongWord(Minimum);
      Format.RateMaximum := LongWord(Maximum);
      Format.RateCount := 0;
      Exit(False);
    end;
    Rate := Minimum;
    while Rate <= Maximum do
    begin
      if not ((((Audio.Id = $194F010C) or (Audio.Id = $194F010D) or (Audio.Id = $194F0107)) and
               not Studio1810ValidRate(Format, LongWord(Rate))) or
              (((Audio.Id shr 16) = $1235) and not FocusriteValidRate(Audio, Format, LongWord(Rate)))) then
      begin
        if Format.RateCount < MaximumAudioRates then
        begin
          Format.Rates[Format.RateCount] := LongWord(Rate);
          Inc(Format.RateCount);
        end
        else
          Exit;
      end;
      if Resolution = 0 then
        Break;
      Rate := Rate + Resolution;
    end;
  end;
end;

function Line6FixedRate(Id: LongWord): Boolean;
begin
  case Id of
    $0E414241, $0E414242, $0E414244, $0E414246, $0E414253, $0E414247, $0E414248, $0E414249, $0E41424A,
    $0E41424B, $19F70011:
      Result := True;
  else
    Result := False;
  end;
end;

function CheckValidAlternate(var Audio: TUsbAudioFunction; InterfaceNumber, Alternate: Byte): Boolean;
var
  Data: array[0..7] of Byte;
  Value: QWord;
begin
  Result := False;
  if Alternate >= 64 - 8 then
    Exit;
  ZeroMemory(@Data, SizeOf(Data));
  if not AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Current, Audio2ValidAlternates shl 8,
    InterfaceNumber, @Data[0], 8) then
    Exit;
  Value := ReadLittle64(@Data[0]);
  if (Value and $FF) * 8 < Alternate then
    Exit;
  Result := (Value and (QWord(1) shl (Alternate + 8))) <> 0;
end;

procedure ValidateRateTable(var Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Clock: Byte);
var
  General: LongWord;
  Controls: LongWord;
  Kept: array[0..MaximumAudioRates - 1] of LongWord;
  KeptCount: Integer;
  Index: Integer;
begin
  if (Audio.QuirkFlags and UsbAudioQuirkValidateRates) = 0 then
    Exit;
  General := FindClassDescriptor(Audio, Audio.Alternates[Format.AlternateIndex].ExtraOffset,
    Audio.Alternates[Format.AlternateIndex].ExtraLength, 0, AudioStreamingGeneral);
  if General = 0 then
    Exit;
  if Format.Protocol = UsbAudioVersion3 then
    Controls := ReadLittle32(Audio.Configuration + General + 4)
  else
    Controls := Audio.Configuration[General + 4];
  if not AudioControlReadable(Controls, Audio2ValidAlternates) then
    Exit;
  Audio.Bus.SetInterface(Audio.Bus.Context, Format.InterfaceNumber, 0);
  KeptCount := 0;
  for Index := 0 to Format.RateCount - 1 do
  begin
    if WriteClockRate(Audio, Format, Clock, Format.Rates[Index]) < 0 then
      Continue;
    if CheckValidAlternate(Audio, Format.InterfaceNumber, Format.Alternate) then
    begin
      Kept[KeptCount] := Format.Rates[Index];
      Inc(KeptCount);
    end;
  end;
  { None valid: a firmware bug, the table stays. }
  if (KeptCount = 0) or (KeptCount = Format.RateCount) then
    Exit;
  for Index := 0 to KeptCount - 1 do
    Format.Rates[Index] := Kept[Index];
  Format.RateCount := KeptCount;
end;

function ParseRatesVersion2(var Audio: TUsbAudioFunction; var Format: TUsbAudioFormat): Boolean;
var
  Clock: Integer;
  Count: array[0..1] of Byte;
  Triplets: Integer;
  Size: LongWord;
begin
  Clock := FindAudioClockSource(Audio, Format, False);
  if Clock < 0 then
    Exit(False);
  Count[0] := 0;
  Count[1] := 0;
  if not AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Range, Audio2ClockSourceSampleRate shl 8,
    ControlIndex(Audio, Clock), @Count[0], 2) then
  begin
    { Line6 Helix and the Rodecaster Pro refuse the range request. }
    if Line6FixedRate(Audio.Id) then
    begin
      SetFixedRate(Format, 48000);
      Exit(True);
    end;
    Exit(False);
  end;
  Triplets := Count[0] or (Integer(Count[1]) shl 8);
  if 2 + 12 * Triplets > AudioScratchBytes then
    Triplets := (AudioScratchBytes - 2) div 12;
  Size := 2 + 12 * LongWord(Triplets);
  ZeroMemory(@Audio.Scratch, Size);
  if not AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Range, Audio2ClockSourceSampleRate shl 8,
    ControlIndex(Audio, Clock), @Audio.Scratch[0], Size) then
    Exit(False);
  if not ParseRateRanges(Audio, Format, Triplets, @Audio.Scratch[0]) then
    Exit(True);
  if Format.RateCount = 0 then
    { Linux keeps such a format as a continuous one with no bounds. }
    Exit(True);
  ValidateRateTable(Audio, Format, Clock);
  SetRateTableBounds(Format);
  Result := True;
end;

{ --- Formats ------------------------------------------------------------------ }

function BigEndianFormat(const Audio: TUsbAudioFunction; const Format: TUsbAudioFormat): Boolean;
begin
  case Audio.Id of
    $07632001, $07632012:
      Result := Format.Alternate in [2, 3, 5, 6];
    { M-Audio Audiophile USB: big endian with device_setup 0. }
    $07632003:
      Result := True;
  else
    Result := False;
  end;
end;

{ parse_audio_format_i_type: the sample formats, 0 if none. }
function ParseTypeOneFormats(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Bits: QWord;
  Descriptor: PByte): LongWord;
var
  Width: Integer;
  Bytes: Integer;
begin
  Result := 0;
  case Format.Protocol of
    UsbAudioVersion2:
      begin
        Width := Descriptor[5];
        Bytes := Descriptor[4];
        if (Bits and $80000000) <> 0 then
        begin
          Result := Result or AudioSampleSpecial;
          Bits := Bits and not QWord($80000000);
        end;
        Bits := Bits shl 1;
      end;
    UsbAudioVersion3:
      begin
        Width := Descriptor[19];
        Bytes := Descriptor[18];
        if (Bits and $40) <> 0 then
        begin
          Result := Result or AudioSampleSpecial;
          Bits := Bits and not QWord($40);
        end;
        Bits := Bits shl 1;
      end;
  else
    begin
      if Bits >= 64 then
        Bits := 1;
      Width := Descriptor[6];
      Bytes := Descriptor[5];
      Bits := QWord(1) shl Bits;
    end;
  end;
  Format.SampleBits := Width;
  Format.SampleBytes := Bytes;
  if (Result = 0) and ((Bits = 0) or (Bits = 1)) then
    { Format type 0: taken as PCM. }
    Bits := 2;
  if (Bits and 2) <> 0 then
  begin
    { Edirol SD-90, Roland SC-D70: 24 bits in "2" bytes. }
    if ((Audio.Id = $05820016) or (Audio.Id = $0582000C)) and (Width = 24) and (Bytes = 2) then
    begin
      Bytes := 3;
      Format.SampleBytes := 3;
    end;
    case Bytes of
      1: Result := Result or AudioSampleS8;
      2: if BigEndianFormat(Audio, Format) then
           Result := Result or AudioSampleS16BigEndian
         else
           Result := Result or AudioSampleS16;
      3: if BigEndianFormat(Audio, Format) then
           Result := Result or AudioSampleS24In3BigEndian
         else
           Result := Result or AudioSampleS24In3;
      4: Result := Result or AudioSampleS32;
    end;
  end;
  if (Bits and 4) <> 0 then
    { Dallas DS4201: S8 although it says U8. }
    if Audio.Id = $04FA4201 then
      Result := Result or AudioSampleS8
    else
      Result := Result or AudioSampleU8;
  if (Bits and 8) <> 0 then
    Result := Result or AudioSampleFloat;
  if (Bits and 16) <> 0 then
    Result := Result or AudioSampleALaw;
  if (Bits and 32) <> 0 then
    Result := Result or AudioSampleMuLaw;
end;

{ parse_audio_format_i: formats and rates. }
function ParseTypeOne(var Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Bits: QWord;
  Descriptor: PByte; FormatType: Byte): Boolean;
begin
  if FormatType = AudioFormatTypeThree then
    Format.Formats := AudioSampleS16
  else
  begin
    Format.Formats := ParseTypeOneFormats(Audio, Format, Bits, Descriptor);
    if Format.Formats = 0 then
      Exit(False);
  end;
  if (Format.Protocol = UsbAudioVersion2) or (Format.Protocol = UsbAudioVersion3) then
    Result := ParseRatesVersion2(Audio, Format)
  else
  begin
    Format.Channels := Descriptor[4];
    Result := ParseRatesVersion1(Audio, Format, Descriptor, 7);
  end;
  if Format.Channels < 1 then
    Result := False;
end;

procedure MapChannels(var Format: TUsbAudioFormat; Channels: Integer; Bits: LongWord; Protocol: Byte);
const
  Version1Map: array[0..11] of Byte = (3, 4, 7, 8, 5, 6, 12, 13, 11, 9, 10, 21);
  Version2Map: array[0..26] of Byte = (3, 4, 7, 8, 5, 6, 12, 13, 11, 9, 10, 21, 22, 24, 23, 25, 27, 26, 28, 29,
    32, 33, 30, 31, 34, 14, 15);
var
  Channel: Integer;
  Position: Integer;
  Count: Integer;
begin
  Format.HasChannelMap := False;
  if Channels > MaximumChannelMap then
    Exit;
  Format.HasChannelMap := True;
  ZeroMemory(@Format.ChannelMap, SizeOf(Format.ChannelMap));
  if Protocol = UsbAudioVersion2 then
    Count := Length(Version2Map)
  else
    Count := Length(Version1Map);
  Channel := 0;
  Position := 0;
  if Bits <> 0 then
  begin
    while (Bits <> 0) and (Position < Count) do
    begin
      if (Bits and 1) <> 0 then
      begin
        if Protocol = UsbAudioVersion2 then
          Format.ChannelMap[Channel] := Version2Map[Position]
        else
          Format.ChannelMap[Channel] := Version1Map[Position];
        Inc(Channel);
      end;
      if Channel = Channels then
        Break;
      Inc(Position);
      Bits := Bits shr 1;
    end;
  end
  else if Channels = 1 then
  begin
    Format.ChannelMap[0] := ChannelMono;
    Channel := 1;
  end
  else
    while (Channel < Channels) and (Position < Count) do
    begin
      if Protocol = UsbAudioVersion2 then
        Format.ChannelMap[Channel] := Version2Map[Position]
      else
        Format.ChannelMap[Channel] := Version1Map[Position];
      Inc(Channel);
      Inc(Position);
    end;
end;

{ convert_chmap_v3: the cluster's channel information segments. }
procedure MapChannelsVersion3(var Format: TUsbAudioFormat; Cluster: PByte; Length: Integer);
var
  Channels: Integer;
  Channel: Integer;
  SegmentLength: Integer;
  Map: Byte;
begin
  Channels := Cluster[6];
  Format.HasChannelMap := Channels <= MaximumChannelMap;
  if not Format.HasChannelMap then
    Exit;
  ZeroMemory(@Format.ChannelMap, SizeOf(Format.ChannelMap));
  Length := ReadLittle16(Cluster) - 7;
  Cluster := Cluster + 7;
  Channel := 0;
  while (Length > 0) and (Channel < Channels) do
  begin
    if Length < 3 then
      Break;
    SegmentLength := ReadLittle16(Cluster);
    if (SegmentLength < 3) or (Length < SegmentLength) then
      Break;
    if Cluster[2] = $20 then
    begin
      if SegmentLength < 6 then
        Break;
      case Cluster[4] of
        $01: Map := ChannelMono;
        $02, $80, $BB: Map := ChannelFrontLeft;
        $03, $81, $BC: Map := ChannelFrontRight;
        $82: Map := 7;
        $83: Map := 12;
        $84: Map := 13;
        $85: Map := 16;
        $86: Map := 17;
        $87: Map := 9;
        $88: Map := 10;
        $8B: Map := 5;
        $8C: Map := 6;
        $8D: Map := 11;
        $8E: Map := 14;
        $8F: Map := 15;
        $92: Map := 21;
        $93: Map := 22;
        $94: Map := 23;
        $95: Map := 24;
        $96: Map := 28;
        $97: Map := 29;
        $9A: Map := 30;
        $9B: Map := 31;
        $9E: Map := 25;
        $9F: Map := 26;
        $A0: Map := 27;
        $A5: Map := 34;
        $B8: Map := 8;
        $B9: Map := 32;
        $BA: Map := 33;
      else
        Map := ChannelUnknown;
      end;
      Format.ChannelMap[Channel] := Map;
      Inc(Channel);
    end;
    Cluster := Cluster + SegmentLength;
    Length := Length - SegmentLength;
  end;
end;

{ parse_uac_endpoint_attributes. }
function EndpointAttributesOf(const Audio: TUsbAudioFunction; Alternate: Integer; Protocol: Byte): Byte;
var
  Position: LongWord;
  Controls: LongWord;
begin
  Result := 0;
  with Audio.Alternates[Alternate] do
  begin
    Position := FindDescriptorOfKind(Audio, Endpoints[0].ExtraOffset, Endpoints[0].ExtraLength,
      UsbDescriptorTypeClassEndpoint);
    if (Position = 0) and (EndpointCount >= 2) then
      Position := FindDescriptorOfKind(Audio, Endpoints[1].ExtraOffset, Endpoints[1].ExtraLength,
        UsbDescriptorTypeClassEndpoint);
    if Position = 0 then
      Position := FindDescriptorOfKind(Audio, ExtraOffset, ExtraLength, UsbDescriptorTypeClassEndpoint);
  end;
  if (Position = 0) or (Audio.Configuration[Position] < 7) or
     (Audio.Configuration[Position + 2] <> AudioEndpointGeneral) then
    Exit;
  case Protocol of
    UsbAudioVersion2:
      begin
        if Audio.Configuration[Position] < 8 then
          Exit;
        Result := Audio.Configuration[Position + 3] and UsbAudioAttributeFillMaximum;
        if (Audio.Configuration[Position + 4] and 3) <> 0 then
          Result := Result or UsbAudioAttributePitchControl;
      end;
    UsbAudioVersion3:
      begin
        if Audio.Configuration[Position] < 10 then
          Exit;
        Controls := ReadLittle32(Audio.Configuration + Position + 3);
        if (Controls and 3) <> 0 then
          Result := Result or UsbAudioAttributePitchControl;
      end;
  else
    Result := Audio.Configuration[Position + 3];
  end;
end;

{ snd_usb_parse_datainterval. }
function DataIntervalOf(Speed: LongWord; Interval: Byte): Byte;
begin
  Result := 0;
  if ((Speed = UsbSpeedHigh) or UsbSpeedIsSuper(Speed)) and (Interval >= 1) and (Interval <= 4) then
    Result := Interval - 1;
end;

{ usb_endpoint_max_periodic_payload. }
function PeriodicPayloadOf(const Audio: TUsbAudioFunction; Alternate: Integer): LongWord;
var
  Endpoint: LongWord;
  Companion: LongWord;
  Raw: Word;
begin
  Endpoint := Audio.Alternates[Alternate].Endpoints[0].Offset;
  Raw := ReadLittle16(Audio.Configuration + Endpoint + 4);
  if UsbSpeedIsSuper(Audio.Speed) then
  begin
    Companion := Audio.Alternates[Alternate].Endpoints[0].ExtraOffset;
    if (Audio.Alternates[Alternate].Endpoints[0].ExtraLength >= 6) and (Audio.Configuration[Companion] >= 6) and
       (Audio.Configuration[Companion + 1] = UsbDescriptorTypeCompanion) then
      Exit(ReadLittle16(Audio.Configuration + Companion + 4));
    Exit(Raw and $7FF);
  end;
  Result := LongWord(Raw and $7FF) * (((Raw shr 11) and 3) + 1);
end;

procedure InitializeFormat(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Alternate: Integer;
  Protocol: Byte; Channels: Integer; Clock: Byte);
var
  Endpoint: LongWord;
begin
  ZeroMemory(@Format, SizeOf(Format));
  Endpoint := Audio.Alternates[Alternate].Endpoints[0].Offset;
  Format.InterfaceNumber := Audio.Alternates[Alternate].InterfaceNumber;
  Format.Alternate := Audio.Alternates[Alternate].Alternate;
  Format.AlternateIndex := Alternate;
  Format.Endpoint := Audio.Configuration[Endpoint + 2];
  Format.EndpointAttributes := Audio.Configuration[Endpoint + 3];
  Format.RawMaximumPacket := ReadLittle16(Audio.Configuration + Endpoint + 4);
  Format.Interval := Audio.Configuration[Endpoint + 6];
  Format.DataInterval := DataIntervalOf(Audio.Speed, Format.Interval);
  Format.Protocol := Protocol;
  Format.MaximumPacketBytes := PeriodicPayloadOf(Audio, Alternate);
  Format.Channels := Channels;
  Format.Clock := Clock;
  Format.IsCapture := (Format.Endpoint and $80) <> 0;
end;

{ snd_usb_get_audioformat_uac12. }
function ParseFormatVersion12(var Audio: TUsbAudioFunction; Alternate: Integer; Protocol: Byte;
  BlueQuirk: Boolean; out Format: TUsbAudioFormat): Boolean;
var
  General: LongWord;
  FormatPosition: LongWord;
  Terminal: LongWord;
  Channels: Integer;
  ChannelConfig: LongWord;
  Clock: Byte;
  Bits: QWord;
  Extra: LongWord;
  ExtraLength: LongWord;
begin
  Result := False;
  Extra := Audio.Alternates[Alternate].ExtraOffset;
  ExtraLength := Audio.Alternates[Alternate].ExtraLength;
  Channels := 0;
  ChannelConfig := 0;
  Clock := 0;
  General := FindClassDescriptor(Audio, Extra, ExtraLength, 0, AudioStreamingGeneral);
  if General = 0 then
    Exit;
  if Protocol = UsbAudioVersion1 then
  begin
    if Audio.Configuration[General] < 7 then
      Exit;
    Bits := ReadLittle16(Audio.Configuration + General + 5);
    Terminal := FindTerminal(Audio, AudioInputTerminal, Audio.Configuration[General + 3], Protocol);
    if Terminal <> 0 then
    begin
      Channels := Audio.Configuration[Terminal + 7];
      ChannelConfig := ReadLittle16(Audio.Configuration + Terminal + 8);
    end;
  end
  else
  begin
    if Audio.Configuration[General] < 16 then
      Exit;
    Channels := Audio.Configuration[General + 10];
    Bits := ReadLittle32(Audio.Configuration + General + 6);
    ChannelConfig := ReadLittle32(Audio.Configuration + General + 11);
    Terminal := FindTerminal(Audio, AudioInputTerminal, Audio.Configuration[General + 3], Protocol);
    if Terminal <> 0 then
    begin
      Clock := Audio.Configuration[Terminal + 7];
      if (ChannelConfig = 0) and (Channels = Audio.Configuration[Terminal + 8]) then
        ChannelConfig := ReadLittle32(Audio.Configuration + Terminal + 9);
    end
    else
    begin
      Terminal := FindTerminal(Audio, AudioOutputTerminal, Audio.Configuration[General + 3], Protocol);
      if Terminal = 0 then
        { A bogus bTerminalLink. }
        Exit;
      Clock := Audio.Configuration[Terminal + 8];
    end;
  end;
  FormatPosition := FindClassDescriptor(Audio, Extra, ExtraLength, 0, AudioFormatTypeDescriptor);
  if FormatPosition = 0 then
    Exit;
  if ((Protocol = UsbAudioVersion1) and (Audio.Configuration[FormatPosition] < 8)) or
     ((Protocol = UsbAudioVersion2) and (Audio.Configuration[FormatPosition] < 6)) then
    Exit;
  { Blue Microphones: the last setting is a mislabelled stereo one. }
  if BlueQuirk and (Audio.Configuration[FormatPosition + 4] = 1) and (Audio.Configuration[FormatPosition + 5] = 2) then
    Exit;
  InitializeFormat(Audio, Format, Alternate, Protocol, Channels, Clock);
  Format.Attributes := EndpointAttributesOf(Audio, Alternate, Protocol);
  UsbAudioFixAttributes(Audio.Id, Format.IsCapture, Format.Attributes, Format.EndpointAttributes);
  Format.FormatType := Audio.Configuration[FormatPosition + 3];
  case Format.FormatType of
    AudioFormatTypeOne, AudioFormatTypeThree:
      if not ParseTypeOne(Audio, Format, Bits, Audio.Configuration + FormatPosition, Format.FormatType) then
        Exit;
  else
    { Type II (MPEG, AC-3) is not PCM: the sound class plays none. }
    Exit;
  end;
  { Creative Extigy and Audigy 2 NX/ZS: 48 or 96 kHz alone. }
  if ((Audio.Id = $041E3000) or (Audio.Id = $041E3020) or (Audio.Id = $041E3061)) and
     (Format.FormatType = AudioFormatTypeOne) and
     not (((Format.RateCount = 1) and ((Format.Rates[0] = 48000) or (Format.Rates[0] = 96000)))) then
    Exit;
  if Format.Channels <> Channels then
    ChannelConfig := 0;
  MapChannels(Format, Format.Channels, ChannelConfig, Protocol);
  Result := True;
end;

{ snd_usb_find_power_domain. }
procedure FindPowerDomain(const Audio: TUsbAudioFunction; Entity: Byte; out Domain: TUsbAudioPowerDomain);
var
  Position: LongWord;
  Index: Integer;
begin
  ZeroMemory(@Domain, SizeOf(Domain));
  Position := 0;
  repeat
    Position := FindClassDescriptor(Audio, ControlExtraOffset(Audio), ControlExtraLength(Audio), Position,
      Audio3PowerDomain);
    if (Position <> 0) and ValidAudioDescriptor(Audio.Configuration + Position, UsbAudioVersion3) then
      for Index := 0 to Integer(Audio.Configuration[Position + 8]) - 1 do
        if Audio.Configuration[Position + 9 + LongWord(Index)] = Entity then
        begin
          Domain.Present := True;
          Domain.Id := Audio.Configuration[Position + 3];
          Domain.RecoveryD1D0 := ReadLittle16(Audio.Configuration + Position + 4);
          Domain.RecoveryD2D0 := ReadLittle16(Audio.Configuration + Position + 6);
          Exit;
        end;
  until Position = 0;
end;

{ snd_usb_get_audioformat_uac3. }
function ParseFormatVersion3(var Audio: TUsbAudioFunction; Alternate: Integer; out Format: TUsbAudioFormat): Boolean;
var
  Raw: Word;
  Channels: Integer;
  Formats: LongWord;
  General: LongWord;
  Cluster: Word;
  Header: array[0..5] of Byte;
  ClusterLength: Word;
  Terminal: LongWord;
  Clock: Byte;
  Bits: QWord;
begin
  Result := False;
  if Audio.BaddProfile >= Audio3BaddGenericIo then
  begin
    Raw := ReadLittle16(Audio.Configuration + Audio.Alternates[Alternate].Endpoints[0].Offset + 4);
    case Raw of
      $0060, $0062: begin Formats := AudioSampleS16; Channels := 1; end;
      $0090, $0093: begin Formats := AudioSampleS24In3; Channels := 1; end;
      $00C0, $00C4: begin Formats := AudioSampleS16; Channels := 2; end;
      $0120, $0126: begin Formats := AudioSampleS24In3; Channels := 2; end;
    else
      Exit;
    end;
    InitializeFormat(Audio, Format, Alternate, UsbAudioVersion3, Channels, Audio3BaddClockSource);
    Format.HasChannelMap := True;
    if Channels = 1 then
      Format.ChannelMap[0] := ChannelMono
    else
    begin
      Format.ChannelMap[0] := ChannelFrontLeft;
      Format.ChannelMap[1] := ChannelFrontRight;
    end;
    Format.Attributes := 0;
    Format.FormatType := AudioFormatTypeOne;
    Format.Formats := Formats;
    if Formats = AudioSampleS16 then
      Format.SampleBytes := 2
    else
      Format.SampleBytes := 3;
    Format.SampleBits := Format.SampleBytes * 8;
    Format.RateCount := 0;
    Format.RateMinimum := Audio3BaddRate;
    Format.RateMaximum := Audio3BaddRate;
    Format.PowerDomain.Present := True;
    if Format.IsCapture then
      Format.PowerDomain.Id := Audio3BaddCapturePowerDomain
    else
      Format.PowerDomain.Id := Audio3BaddPlaybackPowerDomain;
    Format.PowerDomain.RecoveryD1D0 := Audio3BaddRecoveryD1D0;
    Format.PowerDomain.RecoveryD2D0 := Audio3BaddRecoveryD2D0;
    Exit(True);
  end;
  General := FindClassDescriptor(Audio, Audio.Alternates[Alternate].ExtraOffset,
    Audio.Alternates[Alternate].ExtraLength, 0, AudioStreamingGeneral);
  if (General = 0) or (Audio.Configuration[General] < 23) then
    Exit;
  Cluster := ReadLittle16(Audio.Configuration + General + 8);
  if Cluster = 0 then
    Exit;
  { The high capability cluster descriptor: its header, then all of it. }
  ZeroMemory(@Header, SizeOf(Header));
  if not AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio3HighCapabilityDescriptor, Cluster,
    Audio.ControlInterface, @Header[0], 6) then
    Exit;
  ClusterLength := ReadLittle16(@Header[0]);
  if (ClusterLength < 7) or (ClusterLength > AudioScratchBytes) then
    Exit;
  ZeroMemory(@Audio.Scratch, ClusterLength);
  if not AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio3HighCapabilityDescriptor, Cluster,
    Audio.ControlInterface, @Audio.Scratch[0], ClusterLength) then
    Exit;
  if (ReadLittle16(@Audio.Scratch[0]) < 7) or (ReadLittle16(@Audio.Scratch[0]) > ClusterLength) then
    Exit;
  Channels := Audio.Scratch[6];
  Terminal := FindTerminal(Audio, AudioInputTerminal, Audio.Configuration[General + 3], UsbAudioVersion3);
  if Terminal <> 0 then
    Clock := Audio.Configuration[Terminal + 7]
  else
  begin
    Terminal := FindTerminal(Audio, AudioOutputTerminal, Audio.Configuration[General + 3], UsbAudioVersion3);
    if Terminal = 0 then
      Exit;
    Clock := Audio.Configuration[Terminal + 8];
  end;
  InitializeFormat(Audio, Format, Alternate, UsbAudioVersion3, Channels, Clock);
  MapChannelsVersion3(Format, @Audio.Scratch[0], ClusterLength);
  Format.Attributes := EndpointAttributesOf(Audio, Alternate, UsbAudioVersion3);
  FindPowerDomain(Audio, Audio.Configuration[General + 3], Format.PowerDomain);
  { snd_usb_parse_audio_format_v3: type I if D0..D6. }
  Bits := ReadLittle64(Audio.Configuration + General + 10);
  if (Bits and $7F) <> 0 then
    Format.FormatType := AudioFormatTypeOne
  else
    Format.FormatType := AudioFormatTypeThree;
  Result := ParseTypeOne(Audio, Format, Bits, Audio.Configuration + General, Format.FormatType);
end;

{ --- Sync endpoints (pcm.c, implicit.c) ---------------------------------------- }

type
  TImplicitKind = (ImplicitNone, ImplicitGeneric, ImplicitFixed, ImplicitBoth);
  TImplicitEntry = record
    Id: LongWord;
    InterfaceClass: Byte;
    Endpoint: Byte;
    InterfaceNumber: Byte;
    Kind: TImplicitKind;
  end;

const
  PlaybackImplicitEntries: array[0..15] of TImplicitEntry = (
    (Id: $07632030; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 3; Kind: ImplicitFixed),
    (Id: $07632031; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 3; Kind: ImplicitFixed),
    (Id: $07632080; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $07632081; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $24668010; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $31E90001; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $31E90002; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $0499172F; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $0D9A00DF; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $19F7000A; InterfaceClass: 0; Endpoint: $84; InterfaceNumber: 3; Kind: ImplicitFixed),
    (Id: $22F00006; InterfaceClass: 0; Endpoint: $81; InterfaceNumber: 3; Kind: ImplicitFixed),
    (Id: $1686F029; InterfaceClass: 0; Endpoint: $82; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $24668003; InterfaceClass: 0; Endpoint: $86; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $0499172A; InterfaceClass: 0; Endpoint: $86; InterfaceNumber: 2; Kind: ImplicitFixed),
    (Id: $07FD0004; InterfaceClass: UsbClassAudio; Endpoint: 0; InterfaceNumber: 0; Kind: ImplicitNone),
    (Id: $07FD0004; InterfaceClass: UsbClassVendor; Endpoint: $84; InterfaceNumber: 0; Kind: ImplicitFixed));
  CaptureImplicitEntries: array[0..0] of TImplicitEntry = (
    (Id: $13970004; InterfaceClass: 0; Endpoint: $01; InterfaceNumber: 1; Kind: ImplicitFixed));

function EndpointAt(const Audio: TUsbAudioFunction; Alternate, Index: Integer): PByte;
begin
  Result := Audio.Configuration + Audio.Alternates[Alternate].Endpoints[Index].Offset;
end;

function IsIsochronousIn(Endpoint: PByte): Boolean;
begin
  Result := ((Endpoint[3] and 3) = 1) and ((Endpoint[2] and $80) <> 0);
end;

function IsIsochronousOut(Endpoint: PByte): Boolean;
begin
  Result := ((Endpoint[3] and 3) = 1) and ((Endpoint[2] and $80) = 0);
end;

function AddImplicitSync(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Endpoint, Index,
  InterfaceNumber: Byte; Alternate: Integer): Boolean;
begin
  if Alternate < 0 then
  begin
    if AudioAlternateCount(Audio, InterfaceNumber) < 2 then
      Exit(False);
    Alternate := AlternateAtPosition(Audio, InterfaceNumber, 1);
  end;
  Format.SyncEndpoint := Endpoint;
  Format.SyncInterface := InterfaceNumber;
  Format.SyncAlternate := Audio.Alternates[Alternate].Alternate;
  Format.SyncEndpointIndex := Index;
  Format.ImplicitFeedback := True;
  Result := True;
end;

function AddGenericVersion2Implicit(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat;
  InterfaceNumber, Alternate: Byte): Boolean;
var
  Index: Integer;
  Endpoint: PByte;
begin
  Result := False;
  Index := FindAudioAlternate(Audio, InterfaceNumber, Alternate);
  if Index < 0 then
    Exit;
  with Audio.Alternates[Index] do
    if (InterfaceClass <> UsbClassAudio) or (Subclass <> UsbSubclassAudioStreaming) or
       (Protocol <> UsbAudioVersion2) or (EndpointCount < 1) then
      Exit;
  Endpoint := EndpointAt(Audio, Index, 0);
  if not IsIsochronousIn(Endpoint) or ((Endpoint[3] and UsbEndpointUsageMask) <> UsbEndpointUsageImplicitFeedback) then
    Exit;
  Result := AddImplicitSync(Audio, Format, Endpoint[2], 0, InterfaceNumber, Index);
end;

function AddGenericImplicitAt(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; InterfaceNumber,
  Alternate: Byte): Boolean;
var
  Index: Integer;
  Endpoint: PByte;
begin
  Result := False;
  Index := FindAudioAlternate(Audio, InterfaceNumber, Alternate);
  if Index < 0 then
    Exit;
  with Audio.Alternates[Index] do
    if ((InterfaceClass <> UsbClassVendor) and (InterfaceClass <> UsbClassAudio)) or (EndpointCount < 1) then
      Exit;
  Endpoint := EndpointAt(Audio, Index, 0);
  if not IsIsochronousIn(Endpoint) or ((Endpoint[3] and UsbEndpointSyncMask) <> UsbEndpointSyncAsync) then
    Exit;
  Result := AddImplicitSync(Audio, Format, Endpoint[2], 0, InterfaceNumber, Index);
end;

function AddGenericImplicit(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Alternate: Integer): Boolean;
var
  Number: Byte;
  Setting: Byte;
begin
  Result := False;
  if (Format.EndpointAttributes and UsbEndpointSyncMask) <> UsbEndpointSyncAsync then
    Exit;
  Number := Audio.Alternates[Alternate].InterfaceNumber;
  Setting := Audio.Alternates[Alternate].Alternate;
  Result := AddGenericImplicitAt(Audio, Format, Number + 1, Setting) or
    ((Number > 0) and AddGenericImplicitAt(Audio, Format, Number - 1, Setting));
end;

function RolandInterfaceSane(const Alternate: TUsbAudioAlternate): Boolean;
begin
  Result := (Alternate.InterfaceClass = UsbClassVendor) and
    ((Alternate.Subclass = 2) or (Alternate.Protocol = 2)) and (Alternate.EndpointCount >= 1);
end;

function AddRolandImplicit(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Alternate: Integer): Boolean;
var
  Endpoint: PByte;
  Capture: Integer;
begin
  Result := False;
  if not RolandInterfaceSane(Audio.Alternates[Alternate]) then
    Exit;
  Endpoint := EndpointAt(Audio, Alternate, 0);
  if not IsIsochronousOut(Endpoint) or ((Endpoint[3] and UsbEndpointSyncMask) <> UsbEndpointSyncAsync) then
    Exit;
  Capture := FindAudioAlternate(Audio, Audio.Alternates[Alternate].InterfaceNumber + 1,
    Audio.Alternates[Alternate].Alternate);
  if (Capture < 0) or not RolandInterfaceSane(Audio.Alternates[Capture]) then
    Exit;
  Endpoint := EndpointAt(Audio, Capture, 0);
  if not IsIsochronousIn(Endpoint) or ((Endpoint[3] and UsbEndpointSyncMask) <> UsbEndpointSyncAsync) then
    Exit;
  Result := AddImplicitSync(Audio, Format, Endpoint[2], 0, Audio.Alternates[Capture].InterfaceNumber, Capture);
end;

function AddRolandCaptureQuirk(const Audio: TUsbAudioFunction; var Format: TUsbAudioFormat;
  Alternate: Integer): Boolean;
var
  Endpoint: PByte;
  Playback: Integer;
begin
  Result := False;
  if not RolandInterfaceSane(Audio.Alternates[Alternate]) then
    Exit;
  Endpoint := EndpointAt(Audio, Alternate, 0);
  if not IsIsochronousIn(Endpoint) or ((Endpoint[3] and UsbEndpointSyncMask) <> UsbEndpointSyncAsync) then
    Exit;
  if Audio.Alternates[Alternate].InterfaceNumber = 0 then
    Exit;
  Playback := FindAudioAlternate(Audio, Audio.Alternates[Alternate].InterfaceNumber - 1,
    Audio.Alternates[Alternate].Alternate);
  if (Playback < 0) or not RolandInterfaceSane(Audio.Alternates[Playback]) then
    Exit;
  Endpoint := EndpointAt(Audio, Playback, 0);
  if not IsIsochronousOut(Endpoint) then
    Exit;
  Result := AddImplicitSync(Audio, Format, Endpoint[2], 0, Audio.Alternates[Playback].InterfaceNumber, Playback);
end;

function IsPioneerImplicit(const Audio: TUsbAudioFunction; Alternate: Integer): Boolean;
var
  Endpoint: PByte;
begin
  Result := False;
  if ((Audio.Id shr 16) <> $2B73) and ((Audio.Id shr 16) <> $08E4) then
    Exit;
  if (Audio.Alternates[Alternate].InterfaceClass <> UsbClassVendor) or
     (Audio.Alternates[Alternate].EndpointCount <> 2) then
    Exit;
  Endpoint := EndpointAt(Audio, Alternate, 0);
  if not IsIsochronousOut(Endpoint) or ((Endpoint[3] and UsbEndpointSyncMask) <> UsbEndpointSyncAsync) then
    Exit;
  Endpoint := EndpointAt(Audio, Alternate, 1);
  if not IsIsochronousIn(Endpoint) or ((Endpoint[3] and UsbEndpointSyncMask) <> UsbEndpointSyncAsync) or
     (((Endpoint[3] and UsbEndpointUsageMask) <> UsbEndpointUsageData) and
      ((Endpoint[3] and UsbEndpointUsageMask) <> UsbEndpointUsageImplicitFeedback)) then
    Exit;
  Result := True;
end;

function FindImplicitEntry(const Audio: TUsbAudioFunction; Capture: Boolean; Alternate: Integer;
  out Entry: TImplicitEntry): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Capture then
  begin
    for Index := 0 to High(CaptureImplicitEntries) do
      if (CaptureImplicitEntries[Index].Id = Audio.Id) and ((CaptureImplicitEntries[Index].InterfaceClass = 0) or
         (CaptureImplicitEntries[Index].InterfaceClass = Audio.Alternates[Alternate].InterfaceClass)) then
      begin
        Entry := CaptureImplicitEntries[Index];
        Exit(True);
      end;
  end
  else
    for Index := 0 to High(PlaybackImplicitEntries) do
      if (PlaybackImplicitEntries[Index].Id = Audio.Id) and ((PlaybackImplicitEntries[Index].InterfaceClass = 0) or
         (PlaybackImplicitEntries[Index].InterfaceClass = Audio.Alternates[Alternate].InterfaceClass)) then
      begin
        Entry := PlaybackImplicitEntries[Index];
        Exit(True);
      end;
end;

{ snd_usb_parse_implicit_fb_quirk: True if it decided the sync endpoint. }
function ParseImplicitFeedback(var Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Alternate: Integer): Boolean;
var
  Entry: TImplicitEntry;
  Attribute: Byte;
begin
  Result := False;
  if (Audio.QuirkFlags and UsbAudioQuirkSkipImplicitFeedback) <> 0 then
    Exit;
  if Format.IsCapture then
  begin
    if FindImplicitEntry(Audio, True, Alternate, Entry) and ((Entry.Kind = ImplicitFixed) or (Entry.Kind = ImplicitBoth)) then
      Exit(AddImplicitSync(Audio, Format, Entry.Endpoint, 0, Entry.InterfaceNumber, -1));
    if (Audio.Id shr 16) = $0582 then
      if AddRolandCaptureQuirk(Audio, Format, Alternate) then
        Exit(True);
    Exit(IsPioneerImplicit(Audio, Alternate));
  end;
  Attribute := Format.EndpointAttributes and UsbEndpointSyncMask;
  if FindImplicitEntry(Audio, False, Alternate, Entry) then
    case Entry.Kind of
      ImplicitGeneric: Exit(AddGenericImplicit(Audio, Format, Alternate));
      ImplicitNone: Exit(False);
      ImplicitFixed: Exit(AddImplicitSync(Audio, Format, Entry.Endpoint, 0, Entry.InterfaceNumber, -1));
    end;
  if FindImplicitEntry(Audio, True, Alternate, Entry) then
    case Entry.Kind of
      ImplicitFixed: Exit(False);
      ImplicitBoth:
        begin
          Audio.QuirkFlags := Audio.QuirkFlags or UsbAudioQuirkPlaybackFirst;
          Exit(AddGenericImplicit(Audio, Format, Alternate));
        end;
    end;
  if (Attribute = UsbEndpointSyncAsync) and (Audio.Alternates[Alternate].InterfaceClass = UsbClassAudio) and
     (Audio.Alternates[Alternate].Protocol = UsbAudioVersion2) and (Audio.Alternates[Alternate].EndpointCount = 1) then
    if AddGenericVersion2Implicit(Audio, Format, Audio.Alternates[Alternate].InterfaceNumber + 1,
      Audio.Alternates[Alternate].Alternate) then
      Exit(True);
  if (Audio.Id shr 16) = $0582 then
    if AddRolandImplicit(Audio, Format, Alternate) then
    begin
      Audio.QuirkFlags := Audio.QuirkFlags or UsbAudioQuirkPlaybackFirst;
      Exit(True);
    end;
  if IsPioneerImplicit(Audio, Alternate) then
  begin
    Audio.QuirkFlags := Audio.QuirkFlags or UsbAudioQuirkPlaybackFirst;
    Exit(AddImplicitSync(Audio, Format, EndpointAt(Audio, Alternate, 1)[2], 1,
      Audio.Alternates[Alternate].InterfaceNumber, Alternate));
  end;
  if (Audio.QuirkFlags and UsbAudioQuirkGenericImplicitFeedback) <> 0 then
    Exit(AddGenericImplicit(Audio, Format, Alternate));
end;

{ snd_usb_audioformat_set_sync_ep. False: an invalid sync pipe (the
  format is dropped, as Linux's -EINVAL makes the interface's parse
  fail). }
function SetSyncEndpoint(var Audio: TUsbAudioFunction; var Format: TUsbAudioFormat; Alternate: Integer): Boolean;
var
  IsPlayback: Boolean;
  Attribute: Byte;
  Data: PByte;
  Sync: PByte;
  Address: Byte;
begin
  Result := True;
  if ParseImplicitFeedback(Audio, Format, Alternate) then
    Exit;
  if Audio.Alternates[Alternate].EndpointCount < 2 then
    Exit;
  Data := EndpointAt(Audio, Alternate, 0);
  Sync := EndpointAt(Audio, Alternate, 1);
  IsPlayback := (Data[2] and $80) = 0;
  Attribute := Format.EndpointAttributes and UsbEndpointSyncMask;
  if (IsPlayback and ((Attribute = UsbEndpointSyncSync) or (Attribute = UsbEndpointSyncAdaptive))) or
     (not IsPlayback and (Attribute <> UsbEndpointSyncAdaptive)) then
    Exit;
  if ((Sync[3] and 3) <> 1) or ((Sync[0] >= 9) and (Sync[8] <> 0)) then
    Exit(IsPlayback and (Attribute = UsbEndpointSyncNone));
  Address := Sync[2];
  if (Data[0] >= 9) and (Data[8] <> 0) and
     ((IsPlayback and (Address <> (Data[8] or $80))) or (not IsPlayback and (Address <> (Data[8] and $7F)))) then
    Exit(IsPlayback and (Attribute = UsbEndpointSyncNone));
  Format.SyncEndpoint := Address;
  Format.SyncInterface := Audio.Alternates[Alternate].InterfaceNumber;
  Format.SyncAlternate := Audio.Alternates[Alternate].Alternate;
  Format.SyncEndpointIndex := 1;
  if (Sync[3] and UsbEndpointUsageMask) = UsbEndpointUsageImplicitFeedback then
    Format.ImplicitFeedback := True;
end;

{ --- Starting --------------------------------------------------------------------- }

function SetAudioInterface(var Audio: TUsbAudioFunction; InterfaceNumber, Alternate: Byte): Boolean;
var
  Retries: Integer;
begin
  Retries := 0;
  repeat
    Result := Audio.Bus.SetInterface(Audio.Bus.Context, InterfaceNumber, Alternate);
    if Result then
      Break;
    Inc(Retries);
    if Retries > 5 then
      Exit;
    Audio.Bus.Sleep(Audio.Bus.Context, 5 * (LongWord(1) shl (Retries - 1)));
  until False;
  if (Audio.QuirkFlags and UsbAudioQuirkInterfaceDelay) <> 0 then
    Audio.Bus.Sleep(Audio.Bus.Context, 50);
end;

{ snd_usb_init_pitch (v1: the endpoint's pitch control; v2: as Linux,
  with wIndex 0). }
function InitializePitch(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat): Boolean;
var
  Data: Byte;
begin
  Result := True;
  if (Format.Attributes and UsbAudioAttributePitchControl) = 0 then
    Exit;
  Data := 1;
  case Format.Protocol of
    UsbAudioVersion1:
      Result := AudioClassRequest(Audio, AudioRequestEndpointOut, AudioSetCurrent, $02 shl 8, Format.Endpoint,
        @Data, 1);
    UsbAudioVersion2:
      Result := AudioClassRequest(Audio, AudioRequestEndpointOut, Audio2Current, Audio2EndpointPitch shl 8, 0,
        @Data, 1);
  end;
end;

{ snd_usb_pcm_has_fixed_rate: FIXED_RATE, and every setting of the
  direction has the one same rate. }
function HasFixedRate(const Audio: TUsbAudioFunction; IsCapture: Boolean): Boolean;
var
  Index: Integer;
  Rate: Int64;
begin
  Result := False;
  if (Audio.QuirkFlags and UsbAudioQuirkFixedRate) = 0 then
    Exit;
  Rate := -1;
  for Index := 0 to Audio.FormatCount - 1 do
  begin
    if Audio.Formats[Index].IsCapture <> IsCapture then
      Continue;
    if Audio.Formats[Index].RateCount = 0 then
      { A continuous range. }
      Exit(False);
    if Audio.Formats[Index].RateCount > 1 then
      Exit(False);
    if Rate < 0 then
      Rate := Audio.Formats[Index].Rates[0]
    else if Rate <> Audio.Formats[Index].Rates[0] then
      Exit(False);
  end;
  Result := True;
end;

function PrepareAudioFormat(var Audio: TUsbAudioFunction; const Format: TUsbAudioFormat; Rate: LongWord): Boolean;
var
  InterfaceFirst: Boolean;
begin
  SetAudioInterface(Audio, Format.InterfaceNumber, 0);
  InterfaceFirst := (Format.Protocol = UsbAudioVersion1) or
    ((Audio.QuirkFlags and UsbAudioQuirkSetInterfaceFirst) <> 0);
  if InterfaceFirst then
    if not SetAudioInterface(Audio, Format.InterfaceNumber, Format.Alternate) then
      Exit(False);
  if not InitializePitch(Audio, Format) then
    Exit(False);
  if not HasFixedRate(Audio, Format.IsCapture) then
    if SetAudioSampleRate(Audio, Format, Rate) < 0 then
      Exit(False);
  if not InterfaceFirst then
    if not SetAudioInterface(Audio, Format.InterfaceNumber, Format.Alternate) then
      Exit(False);
  Result := True;
end;

function SetAudioPowerDomain(var Audio: TUsbAudioFunction; const Domain: TUsbAudioPowerDomain; State: Byte): Boolean;
var
  Current: Byte;
begin
  Result := True;
  if not Domain.Present then
    Exit;
  Current := 0;
  if not AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Current, Audio3PowerDomainControl shl 8,
    ControlIndex(Audio, Domain.Id), @Current, 1) then
    Exit(False);
  if Current = State then
    Exit;
  if not AudioClassRequest(Audio, AudioRequestInterfaceOut, Audio2Current, Audio3PowerDomainControl shl 8,
    ControlIndex(Audio, Domain.Id), @State, 1) then
    Exit(False);
  if State = Audio3PowerD0 then
    case Current of
      { Recovery times in 50 us steps (udelay in Linux). }
      Audio3PowerD2: Audio.Bus.Sleep(Audio.Bus.Context, (LongWord(Domain.RecoveryD2D0) * 50 + 999) div 1000);
      Audio3PowerD1: Audio.Bus.Sleep(Audio.Bus.Context, (LongWord(Domain.RecoveryD1D0) * 50 + 999) div 1000);
    else
      Result := False;
    end;
end;

{ --- The function --------------------------------------------------------------- }

function AssociationOf(const Audio: TUsbAudioFunction; InterfaceNumber: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Audio.AssociationCount - 1 do
    if (InterfaceNumber >= Audio.Associations[Index].FirstInterface) and
       (InterfaceNumber < Audio.Associations[Index].FirstInterface + Audio.Associations[Index].InterfaceCount) then
      Exit(Index);
  Result := -1;
end;

procedure AddStream(var Audio: TUsbAudioFunction; InterfaceNumber: Byte);
var
  Index: Integer;
begin
  for Index := 0 to Audio.StreamCount - 1 do
    if Audio.Streams[Index] = InterfaceNumber then
      Exit;
  if Audio.StreamCount < MaximumAudioAlternates then
  begin
    Audio.Streams[Audio.StreamCount] := InterfaceNumber;
    Inc(Audio.StreamCount);
  end;
end;

{ __snd_usb_parse_audio_interface for one interface. }
procedure ParseStreamingInterface(var Audio: TUsbAudioFunction; InterfaceNumber: Byte);
var
  Count: Integer;
  Position: Integer;
  Alternate: Integer;
  Protocol: Byte;
  Endpoint: PByte;
  Previous: PUsbAudioFormat;
  BlueQuirk: Boolean;
  Parsed: Boolean;
  Format: PUsbAudioFormat;
  InterfaceFirst: Boolean;
  Setting: ^TUsbAudioAlternate;
begin
  Count := AudioAlternateCount(Audio, InterfaceNumber);
  { Dallas DS4201: its fifth setting has no sync pipe and plays nothing. }
  if (Audio.Id = $04FA4201) and (Count >= 4) then
    Count := 4;
  Previous := nil;
  for Position := 0 to Count - 1 do
  begin
    Alternate := AlternateAtPosition(Audio, InterfaceNumber, Position);
    if Alternate < 0 then
      Break;
    Setting := @Audio.Alternates[Alternate];
    if (((Setting^.InterfaceClass <> UsbClassAudio) or ((Setting^.Subclass <> UsbSubclassAudioStreaming) and
         (Setting^.Subclass <> UsbClassVendor))) and (Setting^.InterfaceClass <> UsbClassVendor)) or
       (Setting^.EndpointCount < 1) then
      Continue;
    Protocol := Setting^.Protocol;
    Endpoint := EndpointAt(Audio, Alternate, 0);
    if (ReadLittle16(Endpoint + 4) = 0) or ((Endpoint[3] and 3) <> 1) then
      Continue;
    if UsbAudioSkipsAlternate(Audio.Id, InterfaceNumber, Audio.Alternates[Alternate].Alternate) then
      Continue;
    if Audio.FormatCount = MaximumAudioFormats then
      Break;
    { Roland's vendor-class streaming interfaces are UAC1. }
    if ((Audio.Id shr 16) = $0582) and (Audio.Alternates[Alternate].InterfaceClass = UsbClassVendor) and
       (Protocol <= 2) then
      Protocol := UsbAudioVersion1;
    Format := @Audio.Formats[Audio.FormatCount];
    case Protocol of
      UsbAudioVersion2:
        Parsed := ParseFormatVersion12(Audio, Alternate, UsbAudioVersion2, False, Format^);
      UsbAudioVersion3:
        Parsed := ParseFormatVersion3(Audio, Alternate, Format^);
    else
      begin
        BlueQuirk := (Audio.Alternates[Alternate].Alternate = 2) and (Count = 3) and (Previous <> nil) and
          (Previous^.Alternate = 1) and (Previous^.Channels = 1) and (Previous^.Formats = AudioSampleS16) and
          (ReadLittle16(Endpoint + 4) = Previous^.MaximumPacketBytes * 2);
        Parsed := ParseFormatVersion12(Audio, Alternate, UsbAudioVersion1, BlueQuirk, Format^);
      end;
    end;
    if not Parsed then
      Continue;
    if (Format^.FormatType <> AudioFormatTypeOne) and (Format^.FormatType <> AudioFormatTypeThree) then
      Continue;
    if not SetSyncEndpoint(Audio, Format^, Alternate) then
      Break;
    Previous := Format;
    Inc(Audio.FormatCount);
    if (Audio.QuirkFlags and UsbAudioQuirkSkipInterfaceSetup) <> 0 then
      Continue;
    InterfaceFirst := (Format^.Protocol = UsbAudioVersion1) or
      ((Audio.QuirkFlags and UsbAudioQuirkSetInterfaceFirst) <> 0);
    Audio.Bus.SetInterface(Audio.Bus.Context, InterfaceNumber, 0);
    if InterfaceFirst then
      Audio.Bus.SetInterface(Audio.Bus.Context, InterfaceNumber, Format^.Alternate);
    InitializePitch(Audio, Format^);
    SetAudioSampleRate(Audio, Format^, Format^.RateMaximum);
    if not InterfaceFirst then
      Audio.Bus.SetInterface(Audio.Bus.Context, InterfaceNumber, Format^.Alternate);
  end;
end;

function ParseAudioFunction(var Audio: TUsbAudioFunction; ControlInterface: Byte): Boolean;
var
  Header: LongWord;
  Index: Integer;
  Association: Integer;
  Next: Integer;
begin
  Result := False;
  Audio.ControlInterface := ControlInterface;
  Audio.ControlAlternate := AlternateAtPosition(Audio, ControlInterface, 0);
  Audio.StreamCount := 0;
  Audio.FormatCount := 0;
  Audio.BaddProfile := 0;
  if Audio.ControlAlternate < 0 then
    Exit;
  Audio.Protocol := Audio.Alternates[Audio.ControlAlternate].Protocol;
  if (Audio.Protocol <> UsbAudioVersion2) and (Audio.Protocol <> UsbAudioVersion3) then
  begin
    { Unknown protocols are taken as UAC1. }
    Audio.Protocol := UsbAudioVersion1;
    Header := FindClassDescriptor(Audio, ControlExtraOffset(Audio), ControlExtraLength(Audio), 0, AudioHeader);
    if (Header = 0) or (Audio.Configuration[Header] < 8) then
      Exit;
    if Audio.Configuration[Header + 7] = 0 then
      { An empty audio interface. }
      Exit;
    if Audio.Configuration[Header] < 8 + Audio.Configuration[Header + 7] then
      Exit;
    for Index := 0 to Integer(Audio.Configuration[Header + 7]) - 1 do
      AddStream(Audio, Audio.Configuration[Header + 8 + LongWord(Index)]);
  end
  else
  begin
    Association := AssociationOf(Audio, ControlInterface);
    if Association < 0 then
    begin
      { The NuForce UDH-100's association names the next interface. }
      Next := AssociationOf(Audio, ControlInterface + 1);
      if (Next >= 0) and (Audio.Associations[Next].FunctionClass = UsbClassAudio) and
         (Audio.Associations[Next].FunctionProtocol = UsbAudioVersion2) then
        Association := Next;
    end;
    if Association < 0 then
      Exit;
    if Audio.Protocol = UsbAudioVersion3 then
    begin
      Audio.BaddProfile := Audio.Associations[Association].FunctionSubclass;
      if (Audio.BaddProfile <> Audio3BaddFull) and
         ((Audio.BaddProfile < Audio3BaddGenericIo) or (Audio.BaddProfile > Audio3BaddSpeakerphone)) then
        Exit;
    end;
    for Index := 0 to Integer(Audio.Associations[Association].InterfaceCount) - 1 do
      if Audio.Associations[Association].FirstInterface + Index <> ControlInterface then
        AddStream(Audio, Audio.Associations[Association].FirstInterface + Index);
  end;
  for Index := 0 to Audio.StreamCount - 1 do
    ParseStreamingInterface(Audio, Audio.Streams[Index]);
  Result := True;
end;

end.
