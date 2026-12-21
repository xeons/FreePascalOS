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
  Which commands the standard initialization sends, step by step, and
  what their answers change: the order and the rules of Linux's
  hci_sync (its init stages, then what powering on writes), observed
  behaviour only, none of its code.

  Every step looks at what the controller said so far (its features
  pages, its supported commands, its LE features) and the host's
  settings, and gives the command to send or none: a command the
  controller does not list is not sent, and the event masks, the link
  policy and the LE PHYs are built from the features.

    stage 1  Reset; Read Local Supported Features; Read Local Version;
             Read BD_ADDR
    stage 2  Read Local Supported Commands; Write Simple Pairing Mode or
             an empty EIR; Write Inquiry Mode; Read Inquiry Response TX
             Power; Read Local Extended Features page 1; (Write
             Authentication Enable); BR/EDR: Read Buffer Size, Read Class
             of Device, Read Local Name, Read Voice Setting, Read Number
             of Supported IAC, Read Current IAC LAP, Write Connection
             Accept Timeout; LE: LE Read Local Features, LE Read Buffer
             Size (v2 with ISO), LE Read Supported States
    stage 3  Set Event Mask; Read Stored Link Key; Write Default Link
             Policy; Read Page Scan Activity; Read Default Erroneous Data
             Reporting; Read Page Scan Type; the extended features pages
             from 2; LE: LE Set Event Mask, the TX power reads, the
             accept and resolving lists, the RPA timeout, the data
             lengths, the advertising sets, Write LE Host Supported, LE
             Set Host Feature
    stage 4  Delete Stored Link Key; Set Event Mask Page 2; the local
             codecs and their capabilities; Read Local Simple Pairing
             Options; Get MWS Transport Layer Configuration; Read
             Synchronization Train Parameters; Write Secure Connections
             Host Support; Write Default Erroneous Data Reporting; LE:
             LE Write Suggested Default Data Length, LE Set Default PHY
    MSFT     the Microsoft extension's features, and its advertisement
             filter on if it monitors
    power    Write Simple Pairing Mode and Secure Connections support,
             Write LE Host Supported, LE address resolution, page scan
             activity and type, scan enable, class of device, local name
             and EIR, each only if it differs from what the controller
             has

  The host's settings are bluetoothd's defaults: Secure Simple Pairing,
  LE and Secure Connections on, link security off, connectable, not
  discoverable; wideband speech on (the hands-free profile's mSBC).
}
unit Bluetooth.InitSequence;

{$mode objfpc}
{$pointermath on}

interface

const
  InitQuirkBrokenLeCoded = $0001;
  InitQuirkResetOnClose = $0002;

  InitTxPowerInvalid = 127;
  MaximumInitUuids = 16;

type
  TInitStep = (
    { Stage 1. }
    StepReset, StepReadLocalFeatures, StepReadLocalVersion, StepReadBdAddr,
    { Stage 2. }
    StepReadLocalCommands, StepWriteSspMode, StepWriteEmptyEir, StepWriteInquiryMode, StepReadInquiryTxPower,
    StepReadExtendedFeatures1, StepWriteAuthEnable,
    StepReadBufferSize, StepReadClassOfDevice, StepReadLocalName, StepReadVoiceSetting, StepReadSupportedIac,
    StepReadCurrentIacLap, StepClearEventFilter, StepWriteConnectionAcceptTimeout, StepWriteSyncFlowControl,
    StepLeReadLocalFeatures, StepLeReadBufferSize, StepLeReadSupportedStates,
    { Stage 3. }
    StepSetEventMask, StepReadStoredLinkKey, StepWriteDefaultLinkPolicy, StepReadPageScanActivity,
    StepReadDefaultErroneousDataReporting, StepReadPageScanType, StepReadExtendedFeaturesMore,
    StepLeSetEventMask, StepLeReadAdvertisingTxPower, StepLeReadTransmitPower, StepLeReadAcceptListSize,
    StepLeClearAcceptList, StepLeReadResolvingListSize, StepLeClearResolvingList, StepLeSetRpaTimeout,
    StepLeReadMaximumDataLength, StepLeReadDefaultDataLength, StepLeReadAdvertisingSets, StepWriteLeHostSupported,
    StepLeSetHostFeature,
    { Stage 4. }
    StepDeleteStoredLinkKey, StepSetEventMaskPage2, StepReadLocalCodecs, StepReadLocalPairingOptions,
    StepGetMwsTransportConfiguration, StepReadSyncTrainParameters, StepWriteScSupport,
    StepWriteDefaultErroneousDataReporting, StepLeWriteDefaultDataLength, StepLeSetDefaultPhy,
    { The Microsoft extension. }
    StepMicrosoftReadFeatures, StepMicrosoftFilterEnable,
    { Powering on. }
    StepPowerWriteSspMode, StepPowerWriteScSupport, StepPowerWriteLeHostSupported,
    StepPowerLeAddressResolution, StepPowerWriteAuthEnable, StepPowerPageScanActivity, StepPowerPageScanType,
    StepPowerScanEnable, StepPowerClassOfDevice, StepPowerLocalName, StepPowerEir);

  TInitCommand = record
    Opcode: Word;
    Length: Byte;
    Parameters: array[0..247] of Byte;
    { A failure ends the initialization (or the powering on). }
    MustSucceed: Boolean;
  end;

  { What the host knows of the controller (hci_dev's fields), and the
    host's settings. }
  TInitState = record
    Quirks: LongWord;
    { Settings. }
    SspEnabled, LeEnabled, ScEnabled, WidebandSpeechEnabled, LinkSecurity: Boolean;
    Connectable, Discoverable: Boolean;
    MicrosoftOpcode: Word;
    { From the controller. }
    HciVersion: Byte;
    Features: array[0..2, 0..7] of Byte;
    MaximumPage: Byte;
    Commands: array[0..63] of Byte;
    LeFeatures: array[0..7] of Byte;
    BredrEnabled: Boolean;
    Authenticated: Boolean;
    ErroneousDataReporting: Byte;
    LeMaximumTxLength, LeMaximumTxTime: Word;
    PageScanInterval, PageScanWindow: Word;
    PageScanType: Byte;
    { hdev->voice_setting (Read Voice Setting). }
    VoiceSetting: Word;
    ClassOfDevice: array[0..2] of Byte;
    InquiryTxPower: ShortInt;
    PageScan, InquiryScan: Boolean;
    AddressResolution: Boolean;
    Eir: array[0..239] of Byte;
    MicrosoftFeatures: QWord;
    MicrosoftAvailable: Boolean;
    { Which extended features page the "more" step reads next. }
    NextPage: Byte;
    { What the host writes. }
    WantedClass: array[0..2] of Byte;
    Name: array[0..247] of Char;
    UuidCount: Integer;
    Uuids: array[0..MaximumInitUuids - 1] of Word;
  end;

{ A fresh state with the host's settings. }
procedure StartInitState(out State: TInitState);
{ The command of Step, False if the step sends nothing now. }
function PlanInitStep(Step: TInitStep; var State: TInitState; out Command: TInitCommand): Boolean;
{ A step that may send again (the extended features pages). }
function InitStepRepeats(Step: TInitStep; const State: TInitState): Boolean;
{ What the answer (status 0, return parameters with the status first)
  changes; False if Linux takes it as a failure all the same (a buffer
  size of zero). }
function AbsorbInitReply(var State: TInitState; const Command: TInitCommand; Reply: PByte;
  Length: LongWord): Boolean;
{ The EIR data (240 bytes) the host writes. }
procedure BuildInitEir(const State: TInitState; out Data: array of Byte);

{ Stage boundaries, for the log: 1 to 4 the initialization's stages,
  5 the Microsoft extension, 6 powering on. }
function InitStepStage(Step: TInitStep): Integer;
{ The command's name in the Core specification, for the log and the
  failure's message ('Vendor command' for one it does not name). }
function InitCommandName(Opcode: Word): PChar;

{ The capabilities reads of Read Local Supported Codecs (v1) or v2's
  answer: Count commands (id, company, vendor, transport, direction). }
type
  TCodecCapabilitiesRead = record
    Count: Integer;
    Items: array[0..63] of array[0..6] of Byte;
  end;

{ False if the answer is cut short (then nothing is read). Without
  Read Local Supported Codec Capabilities listed, nothing is read. }
function PlanCodecCapabilities(const State: TInitState; Version2: Boolean; Reply: PByte; Length: LongWord;
  out Reads: TCodecCapabilitiesRead): Boolean;

implementation

uses
  Runtime.Memory;

const
  OpSetEventMask = $0C01;
  OpReset = $0C03;
  OpSetEventFilter = $0C05;
  OpReadStoredLinkKey = $0C0D;
  OpDeleteStoredLinkKey = $0C12;
  OpWriteLocalName = $0C13;
  OpReadLocalName = $0C14;
  OpWriteConnectionAcceptTimeout = $0C16;
  OpWriteScanEnable = $0C1A;
  OpReadPageScanActivity = $0C1B;
  OpWritePageScanActivity = $0C1C;
  OpWriteAuthEnable = $0C20;
  OpReadClassOfDevice = $0C23;
  OpWriteClassOfDevice = $0C24;
  OpReadVoiceSetting = $0C25;
  OpWriteSyncFlowControl = $0C2F;
  OpReadSupportedIac = $0C38;
  OpReadCurrentIacLap = $0C39;
  OpWriteInquiryMode = $0C45;
  OpReadPageScanType = $0C46;
  OpWritePageScanType = $0C47;
  OpWriteEir = $0C52;
  OpWriteSspMode = $0C56;
  OpReadInquiryTxPower = $0C58;
  OpReadDefaultErroneousDataReporting = $0C5A;
  OpWriteDefaultErroneousDataReporting = $0C5B;
  OpSetEventMaskPage2 = $0C63;
  OpWriteLeHostSupported = $0C6D;
  OpReadSyncTrainParameters = $0C77;
  OpWriteScSupport = $0C7A;
  OpWriteDefaultLinkPolicy = $080F;
  OpReadLocalVersion = $1001;
  OpReadLocalCommands = $1002;
  OpReadLocalFeatures = $1003;
  OpReadLocalExtendedFeatures = $1004;
  OpReadBufferSize = $1005;
  OpReadBdAddr = $1009;
  OpReadLocalCodecs = $100B;
  OpReadLocalPairingOptions = $100C;
  OpReadLocalCodecsV2 = $100D;
  OpReadLocalCodecCapabilities = $100E;
  OpGetMwsTransportConfiguration = $140C;
  OpLeSetEventMask = $2001;
  OpLeReadBufferSize = $2002;
  OpLeReadLocalFeatures = $2003;
  OpLeReadAdvertisingTxPower = $2007;
  OpLeReadAcceptListSize = $200F;
  OpLeClearAcceptList = $2010;
  OpLeReadSupportedStates = $201C;
  OpLeReadDefaultDataLength = $2023;
  OpLeWriteDefaultDataLength = $2024;
  OpLeClearResolvingList = $2029;
  OpLeReadResolvingListSize = $202A;
  OpLeSetAddressResolution = $202D;
  OpLeSetRpaTimeout = $202E;
  OpLeReadMaximumDataLength = $202F;
  OpLeSetDefaultPhy = $2031;
  OpLeReadAdvertisingSets = $203B;
  OpLeReadTransmitPower = $204B;
  OpLeReadBufferSizeV2 = $2060;
  OpLeSetHostFeature = $2074;

  { LMP features, page 0. }
  LmpRoleSwitch = $20;    { [0] }
  LmpHold = $40;          { [0] }
  LmpSniff = $80;         { [0] }
  LmpPark = $01;          { [1] }
  LmpRssiInquiry = $40;   { [3] }
  LmpEsco = $80;          { [3] }
  LmpNoBredr = $20;       { [4] }
  LmpLe = $40;            { [4] }
  LmpSniffSubrating = $02; { [5] }
  LmpPauseEncryption = $04; { [5] }
  LmpExtendedInquiry = $01; { [6] }
  LmpErroneousDataReporting = $20; { [6] }
  LmpSimplePairing = $08; { [6] }
  LmpNoFlush = $40;       { [6] }
  LmpLinkSupervisionTimeout = $01; { [7] }
  LmpInquiryTxPower = $02; { [7] }
  LmpExtendedFeatures = $80; { [7] }
  { Page 1 (host). }
  LmpHostSsp = $01;
  LmpHostLe = $02;
  LmpHostLeBredr = $04;
  LmpHostSc = $08;
  { Page 2. }
  LmpCpbCentral = $01;
  LmpCpbPeripheral = $02;
  LmpSyncTrain = $04;
  LmpSecureConnections = $01; { [1] }
  LmpPing = $02;          { [1] }
  { LE features. }
  LeEncryption = $01;
  LeConnectionParameterRequest = $02;
  LePing = $10;
  LeDataLengthExtension = $20;
  LeLinkLayerPrivacy = $40;
  LeExtendedScanPolicy = $80;
  LePhy2M = $01;          { [1] }
  LePhyCoded = $08;       { [1] }
  LeExtendedAdvertising = $10; { [1] }
  LeChannelSelection2 = $40; { [1] }
  LePastReceiver = $02;   { [3] }
  LeCisCentral = $10;     { [3] }
  LeCisPeripheral = $20;  { [3] }
  LeIsoBroadcaster = $40; { [3] }

  MaximumPages = 3;
  BluetoothVersion11 = 1;
  BluetoothVersion12 = 2;
  RpaTimeoutSeconds = 15 * 60;
  DefaultPageScanInterval = $0800;
  DefaultPageScanWindow = $0012;
  ConnectionAcceptTimeout = $7D00;
  LeMinimumMtu = $1B;
  MicrosoftReadFeatures = $00;
  MicrosoftFilterEnable = $05;
  MicrosoftLeAdvertisementMonitor = $08;
  EirNameShort = $08;
  EirNameComplete = $09;
  EirTxPower = $0A;
  EirUuid16All = $03;
  EirUuid16Some = $02;
  EirLength = 240;
  ShortNameLength = 48;
  PnpInformation = $1200;

function Feature(const State: TInitState; Page, Index: Integer; Mask: Byte): Boolean; inline;
begin
  Result := (State.Features[Page, Index] and Mask) <> 0;
end;

function Supports(const State: TInitState; Index: Integer; Mask: Byte): Boolean; inline;
begin
  Result := (State.Commands[Index] and Mask) <> 0;
end;

function LeFeature(const State: TInitState; Index: Integer; Mask: Byte): Boolean; inline;
begin
  Result := (State.LeFeatures[Index] and Mask) <> 0;
end;

function IsBredrCapable(const State: TInitState): Boolean;
begin
  Result := not Feature(State, 0, 4, LmpNoBredr);
end;

function IsLeCapable(const State: TInitState): Boolean;
begin
  Result := Feature(State, 0, 4, LmpLe);
end;

function IsSspCapable(const State: TInitState): Boolean;
begin
  Result := Feature(State, 0, 6, LmpSimplePairing);
end;

function IsExtendedFeaturesCapable(const State: TInitState): Boolean;
begin
  Result := Feature(State, 0, 7, LmpExtendedFeatures);
end;

function IsExtendedAdvertisingCapable(const State: TInitState): Boolean;
begin
  Result := LeFeature(State, 1, LeExtendedAdvertising);
end;

function IsCisCapable(const State: TInitState): Boolean;
begin
  Result := LeFeature(State, 3, LeCisCentral) or LeFeature(State, 3, LeCisPeripheral);
end;

function IsIsoCapable(const State: TInitState): Boolean;
begin
  Result := IsCisCapable(State) or LeFeature(State, 3, LeIsoBroadcaster);
end;

function IsLeEnabled(const State: TInitState): Boolean;
begin
  Result := IsLeCapable(State) and State.LeEnabled;
end;

function IsBredrScEnabled(const State: TInitState): Boolean;
begin
  Result := Feature(State, 2, 1, LmpSecureConnections) and State.ScEnabled;
end;

procedure StartInitState(out State: TInitState);
const
  Name = 'FreePascalOS';
var
  Index: Integer;
begin
  ZeroMemory(@State, SizeOf(State));
  State.SspEnabled := True;
  State.LeEnabled := True;
  State.ScEnabled := True;
  State.WidebandSpeechEnabled := True;
  State.VoiceSetting := $0060;
  State.Connectable := True;
  State.BredrEnabled := True;
  State.LeMaximumTxLength := $001B;
  State.LeMaximumTxTime := $0148;
  State.InquiryTxPower := InitTxPowerInvalid;
  { A computer, laptop. }
  State.WantedClass[0] := $0C;
  State.WantedClass[1] := $01;
  State.WantedClass[2] := $00;
  for Index := 1 to Length(Name) do
    State.Name[Index - 1] := Name[Index];
end;

procedure Clear(out Command: TInitCommand; Opcode: Word; MustSucceed: Boolean);
begin
  ZeroMemory(@Command, SizeOf(Command));
  Command.Opcode := Opcode;
  Command.MustSucceed := MustSucceed;
end;

procedure PutWord(var Command: TInitCommand; Offset: Integer; Value: Word);
begin
  Command.Parameters[Offset] := Byte(Value);
  Command.Parameters[Offset + 1] := Byte(Value shr 8);
end;

procedure BuildEventMask(const State: TInitState; var Events: array of Byte);
begin
  Events[0] := $FF;
  Events[1] := $FF;
  Events[2] := $FB;
  Events[3] := $FF;
  Events[4] := 0;
  Events[5] := 0;
  Events[6] := 0;
  Events[7] := 0;
  if IsBredrCapable(State) then
    Events[4] := Events[4] or $01
  else
  begin
    ZeroMemory(@Events[0], 8);
    Events[1] := Events[1] or $20 or $40 or $80;
    if Supports(State, 0, $20) then
    begin
      Events[0] := Events[0] or $10;
      Events[2] := Events[2] or $04;
      Events[3] := Events[3] or $02;
    end;
    if Supports(State, 2, $80) then
      Events[1] := Events[1] or $08;
    if LeFeature(State, 0, LeEncryption) then
    begin
      Events[0] := Events[0] or $80;
      Events[5] := Events[5] or $80;
    end;
  end;
  if Feature(State, 0, 3, LmpRssiInquiry) then
    Events[4] := Events[4] or $02;
  if IsExtendedFeaturesCapable(State) then
    Events[4] := Events[4] or $04;
  if Feature(State, 0, 3, LmpEsco) then
    Events[5] := Events[5] or $08 or $10;
  if Feature(State, 0, 5, LmpSniffSubrating) then
    Events[5] := Events[5] or $20;
  if Feature(State, 0, 5, LmpPauseEncryption) then
    Events[5] := Events[5] or $80;
  if Feature(State, 0, 6, LmpExtendedInquiry) then
    Events[5] := Events[5] or $40;
  if Feature(State, 0, 6, LmpNoFlush) then
    Events[7] := Events[7] or $01;
  if Feature(State, 0, 7, LmpLinkSupervisionTimeout) then
    Events[6] := Events[6] or $80;
  if IsSspCapable(State) then
  begin
    Events[6] := Events[6] or $3F;
    Events[7] := Events[7] or $04 or $08 or $10;
  end;
  if IsLeCapable(State) then
    Events[7] := Events[7] or $20;
end;

procedure BuildLeEventMask(const State: TInitState; var Events: array of Byte);
begin
  ZeroMemory(@Events[0], 8);
  if LeFeature(State, 0, LeEncryption) then
    Events[0] := Events[0] or $10;
  if LeFeature(State, 0, LeConnectionParameterRequest) then
    Events[0] := Events[0] or $20;
  if LeFeature(State, 0, LeDataLengthExtension) then
    Events[0] := Events[0] or $40;
  if LeFeature(State, 0, LeLinkLayerPrivacy) or IsExtendedAdvertisingCapable(State) then
    Events[1] := Events[1] or $02;
  if LeFeature(State, 0, LeExtendedScanPolicy) then
    Events[1] := Events[1] or $04;
  if LeFeature(State, 1, LeChannelSelection2) then
    Events[2] := Events[2] or $08;
  if Supports(State, 26, $08) then
    Events[0] := Events[0] or $02;
  if Supports(State, 26, $10) then
    Events[0] := Events[0] or $01;
  if Supports(State, 27, $04) then
    Events[0] := Events[0] or $04;
  if Supports(State, 27, $20) then
    Events[0] := Events[0] or $08;
  if Supports(State, 34, $02) then
    Events[0] := Events[0] or $80;
  if Supports(State, 34, $04) then
    Events[1] := Events[1] or $01;
  if Supports(State, 35, $20 or $40) then
    Events[1] := Events[1] or $08;
  if Supports(State, 37, $20) and Supports(State, 37, $40) then
    Events[1] := Events[1] or $10;
  if IsExtendedAdvertisingCapable(State) then
    Events[2] := Events[2] or $02;
  if LeFeature(State, 3, LePastReceiver) then
    Events[2] := Events[2] or $80;
  if IsCisCapable(State) then
  begin
    Events[3] := Events[3] or $01;
    if LeFeature(State, 3, LeCisPeripheral) then
      Events[3] := Events[3] or $02;
  end;
  if LeFeature(State, 3, LeIsoBroadcaster) then
  begin
    Events[1] := Events[1] or $20 or $40 or $80;
    Events[3] := Events[3] or $04 or $08 or $10 or $20;
    Events[4] := Events[4] or $02;
  end;
end;

function PlanInitStep(Step: TInitStep; var State: TInitState; out Command: TInitCommand): Boolean;
var
  Policy: Word;
  Events: array[0..7] of Byte;
  Changed: Boolean;
  Phys: Byte;
  Scan: Byte;
  Index: Integer;
  Eir: array[0..EirLength - 1] of Byte;
begin
  Result := False;
  Clear(Command, 0, True);
  { br_init2 only on BR/EDR controllers (an LE-only one has BR/EDR
    off), the LE stages only on LE ones. }
  if (Step >= StepReadBufferSize) and (Step <= StepWriteSyncFlowControl) and not IsBredrCapable(State) then
  begin
    State.BredrEnabled := False;
    Exit;
  end;
  if (((Step >= StepLeReadLocalFeatures) and (Step <= StepLeReadSupportedStates)) or
     ((Step >= StepLeSetEventMask) and (Step <= StepLeSetHostFeature)) or
     ((Step >= StepLeWriteDefaultDataLength) and (Step <= StepLeSetDefaultPhy))) and not IsLeCapable(State) then
    Exit;
  case Step of
    StepReset:
      if (State.Quirks and InitQuirkResetOnClose) = 0 then
      begin
        Clear(Command, OpReset, True);
        Result := True;
      end;
    StepReadLocalFeatures:
      begin
        Clear(Command, OpReadLocalFeatures, True);
        Result := True;
      end;
    StepReadLocalVersion:
      begin
        Clear(Command, OpReadLocalVersion, True);
        Result := True;
      end;
    StepReadBdAddr:
      begin
        Clear(Command, OpReadBdAddr, True);
        Result := True;
      end;
    StepReadLocalCommands:
      if State.HciVersion > BluetoothVersion11 then
      begin
        Clear(Command, OpReadLocalCommands, True);
        Result := True;
      end;
    StepWriteSspMode:
      if IsSspCapable(State) and State.SspEnabled then
      begin
        State.MaximumPage := 1;
        Clear(Command, OpWriteSspMode, True);
        Command.Length := 1;
        Command.Parameters[0] := 1;
        Result := True;
      end;
    StepWriteEmptyEir:
      if IsSspCapable(State) and not State.SspEnabled then
      begin
        ZeroMemory(@State.Eir, SizeOf(State.Eir));
        Clear(Command, OpWriteEir, True);
        Command.Length := 1 + EirLength;
        Result := True;
      end;
    StepWriteInquiryMode:
      if Feature(State, 0, 3, LmpRssiInquiry) then
      begin
        Clear(Command, OpWriteInquiryMode, True);
        Command.Length := 1;
        if Feature(State, 0, 6, LmpExtendedInquiry) then
          Command.Parameters[0] := 2
        else
          Command.Parameters[0] := 1;
        Result := True;
      end;
    StepReadInquiryTxPower:
      if Feature(State, 0, 7, LmpInquiryTxPower) then
      begin
        Clear(Command, OpReadInquiryTxPower, True);
        Result := True;
      end;
    StepReadExtendedFeatures1:
      if IsExtendedFeaturesCapable(State) then
      begin
        Clear(Command, OpReadLocalExtendedFeatures, True);
        Command.Length := 1;
        Command.Parameters[0] := 1;
        Result := True;
      end;
    StepWriteAuthEnable, StepPowerWriteAuthEnable:
      if State.LinkSecurity <> State.Authenticated then
      begin
        Clear(Command, OpWriteAuthEnable, True);
        Command.Length := 1;
        Command.Parameters[0] := Ord(State.LinkSecurity);
        Result := True;
      end;
    StepReadBufferSize:
      begin
        Clear(Command, OpReadBufferSize, True);
        Result := True;
      end;
    StepReadClassOfDevice:
      begin
        Clear(Command, OpReadClassOfDevice, True);
        Result := True;
      end;
    StepReadLocalName:
      begin
        Clear(Command, OpReadLocalName, True);
        Result := True;
      end;
    StepReadVoiceSetting:
      if Supports(State, 9, $04) then
      begin
        Clear(Command, OpReadVoiceSetting, True);
        Result := True;
      end;
    StepReadSupportedIac:
      begin
        Clear(Command, OpReadSupportedIac, True);
        Result := True;
      end;
    StepReadCurrentIacLap:
      begin
        Clear(Command, OpReadCurrentIacLap, True);
        Result := True;
      end;
    StepClearEventFilter, StepWriteSyncFlowControl:
      { No event filter was configured; the controller's SCO flow
        control is used only with a quirk no Intel controller has. }
      ;
    StepWriteConnectionAcceptTimeout:
      begin
        Clear(Command, OpWriteConnectionAcceptTimeout, True);
        Command.Length := 2;
        PutWord(Command, 0, ConnectionAcceptTimeout);
        Result := True;
      end;
    StepLeReadLocalFeatures:
      begin
        Clear(Command, OpLeReadLocalFeatures, True);
        Result := True;
      end;
    StepLeReadBufferSize:
      begin
        if IsIsoCapable(State) and Supports(State, 41, $20) then
          Clear(Command, OpLeReadBufferSizeV2, True)
        else
          Clear(Command, OpLeReadBufferSize, True);
        Result := True;
      end;
    StepLeReadSupportedStates:
      begin
        Clear(Command, OpLeReadSupportedStates, True);
        Result := True;
      end;
    StepSetEventMask:
      if State.HciVersion >= BluetoothVersion12 then
      begin
        BuildEventMask(State, Events);
        Clear(Command, OpSetEventMask, True);
        Command.Length := 8;
        Move(Events[0], Command.Parameters[0], 8);
        Result := True;
      end;
    StepReadStoredLinkKey:
      if Supports(State, 6, $20) then
      begin
        Clear(Command, OpReadStoredLinkKey, True);
        Command.Length := 7;
        Command.Parameters[6] := 1;
        Result := True;
      end;
    StepWriteDefaultLinkPolicy:
      if Supports(State, 5, $10) then
      begin
        Policy := 0;
        if Feature(State, 0, 0, LmpRoleSwitch) then
          Policy := Policy or $0001;
        if Feature(State, 0, 0, LmpHold) then
          Policy := Policy or $0002;
        if Feature(State, 0, 0, LmpSniff) then
          Policy := Policy or $0004;
        if Feature(State, 0, 1, LmpPark) then
          Policy := Policy or $0008;
        Clear(Command, OpWriteDefaultLinkPolicy, True);
        Command.Length := 2;
        PutWord(Command, 0, Policy);
        Result := True;
      end;
    StepReadPageScanActivity:
      if Supports(State, 8, $01) then
      begin
        Clear(Command, OpReadPageScanActivity, True);
        Result := True;
      end;
    StepReadDefaultErroneousDataReporting:
      if Supports(State, 18, $04) and Feature(State, 0, 6, LmpErroneousDataReporting) then
      begin
        Clear(Command, OpReadDefaultErroneousDataReporting, True);
        Result := True;
      end;
    StepReadPageScanType:
      if Supports(State, 13, $01) then
      begin
        Clear(Command, OpReadPageScanType, True);
        Result := True;
      end;
    StepReadExtendedFeaturesMore:
      begin
        if State.NextPage < 2 then
          State.NextPage := 2;
        if IsExtendedFeaturesCapable(State) and (State.NextPage < MaximumPages) and
           (State.NextPage <= State.MaximumPage) then
        begin
          Clear(Command, OpReadLocalExtendedFeatures, True);
          Command.Length := 1;
          Command.Parameters[0] := State.NextPage;
          Inc(State.NextPage);
          Result := True;
        end;
      end;
    StepLeSetEventMask:
      begin
        BuildLeEventMask(State, Events);
        Clear(Command, OpLeSetEventMask, True);
        Command.Length := 8;
        Move(Events[0], Command.Parameters[0], 8);
        Result := True;
      end;
    StepLeReadAdvertisingTxPower:
      if Supports(State, 25, $40) and not IsExtendedAdvertisingCapable(State) then
      begin
        Clear(Command, OpLeReadAdvertisingTxPower, True);
        Result := True;
      end;
    StepLeReadTransmitPower:
      if Supports(State, 38, $80) then
      begin
        Clear(Command, OpLeReadTransmitPower, True);
        Result := True;
      end;
    StepLeReadAcceptListSize:
      if Supports(State, 26, $40) then
      begin
        Clear(Command, OpLeReadAcceptListSize, True);
        Result := True;
      end;
    StepLeClearAcceptList:
      if Supports(State, 26, $80) then
      begin
        Clear(Command, OpLeClearAcceptList, True);
        Result := True;
      end;
    StepLeReadResolvingListSize:
      if Supports(State, 34, $40) then
      begin
        Clear(Command, OpLeReadResolvingListSize, True);
        Result := True;
      end;
    StepLeClearResolvingList:
      if Supports(State, 34, $20) then
      begin
        Clear(Command, OpLeClearResolvingList, True);
        Result := True;
      end;
    StepLeSetRpaTimeout:
      if Supports(State, 35, $04) then
      begin
        Clear(Command, OpLeSetRpaTimeout, True);
        Command.Length := 2;
        PutWord(Command, 0, RpaTimeoutSeconds);
        Result := True;
      end;
    StepLeReadMaximumDataLength:
      if LeFeature(State, 0, LeDataLengthExtension) then
      begin
        Clear(Command, OpLeReadMaximumDataLength, True);
        Result := True;
      end;
    StepLeReadDefaultDataLength:
      if LeFeature(State, 0, LeDataLengthExtension) then
      begin
        Clear(Command, OpLeReadDefaultDataLength, True);
        Result := True;
      end;
    StepLeReadAdvertisingSets:
      if IsExtendedAdvertisingCapable(State) then
      begin
        Clear(Command, OpLeReadAdvertisingSets, True);
        Result := True;
      end;
    StepWriteLeHostSupported:
      if IsBredrCapable(State) and (Ord(State.LeEnabled) <> Ord(Feature(State, 1, 0, LmpHostLe))) then
      begin
        Clear(Command, OpWriteLeHostSupported, True);
        Command.Length := 2;
        Command.Parameters[0] := Ord(State.LeEnabled);
        Result := True;
      end;
    StepLeSetHostFeature:
      if IsCisCapable(State) then
      begin
        Clear(Command, OpLeSetHostFeature, True);
        Command.Length := 2;
        Command.Parameters[0] := 32;
        Command.Parameters[1] := Ord(IsLeEnabled(State) and IsIsoCapable(State));
        Result := True;
      end;
    StepDeleteStoredLinkKey:
      if Supports(State, 6, $80) then
      begin
        Clear(Command, OpDeleteStoredLinkKey, True);
        Command.Length := 7;
        Command.Parameters[6] := 1;
        Result := True;
      end;
    StepSetEventMaskPage2:
      if Supports(State, 22, $04) then
      begin
        ZeroMemory(@Events, SizeOf(Events));
        Changed := False;
        if Feature(State, 2, 0, LmpCpbCentral) then
        begin
          Events[1] := Events[1] or $40 or $80;
          Events[2] := Events[2] or $08 or $20;
          Changed := True;
        end;
        if Feature(State, 2, 0, LmpCpbPeripheral) then
        begin
          Events[2] := Events[2] or $01 or $02 or $04 or $10;
          Changed := True;
        end;
        if Feature(State, 2, 1, LmpPing) or LeFeature(State, 0, LePing) then
        begin
          Events[2] := Events[2] or $80;
          Changed := True;
        end;
        if Changed then
        begin
          Clear(Command, OpSetEventMaskPage2, True);
          Command.Length := 8;
          Move(Events[0], Command.Parameters[0], 8);
          Result := True;
        end;
      end;
    StepReadLocalCodecs:
      { Its failures are only logged. }
      if Supports(State, 45, $04) then
      begin
        Clear(Command, OpReadLocalCodecsV2, False);
        Result := True;
      end
      else if Supports(State, 29, $20) then
      begin
        Clear(Command, OpReadLocalCodecs, False);
        Result := True;
      end;
    StepReadLocalPairingOptions:
      if Supports(State, 41, $08) then
      begin
        Clear(Command, OpReadLocalPairingOptions, True);
        Result := True;
      end;
    StepGetMwsTransportConfiguration:
      if Supports(State, 30, $08) then
      begin
        Clear(Command, OpGetMwsTransportConfiguration, True);
        Result := True;
      end;
    StepReadSyncTrainParameters:
      if Feature(State, 2, 0, LmpSyncTrain) then
      begin
        Clear(Command, OpReadSyncTrainParameters, True);
        Result := True;
      end;
    StepWriteScSupport:
      if State.SspEnabled and IsBredrScEnabled(State) then
      begin
        Clear(Command, OpWriteScSupport, True);
        Command.Length := 1;
        Command.Parameters[0] := 1;
        Result := True;
      end;
    StepWriteDefaultErroneousDataReporting:
      if Supports(State, 18, $08) and Feature(State, 0, 6, LmpErroneousDataReporting) and
         (Ord(State.WidebandSpeechEnabled) <> State.ErroneousDataReporting) then
      begin
        Clear(Command, OpWriteDefaultErroneousDataReporting, True);
        Command.Length := 1;
        Command.Parameters[0] := Ord(State.WidebandSpeechEnabled);
        Result := True;
      end;
    StepLeWriteDefaultDataLength:
      if LeFeature(State, 0, LeDataLengthExtension) then
      begin
        Clear(Command, OpLeWriteDefaultDataLength, True);
        Command.Length := 4;
        PutWord(Command, 0, State.LeMaximumTxLength);
        PutWord(Command, 2, State.LeMaximumTxTime);
        Result := True;
      end;
    StepLeSetDefaultPhy:
      if Supports(State, 35, $20) then
      begin
        Phys := $01;
        if LeFeature(State, 1, LePhy2M) then
          Phys := Phys or $02;
        if LeFeature(State, 1, LePhyCoded) and ((State.Quirks and InitQuirkBrokenLeCoded) = 0) then
          Phys := Phys or $04;
        Clear(Command, OpLeSetDefaultPhy, True);
        Command.Length := 3;
        Command.Parameters[0] := 0;
        Command.Parameters[1] := Phys;
        Command.Parameters[2] := Phys;
        Result := True;
      end;
    StepMicrosoftReadFeatures:
      if State.MicrosoftOpcode <> 0 then
      begin
        Clear(Command, State.MicrosoftOpcode, False);
        Command.Length := 1;
        Command.Parameters[0] := MicrosoftReadFeatures;
        Result := True;
      end;
    StepMicrosoftFilterEnable:
      if State.MicrosoftAvailable and ((State.MicrosoftFeatures and MicrosoftLeAdvertisementMonitor) <> 0) then
      begin
        Clear(Command, State.MicrosoftOpcode, False);
        Command.Length := 2;
        Command.Parameters[0] := MicrosoftFilterEnable;
        Command.Parameters[1] := 1;
        Result := True;
      end;
    StepPowerWriteSspMode:
      if State.SspEnabled and not Feature(State, 1, 0, LmpHostSsp) then
      begin
        Clear(Command, OpWriteSspMode, True);
        Command.Length := 1;
        Command.Parameters[0] := 1;
        Result := True;
      end;
    StepPowerWriteScSupport:
      { Only right after the Simple Pairing Mode above. }
      if State.SspEnabled and IsBredrScEnabled(State) and not Feature(State, 1, 0, LmpHostSc) then
      begin
        Clear(Command, OpWriteScSupport, True);
        Command.Length := 1;
        Command.Parameters[0] := 1;
        Result := True;
      end;
    StepPowerWriteLeHostSupported:
      if State.LeEnabled and IsBredrCapable(State) and
         (not Feature(State, 1, 0, LmpHostLe) or Feature(State, 1, 0, LmpHostLeBredr)) then
      begin
        Clear(Command, OpWriteLeHostSupported, True);
        Command.Length := 2;
        Command.Parameters[0] := 1;
        Command.Parameters[1] := 0;
        Result := True;
      end;
    StepPowerLeAddressResolution:
      if State.LeEnabled and LeFeature(State, 0, LeLinkLayerPrivacy) and not State.AddressResolution then
      begin
        Clear(Command, OpLeSetAddressResolution, False);
        Command.Length := 1;
        Command.Parameters[0] := 1;
        Result := True;
      end;
    StepPowerPageScanActivity:
      if IsBredrCapable(State) and State.BredrEnabled and (State.HciVersion >= BluetoothVersion12) and
         ((State.PageScanInterval <> DefaultPageScanInterval) or (State.PageScanWindow <> DefaultPageScanWindow)) then
      begin
        Clear(Command, OpWritePageScanActivity, False);
        Command.Length := 4;
        PutWord(Command, 0, DefaultPageScanInterval);
        PutWord(Command, 2, DefaultPageScanWindow);
        Result := True;
      end;
    StepPowerPageScanType:
      if IsBredrCapable(State) and State.BredrEnabled and (State.HciVersion >= BluetoothVersion12) and
         (State.PageScanType <> 0) then
      begin
        Clear(Command, OpWritePageScanType, False);
        Command.Length := 1;
        Command.Parameters[0] := 0;
        Result := True;
      end;
    StepPowerScanEnable:
      if IsBredrCapable(State) and State.BredrEnabled then
      begin
        Scan := 0;
        if State.Connectable then
          Scan := Scan or $02;
        if State.Discoverable then
          Scan := Scan or $01;
        if (State.PageScan <> ((Scan and $02) <> 0)) or (State.InquiryScan <> ((Scan and $01) <> 0)) then
        begin
          Clear(Command, OpWriteScanEnable, False);
          Command.Length := 1;
          Command.Parameters[0] := Scan;
          Result := True;
        end;
      end;
    StepPowerClassOfDevice:
      if IsBredrCapable(State) and State.BredrEnabled and
         ((State.WantedClass[0] <> State.ClassOfDevice[0]) or (State.WantedClass[1] <> State.ClassOfDevice[1]) or
         (State.WantedClass[2] <> State.ClassOfDevice[2])) then
      begin
        Clear(Command, OpWriteClassOfDevice, False);
        Command.Length := 3;
        for Index := 0 to 2 do
          Command.Parameters[Index] := State.WantedClass[Index];
        Result := True;
      end;
    StepPowerLocalName:
      if IsBredrCapable(State) and State.BredrEnabled then
      begin
        Clear(Command, OpWriteLocalName, False);
        Command.Length := 248;
        Move(State.Name[0], Command.Parameters[0], 248);
        Result := True;
      end;
    StepPowerEir:
      if IsBredrCapable(State) and State.BredrEnabled and Feature(State, 0, 6, LmpExtendedInquiry) and
         State.SspEnabled then
      begin
        BuildInitEir(State, Eir);
        if not MemoryIsEqual(@Eir[0], @State.Eir[0], EirLength) then
        begin
          Move(Eir[0], State.Eir[0], EirLength);
          Clear(Command, OpWriteEir, False);
          Command.Length := 1 + EirLength;
          Command.Parameters[0] := 0;
          Move(Eir[0], Command.Parameters[1], EirLength);
          Result := True;
        end;
      end;
  end;
end;

function InitStepRepeats(Step: TInitStep; const State: TInitState): Boolean;
begin
  Result := (Step = StepReadExtendedFeaturesMore) and IsExtendedFeaturesCapable(State) and
    (State.NextPage < MaximumPages) and (State.NextPage <= State.MaximumPage);
end;

function ReadWord(Data: PByte): Word; inline;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function AbsorbInitReply(var State: TInitState; const Command: TInitCommand; Reply: PByte;
  Length: LongWord): Boolean;
var
  Page: Byte;
  Index: Integer;
begin
  Result := True;
  case Command.Opcode of
    OpReset:
      begin
        State.InquiryTxPower := InitTxPowerInvalid;
        State.AddressResolution := False;
      end;
    OpReadLocalFeatures:
      if Length >= 9 then
        Move(Reply[1], State.Features[0, 0], 8);
    OpReadLocalVersion:
      if Length >= 2 then
        State.HciVersion := Reply[1];
    OpReadLocalCommands:
      if Length >= 65 then
        Move(Reply[1], State.Commands[0], 64);
    OpReadLocalExtendedFeatures:
      if Length >= 11 then
      begin
        Page := Reply[1];
        if State.MaximumPage < Reply[2] then
          State.MaximumPage := Reply[2];
        if Page < MaximumPages then
          Move(Reply[3], State.Features[Page, 0], 8);
      end;
    OpWriteSspMode:
      begin
        if Command.Parameters[0] <> 0 then
          State.Features[1, 0] := State.Features[1, 0] or LmpHostSsp
        else
          State.Features[1, 0] := State.Features[1, 0] and not LmpHostSsp;
        State.SspEnabled := Command.Parameters[0] <> 0;
      end;
    OpWriteScSupport:
      if Command.Parameters[0] <> 0 then
        State.Features[1, 0] := State.Features[1, 0] or LmpHostSc
      else
        State.Features[1, 0] := State.Features[1, 0] and not LmpHostSc;
    OpWriteLeHostSupported:
      begin
        if Command.Parameters[0] <> 0 then
        begin
          State.Features[1, 0] := State.Features[1, 0] or LmpHostLe;
          State.LeEnabled := True;
        end
        else
        begin
          State.Features[1, 0] := State.Features[1, 0] and not LmpHostLe;
          State.LeEnabled := False;
        end;
        if Command.Parameters[1] <> 0 then
          State.Features[1, 0] := State.Features[1, 0] or LmpHostLeBredr
        else
          State.Features[1, 0] := State.Features[1, 0] and not LmpHostLeBredr;
      end;
    OpWriteAuthEnable:
      State.Authenticated := Command.Parameters[0] <> 0;
    OpReadBufferSize:
      { No ACL buffers: Linux fails the command. }
      if (Length < 8) or (ReadWord(Reply + 1) = 0) or (ReadWord(Reply + 4) = 0) then
        Result := False;
    OpLeReadBufferSize, OpLeReadBufferSizeV2:
      if (Length >= 4) and (ReadWord(Reply + 1) <> 0) and (ReadWord(Reply + 1) < LeMinimumMtu) then
        Result := False;
    OpReadClassOfDevice:
      if Length >= 4 then
        for Index := 0 to 2 do
          State.ClassOfDevice[Index] := Reply[1 + Index];
    OpReadInquiryTxPower:
      if Length >= 2 then
        State.InquiryTxPower := ShortInt(Reply[1]);
    OpLeReadLocalFeatures:
      if Length >= 9 then
        Move(Reply[1], State.LeFeatures[0], 8);
    OpReadPageScanActivity:
      if Length >= 5 then
      begin
        State.PageScanInterval := ReadWord(Reply + 1);
        State.PageScanWindow := ReadWord(Reply + 3);
      end;
    OpReadPageScanType:
      if Length >= 2 then
        State.PageScanType := Reply[1];
    OpReadVoiceSetting:
      if Length >= 3 then
        State.VoiceSetting := ReadWord(Reply + 1);
    OpWritePageScanActivity:
      begin
        State.PageScanInterval := ReadWord(@Command.Parameters[0]);
        State.PageScanWindow := ReadWord(@Command.Parameters[2]);
      end;
    OpWritePageScanType:
      State.PageScanType := Command.Parameters[0];
    OpReadDefaultErroneousDataReporting:
      if Length >= 2 then
        State.ErroneousDataReporting := Reply[1];
    OpWriteDefaultErroneousDataReporting:
      State.ErroneousDataReporting := Command.Parameters[0];
    OpLeReadMaximumDataLength:
      if Length >= 9 then
      begin
        State.LeMaximumTxLength := ReadWord(Reply + 1);
        State.LeMaximumTxTime := ReadWord(Reply + 3);
      end;
    OpWriteScanEnable:
      begin
        State.InquiryScan := (Command.Parameters[0] and $01) <> 0;
        State.PageScan := (Command.Parameters[0] and $02) <> 0;
      end;
    OpWriteClassOfDevice:
      for Index := 0 to 2 do
        State.ClassOfDevice[Index] := Command.Parameters[Index];
    OpLeSetAddressResolution:
      State.AddressResolution := Command.Parameters[0] <> 0;
  else
    if (State.MicrosoftOpcode <> 0) and (Command.Opcode = State.MicrosoftOpcode) and
       (Command.Parameters[0] = MicrosoftReadFeatures) then
    begin
      { Status, sub-opcode, features (8), prefix length, prefix. }
      if (Length >= 11) and (Reply[1] = MicrosoftReadFeatures) and (Length >= 11 + LongWord(Reply[10])) then
      begin
        State.MicrosoftFeatures := 0;
        for Index := 7 downto 0 do
          State.MicrosoftFeatures := (State.MicrosoftFeatures shl 8) or Reply[2 + Index];
        State.MicrosoftAvailable := True;
      end
      else
      begin
        State.MicrosoftAvailable := False;
        Result := False;
      end;
    end;
  end;
end;

procedure BuildInitEir(const State: TInitState; out Data: array of Byte);
var
  Position, NameLength, Start, Index: Integer;
begin
  ZeroMemory(@Data[0], EirLength);
  Position := 0;
  NameLength := 0;
  while (NameLength < 248) and (State.Name[NameLength] <> #0) do
    Inc(NameLength);
  if NameLength > 0 then
  begin
    if NameLength > ShortNameLength then
    begin
      NameLength := ShortNameLength;
      Data[1] := EirNameShort;
    end
    else
      Data[1] := EirNameComplete;
    Data[0] := NameLength + 1;
    Move(State.Name[0], Data[2], NameLength);
    Inc(Position, NameLength + 2);
  end;
  if State.InquiryTxPower <> InitTxPowerInvalid then
  begin
    Data[Position] := 2;
    Data[Position + 1] := EirTxPower;
    Data[Position + 2] := Byte(State.InquiryTxPower);
    Inc(Position, 3);
  end;
  { The 16-bit service class UUIDs from 1100h, without PnP Information. }
  if EirLength - Position < 4 then
    Exit;
  Start := -1;
  for Index := 0 to State.UuidCount - 1 do
  begin
    if (State.Uuids[Index] < $1100) or (State.Uuids[Index] = PnpInformation) then
      Continue;
    if Start < 0 then
    begin
      Start := Position;
      Data[Start] := 1;
      Data[Start + 1] := EirUuid16All;
      Inc(Position, 2);
    end;
    if Position + 2 > EirLength then
    begin
      Data[Start + 1] := EirUuid16Some;
      Break;
    end;
    Data[Position] := Byte(State.Uuids[Index]);
    Data[Position + 1] := Byte(State.Uuids[Index] shr 8);
    Inc(Position, 2);
    Inc(Data[Start], 2);
  end;
end;

function InitStepStage(Step: TInitStep): Integer;
begin
  if Step <= StepReadBdAddr then
    Result := 1
  else if Step <= StepLeReadSupportedStates then
    Result := 2
  else if Step <= StepLeSetHostFeature then
    Result := 3
  else if Step <= StepLeSetDefaultPhy then
    Result := 4
  else if Step <= StepMicrosoftFilterEnable then
    Result := 5
  else
    Result := 6;
end;

function InitCommandName(Opcode: Word): PChar;
begin
  case Opcode of
    OpSetEventMask: Result := 'Set Event Mask';
    OpReset: Result := 'Reset';
    OpSetEventFilter: Result := 'Set Event Filter';
    OpReadStoredLinkKey: Result := 'Read Stored Link Key';
    OpDeleteStoredLinkKey: Result := 'Delete Stored Link Key';
    OpWriteLocalName: Result := 'Write Local Name';
    OpReadLocalName: Result := 'Read Local Name';
    OpWriteConnectionAcceptTimeout: Result := 'Write Connection Accept Timeout';
    OpWriteScanEnable: Result := 'Write Scan Enable';
    OpReadPageScanActivity: Result := 'Read Page Scan Activity';
    OpWritePageScanActivity: Result := 'Write Page Scan Activity';
    OpWriteAuthEnable: Result := 'Write Authentication Enable';
    OpReadClassOfDevice: Result := 'Read Class of Device';
    OpWriteClassOfDevice: Result := 'Write Class of Device';
    OpReadVoiceSetting: Result := 'Read Voice Setting';
    OpWriteSyncFlowControl: Result := 'Write Synchronous Flow Control Enable';
    OpReadSupportedIac: Result := 'Read Number of Supported IAC';
    OpReadCurrentIacLap: Result := 'Read Current IAC LAP';
    OpWriteInquiryMode: Result := 'Write Inquiry Mode';
    OpReadPageScanType: Result := 'Read Page Scan Type';
    OpWritePageScanType: Result := 'Write Page Scan Type';
    OpWriteEir: Result := 'Write Extended Inquiry Response';
    OpWriteSspMode: Result := 'Write Simple Pairing Mode';
    OpReadInquiryTxPower: Result := 'Read Inquiry Response Transmit Power Level';
    OpReadDefaultErroneousDataReporting: Result := 'Read Default Erroneous Data Reporting';
    OpWriteDefaultErroneousDataReporting: Result := 'Write Default Erroneous Data Reporting';
    OpSetEventMaskPage2: Result := 'Set Event Mask Page 2';
    OpWriteLeHostSupported: Result := 'Write LE Host Support';
    OpReadSyncTrainParameters: Result := 'Read Synchronization Train Parameters';
    OpWriteScSupport: Result := 'Write Secure Connections Host Support';
    OpWriteDefaultLinkPolicy: Result := 'Write Default Link Policy Settings';
    OpReadLocalVersion: Result := 'Read Local Version Information';
    OpReadLocalCommands: Result := 'Read Local Supported Commands';
    OpReadLocalFeatures: Result := 'Read Local Supported Features';
    OpReadLocalExtendedFeatures: Result := 'Read Local Extended Features';
    OpReadBufferSize: Result := 'Read Buffer Size';
    OpReadBdAddr: Result := 'Read BD_ADDR';
    OpReadLocalCodecs: Result := 'Read Local Supported Codecs';
    OpReadLocalPairingOptions: Result := 'Read Local Simple Pairing Options';
    OpReadLocalCodecsV2: Result := 'Read Local Supported Codecs V2';
    OpReadLocalCodecCapabilities: Result := 'Read Local Supported Codec Capabilities';
    OpGetMwsTransportConfiguration: Result := 'Get MWS Transport Layer Configuration';
    OpLeSetEventMask: Result := 'LE Set Event Mask';
    OpLeReadBufferSize: Result := 'LE Read Buffer Size';
    OpLeReadLocalFeatures: Result := 'LE Read Local Supported Features';
    OpLeReadAdvertisingTxPower: Result := 'LE Read Advertising Physical Channel Tx Power';
    OpLeReadAcceptListSize: Result := 'LE Read Filter Accept List Size';
    OpLeClearAcceptList: Result := 'LE Clear Filter Accept List';
    OpLeReadSupportedStates: Result := 'LE Read Supported States';
    OpLeReadDefaultDataLength: Result := 'LE Read Suggested Default Data Length';
    OpLeWriteDefaultDataLength: Result := 'LE Write Suggested Default Data Length';
    OpLeClearResolvingList: Result := 'LE Clear Resolving List';
    OpLeReadResolvingListSize: Result := 'LE Read Resolving List Size';
    OpLeSetAddressResolution: Result := 'LE Set Address Resolution Enable';
    OpLeSetRpaTimeout: Result := 'LE Set Resolvable Private Address Timeout';
    OpLeReadMaximumDataLength: Result := 'LE Read Maximum Data Length';
    OpLeSetDefaultPhy: Result := 'LE Set Default PHY';
    OpLeReadAdvertisingSets: Result := 'LE Read Number of Supported Advertising Sets';
    OpLeReadTransmitPower: Result := 'LE Read Transmit Power';
    OpLeReadBufferSizeV2: Result := 'LE Read Buffer Size V2';
    OpLeSetHostFeature: Result := 'LE Set Host Feature';
  else
    Result := 'Vendor command';
  end;
end;

procedure AddRead(var Reads: TCodecCapabilitiesRead; Id: Byte; Company, Vendor: Word; Transport: Byte);
begin
  if Reads.Count > High(Reads.Items) then
    Exit;
  Reads.Items[Reads.Count][0] := Id;
  Reads.Items[Reads.Count][1] := Byte(Company);
  Reads.Items[Reads.Count][2] := Byte(Company shr 8);
  Reads.Items[Reads.Count][3] := Byte(Vendor);
  Reads.Items[Reads.Count][4] := Byte(Vendor shr 8);
  Reads.Items[Reads.Count][5] := Transport;
  Reads.Items[Reads.Count][6] := 0;
  Inc(Reads.Count);
end;

{ One read per transport bit (ACL 0, SCO 1, CIS 2, BIS 3). }
procedure AddReads(var Reads: TCodecCapabilitiesRead; Id: Byte; Company, Vendor: Word; Transports: Byte);
var
  Bit: Integer;
begin
  for Bit := 0 to 3 do
    if (Transports and (1 shl Bit)) <> 0 then
      AddRead(Reads, Id, Company, Vendor, Bit);
end;

function PlanCodecCapabilities(const State: TInitState; Version2: Boolean; Reply: PByte; Length: LongWord;
  out Reads: TCodecCapabilitiesRead): Boolean;
var
  Position, Count, Entry: LongWord;
  { Signed: an empty list (Count 0) runs no round (an unsigned counter
    to Count - 1 would run 4 billion of them). }
  Index: LongInt;
  Standard: array[0..63] of array[0..1] of Byte;
  StandardCount: LongWord;
begin
  ZeroMemory(@Reads, SizeOf(Reads));
  Result := False;
  if (Length < 2) or (Reply[0] <> 0) then
    Exit;
  Position := 1;
  Count := Reply[Position];
  Inc(Position);
  if Version2 then
    Entry := 2
  else
    Entry := 1;
  if Position + Count * Entry > Length then
    Exit;
  StandardCount := 0;
  for Index := 0 to LongInt(Count) - 1 do
  begin
    if StandardCount <= High(Standard) then
    begin
      Standard[StandardCount][0] := Reply[Position];
      if Version2 then
        Standard[StandardCount][1] := Reply[Position + 1]
      else
        Standard[StandardCount][1] := $03;
      Inc(StandardCount);
    end;
    Inc(Position, Entry);
  end;
  { Linux reads the standard codecs' capabilities before it looks at the
    vendor list; a cut short vendor list ends the reads there. }
  if Supports(State, 45, $08) then
    for Index := 0 to LongInt(StandardCount) - 1 do
      AddReads(Reads, Standard[Index][0], 0, 0, Standard[Index][1]);
  Result := True;
  if Position + 1 > Length then
    Exit;
  Count := Reply[Position];
  Inc(Position);
  if Version2 then
    Entry := 5
  else
    Entry := 4;
  if Position + Count * Entry > Length then
    Exit;
  if not Supports(State, 45, $08) then
    Exit;
  for Index := 0 to LongInt(Count) - 1 do
  begin
    if Version2 then
      AddReads(Reads, $FF, ReadWord(Reply + Position), ReadWord(Reply + Position + 2), Reply[Position + 4])
    else
      AddReads(Reads, $FF, ReadWord(Reply + Position), ReadWord(Reply + Position + 2), $03);
    Inc(Position, Entry);
  end;
end;

end.
