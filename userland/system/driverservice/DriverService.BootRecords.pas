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
  The driver service's record of each boot's devices and events
  (Devices.BootHistory: /var/lib/drivers/boots, the last 10 boots): a
  thread of its own, so a host start never waits on it. It opens this
  boot's record at start, writes the device manager into it, then
  looks every SaveCheckMilliseconds at the device manager's generation
  and newest event and writes it again when either changed and the
  last write is at least SaveSpacingMilliseconds old. On a read-only
  system volume it says so once and keeps nothing.

  Before the first write it runs what the start hook gives it (the
  persistent device settings: DriverService.Settings), and each look
  approves the USB4 devices allowed that came (ApplyApprovalsNow) and
  saves the health reporters' held dumps as files
  (DriverService.HealthDumps) and keeps this machine's boot set up to
  date (DriverService.BootSet).
}
unit DriverService.BootRecords;

{$mode objfpc}{$H+}

interface

type
  TBootStartHook = procedure;

{ Starts the thread; Hook (may be nil) runs on it first. }
procedure StartBootRecords(Hook: TBootStartHook);

implementation

uses
  Classes,
  SysUtils,
  Abi.SystemCalls,
  Sys.BootStart,
  Sys.Time,
  Devices.Model,
  Devices.ManagerReader,
  Devices.ManagerKernel,
  Devices.BootHistory,
  DriverService.Settings,
  DriverService.HealthDumps,
  DriverService.BootSet;

const
  DevicesPath = '/dev/devices';
  SaveCheckMilliseconds = 2000;
  SaveSpacingMilliseconds = 5000;

type
  TBootRecordThread = class(TThread)
  private
    FHook: TBootStartHook;
  protected
    procedure Execute; override;
  public
    constructor Create(Hook: TBootStartHook);
  end;

procedure Say(const Text: string);
begin
  WriteLn('driverservice: ', Text);
  { The thread's own output buffer: the log service gets the line now. }
  Flush(Output);
end;

constructor TBootRecordThread.Create(Hook: TBootStartHook);
begin
  FHook := Hook;
  FreeOnTerminate := True;
  inherited Create(False);
end;

procedure TBootRecordThread.Execute;
var
  Reader: TKernelDeviceManagerReader;
  Boot: TDeviceBootInfo;
  Info: TAbiDevicesSnapshotInfo;
  LastGeneration, LastSequence: QWord;
  LastSave: QWord;
  Saved, Recording: Boolean;
begin
  if Assigned(FHook) then
    FHook();
  Reader := TKernelDeviceManagerReader.Create(DevicesPath);
  try
    if not Reader.Opened then
    begin
      Say('no device manager (' + DevicesPath + '): no boot records');
      Exit;
    end;
    Recording := OpenBootRecord(DefaultBootHistoryFolder, BootStartNanoseconds, BootStartedText, Boot);
    if not Recording then
    begin
      Say('cannot write ' + DefaultBootHistoryFolder + ': this boot''s devices are not kept');
      Boot := Default(TDeviceBootInfo);
    end
    else
      Say(Format('boot record %d in %s (the last %d boots are kept)', [Boot.Number, Boot.Folder, KeptBoots]));
    LastGeneration := High(QWord);
    LastSequence := High(QWord);
    LastSave := 0;
    Saved := False;
    repeat
      Info := Default(TAbiDevicesSnapshotInfo);
      if Recording and (Reader.Control(ControlDevicesGetSnapshotInfo, Info, SizeOf(Info)) = ErrorNone) and
         ((Info.Generation <> LastGeneration) or (Info.LastEventSequence <> LastSequence)) and
         (not Saved or (UptimeMilliseconds - LastSave >= SaveSpacingMilliseconds)) then
      begin
        if SaveBootRecord(Reader, Boot) then
        begin
          if not Saved then
            Say(Format('boot record %d: %d devices, %d events', [Boot.Number, Boot.DeviceCount, Boot.EventCount]));
          Saved := True;
          LastGeneration := Info.Generation;
          LastSequence := Info.LastEventSequence;
        end;
        LastSave := UptimeMilliseconds;
      end;
      ApplyApprovalsNow;
      SaveHeldHealthDumps(Reader, Boot.Number);
      KeepMachineBootSet(Reader);
      Sleep(SaveCheckMilliseconds);
    until Terminated;
  finally
    Reader.Free;
  end;
end;

procedure StartBootRecords(Hook: TBootStartHook);
begin
  TBootRecordThread.Create(Hook);
end;

end.
