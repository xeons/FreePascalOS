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
  The Wi-Fi notification icon: shown while the machine has a wireless
  adapter, with the signal's bars when joined (the tooltip names the
  network and the signal), a grey fan with dots while joining, the fan
  crossed out with the radio off, and empty bars when not connected. A
  failed join (a wrong password) is told in a balloon, once. Looked at
  every second (Refresh, from the taskbar's clock); a click opens the
  list of networks (Desktop.WirelessPopup).
}
unit Desktop.WirelessIndicator;

{$mode objfpc}
{$H+}

interface

type
  TWirelessIndicator = class
  private
    FShown: Boolean;
    FShownTooltip: string;
    FShownPicture: LongWord;
    FWasJoining: Boolean;
    FJoiningSsid: string;
  public
    procedure Refresh;
  end;

function IsWirelessPicture(Picture: LongWord): Boolean;
{ The picture for a status (Sys.Wireless). }
function WirelessPictureFor(State: LongWord; SignalDbm: LongInt): LongWord;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Wireless,
  Sys.WirelessService,
  Windowing.Protocol,
  Windowing.Notifications;

const
  WirelessIconNumber = 3;
  FailureNotificationCode = 31;

function IsWirelessPicture(Picture: LongWord): Boolean;
begin
  Result := (Picture >= NotificationPictureWirelessOff) and (Picture <= NotificationPictureWirelessSignal4);
end;

function WirelessPictureFor(State: LongWord; SignalDbm: LongInt): LongWord;
begin
  case State of
    WirelessStateRadioOff: Result := NotificationPictureWirelessOff;
    WirelessStateScanning, WirelessStateIdle: Result := NotificationPictureWirelessSignal0;
    WirelessStateConnected: Result := NotificationPictureWirelessSignal0 + LongWord(SignalBars(SignalDbm));
  else
    Result := NotificationPictureWirelessConnecting;
  end;
end;

procedure TWirelessIndicator.Refresh;
var
  Adapters: TWirelessAdapterArray;
  Status: TAbiWirelessStatus;
  Tooltip: string;
  Picture: LongWord;
  Joining: Boolean;
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Active: Integer;
begin
  Adapters := ListWirelessAdapters;
  if Length(Adapters) = 0 then
  begin
    if FShown then
      RemoveNotificationIcon(WirelessIconNumber);
    FShown := False;
    Exit;
  end;
  Active := ActiveWirelessAdapter(Adapters);
  GetWirelessStatus(Adapters[Active].Index, Status);
  Picture := WirelessPictureFor(Status.State, Status.SignalDbm);
  case Status.State of
    WirelessStateRadioOff: Tooltip := 'Wi-Fi is off';
    WirelessStateConnected:
      Tooltip := Format('%s' + LineEnding + 'Wi-Fi, signal %d%%', [StatusSsid(Status), SignalPercent(Status.SignalDbm)]);
    WirelessStateIdle, WirelessStateScanning: Tooltip := 'Wi-Fi: not connected';
  else
    Tooltip := 'Connecting to ' + StatusSsid(Status) + '...';
  end;
  { Several adapters: which one this is. }
  if Length(Adapters) > 1 then
    Tooltip := Tooltip + ' (' + StrPas(@Adapters[Active].InterfaceName[0]) + ')';
  { A join that ended without connecting: say why, once. }
  Joining := Status.State in [WirelessStateAuthenticating, WirelessStateAssociating, WirelessStateAssociated];
  if Joining then
  begin
    FWasJoining := True;
    FJoiningSsid := StatusSsid(Status);
  end
  else if FWasJoining then
  begin
    FWasJoining := False;
    if Status.State <> WirelessStateConnected then
    begin
      Request := NewWirelessRequest(WirelessRequestStatus);
      if (AskWirelessService(Request, Reply) = 0) and (Reply.State = ServiceStateFailed) and (Reply.Message[0] <> #0) then
        ShowNotification(FailureNotificationCode, NotificationPictureWarning, 'Could not connect to ' + FJoiningSsid,
          StrPas(@Reply.Message[0]), WirelessIconNumber);
    end;
  end;
  if FShown and (Tooltip = FShownTooltip) and (Picture = FShownPicture) then
    Exit;
  FShown := True;
  FShownTooltip := Tooltip;
  FShownPicture := Picture;
  ShowNotificationIcon(WirelessIconNumber, Picture, Tooltip);
end;

end.
