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
  Waiting for the system volume before the first program starts.

  The system volume may be on a disk that comes a moment after start-up:
  a USB stick whose port needed its power switched on, whose link took
  long to train, or that sits behind a hub. So when Processes.Paths finds
  none, the first program waits for one, at most rootwait=SECONDS (30 by
  default; 0 under test-exit, where the test set the disks up before
  booting, unless the option is given). It says once that it waits, and
  looks again whenever a volume is mounted (FileSystem.Volumes'
  arrival event), at least every 250 ms.

  When none came, what storage there was goes on the screen, so a
  photograph of it says why: every block device and volume (with its
  label), then every xHCI controller's ports with something on them and
  the USB devices behind them (Drivers.Xhci.WriteUsbPortSummary).
}
unit Processes.SystemVolumeWait;

{$mode objfpc}

interface

{ Selects the system volume (Processes.Paths), waiting for it as above.
  False if none came; the storage seen is then written to the log. }
function WaitForSystemVolume: Boolean;

implementation

uses
  Kernel.Options,
  Kernel.Clock,
  Io.BlockDevice,
  FileSystem.Types,
  FileSystem.Volumes,
  Processes.Paths,
  Drivers.Xhci,
  Debug.Output;

const
  DefaultWaitSeconds = 30;
  { The longest wait rootwait= may ask for (an hour). }
  MaximumWaitSeconds = 3600;
  LookIntervalMilliseconds = 250;

{ How long to wait, in milliseconds. }
function WaitMilliseconds: QWord;
var
  Seconds: QWord;
begin
  if not GetKernelOptionNumber('rootwait', Seconds) then
  begin
    if KernelOptionIsSet(OptionTestExit) then
      Exit(0);
    Seconds := DefaultWaitSeconds;
  end;
  if Seconds > MaximumWaitSeconds then
    Seconds := MaximumWaitSeconds;
  Result := Seconds * 1000;
end;

procedure SayWaiting(Milliseconds: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag('init');
  DebugWrite('Waiting up to ');
  DebugWriteDecimal(Milliseconds div 1000);
  DebugWriteLine(' s for the system volume (labelled ' + SystemVolumeLabel + ', rootwait= changes the wait)');
  DebugEndMessage;
end;

procedure WriteVolumeLine(Volume: PVolume);
begin
  DebugBeginMessage;
  DebugWriteTag('init');
  DebugWrite('Volume /');
  DebugWrite(@Volume^.Name[0]);
  DebugWrite(' (');
  DebugWrite(@Volume^.TypeName[0]);
  if Volume^.VolumeLabel[0] <> #0 then
  begin
    DebugWrite(', labelled ');
    DebugWrite(@Volume^.VolumeLabel[0]);
  end
  else
    DebugWrite(', no label');
  DebugWriteLine(')');
  DebugEndMessage;
end;

{ Every disk, partition and volume there is, and the USB ports. }
procedure WriteStorageSeen;
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('init');
  DebugWrite('Storage seen: ');
  DebugWriteDecimal(BlockDeviceCount);
  DebugWrite(' block devices, ');
  DebugWriteDecimal(VolumeCount);
  DebugWriteLine(' volumes');
  DebugEndMessage;
  for Index := 0 to BlockDeviceCount - 1 do
    WriteBlockDeviceDescription(BlockDeviceAt(Index));
  for Index := 0 to VolumeCount - 1 do
    WriteVolumeLine(VolumeAt(Index));
  WriteUsbPortSummary;
end;

function WaitForSystemVolume: Boolean;
var
  Wait: QWord;
  Deadline: QWord;
  Now: QWord;
  Remaining: QWord;
begin
  Result := SelectSystemVolume;
  if Result then
    Exit;
  Wait := WaitMilliseconds;
  if Wait > 0 then
  begin
    SayWaiting(Wait);
    Deadline := UptimeMilliseconds + Wait;
    repeat
      Now := UptimeMilliseconds;
      if Now >= Deadline then
        Break;
      Remaining := Deadline - Now;
      if Remaining > LookIntervalMilliseconds then
        Remaining := LookIntervalMilliseconds;
      WaitForVolumeArrival(Remaining);
      Result := SelectSystemVolume;
    until Result;
    if Result then
      Exit;
  end;
  WriteStorageSeen;
end;

end.
