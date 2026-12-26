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
  The Broadcom UART controllers' setup, after Linux 7.3.7's
  drivers/bluetooth/btbcm.c (btbcm_initialize, btbcm_patchram,
  btbcm_finalize, btbcm_check_bdaddr, the UART subversion table and the
  firmware names) and hci_bcm.c (bcm_set_baudrate, bcm_setup with
  hci_serdev.c's hci_uart_setup before it, the H4 packets hci_bcm takes
  besides the standard ones), and hci_h4.c's h4_recv_buf with the
  packet descriptions of net/bluetooth/hci_h4.h.

  The routines here only build and check: the commands go through
  TBroadcomSetupHooks (the controller's RunControllerCommand in the
  driver, a model in the test), as do the host's UART speed, the waits
  and the firmware file.
}
unit BroadcomBluetooth.Setup;

{$mode objfpc}

interface

const
  { The HCI commands (hci.h) and Broadcom's (btbcm.c, hci_bcm.c). }
  OpcodeReset = $0C03;
  OpcodeReadLocalName = $0C14;
  OpcodeReadLocalVersion = $1001;
  OpcodeReadBdAddress = $1009;
  OpcodeBroadcomUpdateUartBaudRate = $FC18;
  OpcodeBroadcomDownloadMinidriver = $FC2E;
  OpcodeBroadcomWriteUartClockSetting = $FC45;
  OpcodeBroadcomReadControllerFeatures = $FC6E;
  OpcodeBroadcomReadVerboseConfig = $FC79;
  { btbcm.h. }
  BroadcomUartClock48Megahertz = $01;
  BroadcomUartClock24Megahertz = $02;
  { The waits: btbcm_reset's 100 ms, btbcm_patchram's 50 ms after the
    minidriver and 250 ms after the last record (Launch RAM),
    bcm_gpio_set_power's 100 ms for the power on. }
  ResetDelayMilliseconds = 100;
  MinidriverDelayMilliseconds = 50;
  LaunchRamDelayMilliseconds = 250;
  PowerOnDelayMilliseconds = 100;
  { HCI_INIT_TIMEOUT. }
  InitTimeoutMilliseconds = 10000;
  { bcm_proto's init_speed; above 3000000 the controller's UART clock
    goes to 48 MHz first. }
  BroadcomInitSpeed = 115200;
  BroadcomClockSwitchSpeed = 3000000;
  { BCM_FW_NAME_LEN, BCM_FW_NAME_COUNT_MAX. }
  FirmwareNameBytes = 64;
  FirmwareNameCount = 4;
  { The reply lengths btbcm checks (status first). }
  LocalVersionReplyBytes = 9;
  LocalNameReplyBytes = 249;
  VerboseConfigReplyBytes = 7;
  ControllerFeaturesReplyBytes = 9;
  BdAddressReplyBytes = 7;

  { The H4 packet types (hci.h's and hci_bcm.c's). }
  H4Command = $01;
  H4Acl = $02;
  H4Sco = $03;
  H4Event = $04;
  H4Iso = $05;
  BroadcomNullPacket = $00;
  BroadcomLmDiagnosticPacket = $07;
  BroadcomType49Packet = $31;
  BroadcomType52Packet = $34;
  BroadcomLmDiagnosticBytes = 63;
  { HCI_MAX_FRAME_SIZE: HCI_MAX_ACL_SIZE (1024) + 4. }
  H4MaximumPacketBytes = 1028;

type
  { Sends the command and waits for its Command Complete: the status
    (FFh: no answer), the return parameters (status first) in Reply. }
  TBroadcomRunCommand = function(Context: Pointer; Opcode: Word; Parameters: PByte; Length: LongWord;
    Reply: PByte; Capacity: LongWord; out ReplyLength: LongWord): Byte;
  TBroadcomSetSpeed = procedure(Context: Pointer; Speed: LongWord);
  TBroadcomSleep = procedure(Context: Pointer; Milliseconds: LongWord);
  { The first of the names there is: its data and index; False if none. }
  TBroadcomLoadFirmware = function(Context: Pointer; Names: PPChar; Count: Integer; out Data: PByte;
    out Size: LongWord; out Index: Integer): Boolean;
  TBroadcomReleaseFirmware = procedure(Context: Pointer; Data: PByte);
  TBroadcomSay = procedure(Context: Pointer; Text: PChar);

  TBroadcomSetupHooks = record
    Context: Pointer;
    RunCommand: TBroadcomRunCommand;
    SetHostSpeed: TBroadcomSetSpeed;
    Sleep: TBroadcomSleep;
    LoadFirmware: TBroadcomLoadFirmware;
    ReleaseFirmware: TBroadcomReleaseFirmware;
    Say: TBroadcomSay;
  end;

  TBroadcomFirmwareNames = record
    Count: Integer;
    Names: array[0..FirmwareNameCount - 1, 0..FirmwareNameBytes - 1] of Char;
  end;

  { What the setup learnt and was told. }
  TBroadcomSetupState = record
    { The device's settings (bcm_of_probe, bcm_serdev_probe): the
      speed the controller starts at (0: bcm_proto's), the one it is
      switched to (max-speed; 0: none), no 48 MHz clock switch. }
    InitSpeed: LongWord;
    OperatingSpeed: LongWord;
    NoUartClockSet: Boolean;
    { The board (the root's first compatible, '/' as '-'). }
    Board: array[0..63] of Char;
    { Learnt. }
    HciRevision: Word;
    LmpSubversion: Word;
    ChipId: Byte;
    Features: Byte;
    HardwareName: PChar;
    LocalName: array[0..47] of Char;
    FirmwareLoaded: Boolean;
    FirmwareName: array[0..FirmwareNameBytes - 1] of Char;
    Address: array[0..5] of Byte;
    { The address is one of the chips' defaults (HCI_QUIRK_INVALID_BDADDR). }
    InvalidAddress: Boolean;
    { The patch failed (bcm_setup goes on: the controller runs its ROM). }
    PatchFailed: Boolean;
    { Why the setup failed. }
    Failure: PChar;
  end;

{ bcm_uart_subver_table: the chip's name by its LMP subversion, nil if
  not listed. }
function BroadcomUartHardwareName(Subversion: Word): PChar;
{ btbcm_initialize's names: brcm/<hw>.<board>.hcd, brcm/<hw>.hcd,
  brcm/BCM.<board>.hcd, brcm/BCM.hcd (those that apply). }
procedure MakeBroadcomFirmwareNames(HardwareName, Board: PChar; out Names: TBroadcomFirmwareNames);
{ btbcm_check_bdaddr's list of the chips' default addresses (as read,
  least significant byte first). }
function IsDefaultBroadcomAddress(Address: PByte): Boolean;

{ btbcm_patchram: Download Minidriver, 50 ms, each HCI command record
  of the .hcd, 250 ms. 0 or below 0 (-22 a corrupt file, -5 a command
  that failed). }
function BroadcomPatchram(const Hooks: TBroadcomSetupHooks; Data: PByte; Size: LongWord): LongInt;
{ bcm_set_baudrate. }
function BroadcomSetBaudRate(const Hooks: TBroadcomSetupHooks; var State: TBroadcomSetupState;
  Speed: LongWord): LongInt;
{ hci_uart_setup's speeds, then bcm_setup (btbcm_initialize, the
  patch, the speeds again, btbcm_finalize). 0 or below 0. }
function RunBroadcomSetup(const Hooks: TBroadcomSetupHooks; var State: TBroadcomSetupState): LongInt;

type
  { h4_recv_buf for hci_bcm's packets. }
  TH4Deliver = procedure(Context: Pointer; Kind: Byte; Packet: PByte; Length: LongWord);

  TH4Receiver = record
    Deliver: TH4Deliver;
    Context: Pointer;
    { 0: waiting for a type. }
    Kind: Byte;
    HeaderBytes: LongWord;
    Expected: LongWord;
    Have: LongWord;
    HaveHeader: Boolean;
    { Bytes of an unknown type (the stream lost its place): counted. }
    Discarded: LongWord;
    Buffer: array[0..H4MaximumPacketBytes + BroadcomLmDiagnosticBytes - 1] of Byte;
  end;

procedure ResetH4Receiver(var Receiver: TH4Receiver);
{ Bytes from the UART. Each whole ACL, SCO, event or ISO packet goes to
  Deliver (without its type byte); Broadcom's diagnostic and null
  packets are taken and dropped (hci_recv_diag: the monitor's). }
procedure FeedH4Receiver(var Receiver: TH4Receiver; Data: PByte; Count: LongWord);

implementation

uses
  Runtime.Memory;

type
  TSubversionName = record
    Subversion: Word;
    Name: PChar;
  end;

const
  UartSubversions: array[0..22] of TSubversionName = (
    (Subversion: $1111; Name: 'BCM4362A2'),
    (Subversion: $4103; Name: 'BCM4330B1'),
    (Subversion: $410D; Name: 'BCM4334B0'),
    (Subversion: $410E; Name: 'BCM43341B0'),
    (Subversion: $4204; Name: 'BCM2076B1'),
    (Subversion: $4406; Name: 'BCM4324B3'),
    (Subversion: $4606; Name: 'BCM4324B5'),
    (Subversion: $6109; Name: 'BCM4335C0'),
    (Subversion: $610C; Name: 'BCM4354'),
    (Subversion: $2122; Name: 'BCM4343A0'),
    (Subversion: $2209; Name: 'BCM43430A1'),
    (Subversion: $6119; Name: 'BCM4345C0'),
    (Subversion: $6606; Name: 'BCM4345C5'),
    (Subversion: $230F; Name: 'BCM4356A2'),
    (Subversion: $2310; Name: 'BCM4343A2'),
    (Subversion: $220E; Name: 'BCM20702A1'),
    (Subversion: $420D; Name: 'BCM4349B1'),
    (Subversion: $420E; Name: 'BCM4349B1'),
    (Subversion: $4217; Name: 'BCM4329B1'),
    (Subversion: $6106; Name: 'BCM4359C0'),
    (Subversion: $4106; Name: 'BCM4335A0'),
    (Subversion: $410C; Name: 'BCM43430B0'),
    (Subversion: $2119; Name: 'BCM4373A0'));

  { BDADDR_BCM20702A0 ... BDADDR_BCM43341B, as bdaddr_t holds them. }
  DefaultAddresses: array[0..9, 0..5] of Byte = (
    ($00, $A0, $02, $70, $20, $00),
    ($00, $00, $A0, $02, $70, $20),
    ($79, $56, $00, $A0, $76, $20),
    ($00, $00, $00, $B3, $24, $43),
    ($00, $00, $00, $B1, $30, $43),
    ($00, $00, $00, $B0, $34, $43),
    ($AC, $1F, $00, $C5, $45, $43),
    ($AC, $1F, $12, $A0, $43, $43),
    ($AA, $AA, $AA, $AA, $AA, $AA),
    ($AC, $1F, $00, $1B, $34, $43));

function BroadcomUartHardwareName(Subversion: Word): PChar;
var
  Index: Integer;
begin
  for Index := 0 to High(UartSubversions) do
    if UartSubversions[Index].Subversion = Subversion then
      Exit(UartSubversions[Index].Name);
  Result := nil;
end;

procedure Append(var Target: array of Char; var Used: Integer; Text: PChar);
begin
  if Text = nil then
    Exit;
  while (Text^ <> #0) and (Used < High(Target)) do
  begin
    Target[Used] := Text^;
    Inc(Used);
    Inc(Text);
  end;
  Target[Used] := #0;
end;

procedure AddName(var Names: TBroadcomFirmwareNames; HardwareName, Board: PChar);
var
  Used: Integer;
begin
  Used := 0;
  Names.Names[Names.Count][0] := #0;
  Append(Names.Names[Names.Count], Used, 'brcm/');
  if HardwareName <> nil then
    Append(Names.Names[Names.Count], Used, HardwareName)
  else
    Append(Names.Names[Names.Count], Used, 'BCM');
  if Board <> nil then
  begin
    Append(Names.Names[Names.Count], Used, '.');
    Append(Names.Names[Names.Count], Used, Board);
  end;
  Append(Names.Names[Names.Count], Used, '.hcd');
  Inc(Names.Count);
end;

procedure MakeBroadcomFirmwareNames(HardwareName, Board: PChar; out Names: TBroadcomFirmwareNames);
begin
  ZeroMemory(@Names, SizeOf(Names));
  if (Board <> nil) and (Board^ = #0) then
    Board := nil;
  if HardwareName <> nil then
  begin
    if Board <> nil then
      AddName(Names, HardwareName, Board);
    AddName(Names, HardwareName, nil);
  end;
  if Board <> nil then
    AddName(Names, nil, Board);
  AddName(Names, nil, nil);
end;

function IsDefaultBroadcomAddress(Address: PByte): Boolean;
var
  Index, Position: Integer;
  Same: Boolean;
begin
  for Index := 0 to High(DefaultAddresses) do
  begin
    Same := True;
    for Position := 0 to 5 do
      if Address[Position] <> DefaultAddresses[Index][Position] then
        Same := False;
    if Same then
      Exit(True);
  end;
  Result := False;
end;

procedure Say(const Hooks: TBroadcomSetupHooks; Text: PChar);
begin
  if Assigned(Hooks.Say) then
    Hooks.Say(Hooks.Context, Text);
end;

function Run(const Hooks: TBroadcomSetupHooks; Opcode: Word; Parameters: PByte; Length: LongWord; Reply: PByte;
  Capacity: LongWord; out ReplyLength: LongWord): Boolean;
begin
  Result := Hooks.RunCommand(Hooks.Context, Opcode, Parameters, Length, Reply, Capacity, ReplyLength) = 0;
end;

function BroadcomPatchram(const Hooks: TBroadcomSetupHooks; Data: PByte; Size: LongWord): LongInt;
var
  Reply: array[0..15] of Byte;
  ReplyLength: LongWord;
  Opcode: Word;
  ParameterLength: LongWord;
begin
  if not Run(Hooks, OpcodeBroadcomDownloadMinidriver, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) then
  begin
    Say(Hooks, 'BCM: Download Minidrv command failed');
    Exit(-5);
  end;
  Hooks.Sleep(Hooks.Context, MinidriverDelayMilliseconds);
  { Each record is an HCI command: opcode, length, parameters. }
  while Size >= 3 do
  begin
    Opcode := Data[0] or (Word(Data[1]) shl 8);
    ParameterLength := Data[2];
    Inc(Data, 3);
    Dec(Size, 3);
    if Size < ParameterLength then
    begin
      Say(Hooks, 'BCM: Patch is corrupted');
      Exit(-22);
    end;
    if not Run(Hooks, Opcode, Data, ParameterLength, @Reply[0], SizeOf(Reply), ReplyLength) then
    begin
      Say(Hooks, 'BCM: Patch command failed');
      Exit(-5);
    end;
    Inc(Data, ParameterLength);
    Dec(Size, ParameterLength);
  end;
  Hooks.Sleep(Hooks.Context, LaunchRamDelayMilliseconds);
  Result := 0;
end;

function BroadcomSetBaudRate(const Hooks: TBroadcomSetupHooks; var State: TBroadcomSetupState;
  Speed: LongWord): LongInt;
var
  Clock: Byte;
  Parameters: array[0..5] of Byte;
  Reply: array[0..15] of Byte;
  ReplyLength: LongWord;
begin
  if (Speed > BroadcomClockSwitchSpeed) and not State.NoUartClockSet then
  begin
    Clock := BroadcomUartClock48Megahertz;
    if not Run(Hooks, OpcodeBroadcomWriteUartClockSetting, @Clock, 1, @Reply[0], SizeOf(Reply), ReplyLength) then
    begin
      Say(Hooks, 'BCM: failed to write clock');
      Exit(-5);
    end;
  end;
  { bcm_update_uart_baud_rate: zero (le16), baud_rate (le32). }
  Parameters[0] := 0;
  Parameters[1] := 0;
  Parameters[2] := Speed and $FF;
  Parameters[3] := (Speed shr 8) and $FF;
  Parameters[4] := (Speed shr 16) and $FF;
  Parameters[5] := Speed shr 24;
  if not Run(Hooks, OpcodeBroadcomUpdateUartBaudRate, @Parameters[0], 6, @Reply[0], SizeOf(Reply), ReplyLength) then
  begin
    Say(Hooks, 'BCM: failed to write update baudrate');
    Exit(-5);
  end;
  Result := 0;
end;

{ btbcm_initialize. }
function Initialize(const Hooks: TBroadcomSetupHooks; var State: TBroadcomSetupState): LongInt;
var
  Reply: array[0..LocalNameReplyBytes - 1] of Byte;
  ReplyLength: LongWord;
  Names: TBroadcomFirmwareNames;
  NamePointers: array[0..FirmwareNameCount - 1] of PChar;
  Index, Chosen, Used: Integer;
  Firmware: PByte;
  FirmwareSize: LongWord;
  Board: PChar;
begin
  { btbcm_reset. }
  if not Run(Hooks, OpcodeReset, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) then
  begin
    State.Failure := 'BCM: Reset failed';
    Exit(-5);
  end;
  Hooks.Sleep(Hooks.Context, ResetDelayMilliseconds);
  if not Run(Hooks, OpcodeReadLocalVersion, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) then
  begin
    State.Failure := 'BCM: Reading local version info failed';
    Exit(-5);
  end;
  if ReplyLength <> LocalVersionReplyBytes then
  begin
    State.Failure := 'BCM: Local version length mismatch';
    Exit(-5);
  end;
  { hci_rp_read_local_version: status, hci_ver, hci_rev, lmp_ver,
    manufacturer, lmp_subver. }
  State.HciRevision := Reply[2] or (Word(Reply[3]) shl 8);
  State.LmpSubversion := Reply[7] or (Word(Reply[8]) shl 8);
  if not State.FirmwareLoaded then
  begin
    { btbcm_read_info. }
    if not Run(Hooks, OpcodeBroadcomReadVerboseConfig, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) then
    begin
      State.Failure := 'BCM: Read verbose config info failed';
      Exit(-5);
    end;
    if ReplyLength <> VerboseConfigReplyBytes then
    begin
      State.Failure := 'BCM: Verbose config length mismatch';
      Exit(-5);
    end;
    State.ChipId := Reply[1];
  end;
  { btbcm_print_controller_features, btbcm_print_local_name (no
    autobaud mode on the Pi). }
  if not Run(Hooks, OpcodeBroadcomReadControllerFeatures, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) then
  begin
    State.Failure := 'BCM: Read controller features failed';
    Exit(-5);
  end;
  if ReplyLength <> ControllerFeaturesReplyBytes then
  begin
    State.Failure := 'BCM: Controller features length mismatch';
    Exit(-5);
  end;
  State.Features := Reply[1];
  if not Run(Hooks, OpcodeReadLocalName, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) then
  begin
    State.Failure := 'BCM: Reading local name failed';
    Exit(-5);
  end;
  if ReplyLength <> LocalNameReplyBytes then
  begin
    State.Failure := 'BCM: Local name length mismatch';
    Exit(-5);
  end;
  Used := 0;
  while (Used < High(State.LocalName)) and (Reply[1 + Used] <> 0) do
  begin
    State.LocalName[Used] := Char(Reply[1 + Used]);
    Inc(Used);
  end;
  State.LocalName[Used] := #0;
  State.HardwareName := BroadcomUartHardwareName(State.LmpSubversion);
  if State.FirmwareLoaded then
    Exit(0);
  Board := nil;
  if State.Board[0] <> #0 then
    Board := @State.Board[0];
  MakeBroadcomFirmwareNames(State.HardwareName, Board, Names);
  for Index := 0 to Names.Count - 1 do
    NamePointers[Index] := @Names.Names[Index][0];
  if Hooks.LoadFirmware(Hooks.Context, @NamePointers[0], Names.Count, Firmware, FirmwareSize, Chosen) then
  begin
    State.FirmwareLoaded := True;
    MoveMemory(@State.FirmwareName[0], @Names.Names[Chosen][0], FirmwareNameBytes);
    if BroadcomPatchram(Hooks, Firmware, FirmwareSize) <> 0 then
    begin
      State.PatchFailed := True;
      Say(Hooks, 'BCM: Patch failed');
    end;
    if Assigned(Hooks.ReleaseFirmware) then
      Hooks.ReleaseFirmware(Hooks.Context, Firmware);
  end
  else
    Say(Hooks, 'BCM: firmware Patch file not found');
  Result := 0;
end;

function RunBroadcomSetup(const Hooks: TBroadcomSetupHooks; var State: TBroadcomSetupState): LongInt;
var
  Speed: LongWord;
  Reply: array[0..15] of Byte;
  ReplyLength: LongWord;
begin
  State.FirmwareLoaded := False;
  State.PatchFailed := False;
  State.InvalidAddress := False;
  State.Failure := nil;
  { hci_uart_setup: the init speed, then the operating speed (hu's
    oper_speed is bcm_open's copy of the device's). }
  Speed := State.InitSpeed;
  if Speed = 0 then
    Speed := BroadcomInitSpeed;
  Hooks.SetHostSpeed(Hooks.Context, Speed);
  if State.OperatingSpeed <> 0 then
  begin
    if BroadcomSetBaudRate(Hooks, State, State.OperatingSpeed) <> 0 then
      Say(Hooks, 'Failed to set baudrate')
    else
      Hooks.SetHostSpeed(Hooks.Context, State.OperatingSpeed);
  end;
  { bcm_setup. }
  Result := Initialize(Hooks, State);
  if Result <> 0 then
    Exit;
  if not State.FirmwareLoaded then
    Exit(0);
  { The patch reset the controller's UART to its default speed. }
  Speed := State.InitSpeed;
  if Speed = 0 then
    Speed := BroadcomInitSpeed;
  Hooks.SetHostSpeed(Hooks.Context, Speed);
  if State.OperatingSpeed <> 0 then
    if BroadcomSetBaudRate(Hooks, State, State.OperatingSpeed) = 0 then
      Hooks.SetHostSpeed(Hooks.Context, State.OperatingSpeed);
  { btbcm_finalize: initialized again, the address checked. }
  Result := Initialize(Hooks, State);
  if Result <> 0 then
    Exit;
  if Run(Hooks, OpcodeReadBdAddress, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength) then
  begin
    if ReplyLength = BdAddressReplyBytes then
    begin
      MoveMemory(@State.Address[0], @Reply[1], 6);
      State.InvalidAddress := IsDefaultBroadcomAddress(@State.Address[0]);
      if State.InvalidAddress then
        Say(Hooks, 'BCM: Using default device address');
    end
    else
      Say(Hooks, 'BCM: Device address length mismatch');
  end
  else
    Say(Hooks, 'BCM: Reading device address failed');
  Result := 0;
end;

{ --- H4 -------------------------------------------------------------------------------------------- }

procedure ResetH4Receiver(var Receiver: TH4Receiver);
begin
  Receiver.Kind := 0;
  Receiver.Have := 0;
  Receiver.HaveHeader := False;
end;

{ hci_h4.h's and hci_bcm.c's descriptions: the header's length, where
  its length field is and how wide. False for an unknown type. }
function Describe(Kind: Byte; out HeaderBytes, LengthOffset, LengthSize: LongWord): Boolean;
begin
  Result := True;
  LengthOffset := 0;
  LengthSize := 0;
  case Kind of
    H4Acl:
      begin
        HeaderBytes := 4;
        LengthOffset := 2;
        LengthSize := 2;
      end;
    H4Sco:
      begin
        HeaderBytes := 3;
        LengthOffset := 2;
        LengthSize := 1;
      end;
    H4Event:
      begin
        HeaderBytes := 2;
        LengthOffset := 1;
        LengthSize := 1;
      end;
    H4Iso:
      begin
        HeaderBytes := 4;
        LengthOffset := 2;
        LengthSize := 2;
      end;
    BroadcomLmDiagnosticPacket:
      HeaderBytes := BroadcomLmDiagnosticBytes;
    BroadcomNullPacket, BroadcomType49Packet, BroadcomType52Packet:
      HeaderBytes := 0;
  else
    HeaderBytes := 0;
    Result := False;
  end;
end;

procedure Finish(var Receiver: TH4Receiver);
begin
  if Receiver.Kind in [H4Acl, H4Sco, H4Event, H4Iso] then
    Receiver.Deliver(Receiver.Context, Receiver.Kind, @Receiver.Buffer[0], Receiver.Have);
  ResetH4Receiver(Receiver);
end;

procedure FeedH4Receiver(var Receiver: TH4Receiver; Data: PByte; Count: LongWord);
var
  HeaderBytes, LengthOffset, LengthSize, Payload, Take: LongWord;
begin
  while Count > 0 do
  begin
    if Receiver.Kind = 0 then
    begin
      Receiver.Kind := Data^;
      Inc(Data);
      Dec(Count);
      if not Describe(Receiver.Kind, HeaderBytes, LengthOffset, LengthSize) then
      begin
        { h4_recv_buf: "Unknown packet type" (-EILSEQ); the byte is
          dropped and the next one read as a type. }
        Inc(Receiver.Discarded);
        Receiver.Kind := 0;
        Continue;
      end;
      Receiver.HeaderBytes := HeaderBytes;
      Receiver.Expected := HeaderBytes;
      Receiver.Have := 0;
      Receiver.HaveHeader := False;
      { A packet of a type alone (BCM_NULL_PKT and the like). }
      if HeaderBytes = 0 then
        Finish(Receiver);
      Continue;
    end;
    Take := Receiver.Expected - Receiver.Have;
    if Take > Count then
      Take := Count;
    MoveMemory(@Receiver.Buffer[Receiver.Have], Data, Take);
    Inc(Receiver.Have, Take);
    Inc(Data, Take);
    Dec(Count, Take);
    if Receiver.Have < Receiver.Expected then
      Continue;
    if not Receiver.HaveHeader then
    begin
      Receiver.HaveHeader := True;
      Describe(Receiver.Kind, HeaderBytes, LengthOffset, LengthSize);
      case LengthSize of
        1: Payload := Receiver.Buffer[LengthOffset];
        2:
          begin
            Payload := Receiver.Buffer[LengthOffset] or (LongWord(Receiver.Buffer[LengthOffset + 1]) shl 8);
            if Receiver.Kind = H4Iso then
              Payload := Payload and $3FFF;
          end;
      else
        Payload := 0;
      end;
      if HeaderBytes + Payload > H4MaximumPacketBytes then
      begin
        { "Data length is too large" (-EMSGSIZE): the packet is dropped
          and the stream read from the next byte. }
        Inc(Receiver.Discarded);
        ResetH4Receiver(Receiver);
        Continue;
      end;
      Receiver.Expected := HeaderBytes + Payload;
      if Payload > 0 then
        Continue;
    end;
    Finish(Receiver);
  end;
end;

end.
