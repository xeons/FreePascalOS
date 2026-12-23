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
  The USB Type-C Connector System Software Interface (UCSI, Intel's
  specification; Linux's drivers/usb/typec/ucsi/ucsi.c and ucsi.h): the
  operating system's side (the OPM) of the mailbox a platform policy
  manager (the PPM: the embedded controller's firmware, reached through
  ACPI on the laptops, Drivers.UcsiAcpi) shares with it:

    VERSION (0, 16 bits BCD), CCI (4: the connector that changed, the
    data's length, busy, not supported, reset, acknowledge and command
    complete, error), CONTROL (8: the command, 64 bits), MESSAGE_IN (16:
    what a command answers, at most 16 bytes before UCSI 2.0).

  A command is written to CONTROL and the PPM told (the transport's
  Control); it is done when CCI says command complete (an ACK_CC_CI
  when it says acknowledge complete); its answer is read from
  MESSAGE_IN and then acknowledged, the connector change with it when
  the caller asks (GET_CONNECTOR_STATUS after a change), as
  ucsi_run_command does. A PPM that is busy is sent CANCEL. With
  Notifications (ucsi_sync_control_common, as ucsi_acpi has it) the
  wait is for the PPM's notification, CCI then read as it is in the
  mailbox (read_cci, no refresh); without, CCI is refreshed and read
  every 20 ms (poll_cci). Either way for up to ten seconds
  (UCSI_TIMEOUT_MS). PPM_RESET is always polled, as ucsi_reset_ppm
  does. A CCI naming a connector while a command runs is kept for the
  caller (PendingConnectors).

  Decoded here, by bit position as ucsi.h declares the fields:
  GET_CAPABILITY, GET_CONNECTOR_CAPABILITY, GET_CONNECTOR_STATUS, the
  alternate modes, and the source PDOs with the request data object;
  then the port's state for the Type-C class (Io.TypecStates) and the
  port's power supply as ucsi/psy.c reports it (ucsi-source-psy-...).

  Plain Pascal (tools/DeviceClassesTest runs it against a model PPM).
}
unit Io.UcsiProtocol;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.TypecStates,
  Io.PowerSupplyProperties;

const
  UcsiOffsetVersion = 0;
  UcsiOffsetCci = 4;
  UcsiOffsetControl = 8;
  UcsiOffsetMessageIn = 16;
  UcsiMailboxBytes = 48;

  UcsiVersion1_2 = $0120;
  UcsiVersion2_0 = $0200;

  UcsiCciNotSupported = LongWord(1) shl 25;
  UcsiCciCancelComplete = LongWord(1) shl 26;
  UcsiCciResetComplete = LongWord(1) shl 27;
  UcsiCciBusy = LongWord(1) shl 28;
  UcsiCciAckComplete = LongWord(1) shl 29;
  UcsiCciError = LongWord(1) shl 30;
  UcsiCciCommandComplete = LongWord(1) shl 31;

  UcsiPpmReset = $01;
  UcsiCancel = $02;
  UcsiAckCcCi = $04;
  UcsiSetNotificationEnable = $05;
  UcsiGetCapability = $06;
  UcsiGetConnectorCapability = $07;
  UcsiGetAlternateModes = $0C;
  UcsiGetCurrentCam = $0E;
  UcsiGetPdos = $10;
  UcsiGetConnectorStatus = $12;

  UcsiAckConnectorChange = QWord(1) shl 16;
  UcsiAckCommandComplete = QWord(1) shl 17;

  UcsiNotifyCommandComplete = QWord(1) shl 16;
  UcsiNotifyError = QWord(1) shl 31;
  UcsiNotifyAll = QWord($DBE70000);
  UcsiNotifyExternalSupply = QWord(1) shl 17;
  UcsiNotifyCapabilityChange = QWord(1) shl 21;
  UcsiNotifyPowerLevelChange = QWord(1) shl 22;
  UcsiNotifyPdResetComplete = QWord(1) shl 23;
  UcsiNotifyCamChange = QWord(1) shl 24;

  UcsiFeatureAltModeDetails = $0001 shl 2;
  UcsiFeaturePdoDetails = $0001 shl 4;
  UcsiFeatureExtSupplyNotifications = $0001 shl 6;
  UcsiFeaturePdReset = $0001 shl 7;

  UcsiAttributeBatteryCharging = LongWord(1) shl 1;
  UcsiAttributePowerAcSupply = LongWord(1) shl 8;

  UcsiRecipientConnector = 0;
  UcsiRecipientSop = 1;

  UcsiOpModeNone = 0;
  UcsiOpModeDefault = 1;
  UcsiOpModeBc = 2;
  UcsiOpModePd = 3;
  UcsiOpModeTypec1_5 = 4;
  UcsiOpModeTypec3_0 = 5;

  UcsiPartnerDfp = 1;
  UcsiPartnerUfp = 2;
  UcsiPartnerCable = 3;
  UcsiPartnerCableAndUfp = 4;
  UcsiPartnerDebug = 5;
  UcsiPartnerAudio = 6;

  UcsiChangeConnect = $0001 shl 14;
  UcsiChangePowerDirection = $0001 shl 12;
  UcsiChangePartner = $0001 shl 11;
  UcsiChangeCam = $0001 shl 8;
  UcsiChangeOpMode = $0001 shl 2;
  UcsiChangePowerLevel = $0001 shl 6;
  UcsiChangePdos = $0001 shl 5;

  { What a command came to (UcsiRunCommand: a length when >= 0). }
  UcsiTimedOut = -1;
  UcsiNotSupported = -2;
  UcsiFailed = -3;
  UcsiBusy = -4;
  UcsiTransportFailed = -5;

  UcsiTimeoutMilliseconds = 10000;
  UcsiPollMilliseconds = 20;
  UcsiMaximumPdos = 7;
  UcsiMaximumModes = 8;

type
  TUcsiTransport = record
    Context: Pointer;
    { Writes Command to CONTROL and tells the PPM (async_control). }
    Control: function(Context: Pointer; Command: QWord): Boolean;
    { Reads CCI (Poll: asks the PPM to bring the mailbox up to date
      first, poll_cci). }
    ReadCci: function(Context: Pointer; Poll: Boolean; out Cci: LongWord): Boolean;
    { Copies Size bytes of MESSAGE_IN. }
    ReadMessage: procedure(Context: Pointer; Data: PByte; Size: LongWord);
    { Waits up to Milliseconds; True if the PPM notified meanwhile
      (since the last Control). }
    Wait: function(Context: Pointer; Milliseconds: LongWord): Boolean;
  end;

  TUcsiMailbox = record
    Transport: TUcsiTransport;
    Version: Word;
    { Commands complete by the PPM's notification (else polled). }
    Notifications: Boolean;
    { Connectors CCI named while commands ran (bit N: connector N). }
    PendingConnectors: LongWord;
  end;

  TUcsiCapability = record
    Attributes: LongWord;
    Connectors: Byte;
    Features: Word;
    AltModes: Byte;
    BcVersion: Word;
    PdVersion: Word;
    TypecVersion: Word;
  end;

  TUcsiConnectorCapability = record
    OperationModes: Byte;
    Provider: Boolean;
    Consumer: Boolean;
    { UCSI 2.0's extended operation modes: USB4 gen 2, 3 or 4. }
    Usb4: Boolean;
  end;

  TUcsiConnectorStatus = record
    Change: Word;
    PowerOperationMode: Byte;
    Connected: Boolean;
    { PWR_DIR: the port is the source. }
    PowerSource: Boolean;
    PartnerFlags: Byte;
    PartnerType: Byte;
    RequestDataObject: LongWord;
    BatteryChargingStatus: Byte;
    { UCSI 1.2: the partner's PD revision (BCD), 0 before. }
    PartnerPdVersion: Word;
  end;

  TUcsiAltMode = record
    Svid: Word;
    ModeVdo: LongWord;
  end;

  { What a connector is known to have (the driver's reading). }
  TUcsiConnectorReading = record
    Capability: TUcsiConnectorCapability;
    Status: TUcsiConnectorStatus;
    PdoCount: LongInt;
    SourcePdos: array[0..UcsiMaximumPdos - 1] of LongWord;
    PartnerModeCount: LongInt;
    PartnerModes: array[0..UcsiMaximumModes - 1] of TUcsiAltMode;
    { The partner mode the connector is in (GET_CURRENT_CAM through the
      port's own modes), -1 none. }
    ActiveMode: LongInt;
  end;

{ Bits Offset..Offset+Size-1 of Data (little endian bit order, as
  bitmap_read; Size at most 64). }
function UcsiBits(Data: PByte; Offset, Size: LongWord): QWord;
{ Runs Command: the answer's length (MESSAGE_IN, at most Size bytes
  copied to Data), or a Ucsi* error. ConnectorAck: acknowledge the
  connector change too. }
function UcsiRunCommand(var Mailbox: TUcsiMailbox; Command: QWord; Data: PByte; Size: LongWord;
  ConnectorAck: Boolean): LongInt;
{ PPM_RESET until CCI says reset complete (ucsi_reset_ppm). }
function UcsiResetPpm(var Mailbox: TUcsiMailbox): Boolean;
function UcsiConnectorCommand(Command: Byte; Connector: LongWord): QWord;
{ ucsi_get_supported_notifications. }
function UcsiSupportedNotifications(constref Capability: TUcsiCapability; Version: Word): QWord;

procedure DecodeUcsiCapability(Data: PByte; out Capability: TUcsiCapability);
procedure DecodeUcsiConnectorCapability(Data: PByte; Version: Word; out Capability: TUcsiConnectorCapability);
procedure DecodeUcsiConnectorStatus(Data: PByte; Version: Word; out Status: TUcsiConnectorStatus);

{ The PD objects' fields (include/linux/usb/pd.h). }
function PdoIsFixed(Pdo: LongWord): Boolean;
function PdoFixedMillivolts(Pdo: LongWord): LongWord;
function PdoMaximumMilliamps(Pdo: LongWord): LongWord;
function RdoPosition(Rdo: LongWord): LongWord;
function RdoOperatingMilliamps(Rdo: LongWord): LongWord;
function RdoMaximumMilliamps(Rdo: LongWord): LongWord;

{ The port's state for the class (Capability: the PPM's, for the
  revisions). }
procedure UcsiPortState(constref Capability: TUcsiCapability; constref Reading: TUcsiConnectorReading;
  out State: TTypecPortState);
{ ucsi/psy.c's values: online when a partner supplies the port. }
procedure UcsiSupplyValues(constref Capability: TUcsiCapability; constref Reading: TUcsiConnectorReading;
  out Values: TPowerSupplyValues);

implementation

uses
  Runtime.Memory;

function UcsiBits(Data: PByte; Offset, Size: LongWord): QWord;
var
  Index: LongInt;
  Bit: LongWord;
begin
  Result := 0;
  for Index := LongInt(Size) - 1 downto 0 do
  begin
    Bit := Offset + LongWord(Index);
    Result := (Result shl 1) or ((Data[Bit div 8] shr (Bit mod 8)) and 1);
  end;
end;

function UcsiConnectorCommand(Command: Byte; Connector: LongWord): QWord;
begin
  Result := QWord(Command) or (QWord(Connector and $7F) shl 16);
end;

procedure NoteConnector(var Mailbox: TUcsiMailbox; Cci: LongWord);
var
  Connector: LongWord;
begin
  if (Cci and UcsiCciBusy) <> 0 then
    Exit;
  Connector := (Cci shr 1) and $7F;
  if (Connector > 0) and (Connector < 32) then
    Mailbox.PendingConnectors := Mailbox.PendingConnectors or (LongWord(1) shl Connector);
end;

{ CCI until one of Done's bits (or busy), or the time is up. }
function WaitFor(var Mailbox: TUcsiMailbox; Done: LongWord; out Cci: LongWord): LongInt;
var
  Waited: LongWord;
begin
  Waited := 0;
  Cci := 0;
  if Mailbox.Notifications then
  begin
    { ucsi_notify_common completes on command or acknowledge complete
      only (a busy CCI is ignored): the run then reads CCI. }
    while Waited < UcsiTimeoutMilliseconds do
    begin
      if Mailbox.Transport.Wait(Mailbox.Transport.Context, UcsiPollMilliseconds) then
      begin
        if not Mailbox.Transport.ReadCci(Mailbox.Transport.Context, False, Cci) then
          Exit(UcsiTransportFailed);
        NoteConnector(Mailbox, Cci);
        if ((Cci and UcsiCciBusy) = 0) and ((Cci and Done) <> 0) then
          Exit(0);
      end;
      Inc(Waited, UcsiPollMilliseconds);
    end;
    Exit(UcsiTimedOut);
  end;
  while True do
  begin
    if not Mailbox.Transport.ReadCci(Mailbox.Transport.Context, True, Cci) then
      Exit(UcsiTransportFailed);
    NoteConnector(Mailbox, Cci);
    if ((Cci and Done) <> 0) or ((Cci and UcsiCciBusy) <> 0) then
      Exit(0);
    if Waited >= UcsiTimeoutMilliseconds then
      Exit(UcsiTimedOut);
    Mailbox.Transport.Wait(Mailbox.Transport.Context, UcsiPollMilliseconds);
    Inc(Waited, UcsiPollMilliseconds);
  end;
end;

{ ucsi_sync_control_common. }
function SyncControl(var Mailbox: TUcsiMailbox; Command: QWord; out Cci: LongWord): LongInt;
var
  Done: LongWord;
begin
  Cci := 0;
  if (Command and $FF) = UcsiAckCcCi then
    Done := UcsiCciAckComplete
  else
    Done := UcsiCciCommandComplete;
  if not Mailbox.Transport.Control(Mailbox.Transport.Context, Command) then
    Exit(UcsiTransportFailed);
  Result := WaitFor(Mailbox, Done, Cci);
end;

function UcsiRunCommand(var Mailbox: TUcsiMailbox; Command: QWord; Data: PByte; Size: LongWord;
  ConnectorAck: Boolean): LongInt;
var
  Cci: LongWord;
  AckCci: LongWord;
  Outcome: LongInt;
  Ack: QWord;
  Length: LongWord;
begin
  Result := SyncControl(Mailbox, Command, Cci);
  if (Cci and UcsiCciBusy) <> 0 then
  begin
    SyncControl(Mailbox, UcsiCancel, AckCci);
    Exit(UcsiBusy);
  end;
  if Result < 0 then
    Exit;
  if (Cci and UcsiCciCommandComplete) = 0 then
    Exit(UcsiFailed);
  Length := (Cci shr 8) and $FF;
  if (Cci and UcsiCciNotSupported) <> 0 then
    Outcome := UcsiNotSupported
  else if (Cci and UcsiCciError) <> 0 then
    Outcome := UcsiFailed
  else
  begin
    Outcome := LongInt(Length);
    if (Data <> nil) and (Size > 0) then
      Mailbox.Transport.ReadMessage(Mailbox.Transport.Context, Data, Size);
  end;
  { Not the connector change when the command failed. }
  Ack := UcsiAckCcCi or UcsiAckCommandComplete;
  if ConnectorAck and (Outcome >= 0) then
    Ack := Ack or UcsiAckConnectorChange;
  Result := SyncControl(Mailbox, Ack, AckCci);
  if Result < 0 then
    Exit;
  Result := Outcome;
end;

function UcsiResetPpm(var Mailbox: TUcsiMailbox): Boolean;
var
  Cci: LongWord;
  Waited: LongWord;
begin
  Result := False;
  if not Mailbox.Transport.ReadCci(Mailbox.Transport.Context, True, Cci) then
    Exit;
  { A reset complete left from before: cleared by a command first. }
  if (Cci and UcsiCciResetComplete) <> 0 then
  begin
    if not Mailbox.Transport.Control(Mailbox.Transport.Context, UcsiSetNotificationEnable) then
      Exit;
    WaitFor(Mailbox, UcsiCciCommandComplete, Cci);
  end;
  if not Mailbox.Transport.Control(Mailbox.Transport.Context, UcsiPpmReset) then
    Exit;
  Waited := 0;
  repeat
    if Waited >= UcsiTimeoutMilliseconds then
      Exit;
    Mailbox.Transport.Wait(Mailbox.Transport.Context, UcsiPollMilliseconds);
    Inc(Waited, UcsiPollMilliseconds);
    if not Mailbox.Transport.ReadCci(Mailbox.Transport.Context, True, Cci) then
      Exit;
    { Still doing something else: reset again. }
    if (Cci and not UcsiCciResetComplete) <> 0 then
      if not Mailbox.Transport.Control(Mailbox.Transport.Context, UcsiPpmReset) then
        Exit;
  until (Cci and UcsiCciResetComplete) <> 0;
  Mailbox.PendingConnectors := 0;
  Result := True;
end;

function UcsiSupportedNotifications(constref Capability: TUcsiCapability; Version: Word): QWord;
begin
  Result := UcsiNotifyAll;
  if (Capability.Features and UcsiFeatureAltModeDetails) = 0 then
    Result := Result and not UcsiNotifyCamChange;
  if (Capability.Features and UcsiFeaturePdoDetails) = 0 then
    Result := Result and not (UcsiNotifyPowerLevelChange or UcsiNotifyCapabilityChange);
  if (Capability.Features and UcsiFeatureExtSupplyNotifications) = 0 then
    Result := Result and not UcsiNotifyExternalSupply;
  if (Capability.Features and UcsiFeaturePdReset) = 0 then
    Result := Result and not UcsiNotifyPdResetComplete;
  { UCSI 2.0's further notifications are not asked for (not used). }
  if Version > UcsiVersion1_2 then
    Result := Result or (QWord(1) shl 32);
end;

procedure DecodeUcsiCapability(Data: PByte; out Capability: TUcsiCapability);
begin
  Capability.Attributes := LongWord(UcsiBits(Data, 0, 32));
  Capability.Connectors := Byte(UcsiBits(Data, 32, 8)) and $7F;
  Capability.Features := Word(UcsiBits(Data, 40, 16));
  Capability.AltModes := Byte(UcsiBits(Data, 64, 8));
  Capability.BcVersion := Word(UcsiBits(Data, 80, 16));
  Capability.PdVersion := Word(UcsiBits(Data, 96, 16));
  Capability.TypecVersion := Word(UcsiBits(Data, 112, 16));
end;

procedure DecodeUcsiConnectorCapability(Data: PByte; Version: Word; out Capability: TUcsiConnectorCapability);
begin
  Capability.OperationModes := Byte(UcsiBits(Data, 0, 8));
  Capability.Provider := UcsiBits(Data, 8, 1) <> 0;
  Capability.Consumer := UcsiBits(Data, 9, 1) <> 0;
  Capability.Usb4 := (Version >= UcsiVersion2_0) and
    ((UcsiBits(Data, 14, 1) <> 0) or (UcsiBits(Data, 17, 1) <> 0) or (UcsiBits(Data, 18, 1) <> 0));
end;

procedure DecodeUcsiConnectorStatus(Data: PByte; Version: Word; out Status: TUcsiConnectorStatus);
begin
  Status.Change := Word(UcsiBits(Data, 0, 16));
  Status.PowerOperationMode := Byte(UcsiBits(Data, 16, 3));
  Status.Connected := UcsiBits(Data, 19, 1) <> 0;
  Status.PowerSource := UcsiBits(Data, 20, 1) <> 0;
  Status.PartnerFlags := Byte(UcsiBits(Data, 21, 8));
  Status.PartnerType := Byte(UcsiBits(Data, 29, 3));
  Status.RequestDataObject := LongWord(UcsiBits(Data, 32, 32));
  Status.BatteryChargingStatus := Byte(UcsiBits(Data, 64, 2));
  if Version >= UcsiVersion1_2 then
    Status.PartnerPdVersion := Word(UcsiBits(Data, 70, 16))
  else
    Status.PartnerPdVersion := 0;
end;

function PdoIsFixed(Pdo: LongWord): Boolean;
begin
  Result := (Pdo shr 30) = 0;
end;

function PdoFixedMillivolts(Pdo: LongWord): LongWord;
begin
  Result := ((Pdo shr 10) and $3FF) * 50;
end;

function PdoMaximumMilliamps(Pdo: LongWord): LongWord;
begin
  Result := (Pdo and $3FF) * 10;
end;

function RdoPosition(Rdo: LongWord): LongWord;
begin
  Result := (Rdo shr 28) and 7;
end;

function RdoOperatingMilliamps(Rdo: LongWord): LongWord;
begin
  Result := ((Rdo shr 10) and $3FF) * 10;
end;

function RdoMaximumMilliamps(Rdo: LongWord): LongWord;
begin
  Result := (Rdo and $3FF) * 10;
end;

{ The contract's voltage (psy.c's voltage_now), 0 if none. }
function ContractMillivolts(constref Reading: TUcsiConnectorReading): LongWord;
var
  Position: LongWord;
begin
  Result := 0;
  case Reading.Status.PowerOperationMode of
    UcsiOpModePd:
      begin
        Position := RdoPosition(Reading.Status.RequestDataObject);
        if (Position > 0) and (LongInt(Position) <= Reading.PdoCount) then
          Result := PdoFixedMillivolts(Reading.SourcePdos[Position - 1]);
      end;
    UcsiOpModeTypec3_0, UcsiOpModeTypec1_5, UcsiOpModeBc, UcsiOpModeDefault:
      Result := 5000;
  end;
end;

procedure UcsiPortState(constref Capability: TUcsiCapability; constref Reading: TUcsiConnectorReading;
  out State: TTypecPortState);
var
  Status: TUcsiConnectorStatus;
  Index: LongInt;
begin
  ZeroMemory(@State, SizeOf(State));
  Status := Reading.Status;
  State.DualPower := Reading.Capability.Provider and Reading.Capability.Consumer;
  { OPMODE_DRP (bit 2): a dual role data port. }
  State.DualData := (Reading.Capability.OperationModes and $04) <> 0;
  State.Connected := Status.Connected;
  if Status.Connected then
    State.PowerSource := Status.PowerSource
  else
    State.PowerSource := Reading.Capability.Provider and not Reading.Capability.Consumer;
  { ucsi_partner_change: the data role from what the partner is. }
  case Status.PartnerType of
    UcsiPartnerUfp, UcsiPartnerCableAndUfp: State.DataHost := True;
    UcsiPartnerDfp: State.DataHost := False;
  else
    State.DataHost := (Reading.Capability.OperationModes and $05) <> 0;
  end;
  if not Status.Connected then
    State.DataHost := (Reading.Capability.OperationModes and $05) <> 0;
  case Status.PartnerType of
    UcsiPartnerAudio: State.Accessory := TypecAccessoryAudio;
    UcsiPartnerDebug: State.Accessory := TypecAccessoryDebug;
  end;
  State.PdCapable := Status.Connected and (Status.PowerOperationMode = UcsiOpModePd);
  case Status.PowerOperationMode of
    UcsiOpModePd: State.PowerOperationMode := TypecOperationPd;
    UcsiOpModeTypec1_5: State.PowerOperationMode := TypecOperation1_5A;
    UcsiOpModeTypec3_0: State.PowerOperationMode := TypecOperation3_0A;
  else
    State.PowerOperationMode := TypecOperationDefault;
  end;
  { The partner flags: USB (bit 0), USB4 gen 3 and gen 4 (bits 2, 3). }
  if (Status.PartnerFlags and $0C) <> 0 then
    State.UsbMode := TypecUsbMode4
  else if ((Status.PartnerFlags and $01) <> 0) and ((Reading.Capability.OperationModes and $40) <> 0) then
    State.UsbMode := TypecUsbMode3
  else
    State.UsbMode := TypecUsbMode2;
  if State.PdCapable then
  begin
    State.VoltageMillivolts := ContractMillivolts(Reading);
    State.CurrentMilliamps := RdoOperatingMilliamps(Status.RequestDataObject);
    State.MaximumMilliwatts := QWord(State.VoltageMillivolts) * RdoMaximumMilliamps(Status.RequestDataObject) div
      1000;
  end;
  State.Orientation := TypecOrientationUnknown;
  if Status.Connected then
    for Index := 0 to Reading.PartnerModeCount - 1 do
      if State.ModeCount < MaximumTypecModes then
      begin
        State.ModeSvids[State.ModeCount] := Reading.PartnerModes[Index].Svid;
        { typec's mode: the partner's modes count from 1 per SVID. }
        State.ModeNumbers[State.ModeCount] := 1;
        State.ModeActive[State.ModeCount] := Index = Reading.ActiveMode;
        Inc(State.ModeCount);
      end;
  State.TypecRevision := Capability.TypecVersion;
  if State.PdCapable and (Status.PartnerPdVersion <> 0) then
    State.PdRevision := Status.PartnerPdVersion
  else
    State.PdRevision := Capability.PdVersion;
end;

procedure UcsiSupplyValues(constref Capability: TUcsiCapability; constref Reading: TUcsiConnectorReading;
  out Values: TPowerSupplyValues);
var
  Status: TUcsiConnectorStatus;
  Index: LongInt;
  Maximum: LongWord;
  Current: LongWord;
begin
  ClearPowerSupplyValues(Values);
  Status := Reading.Status;
  SetPowerValue(Values, PowerOnline, Ord(Status.Connected and not Status.PowerSource));
  if Status.Connected and (Status.PowerOperationMode = UcsiOpModePd) then
    SetPowerValue(Values, PowerUsbType, PowerSupplyUsbPd)
  else
    SetPowerValue(Values, PowerUsbType, PowerSupplyUsbC);
  { voltage_max: the highest fixed source PDO; 5 V without PD. }
  Maximum := 0;
  case Status.PowerOperationMode of
    UcsiOpModePd:
      for Index := 0 to Reading.PdoCount - 1 do
        if PdoIsFixed(Reading.SourcePdos[Index]) and (PdoFixedMillivolts(Reading.SourcePdos[Index]) > Maximum) then
          Maximum := PdoFixedMillivolts(Reading.SourcePdos[Index]);
    UcsiOpModeTypec3_0, UcsiOpModeTypec1_5, UcsiOpModeBc, UcsiOpModeDefault:
      Maximum := 5000;
  end;
  SetPowerValue(Values, PowerVoltageMax, Int64(Maximum) * 1000);
  SetPowerValue(Values, PowerVoltageNow, Int64(ContractMillivolts(Reading)) * 1000);
  { current_max. }
  Current := 0;
  if Status.Connected then
    case Status.PowerOperationMode of
      UcsiOpModePd:
        for Index := 0 to Reading.PdoCount - 1 do
          if PdoIsFixed(Reading.SourcePdos[Index]) and (PdoMaximumMilliamps(Reading.SourcePdos[Index]) > Current) then
            Current := PdoMaximumMilliamps(Reading.SourcePdos[Index]);
      UcsiOpModeTypec1_5: Current := 1500;
      UcsiOpModeTypec3_0: Current := 3000;
    else
      Current := 100;
    end;
  SetPowerValue(Values, PowerCurrentMax, Int64(Current) * 1000);
  if Status.PowerOperationMode = UcsiOpModePd then
    SetPowerValue(Values, PowerCurrentNow, Int64(RdoOperatingMilliamps(Status.RequestDataObject)) * 1000)
  else
    SetPowerValue(Values, PowerCurrentNow, 0);
  if (Capability.Attributes and (UcsiAttributePowerAcSupply or UcsiAttributeBatteryCharging)) <> 0 then
    SetPowerValue(Values, PowerScope, PowerSupplyScopeSystem)
  else
    SetPowerValue(Values, PowerScope, PowerSupplyScopeDevice);
end;

end.
