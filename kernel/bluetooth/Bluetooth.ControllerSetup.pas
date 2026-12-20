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
  The standard part of opening a controller, after the vendor's
  (firmware): Bluetooth.InitSequence's steps run one by one (each sent
  only when the controller has what it needs), their answers taken in,
  then the Microsoft extension and what powering on writes. A command
  of the initialization that fails ends it, as in Linux.

  Closing (turning Bluetooth off, a hardware error): the vendor's
  shutdown (Intel: HCI Reset).

  A controller without a public address of its own (Intel's default
  one) is left unconfigured, as Linux does: only Reset, Read Local
  Version and Read BD_ADDR.

  The log line when it is done:

    [bluetooth] ready: address 8C:F8:C5:xx:xx:xx, HCI version 0Ch, manufacturer 2, subversion 2512, ACL 1021x4, LE 251x6, SCO 120x6
}
unit Bluetooth.ControllerSetup;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Controller;

const
  LocalName = 'FreePascalOS';

{ The initialization stages, the Microsoft extension and powering on;
  False (Message says why) if a command that must work failed. }
function OpenController(Controller: PBluetoothController): Boolean;
{ The vendor's shutdown. }
procedure CloseController(Controller: PBluetoothController);
{ Page scan, and inquiry scan too when discoverable. }
procedure WriteScanEnableParameters(Discoverable, Connectable: Boolean; out Value: Byte);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.InitSequence,
  Bluetooth.SdpServer,
  Bluetooth.HandsFree,
  Debug.Output;

const
  ReplyCapacity = 260;
  OpReadLocalCodecsV2 = $100D;
  OpReadLocalCodecCapabilities = $100E;
  OpLeReadBufferSizeV2 = $2060;
  { Service classes: capturing (A2DP source), audio (hands-free audio
    gateway). }
  ServiceClasses = $08 or $20;

procedure WriteScanEnableParameters(Discoverable, Connectable: Boolean; out Value: Byte);
begin
  Value := 0;
  if Connectable then
    Value := Value or 2;
  if Discoverable then
    Value := Value or 1;
end;

procedure WriteFailure(Opcode: Word; Status: Byte; ReplyLength: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Opcode ');
  DebugWriteHex(Opcode, 4);
  if ReplyLength = 0 then
    DebugWriteLine(' was not answered')
  else
  begin
    DebugWrite(' failed: status ');
    DebugWriteHex(Status, 2);
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

{ Runs Command; True if it went (status 0 and Linux takes the answer). }
function RunInitCommand(Controller: PBluetoothController; const Command: TInitCommand; Reply: PByte;
  out ReplyLength: LongWord): Boolean;
var
  Status: Byte;
begin
  Controller^.CoreReset := Command.Opcode = OpReset;
  Status := RunControllerCommand(Controller, Command.Opcode, @Command.Parameters[0], Command.Length, Reply,
    ReplyCapacity, ReplyLength, CommandTimeoutMilliseconds);
  Controller^.CoreReset := False;
  Result := (Status = HciSuccess) and (ReplyLength > 0);
  if Result then
    Result := AbsorbInitReply(Controller^.Init, Command, Reply, ReplyLength)
  else if Command.MustSucceed then
    WriteFailure(Command.Opcode, Status, ReplyLength);
end;

{ What the controller record keeps of an answer. }
procedure KeepReply(Controller: PBluetoothController; Opcode: Word; Reply: PByte; Length: LongWord);
begin
  case Opcode of
    OpReadLocalVersion:
      if Length >= 9 then
      begin
        Controller^.HciVersion := Reply[1];
        Controller^.HciRevision := ReadWordAt(@Reply[2]);
        Controller^.LmpVersion := Reply[4];
        Controller^.Manufacturer := ReadWordAt(@Reply[5]);
        Controller^.LmpSubversion := ReadWordAt(@Reply[7]);
      end;
    OpReadLocalFeatures:
      if Length >= 9 then
        Move(Reply[1], Controller^.Features[0], 8);
    OpReadLocalCommands:
      if Length >= 65 then
        Move(Reply[1], Controller^.Commands64[0], 64);
    OpReadBdAddr:
      if Length >= 7 then
        Move(Reply[1], Controller^.Address[0], 6);
    OpReadBufferSize:
      if Length >= 8 then
      begin
        Controller^.AclMaximumLength := ReadWordAt(@Reply[1]);
        Controller^.ScoMaximumLength := Reply[3];
        Controller^.AclTotal := ReadWordAt(@Reply[4]);
        Controller^.ScoTotal := ReadWordAt(@Reply[6]);
        { Linux counts no SCO buffers without Read Voice Setting. }
        if (Controller^.Init.Commands[9] and $04) = 0 then
          Controller^.ScoTotal := 0;
        Controller^.AclCredits := Controller^.AclTotal;
        Controller^.ScoCredits := Controller^.ScoTotal;
      end;
    OpLeReadBufferSize, OpLeReadBufferSizeV2:
      if Length >= 4 then
      begin
        Controller^.LeMaximumLength := ReadWordAt(@Reply[1]);
        Controller^.LeTotal := Reply[3];
        Controller^.SharedLeBuffers := (Controller^.LeMaximumLength = 0) or (Controller^.LeTotal = 0);
        Controller^.LeCredits := Controller^.LeTotal;
      end;
  end;
end;

{ After Read Local Supported Codecs: each codec's capabilities per
  transport; failures only logged. }
procedure ReadCodecCapabilities(Controller: PBluetoothController; Version2: Boolean; Reply: PByte;
  ReplyLength: LongWord);
var
  Reads: TCodecCapabilitiesRead;
  Index: Integer;
  Answer: array[0..63] of Byte;
  AnswerLength: LongWord;
begin
  if not PlanCodecCapabilities(Controller^.Init, Version2, Reply, ReplyLength, Reads) then
    Exit;
  for Index := 0 to Reads.Count - 1 do
    RunControllerCommand(Controller, OpReadLocalCodecCapabilities, @Reads.Items[Index][0], 7, @Answer[0],
      SizeOf(Answer), AnswerLength, CommandTimeoutMilliseconds);
end;

procedure WriteReady(Controller: PBluetoothController);
var
  Index: Integer;
begin
  { Our gateway record says whether wideband speech can be had. }
  if WidebandSpeechAvailable then
    SetSdpGatewayFeatures(GatewayFeatureWidebandSpeech)
  else
    SetSdpGatewayFeatures(0);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('ready: address ');
  for Index := 5 downto 0 do
  begin
    DebugWriteHex(Controller^.Address[Index], 2);
    if Index > 0 then
      DebugWrite(':');
  end;
  DebugWrite(', HCI version ');
  DebugWriteHex(Controller^.HciVersion, 2);
  DebugWrite('h, manufacturer ');
  DebugWriteDecimal(Controller^.Manufacturer);
  DebugWrite(', subversion ');
  DebugWriteHex(Controller^.LmpSubversion, 4);
  DebugWrite(', ACL ');
  DebugWriteDecimal(Controller^.AclMaximumLength);
  DebugWrite('x');
  DebugWriteDecimal(Controller^.AclTotal);
  if Controller^.SharedLeBuffers then
    DebugWrite(', LE shares them')
  else
  begin
    DebugWrite(', LE ');
    DebugWriteDecimal(Controller^.LeMaximumLength);
    DebugWrite('x');
    DebugWriteDecimal(Controller^.LeTotal);
  end;
  DebugWrite(', SCO ');
  DebugWriteDecimal(Controller^.ScoMaximumLength);
  DebugWrite('x');
  DebugWriteDecimal(Controller^.ScoTotal);
  if Controller^.Init.MicrosoftAvailable then
    DebugWrite(', MSFT extension');
  DebugWriteLine('');
  DebugEndMessage;
end;

{ Runs the steps First to Last; False if one that must work failed. }
function RunSteps(Controller: PBluetoothController; First, Last: TInitStep; Reply: PByte): Boolean;
var
  Step: TInitStep;
  Command: TInitCommand;
  ReplyLength: LongWord;
  Ok, SspWritten: Boolean;
begin
  Result := False;
  SspWritten := False;
  for Step := First to Last do
  begin
    if Controller^.Gone then
      Exit;
    { Secure Connections support goes with Simple Pairing Mode only. }
    if (Step = StepPowerWriteScSupport) and not SspWritten then
      Continue;
    repeat
      if not PlanInitStep(Step, Controller^.Init, Command) then
        Break;
      Ok := RunInitCommand(Controller, Command, Reply, ReplyLength);
      if Ok then
      begin
        KeepReply(Controller, Command.Opcode, Reply, ReplyLength);
        if Step = StepPowerWriteSspMode then
          SspWritten := True;
        if Step = StepReadLocalCodecs then
          ReadCodecCapabilities(Controller, Command.Opcode = OpReadLocalCodecsV2, Reply, ReplyLength);
      end
      else if Command.MustSucceed then
        Exit;
    until not InitStepRepeats(Step, Controller^.Init);
  end;
  Result := True;
end;

procedure SetHostSettings(Controller: PBluetoothController);
var
  Index: Integer;
  Name: PChar;
begin
  StartInitState(Controller^.Init);
  Controller^.Init.MicrosoftOpcode := Controller^.MicrosoftOpcode;
  if (Controller^.Quirks and BluetoothQuirkBrokenLeCoded) <> 0 then
    Controller^.Init.Quirks := Controller^.Init.Quirks or InitQuirkBrokenLeCoded;
  { Wideband speech only where the vendor says the controller has it. }
  Controller^.Init.WidebandSpeechEnabled := (Controller^.Quirks and BluetoothQuirkWidebandSpeech) <> 0;
  Controller^.Init.Discoverable := Controller^.Discoverable;
  Controller^.Init.WantedClass[2] := ServiceClasses;
  ZeroMemory(@Controller^.Init.Name, SizeOf(Controller^.Init.Name));
  Name := LocalName;
  Index := 0;
  while Name[Index] <> #0 do
  begin
    Controller^.Init.Name[Index] := Name[Index];
    Inc(Index);
  end;
  Controller^.Init.UuidCount := 2;
  Controller^.Init.Uuids[0] := $110A;
  Controller^.Init.Uuids[1] := $111F;
end;

function OpenController(Controller: PBluetoothController): Boolean;
var
  Reply: PByte;
begin
  Result := False;
  Reply := AllocateKernelMemory(ReplyCapacity);
  if Reply = nil then
    Exit;
  SetHostSettings(Controller);
  ZeroMemory(@Controller^.InFlight, SizeOf(Controller^.InFlight));
  Controller^.SharedLeBuffers := True;
  if (Controller^.Quirks and BluetoothQuirkInvalidAddress) <> 0 then
  begin
    { Unconfigured: Reset, Read Local Version, Read BD_ADDR. }
    if RunSteps(Controller, StepReset, StepReset, Reply) then
      RunSteps(Controller, StepReadLocalVersion, StepReadBdAddr, Reply);
    SetControllerText(Controller^.Message, 'the controller has no address of its own (unconfigured)');
    FreeKernelMemory(Reply);
    Exit;
  end;
  if not RunSteps(Controller, StepReset, StepLeSetDefaultPhy, Reply) then
  begin
    SetControllerText(Controller^.Message, 'the controller''s initialization failed');
    FreeKernelMemory(Reply);
    Exit;
  end;
  RunSteps(Controller, StepMicrosoftReadFeatures, StepMicrosoftFilterEnable, Reply);
  if not RunSteps(Controller, StepPowerWriteSspMode, StepPowerEir, Reply) then
  begin
    SetControllerText(Controller^.Message, 'the controller could not be powered on');
    FreeKernelMemory(Reply);
    Exit;
  end;
  FreeKernelMemory(Reply);
  Controller^.Powered := True;
  WriteReady(Controller);
  Result := True;
end;

procedure CloseController(Controller: PBluetoothController);
begin
  if Assigned(Controller^.VendorShutdown) then
    Controller^.VendorShutdown(Controller);
  Controller^.Powered := False;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWriteLine('closed');
  DebugEndMessage;
end;

end.
