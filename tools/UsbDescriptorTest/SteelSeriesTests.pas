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
  SteelSeries devices (Drivers.SteelSeriesReports, Drivers.SteelSeriesWheel)
  against Linux 7.3.7's hid-steelseries.c and hid-steelseries-arctis.c:
  the MSI RGB report byte for byte, the DMI table, each Arctis model's
  requests and answers (the reports the headsets send, as the parsers
  read them), the SET_REPORT each request becomes, and the SRW-S1's
  descriptor fixup, lights and their report.
}
unit SteelSeriesTests;

{$mode objfpc}
{$pointermath on}

interface

procedure TestSteelSeries;

implementation

uses
  SysUtils,
  UsbTestChecks,
  Drivers.SteelSeriesReports,
  Drivers.SteelSeriesWheel;

procedure TestMsiRgb;
var
  Report: TMsiRgbReport;
  Index: Integer;
  Unused: Boolean;
begin
  BuildMsiRgbReport(SteelSeriesMsiKlc, $11, $22, $33, Report);
  CheckNumber(SizeOf(Report), 524, 'MSI RGB report length');
  CheckNumber(Report[0], $0C, 'MSI RGB opcode');
  CheckNumber(Report[1], 0, 'MSI RGB byte 1');
  CheckNumber(Report[2], $66, 'MSI KLC mode');
  CheckNumber(Report[3], 0, 'MSI RGB byte 3');
  { keys[0] = 04h, keys[45] = 31h, keys[46] = 33h (32h is skipped),
    keys[101] = F0h. }
  CheckNumber(Report[4], $04, 'KLC first key');
  CheckNumber(Report[5], $11, 'KLC first red');
  CheckNumber(Report[6], $22, 'KLC first green');
  CheckNumber(Report[7], $33, 'KLC first blue');
  CheckNumber(Report[4 + 45 * 4], $31, 'KLC key 45');
  CheckNumber(Report[4 + 46 * 4], $33, 'KLC key 46');
  CheckNumber(Report[4 + 67 * 4], $49, 'KLC key 67 (48h skipped)');
  CheckNumber(Report[4 + 101 * 4], $F0, 'KLC last key');
  CheckNumber(Report[7 + 101 * 4], $33, 'KLC last blue');
  { Chunks 102 to 129: index FFh, no colour. }
  Unused := True;
  for Index := 102 to 129 do
    if (Report[4 + Index * 4] <> $FF) or (Report[5 + Index * 4] <> 0) or (Report[6 + Index * 4] <> 0) or
       (Report[7 + Index * 4] <> 0) then
      Unused := False;
  Check(Unused, 'KLC unused chunks are FFh 0 0 0');
  BuildMsiRgbReport(SteelSeriesMsiAlc, 1, 2, 3, Report);
  CheckNumber(Report[2], $06, 'MSI ALC mode');
  for Index := 0 to 3 do
  begin
    CheckNumber(Report[4 + Index * 4], Index, 'ALC zone index');
    CheckNumber(Report[5 + Index * 4], 1, 'ALC red');
    CheckNumber(Report[7 + Index * 4], 3, 'ALC blue');
  end;
  CheckNumber(Report[4 + 4 * 4], $FF, 'ALC chunk 4 unused');
  Check(StrComp(MsiRgbLightName(SteelSeriesMsiKlc), 'steelseries::kbd_backlight') = 0, 'KLC light name');
  Check(StrComp(MsiRgbLightName(SteelSeriesMsiAlc), 'steelseries::lightbar') = 0, 'ALC light name');
  { led_mc_calc_color_components: DIV_ROUND_CLOSEST(b * i, max). }
  CheckNumber(MsiRgbComponent(128, 255, 255), 128, 'component at full intensity');
  CheckNumber(MsiRgbComponent(128, 100, 255), 50, 'component 128*100/255 rounded');
  CheckNumber(MsiRgbComponent(255, 255, 255), 255, 'component full');
  Check(MsiRgbDmiMatches('Micro-Star International Co., Ltd.', 'Raider A18 HX A9WJG', 'MS-182L'), 'DMI match');
  Check(not MsiRgbDmiMatches('Micro-Star International Co., Ltd.', 'Raider GE76 12UE', 'MS-17K4'),
    'the GE76 is not in Linux''s table');
  Check(MsiRgbDmiMatches('Micro-Star International Co., Ltd.', 'Raider A18 HX A9WJG-001', 'MS-182L REV:1.0'),
    'DMI_MATCH is a substring match');
  Check(IsMsiRgbProduct($1122) and IsMsiRgbProduct($1161) and not IsMsiRgbProduct($12B6), 'MSI products');
end;

procedure CheckRequest(constref Model: TArctisModel; Index: Integer; First, Second: Byte; const What: string);
begin
  CheckNumber(Model.Requests[Index].Length, 2, What + ' length');
  CheckNumber(Model.Requests[Index].Data[0], First, What + ' byte 0');
  CheckNumber(Model.Requests[Index].Data[1], Second, What + ' byte 1');
end;

procedure Feed(Parser: TArctisParser; const Bytes: array of Byte; var Status: TArctisStatus);
begin
  ParseArctisStatus(Parser, @Bytes[0], Length(Bytes), Status);
end;

procedure TestArctis;
var
  Model: TArctisModel;
  Status: TArctisStatus;
  Raw: TRawReportRequest;
begin
  Check(FindArctisModel(SteelSeriesArctis1X, Model), 'Arctis 1 X known');
  CheckNumber(Model.SyncInterface, 3, 'Arctis 1 sync interface');
  CheckNumber(Model.AsyncInterface, 0, 'Arctis 1 async interface');
  CheckNumber(Model.RequestCount, 1, 'Arctis 1 requests');
  CheckRequest(Model, 0, $06, $12, 'Arctis 1 request');
  StartArctisStatus(Status);
  CheckNumber(Status.Capacity, 100, 'start capacity');
  Check(not Status.Connected and not Status.Charging, 'start state');
  Feed(Model.Parser, [$06, $12, $00, 77, 0, 0, 0], Status);
  CheckNumber(Status.Capacity, 100, 'Arctis 1 short report ignored');
  Feed(Model.Parser, [$06, $12, $00, 77, 0, 0, 0, 0], Status);
  Check(Status.Connected, 'Arctis 1 connected (byte 2 not 01h)');
  CheckNumber(Status.Capacity, 77, 'Arctis 1 capacity');
  Feed(Model.Parser, [$06, $12, $01, 50, 0, 0, 0, 0], Status);
  Check(not Status.Connected, 'Arctis 1 disconnected');

  Check(FindArctisModel(SteelSeriesArctis72018, Model), 'Arctis 7 2018 known');
  CheckNumber(Model.SyncInterface, 5, 'Arctis 7 sync interface');
  CheckNumber(Model.RequestCount, 2, 'Arctis 7 requests');
  CheckRequest(Model, 0, $06, $14, 'Arctis 7 connection request');
  CheckRequest(Model, 1, $06, $18, 'Arctis 7 battery request');
  StartArctisStatus(Status);
  Feed(Model.Parser, [$06, $18, 40], Status);
  CheckNumber(Status.Capacity, 100, 'Arctis 7 battery ignored while not connected');
  Feed(Model.Parser, [$06, $14, $03], Status);
  Check(Status.Connected, 'Arctis 7 connected');
  Feed(Model.Parser, [$06, $18, 140], Status);
  CheckNumber(Status.Capacity, 100, 'Arctis 7 capped at 100');
  Feed(Model.Parser, [$06, $18, 42], Status);
  CheckNumber(Status.Capacity, 42, 'Arctis 7 capacity');

  Check(FindArctisModel(SteelSeriesArctis9, Model), 'Arctis 9 known');
  CheckNumber(Model.SyncInterface, 0, 'Arctis 9 sync interface');
  CheckRequest(Model, 0, $00, $20, 'Arctis 9 request');
  StartArctisStatus(Status);
  Feed(Model.Parser, [$AA, $01, 0, $7F, $01], Status);
  Check(Status.Connected and Status.Charging, 'Arctis 9 connected and charging');
  { (7Fh - 64h) * 100 / (9Ah - 64h) = 27 * 100 / 54 = 50. }
  CheckNumber(Status.Capacity, 50, 'Arctis 9 capacity mapped');
  Feed(Model.Parser, [$55, 0, 0, 0, 0], Status);
  Check(not Status.Connected and not Status.Charging, 'Arctis 9 off');

  Check(FindArctisModel(SteelSeriesArctisNova7, Model), 'Nova 7 known');
  CheckNumber(Model.SyncInterface, 3, 'Nova 7 sync');
  CheckNumber(Model.AsyncInterface, 5, 'Nova 7 async');
  CheckRequest(Model, 0, $00, $B0, 'Nova request');
  Check(Model.Parser = ArctisParseNova7, 'Nova 7 parser');
  StartArctisStatus(Status);
  Feed(Model.Parser, [$B0, $03, 3, $01], Status);
  Check(Status.Connected and Status.Charging, 'Nova 7 b0');
  CheckNumber(Status.Capacity, 75, 'Nova 7 capacity 3 of 4');
  Feed(Model.Parser, [$B7, 4], Status);
  CheckNumber(Status.Capacity, 100, 'Nova 7 b7');
  Feed(Model.Parser, [$B9, $02], Status);
  Check(not Status.Connected, 'Nova 7 b9');
  Feed(Model.Parser, [$BB, $00], Status);
  Check(not Status.Charging, 'Nova 7 bb');
  Check(FindArctisModel(SteelSeriesArctisNova5X, Model) and (Model.Parser = ArctisParseNova), 'Nova 5 X parser');
  StartArctisStatus(Status);
  Feed(Model.Parser, [$B0, $03, 64, $00], Status);
  CheckNumber(Status.Capacity, 64, 'Nova capacity as sent');
  Check(FindArctisModel(SteelSeriesArctisNova7Gen2, Model) and (Model.Parser = ArctisParseNova), 'Nova 7 Gen 2');
  Check(FindArctisModel(SteelSeriesArctisNova7Wow, Model) and (Model.Parser = ArctisParseNova7), 'Nova 7 WoW');
  Check(not FindArctisModel(SteelSeriesMsiKlc, Model), 'KLC is no headset');

  CheckNumber(ArctisCapacityLevel(50), 3, 'level normal');
  CheckNumber(ArctisCapacityLevel(20), 2, 'level low');
  CheckNumber(ArctisCapacityLevel(19), 1, 'level critical');
  Status.Connected := False;
  CheckNumber(ArctisSupplyStatus(Status), 0, 'status unknown');
  Status.Connected := True;
  Status.Charging := True;
  Status.Capacity := 100;
  CheckNumber(ArctisSupplyStatus(Status), 4, 'status full');
  Status.Capacity := 99;
  CheckNumber(ArctisSupplyStatus(Status), 1, 'status charging');
  Status.Charging := False;
  CheckNumber(ArctisSupplyStatus(Status), 2, 'status discharging');
  Check(StrComp(ArctisModelName('SteelSeries SteelSeries Arctis Nova 7'), 'Arctis Nova 7') = 0, 'model name');

  { usbhid_set_raw_report: report 0 not sent. }
  Raw := RawOutputReportRequest($00, 2);
  CheckNumber(Raw.Value, $0200, 'raw request value, report 0');
  CheckNumber(Raw.Skip, 1, 'report 0 skipped');
  CheckNumber(Raw.Length, 1, 'report 0 length');
  Raw := RawOutputReportRequest($06, 2);
  CheckNumber(Raw.Value, $0206, 'raw request value, report 6');
  CheckNumber(Raw.Skip, 0, 'report 6 sent');
  CheckNumber(Raw.Length, 2, 'report 6 length');
end;

procedure TestWheel;
var
  Original: array[0..119] of Byte;
  Report: TSrws1OutputReport;
  State: Word;
  Name: array[0..63] of Char;
begin
  FillChar(Original, SizeOf(Original), 0);
  Original[11] := $02;
  Original[13] := $C8;
  Original[29] := $BB;
  Original[40] := $C5;
  Check(Srws1DescriptorNeedsFixup(@Original[0], 115), 'SRW-S1 descriptor fixed');
  Check(not Srws1DescriptorNeedsFixup(@Original[0], 114), 'too short: not fixed');
  Original[40] := $C0;
  Check(not Srws1DescriptorNeedsFixup(@Original[0], 120), 'another descriptor: not fixed');
  CheckNumber(Srws1FixedDescriptorLength, 139, 'fixed descriptor length');
  CheckNumber(Srws1FixedDescriptor[3], $08, 'fixed descriptor: multi-axis');
  CheckNumber(Srws1FixedDescriptor[Srws1FixedDescriptorLength - 1], $C0, 'fixed descriptor ends');
  State := 0;
  Check(SetSrws1Light(State, 0, True), 'light 1 on sends');
  Check(not SetSrws1Light(State, 0, True), 'light 1 on again sends nothing');
  Check(SetSrws1Light(State, 9, True), 'light 10 on');
  CheckNumber(State, $0201, 'state');
  BuildSrws1LightsReport(State, Report);
  CheckNumber(Report[0], $40, 'lights report byte 0');
  CheckNumber(Report[1], $01, 'lights low byte');
  CheckNumber(Report[2], $02, 'lights high byte');
  CheckNumber(Report[15], 0, 'lights report byte 15');
  Check(not Srws1LightIsOn(State, Srws1LightCount), 'all off');
  Check(SetSrws1Light(State, Srws1LightCount, True), 'all on');
  CheckNumber(State, $FFFF, 'all on state');
  Check(Srws1LightIsOn(State, Srws1LightCount) and Srws1LightIsOn(State, 14), 'all on read');
  Check(SetSrws1Light(State, Srws1LightCount, False), 'all off');
  CheckNumber(State, 0, 'all off state');
  Srws1LightName('ABC123', Srws1LightCount, @Name[0], SizeOf(Name));
  Check(StrComp(@Name[0], 'SRWS1::ABC123::RPMALL') = 0, 'all light name');
  Srws1LightName('', 14, @Name[0], SizeOf(Name));
  Check(StrComp(@Name[0], 'SRWS1::::RPM15') = 0, 'light 15 name');
end;

procedure TestSteelSeries;
begin
  TestMsiRgb;
  TestArctis;
  TestWheel;
end;

end.
