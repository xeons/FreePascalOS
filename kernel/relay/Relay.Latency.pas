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

  Where the time goes, from the stamps a completion carries
  (TAbiDriverRingEntry.Code): three paths more per driver, NAME/wake
  (from the report to the host waking for it), NAME/driver (to the
  driver completing the read that carries it) and NAME/relay (to the
  relay taking that completion); the whole path, NAME, ends where the
  event reaches its class framework.
}
unit Relay.Latency;

{$mode objfpc}

interface

uses
  Relay.Types;

{ Stamp: when the report came (microseconds since boot); 0 (a report
  that was kept until a read came) is not recorded. }
procedure RecordRelayLatency(Relay: PRelay; Stamp: QWord);
{ A completion of a read answered with a report: Stamp its time, Stages
  the host's stamps (TAbiDriverRingEntry.Code; 0: none). Any level up
  to dispatch. }
procedure RecordRelayStages(Relay: PRelay; Stamp, Stages: QWord);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Io.TextBuffers,
  Io.EventLatency;

const
  StageNames: array[0..2] of PChar = ('/wake', '/driver', '/relay');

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

procedure FindStagePaths(Relay: PRelay);
var
  Index: LongInt;
  Name: array[0..EventLatencyNameLength - 1] of Char;
begin
  for Index := 0 to High(StageNames) do
  begin
    CopyText(@Name[0], @Relay^.DriverName[0], SizeOf(Name));
    AppendText(@Name[0], SizeOf(Name), StageNames[Index]);
    Relay^.StagePaths[Index] := FindLatencyPath(@Name[0], EventLatencyUserMode);
  end;
  Relay^.StagePathsKnown := True;
end;

procedure RecordRelayStages(Relay: PRelay; Stamp, Stages: QWord);
begin
  if (Stamp = 0) or (Stages = 0) then
    Exit;
  if not Relay^.StagePathsKnown then
    FindStagePaths(Relay);
  RecordLatency(Relay^.StagePaths[0], Stages and $FFFFFFFF);
  RecordLatency(Relay^.StagePaths[1], Stages shr 32);
  RecordLatency(Relay^.StagePaths[2], MicrosecondsSince(Stamp));
end;

end.
