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
  The driver service's saving of health reporters' dumps
  (Devices.HealthDumps): at each look of the boot record thread, every
  reporter holding a dump has it read (DeviceHealthDump gives the held
  one back), written to /var/log/devices/DEVICE/REPORTER-NNNNNN.dump
  and cleared in the kernel, so the reporter's next failure is dumped
  too. A dump that could not be written is left held (and tried again
  at the next look, once per dump time).
}
unit DriverService.HealthDumps;

{$mode objfpc}{$H+}

interface

uses
  Devices.ManagerReader;

{ Saves every held dump; BootNumber goes into the files' headers. }
procedure SaveHeldHealthDumps(Reader: TDeviceManagerReader; BootNumber: Integer);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Devices.Model,
  Devices.ManagerNodes,
  Devices.DriverTexts,
  Devices.HealthDumps;

var
  { The dump times already refused by the folder: not tried again. }
  FailedTimes: array of QWord;
  ToldUnwritable: Boolean = False;

procedure Say(const Text: string);
begin
  WriteLn('driverservice: ', Text);
  Flush(Output);
end;

function Failed(Time: QWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FailedTimes) do
    if FailedTimes[Index] = Time then
      Exit(True);
  Result := False;
end;

function TakenText(Milliseconds: QWord): string;
begin
  Result := Format('%d.%.3d s after start', [Milliseconds div 1000, Milliseconds mod 1000]);
  try
    Result := Result + ', ' + FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + ' (saved)';
  except
    on EConvertError do ;
  end;
end;

procedure SaveHeldHealthDumps(Reader: TDeviceManagerReader; BootNumber: Integer);
var
  Reporters: TDeviceHealthReporters;
  Index: Integer;
  Tree: TDeviceTree;
  Node: TDeviceNode;
  Header: THealthDumpHeader;
  Done: Boolean;
  Text, Path, Name: string;
begin
  Reporters := ReadHealthReporters(Reader, 0);
  Tree := nil;
  try
    for Index := 0 to High(Reporters) do
    begin
      if (Reporters[Index].Flags and DeviceHealthDumpHeld) = 0 then
        Continue;
      if Failed(Reporters[Index].DumpTime) then
        Continue;
      Name := StrPas(PChar(@Reporters[Index].Name[0]));
      if (RunHealthVerb(Reader, Reporters[Index].NodeId, 'dump', Name, Done, Text) <> ErrorNone) or not Done then
        Continue;
      if Tree = nil then
      begin
        Tree := TDeviceTree.Create;
        MergeDeviceManagerNodes(Tree, Reader);
      end;
      Header := Default(THealthDumpHeader);
      Node := Tree.FindKernelNode(Reporters[Index].NodeId);
      if Node <> nil then
      begin
        Header.DeviceId := HealthDumpDeviceId(Node);
        Header.Driver := Node.Driver;
      end
      else
        Header.DeviceId := 'node-' + IntToStr(Reporters[Index].NodeId);
      Header.Reporter := Name;
      Header.Boot := BootNumber;
      Header.Taken := TakenText(Reporters[Index].DumpTime);
      Header.Errors := Reporters[Index].Errors;
      Header.Recoveries := Reporters[Index].Recoveries;
      Path := SaveHealthDump(DefaultHealthDumpFolder, Header, Text);
      if Path = '' then
      begin
        SetLength(FailedTimes, Length(FailedTimes) + 1);
        FailedTimes[High(FailedTimes)] := Reporters[Index].DumpTime;
        if not ToldUnwritable then
          Say('cannot write ' + DefaultHealthDumpFolder + ': health dumps stay held in the kernel');
        ToldUnwritable := True;
        Continue;
      end;
      Say(Format('health dump of %s''s %s reporter saved in %s', [Header.DeviceId, Name, Path]));
      RunHealthVerb(Reader, Reporters[Index].NodeId, 'clear', Name, Done, Text);
    end;
  finally
    Tree.Free;
  end;
end;

end.
