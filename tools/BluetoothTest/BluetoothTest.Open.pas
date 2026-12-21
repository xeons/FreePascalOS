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
  Bringing a controller up against a made-up one: a vendor setup that
  runs commands as Intel's does (Read Version, the event mask, the
  firmware sequencer's status), then the real standard open
  (Bluetooth.ControllerSetup over Bluetooth.Controller, with the kernel
  units the host stands in for in stubs/: a made-up clock that only
  waits move on, so the 2 s timeouts take no real time).

  The made-up controller answers everything as an AX210 does (its
  codec list has no vendor codecs, which once ran the capabilities
  planning off the answer's end), or never answers one command, or
  answers one with an error status; the open ends Ready, or Failed in
  bounded time with Message naming the stage and the command.
}
unit BluetoothTest.Open;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestControllerOpen;

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Kernel.Clock,
  Debug.Output,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.ControllerSetup,
  Bluetooth.InitSequence;

const
  { Abi.Bluetooth.inc's TAbiBluetoothState.Setup values. }
  BluetoothSetupFirmware = 1;
  BluetoothSetupReady = 2;
  BluetoothSetupFailed = 3;

type
  TFakeBehaviour = record
    { Sent but never answered. }
    SilentOpcode: Word;
    { Answered with FailStatus alone. }
    FailOpcode: Word;
    FailStatus: Byte;
    { The transport can reset the controller (hdev->reset). }
    CanReset: Boolean;
  end;

var
  Fake: TFakeBehaviour;
  TestController: PBluetoothController;
  SentOpcodes: array of Word;
  ResetCount: Integer;
  Progress: TStringList;

function FakeAnswer(Opcode: Word; Parameters: PByte): TByteArray;
begin
  case Opcode of
    $FC05: Result := HexToBytes('00' + StringOfChar('0', 40));
    $FCB3: Result := HexToBytes('00' + StringOfChar('0', 140));
    $1003: Result := HexToBytes('00bffecffedbff7b87');
    $1001: Result := HexToBytes('000c00000c02001225');
    $1009: Result := HexToBytes('00112233445566');
    $1002: Result := HexToBytes('00' + StringOfChar('f', 128));
    $1004:
      if Parameters[0] = 1 then
        Result := HexToBytes('0001020f00000000000000')
      else
        Result := HexToBytes('0002020000000000000000');
    $1005: Result := HexToBytes('00fd0378040006000000');
    $2003: Result := HexToBytes('00ff79000000000000');
    $2002: Result := HexToBytes('00fb0006');
    $0C1B: Result := HexToBytes('0000081200');
    $0C46: Result := HexToBytes('0000');
    $0C5A: Result := HexToBytes('0000');
    $0C23: Result := HexToBytes('00000000');
    $0C58: Result := HexToBytes('0004');
    $202F: Result := HexToBytes('00fb004808fb004808');
    $FC1E: Result := HexToBytes('00003f0000000000000000');
    { CVSD and mSBC over SCO, no vendor codecs (as an AX210 says). }
    $100D: Result := HexToBytes('00020202050200');
    $100E: Result := HexToBytes('0000');
  else
    Result := HexToBytes('00' + StringOfChar('0', 32));
  end;
end;

function FakeSendCommand(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
var
  Opcode: Word;
  Answer, Event: TByteArray;
begin
  Result := True;
  Opcode := Packet[0] or (Word(Packet[1]) shl 8);
  SetLength(SentOpcodes, System.Length(SentOpcodes) + 1);
  SentOpcodes[High(SentOpcodes)] := Opcode;
  if Opcode = Fake.SilentOpcode then
    Exit;
  if Opcode = Fake.FailOpcode then
  begin
    SetLength(Answer, 1);
    Answer[0] := Fake.FailStatus;
  end
  else
    Answer := FakeAnswer(Opcode, Packet + 3);
  SetLength(Event, 5 + System.Length(Answer));
  Event[0] := EventCommandComplete;
  Event[1] := 3 + System.Length(Answer);
  Event[2] := 1;
  Event[3] := Byte(Opcode);
  Event[4] := Byte(Opcode shr 8);
  Move(Answer[0], Event[5], System.Length(Answer));
  QueueReceivedPacket(TestController, HciEventPacket, @Event[0], System.Length(Event));
end;

function FakeSendAcl(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
begin
  Result := True;
end;

procedure FakeReset(Context: Pointer);
begin
  Inc(ResetCount);
end;

procedure NoteProgress;
begin
  Progress.Add(StrPas(@TestController^.Message[0]));
end;

{ As IntelBluetooth.Setup does it once the firmware is in. }
function FakeIntelSetup(Controller: PBluetoothController): Boolean;
var
  Reply: array[0..259] of Byte;
  ReplyLength: LongWord;
  Parameter: Byte;
  Mask: array[0..7] of Byte;
begin
  Result := False;
  SetSetupMessage(Controller, 'loading the firmware');
  Parameter := $FF;
  if RunControllerCommand(Controller, $FC05, @Parameter, 1, @Reply[0], SizeOf(Reply), ReplyLength,
    CommandTimeoutMilliseconds) <> HciSuccess then
    Exit;
  SetSetupMessage(Controller, 'configuring the firmware');
  FillChar(Mask, SizeOf(Mask), 0);
  Mask[0] := $87;
  if RunControllerCommand(Controller, $FC52, @Mask[0], 8, @Reply[0], SizeOf(Reply), ReplyLength,
    CommandTimeoutMilliseconds) <> HciSuccess then
    Exit;
  RunControllerCommand(Controller, $FCB3, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength,
    CommandTimeoutMilliseconds);
  Controller^.Quirks := BluetoothQuirkWidebandSpeech or BluetoothQuirkStrictDuplicateFilter or
    BluetoothQuirkSimultaneousDiscovery or BluetoothQuirkNonPersistentDiagnostics;
  Controller^.MicrosoftOpcode := $FC1E;
  Result := True;
end;

procedure StartFake(SilentOpcode, FailOpcode: Word; FailStatus: Byte; CanReset: Boolean);
var
  Transport: TBluetoothTransport;
begin
  if TestController <> nil then
  begin
    TestController^.Gone := True;
    TestController^.ThreadDone := True;
  end;
  FillChar(Fake, SizeOf(Fake), 0);
  Fake.SilentOpcode := SilentOpcode;
  Fake.FailOpcode := FailOpcode;
  Fake.FailStatus := FailStatus;
  Fake.CanReset := CanReset;
  FillChar(Transport, SizeOf(Transport), 0);
  Transport.SendCommand := @FakeSendCommand;
  Transport.SendAcl := @FakeSendAcl;
  if CanReset then
    Transport.Reset := @FakeReset;
  TestController := CreateBluetoothController(Transport, $8087, $0032, 'Intel AX210');
  TestController^.VendorSetup := @FakeIntelSetup;
  SentOpcodes := nil;
  ResetCount := 0;
  Progress.Clear;
  DebugLines.Clear;
end;

{ Bluetooth.Thread's SetUp: the vendor's setup, then the open; the
  state it ends in. }
function RunSetUp: LongWord;
var
  Ok: Boolean;
begin
  TestController^.Setup := BluetoothSetupFirmware;
  TestController^.ResetDuringSetup := False;
  SetControllerText(TestController^.Message, 'starting');
  Ok := TestController^.VendorSetup(TestController) and OpenController(TestController);
  if Ok then
    Result := BluetoothSetupReady
  else
    Result := BluetoothSetupFailed;
  TestController^.Setup := Result;
end;

function CountSent(Opcode: Word): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(SentOpcodes) do
    if SentOpcodes[Index] = Opcode then
      Inc(Result);
end;

function Logged(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to DebugLines.Count - 1 do
    if Pos(Text, DebugLines[Index]) > 0 then
      Exit(True);
  Result := False;
end;

function MessageText: string;
begin
  Result := StrPas(@TestController^.Message[0]);
end;

procedure TestCodecPlanning;
var
  State: TInitState;
  Reply: TByteArray;
  Reads: TCodecCapabilitiesRead;
begin
  StartInitState(State);
  FillChar(State.Commands, SizeOf(State.Commands), $FF);
  Reply := HexToBytes('00020202050200');
  Check(PlanCodecCapabilities(State, True, @Reply[0], Length(Reply), Reads) and (Reads.Count = 2),
    'codecs v2 without vendor codecs: a read per standard codec, nothing past the answer');
  Reply := HexToBytes('000000');
  Check(PlanCodecCapabilities(State, True, @Reply[0], Length(Reply), Reads) and (Reads.Count = 0),
    'codecs v2 with empty lists: no reads');
  Reply := HexToBytes('00010200');
  Check(PlanCodecCapabilities(State, False, @Reply[0], Length(Reply), Reads) and (Reads.Count = 2),
    'codecs v1 without vendor codecs: CVSD over ACL and SCO');
end;

procedure TestAllAnswered;
var
  Started: QWord;
begin
  StartFake(0, 0, 0, True);
  Started := FakeUptimeMilliseconds;
  Check(RunSetUp = BluetoothSetupReady, 'open: everything answered ends Ready (' + MessageText + ')');
  Check(TestController^.Powered, 'open: powered');
  Check(FakeUptimeMilliseconds = Started, 'open: nothing waited for');
  Check(CountSent($100E) = 2, 'open: the two standard codecs'' capabilities read');
  Check(Logged('[bluetooth] init stage 1: 4 commands'), 'open: stage 1 logged');
  Check(Logged('[bluetooth] init stage 4: '), 'open: stage 4 logged');
  Check(Logged('[bluetooth] powering on: '), 'open: powering on logged');
  Check(Logged('[bluetooth] ready: address 66:55:44:33:22:11'), 'open: ready logged');
  Check((Progress.Count >= 4) and (Progress[0] = 'loading the firmware') and
    (Progress[1] = 'configuring the firmware') and (Progress[2] = 'initializing the controller') and
    (Progress[3] = 'powering on'), 'open: each part told as it starts (' + Progress.CommaText + ')');
  Check(ResetCount = 0, 'open: no reset');
end;

procedure TestNeverAnswered;
var
  Started: QWord;
begin
  StartFake($1005, 0, 0, False);
  Started := FakeUptimeMilliseconds;
  Check(RunSetUp = BluetoothSetupFailed, 'unanswered Read Buffer Size: Failed');
  Check(MessageText = 'init stage 2: Read Buffer Size (1005h) was not answered',
    'unanswered: the message names the stage and the command (' + MessageText + ')');
  Check(FakeUptimeMilliseconds - Started <= CommandTimeoutMilliseconds,
    'unanswered: given up after the command timer (' + IntToStr(FakeUptimeMilliseconds - Started) + ' ms)');
  Check(SentOpcodes[High(SentOpcodes)] = $1005, 'unanswered: nothing sent after it');
  Check(Logged('command 1005 tx timeout'), 'unanswered: the timeout logged');
  Check(Logged('[bluetooth] init stage 2: Read Buffer Size (1005h) was not answered'), 'unanswered: logged');
  Check(not TestController^.Powered, 'unanswered: not powered');

  { The standard Reset is not followed by a transport reset (Linux's
    HCI_RESET); it fails the open the same way. }
  StartFake($0C03, 0, 0, True);
  Check(RunSetUp = BluetoothSetupFailed, 'unanswered Reset: Failed');
  Check(MessageText = 'init stage 1: Reset (0C03h) was not answered', 'unanswered Reset: ' + MessageText);
  Check(ResetCount = 0, 'unanswered Reset: the transport is not reset');

  { An optional command's timeout has the transport reset the
    controller: the open ends (the setup starts over). }
  StartFake($100D, 0, 0, True);
  Started := FakeUptimeMilliseconds;
  Check(RunSetUp = BluetoothSetupFailed, 'unanswered codecs with a transport reset: Failed');
  Check(ResetCount = 1, 'unanswered codecs: the transport reset once');
  Check(MessageText = 'init stage 4: Read Local Supported Codecs V2 (100Dh) was not answered; the controller was reset',
    'unanswered codecs: ' + MessageText);
  Check(SentOpcodes[High(SentOpcodes)] = $100D, 'unanswered codecs: nothing sent after it');
  Check(FakeUptimeMilliseconds - Started <= CommandTimeoutMilliseconds, 'unanswered codecs: bounded');

  { Without a transport reset the optional command is passed over. }
  StartFake($100D, 0, 0, False);
  Check(RunSetUp = BluetoothSetupReady, 'unanswered codecs without a transport reset: Ready');
  Check(CountSent($100E) = 0, 'unanswered codecs: no capabilities read');

  { The vendor's setup itself not answered: Failed too. }
  StartFake($FC05, 0, 0, False);
  Check(RunSetUp = BluetoothSetupFailed, 'unanswered Intel Read Version: Failed');
  Check(CountSent($0C03) = 0, 'unanswered Intel Read Version: no open');
end;

procedure TestErrorStatus;
begin
  StartFake(0, $080F, $0C, False);
  Check(RunSetUp = BluetoothSetupFailed, 'Write Default Link Policy refused: Failed');
  Check(MessageText = 'init stage 3: Write Default Link Policy Settings (080Fh) failed: status 0Ch',
    'refused: ' + MessageText);
  Check(SentOpcodes[High(SentOpcodes)] = $080F, 'refused: nothing sent after it');

  StartFake(0, $0C1A, $12, False);
  Check(RunSetUp = BluetoothSetupReady, 'Write Scan Enable (optional) refused: Ready all the same');
  Check(CountSent($0C13) = 1, 'optional refused: the steps after it went on');

  StartFake(0, $100D, $01, False);
  Check(RunSetUp = BluetoothSetupReady, 'Read Local Supported Codecs (optional) refused: Ready');
  Check(CountSent($100E) = 0, 'codecs refused: no capabilities read');

  StartFake(0, $FC1E, $01, False);
  Check(RunSetUp = BluetoothSetupReady, 'Microsoft extension refused: Ready');
end;

procedure TestControllerOpen;
begin
  Progress := TStringList.Create;
  SetupProgressChanged := @NoteProgress;
  TestCodecPlanning;
  TestAllAnswered;
  TestNeverAnswered;
  TestErrorStatus;
  SetupProgressChanged := nil;
  Progress.Free;
end;

end.
