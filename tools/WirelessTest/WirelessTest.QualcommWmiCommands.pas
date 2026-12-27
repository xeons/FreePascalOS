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
  QualcommWireless.WmiCommands against Linux's wmi.c compiled on the host
  (WirelessTest.QualcommWmiCommands.inc, qualcomm_wmi_command_trace.py):
  every command's bytes, with and without the services that change them.
}
unit WirelessTest.QualcommWmiCommands;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestQualcommWmiCommands;

implementation

uses
  SysUtils,
  TestChecks,
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Htc,
  QualcommWireless.Wmi,
  QualcommWireless.WmiCommands,
  QualcommWireless.WmiPeerCommands;

var
  WmiTrace: string;
  WmiClock: QWord;

procedure Say(const Text: string);
begin
  WmiTrace := WmiTrace + Text;
end;

function Capture(Context: Pointer; Pipe: Integer; Data: PByte; Length: LongWord; TransferId: Word): Integer;
var
  Index: Integer;
begin
  WmiTrace := WmiTrace + 'e' + IntToStr(TransferId) + ':';
  for Index := SizeOf(TAth11kHtcHdr) to Integer(Length) - 1 do
    WmiTrace := WmiTrace + LowerCase(IntToHex(Data[Index], 2));
  WmiTrace := WmiTrace + ' ';
  Result := 0;
end;

procedure Pump(Context: Pointer; Milliseconds: LongWord);
begin
  Inc(WmiClock, Milliseconds);
end;

function Clock(Context: Pointer): QWord;
begin
  Result := WmiClock;
end;

procedure CompareCommand(const Name, Expected: string);
var
  At: Integer;
begin
  Check(WmiTrace = Expected, 'ath11k wmi command ' + Name + ' is Linux''s');
  if WmiTrace <> Expected then
  begin
    At := 1;
    while (At <= Length(WmiTrace)) and (At <= Length(Expected)) and (WmiTrace[At] = Expected[At]) do
      Inc(At);
    WriteLn('  first difference at ', At, ': ', Copy(WmiTrace, At - 20, 80));
    WriteLn('  Linux:                ', Copy(Expected, At - 20, 80));
  end;
end;

{$I WirelessTest.QualcommWmiCommands.inc}

procedure TestQualcommWmiCommands;
var
  Htc: ^TAth11kHtc;
  Wmi: ^TAth11kWmi;
  Platform: TAth11kWmiPlatform;
  ServiceSet: Integer;
begin
  New(Htc);
  New(Wmi);
  for ServiceSet := 0 to 1 do
  begin
    FillChar(Htc^, SizeOf(Htc^), 0);
    Htc^.Platform.Send := @Capture;
    Htc^.Platform.Pump := @Pump;
    Htc^.Platform.Milliseconds := @Clock;
    Htc^.Endpoints[1].UplinkPipe := 3;
    Htc^.WmiEndpointCount := 1;
    FillChar(Platform, SizeOf(Platform), 0);
    Ath11kWmiAttach(Wmi^, Platform, Htc, False, True, 2, 3);
    Wmi^.Endpoints[0] := 1;
    { wmi->max_msg_len: what the WMI endpoint's connection gave. }
    Wmi^.MaximumMessageLength[0] := 1488;
    if ServiceSet = 0 then
      RunWmiCommandTrace(Wmi^, ServiceSet, 'services')
    else
      RunWmiCommandTrace(Wmi^, ServiceSet, 'none');
  end;
  Dispose(Wmi);
  Dispose(Htc);
end;

end.
