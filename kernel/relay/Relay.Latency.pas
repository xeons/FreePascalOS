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
  A relay's interrupt to event latency (Io.EventLatency): one path per
  user-mode driver, named after it, sampled when an event reaches its
  class framework (a relayed read completed with a report's stamp, a
  game controller's state given to /dev/gamepads).
}
unit Relay.Latency;

{$mode objfpc}

interface

uses
  Relay.Types;

{ Stamp: when the report came (microseconds since boot); 0 (a report
  that was kept until a read came) is not recorded. }
procedure RecordRelayLatency(Relay: PRelay; Stamp: QWord);

implementation

uses
  Abi.SystemCalls,
  Io.EventLatency;

procedure RecordRelayLatency(Relay: PRelay; Stamp: QWord);
begin
  if Stamp = 0 then
    Exit;
  if not Relay^.LatencyPathKnown then
  begin
    Relay^.LatencyPath := FindLatencyPath(@Relay^.DriverName[0], EventLatencyUserMode);
    Relay^.LatencyPathKnown := True;
  end;
  RecordLatency(Relay^.LatencyPath, MicrosecondsSince(Stamp));
end;

end.
