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

  Every command waits at most 2 s (the command timer), so the open ends
  in bounded time: a command that must work and is not answered, fails
  or gives an answer Linux refuses ends it with Message naming the
  stage and the command; a timeout that had the transport reset the
  controller ends it too (the setup starts over). Message says what is
  being done meanwhile ('initializing the controller', 'powering on').

  The log has each stage's end, and the command that ended the open:

    [bluetooth] init stage 1: 4 commands
    [bluetooth] init stage 2: 18 commands
    [bluetooth] init stage 3: 15 commands
    [bluetooth] init stage 4: 9 commands
    [bluetooth] Microsoft extension: 1 commands
    [bluetooth] powering on: 6 commands
    [bluetooth] init stage 2: Read Buffer Size (1005h) was not answered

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

type
  { Why a command of the open did not go. }
  TCommandOutcome = (CommandDone, CommandNotAnswered, CommandFailed, CommandRefused);

  { A text built for the log and the controller's Message. }
  TSetupText = record
    Text: array[0..95] of Char;
    Length: Integer;
  end;

procedure StartText(out Text: TSetupText; Start: PChar);
begin
  Text.Length := 0;
  Text.Text[0] := #0;
  while (Start <> nil) and (Start^ <> #0) and (Text.Length < High(Text.Text)) do
  begin
    Text.Text[Text.Length] := Start^;
    Inc(Text.Length);
    Inc(Start);
  end;
  Text.Text[Text.Length] := #0;
end;

procedure AddText(var Text: TSetupText; More: PChar);
begin
  while (More <> nil) and (More^ <> #0) and (Text.Length < High(Text.Text)) do
  begin
    Text.Text[Text.Length] := More^;
    Inc(Text.Length);
    Inc(More);
  end;
  Text.Text[Text.Length] := #0;
end;

procedure AddHex(var Text: TSetupText; Value: LongWord; Digits: Integer);
const
  HexDigits: PChar = '0123456789ABCDEF';
var
  Digit: array[0..8] of Char;
  Index: Integer;
begin
  if Digits > 8 then
    Digits := 8;
  for Index := Digits - 1 downto 0 do
  begin
    Digit[Index] := HexDigits[Value and $F];
    Value := Value shr 4;
  end;
  Digit[Digits] := 'h';
  Digit[Digits + 1] := #0;
  AddText(Text, @Digit[0]);
end;

procedure WriteText(const Text: TSetupText);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWriteLine(@Text.Text[0]);
  DebugEndMessage;
end;

{ What a stage of the open is called (log and Message). }
function StageName(Stage: Integer): PChar;
begin
  case Stage of
    1: Result := 'init stage 1';
    2: Result := 'init stage 2';
    3: Result := 'init stage 3';
    4: Result := 'init stage 4';
    5: Result := 'Microsoft extension';
  else
    Result := 'powering on';
  end;
end;

{ A command of Stage that did not go: the log line, and Message when it
  ends the open. }
procedure ReportFailedCommand(Controller: PBluetoothController; Stage: Integer; Opcode: Word;
  Outcome: TCommandOutcome; Status: Byte; EndsOpen: Boolean);
var
  Text: TSetupText;
begin
  StartText(Text, StageName(Stage));
  AddText(Text, ': ');
  AddText(Text, InitCommandName(Opcode));
  AddText(Text, ' (');
  AddHex(Text, Opcode, 4);
  AddText(Text, ')');
  case Outcome of
    CommandNotAnswered:
      AddText(Text, ' was not answered');
    CommandFailed:
      begin
        AddText(Text, ' failed: status ');
        AddHex(Text, Status, 2);
      end;
  else
    AddText(Text, ': the answer is not usable');
  end;
  if Controller^.ResetDuringSetup then
    AddText(Text, '; the controller was reset');
  WriteText(Text);
  if EndsOpen then
    SetControllerText(Controller^.Message, @Text.Text[0]);
end;

{ Runs Command (and takes in its answer). }
function RunInitCommand(Controller: PBluetoothController; const Command: TInitCommand; Reply: PByte;
  out ReplyLength: LongWord; out Status: Byte): TCommandOutcome;
begin
  Controller^.CoreReset := Command.Opcode = OpReset;
  Status := RunControllerCommand(Controller, Command.Opcode, @Command.Parameters[0], Command.Length, Reply,
    ReplyCapacity, ReplyLength, CommandTimeoutMilliseconds);
  Controller^.CoreReset := False;
  if (ReplyLength = 0) and (Status = $FF) then
    Result := CommandNotAnswered
  else if Status <> HciSuccess then
    Result := CommandFailed
  else if ReplyLength = 0 then
    Result := CommandRefused
  else if not AbsorbInitReply(Controller^.Init, Command, Reply, ReplyLength) then
    Result := CommandRefused
  else
    Result := CommandDone;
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
  begin
    if Controller^.Gone or Controller^.ResetDuringSetup then
      Exit;
    RunControllerCommand(Controller, OpReadLocalCodecCapabilities, @Reads.Items[Index][0], 7, @Answer[0],
      SizeOf(Answer), AnswerLength, CommandTimeoutMilliseconds);
  end;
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

procedure WriteStageDone(Stage, Sent: Integer);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite(StageName(Stage));
  DebugWrite(': ');
  DebugWriteDecimal(Sent);
  DebugWriteLine(' commands');
  DebugEndMessage;
end;

{ Runs the steps First to Last; False if one that must work failed (or
  did not answer), the controller was reset after a command timed out,
  or it went away. Each stage's end is logged, and the failing command
  (Message too when it ends the open). Every command waits at most
  CommandTimeoutMilliseconds, so the steps end in bounded time. }
function RunSteps(Controller: PBluetoothController; First, Last: TInitStep; Reply: PByte): Boolean;
var
  Step: TInitStep;
  Command: TInitCommand;
  ReplyLength: LongWord;
  Outcome: TCommandOutcome;
  Status: Byte;
  SspWritten: Boolean;
  Stage, Sent: Integer;
begin
  Result := False;
  SspWritten := False;
  Stage := InitStepStage(First);
  Sent := 0;
  for Step := First to Last do
  begin
    if Controller^.Gone then
    begin
      SetControllerText(Controller^.Message, 'the controller went away');
      Exit;
    end;
    if InitStepStage(Step) <> Stage then
    begin
      WriteStageDone(Stage, Sent);
      Stage := InitStepStage(Step);
      Sent := 0;
    end;
    { Secure Connections support goes with Simple Pairing Mode only. }
    if (Step = StepPowerWriteScSupport) and not SspWritten then
      Continue;
    repeat
      if not PlanInitStep(Step, Controller^.Init, Command) then
        Break;
      Inc(Sent);
      Outcome := RunInitCommand(Controller, Command, Reply, ReplyLength, Status);
      if Outcome = CommandDone then
      begin
        KeepReply(Controller, Command.Opcode, Reply, ReplyLength);
        if Step = StepPowerWriteSspMode then
          SspWritten := True;
        if Step = StepReadLocalCodecs then
          ReadCodecCapabilities(Controller, Command.Opcode = OpReadLocalCodecsV2, Reply, ReplyLength);
      end
      else if Command.MustSucceed or Controller^.ResetDuringSetup then
      begin
        ReportFailedCommand(Controller, Stage, Command.Opcode, Outcome, Status, True);
        Exit;
      end;
      { A codec capabilities read that timed out had the controller
        reset. }
      if Controller^.ResetDuringSetup then
      begin
        ReportFailedCommand(Controller, Stage, OpReadLocalCodecCapabilities, CommandNotAnswered, $FF, True);
        Exit;
      end;
    until not InitStepRepeats(Step, Controller^.Init);
  end;
  WriteStageDone(Stage, Sent);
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
  begin
    SetControllerText(Controller^.Message, 'out of memory');
    Exit;
  end;
  SetHostSettings(Controller);
  ZeroMemory(@Controller^.InFlight, SizeOf(Controller^.InFlight));
  Controller^.SharedLeBuffers := True;
  SetSetupMessage(Controller, 'initializing the controller');
  if (Controller^.Quirks and BluetoothQuirkInvalidAddress) <> 0 then
  begin
    { Unconfigured: Reset, Read Local Version, Read BD_ADDR. }
    if RunSteps(Controller, StepReset, StepReset, Reply) then
      if RunSteps(Controller, StepReadLocalVersion, StepReadBdAddr, Reply) then
        SetControllerText(Controller^.Message, 'the controller has no address of its own (unconfigured)');
    FreeKernelMemory(Reply);
    Exit;
  end;
  if not RunSteps(Controller, StepReset, StepLeSetDefaultPhy, Reply) then
  begin
    FreeKernelMemory(Reply);
    Exit;
  end;
  { The Microsoft extension's commands may fail: only a reset or the
    controller going away ends the open here. }
  if not RunSteps(Controller, StepMicrosoftReadFeatures, StepMicrosoftFilterEnable, Reply) then
  begin
    FreeKernelMemory(Reply);
    Exit;
  end;
  SetSetupMessage(Controller, 'powering on');
  if not RunSteps(Controller, StepPowerWriteSspMode, StepPowerEir, Reply) then
  begin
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
