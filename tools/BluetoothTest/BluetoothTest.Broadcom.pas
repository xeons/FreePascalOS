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
  hci_bcm and btbcm (BroadcomBluetooth.Setup) against a modelled
  CYW43455 on the Pi 5's UART: the speeds, the commands in Linux's
  order, the firmware names, the patchram records, the address check,
  a corrupt patch; and the H4 parser with hci_bcm's extra packets.
}
unit BluetoothTest.Broadcom;

{$mode objfpc}

interface

procedure TestBroadcomSetup(const FirmwareDirectory: AnsiString);

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  BroadcomBluetooth.Setup;

type
  TModel = class
  public
    Log: TStringList;
    Speed: LongWord;
    ChipSpeed: LongWord;
    Patched: Boolean;
    Records: Integer;
    BadSpeedCommands: Integer;
    Hcd: array of Byte;
    NamesAsked: TStringList;
    Address: array[0..5] of Byte;
    constructor Create;
    destructor Destroy; override;
  end;

constructor TModel.Create;
begin
  Log := TStringList.Create;
  NamesAsked := TStringList.Create;
  Speed := 0;
  ChipSpeed := BroadcomInitSpeed;
end;

destructor TModel.Destroy;
begin
  Log.Free;
  NamesAsked.Free;
  inherited Destroy;
end;

function ModelCommand(Context: Pointer; Opcode: Word; Parameters: PByte; Length: LongWord; Reply: PByte;
  Capacity: LongWord; out ReplyLength: LongWord): Byte;
var
  Model: TModel;
  Name: AnsiString;
begin
  Model := TModel(Context);
  Model.Log.Add('cmd ' + LowerCase(IntToHex(Opcode, 4)));
  FillChar(Reply^, Capacity, 0);
  ReplyLength := 1;
  Result := 0;
  { The chip hears only at its own speed. }
  if Model.Speed <> Model.ChipSpeed then
  begin
    Inc(Model.BadSpeedCommands);
    ReplyLength := 0;
    Exit($FF);
  end;
  case Opcode of
    OpcodeReset: ;
    OpcodeReadLocalVersion:
      begin
        ReplyLength := LocalVersionReplyBytes;
        Reply[1] := 9;
        if Model.Patched then
          Reply[2] := $5A
        else
          Reply[2] := 0;
        Reply[4] := 9;
        Reply[5] := 15;
        { lmp_subver 0x6119: BCM4345C0. }
        Reply[7] := $19;
        Reply[8] := $61;
      end;
    OpcodeBroadcomReadVerboseConfig:
      begin
        ReplyLength := VerboseConfigReplyBytes;
        Reply[1] := $6B;
      end;
    OpcodeBroadcomReadControllerFeatures:
      begin
        ReplyLength := ControllerFeaturesReplyBytes;
        Reply[1] := $2F;
      end;
    OpcodeReadLocalName:
      begin
        ReplyLength := LocalNameReplyBytes;
        Name := 'BCM4345C0';
        Move(Name[1], Reply[1], System.Length(Name));
      end;
    OpcodeBroadcomUpdateUartBaudRate:
      begin
        if Length = 6 then
          Model.ChipSpeed := Parameters[2] or (Parameters[3] shl 8) or (Parameters[4] shl 16) or
            (LongWord(Parameters[5]) shl 24);
        Model.Log.Add(Format('baud %d %d', [Parameters[0] or (Parameters[1] shl 8), Model.ChipSpeed]));
      end;
    OpcodeBroadcomDownloadMinidriver, OpcodeBroadcomWriteUartClockSetting: ;
    $FC4C: Inc(Model.Records);
    $FC4E:
      begin
        { Launch RAM: the patch runs, the UART back at its default. }
        Model.Patched := True;
        Model.ChipSpeed := BroadcomInitSpeed;
      end;
    OpcodeReadBdAddress:
      begin
        ReplyLength := BdAddressReplyBytes;
        Move(Model.Address[0], Reply[1], 6);
      end;
  else
    Result := $01;
  end;
end;

procedure ModelSpeed(Context: Pointer; Speed: LongWord);
begin
  TModel(Context).Speed := Speed;
  TModel(Context).Log.Add(Format('host %d', [Speed]));
end;

procedure ModelSleep(Context: Pointer; Milliseconds: LongWord);
begin
  TModel(Context).Log.Add(Format('sleep %d', [Milliseconds]));
end;

function ModelLoad(Context: Pointer; Names: PPChar; Count: Integer; out Data: PByte; out Size: LongWord;
  out Index: Integer): Boolean;
var
  Model: TModel;
  Position: Integer;
begin
  Model := TModel(Context);
  for Position := 0 to Count - 1 do
    Model.NamesAsked.Add(StrPas(Names[Position]));
  Data := nil;
  Size := 0;
  Index := -1;
  { Only brcm/BCM4345C0.hcd is there (bluez-firmware's). }
  for Position := 0 to Count - 1 do
    if (Length(Model.Hcd) > 0) and (StrPas(Names[Position]) = 'brcm/BCM4345C0.hcd') then
    begin
      Data := @Model.Hcd[0];
      Size := Length(Model.Hcd);
      Index := Position;
      Exit(True);
    end;
  Result := False;
end;

procedure AddRecord(Model: TModel; Opcode: Word; const Parameters: array of Byte);
var
  At: Integer;
begin
  At := Length(Model.Hcd);
  SetLength(Model.Hcd, At + 3 + Length(Parameters));
  Model.Hcd[At] := Opcode and $FF;
  Model.Hcd[At + 1] := Opcode shr 8;
  Model.Hcd[At + 2] := Length(Parameters);
  if Length(Parameters) > 0 then
    Move(Parameters[0], Model.Hcd[At + 3], Length(Parameters));
end;

function Hooks(Model: TModel): TBroadcomSetupHooks;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Context := Model;
  Result.RunCommand := @ModelCommand;
  Result.SetHostSpeed := @ModelSpeed;
  Result.Sleep := @ModelSleep;
  Result.LoadFirmware := @ModelLoad;
end;

function LogIs(Model: TModel; const Expected: array of AnsiString): Boolean;
var
  Index: Integer;
begin
  Result := Model.Log.Count = Length(Expected);
  if Result then
    for Index := 0 to High(Expected) do
      if Model.Log[Index] <> Expected[Index] then
      begin
        WriteLn('  line ', Index, ': ', Model.Log[Index], ' (expected ', Expected[Index], ')');
        Exit(False);
      end;
  if not Result then
    WriteLn('  log: ', Model.Log.CommaText);
end;

procedure TestSetup;
var
  Model: TModel;
  State: TBroadcomSetupState;
  Names: TBroadcomFirmwareNames;
begin
  Check(StrPas(BroadcomUartHardwareName($6119)) = 'BCM4345C0', 'btbcm: subversion 6119 is BCM4345C0');
  Check(BroadcomUartHardwareName($1234) = nil, 'btbcm: an unknown subversion has no name');
  MakeBroadcomFirmwareNames('BCM4345C0', 'raspberrypi,5-model-b', Names);
  Check((Names.Count = 4) and (StrPas(@Names.Names[0][0]) = 'brcm/BCM4345C0.raspberrypi,5-model-b.hcd') and
    (StrPas(@Names.Names[1][0]) = 'brcm/BCM4345C0.hcd') and
    (StrPas(@Names.Names[2][0]) = 'brcm/BCM.raspberrypi,5-model-b.hcd') and (StrPas(@Names.Names[3][0]) = 'brcm/BCM.hcd'),
    'btbcm: the four names with the board');
  MakeBroadcomFirmwareNames(nil, nil, Names);
  Check((Names.Count = 1) and (StrPas(@Names.Names[0][0]) = 'brcm/BCM.hcd'), 'btbcm: brcm/BCM.hcd alone');

  Model := TModel.Create;
  AddRecord(Model, $FC4C, [$00, $00, $21, $00, $11, $22, $33, $44]);
  AddRecord(Model, $FC4C, [$08, $00, $21, $00, $55, $66]);
  AddRecord(Model, $FC4E, [$FF, $FF, $FF, $FF]);
  FillChar(Model.Address, 6, $AA);
  FillChar(State, SizeOf(State), 0);
  State.OperatingSpeed := 3000000;
  StrPCopy(@State.Board[0], 'raspberrypi,5-model-b');
  Check(RunBroadcomSetup(Hooks(Model), State) = 0, 'hci_bcm: the setup succeeds');
  Check(LogIs(Model, ['host 115200', 'cmd fc18', 'baud 0 3000000', 'host 3000000',
    'cmd 0c03', 'sleep 100', 'cmd 1001', 'cmd fc79', 'cmd fc6e', 'cmd 0c14',
    'cmd fc2e', 'sleep 50', 'cmd fc4c', 'cmd fc4c', 'cmd fc4e', 'sleep 250',
    'host 115200', 'cmd fc18', 'baud 0 3000000', 'host 3000000',
    'cmd 0c03', 'sleep 100', 'cmd 1001', 'cmd fc6e', 'cmd 0c14', 'cmd 1009']),
    'hci_bcm: the speeds and commands in hci_uart_setup''s, bcm_setup''s and btbcm''s order');
  Check(Model.BadSpeedCommands = 0, 'hci_bcm: every command at the chip''s speed');
  Check(Model.NamesAsked.Count = 4, 'btbcm: four names asked');
  Check(State.FirmwareLoaded and (StrPas(@State.FirmwareName[0]) = 'brcm/BCM4345C0.hcd'), 'btbcm: the patch file chosen');
  Check(Model.Patched and (Model.Records = 2) and not State.PatchFailed, 'btbcm: every record sent, Launch RAM last');
  Check((State.LmpSubversion = $6119) and (State.HciRevision = $5A), 'btbcm: the version after the patch');
  Check(State.ChipId = $6B, 'btbcm: the chip id from the verbose config');
  Check(StrPas(@State.LocalName[0]) = 'BCM4345C0', 'btbcm: the local name');
  Check(State.InvalidAddress, 'btbcm: AA:AA:AA:AA:AA:AA is BCM43430A1''s default (HCI_QUIRK_INVALID_BDADDR)');
  Model.Free;

  { No patch file: the setup ends after the first steps, at the
    operating speed. }
  Model := TModel.Create;
  FillChar(State, SizeOf(State), 0);
  State.OperatingSpeed := 3000000;
  Check(RunBroadcomSetup(Hooks(Model), State) = 0, 'hci_bcm: without the patch the setup still succeeds');
  Check(not State.FirmwareLoaded and (Model.NamesAsked.Count = 2) and (Model.NamesAsked[1] = 'brcm/BCM.hcd'),
    'btbcm: without a board two names');
  Check((Model.Log[Model.Log.Count - 1] = 'cmd 0c14') and (Model.Speed = 3000000), 'hci_bcm: no patch, nothing after');
  Model.Free;

  { A corrupt patch: Linux's bcm_setup goes on after "Patch failed". }
  Model := TModel.Create;
  AddRecord(Model, $FC4C, [$00, $00, $21, $00]);
  SetLength(Model.Hcd, Length(Model.Hcd) + 3);
  Model.Hcd[High(Model.Hcd) - 2] := $4C;
  Model.Hcd[High(Model.Hcd) - 1] := $FC;
  Model.Hcd[High(Model.Hcd)] := 40;
  FillChar(State, SizeOf(State), 0);
  State.OperatingSpeed := 3000000;
  { The chip still at 3 Mbd (no Launch RAM), the host back at 115200:
    the speed change and the second Reset go unanswered, as on Linux. }
  Check(RunBroadcomSetup(Hooks(Model), State) <> 0, 'btbcm: after a corrupt patch the second initialization fails');
  Check(State.PatchFailed and (Model.Records = 1), 'btbcm: Patch is corrupted after the whole records');
  Check(State.Failure <> nil, 'btbcm: the failure says why');
  Model.Free;

  { Above 3 Mbd the controller's UART clock goes to 48 MHz first. }
  Model := TModel.Create;
  FillChar(State, SizeOf(State), 0);
  State.OperatingSpeed := 4000000;
  Model.Speed := Model.ChipSpeed;
  Check(BroadcomSetBaudRate(Hooks(Model), State, 4000000) = 0, 'bcm_set_baudrate: 4000000 Bd');
  Check((Model.Log.Count = 3) and (Model.Log[0] = 'cmd fc45') and (Model.Log[1] = 'cmd fc18') and
    (Model.Log[2] = 'baud 0 4000000'),
    'bcm_set_baudrate: Write UART Clock Setting before the speed above 3000000');
  Model.Free;
end;

var
  Delivered: TStringList;

procedure Collect(Context: Pointer; Kind: Byte; Packet: PByte; Length: LongWord);
var
  Text: AnsiString;
  Index: Integer;
begin
  Text := IntToStr(Kind) + ':';
  for Index := 0 to Integer(Length) - 1 do
    Text := Text + IntToHex(Packet[Index], 2);
  Delivered.Add(Text);
end;

procedure TestH4;
const
  Stream: array[0..35] of Byte = (
    { Command Complete for Reset. }
    $04, $0E, $04, $01, $03, $0C, $00,
    { BCM_NULL_PKT, then BCM_TYPE49_PKT. }
    $00, $31,
    { An ACL packet: handle 0x0001, 5 bytes. }
    $02, $01, $20, $05, $00, $AA, $BB, $CC, $DD, $EE,
    { A byte of no type. }
    $99,
    { An SCO packet, 2 bytes. }
    $03, $06, $00, $02, $10, $20,
    { An event with no parameters, then the start of another. }
    $04, $FF, $00, $04, $13, $05, $01, $01, $00, $01);
var
  Receiver: TH4Receiver;
  Index: Integer;
  Diagnostic: array[0..BroadcomLmDiagnosticBytes] of Byte;
begin
  Delivered := TStringList.Create;
  FillChar(Receiver, SizeOf(Receiver), 0);
  Receiver.Deliver := @Collect;
  ResetH4Receiver(Receiver);
  { A byte at a time, as the UART gives them. }
  for Index := 0 to High(Stream) do
    FeedH4Receiver(Receiver, @Stream[Index], 1);
  Check(Delivered.Count = 4, 'h4: four packets out of the stream');
  if Delivered.Count = 4 then
  begin
    Check(Delivered[0] = '4:0E0401030C00', 'h4: the Command Complete');
    Check(Delivered[1] = '2:01200500AABBCCDDEE', 'h4: the ACL packet with its header');
    Check(Delivered[2] = '3:0600021020', 'h4: the SCO packet');
    Check(Delivered[3] = '4:FF00', 'h4: an event with no parameters');
  end;
  Check(Receiver.Discarded = 1, 'h4: the byte of no type dropped');
  Check((Receiver.Kind = H4Event) and (Receiver.Have = 6), 'h4: the last event (its header and four of five bytes) waits for its last byte');
  Delivered.Clear;
  { BCM_LM_DIAG_PKT: 63 bytes, taken and dropped, the next packet read. }
  ResetH4Receiver(Receiver);
  FillChar(Diagnostic, SizeOf(Diagnostic), $04);
  Diagnostic[0] := BroadcomLmDiagnosticPacket;
  FeedH4Receiver(Receiver, @Diagnostic[0], SizeOf(Diagnostic));
  FeedH4Receiver(Receiver, @Stream[0], 7);
  Check((Delivered.Count = 1) and (Delivered[0] = '4:0E0401030C00'), 'h4: an LM diagnostic packet skipped whole');
  Delivered.Free;
end;

{ Raspberry Pi's BCM4345C0.hcd (bluez-firmware, beside the
  linux-firmware download) through the patchram, when it is there. }
procedure TestRealPatch(const FirmwareDirectory: AnsiString);
var
  Path: AnsiString;
  Stream: TMemoryStream;
  Model: TModel;
  Last: AnsiString;
begin
  Path := ExtractFileDir(ExcludeTrailingPathDelimiter(FirmwareDirectory)) +
    '/bluez-firmware-rpi/debian/firmware/broadcom/BCM4345C0.hcd';
  if (FirmwareDirectory = '') or not FileExists(Path) then
  begin
    WriteLn('skip btbcm: no ', Path, ' (make bluetooth-firmware)');
    Exit;
  end;
  Stream := TMemoryStream.Create;
  Stream.LoadFromFile(Path);
  Model := TModel.Create;
  Model.Speed := Model.ChipSpeed;
  Check(BroadcomPatchram(Hooks(Model), Stream.Memory, Stream.Size) = 0, 'btbcm: BCM4345C0.hcd is whole HCI records');
  Last := '';
  if Model.Log.Count >= 2 then
    Last := Model.Log[Model.Log.Count - 2];
  Check((Model.Records > 0) and Model.Patched and (Last = 'cmd fc4e'),
    'btbcm: BCM4345C0.hcd writes RAM and ends with Launch RAM');
  Model.Free;
  Stream.Free;
end;

procedure TestBroadcomSetup(const FirmwareDirectory: AnsiString);
begin
  TestSetup;
  TestH4;
  TestRealPatch(FirmwareDirectory);
end;

end.
