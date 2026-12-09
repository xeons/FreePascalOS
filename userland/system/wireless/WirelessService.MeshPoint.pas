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
  A mesh point (802.11s): the adapter joins the mesh of a Mesh ID on a
  channel (the kernel's Wireless.Mesh beacons, peers with the mesh points
  it hears and carries the data) and the interface gets a static address
  - the one asked for, or 10.42.0.N/24 from its Ethernet address. Open
  peering only: AMPE (SAE-authenticated, encrypted mesh) is not done.
}
unit WirelessService.MeshPoint;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  TMeshPoint = class
  private
    FAdapter: LongWord;
    FAddress: array[0..5] of Byte;
    FInterfaceName: string;
    FActive: Boolean;
    FMeshId: string;
    FSavedMethod: string;
  public
    constructor Create(AdapterIndex: LongWord; const Address: array of Byte; const InterfaceName: string);
    destructor Destroy; override;
    { Frequency 0: 2437 MHz (channel 6); Address '' for 10.42.0.N/24. }
    function Join(const MeshId: string; Frequency: LongWord; const Address: string): LongInt;
    procedure Leave;
    procedure HandleEvent(const Event: TAbiWirelessEvent);
    property Active: Boolean read FActive;
  end;

implementation

uses
  SysUtils,
  Sys.Errors,
  Sys.Wireless,
  WirelessService.InterfaceAddress;

procedure Say(const Text: string);
begin
  WriteLn('wireless: ', Text);
  Flush(Output);
end;

constructor TMeshPoint.Create(AdapterIndex: LongWord; const Address: array of Byte; const InterfaceName: string);
begin
  inherited Create;
  FAdapter := AdapterIndex;
  Move(Address[0], FAddress[0], 6);
  FInterfaceName := InterfaceName;
end;

destructor TMeshPoint.Destroy;
begin
  Leave;
  inherited Destroy;
end;

function TMeshPoint.Join(const MeshId: string; Frequency: LongWord; const Address: string): LongInt;
var
  Settings: TAbiWirelessAccessPoint;
  Host: Integer;
  Chosen: string;
begin
  if (MeshId = '') or (Length(MeshId) > 32) then
    Exit(ErrorInvalidArgument);
  if FActive then
    Leave;
  if Frequency = 0 then
    Frequency := 2437;
  FillChar(Settings, SizeOf(Settings), 0);
  Settings.Size := SizeOf(Settings);
  Settings.Flags := WirelessAccessPointMesh;
  Settings.SsidLength := Length(MeshId);
  Move(MeshId[1], Settings.Ssid[0], Length(MeshId));
  Settings.Frequency := Frequency;
  Settings.BeaconInterval := 100;
  Result := ErrorCodeOf(WirelessRequest(WirelessStartAccessPoint, FAdapter, @Settings, SizeOf(Settings), 0));
  if Result <> ErrorNone then
    Exit;
  FActive := True;
  FMeshId := MeshId;
  Chosen := Address;
  if Chosen = '' then
  begin
    Host := FAddress[5];
    if (Host = 0) or (Host = 255) then
      Host := FAddress[4];
    if (Host = 0) or (Host = 255) then
      Host := 1;
    Chosen := Format('10.42.0.%d/24', [Host]);
  end;
  SetStaticAddress(FInterfaceName, Chosen, FSavedMethod);
  Say(Format('mesh "%s" joined on %s (%d MHz), address %s', [MeshId, FInterfaceName, Frequency, Chosen]));
end;

procedure TMeshPoint.Leave;
begin
  if not FActive then
    Exit;
  WirelessRequest(WirelessStopAccessPoint, FAdapter, nil, 0, 0);
  FActive := False;
  RestoreAddress(FInterfaceName, FSavedMethod);
  Say(Format('mesh "%s" left', [FMeshId]));
end;

procedure TMeshPoint.HandleEvent(const Event: TAbiWirelessEvent);
begin
  case Event.Kind of
    WirelessEventStationAssociated: Say('mesh: peer ' + BssidText(Event.Bssid) + ' joined');
    WirelessEventStationLeft: Say('mesh: peer ' + BssidText(Event.Bssid) + ' left');
  end;
end;

end.
