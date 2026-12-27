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
  QualcommWireless.WmiEvents against Linux's ath11k_pull_* functions
  compiled on the host (WirelessTest.QualcommWmiEvents.inc,
  qualcomm_wmi_event_trace.py): each event's result written as the C side
  writes it and compared.
}
unit WirelessTest.QualcommWmiEvents;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestQualcommWmiEvents;

implementation

uses
  SysUtils,
  TestChecks,
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Wmi,
  QualcommWireless.WmiEvents;

{$I WirelessTest.QualcommWmiEvents.inc}

function Hex(Data: Pointer; Count: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Count - 1 do
    Result := Result + LowerCase(IntToHex(PByte(Data)[Index], 2));
end;

function Rules(Rule: PCurRegRule; Count: LongWord): string;
var
  Index: LongWord;
begin
  Result := '';
  Index := 0;
  while Index < Count do
  begin
    Result := Result + '|' + Hex(@Rule[Index], SizeOf(TCurRegRule));
    Inc(Index);
  end;
end;

function Regulatory(const Info: TAth11kRegulatoryInfo): string;
var
  ApType, Client: Integer;
begin
  Result := Format('s%u p%u,%u d%u,%u a', [Info.StatusCode, Info.NumPhy, Info.PhyId, Info.RegulatoryDomainPair,
    Info.CountryCode]) + Hex(@Info.Alpha2[0], 2) +
    Format(' f%u,%u b%u,%u,%u,%u n%u,%u', [Info.DfsRegion, Info.PhyBitmap, Info.MinimumBandwidth2Ghz,
    Info.MaximumBandwidth2Ghz, Info.MinimumBandwidth5Ghz, Info.MaximumBandwidth5Ghz, Info.Rule2GhzCount,
    Info.Rule5GhzCount]) + Rules(@Info.Rules2Ghz[0], Info.Rule2GhzCount) + ' ' +
    Rules(@Info.Rules5Ghz[0], Info.Rule5GhzCount) + Format(' x%u', [Ord(Info.IsExtended)]);
  if not Info.IsExtended then
    Exit;
  Result := Result + Format(' c%u,%u,%u,%u', [Info.ClientType, Ord(Info.RnrTpeUsable), Ord(Info.UnspecifiedApUsable),
    Info.DomainCode6GhzSuperId]);
  for ApType := 0 to WmiRegCurrentMaxApType - 1 do
  begin
    Result := Result + Format(' ap%u,%u,%u,%u', [Info.DomainCode6GhzAp[ApType], Info.MinimumBandwidth6GhzAp[ApType],
      Info.MaximumBandwidth6GhzAp[ApType], Info.Rule6GhzApCount[ApType]]) +
      Rules(@Info.Rules6GhzAp[ApType][0], Info.Rule6GhzApCount[ApType]);
    for Client := 0 to WmiRegMaxClientType - 1 do
      Result := Result + Format(' cl%u,%u,%u,%u', [Info.DomainCode6GhzClient[ApType, Client],
        Info.MinimumBandwidth6GhzClient[ApType, Client], Info.MaximumBandwidth6GhzClient[ApType, Client],
        Info.Rule6GhzClientCount[ApType, Client]]) +
        Rules(@Info.Rules6GhzClient[ApType, Client][0], Info.Rule6GhzClientCount[ApType, Client]);
  end;
end;

function RunCase(const Item: TAth11kWmiEventCase; Data: PByte; Length: LongWord; Table: PPointer): string;
var
  Status: Integer;
  Scan: TWmiScanEvent;
  Management: TMgmtRxEventParams;
  Completion: TWmiMgmtTxComplEvent;
  Start: TWmiVdevStartRespEvent;
  VdevId, Offset: LongWord;
  PeerDelete: TWmiPeerDeleteRespEvent;
  KeyComplete: TWmiVdevInstallKeyComplEvent;
  Confirm: TWmiPeerAssocConfEvent;
  Roam: TWmiRoamEvent;
  Kickout: TWmiPeerStaKickoutEvent;
  Info: ^TAth11kRegulatoryInfo;
  Text: string;
begin
  Text := '';
  case Item.Kind of
    WmiEventScan:
      begin
        Status := Ath11kPullScanEvent(Data, Length, Table, Scan);
        Text := Hex(@Scan, SizeOf(Scan));
      end;
    WmiEventManagementReceive:
      begin
        Status := Ath11kPullManagementReceive(Data, Length, Management, Offset);
        Text := Hex(@Management, SizeOf(Management));
        if Status = 0 then
          Text := Text + Format(' o%u,%u', [Offset, Management.BufLen]);
      end;
    WmiEventManagementTransmitCompletion:
      begin
        Status := Ath11kPullManagementTransmitCompletion(Data, Length, Table, Completion);
        Text := Hex(@Completion, SizeOf(Completion));
      end;
    WmiEventVdevStartResponse:
      begin
        Status := Ath11kPullVdevStartResponse(Data, Length, Table, Start);
        Text := Hex(@Start, SizeOf(Start));
      end;
    WmiEventVdevStopped:
      begin
        Status := Ath11kPullVdevStopped(Data, Length, Table, VdevId);
        Text := Hex(@VdevId, 4);
      end;
    WmiEventVdevDeleteResponse:
      begin
        Status := Ath11kPullVdevDeleteResponse(Data, Length, Table, VdevId);
        Text := Hex(@VdevId, 4);
      end;
    WmiEventPeerDeleteResponse:
      begin
        Status := Ath11kPullPeerDeleteResponse(Data, Length, Table, PeerDelete);
        Text := Hex(@PeerDelete, SizeOf(PeerDelete));
      end;
    WmiEventInstallKeyComplete:
      begin
        Status := Ath11kPullInstallKeyComplete(Data, Length, Table, KeyComplete);
        Text := Format('%u,%u,%u,%u,', [KeyComplete.VdevId, KeyComplete.KeyIdx, KeyComplete.KeyFlags,
          KeyComplete.Status]);
        if Status = 0 then
          Text := Text + Hex(@KeyComplete.PeerMacaddr.Addr[0], 6);
      end;
    WmiEventPeerAssocConfirm:
      begin
        Status := Ath11kPullPeerAssocConfirm(Data, Length, Table, Confirm);
        Text := Format('%u,', [Confirm.VdevId]);
        if Status = 0 then
          Text := Text + Hex(@Confirm.PeerMacaddr.Addr[0], 6);
      end;
    WmiEventRoam:
      begin
        Status := Ath11kPullRoamEvent(Data, Length, Table, Roam);
        Text := Hex(@Roam, SizeOf(Roam));
      end;
    WmiEventKickout:
      begin
        Status := Ath11kPullPeerKickout(Data, Length, Table, Kickout);
        if Status = 0 then
          Text := Hex(@Kickout.PeerMacaddr.Addr[0], 6);
      end;
  else
    begin
      New(Info);
      Status := Ath11kPullRegulatoryChannelList(Data, Length, Table, Item.Kind = WmiEventRegulatoryExtended, Info^);
      if Status = 0 then
        Text := Regulatory(Info^);
      Dispose(Info);
    end;
  end;
  Result := 'r' + IntToStr(Status) + ' ' + Text;
end;

procedure TestQualcommWmiEvents;
var
  Table: array of Pointer;
  Data: array of Byte;
  Index, Position: Integer;
  Got: string;
begin
  SetLength(Table, WmiTagMax);
  for Index := 0 to High(Ath11kWmiEventCases) do
  begin
    SetLength(Data, Length(Ath11kWmiEventCases[Index].Data) div 2 + 4);
    for Position := 0 to Length(Ath11kWmiEventCases[Index].Data) div 2 - 1 do
      Data[Position] := StrToInt('$' + Copy(Ath11kWmiEventCases[Index].Data, Position * 2 + 1, 2));
    Got := RunCase(Ath11kWmiEventCases[Index], @Data[0], Length(Ath11kWmiEventCases[Index].Data) div 2, @Table[0]);
    Check(Got = Ath11kWmiEventCases[Index].Linux, 'ath11k wmi event ' + Ath11kWmiEventCases[Index].Name +
      ' is read as Linux reads it');
    if Got <> Ath11kWmiEventCases[Index].Linux then
    begin
      WriteLn('  ours:  ', Got);
      WriteLn('  Linux: ', Ath11kWmiEventCases[Index].Linux);
    end;
  end;
end;

end.
