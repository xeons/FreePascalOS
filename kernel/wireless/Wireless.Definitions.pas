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
  IEEE 802.11 numbers the wireless layer and its drivers share: frame
  types, element identifiers, status and reason codes, and the mapping
  between channels and frequencies (802.11-2020 Annex E; 6 GHz from
  802.11ax-2021 27.3.23.2). Pure: no kernel state, so the host tests use
  it as it is.
}
unit Wireless.Definitions;

{$mode objfpc}

interface

const
  { Frame control: the type (bits 2-3) and subtype (bits 4-7) as one
    byte, the type and subtype bits in place. }
  FrameTypeMask = $0C;
  FrameTypeManagement = $00;
  FrameTypeControl = $04;
  FrameTypeData = $08;
  FrameSubtypeMask = $F0;

  FrameAssociationRequest = $00;
  FrameAssociationResponse = $10;
  FrameReassociationRequest = $20;
  FrameReassociationResponse = $30;
  FrameProbeRequest = $40;
  FrameProbeResponse = $50;
  FrameBeacon = $80;
  FrameDisassociation = $A0;
  FrameAuthentication = $B0;
  FrameDeauthentication = $C0;
  FrameAction = $D0;
  FrameData = $08;
  FrameNullData = $48;
  FrameQosData = $88;
  FrameQosNullData = $C8;

  { Frame control, second byte. }
  FrameFlagToDs = $01;
  FrameFlagFromDs = $02;
  FrameFlagMoreFragments = $04;
  FrameFlagRetry = $08;
  FrameFlagPowerManagement = $10;
  FrameFlagMoreData = $20;
  FrameFlagProtected = $40;
  FrameFlagOrder = $80;

  ManagementHeaderBytes = 24;
  QosControlBytes = 2;
  { The CCMP/GCMP header (packet number and key id) and their MIC. }
  CcmpHeaderBytes = 8;
  CcmpMicBytes = 8;
  Ccmp256MicBytes = 16;
  LlcSnapBytes = 8;
  MaximumWirelessFrameBytes = 2400;

  { Element identifiers. }
  ElementSsid = 0;
  ElementSupportedRates = 1;
  ElementDsParameters = 3;
  ElementTim = 5;
  ElementCountry = 7;
  ElementBssLoad = 11;
  ElementChallengeText = 16;
  ElementPowerCapability = 33;
  ElementSupportedChannels = 36;
  ElementHtCapabilities = 45;
  ElementRsn = 48;
  ElementExtendedRates = 50;
  ElementMobilityDomain = 54;
  ElementTimeoutInterval = 56;
  ElementSupportedOperatingClasses = 59;
  ElementHtOperation = 61;
  ElementManagementMic = 76;
  ElementExtendedCapabilities = 127;
  ElementVhtCapabilities = 191;
  ElementVhtOperation = 192;
  ElementReducedNeighborReport = 201;
  ElementVendor = 221;
  ElementRsnExtension = 244;
  ElementExtension = 255;
  { Extension element identifiers (after 255). }
  ExtensionOweDhParameter = 32;
  ExtensionHeCapabilities = 35;
  ExtensionHeOperation = 36;
  ExtensionPasswordIdentifier = 33;
  ExtensionAntiCloggingToken = 93;
  ExtensionRejectedGroups = 92;
  ExtensionHe6GhzCapabilities = 59;

  { RSN capabilities. }
  RsnCapabilityManagementRequired = $0040;
  RsnCapabilityManagementCapable = $0080;
  RsnCapabilityExtendedKeyId = $2000;
  { RSN extension, the first octet's capability bits (the low four bits
    are the field's length). }
  RsnExtensionHashToElement = $20;

  { Capability information. }
  CapabilityEss = $0001;
  CapabilityIbss = $0002;
  CapabilityPrivacy = $0010;
  CapabilityShortPreamble = $0020;
  CapabilitySpectrumManagement = $0100;
  CapabilityShortSlotTime = $0400;
  CapabilityRadioMeasurement = $1000;

  { Status codes. }
  StatusSuccess = 0;
  StatusUnspecifiedFailure = 1;
  StatusCapabilitiesUnsupported = 10;
  StatusNotSupportedAlgorithm = 13;
  StatusChallengeFailure = 15;
  StatusAuthenticationTimeout = 16;
  StatusApFull = 17;
  StatusBasicRatesUnsupported = 18;
  StatusTryAgainLater = 30;
  StatusRobustPolicyViolation = 31;
  StatusInvalidElement = 40;
  StatusInvalidGroupCipher = 41;
  StatusInvalidPairwiseCipher = 42;
  StatusInvalidAkm = 43;
  StatusInvalidRsnCapabilities = 45;
  StatusCipherRejected = 46;
  StatusInvalidPmkid = 53;
  StatusAntiCloggingTokenRequired = 76;
  StatusFiniteCyclicGroupUnsupported = 77;
  StatusUnknownPasswordIdentifier = 123;
  StatusSaeHashToElement = 126;
  StatusSaePublicKey = 127;

  { Reason codes. }
  ReasonUnspecified = 1;
  ReasonPreviousAuthenticationInvalid = 2;
  ReasonLeaving = 3;
  ReasonInactivity = 4;
  ReasonApBusy = 5;
  ReasonClass2FromNonAuthenticated = 6;
  ReasonClass3FromNonAssociated = 7;
  ReasonDisassociatedLeaving = 8;
  ReasonInvalidElement = 13;
  ReasonMicFailure = 14;
  ReasonFourWayHandshakeTimeout = 15;
  ReasonGroupKeyHandshakeTimeout = 16;
  ReasonIeDifferent = 17;
  ReasonInvalidAkm = 20;
  Reason8021XFailed = 23;

  { Action frame categories. }
  ActionCategorySaQuery = 8;
  SaQueryRequest = 0;
  SaQueryResponse = 1;

  EthernetTypeIpv4 = $0800;
  EthernetTypeArp = $0806;
  EthernetTypeIpv6 = $86DD;
  EthernetTypeEapol = $888E;

  { Bands. }
  Band24Gigahertz = 2;
  Band5Gigahertz = 5;
  Band6Gigahertz = 6;

type
  TWirelessAddress = array[0..5] of Byte;
  PWirelessAddress = ^TWirelessAddress;

{ The channel's centre frequency in MHz (0 if there is none). }
function ChannelToFrequency(Channel: LongWord; Band: LongWord): LongWord;
function FrequencyToChannel(Frequency: LongWord): LongWord;
function FrequencyBand(Frequency: LongWord): LongWord;
{ The 20 MHz preferred scanning channels of 6 GHz (every fourth from 5). }
function IsPreferredScanningChannel6Gigahertz(Channel: LongWord): Boolean;

function AddressIsZero(const Address: TWirelessAddress): Boolean;
function AddressIsGroup(const Address: TWirelessAddress): Boolean;
function AddressesEqual(const First, Second: TWirelessAddress): Boolean;

const
  BroadcastAddress: TWirelessAddress = ($FF, $FF, $FF, $FF, $FF, $FF);

implementation

function ChannelToFrequency(Channel: LongWord; Band: LongWord): LongWord;
begin
  Result := 0;
  case Band of
    Band24Gigahertz:
      if Channel = 14 then
        Result := 2484
      else if (Channel >= 1) and (Channel <= 13) then
        Result := 2407 + Channel * 5;
    Band5Gigahertz:
      if (Channel >= 182) and (Channel <= 196) then
        Result := 4000 + Channel * 5
      else if (Channel >= 1) and (Channel <= 177) then
        Result := 5000 + Channel * 5;
    Band6Gigahertz:
      { Channel 2 is the odd one at 5935 MHz. }
      if Channel = 2 then
        Result := 5935
      else if (Channel >= 1) and (Channel <= 233) then
        Result := 5950 + Channel * 5;
  end;
end;

function FrequencyBand(Frequency: LongWord): LongWord;
begin
  if (Frequency >= 2412) and (Frequency <= 2484) then
    Result := Band24Gigahertz
  else if Frequency = 5935 then
    Result := Band6Gigahertz
  else if (Frequency > 5950) and (Frequency <= 7115) then
    Result := Band6Gigahertz
  else if (Frequency >= 4910) and (Frequency <= 5895) then
    Result := Band5Gigahertz
  else
    Result := 0;
end;

function FrequencyToChannel(Frequency: LongWord): LongWord;
begin
  case FrequencyBand(Frequency) of
    Band24Gigahertz:
      if Frequency = 2484 then
        Result := 14
      else
        Result := (Frequency - 2407) div 5;
    Band5Gigahertz:
      if Frequency < 5000 then
        Result := (Frequency - 4000) div 5
      else
        Result := (Frequency - 5000) div 5;
    Band6Gigahertz:
      if Frequency = 5935 then
        Result := 2
      else
        Result := (Frequency - 5950) div 5;
  else
    Result := 0;
  end;
end;

function IsPreferredScanningChannel6Gigahertz(Channel: LongWord): Boolean;
begin
  Result := (Channel >= 5) and (Channel <= 229) and ((Channel - 5) mod 16 = 0);
end;

function AddressIsZero(const Address: TWirelessAddress): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if Address[Index] <> 0 then
      Exit(False);
  Result := True;
end;

function AddressIsGroup(const Address: TWirelessAddress): Boolean;
begin
  Result := (Address[0] and 1) <> 0;
end;

function AddressesEqual(const First, Second: TWirelessAddress): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

end.
