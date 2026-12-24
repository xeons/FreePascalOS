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
  Host test of the user-mode USB drivers (make usb-driver-replay-test):

    - the grant's control and transfer policy (Relay.UsbPolicy): what
      a driver may ask of its interface, its endpoints and the device;
    - the packages' manifests (userland/lib/drivers/*/driver.toml) read
      into the driver index's entries, and broken ones refused;
    - qmk-backlight against modelled QMK keyboards: VIA's version, the
      lighting channel found (RGB matrix, LED matrix or backlight), the
      light published, levels set and read, a keyboard without VIA or
      without lights, an answer that never comes, unplugged with a
      command in flight;
    - gamepad-vendor against modelled Xbox 360, Xbox One and DualSense
      pads: the states it publishes are, field for field, what the
      kernel's build reads from the same reports (the protocol units
      both use), rumble and lights sent as the kernel sends them (OUT
      endpoint, SET_REPORT without one), the setup messages, refused
      interfaces, unplugged;
    - usbtest against a modelled QEMU keyboard: the descriptor read,
      SET_CONFIGURATION refused by the policy, reads completed with the
      report's time, cancelled, and failed by an unplug;
    - streams (U2): the policy of a grant's function (claimed
      interfaces, SET_INTERFACE, isochronous packets in the stream
      pool), the capture's folded hex, and usbisotest against a
      modelled QEMU USB audio device: setting 1 selected, a setting it
      has not refused, isochronous OUT transfers through the stream
      pool with per-packet results and frame numbers, one cancelled,
      setting 0 at the end, unplugged in flight;
    - usb-serial on modelled FTDI, CP210x, CH34x and CDC ACM adapters
      and its rates against Linux's (UsbSerialTests);
    - usb-printer on a modelled IPP over USB printer and a legacy one
      (UsbPrinterTests); goodix-fingerprint on a modelled Goodix reader
      (GoodixTests); usb-ccid on modelled CCID readers and cards
      (CcidTests); the driver service's raw USB access rules
      (UsbAccessRulesTests);
    - replay: each driver run again on the bus capture
      (tools/UsbDriverReplayTest/captures/*.txt) recorded from its
      model, every transfer it submits checked against the recording.
      --record writes the captures anew.

  Prints every failed check; exit status 1 if there was one.
}
program UsbDriverReplayTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  TestChecks,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Driver.UsbReplay,
  Driver.Manifest,
  Relay.UsbPolicy,
  Drivers.QmkVia,
  Drivers.GamepadMessages,
  Drivers.GamepadProtocols,
  GamepadReportSamples,
  QmkBacklight.Driver,
  GamepadVendor.Driver,
  UsbTest.Driver,
  UsbIsoTest.Driver,
  UsbDriverHarness,
  UsbDriverModels,
  UsbSerialTests,
  UsbPrinterTests,
  GoodixTests,
  CcidTests,
  UsbAccessRulesTests;

const
  CaptureFolder = 'tools/UsbDriverReplayTest/captures/';
  PackageFolder = 'userland/lib/drivers/';

var
  Recording: Boolean;

function Hex(const Values: array of Byte): string;
begin
  Result := Driver.UsbReplay.BytesToHex(MakeBytes(Values));
end;

procedure CheckNumber(Actual, Expected: Int64; const Name: string);
begin
  Check(Actual = Expected, Format('%s (%d, not %d)', [Name, Actual, Expected]));
end;

procedure CheckText(const Actual, Expected, Name: string);
begin
  Check(Actual = Expected, Name + ' ("' + Actual + '", not "' + Expected + '")');
end;

{ --- the grant's policy ---------------------------------------------------- }

procedure TestPolicy;
var
  Grant: TAbiGrantUsbDescription;
begin
  Grant := UsbInterface($0627, $0001, 1, 3, 1, 1, [Endpoint($81, 3, 8), Endpoint($02, 3, 8)]);
  Check(CheckUsbControl(Grant, EncodeUsbSetup($80, $06, $0100, 0, 18), 18) = ErrorNone,
    'policy: the device descriptor may be read');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($80, $08, 0, 0, 1), 1) = ErrorNone,
    'policy: GET_CONFIGURATION may be read');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($00, $09, 1, 0, 0), 0) = ErrorAccessDenied,
    'policy: SET_CONFIGURATION is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($00, $05, 9, 0, 0), 0) = ErrorAccessDenied,
    'policy: SET_ADDRESS is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($00, $03, 1, 0, 0), 0) = ErrorAccessDenied,
    'policy: SET_FEATURE on the device is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($01, $0B, 1, 1, 0), 0) = ErrorAccessDenied,
    'policy: SET_INTERFACE is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($40, $01, 0, 0, 0), 0) = ErrorAccessDenied,
    'policy: a vendor request to the device is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($23, $03, 4, 1, 0), 0) = ErrorAccessDenied,
    'policy: a request to a port ("other") is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($21, $09, $0200, 1, 1), 1) = ErrorNone,
    'policy: SET_REPORT to its interface');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($21, $09, $0200, 0, 1), 1) = ErrorAccessDenied,
    'policy: SET_REPORT to another interface is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($41, $01, 0, 1, 2), 2) = ErrorNone,
    'policy: a vendor request to its interface');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($81, $06, $2200, 1, 63), 63) = ErrorNone,
    'policy: its report descriptor may be read');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($82, $00, 0, $81, 2), 2) = ErrorNone,
    'policy: GET_STATUS of its endpoint');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($82, $00, 0, $83, 2), 2) = ErrorAccessDenied,
    'policy: GET_STATUS of an endpoint not granted is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($02, $01, 0, $81, 0), 0) = ErrorAccessDenied,
    'policy: CLEAR_FEATURE on an endpoint is refused (DriverUsbClearHalt clears halts)');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($80, $06, $0100, 0, 18), 64) = ErrorInvalidArgument,
    'policy: a buffer that is not wLength is refused');
  Check(CheckUsbControl(Grant, EncodeUsbSetup($C1, $01, 0, 1, 8192), 8192) = ErrorInvalidArgument,
    'policy: more than a pool page is refused');
  Check(CheckUsbTransfer(Grant, DriverUsbInterruptIn, $81, 8) = ErrorNone, 'policy: interrupt IN on its endpoint');
  Check(CheckUsbTransfer(Grant, DriverUsbInterruptOut, $02, 8) = ErrorNone, 'policy: interrupt OUT on its endpoint');
  Check(CheckUsbTransfer(Grant, DriverUsbInterruptOut, $81, 8) = ErrorInvalidArgument,
    'policy: OUT on an IN endpoint is refused');
  Check(CheckUsbTransfer(Grant, DriverUsbBulkIn, $81, 8) = ErrorInvalidArgument,
    'policy: bulk on an interrupt endpoint is refused');
  Check(CheckUsbTransfer(Grant, DriverUsbInterruptIn, $85, 8) = ErrorAccessDenied,
    'policy: an endpoint of another interface is refused');
  Check(CheckUsbTransfer(Grant, DriverUsbInterruptIn, $81, 5000) = ErrorInvalidArgument,
    'policy: an oversized transfer is refused');
end;

procedure TestStreamPolicy;
var
  Grant: TAbiGrantUsbDescription;
  Granted: TUsbGrantedInterfaces;
  Folded: TBytes;
  Index: LongInt;
begin
  Grant := UsbInterface($1209, $0001, 0, $0E, 1, 0, [Endpoint($83, 3, 16)]);
  Granted := Default(TUsbGrantedInterfaces);
  Granted.Count := 2;
  Granted.Numbers[0] := 0;
  Granted.SettingCounts[0] := 1;
  Granted.Numbers[1] := 1;
  Granted.SettingCounts[1] := 4;
  Granted.Endpoints := GrantedEndpointBit($83) or GrantedEndpointBit($81);
  Check(CheckUsbControlOfFunction(Grant, Granted, EncodeUsbSetup($21, $01, $0100, 1, 26), 26) = ErrorNone,
    'stream policy: the probe to the claimed streaming interface');
  Check(CheckUsbControlOfFunction(Grant, Granted, EncodeUsbSetup($A1, $81, $0100, 1, 26), 26) = ErrorNone,
    'stream policy: GET_CUR of the probe');
  Check(CheckUsbControlOfFunction(Grant, Granted, EncodeUsbSetup($21, $01, $0100, 2, 26), 26) = ErrorAccessDenied,
    'stream policy: an interface not claimed is refused');
  Check(CheckUsbControlOfFunction(Grant, Granted, EncodeUsbSetup($01, $0B, 1, 1, 0), 0) = ErrorAccessDenied,
    'stream policy: SET_INTERFACE as a control transfer is refused (DriverUsbSetInterface does it)');
  Check(CheckUsbControlOfFunction(Grant, Granted, EncodeUsbSetup($82, $00, 0, $81, 2), 2) = ErrorNone,
    'stream policy: GET_STATUS of an endpoint of a claimed interface''s setting');
  Check(CheckUsbControlOfFunction(Grant, Granted, EncodeUsbSetup($82, $00, 0, $82, 2), 2) = ErrorAccessDenied,
    'stream policy: of an endpoint of none is refused');
  Check(CheckUsbSetInterface(Granted, 1, 3) = ErrorNone, 'stream policy: setting 3 of the streaming interface');
  Check(CheckUsbSetInterface(Granted, 1, 4) = ErrorInvalidArgument, 'stream policy: a setting it has not');
  Check(CheckUsbSetInterface(Granted, 2, 0) = ErrorAccessDenied, 'stream policy: an interface not granted');
  CheckNumber(UsbIntervalBytes($1400), 3 * 1024, 'stream policy: a high-bandwidth endpoint''s bytes an interval');
  Check(CheckUsbIsochronousPacket(4096, 1024, 65536, 1024, True) = ErrorNone, 'stream policy: an IN packet');
  Check(CheckUsbIsochronousPacket(4000, 1024, 65536, 1024, True) = ErrorInvalidArgument,
    'stream policy: an IN packet across a page is refused');
  Check(CheckUsbIsochronousPacket(4000, 1024, 65536, 1024, False) = ErrorNone,
    'stream policy: an OUT packet may cross a page');
  Check(CheckUsbIsochronousPacket(0, 1025, 65536, 1024, True) = ErrorInvalidArgument,
    'stream policy: more than the endpoint moves an interval is refused');
  Check(CheckUsbIsochronousPacket(65000, 1024, 65536, 1024, False) = ErrorInvalidArgument,
    'stream policy: past the pool is refused');
  CheckText(CompactHex(MakeBytes([1, 2, $80, 0, $80, 0, $80, 0, $80, 0, 3])), '0102(8000*4)03',
    'capture: runs folded');
  SetLength(Folded, 1000);
  for Index := 0 to High(Folded) do
    Folded[Index] := Byte(Index div 7);
  Check(BytesToHex(ExpandHex(CompactHex(Folded))) = BytesToHex(Folded), 'capture: folded hex reads back');
end;

{ --- manifests -------------------------------------------------------------- }

function LoadPackage(const Name: string; out Entry: TAbiDriverServiceDriver): Boolean;
var
  Manifest: TDriverManifest;
begin
  Entry := Default(TAbiDriverServiceDriver);
  try
    Manifest := LoadDriverManifest(PackageFolder + Name + '/driver.toml');
    Entry := ManifestToServiceEntry(Manifest);
    Result := (Manifest.Name = Name) and (StrPas(@Entry.Name[0]) = Name);
  except
    on Problem: Exception do
    begin
      WriteLn('  ', Name, ': ', Problem.Message);
      Result := False;
    end;
  end;
end;

function ManifestRefused(const Text: string): Boolean;
var
  Manifest: TDriverManifest;
begin
  Result := False;
  try
    Manifest := ParseDriverManifest(Text);
    ManifestToServiceEntry(Manifest);
  except
    on EManifest do
      Result := True;
  end;
end;

procedure TestManifests;
var
  Entry: TAbiDriverServiceDriver;
  Manifest: TDriverManifest;
  Index: LongInt;
  AllSony: Boolean;
begin
  Check(LoadPackage('qmk-backlight', Entry), 'manifest: qmk-backlight reads');
  Check((Entry.Flags and (DriverIndexDualMode or DriverIndexUserMode)) = (DriverIndexDualMode or DriverIndexUserMode),
    'manifest: qmk-backlight is dual mode, user first');
  Check((Entry.MatchCount = 1) and (Entry.Matches[0].Vendor = $32AC) and (Entry.Matches[0].InterfaceClass = 3),
    'manifest: qmk-backlight matches Framework''s HID interfaces');
  Check(Entry.Publishes[0] = DriverClassKeyboardLight, 'manifest: qmk-backlight publishes a keyboard light');
  Check(Entry.MemoryLimit = 16 * 1024 * 1024, 'manifest: memory-limit 16M');
  Check(LoadPackage('gamepad-vendor', Entry), 'manifest: gamepad-vendor reads');
  Check((Entry.Flags and DriverIndexDualMode) <> 0, 'manifest: gamepad-vendor is dual mode');
  Check(Entry.MatchCount = 8, 'manifest: gamepad-vendor has 2 Xbox and 6 Sony matches');
  Check((Entry.Matches[0].Vendor = $045E) and (Entry.Matches[0].InterfaceClass = $FF) and
    (Entry.Matches[0].InterfaceSubclass = $5D) and (Entry.Matches[0].Product = DriverMatchAny),
    'manifest: the Xbox 360 match (vendor and class)');
  AllSony := True;
  for Index := 2 to 7 do
    AllSony := AllSony and (Entry.Matches[Index].Vendor = $054C) and (Entry.Matches[Index].Product <> DriverMatchAny);
  Check(AllSony, 'manifest: Sony''s products by id');
  Check(Entry.Publishes[0] = DriverClassGamepad, 'manifest: gamepad-vendor publishes a game controller');
  Check(LoadPackage('usbtest', Entry), 'manifest: usbtest reads');
  Check((Entry.Flags and DriverIndexTest) <> 0, 'manifest: usbtest is a test driver');
  Check((Entry.Flags and DriverIndexDualMode) = 0, 'manifest: usbtest is user mode only');
  Check((Entry.MatchCount = 1) and (Entry.Matches[0].Product = $0001) and (Entry.Matches[0].InterfaceProtocol = 1),
    'manifest: usbtest matches QEMU''s keyboard interface');
  Check(LoadPackage('relaytest', Entry) and (Entry.MatchCount = 0), 'manifest: relaytest has no matches');
  Check(LoadPackage('usb-video', Entry), 'manifest: usb-video reads');
  Check((Entry.Flags and (DriverIndexDualMode or DriverIndexUserMode)) = (DriverIndexDualMode or DriverIndexUserMode),
    'manifest: usb-video is dual mode, user first');
  Check((Entry.MatchCount = 1) and (Entry.Matches[0].InterfaceClass = $0E) and
    (Entry.Matches[0].InterfaceSubclass = 1) and (Entry.Matches[0].InterfaceProtocol = DriverMatchAny),
    'manifest: usb-video matches video control interfaces');
  Check(Entry.Publishes[0] = DriverClassCamera, 'manifest: usb-video publishes a camera');
  Check(LoadPackage('usb-serial', Entry) and (Entry.Publishes[0] = DriverClassSerial) and
    ((Entry.Flags and DriverIndexUserMode) <> 0) and (Entry.MatchCount = 1 + 1 + 7 + 6 + 1) and
    (Entry.Matches[0].InterfaceClass = 2) and (Entry.Matches[0].InterfaceSubclass = 2) and
    (Entry.Matches[1].Vendor = $0403) and (Entry.Matches[1].InterfaceClass = $FF) and
    (Entry.Matches[15].Vendor = $067B) and (Entry.Matches[15].InterfaceClass = $FF),
    'manifest: usb-serial matches CDC ACM, FTDI, CP210x, CH34x and PL2303, publishes a serial port');
  Check(LoadPackage('usb-printer', Entry) and (Entry.Publishes[0] = DriverClassService) and
    ((Entry.Flags and DriverIndexUserMode) <> 0) and (Entry.MatchCount = 1) and (Entry.Matches[0].InterfaceClass = 7) and
    (Entry.Matches[0].InterfaceSubclass = 1) and (Entry.Matches[0].InterfaceProtocol = DriverMatchAny),
    'manifest: usb-printer matches printer interfaces, a class service');
  Check(LoadDriverManifest(PackageFolder + 'usb-printer/driver.toml').ServicePort = 'print',
    'manifest: usb-printer''s service is the print service''s port');
  Check(LoadPackage('goodix-fingerprint', Entry) and (Entry.Publishes[0] = DriverClassService) and
    ((Entry.Flags and DriverIndexUserMode) <> 0) and (Entry.MatchCount = 1) and (Entry.Matches[0].Vendor = $27C6) and
    (Entry.Matches[0].InterfaceClass = $FF), 'manifest: goodix-fingerprint matches Goodix''s vendor interfaces');
  Check(LoadDriverManifest(PackageFolder + 'goodix-fingerprint/driver.toml').ServicePort = 'fingerprint',
    'manifest: goodix-fingerprint''s service is the fingerprint service''s port');
  Check(LoadPackage('usb-ccid', Entry) and (Entry.Publishes[0] = DriverClassService) and (Entry.MatchCount = 1) and
    (Entry.Matches[0].InterfaceClass = $0B) and (LoadDriverManifest(PackageFolder +
    'usb-ccid/driver.toml').ServicePort = 'smartcard'), 'manifest: usb-ccid matches CCID interfaces, the smart card '
    + 'service''s port');
  Check(LoadPackage('usbisotest', Entry) and ((Entry.Flags and DriverIndexTest) <> 0) and
    (Entry.Matches[0].Vendor = $46F4) and (Entry.Matches[0].Product = $0002) and
    (Entry.Matches[0].InterfaceClass = 1), 'manifest: usbisotest, a test driver of QEMU''s USB audio device');
  Check(ManifestRefused('version = "1"' + LineEnding + 'mode = ["user"]'), 'manifest: no name is refused');
  Check(ManifestRefused('name = "x"'), 'manifest: no mode is refused');
  Check(ManifestRefused('name = "x"' + LineEnding + 'mode = ["fast"]'), 'manifest: an unknown mode is refused');
  Check(ManifestRefused('name = "x"' + LineEnding + 'mode = ["user"]' + LineEnding + '[[match]]' + LineEnding +
    'id = ["usb:vZZ"]'), 'manifest: a broken id is refused');
  Check(ManifestRefused('name = "this-name-is-far-too-long-for-the-index-entry-of-the-kernel"' + LineEnding +
    'mode = ["user"]'), 'manifest: a name too long is refused');
  Manifest := ParseDriverManifest('# comment' + LineEnding + 'name = "x"   # trailing' + LineEnding +
    'mode = ["kernel", "user"]' + LineEnding + '[[match]]' + LineEnding + 'bus = "usb"' + LineEnding +
    'class = "03/*/01"' + LineEnding + 'property.usb.speed = "high"');
  Entry := ManifestToServiceEntry(Manifest);
  Check((Entry.Flags and DriverIndexUserMode) = 0, 'manifest: kernel first means kernel by default');
  Check((Entry.MatchCount = 1) and (Entry.Matches[0].InterfaceClass = 3) and
    (Entry.Matches[0].InterfaceSubclass = DriverMatchAny) and (Entry.Matches[0].InterfaceProtocol = 1),
    'manifest: a class with a wildcard');
  Check(StrPas(@Entry.Matches[0].PropertyName[0]) = 'usb.speed', 'manifest: a property condition');
end;

{ --- running a driver on a bus ------------------------------------------- }

function StartDriver(Driver: TUsbClassDriver; Bus: TUsbDeviceBus; Completer: TListCompleter;
  ExpectedClass: LongWord): Boolean;
var
  Classes: TClassDeviceList;
begin
  Driver.Clock := @TestClock;
  Driver.Completer := Completer;
  Result := (Driver.AddDevice(Bus, 'usb:1-2', 1, nil) = ErrorNone) and (Driver.StartDevice(Classes) = ErrorNone) and
    (Classes.Count = 1) and (Classes.Classes[0] = ExpectedClass);
  Settle(Driver);
end;

function Ask(Driver: TUsbClassDriver; Requests: TList; Id: QWord; Operation, Code: LongWord; Value: Int64;
  BufferLength: LongWord): TTestRequest;
begin
  Result := TTestRequest.Create(Id, Operation, Code, Value, BufferLength);
  Requests.Add(Result);
  Driver.StartRequest(Result.Request);
  Settle(Driver);
end;

procedure FreeRequests(Requests: TList);
var
  Index: LongInt;
begin
  for Index := 0 to Requests.Count - 1 do
    TTestRequest(Requests[Index]).Free;
  Requests.Free;
end;

procedure SaveCapture(Bus: TRecordingUsbBus; const Name: string);
begin
  if Recording then
  begin
    ForceDirectories(CaptureFolder);
    Bus.Capture.SaveToFile(CaptureFolder + Name + '.txt');
  end;
end;

{ Runs Scenario on a replay of capture Name: every transfer as recorded. }
type
  TScenario = procedure(Bus: TUsbDeviceBus; Model: TModelUsbBus);

procedure Replay(const Name: string; const Description: TAbiGrantUsbDescription; Scenario: TScenario);
var
  Capture: TStringList;
  Bus: TReplayUsbBus;
begin
  if not FileExists(CaptureFolder + Name + '.txt') then
  begin
    Check(False, 'replay: the capture ' + Name + '.txt is there (make it with --record)');
    Exit;
  end;
  Capture := TStringList.Create;
  Capture.LoadFromFile(CaptureFolder + Name + '.txt');
  Bus := TReplayUsbBus.Create(Description, Capture);
  try
    Scenario(Bus, nil);
    if Bus.Mismatches > 0 then
      WriteLn('  ', Name, ': ', Bus.FirstMismatch);
    Check(Bus.Mismatches = 0, 'replay: ' + Name + ' submits what was recorded');
    Check(Bus.Finished, Format('replay: ' + Name + ' played all %d events (at %d)', [Bus.EventCount, Bus.Position]));
  finally
    Bus.Free;
    Capture.Free;
  end;
end;

{ --- qmk-backlight --------------------------------------------------------- }

function QmkDescription: TAbiGrantUsbDescription;
begin
  Result := UsbInterface($32AC, $0012, 1, 3, 0, 0, [Endpoint($83, 3, 32), Endpoint($04, 3, 32)]);
end;

function NewQmkModel(Channel, Brightness: Byte): TQmkModel;
begin
  Result := TQmkModel.Create(QmkDescription);
  Result.Version := 12;
  Result.Channel := Channel;
  Result.Brightness := Brightness;
  Result.InEndpoint := $83;
end;

{ Starts, reads the published light, sets 25 %, reads the level back. }
procedure QmkScenario(Bus: TUsbDeviceBus; Model: TModelUsbBus);
var
  Driver: TQmkBacklightDriver;
  Completer: TListCompleter;
  Requests: TList;
  Completion: TCompletion;
  Event: TAbiDriverClassEvent;
  Live: Boolean;
begin
  Live := Model <> nil;
  Driver := TQmkBacklightDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  try
    Check(StartDriver(Driver, Bus, Completer, DriverClassKeyboardLight), 'qmk: starts as a keyboard light');
    Ask(Driver, Requests, 1, DriverRequestRead, DriverControlClassEvent, 0, SizeOf(TAbiDriverClassEvent));
    Check(Completer.Find(1, Completion) and (Completion.Status = ErrorNone), 'qmk: the light is published');
    Event := EventOf(Completion);
    Check(Event.Kind = DriverClassEventLightPublished, 'qmk: as LightPublished');
    Check(Event.Percent = ViaBrightnessToPercent(200), Format('qmk: at the keyboard''s level (%d%%)', [Event.Percent]));
    Check(StrPas(@Event.Name[0]) = 'QMK keyboard 32AC:0012', 'qmk: named by its ids');
    Check(Driver.Channel = ViaChannelRgbMatrix, 'qmk: the RGB matrix channel');
    Ask(Driver, Requests, 2, DriverRequestControl, DriverControlLightSet, 25, 0);
    Check(Completer.Find(2, Completion) and (Completion.Status = ErrorNone) and (Completion.Value = 25),
      'qmk: a level set completes with it');
    if Live then
      Check(TQmkModel(Model).Brightness = PercentToViaBrightness(25), 'qmk: the keyboard has it');
    Ask(Driver, Requests, 3, DriverRequestControl, DriverControlLightGet, 0, 0);
    Check(Completer.Find(3, Completion) and (Completion.Value = 25), 'qmk: the level read back');
    Ask(Driver, Requests, 4, DriverRequestControl, DriverControlLightSet, 101, 0);
    Check(Completer.Find(4, Completion) and (Completion.Status = ErrorInvalidArgument),
      'qmk: more than 100 % is refused');
    Check(Driver.SetsDone = 1, 'qmk: one set done');
  finally
    FreeRequests(Requests);
    Driver.Free;
    Completer.Free;
  end;
end;

procedure TestQmk;
var
  Model: TQmkModel;
  Recorder: TRecordingUsbBus;
  Driver: TQmkBacklightDriver;
  Completer: TListCompleter;
  Requests: TList;
  Completion: TCompletion;
begin
  Model := NewQmkModel(ViaChannelRgbMatrix, 200);
  Recorder := TRecordingUsbBus.Create(Model);
  Recorder.Comment('qmk-backlight on a modelled QMK keyboard: VIA 12, RGB matrix at 200, set to 25 %');
  QmkScenario(Recorder, Model);
  SaveCapture(Recorder, 'qmk-backlight');
  Recorder.Free;
  Model.Free;
  Replay('qmk-backlight', QmkDescription, @QmkScenario);

  { Lights on the backlight channel only: the others answer FFh. }
  Model := NewQmkModel(ViaChannelBacklight, 128);
  Driver := TQmkBacklightDriver.Create;
  Completer := TListCompleter.Create;
  StartDriver(Driver, Model, Completer, DriverClassKeyboardLight);
  Check((Driver.Stage = StageReady) and (Driver.Channel = ViaChannelBacklight), 'qmk: falls back to the backlight');
  Driver.Free;
  Completer.Free;
  Model.Free;

  { VIA, no lights. }
  Model := NewQmkModel(0, 0);
  Driver := TQmkBacklightDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  StartDriver(Driver, Model, Completer, DriverClassKeyboardLight);
  Check(Driver.Stage = StageIdle, 'qmk: a keyboard without lights publishes none');
  Ask(Driver, Requests, 1, DriverRequestRead, DriverControlClassEvent, 0, SizeOf(TAbiDriverClassEvent));
  Check(not Completer.Find(1, Completion), 'qmk: the event read waits');
  Ask(Driver, Requests, 2, DriverRequestControl, DriverControlLightSet, 50, 0);
  Check(Completer.Find(2, Completion) and (Completion.Status = ErrorNoDevice), 'qmk: a set without a light fails');
  FreeRequests(Requests);
  Driver.Free;
  Completer.Free;
  Model.Free;

  { A raw HID interface that never answers: the 100 ms timer gives up. }
  Model := NewQmkModel(ViaChannelRgbMatrix, 10);
  Model.Silent := True;
  Driver := TQmkBacklightDriver.Create;
  Completer := TListCompleter.Create;
  StartDriver(Driver, Model, Completer, DriverClassKeyboardLight);
  Check((Driver.Stage = StageVersion) and (Driver.NextTimer = TestNow + AnswerMilliseconds),
    'qmk: waits 100 ms for VIA''s answer');
  Inc(TestNow, AnswerMilliseconds);
  Driver.TimerDue(TestNow);
  Check(Driver.Stage = StageIdle, 'qmk: no answer, no light');
  Driver.Free;
  Completer.Free;
  Model.Free;

  { Unplugged with a set in flight: the set fails ErrorNoDevice. }
  Model := NewQmkModel(ViaChannelRgbMatrix, 10);
  Driver := TQmkBacklightDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  StartDriver(Driver, Model, Completer, DriverClassKeyboardLight);
  Model.Silent := True;
  Ask(Driver, Requests, 1, DriverRequestControl, DriverControlLightSet, 70, 0);
  Check(not Completer.Find(1, Completion), 'qmk: the set waits for its answer');
  Model.Unplug;
  Settle(Driver);
  Driver.SurpriseRemoved;
  Inc(TestNow, AnswerMilliseconds);
  Driver.TimerDue(TestNow);
  Check(Completer.Find(1, Completion) and (Completion.Status = ErrorNoDevice), 'qmk: unplugged, the set fails');
  Check(Model.Outstanding = 0, 'qmk: nothing left on the bus');
  FreeRequests(Requests);
  Driver.Free;
  Completer.Free;
  Model.Free;
end;

{ --- gamepad-vendor ------------------------------------------------------- }

function Xbox360Description: TAbiGrantUsbDescription;
begin
  Result := UsbInterface($045E, $028E, 0, $FF, $5D, $01, [Endpoint($81, 3, 32), Endpoint($02, 3, 32)]);
end;

function XboxOneDescription: TAbiGrantUsbDescription;
begin
  Result := UsbInterface($045E, $0B12, 0, $FF, $47, $D0, [Endpoint($81, 3, 64), Endpoint($01, 3, 64)]);
end;

function DualSenseDescription(WithOut: Boolean): TAbiGrantUsbDescription;
begin
  if WithOut then
    Result := UsbInterface($054C, $0CE6, 3, 3, 0, 0, [Endpoint($84, 3, 64), Endpoint($03, 3, 64)])
  else
    Result := UsbInterface($054C, $0CE6, 3, 3, 0, 0, [Endpoint($84, 3, 64)]);
end;

function SameState(const First, Second: TAbiGamepadState): Boolean;
begin
  Result := CompareMem(@First, @Second, SizeOf(First));
end;

{ The latest event of Kind among the completions, False if none. }
function LatestEvent(Completer: TListCompleter; Kind: LongWord; out Event: TAbiDriverClassEvent;
  out ReportTime: QWord): Boolean;
var
  Index: LongInt;
  Candidate: TAbiDriverClassEvent;
begin
  Result := False;
  Event := Default(TAbiDriverClassEvent);
  ReportTime := 0;
  for Index := 0 to High(Completer.Items) do
  begin
    Candidate := EventOf(Completer.Items[Index]);
    if (Completer.Items[Index].Status = ErrorNone) and (Candidate.Kind = Kind) then
    begin
      Event := Candidate;
      ReportTime := Candidate.ReportTime;
      Result := True;
    end;
  end;
end;

procedure PostEventReads(Driver: TUsbClassDriver; Requests: TList; FirstId: QWord; Count: LongInt);
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    Ask(Driver, Requests, FirstId + QWord(Index), DriverRequestRead, DriverControlClassEvent, 0,
      SizeOf(TAbiDriverClassEvent));
end;

procedure WriteToDriver(Driver: TUsbClassDriver; Requests: TList; Id: QWord; Code: LongWord; const Data; Bytes: LongWord);
var
  Request: TTestRequest;
begin
  Request := TTestRequest.Create(Id, DriverRequestWrite, Code, 0, Bytes);
  Move(Data, Request.Buffer[0], Bytes);
  Requests.Add(Request);
  Driver.StartRequest(Request.Request);
  Settle(Driver);
end;

procedure Xbox360Scenario(Bus: TUsbDeviceBus; Model: TModelUsbBus);
const
  Report: array[0..19] of Byte = ($00, $14, $01, $10, $FF, $00, $FF, $7F, $00, $80, $00, $00, $00, $00, 0, 0, 0, 0,
    0, 0);
var
  Driver: TGamepadVendorDriver;
  Completer: TListCompleter;
  Requests: TList;
  Reference: TGamepadDevice;
  Event: TAbiDriverClassEvent;
  Time: QWord;
  Rumble: TAbiGamepadRumble;
  Lights: TAbiGamepadLights;
  Pad: TPadModel;
  Completion: TCompletion;
  States: LongInt;
  Index: LongInt;
begin
  Pad := TPadModel(Model);
  Driver := TGamepadVendorDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  try
    Check(StartDriver(Driver, Bus, Completer, DriverClassGamepad), 'xbox 360: starts as a game controller');
    PostEventReads(Driver, Requests, 1, 8);
    Check(LatestEvent(Completer, DriverClassEventGamepadConnected, Event, Time), 'xbox 360: connected');
    Check((Event.Gamepad.Vendor = $045E) and (Event.Gamepad.Product = $028E) and
      (Event.Gamepad.Protocol = GamepadProtocolXbox360), 'xbox 360: described as the kernel describes it');
    StartGamepadDevice(Reference, GamepadProtocolXbox360, GamepadBusUsb, $045E, $028E, $0100, nil, nil, 0);
    TakeGamepadReport(Reference, @Report[0], Length(Report));
    if Pad <> nil then
    begin
      Check(Length(Pad.Sent) = 0, 'xbox 360: nothing sent at the start');
      Pad.Clock := 123456;
      Pad.SendReport($81, MakeBytes(Report));
      Settle(Driver);
      Check(LatestEvent(Completer, DriverClassEventGamepadState, Event, Time), 'xbox 360: a state published');
      Check(SameState(Event.State, Reference.State), 'xbox 360: the same state as the kernel reads');
      Check(Time = 123456, 'xbox 360: with the report''s time');
      Pad.SendReport($81, MakeBytes(Report));
      Settle(Driver);
      States := 0;
      for Index := 0 to High(Completer.Items) do
        if EventOf(Completer.Items[Index]).Kind = DriverClassEventGamepadState then
          Inc(States);
      Check(States = 1, 'xbox 360: an unchanged report publishes nothing');
    end;
    Rumble := Default(TAbiGamepadRumble);
    Rumble.LowFrequency := $FFFF;
    Rumble.HighFrequency := $8000;
    WriteToDriver(Driver, Requests, 20, DriverControlGamepadRumble, Rumble, SizeOf(Rumble));
    Check(Completer.Find(20, Completion) and (Completion.Status = ErrorNone), 'xbox 360: rumble completes');
    Lights := Default(TAbiGamepadLights);
    Lights.Flags := GamepadLightsPlayer;
    Lights.Player := 1;
    WriteToDriver(Driver, Requests, 21, DriverControlGamepadLights, Lights, SizeOf(Lights));
    if Pad <> nil then
    begin
      Check(Pad.SentHex(0) = Hex([$00, $08, $00, $FF, $80, $00, $00, $00]), 'xbox 360: rumble on the OUT endpoint');
      Check(Pad.SentHex(1) = Hex([$01, $03, $07]), 'xbox 360: player 2''s lights');
    end;
    WriteToDriver(Driver, Requests, 22, DriverControlGamepadLights, Lights, 2);
    Check(Completer.Find(22, Completion) and (Completion.Status = ErrorInvalidArgument),
      'xbox 360: a short write is refused');
    Check(Driver.MessagesFailed = 0, 'xbox 360: no message failed');
  finally
    FreeRequests(Requests);
    Driver.Free;
    Completer.Free;
  end;
end;

procedure XboxOneScenario(Bus: TUsbDeviceBus; Model: TModelUsbBus);
var
  Driver: TGamepadVendorDriver;
  Completer: TListCompleter;
  Requests: TList;
  Reference: TGamepadDevice;
  Event: TAbiDriverClassEvent;
  Time: QWord;
  Pad: TPadModel;
begin
  Pad := TPadModel(Model);
  Driver := TGamepadVendorDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  try
    Check(StartDriver(Driver, Bus, Completer, DriverClassGamepad), 'xbox one: starts');
    PostEventReads(Driver, Requests, 1, 8);
    if Pad <> nil then
    begin
      Check(Pad.SentHex(0) = Hex([$05, $20, $01, $01, $00]), 'xbox one: powered on');
      Check(Pad.SentHex(1) = Hex([$0A, $20, $02, $03, $00, $01, $14]), 'xbox one: guide light');
      Pad.SendReport($81, MakeBytes([$02, $30, $07, $03, $00, $00, $00]));
      Settle(Driver);
      Check(Pad.SentHex(2) = Hex([$01, $20, $07, $09, $00, $02, $20, $03, $00, 0, 0, 0, 0]),
        'xbox one: the announce acknowledged');
      Pad.Clock := 777;
      Pad.SendReport($81, MakeBytes(SeriesInputReport));
      Settle(Driver);
    end;
    StartGamepadDevice(Reference, GamepadProtocolXboxOne, GamepadBusUsb, $045E, $0B12, $0100, nil, nil, 0);
    TakeGamepadReport(Reference, @SeriesInputReport[0], Length(SeriesInputReport));
    Check(LatestEvent(Completer, DriverClassEventGamepadState, Event, Time) and
      SameState(Event.State, Reference.State), 'xbox one: the Series report read as the kernel reads it');
  finally
    FreeRequests(Requests);
    Driver.Free;
    Completer.Free;
  end;
end;

procedure TestGamepads;
var
  Pad: TPadModel;
  Recorder: TRecordingUsbBus;
  Driver: TGamepadVendorDriver;
  Completer: TListCompleter;
  Requests: TList;
  Classes: TClassDeviceList;
  Reference: TGamepadDevice;
  Event: TAbiDriverClassEvent;
  Time: QWord;
  Rumble: TAbiGamepadRumble;
  Fields: TUsbSetupFields;
begin
  Pad := TPadModel.Create(Xbox360Description);
  Recorder := TRecordingUsbBus.Create(Pad);
  Recorder.Comment('gamepad-vendor on a modelled Xbox 360 pad: a report twice, rumble, player 2''s lights');
  Xbox360Scenario(Recorder, Pad);
  SaveCapture(Recorder, 'gamepad-xbox360');
  Recorder.Free;
  Pad.Free;
  Replay('gamepad-xbox360', Xbox360Description, @Xbox360Scenario);

  Pad := TPadModel.Create(XboxOneDescription);
  Recorder := TRecordingUsbBus.Create(Pad);
  Recorder.Comment('gamepad-vendor on a modelled Xbox Series pad: power on, announce, a Series report');
  XboxOneScenario(Recorder, Pad);
  SaveCapture(Recorder, 'gamepad-xboxone');
  Recorder.Free;
  Pad.Free;
  Replay('gamepad-xboxone', XboxOneDescription, @XboxOneScenario);

  { An Xbox One pad's other interfaces (audio) are not the driver's. }
  Pad := TPadModel.Create(UsbInterface($045E, $0B12, 1, $FF, $47, $D0, [Endpoint($82, 3, 64)]));
  Driver := TGamepadVendorDriver.Create;
  Driver.Completer := TListCompleter.Create;
  Driver.AddDevice(Pad, 'usb:1-2', 1, nil);
  Check(Driver.StartDevice(Classes) = ErrorNoDevice, 'gamepads: an Xbox One pad''s interface 1 is refused');
  Driver.Completer.Free;
  Driver.Free;
  Pad.Free;

  { A generic HID game pad is the kernel's gamepad driver's. }
  Pad := TPadModel.Create(UsbInterface($0079, $0006, 0, 3, 0, 0, [Endpoint($81, 3, 8)]));
  Driver := TGamepadVendorDriver.Create;
  Driver.Completer := TListCompleter.Create;
  Driver.AddDevice(Pad, 'usb:1-2', 1, nil);
  Check(Driver.StartDevice(Classes) = ErrorNoDevice, 'gamepads: a generic HID pad is refused');
  Driver.Completer.Free;
  Driver.Free;
  Pad.Free;

  { DualSense: its start report on the OUT endpoint, its report read. }
  Pad := TPadModel.Create(DualSenseDescription(True));
  Driver := TGamepadVendorDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  Check(StartDriver(Driver, Pad, Completer, DriverClassGamepad), 'dualsense: starts');
  PostEventReads(Driver, Requests, 1, 8);
  Check((Length(Pad.Sent) = 1) and (Pad.Sent[0].Setup = 0) and (Length(Pad.Sent[0].Data) = 48) and
    (Pad.Sent[0].Data[0] = $02), 'dualsense: report 02h on the OUT endpoint');
  Pad.SendReport($84, MakeBytes(DualSenseReport));
  Settle(Driver);
  StartGamepadDevice(Reference, GamepadProtocolDualSense, GamepadBusUsb, $054C, $0CE6, $0100, nil, nil, 0);
  TakeGamepadReport(Reference, @DualSenseReport[0], Length(DualSenseReport));
  Check(LatestEvent(Completer, DriverClassEventGamepadState, Event, Time) and SameState(Event.State, Reference.State),
    'dualsense: read as the kernel reads it (touch, battery, Edge paddles)');
  Pad.Unplug;
  Settle(Driver);
  Driver.SurpriseRemoved;
  Check(Pad.Outstanding = 0, 'dualsense: unplugged, nothing left on the bus');
  Check(Pad.WaitingReads($84) = 0, 'dualsense: no read posted after the unplug');
  FreeRequests(Requests);
  Driver.Free;
  Completer.Free;
  Pad.Free;

  { DualSense without an OUT endpoint: output reports as SET_REPORT. }
  Pad := TPadModel.Create(DualSenseDescription(False));
  Driver := TGamepadVendorDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  StartDriver(Driver, Pad, Completer, DriverClassGamepad);
  Rumble := Default(TAbiGamepadRumble);
  Rumble.LowFrequency := $FFFF;
  WriteToDriver(Driver, Requests, 9, DriverControlGamepadRumble, Rumble, SizeOf(Rumble));
  Check(Length(Pad.Sent) = 2, 'dualsense: start and rumble sent');
  if Length(Pad.Sent) = 2 then
  begin
    Fields := DecodeUsbSetup(Pad.Sent[1].Setup);
    Check((Fields.RequestType = $21) and (Fields.Request = $09) and (Fields.Value = $0202) and (Fields.Index = 3) and
      (Fields.Length = 48), 'dualsense: SET_REPORT output 02h to interface 3, as the kernel sends it');
    Check((Pad.Sent[1].Data[3] = 0) and (Pad.Sent[1].Data[4] = $FF), 'dualsense: the rumble''s motors');
  end;
  FreeRequests(Requests);
  Driver.Free;
  Completer.Free;
  Pad.Free;
end;

{ --- usbtest ---------------------------------------------------------------- }

procedure TestUsbTest;
var
  Keyboard: TKeyboardModel;
  Driver: TUsbTestDriver;
  Completer: TListCompleter;
  Requests: TList;
  Completion: TCompletion;
begin
  Keyboard := TKeyboardModel.Create(UsbInterface($0627, $0001, 0, 3, 1, 1, [Endpoint($81, 3, 8)]));
  Driver := TUsbTestDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  Check(StartDriver(Driver, Keyboard, Completer, DriverClassTest), 'usbtest: starts');
  Ask(Driver, Requests, 1, DriverRequestRead, 0, 0, 8);
  Check(not Completer.Find(1, Completion) and (Keyboard.WaitingReads($81) = 1), 'usbtest: a read waits for a report');
  Keyboard.Clock := 4242;
  Keyboard.SendReport($81, MakeBytes([0, 0, $04, 0, 0, 0, 0, 0]));
  Settle(Driver);
  Check(Completer.Find(1, Completion) and (Completion.Status = ErrorNone) and (Completion.Value = 8) and
    (Completion.Data[2] = $04), 'usbtest: the read has the report (A)');
  Check(Completion.ReportTime = 4242, 'usbtest: with the report''s time');
  Ask(Driver, Requests, 2, DriverRequestRead, 0, 0, 8);
  Driver.Cancel(2);
  Settle(Driver);
  Check(Completer.Find(2, Completion) and (Completion.Status = ErrorInterrupted), 'usbtest: a cancelled read');
  Check(Keyboard.WaitingReads($81) = 0, 'usbtest: its transfer cancelled');
  Ask(Driver, Requests, 3, DriverRequestRead, 0, 0, 8);
  Keyboard.Unplug;
  Settle(Driver);
  Check(Completer.Find(3, Completion) and (Completion.Status = ErrorNoDevice), 'usbtest: unplugged in flight');
  Ask(Driver, Requests, 4, DriverRequestRead, 0, 0, 8);
  Check(Completer.Find(4, Completion) and (Completion.Status = ErrorNoDevice), 'usbtest: and after');
  Ask(Driver, Requests, 5, DriverRequestControl, DriverControlUsbTestCounters, 0, 0);
  Check(Completer.Find(5, Completion) and (Completion.Value = 1), 'usbtest: one report counted');
  Check(Keyboard.Outstanding = 0, 'usbtest: nothing left on the bus');
  FreeRequests(Requests);
  Driver.Free;
  Completer.Free;
  Keyboard.Free;
end;

{ --- usbisotest -------------------------------------------------------------- }

procedure IsoScenario(Bus: TUsbDeviceBus; Model: TModelUsbBus);
var
  Driver: TUsbIsoTestDriver;
  Completer: TListCompleter;
  Requests: TList;
  Completion: TCompletion;
  Turn: LongInt;
  Audio: TAudioModel;
begin
  Driver := TUsbIsoTestDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  Check(StartDriver(Driver, Bus, Completer, DriverClassTest), 'usbisotest: starts');
  for Turn := 1 to 80 do
  begin
    if Model <> nil then
      Model.ServeMicroframes(32);
    Settle(Driver);
  end;
  Ask(Driver, Requests, 1, DriverRequestControl, 1, 0, 0);
  Check(Completer.Find(1, Completion) and (Completion.Value = 64 * 32),
    Format('usbisotest: 64 transfers of 32 packets went (%d)', [Completion.Value]));
  if Model <> nil then
  begin
    Audio := TAudioModel(Model);
    CheckNumber(Audio.PacketsTaken, 64 * 32, 'usbisotest: the device took every packet');
    CheckNumber(Audio.WrongPackets, 0, 'usbisotest: each on setting 1, 192 bytes of the tone');
    CheckNumber(Audio.Setting, 0, 'usbisotest: setting 0 at the end');
    CheckNumber(Model.QueuedStreamPackets, 0, 'usbisotest: the cancelled transfer is gone');
    CheckNumber(Model.Outstanding, 0, 'usbisotest: nothing left on the bus');
  end;
  FreeRequests(Requests);
  Driver.Free;
  Completer.Free;
end;

procedure TestUsbIsoTest;
var
  Audio: TAudioModel;
  Recording: TRecordingUsbBus;
  Driver: TUsbIsoTestDriver;
  Completer: TListCompleter;
  Requests: TList;
  Completion: TCompletion;
  Description: TAbiGrantUsbDescription;
begin
  Audio := TAudioModel.Create;
  Recording := TRecordingUsbBus.Create(Audio);
  IsoScenario(Recording, Audio);
  SaveCapture(Recording, 'usbisotest-audio');
  Audio.DescribeUsb(Description);
  Recording.Free;
  Audio.Free;
  Replay('usbisotest-audio', Description, @IsoScenario);
  { Unplugged with transfers in flight. }
  Audio := TAudioModel.Create;
  Driver := TUsbIsoTestDriver.Create;
  Completer := TListCompleter.Create;
  Requests := TList.Create;
  Check(StartDriver(Driver, Audio, Completer, DriverClassTest), 'usbisotest: starts again');
  Audio.ServeMicroframes(40);
  Settle(Driver);
  Check(Audio.QueuedStreamPackets > 0, 'usbisotest: transfers in flight');
  Audio.Unplug;
  Settle(Driver);
  CheckNumber(Audio.Outstanding, 0, 'usbisotest: unplugged, every transfer completed');
  Ask(Driver, Requests, 1, DriverRequestControl, 1, 0, 0);
  Check(Completer.Find(1, Completion) and (Completion.Value < 64 * 32), 'usbisotest: the run cut short');
  FreeRequests(Requests);
  Driver.Free;
  Completer.Free;
  Audio.Free;
end;

begin
  Recording := ParamStr(1) = '--record';
  TestPolicy;
  TestStreamPolicy;
  TestManifests;
  TestQmk;
  TestGamepads;
  TestUsbTest;
  TestUsbIsoTest;
  TestUsbSerial;
  TestUsbPrinter;
  TestGoodixFingerprint;
  TestCcid;
  TestUsbAccessRules;
  FinishChecks('USB driver replay test');
end.
