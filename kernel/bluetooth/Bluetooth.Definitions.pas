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
  The numbers of the Bluetooth Core specification the stack uses: HCI
  packet types, command opcodes, events and LE subevents, error codes,
  L2CAP channel identifiers and PSMs, and the address record. Plain
  constants, so the host tests use them too.
}
unit Bluetooth.Definitions;

{$mode objfpc}

interface

const
  { HCI packet types (the UART indicator byte; USB carries each kind on
    its own endpoint). }
  HciCommandPacket = $01;
  HciAclPacket = $02;
  HciScoPacket = $03;
  HciEventPacket = $04;

  HciMaximumEventLength = 2 + 255;
  HciCommandHeaderLength = 3;
  HciEventHeaderLength = 2;
  HciAclHeaderLength = 4;

  { Opcodes: OGF shl 10 or OCF. }
  { Link control (OGF 01h). }
  OpInquiry = $0401;
  OpInquiryCancel = $0402;
  OpCreateConnection = $0405;
  OpDisconnect = $0406;
  OpCreateConnectionCancel = $0408;
  OpAcceptConnectionRequest = $0409;
  OpRejectConnectionRequest = $040A;
  OpLinkKeyRequestReply = $040B;
  OpLinkKeyRequestNegativeReply = $040C;
  OpPinCodeRequestReply = $040D;
  OpPinCodeRequestNegativeReply = $040E;
  OpAuthenticationRequested = $0411;
  OpSetConnectionEncryption = $0413;
  OpRemoteNameRequest = $0419;
  OpRemoteNameRequestCancel = $041A;
  OpReadRemoteFeatures = $041B;
  OpIoCapabilityRequestReply = $042B;
  OpUserConfirmationRequestReply = $042C;
  OpUserConfirmationRequestNegativeReply = $042D;
  OpUserPasskeyRequestReply = $042E;
  OpUserPasskeyRequestNegativeReply = $042F;
  OpIoCapabilityRequestNegativeReply = $0434;
  { Link policy (OGF 02h). }
  OpWriteDefaultLinkPolicy = $080F;
  { Controller and baseband (OGF 03h). }
  OpSetEventMask = $0C01;
  OpReset = $0C03;
  OpWriteLocalName = $0C13;
  OpWritePageTimeout = $0C18;
  OpWriteScanEnable = $0C1A;
  OpWriteClassOfDevice = $0C24;
  OpWriteInquiryMode = $0C45;
  OpWriteExtendedInquiryResponse = $0C52;
  OpWriteSimplePairingMode = $0C56;
  OpWriteLeHostSupported = $0C6D;
  OpWriteSecureConnectionsHostSupport = $0C7A;
  OpSetEventMaskPage2 = $0C63;
  { Informational (OGF 04h). }
  OpReadLocalVersion = $1001;
  OpReadLocalCommands = $1002;
  OpReadLocalFeatures = $1003;
  OpReadBufferSize = $1005;
  OpReadBdAddr = $1009;
  { LE (OGF 08h). }
  OpLeSetEventMask = $2001;
  OpLeReadBufferSize = $2002;
  OpLeSetScanParameters = $200B;
  OpLeSetScanEnable = $200C;
  OpLeCreateConnection = $200D;
  OpLeCreateConnectionCancel = $200E;
  OpLeConnectionUpdate = $2013;
  OpLeEnableEncryption = $2019;
  OpLeRemoteConnectionParameterReply = $2020;
  OpLeReadLocalP256PublicKey = $2025;
  OpLeGenerateDhKey = $2026;
  { Vendor (OGF 3Fh). }
  OpVendorFirst = $FC00;

  { Events. }
  EventInquiryComplete = $01;
  EventInquiryResult = $02;
  EventConnectionComplete = $03;
  EventConnectionRequest = $04;
  EventDisconnectionComplete = $05;
  EventAuthenticationComplete = $06;
  EventRemoteNameRequestComplete = $07;
  EventEncryptionChange = $08;
  EventReadRemoteFeaturesComplete = $0B;
  EventCommandComplete = $0E;
  EventCommandStatus = $0F;
  EventHardwareError = $10;
  EventRoleChange = $12;
  EventNumberOfCompletedPackets = $13;
  EventPinCodeRequest = $16;
  EventLinkKeyRequest = $17;
  EventLinkKeyNotification = $18;
  EventInquiryResultWithRssi = $22;
  EventExtendedInquiryResult = $2F;
  EventEncryptionKeyRefreshComplete = $30;
  EventIoCapabilityRequest = $31;
  EventIoCapabilityResponse = $32;
  EventUserConfirmationRequest = $33;
  EventUserPasskeyRequest = $34;
  EventSimplePairingComplete = $36;
  EventUserPasskeyNotification = $3B;
  EventLeMeta = $3E;
  EventVendor = $FF;

  { LE meta subevents. }
  LeConnectionComplete = $01;
  LeAdvertisingReport = $02;
  LeConnectionUpdateComplete = $03;
  LeLongTermKeyRequest = $05;
  LeRemoteConnectionParameterRequest = $06;
  LeReadLocalP256PublicKeyComplete = $08;
  LeGenerateDhKeyComplete = $09;
  LeEnhancedConnectionComplete = $0A;

  { Error codes (Core Vol 1 Part F). }
  HciSuccess = $00;
  HciUnknownCommand = $01;
  HciUnknownConnection = $02;
  HciAuthenticationFailure = $05;
  HciPinOrKeyMissing = $06;
  HciPageTimeout = $04;
  HciConnectionTimeout = $08;
  HciConnectionRejectedSecurity = $0E;
  HciConnectionRejectedAddress = $0F;
  HciRemoteUserTerminated = $13;
  HciRemotePowerOff = $15;
  HciLocalHostTerminated = $16;
  HciPairingNotAllowed = $18;
  HciUnspecifiedError = $1F;
  HciUnsupportedRemoteFeature = $1A;
  HciConnectionFailedToEstablish = $3E;

  { ACL packet boundary flags (bits 12-13 of the handle word). }
  AclStartNotFlushable = $0;
  AclContinuing = $1;
  AclStartFlushable = $2;

  { L2CAP. }
  L2capHeaderLength = 4;
  L2capSignallingChannel = $0001;
  L2capAttributeChannel = $0004;
  L2capLeSignallingChannel = $0005;
  L2capSecurityManagerChannel = $0006;
  L2capFirstDynamicChannel = $0040;
  L2capDefaultMtu = 672;
  L2capLeDefaultMtu = 23;

  PsmSdp = $0001;
  PsmHidControl = $0011;
  PsmHidInterrupt = $0013;
  PsmRfcomm = $0003;
  PsmAvdtp = $0019;

  { IO capabilities. }
  IoCapabilityDisplayOnly = $00;
  IoCapabilityDisplayYesNo = $01;
  IoCapabilityKeyboardOnly = $02;
  IoCapabilityNoInputNoOutput = $03;
  IoCapabilityKeyboardDisplay = $04;

type
  TBluetoothAddress = array[0..5] of Byte;
  PBluetoothAddress = ^TBluetoothAddress;

{ True if the two addresses are the same. }
function SameBluetoothAddress(const First, Second: TBluetoothAddress): Boolean;
{ True for 00:00:00:00:00:00. }
function IsEmptyBluetoothAddress(const Address: TBluetoothAddress): Boolean;

implementation

function SameBluetoothAddress(const First, Second: TBluetoothAddress): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

function IsEmptyBluetoothAddress(const Address: TBluetoothAddress): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if Address[Index] <> 0 then
      Exit(False);
  Result := True;
end;

end.
