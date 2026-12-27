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
  Following the device manager's event stream: what the open's queue
  has given since the last look, as timeline entries, and whether the
  tree must be read again.

  Each event names its node by the kernel's identifier; the follower
  finds it in the tree it was given (a node that just arrived is not in
  it yet: NodeId stays empty until the tree is read again). The tree is
  stale when the device manager's generation is not the one it was read
  at; and after an "events lost" record (the queue overflowed) nothing
  but a new reading can say what happened, so the follower says so.
}
unit Devices.EventStream;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Contnrs,
  Devices.Model,
  Devices.ManagerReader;

type
  TDeviceFollowResult = record
    { Events taken from the queue (events-lost records included). }
    Count: Integer;
    { The queue overflowed: read the tree again. }
    Lost: Boolean;
    { The tree is not the device manager's tree now. }
    Stale: Boolean;
  end;

  TDeviceEventFollower = class
  private
    FReader: TDeviceManagerReader;
  public
    { Reader stays the caller's. }
    constructor Create(Reader: TDeviceManagerReader);
    { Takes what the queue holds into Events (TDeviceEvent, owned by
      Events), filled against Tree. }
    function Poll(Tree: TDeviceTree; Events: TObjectList): TDeviceFollowResult;
    { The device manager's generation now (0 if it can't be read). }
    function CurrentGeneration: QWord;
    property Reader: TDeviceManagerReader read FReader;
  end;

implementation

uses
  Abi.SystemCalls,
  Devices.ManagerNodes;

constructor TDeviceEventFollower.Create(Reader: TDeviceManagerReader);
begin
  inherited Create;
  FReader := Reader;
end;

function TDeviceEventFollower.CurrentGeneration: QWord;
var
  Info: TAbiDevicesSnapshotInfo;
begin
  Info := Default(TAbiDevicesSnapshotInfo);
  if FReader.Control(ControlDevicesGetSnapshotInfo, Info, SizeOf(Info)) = ErrorNone then
    Result := Info.Generation
  else
    Result := 0;
end;

function TDeviceEventFollower.Poll(Tree: TDeviceTree; Events: TObjectList): TDeviceFollowResult;
var
  Records: TDeviceEventArray;
  Index: Integer;
  Event: TDeviceEvent;
begin
  Result.Count := 0;
  Result.Lost := False;
  Result.Stale := False;
  if FReader.ReadQueuedEvents(Records) <> ErrorNone then
    Exit;
  for Index := 0 to High(Records) do
  begin
    Event := TDeviceEvent.Create;
    FillDeviceEvent(Tree, Records[Index], Event);
    Events.Add(Event);
    if Records[Index].Kind = DeviceEventEventsLost then
      Result.Lost := True;
  end;
  Result.Count := Length(Records);
  Result.Stale := Result.Lost or ((Result.Count > 0) and (CurrentGeneration <> Tree.Generation));
end;

end.
