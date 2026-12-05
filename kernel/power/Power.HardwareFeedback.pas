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
  Watching the hardware feedback table (Hal.HardwareFeedback, Intel
  HFI): a thread on the boot processor looks twice a second whether the
  processor updated it (its package's thermal status says so) and if it
  did, the processors' capacities are read again
  (Kernel.ProcessorTopology.RefreshHardwareFeedback) and logged when
  they change. Looked for rather than interrupted for: the package
  thermal interrupt is not wired. Only the boot processor's package is
  watched (hybrid processors come in one package).
}
unit Power.HardwareFeedback;

{$mode objfpc}

interface

procedure StartHardwareFeedbackWatch;

implementation

uses
  Kernel.Scheduler,
  Kernel.ProcessorTopology,
  Hal.HardwareFeedback,
  Processes.Thread,
  Debug.Output;

const
  LookMilliseconds = 500;
  WatchPriority = 12;

var
  Updates: QWord = 0;

procedure WatchFeedback(Context: Pointer);
begin
  SetThreadAffinity(CurrentThread, 1);
  while True do
  begin
    SleepMilliseconds(LookMilliseconds);
    if TakeHardwareFeedbackUpdate then
    begin
      RefreshHardwareFeedback;
      Inc(Updates);
      { The first few, to show it works; then every hundredth. }
      if (Updates <= 3) or (Updates mod 100 = 0) then
      begin
        DebugBeginMessage;
        DebugWriteTag('topology');
        DebugWrite('hardware feedback update ');
        DebugWriteDecimal(Updates);
        DebugWrite(': processor 0 capacity ');
        DebugWriteDecimal(PlaceOf(0)^.Capacity);
        DebugWriteLine('');
        DebugEndMessage;
      end;
    end;
  end;
end;

procedure StartHardwareFeedbackWatch;
begin
  if not UsesHardwareFeedback then
    Exit;
  CreateSystemThread(@WatchFeedback, nil, WatchPriority, 'HardwareFeedback', False);
end;

end.
