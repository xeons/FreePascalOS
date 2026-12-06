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
  The wired network's notification icon, an Ethernet socket: how the
  best connected wired interface is doing (Configuration.NetworkStatus)
  - connected, with its address in the tooltip ("eth0: 10.0.2.15 -
  connected"), connecting, linked but without an address, no cable
  (crossed out), or no network adapter at all. Wi-Fi adapters'
  interfaces are the Wi-Fi icon's (Desktop.WirelessIndicator): a
  machine with only those shows no wired icon. The shell shows it
  through the same interface as any program (Windowing.Notifications).

  The network service's state folder is watched, so a new address or a
  lost lease shows at once; the kernel's link is looked at every second
  (Refresh, from the taskbar's clock), so a cable pulled out shows too.
}
unit Desktop.NetworkIndicator;

{$mode objfpc}
{$H+}

interface

uses
  Configuration.NetworkStatus;

type
  TNetworkIndicator = class
  private
    FShown: Boolean;
    FShownTooltip: string;
    FShownPicture: LongWord;
    FWatch: Int64;
    procedure StartWatching;
    procedure StopWatching;
    procedure StateFolderChanged(Handle: Int64);
  public
    constructor Create;
    destructor Destroy; override;
    { Shows the icon as the network is now, if that changed. }
    procedure Refresh;
  end;

{ True for the pictures the network icon shows (a click on one opens
  the list of interfaces). }
function IsNetworkPicture(Picture: LongWord): Boolean;
{ The picture (NotificationPicture*) for a wired interface in
  Condition. }
function NetworkPictureFor(Condition: TNetworkCondition): LongWord;
{ An interface's picture: the Wi-Fi fan with its signal for a Wi-Fi
  adapter's, the Ethernet socket for the others. }
function InterfacePictureFor(const Status: TInterfaceStatus): LongWord;
{ The interfaces of List that are not a Wi-Fi adapter's. }
function WiredInterfaces(const List: TInterfaceStatusList): TInterfaceStatusList;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Wireless,
  Windowing.Protocol,
  Windowing.Notifications,
  Windowing.HandleWatches,
  Desktop.WirelessIndicator;

const
  NetworkIconNumber = 2;
  NoWatch = -1;

function IsNetworkPicture(Picture: LongWord): Boolean;
begin
  Result := Picture in [NotificationPictureNetwork, NotificationPictureNetworkConnecting,
    NotificationPictureNetworkLimited, NotificationPictureNetworkNoLink, NotificationPictureNetworkNone];
end;

function NetworkPictureFor(Condition: TNetworkCondition): LongWord;
begin
  case Condition of
    ConditionConnected: Result := NotificationPictureNetwork;
    ConditionConnecting: Result := NotificationPictureNetworkConnecting;
    ConditionFailed: Result := NotificationPictureNetworkLimited;
  else
    { No cable, turned off, or never configured: not connected. }
    Result := NotificationPictureNetworkNoLink;
  end;
end;

{ The Wi-Fi adapter whose interface is Name; False if none. }
function FindWirelessAdapter(const Adapters: TWirelessAdapterArray; const Name: string;
  out Adapter: TAbiWirelessAdapter): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Adapters) do
    if StrPas(@Adapters[Index].InterfaceName[0]) = Name then
    begin
      Adapter := Adapters[Index];
      Exit(True);
    end;
  Result := False;
end;

function InterfacePictureFor(const Status: TInterfaceStatus): LongWord;
var
  Adapter: TAbiWirelessAdapter;
  Wireless: TAbiWirelessStatus;
begin
  if not FindWirelessAdapter(ListWirelessAdapters, Status.Name, Adapter) then
    Exit(NetworkPictureFor(Status.Condition));
  GetWirelessStatus(Adapter.Index, Wireless);
  Result := WirelessPictureFor(Wireless.State, Wireless.SignalDbm);
end;

function WiredInterfaces(const List: TInterfaceStatusList): TInterfaceStatusList;
var
  Adapters: TWirelessAdapterArray;
  Adapter: TAbiWirelessAdapter;
  Index: LongInt;
begin
  Result := nil;
  Adapters := ListWirelessAdapters;
  for Index := 0 to High(List) do
    if not FindWirelessAdapter(Adapters, List[Index].Name, Adapter) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := List[Index];
    end;
end;

constructor TNetworkIndicator.Create;
begin
  inherited Create;
  FWatch := NoWatch;
end;

destructor TNetworkIndicator.Destroy;
begin
  StopWatching;
  inherited Destroy;
end;

procedure TNetworkIndicator.StartWatching;
begin
  if FWatch <> NoWatch then
    Exit;
  FWatch := WatchNetworkState;
  if FWatch < 0 then
    FWatch := NoWatch
  else if not WatchHandle(FWatch, @StateFolderChanged) then
    StopWatching;
end;

procedure TNetworkIndicator.StopWatching;
begin
  if FWatch = NoWatch then
    Exit;
  StopWatchingHandle(FWatch);
  CloseHandle(FWatch);
  FWatch := NoWatch;
end;

procedure TNetworkIndicator.StateFolderChanged(Handle: Int64);
begin
  { The folder went: watched again by a later Refresh, once it is back. }
  if not TakeNetworkStateChanges(Handle) then
    StopWatching;
  Refresh;
end;

procedure TNetworkIndicator.Refresh;
var
  List: TInterfaceStatusList;
  Wired: TInterfaceStatusList;
  Best: LongInt;
  Tooltip: string;
  Picture: LongWord;
begin
  StartWatching;
  if ListInterfaceStatus(List) <> ErrorNone then
    List := nil;
  Wired := WiredInterfaces(List);
  { Only Wi-Fi: its own icon says it all. }
  if (Length(Wired) = 0) and (Length(List) > 0) then
  begin
    if FShown then
      RemoveNotificationIcon(NetworkIconNumber);
    FShown := False;
    Exit;
  end;
  List := Wired;
  Best := FindBestInterface(List);
  if Best < 0 then
  begin
    Tooltip := 'No network adapters';
    Picture := NotificationPictureNetworkNone;
  end
  else
  begin
    Tooltip := InterfaceSummary(List[Best]);
    Picture := NetworkPictureFor(List[Best].Condition);
  end;
  if FShown and (Tooltip = FShownTooltip) and (Picture = FShownPicture) then
    Exit;
  FShown := True;
  FShownTooltip := Tooltip;
  FShownPicture := Picture;
  ShowNotificationIcon(NetworkIconNumber, Picture, Tooltip);
end;

end.
