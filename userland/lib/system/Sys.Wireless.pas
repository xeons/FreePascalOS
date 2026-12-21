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
  Wireless adapters from user mode: the kernel's 802.11 layer through
  CallWirelessRequest and CallReadWirelessEvent (Abi.Wireless.inc), and
  the words programs show for what it reports - a network's security
  ("WPA3-Personal", "WPA2/WPA3", "Open"), its band and standard
  ("Wi-Fi 6"), signal bars, BSSIDs.

  Listing adapters and networks and reading the status are for anyone;
  the rest (joining, keys, events) is the wireless service's, as root.
}
unit Sys.Wireless;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls;

type
  TWirelessAdapterArray = array of TAbiWirelessAdapter;
  TWirelessNetworkArray = array of TAbiWirelessNetwork;

  { What a network asks of a station, simplified for choosing how to
    join it. }
  TWirelessSecurity = (SecurityOpen, SecurityOwe, SecurityWep, SecurityWpaPersonal, SecurityWpa2Personal,
    SecurityWpa2Wpa3Personal, SecurityWpa3Personal, SecurityWpa2Enterprise, SecurityWpa3Enterprise,
    SecurityUnsupported);

function WirelessRequest(Operation, AdapterIndex: LongWord; Address: Pointer; Length, Argument: QWord): Int64;
function ListWirelessAdapters: TWirelessAdapterArray;
function GetWirelessStatus(AdapterIndex: LongWord; out Status: TAbiWirelessStatus): Int64;
{ Request nil: every channel. }
function StartWirelessScan(AdapterIndex: LongWord; Request: PAbiWirelessScanRequest = nil): Int64;
function ListWirelessNetworks(AdapterIndex: LongWord): TWirelessNetworkArray;
function ReadWirelessEvent(AdapterIndex: LongWord; out Event: TAbiWirelessEvent; TimeoutMilliseconds: QWord): Int64;
function WatchWirelessEvents(AdapterIndex: LongWord): Int64;
function SetWirelessRadio(AdapterIndex: LongWord; Enabled: Boolean): Int64;
function SetWirelessCountry(const Country: string): Int64;
function GetWirelessRegulatory(out Regulatory: TAbiWirelessRegulatory): Int64;
{ The adapter of a network interface ("wlan0"), -1 if none. }
function FindWirelessAdapter(const InterfaceName: string): LongInt;

function NetworkSsid(const Network: TAbiWirelessNetwork): string;
function StatusSsid(const Status: TAbiWirelessStatus): string;
function BssidText(const Bssid: array of Byte): string;
function NetworkSecurity(const Network: TAbiWirelessNetwork): TWirelessSecurity;
function SecurityName(Security: TWirelessSecurity): string;
function KeyManagementName(KeyManagement: LongWord): string;
{ The adapter whose connection the taskbar shows (an index into
  Adapters): the first connected, else the first joining, else the
  first; -1 when there is none. }
function ActiveWirelessAdapter(const Adapters: TWirelessAdapterArray): Integer;
{ Where the regulatory country comes from, in words. }
function CountrySourceText(Source: LongWord): string;
function CipherName(Cipher: LongWord): string;
{ 0 to 4 bars for a signal in dBm. }
function SignalBars(SignalDbm: LongInt): Integer;
{ "0-100" percent, as most systems show it. }
function SignalPercent(SignalDbm: LongInt): Integer;
function BandName(Band: LongWord): string;
function StandardName(Standard: LongWord): string;
function WirelessStateName(State: LongWord): string;
{ 100 kbit/s units as "1201 Mbit/s". }
function RateText(Rate: LongWord): string;

implementation

uses
  SysUtils,
  Sys.Errors;

function WirelessRequest(Operation, AdapterIndex: LongWord; Address: Pointer; Length, Argument: QWord): Int64;
begin
  Result := SystemCall(CallWirelessRequest, Operation, AdapterIndex, QWord(Address), Length, Argument, 0);
end;

function ListWirelessAdapters: TWirelessAdapterArray;
var
  Count: Int64;
begin
  Result := nil;
  SetLength(Result, 4);
  Count := WirelessRequest(WirelessListAdapters, 0, @Result[0], Length(Result), 0);
  if Count < 0 then
    Count := 0;
  if Count > Length(Result) then
  begin
    SetLength(Result, Count);
    Count := WirelessRequest(WirelessListAdapters, 0, @Result[0], Length(Result), 0);
    if Count < 0 then
      Count := 0;
  end;
  SetLength(Result, Count);
end;

function GetWirelessStatus(AdapterIndex: LongWord; out Status: TAbiWirelessStatus): Int64;
begin
  FillChar(Status, SizeOf(Status), 0);
  Result := WirelessRequest(WirelessGetStatus, AdapterIndex, @Status, SizeOf(Status), 0);
end;

function StartWirelessScan(AdapterIndex: LongWord; Request: PAbiWirelessScanRequest): Int64;
begin
  Result := WirelessRequest(WirelessStartScan, AdapterIndex, Request, 0, 0);
end;

function ListWirelessNetworks(AdapterIndex: LongWord): TWirelessNetworkArray;
var
  Count: Int64;
begin
  { As many as the kernel keeps (Wireless.BssTable). }
  Result := nil;
  SetLength(Result, 128);
  Count := WirelessRequest(WirelessListNetworks, AdapterIndex, @Result[0], Length(Result), 0);
  if Count < 0 then
    Count := 0;
  if Count > Length(Result) then
    Count := Length(Result);
  SetLength(Result, Count);
end;

function ReadWirelessEvent(AdapterIndex: LongWord; out Event: TAbiWirelessEvent; TimeoutMilliseconds: QWord): Int64;
begin
  Result := SystemCall(CallReadWirelessEvent, AdapterIndex, QWord(@Event), SizeOf(Event), TimeoutMilliseconds, 0, 0);
end;

function WatchWirelessEvents(AdapterIndex: LongWord): Int64;
begin
  Result := WirelessRequest(WirelessWatchEvents, AdapterIndex, nil, 0, 0);
end;

function SetWirelessRadio(AdapterIndex: LongWord; Enabled: Boolean): Int64;
begin
  Result := WirelessRequest(WirelessSetRadio, AdapterIndex, nil, 0, Ord(Enabled));
end;

function SetWirelessCountry(const Country: string): Int64;
var
  Code: array[0..1] of Char;
begin
  if Length(Country) <> 2 then
    Exit(-ErrorInvalidArgument);
  Code[0] := UpCase(Country[1]);
  Code[1] := UpCase(Country[2]);
  Result := WirelessRequest(WirelessSetCountry, 0, @Code[0], 2, 0);
end;

function GetWirelessRegulatory(out Regulatory: TAbiWirelessRegulatory): Int64;
begin
  FillChar(Regulatory, SizeOf(Regulatory), 0);
  Result := WirelessRequest(WirelessGetRegulatory, 0, @Regulatory, SizeOf(Regulatory), 0);
end;

function FindWirelessAdapter(const InterfaceName: string): LongInt;
var
  Adapters: TWirelessAdapterArray;
  Index: Integer;
begin
  Adapters := ListWirelessAdapters;
  for Index := 0 to High(Adapters) do
    if StrPas(@Adapters[Index].InterfaceName[0]) = InterfaceName then
      Exit(Adapters[Index].Index);
  Result := -1;
end;

function SsidOf(Bytes: PChar; Length: LongWord): string;
begin
  if Length > WirelessSsidCapacity then
    Length := WirelessSsidCapacity;
  SetString(Result, Bytes, Length);
end;

function NetworkSsid(const Network: TAbiWirelessNetwork): string;
begin
  Result := SsidOf(@Network.Ssid[0], Network.SsidLength);
end;

function StatusSsid(const Status: TAbiWirelessStatus): string;
begin
  Result := SsidOf(@Status.Ssid[0], Status.SsidLength);
end;

function BssidText(const Bssid: array of Byte): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to 5 do
  begin
    if Index > 0 then
      Result := Result + ':';
    Result := Result + LowerCase(IntToHex(Bssid[Index], 2));
  end;
end;

function Has(Mask: LongWord; Suite: LongWord): Boolean;
begin
  Result := (Mask and (LongWord(1) shl Suite)) <> 0;
end;

function NetworkSecurity(const Network: TAbiWirelessNetwork): TWirelessSecurity;
var
  Akm: LongWord;
begin
  if (Network.Flags and WirelessNetworkRsn) = 0 then
  begin
    if (Network.Flags and WirelessNetworkWpaOnly) <> 0 then
      Exit(SecurityWpaPersonal);
    if (Network.Flags and WirelessNetworkPrivacy) <> 0 then
      Exit(SecurityWep);
    Exit(SecurityOpen);
  end;
  Akm := Network.KeyManagement;
  if Has(Akm, WirelessKeyManagementOwe) then
    Exit(SecurityOwe);
  if (Has(Akm, WirelessKeyManagementSae) or Has(Akm, WirelessKeyManagementSaeExt)) and
    (Has(Akm, WirelessKeyManagementPsk) or Has(Akm, WirelessKeyManagementPskSha256)) then
    Exit(SecurityWpa2Wpa3Personal);
  if Has(Akm, WirelessKeyManagementSae) or Has(Akm, WirelessKeyManagementSaeExt) then
    Exit(SecurityWpa3Personal);
  if Has(Akm, WirelessKeyManagementPsk) or Has(Akm, WirelessKeyManagementPskSha256) then
    Exit(SecurityWpa2Personal);
  if Has(Akm, WirelessKeyManagement8021XSuiteB192) then
    Exit(SecurityWpa3Enterprise);
  if Has(Akm, WirelessKeyManagement8021X) or Has(Akm, WirelessKeyManagement8021XSha256) then
    Exit(SecurityWpa2Enterprise);
  Result := SecurityUnsupported;
end;

function SecurityName(Security: TWirelessSecurity): string;
begin
  case Security of
    SecurityOpen: Result := 'Open';
    SecurityOwe: Result := 'Enhanced Open';
    SecurityWep: Result := 'WEP';
    SecurityWpaPersonal: Result := 'WPA';
    SecurityWpa2Personal: Result := 'WPA2-Personal';
    SecurityWpa2Wpa3Personal: Result := 'WPA2/WPA3-Personal';
    SecurityWpa3Personal: Result := 'WPA3-Personal';
    SecurityWpa2Enterprise: Result := 'WPA2-Enterprise';
    SecurityWpa3Enterprise: Result := 'WPA3-Enterprise';
  else
    Result := 'Unsupported';
  end;
end;

function ActiveWirelessAdapter(const Adapters: TWirelessAdapterArray): Integer;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to High(Adapters) do
    if Adapters[Index].State = WirelessStateConnected then
      Exit(Index);
  for Index := 0 to High(Adapters) do
    if Adapters[Index].State in [WirelessStateAuthenticating .. WirelessStateAssociated] then
      Exit(Index);
  if Length(Adapters) > 0 then
    Result := 0;
end;

function CountrySourceText(Source: LongWord): string;
begin
  case Source of
    WirelessCountryFromUser: Result := 'set by the user';
    WirelessCountryFromAccessPoint: Result := 'from the access point';
    WirelessCountryFromFirmware: Result := 'from the adapter''s location';
  else
    Result := 'world rules';
  end;
end;

function KeyManagementName(KeyManagement: LongWord): string;
begin
  case KeyManagement of
    0: Result := 'none';
    WirelessKeyManagement8021X: Result := '802.1X';
    WirelessKeyManagementPsk: Result := 'PSK';
    WirelessKeyManagement8021XSha256: Result := '802.1X-SHA256';
    WirelessKeyManagementPskSha256: Result := 'PSK-SHA256';
    WirelessKeyManagementSae: Result := 'SAE';
    WirelessKeyManagementOwe: Result := 'OWE';
    WirelessKeyManagementSaeExt: Result := 'SAE-EXT';
    3: Result := 'FT-802.1X';
    4: Result := 'FT-PSK';
    9: Result := 'FT-SAE';
    WirelessKeyManagement8021XSuiteB192: Result := '802.1X-Suite-B-192';
  else
    Result := 'AKM ' + IntToStr(KeyManagement);
  end;
end;

function CipherName(Cipher: LongWord): string;
begin
  case Cipher of
    0: Result := 'none';
    WirelessCipherTkip: Result := 'TKIP';
    WirelessCipherCcmp128: Result := 'CCMP';
    WirelessCipherGcmp128: Result := 'GCMP';
    WirelessCipherGcmp256: Result := 'GCMP-256';
    WirelessCipherCcmp256: Result := 'CCMP-256';
    WirelessCipherBipCmac128: Result := 'BIP-CMAC-128';
  else
    Result := 'cipher ' + IntToStr(Cipher);
  end;
end;

function SignalBars(SignalDbm: LongInt): Integer;
begin
  if SignalDbm >= -55 then
    Result := 4
  else if SignalDbm >= -66 then
    Result := 3
  else if SignalDbm >= -77 then
    Result := 2
  else if SignalDbm >= -88 then
    Result := 1
  else
    Result := 0;
end;

function SignalPercent(SignalDbm: LongInt): Integer;
begin
  Result := 2 * (SignalDbm + 100);
  if Result < 0 then
    Result := 0;
  if Result > 100 then
    Result := 100;
end;

function BandName(Band: LongWord): string;
begin
  case Band of
    2: Result := '2.4 GHz';
    5: Result := '5 GHz';
    6: Result := '6 GHz';
  else
    Result := '?';
  end;
end;

function StandardName(Standard: LongWord): string;
begin
  case Standard of
    WirelessStandardN: Result := 'Wi-Fi 4 (802.11n)';
    WirelessStandardAc: Result := 'Wi-Fi 5 (802.11ac)';
    WirelessStandardAx: Result := 'Wi-Fi 6 (802.11ax)';
  else
    Result := '802.11a/b/g';
  end;
end;

function WirelessStateName(State: LongWord): string;
begin
  case State of
    WirelessStateIdle: Result := 'disconnected';
    WirelessStateScanning: Result := 'scanning';
    WirelessStateAuthenticating: Result := 'authenticating';
    WirelessStateAssociating: Result := 'associating';
    WirelessStateAssociated: Result := 'associated (securing)';
    WirelessStateConnected: Result := 'connected';
    WirelessStateRadioOff: Result := 'radio off';
    WirelessStateAccessPoint: Result := 'access point';
    WirelessStateMesh: Result := 'mesh point';
  else
    Result := 'unknown';
  end;
end;

function RateText(Rate: LongWord): string;
begin
  if Rate mod 10 = 0 then
    Result := IntToStr(Rate div 10) + ' Mbit/s'
  else
    Result := IntToStr(Rate div 10) + '.' + IntToStr(Rate mod 10) + ' Mbit/s';
end;

end.
