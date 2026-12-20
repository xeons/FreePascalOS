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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Talking to the wireless service (userland/system/wireless), which
  joins Wi-Fi networks: it keeps the stored networks (with their
  passwords, readable by root only), runs WPA2/WPA3 and OWE and connects
  by itself to the known networks it finds. The wifi command, the
  Control Panel and the taskbar's Wi-Fi icon ask it through its port
  "wireless", one TWirelessServiceRequest answered by one
  TWirelessServiceReply.

  Who may ask: anyone at the machine may connect, disconnect, scan and
  turn the radio on or off (as with a laptop's switch); forgetting a
  network and setting the country need root or an administrator's
  password (Authorization), as the system settings service asks for.
  Passwords never come back out: the profile list carries none.
}
unit Sys.WirelessService;

{$mode objfpc}{$H+}

interface

const
  WirelessServicePortName = 'wireless';

  { TWirelessServiceRequest.Code. }
  { SSID, Password (empty for open/OWE or a stored network), Flags. }
  WirelessRequestConnect = 1;
  WirelessRequestDisconnect = 2;
  { SSID: the stored network to forget (disconnects if it is the one). }
  WirelessRequestForget = 3;
  { The stored networks and the service's state (Reply.Profiles). }
  WirelessRequestListProfiles = 4;
  { Flags: WirelessServiceRadioOn or not. }
  WirelessRequestSetRadio = 5;
  { Country: two letters ("00": the world rules). Remembered. }
  WirelessRequestSetCountry = 6;
  WirelessRequestScan = 7;
  { The adapter's state, and why the last connection failed. }
  WirelessRequestStatus = 8;
  { SSID, Priority, Flags (autoconnect): change a stored network. }
  WirelessRequestSetProfile = 9;
  { A hotspot on the adapter: Flags WirelessServiceHotspotOn to start
    one (SSID, Password, Security ProfileSecurityWpa3 for SAE, Priority:
    the frequency in MHz or 0), without it to stop. Reply: State
    ServiceStateHotspot while one runs. }
  WirelessRequestHotspot = 10;
  { A mesh point (802.11s) on the adapter: Flags WirelessServiceMeshOn to
    join (SSID: the Mesh ID, Priority: the frequency in MHz or 0,
    Password: the interface's address as "10.42.0.1/24" or empty for
    10.42.0.N/24), without it to leave. Reply: State ServiceStateMesh
    while it runs. }
  WirelessRequestMesh = 11;

  { Flags. }
  WirelessServiceAutoConnect = $0001;
  WirelessServiceHidden = $0002;
  { Only store the network (do not connect now). }
  WirelessServiceStoreOnly = $0004;
  WirelessServiceRadioOn = $0008;
  { Do not remember the password (connect this once). }
  WirelessServiceDoNotStore = $0010;
  WirelessServiceHotspotOn = $0020;
  WirelessServiceMeshOn = $0040;

  { TWirelessProfileSummary.Security / the security asked for. }
  ProfileSecurityAutomatic = 0;
  ProfileSecurityOpen = 1;
  ProfileSecurityOwe = 2;
  ProfileSecurityWpa2 = 3;
  ProfileSecurityWpa3 = 4;
  ProfileSecurityWpa2Wpa3 = 5;
  { WPA2/WPA3-Enterprise (802.1X with EAP). }
  ProfileSecurityEnterprise = 6;

  { TWirelessServiceRequest.Eap.Method. }
  WirelessEapNone = 0;
  WirelessEapPeap = 1;
  WirelessEapTtls = 2;
  WirelessEapTls = 3;
  { TWirelessServiceRequest.Eap.Phase2 (PEAP, TTLS). }
  WirelessPhase2MsChapV2 = 0;
  WirelessPhase2Pap = 1;

  { TWirelessServiceReply.State. }
  ServiceStateIdle = 0;
  ServiceStateConnecting = 1;
  ServiceStateAuthenticating = 2;
  ServiceStateConnected = 3;
  ServiceStateFailed = 4;
  ServiceStateRadioOff = 5;
  ServiceStateNoAdapter = 6;
  ServiceStateHotspot = 7;

  WirelessServiceMaximumProfiles = 32;

type
  TWirelessProfileSummary = record
    SsidLength: LongWord;
    Ssid: array[0..31] of Char;
    Security: LongWord;
    Priority: LongInt;
    Flags: LongWord;
  end;

  { WPA2/WPA3-Enterprise: the EAP method and credentials. The
    certificate and key files are read by the service when the network
    is joined or stored, and kept with the network (root only). }
  TWirelessEapSettings = record
    Method: LongWord;
    Phase2: LongWord;
    Identity: array[0..127] of Char;
    AnonymousIdentity: array[0..127] of Char;
    { The authentication server's name its certificate must carry. }
    ServerName: array[0..127] of Char;
    { Files (PEM): the CA that issued the server's certificate, and for
      EAP-TLS our certificate and its private key. }
    CaCertificate: array[0..255] of Char;
    ClientCertificate: array[0..255] of Char;
    PrivateKey: array[0..255] of Char;
  end;

  TWirelessServiceRequest = record
    Code: LongWord;
    AdapterIndex: LongWord;
    Flags: LongWord;
    Priority: LongInt;
    Security: LongWord;
    SsidLength: LongWord;
    Ssid: array[0..31] of Char;
    Password: array[0..127] of Char;
    Authorization: array[0..127] of Char;
    Country: array[0..1] of Char;
    Reserved: array[0..5] of Byte;
    Eap: TWirelessEapSettings;
  end;

  TWirelessServiceReply = record
    Error: LongInt;
    State: LongWord;
    { The network connected to or being joined. }
    SsidLength: LongWord;
    Ssid: array[0..31] of Char;
    { Why the last attempt failed ("wrong password", ...), or empty. }
    Message: array[0..127] of Char;
    Country: array[0..1] of Char;
    Reserved: array[0..1] of Byte;
    ProfileCount: LongWord;
    Profiles: array[0..WirelessServiceMaximumProfiles - 1] of TWirelessProfileSummary;
  end;

function NewWirelessRequest(Code: LongWord): TWirelessServiceRequest;
procedure SetWirelessRequestSsid(var Request: TWirelessServiceRequest; const Ssid: string);
procedure SetWirelessRequestText(var Field: array of Char; const Text: string);
{ Sends Request and waits for the answer: ErrorNone, the service's
  refusal, or an error reaching it (ErrorNotFound: it does not run).
  Passwords are wiped from Request afterwards. }
function AskWirelessService(var Request: TWirelessServiceRequest; out Reply: TWirelessServiceReply): LongInt;
{ Starts a scan on the adapter: directly when the caller may (root), else
  through the wireless service, which may for any user (the kernel lets
  only root start a scan). An error code, ErrorNone on success. }
function RequestWirelessScan(AdapterIndex: LongWord): LongInt;
function ProfileSsid(const Profile: TWirelessProfileSummary): string;
function ReplySsid(const Reply: TWirelessServiceReply): string;
function ProfileSecurityName(Security: LongWord): string;

implementation

uses
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Objects,
  Sys.Wireless;

const
  { SAE and PBKDF2 take a moment on a slow machine. }
  ReplyTimeoutMilliseconds = 30000;

function NewWirelessRequest(Code: LongWord): TWirelessServiceRequest;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Code := Code;
end;

procedure SetWirelessRequestSsid(var Request: TWirelessServiceRequest; const Ssid: string);
var
  Count: Integer;
begin
  Count := Length(Ssid);
  if Count > 32 then
    Count := 32;
  Request.SsidLength := Count;
  if Count > 0 then
    Move(Ssid[1], Request.Ssid[0], Count);
end;

procedure SetWirelessRequestText(var Field: array of Char; const Text: string);
var
  Count: Integer;
begin
  Count := Length(Text);
  if Count > High(Field) then
    Count := High(Field);
  FillChar(Field[0], Length(Field), 0);
  if Count > 0 then
    Move(Text[1], Field[0], Count);
end;

function AskWirelessService(var Request: TWirelessServiceRequest; out Reply: TWirelessServiceReply): LongInt;
var
  Channel: Int64;
  ReplyLength: QWord;
begin
  FillChar(Reply, SizeOf(Reply), 0);
  Channel := ConnectPort(WirelessServicePortName);
  if Channel < 0 then
    Result := ErrorCodeOf(Channel)
  else
  begin
    Result := CallChannel(Channel, @Request, SizeOf(Request), @Reply, SizeOf(Reply), ReplyLength,
      ReplyTimeoutMilliseconds);
    CloseHandle(Channel);
    if (Result = ErrorNone) and (ReplyLength < SizeOf(LongInt)) then
      Result := ErrorIo
    else if Result = ErrorNone then
      Result := Reply.Error;
  end;
  FillChar(Request.Password, SizeOf(Request.Password), 0);
  FillChar(Request.Authorization, SizeOf(Request.Authorization), 0);
end;

function RequestWirelessScan(AdapterIndex: LongWord): LongInt;
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
begin
  Result := ErrorCodeOf(StartWirelessScan(AdapterIndex));
  if Result <> ErrorNotPermitted then
    Exit;
  Request := NewWirelessRequest(WirelessRequestScan);
  Request.AdapterIndex := AdapterIndex;
  Result := AskWirelessService(Request, Reply);
end;

function ProfileSsid(const Profile: TWirelessProfileSummary): string;
begin
  SetString(Result, PChar(@Profile.Ssid[0]), Profile.SsidLength and 63);
end;

function ReplySsid(const Reply: TWirelessServiceReply): string;
begin
  SetString(Result, PChar(@Reply.Ssid[0]), Reply.SsidLength and 63);
end;

function ProfileSecurityName(Security: LongWord): string;
begin
  case Security of
    ProfileSecurityOpen: Result := 'Open';
    ProfileSecurityOwe: Result := 'Enhanced Open';
    ProfileSecurityWpa2: Result := 'WPA2-Personal';
    ProfileSecurityWpa3: Result := 'WPA3-Personal';
    ProfileSecurityWpa2Wpa3: Result := 'WPA2/WPA3-Personal';
    ProfileSecurityEnterprise: Result := 'Enterprise (802.1X)';
  else
    Result := 'Automatic';
  end;
end;

end.
