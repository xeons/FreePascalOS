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
  wifi: Wi-Fi from the command line.

    wifi [status]                 the adapters, what they are joined to
    wifi adapters                 the adapters (driver, firmware, bands)
    wifi scan                     scan, then list the networks
    wifi list                     the networks last found
    wifi connect SSID [PASSWORD] [--hidden] [--once] [--no-auto]
                                  [--security open|owe|wpa2|wpa3]
                                  join (asks for the password if needed)
    wifi disconnect
    wifi forget SSID              forget a stored network
    wifi networks                 the stored networks
    wifi country [XX]             the regulatory country (00: world)
    wifi radio on|off             turn the radio on or off (rfkill)
    wifi regulatory               the rules in force
  Options: -i wlanN (the adapter; the first otherwise).

  Joining and storing go through the wireless service (/bin/wireless);
  the lists and the status come from the kernel directly.
}
program wifi;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Kernel,
  Sys.Time,
  Sys.Wireless,
  Sys.WirelessService,
  Util.Accounts,
  Util.Passwords;

var
  AdapterIndex: LongInt = 0;
  Arguments: array of string;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'wifi: ', Text);
  Halt(1);
end;

function Bars(SignalDbm: LongInt): string;
const
  Shapes: array[0..4] of string = ('____', '▂___', '▂▄__', '▂▄▆_', '▂▄▆█');
begin
  Result := Shapes[SignalBars(SignalDbm)];
end;

function Ask(var Request: TWirelessServiceRequest; out Reply: TWirelessServiceReply): LongInt;
begin
  Request.AdapterIndex := AdapterIndex;
  Result := AskWirelessService(Request, Reply);
  if Result = ErrorNotFound then
    Fail('the wireless service is not running (service start wireless)');
end;

procedure ShowAdapters;
var
  Adapters: TWirelessAdapterArray;
  Index: Integer;
  Bands: string;
begin
  Adapters := ListWirelessAdapters;
  if Length(Adapters) = 0 then
  begin
    WriteLn('no wireless adapters');
    Exit;
  end;
  for Index := 0 to High(Adapters) do
    with Adapters[Index] do
    begin
      Bands := '';
      if (Flags and Wireless24Gigahertz) <> 0 then
        Bands := Bands + ' 2.4';
      if (Flags and Wireless5Gigahertz) <> 0 then
        Bands := Bands + ' 5';
      if (Flags and Wireless6Gigahertz) <> 0 then
        Bands := Bands + ' 6';
      WriteLn(Format('%s: %s, %s', [StrPas(@InterfaceName[0]), StrPas(@Description[0]), BssidText(Address)]));
      WriteLn(Format('  bands%s GHz, radio %s%s, firmware %s', [Bands,
        BoolToStr((Flags and WirelessAdapterRadioOn) <> 0, 'on', 'off'),
        BoolToStr((Flags and WirelessAdapterHardwareBlocked) <> 0, ' (hardware switch off)', ''),
        StrPas(@FirmwareVersion[0])]));
      if (Flags and WirelessAdapterFailed) <> 0 then
        WriteLn('  the adapter failed (see the boot log)');
    end;
end;

function ProtectionText(Flags: LongWord): string;
begin
  Result := '';
  if (Flags and WirelessProtectionManagementFrames) <> 0 then
    Result := 'management frames';
  if (Flags and WirelessProtectionBeacons) <> 0 then
    Result := Result + ', beacons';
  if (Flags and WirelessProtectionSoftwareReplayCheck) <> 0 then
    Result := Result + ', replay checks in software';
  if (Flags and WirelessProtectionSoftwareBip) <> 0 then
    Result := Result + ', BIP in software';
  if (Result <> '') and (Result[1] = ',') then
    Delete(Result, 1, 2);
end;

function CountrySourceName(Source: LongWord): string;
begin
  case Source of
    WirelessCountryFromUser: Result := 'set by the user';
    WirelessCountryFromAccessPoint: Result := 'from the access point';
    WirelessCountryFromFirmware: Result := 'from the adapter''s location-aware regulatory';
  else
    Result := 'world rules';
  end;
end;

procedure ShowStatus;
var
  Adapters: TWirelessAdapterArray;
  Status: TAbiWirelessStatus;
  Index: Integer;
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
begin
  Adapters := ListWirelessAdapters;
  if Length(Adapters) = 0 then
  begin
    WriteLn('no wireless adapters');
    Exit;
  end;
  for Index := 0 to High(Adapters) do
  begin
    GetWirelessStatus(Adapters[Index].Index, Status);
    Write(StrPas(@Adapters[Index].InterfaceName[0]), ': ', WirelessStateName(Status.State));
    if Status.State in [WirelessStateAuthenticating .. WirelessStateConnected] then
    begin
      WriteLn(' "', StatusSsid(Status), '"');
      WriteLn(Format('  access point %s, %s channel %d (%d MHz, %d MHz wide)', [BssidText(Status.Bssid),
        BandName(Status.Band), Status.Channel, Status.Frequency, Status.ChannelWidth]));
      WriteLn(Format('  signal %d dBm %s, %s, rate %s', [Status.SignalDbm, Bars(Status.SignalDbm),
        StandardName(Status.Standard), RateText(Status.TransmitRate)]));
      WriteLn(Format('  security %s, %s/%s', [KeyManagementName(Status.KeyManagement), CipherName(Status.PairwiseCipher),
        CipherName(Status.GroupCipher)]));
      if Status.ConnectedMilliseconds > 0 then
        WriteLn(Format('  connected %d s, %d roams, frames %d in / %d out', [Status.ConnectedMilliseconds div 1000,
          Status.Roams, Status.FramesReceived, Status.FramesSent]));
      if Status.Protection <> 0 then
        WriteLn('  protection: ', ProtectionText(Status.Protection));
      if Status.ReplaysDropped + Status.ManagementMicFailures + Status.BeaconMicFailures > 0 then
        WriteLn(Format('  dropped: %d replays, %d management frames failing BIP, %d beacons failing protection',
          [Status.ReplaysDropped, Status.ManagementMicFailures, Status.BeaconMicFailures]));
    end
    else
      WriteLn;
    WriteLn('  country ', Status.Country[0], Status.Country[1], ' (', CountrySourceName(Status.CountrySource), ')');
  end;
  Request := NewWirelessRequest(WirelessRequestStatus);
  if (AskWirelessService(Request, Reply) = ErrorNone) and (Reply.Message[0] <> #0) then
    WriteLn('  last problem: ', StrPas(@Reply.Message[0]));
end;

procedure ListNetworks;
var
  Networks: TWirelessNetworkArray;
  Index, Other: Integer;
  Swap: TAbiWirelessNetwork;
  Name: string;
begin
  Networks := ListWirelessNetworks(AdapterIndex);
  for Index := 0 to High(Networks) do
    for Other := Index + 1 to High(Networks) do
      if Networks[Other].SignalDbm > Networks[Index].SignalDbm then
      begin
        Swap := Networks[Index];
        Networks[Index] := Networks[Other];
        Networks[Other] := Swap;
      end;
  WriteLn(Format('%-32s %-17s %8s     %-19s %-7s %4s  %s', ['SSID', 'BSSID', 'SIGNAL', 'SECURITY', 'BAND', 'CH',
    'STANDARD']));
  for Index := 0 to High(Networks) do
  begin
    Name := NetworkSsid(Networks[Index]);
    if Name = '' then
      Name := '(hidden)';
    if (Networks[Index].Flags and WirelessNetworkFromNeighborReport) <> 0 then
      Continue;
    Write(Format('%-32s %-17s %4d dBm %s %-19s %-7s %4d  %s', [Name, BssidText(Networks[Index].Bssid),
      Networks[Index].SignalDbm, Bars(Networks[Index].SignalDbm), SecurityName(NetworkSecurity(Networks[Index])),
      BandName(Networks[Index].Band), Networks[Index].Channel, StandardName(Networks[Index].Standard)]));
    if (Networks[Index].Flags and WirelessNetworkCurrent) <> 0 then
      Write('  *');
    WriteLn;
  end;
end;

procedure Scan;
var
  Error: Int64;
  Status: TAbiWirelessStatus;
  Deadline: QWord;
begin
  Error := StartWirelessScan(AdapterIndex);
  if (Error < 0) and (ErrorCodeOf(Error) <> ErrorBusy) then
    Fail('the scan could not start: ' + ErrorMessage(ErrorCodeOf(Error)));
  Deadline := UptimeMilliseconds + 15000;
  KernelSleep(300);
  repeat
    GetWirelessStatus(AdapterIndex, Status);
    if Status.State <> WirelessStateScanning then
      Break;
    KernelSleep(200);
  until UptimeMilliseconds > Deadline;
  ListNetworks;
end;

function NetworkNeedsPassword(const Ssid: string): Boolean;
var
  Networks: TWirelessNetworkArray;
  Index: Integer;
begin
  Networks := ListWirelessNetworks(AdapterIndex);
  for Index := 0 to High(Networks) do
    if NetworkSsid(Networks[Index]) = Ssid then
      Exit(NetworkSecurity(Networks[Index]) in [SecurityWpa2Personal, SecurityWpa2Wpa3Personal, SecurityWpa3Personal]);
  Result := False;
end;

function IsStored(const Ssid: string): Boolean;
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Index: Integer;
begin
  Result := False;
  Request := NewWirelessRequest(WirelessRequestListProfiles);
  if Ask(Request, Reply) <> ErrorNone then
    Exit;
  for Index := 0 to Integer(Reply.ProfileCount) - 1 do
    if ProfileSsid(Reply.Profiles[Index]) = Ssid then
      Exit(True);
end;

procedure Connect;
var
  Ssid, Password: string;
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Index: Integer;
  Typed: PChar;
  Error: LongInt;
  Deadline: QWord;
  LastState: LongWord;
begin
  if Length(Arguments) < 2 then
    Fail('connect needs an SSID');
  Ssid := Arguments[1];
  Password := '';
  Request := NewWirelessRequest(WirelessRequestConnect);
  Request.Flags := WirelessServiceAutoConnect;
  Index := 2;
  while Index <= High(Arguments) do
  begin
    if Arguments[Index] = '--hidden' then
      Request.Flags := Request.Flags or WirelessServiceHidden
    else if Arguments[Index] = '--once' then
      Request.Flags := Request.Flags or WirelessServiceDoNotStore
    else if Arguments[Index] = '--no-auto' then
      Request.Flags := Request.Flags and not WirelessServiceAutoConnect
    else if (Arguments[Index] = '--security') and (Index < High(Arguments)) then
    begin
      Inc(Index);
      case Arguments[Index] of
        'open': Request.Security := ProfileSecurityOpen;
        'owe': Request.Security := ProfileSecurityOwe;
        'wpa2': Request.Security := ProfileSecurityWpa2;
        'wpa3': Request.Security := ProfileSecurityWpa3;
      else
        Fail('unknown security ' + Arguments[Index]);
      end;
    end
    else
      Password := Arguments[Index];
    Inc(Index);
  end;
  if (Password = '') and NetworkNeedsPassword(Ssid) and not IsStored(Ssid) then
  begin
    Typed := ReadPassword('Password for "' + Ssid + '": ');
    if Typed <> nil then
      Password := StrPas(Typed);
    ForgetPassword(Typed);
  end;
  SetWirelessRequestSsid(Request, Ssid);
  SetWirelessRequestText(Request.Password, Password);
  Error := Ask(Request, Reply);
  if Error <> ErrorNone then
    Fail('could not connect: ' + ErrorMessage(Error));
  WriteLn('joining "', Ssid, '"...');
  Deadline := UptimeMilliseconds + 40000;
  LastState := $FFFF;
  repeat
    KernelSleep(250);
    Request := NewWirelessRequest(WirelessRequestStatus);
    if Ask(Request, Reply) <> ErrorNone then
      Break;
    if Reply.State <> LastState then
    begin
      case Reply.State of
        ServiceStateConnecting: WriteLn('  looking for it and associating');
        ServiceStateAuthenticating: WriteLn('  authenticating');
      end;
      LastState := Reply.State;
    end;
    if Reply.State = ServiceStateConnected then
    begin
      WriteLn('connected to "', Ssid, '"');
      Exit;
    end;
    if Reply.State = ServiceStateFailed then
      Fail('could not join "' + Ssid + '": ' + StrPas(@Reply.Message[0]));
  until UptimeMilliseconds > Deadline;
  Fail('timed out joining "' + Ssid + '"');
end;

procedure Simple(Code: LongWord; const Ssid: string; NeedsAdministrator: Boolean);
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Error: LongInt;
  Typed: PChar;
begin
  Request := NewWirelessRequest(Code);
  SetWirelessRequestSsid(Request, Ssid);
  if NeedsAdministrator and (CurrentUserId <> 0) then
  begin
    Typed := ReadPassword('Administrator password: ');
    if Typed <> nil then
      SetWirelessRequestText(Request.Authorization, StrPas(Typed));
    ForgetPassword(Typed);
  end;
  if (Code = WirelessRequestSetCountry) and (Length(Arguments) >= 2) then
  begin
    Request.Country[0] := UpCase(Arguments[1][1]);
    Request.Country[1] := UpCase(Arguments[1][2]);
  end;
  Error := Ask(Request, Reply);
  if Error <> ErrorNone then
    Fail(ErrorMessage(Error));
end;

procedure ShowProfiles;
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Index: Integer;
begin
  Request := NewWirelessRequest(WirelessRequestListProfiles);
  if Ask(Request, Reply) <> ErrorNone then
    Exit;
  if Reply.ProfileCount = 0 then
    WriteLn('no stored networks');
  for Index := 0 to Integer(Reply.ProfileCount) - 1 do
    with Reply.Profiles[Index] do
      WriteLn(Format('%-32s %-19s priority %d%s%s', [ProfileSsid(Reply.Profiles[Index]), ProfileSecurityName(Security),
        Priority, BoolToStr((Flags and WirelessServiceAutoConnect) <> 0, ', automatic', ''),
        BoolToStr((Flags and WirelessServiceHidden) <> 0, ', hidden', '')]));
end;

procedure ShowRegulatory;
var
  Regulatory: TAbiWirelessRegulatory;
  Index: Integer;
begin
  if GetWirelessRegulatory(Regulatory) < 0 then
    Fail('no regulatory information');
  WriteLn('country ', Regulatory.Country[0], Regulatory.Country[1], ' (', Regulatory.Source, ')');
  for Index := 0 to Integer(Regulatory.RuleCount) - 1 do
    with Regulatory.Rules[Index] do
      WriteLn(Format('  %d - %d MHz, up to %d MHz wide, %d.%.2d dBm, flags %x', [StartFrequency div 1000,
        EndFrequency div 1000, MaximumBandwidth div 1000, MaximumPower div 100, MaximumPower mod 100, Flags]));
end;

var
  Index: Integer;
  Command: string;
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
begin
  Index := 1;
  while Index <= ParamCount do
  begin
    if (ParamStr(Index) = '-i') and (Index < ParamCount) then
    begin
      AdapterIndex := FindWirelessAdapter(ParamStr(Index + 1));
      if AdapterIndex < 0 then
        Fail('no wireless adapter ' + ParamStr(Index + 1));
      Inc(Index, 2);
      Continue;
    end;
    SetLength(Arguments, Length(Arguments) + 1);
    Arguments[High(Arguments)] := ParamStr(Index);
    Inc(Index);
  end;
  if Length(Arguments) = 0 then
    Command := 'status'
  else
    Command := Arguments[0];
  case Command of
    'status': ShowStatus;
    'adapters': ShowAdapters;
    'scan': Scan;
    'list': ListNetworks;
    'connect': Connect;
    'disconnect': Simple(WirelessRequestDisconnect, '', False);
    'forget':
      begin
        if Length(Arguments) < 2 then
          Fail('forget needs an SSID');
        Simple(WirelessRequestForget, Arguments[1], True);
      end;
    'networks': ShowProfiles;
    'country':
      if Length(Arguments) < 2 then
      begin
        Request := NewWirelessRequest(WirelessRequestStatus);
        Ask(Request, Reply);
        ShowRegulatory;
      end
      else if Length(Arguments[1]) <> 2 then
        Fail('a country is two letters (00 for the world rules)')
      else
        Simple(WirelessRequestSetCountry, '', True);
    'radio', 'rfkill':
      begin
        if Length(Arguments) < 2 then
        begin
          ShowAdapters;
          Exit;
        end;
        Request := NewWirelessRequest(WirelessRequestSetRadio);
        if (Arguments[1] = 'on') or (Arguments[1] = 'unblock') then
          Request.Flags := WirelessServiceRadioOn;
        if Ask(Request, Reply) <> ErrorNone then
          Fail('could not change the radio');
      end;
    'regulatory': ShowRegulatory;
  else
    begin
      WriteLn('usage: wifi [-i wlanN] status|adapters|scan|list|connect SSID [PASSWORD]|disconnect|forget SSID|');
      WriteLn('            networks|country [XX]|radio on|off|regulatory');
      Halt(2);
    end;
  end;
end.
