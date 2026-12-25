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
  none, the first program waits for one. It says once that it waits, and
  looks again whenever a volume is mounted (FileSystem.Volumes'
  arrival event), at least every 250 ms.

  After rootwait=SECONDS (30 by default) without one, what storage there
  was goes on the screen, so a photograph of it says why: every block
  device and volume (with its label), then every xHCI controller's ports
  with something on them and the USB devices behind them
  (Drivers.Xhci.WriteUsbPortSummary, registered with
  Io.HardwareReports). Then it waits on, with no end, as
  Linux's rootwait does: a stick that comes later still starts the
  system, and its boot log (Io.BootLogFile) then says how late it came.
  Only rootwait=0 (the default under test-exit, where the test set the
  disks up before booting) gives up at once.
}
unit Processes.SystemVolumeWait;

{$mode objfpc}

interface

{ Selects the system volume (Processes.Paths), waiting for it as above.
  False only under rootwait=0 when there is none; the storage seen is
  then written to the log. }
function WaitForSystemVolume: Boolean;

implementation

uses
  Kernel.Options,
  Kernel.Clock,
  Io.BlockDevice,
  FileSystem.Types,
  FileSystem.Volumes,
  Processes.Paths,
  Io.HardwareReports,
  Io.Firmware,
  Modules.BootSet,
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
  DebugWrite(' s for the system volume (labelled ');
  DebugWrite(WantedSystemVolumeLabel);
  DebugWriteLine(', rootwait= changes the wait)');
  DebugEndMessage;
end;

procedure SayStillWaiting;
begin
  DebugBeginMessage;
  DebugWriteTag('init');
  DebugWrite('Still waiting for the system volume (labelled ');
  DebugWrite(WantedSystemVolumeLabel);
  DebugWriteLine('): the system starts when it comes');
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
  if Assigned(UsbReports.WritePortSummary) then
    UsbReports.WritePortSummary();
  { A storage driver the boot set lacks is the likeliest reason. }
  WriteBootSetProblems;
end;

{ Looks again whenever a volume is mounted, at least every 250 ms,
  until Deadline (none: no end). }
function WaitUntil(Deadline: QWord; HasDeadline: Boolean): Boolean;
var
  Now: QWord;
  Remaining: QWord;
begin
  repeat
    Remaining := LookIntervalMilliseconds;
    if HasDeadline then
    begin
      Now := UptimeMilliseconds;
      if Now >= Deadline then
        Exit(False);
      if Deadline - Now < Remaining then
        Remaining := Deadline - Now;
    end;
    WaitForVolumeArrival(Remaining);
  until SelectSystemVolume;
  Result := True;
end;

function FindSystemVolume: Boolean;
var
  Wait: QWord;
begin
  Result := SelectSystemVolume;
  if Result then
    Exit;
  Wait := WaitMilliseconds;
  if Wait = 0 then
  begin
    WriteStorageSeen;
    Exit;
  end;
  SayWaiting(Wait);
  if WaitUntil(UptimeMilliseconds + Wait, True) then
    Exit(True);
  WriteStorageSeen;
  SayStillWaiting;
  Result := WaitUntil(0, False);
end;

{ The firmware drivers asked for before the volume came (a late USB
  stick) is delivered now. }
function WaitForSystemVolume: Boolean;
begin
  Result := FindSystemVolume;
  if Result then
    DeliverRequestedFirmware;
end;

end.
