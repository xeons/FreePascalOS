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
  The bytes SteelSeries devices take and send, as Linux 7.3.7's
  drivers/hid/hid-steelseries.c (the MSI laptops' RGB keyboard and light
  bar controllers) and hid-steelseries-arctis.c (the Arctis headsets'
  battery) have them; the driver is Drivers.UsbSteelSeries.

  MSI RGB (STEELSERIES_MSI_RGB, 1038:1122 the keyboard, 1038:1161 the
  light bar): one 524-byte vendor report sent as a class SET_REPORT to
  interface 0 with wValue 0300h (feature report, id 0) whose byte 0 is
  the opcode 0Ch, byte 2 the mode (66h the keyboard, 06h the light bar),
  then 4-byte chunks (index, red, green, blue) for each key or zone,
  every unused chunk's index FFh. Only on the machine Linux's DMI table
  names (Micro-Star International Co., Ltd., Raider A18 HX A9WJG,
  board MS-182L).

  Arctis (hid-steelseries-arctis.c): each model's status request (an
  output report), its answer's decoding into connected, capacity and
  charging, and the polling: every 3000 ms for a model with no
  interface of its own for status events, once (100 ms after the start,
  and again when the headset connects) for one with such an interface.

  Plain Pascal (host tested by make usb-descriptor-test).
}
unit Drivers.SteelSeriesReports;

{$mode objfpc}
{$pointermath on}

interface

const
  SteelSeriesVendorId = $1038;

  { hid-ids.h. }
  SteelSeriesSrws1 = $1410;
  SteelSeriesArctis1X = $12B6;
  SteelSeriesArctis72018 = $12AD;
  SteelSeriesArctis9 = $12C2;
  SteelSeriesArctisNova5X = $2253;
  SteelSeriesArctisNova7 = $2202;
  SteelSeriesArctisNova7X = $2206;
  SteelSeriesArctisNova7X2 = $22A4;
  SteelSeriesArctisNova7Diablo = $223A;
  SteelSeriesArctisNova7Wow = $227A;
  SteelSeriesArctisNova72026 = $22A1;
  SteelSeriesArctisNova7P2026 = $22A7;
  SteelSeriesArctisNova7X2026 = $22A5;
  SteelSeriesArctisNova7Diablo2026 = $22A9;
  SteelSeriesArctisNova7Gen2 = $227E;
  SteelSeriesArctisNova7XGen2 = $2258;
  SteelSeriesArctisNova7XGen22 = $229E;
  SteelSeriesArctisNova7XGen23 = $22AD;
  SteelSeriesMsiKlc = $1122;
  SteelSeriesMsiAlc = $1161;

  { STEELSERIES_MSI_RGB_*. }
  MsiRgbValue = $0300;
  MsiRgbReportLength = 524;
  MsiRgbOpcode = $0C;
  MsiRgbKeyboardMode = $66;
  MsiRgbLightBarMode = $06;
  { The light's maximum (led_cdev->max_brightness) and its parts'
    starting intensities. }
  MsiRgbMaxBrightness = 255;

  { STEELSERIES_HEADSET_STATUS_TIMEOUT_MS, and the first request's
    delay (schedule_delayed_work(..., 100) in the probe). }
  ArctisStatusPollMilliseconds = 3000;
  ArctisFirstStatusMilliseconds = 100;
  ArctisMaximumRequests = 2;
  ArctisMaximumRequestBytes = 2;

type
  TMsiRgbReport = array[0..MsiRgbReportLength - 1] of Byte;

  { steelseries_device_info's parse_status. }
  TArctisParser = (ArctisParseArctis1, ArctisParseArctis72018, ArctisParseArctis9, ArctisParseNova,
    ArctisParseNova7);

  { One output report of a status request (steelseries_send_output_report's
    data: byte 0 is the report number). }
  TArctisRequest = record
    Length: LongInt;
    Data: array[0..ArctisMaximumRequestBytes - 1] of Byte;
  end;

  { steelseries_device_info: the interfaces (AsyncInterface 0: none),
    the requests in order and the parser. }
  TArctisModel = record
    SyncInterface: Byte;
    AsyncInterface: Byte;
    RequestCount: LongInt;
    Requests: array[0..ArctisMaximumRequests - 1] of TArctisRequest;
    Parser: TArctisParser;
  end;

  { What the headset said (headset_connected, battery_capacity,
    battery_charging). }
  TArctisStatus = record
    Connected: Boolean;
    Capacity: Byte;
    Charging: Boolean;
  end;

  { How a SET_REPORT carries an output report (usbhid_set_raw_report):
    the setup packet's wValue and the bytes sent (from byte Skip of the
    report: report number 0 is not sent). }
  TRawReportRequest = record
    Value: Word;
    Skip: LongInt;
    Length: LongInt;
  end;

{ Whether Product is one of the MSI RGB controllers. }
function IsMsiRgbProduct(Product: Word): Boolean;
{ steelseries_msi_rgb_set_blocking's report for the light's parts
  Red, Green and Blue (already scaled: led_mc_calc_color_components). }
procedure BuildMsiRgbReport(Product: Word; Red, Green, Blue: Byte; out Report: TMsiRgbReport);
{ The light's name: steelseries::kbd_backlight or steelseries::lightbar. }
function MsiRgbLightName(Product: Word): PChar;
{ DIV_ROUND_CLOSEST(brightness * intensity, max_brightness). }
function MsiRgbComponent(Brightness, Intensity, MaxBrightness: LongWord): Byte;
{ steelseries_msi_rgb_dmi_table: every field holds its text (DMI_MATCH
  is a substring match). }
function MsiRgbDmiMatches(SystemVendor, ProductName, BoardName: PChar): Boolean;

{ The Arctis model of Product; False if it is none. }
function FindArctisModel(Product: Word; out Model: TArctisModel): Boolean;
{ steelseries_map_capacity. }
function ArctisMapCapacity(Capacity, MinimumIn, MaximumIn: Byte): Byte;
{ battery_capacity_to_level: POWER_SUPPLY_CAPACITY_LEVEL_NORMAL (3),
  _LOW (2) or _CRITICAL (1). }
function ArctisCapacityLevel(Capacity: LongInt): LongInt;
{ parse_status: Status changed as the report Data (Size bytes) says. }
procedure ParseArctisStatus(Parser: TArctisParser; Data: PByte; Size: LongInt; var Status: TArctisStatus);
{ steelseries_battery_get_property's status: unknown (0) while the
  headset is not connected, full (4) if charging at 100, charging (1),
  discharging (2). }
function ArctisSupplyStatus(constref Status: TArctisStatus): LongInt;
{ steelseries_battery_register's start: capacity 100 (no 0% warning
  before the first answer), not charging, not connected. }
procedure StartArctisStatus(out Status: TArctisStatus);
{ The model name of the battery: the device's name with every leading
  "SteelSeries " taken off (a pointer into Name). }
function ArctisModelName(Name: PChar): PChar;

{ usbhid_set_raw_report of an output report of Length bytes whose byte
  0 is ReportNumber. }
function RawOutputReportRequest(ReportNumber: Byte; Length: LongInt): TRawReportRequest;

implementation

uses
  Runtime.Memory;

const
  { steelseries_msi_rgb_set_blocking's keys[] and alc_zones[]. }
  MsiKeys: array[0..101] of Byte = (
    $04, $05, $06, $07, $08, $09, $0A, $0B,
    $0C, $0D, $0E, $0F, $10, $11, $12, $13,
    $14, $15, $16, $17, $18, $19, $1A, $1B,
    $1C, $1D, $1E, $1F, $20, $21, $22, $23,
    $24, $25, $26, $27, $28, $29, $2A, $2B,
    $2C, $2D, $2E, $2F, $30, $31, $33, $34,
    $35, $36, $37, $38, $39, $3A, $3B, $3C,
    $3D, $3E, $3F, $40, $41, $42, $43, $44,
    $45, $46, $47, $49, $4B, $4C, $4E, $4F,
    $50, $51, $52, $53, $54, $55, $56, $57,
    $58, $59, $5A, $5B, $5C, $5D, $5E, $5F,
    $60, $61, $62, $63, $64, $66, $E0, $E1,
    $E2, $E3, $E4, $E5, $E6, $F0);
  MsiZones: array[0..3] of Byte = ($00, $01, $02, $03);

  SteelSeriesPrefix = 'SteelSeries ';

function IsMsiRgbProduct(Product: Word): Boolean;
begin
  Result := (Product = SteelSeriesMsiKlc) or (Product = SteelSeriesMsiAlc);
end;

procedure PutChunk(var Report: TMsiRgbReport; Index: LongInt; Key, Red, Green, Blue: Byte);
begin
  Report[4 + Index * 4] := Key;
  Report[5 + Index * 4] := Red;
  Report[6 + Index * 4] := Green;
  Report[7 + Index * 4] := Blue;
end;

procedure BuildMsiRgbReport(Product: Word; Red, Green, Blue: Byte; out Report: TMsiRgbReport);
var
  Index: LongInt;
begin
  ZeroMemory(@Report, SizeOf(Report));
  Report[0] := MsiRgbOpcode;
  Report[1] := $00;
  Report[3] := $00;
  for Index := 0 to (MsiRgbReportLength - 4) div 4 - 1 do
    Report[4 + Index * 4] := $FF;
  if Product = SteelSeriesMsiKlc then
  begin
    Report[2] := MsiRgbKeyboardMode;
    for Index := 0 to High(MsiKeys) do
      PutChunk(Report, Index, MsiKeys[Index], Red, Green, Blue);
  end
  else
  begin
    Report[2] := MsiRgbLightBarMode;
    for Index := 0 to High(MsiZones) do
      PutChunk(Report, Index, MsiZones[Index], Red, Green, Blue);
  end;
end;

function MsiRgbLightName(Product: Word): PChar;
begin
  if Product = SteelSeriesMsiKlc then
    Result := 'steelseries::kbd_backlight'
  else
    Result := 'steelseries::lightbar';
end;

function MsiRgbComponent(Brightness, Intensity, MaxBrightness: LongWord): Byte;
var
  Value: QWord;
begin
  if MaxBrightness = 0 then
    Exit(0);
  Value := (QWord(Brightness) * Intensity + MaxBrightness div 2) div MaxBrightness;
  if Value > 255 then
    Value := 255;
  Result := Byte(Value);
end;

function Contains(Text, Part: PChar): Boolean;
var
  Start: PChar;
  A: PChar;
  B: PChar;
begin
  if (Text = nil) or (Part = nil) then
    Exit(False);
  Start := Text;
  repeat
    A := Start;
    B := Part;
    while (B^ <> #0) and (A^ = B^) do
    begin
      Inc(A);
      Inc(B);
    end;
    if B^ = #0 then
      Exit(True);
    if Start^ = #0 then
      Break;
    Inc(Start);
  until False;
  Result := False;
end;

function MsiRgbDmiMatches(SystemVendor, ProductName, BoardName: PChar): Boolean;
begin
  Result := Contains(SystemVendor, 'Micro-Star International Co., Ltd.') and
    Contains(ProductName, 'Raider A18 HX A9WJG') and Contains(BoardName, 'MS-182L');
end;

procedure SetRequest(var Model: TArctisModel; Index: LongInt; First, Second: Byte);
begin
  Model.Requests[Index].Length := 2;
  Model.Requests[Index].Data[0] := First;
  Model.Requests[Index].Data[1] := Second;
  if Model.RequestCount < Index + 1 then
    Model.RequestCount := Index + 1;
end;

function FindArctisModel(Product: Word; out Model: TArctisModel): Boolean;
begin
  ZeroMemory(@Model, SizeOf(Model));
  Result := True;
  case Product of
    SteelSeriesArctis1X:
      begin
        { arctis_1_info }
        Model.SyncInterface := 3;
        SetRequest(Model, 0, $06, $12);
        Model.Parser := ArctisParseArctis1;
      end;
    SteelSeriesArctis72018:
      begin
        { arctis_7_2018_info: the connection, then the battery. }
        Model.SyncInterface := 5;
        SetRequest(Model, 0, $06, $14);
        SetRequest(Model, 1, $06, $18);
        Model.Parser := ArctisParseArctis72018;
      end;
    SteelSeriesArctis9:
      begin
        Model.SyncInterface := 0;
        SetRequest(Model, 0, $00, $20);
        Model.Parser := ArctisParseArctis9;
      end;
    SteelSeriesArctisNova7, SteelSeriesArctisNova7X, SteelSeriesArctisNova7X2, SteelSeriesArctisNova7Diablo,
    SteelSeriesArctisNova7Wow:
      begin
        { arctis_nova_7_info }
        Model.SyncInterface := 3;
        Model.AsyncInterface := 5;
        SetRequest(Model, 0, $00, $B0);
        Model.Parser := ArctisParseNova7;
      end;
    SteelSeriesArctisNova5X, SteelSeriesArctisNova72026, SteelSeriesArctisNova7P2026,
    SteelSeriesArctisNova7X2026, SteelSeriesArctisNova7Diablo2026, SteelSeriesArctisNova7Gen2,
    SteelSeriesArctisNova7XGen2, SteelSeriesArctisNova7XGen22, SteelSeriesArctisNova7XGen23:
      begin
        { arctis_nova_info }
        Model.SyncInterface := 3;
        Model.AsyncInterface := 5;
        SetRequest(Model, 0, $00, $B0);
        Model.Parser := ArctisParseNova;
      end;
  else
    Result := False;
  end;
end;

function ArctisMapCapacity(Capacity, MinimumIn, MaximumIn: Byte): Byte;
begin
  if Capacity >= MaximumIn then
    Exit(100);
  if Capacity <= MinimumIn then
    Exit(0);
  Result := Byte((LongInt(Capacity) - MinimumIn) * 100 div (LongInt(MaximumIn) - MinimumIn));
end;

function ArctisCapacityLevel(Capacity: LongInt): LongInt;
begin
  if Capacity >= 50 then
    Exit(3);
  if Capacity >= 20 then
    Exit(2);
  Result := 1;
end;

procedure ParseArctis1(Data: PByte; Size: LongInt; var Status: TArctisStatus);
begin
  { Only the battery status report echoes the request header. }
  if (Size < 8) or (Data[0] <> $06) or (Data[1] <> $12) then
    Exit;
  Status.Connected := Data[2] <> $01;
  Status.Capacity := Data[3];
end;

procedure ParseArctis72018(Data: PByte; Size: LongInt; var Status: TArctisStatus);
begin
  if (Size < 3) or (Data[0] <> $06) then
    Exit;
  case Data[1] of
    $14:
      { 03h: the headset is connected to the transmitter. }
      Status.Connected := Data[2] = $03;
    $18:
      if Status.Connected then
        { It sometimes says more than 100. }
        Status.Capacity := ArctisMapCapacity(Data[2], 0, 100);
  end;
end;

procedure ParseArctis9(Data: PByte; Size: LongInt; var Status: TArctisStatus);
begin
  if Size < 5 then
    Exit;
  if (Data[0] = $AA) and (Data[1] = $01) then
  begin
    Status.Connected := True;
    Status.Charging := Data[4] = $01;
    Status.Capacity := ArctisMapCapacity(Data[3], $64, $9A);
  end
  else
  begin
    { Off: 55h (no status) or 03h (a stale one). }
    Status.Connected := False;
    Status.Charging := False;
  end;
end;

procedure ParseNova(Data: PByte; Size: LongInt; Scaled: Boolean; var Status: TArctisStatus);
begin
  if Size < 2 then
    Exit;
  case Data[0] of
    $B0:
      begin
        if Size < 4 then
          Exit;
        Status.Connected := Data[1] = $03;
        if Scaled then
          Status.Capacity := ArctisMapCapacity(Data[2], 0, 4)
        else
          Status.Capacity := Data[2];
        Status.Charging := Data[3] = $01;
      end;
    $B7:
      if Scaled then
        Status.Capacity := ArctisMapCapacity(Data[1], 0, 4)
      else
        Status.Capacity := Data[1];
    $B9:
      Status.Connected := Data[1] = $03;
    $BB:
      Status.Charging := Data[1] = $01;
  end;
end;

procedure ParseArctisStatus(Parser: TArctisParser; Data: PByte; Size: LongInt; var Status: TArctisStatus);
begin
  if Data = nil then
    Exit;
  case Parser of
    ArctisParseArctis1: ParseArctis1(Data, Size, Status);
    ArctisParseArctis72018: ParseArctis72018(Data, Size, Status);
    ArctisParseArctis9: ParseArctis9(Data, Size, Status);
    ArctisParseNova: ParseNova(Data, Size, False, Status);
    ArctisParseNova7: ParseNova(Data, Size, True, Status);
  end;
end;

function ArctisSupplyStatus(constref Status: TArctisStatus): LongInt;
begin
  if not Status.Connected then
    Exit(0);
  if Status.Charging then
  begin
    if Status.Capacity >= 100 then
      Exit(4);
    Exit(1);
  end;
  Result := 2;
end;

procedure StartArctisStatus(out Status: TArctisStatus);
begin
  Status.Capacity := 100;
  Status.Charging := False;
  Status.Connected := False;
end;

function ArctisModelName(Name: PChar): PChar;
var
  Index: LongInt;
  Matches: Boolean;
begin
  Result := Name;
  if Result = nil then
    Exit;
  repeat
    Matches := True;
    for Index := 0 to Length(SteelSeriesPrefix) - 1 do
      if Result[Index] <> SteelSeriesPrefix[Index + 1] then
      begin
        Matches := False;
        Break;
      end;
    if Matches then
      Inc(Result, Length(SteelSeriesPrefix));
  until not Matches;
end;

function RawOutputReportRequest(ReportNumber: Byte; Length: LongInt): TRawReportRequest;
begin
  { HID_OUTPUT_REPORT is 1: (rtype + 1) << 8. }
  Result.Value := (2 shl 8) or ReportNumber;
  if ReportNumber = 0 then
  begin
    Result.Skip := 1;
    Result.Length := Length - 1;
  end
  else
  begin
    Result.Skip := 0;
    Result.Length := Length;
  end;
end;

end.
