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
  PS/2 mice: the PS/2 controller's second port (IRQ 12).

  Setting the mouse up: the port enabled (its clock and interrupt in the
  controller's configuration), the mouse reset and given its defaults,
  then the IntelliMouse knock (sample rates 200, 100, 80): a mouse that
  answers it with id 3 has a wheel and sends four bytes a packet instead
  of three. Then data reporting on.

  A packet: buttons and the signs of the motion in the first byte (bit 3
  always set, which keeps the packets in step), X and Y motion in the
  next two (Y up positive), the wheel in the fourth (four bits, signed,
  positive towards the user). Each becomes input events: motion (right
  and down positive), a button event per change, wheel steps (positive
  away from the user).

  A mouse with a wheel is then knocked again for the IntelliMouse
  Explorer protocol (sample rates 200, 200, 80): one that answers id 4
  has five buttons and a tilting wheel. Its fourth byte is then, by its
  top two bits: 00 or 11, the wheel in four bits (as before) and buttons
  4 and 5 in bits 4 and 5; 10, the wheel in six bits; 01, a sideways
  step in six bits (positive to the right), sent as InputEventWheel with
  Code 1 (WheelHorizontal).
}
unit Drivers.Ps2Mouse;

{$mode objfpc}

interface

{ Sets up the mouse on the PS/2 controller's second port, if there is
  one. Call after the keyboard's driver (which configures the
  controller). }
function InitializePs2Mouse: Boolean;
{ The same, for the input start stage. }
procedure StartPs2Mouse;

{ The i8042 driver's mouse node (Drivers.Ps2Nodes;
  docs/architecture/stop-and-start.md). }
function Ps2MouseIsPresent: Boolean;
{ The second port off and its interrupt disconnected, the buttons held
  released; its input source stays. Passive level. }
procedure StopPs2Mouse;
{ The mouse set up again (reset, wheel, reporting), its interrupt
  connected. }
function RestartPs2Mouse: Boolean;
{ The input class hold's routine: the buttons held released. }
procedure ReleasePs2Buttons(Context: Pointer);

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.Arch.TrapFrame,
  Hal.PortIo,
  Io.InterruptRouting,
  Io.InputEvents,
  Io.PowerManagement,
  Kernel.Arch.Cpu,
  Debug.Output,
  Drivers.Ps2Controller;

const
  MouseIrq = 12;

  MouseReset = $FF;
  MouseSetDefaults = $F6;
  MouseSetSampleRate = $F3;
  MouseGetId = $F2;
  MouseEnableReporting = $F4;
  MouseSelfTestPassed = $AA;
  MouseIdWithWheel = 3;
  MouseIdExplorer = 4;
  PacketFourth = $10;
  PacketFifth = $20;

  PacketAlwaysSet = $08;
  PacketLeft = $01;
  PacketRight = $02;
  PacketMiddle = $04;
  PacketXNegative = $10;
  PacketYNegative = $20;
  PacketOverflow = $C0;
  MaximumBytesPerInterrupt = 32;

var
  Source: Word;
  PacketSize: Integer;
  Packet: array[0..3] of Byte;
  PacketFill: Integer;
  ButtonsHeld: Byte;
  HasWheel: Boolean;
  IsExplorer: Boolean;
  MousePresent: Boolean;
  { Its driver stopped: a resume leaves the port off. }
  MouseStopped: Boolean;

{ --- Packets -------------------------------------------------------------- }

procedure SendEvent(Kind: Word; Code: LongWord; Value, X, Y: LongInt);
var
  Event: TAbiInputEvent;
begin
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := Kind;
  Event.Source := Source;
  Event.Code := Code;
  Event.Value := Value;
  Event.X := X;
  Event.Y := Y;
  AddInputEvent(Event);
end;

procedure ReportButton(Mask: Byte; Button: LongWord; Held: Byte);
begin
  if ((Held xor ButtonsHeld) and Mask) = 0 then
    Exit;
  if (Held and Mask) <> 0 then
    SendEvent(InputEventButton, Button, 1, 0, 0)
  else
    SendEvent(InputEventButton, Button, 0, 0, 0);
end;

{ A six-bit signed value from the fourth byte's low bits. }
function SixBits(Value: Byte): LongInt;
begin
  Result := Value and $1F;
  if (Value and $20) <> 0 then
    Result := Result - 32;
end;

{ The Explorer protocol's fourth byte; Held: the first byte's buttons. }
procedure HandleExplorerByte(Held: Byte);
var
  Value: Byte;
  Steps: LongInt;
begin
  Value := Packet[3];
  case Value and $C0 of
    $80:
      begin
        Steps := -SixBits(Value);
        if Steps <> 0 then
          SendEvent(InputEventWheel, 0, Steps, 0, 0);
      end;
    $40:
      begin
        Steps := SixBits(Value);
        if Steps <> 0 then
          SendEvent(InputEventWheel, 1, Steps, 0, 0);
      end;
  else
    begin
      Held := Held or (Value and (PacketFourth or PacketFifth));
      ReportButton(PacketFourth, ButtonFourth, Held);
      ReportButton(PacketFifth, ButtonFifth, Held);
      Steps := LongInt(Value and 8) - LongInt(Value and 7);
      if Steps <> 0 then
        SendEvent(InputEventWheel, 0, Steps, 0, 0);
    end;
  end;
  { (Buttons 4 and 5 are only in the plain form; the others keep them.) }
  if (Value and $C0) in [$40, $80] then
    Held := Held or (ButtonsHeld and (PacketFourth or PacketFifth));
  ButtonsHeld := Held;
end;

procedure HandlePacket;
var
  DeltaX: LongInt;
  DeltaY: LongInt;
  Wheel: LongInt;
  Held: Byte;
begin
  if (Packet[0] and PacketOverflow) = 0 then
  begin
    DeltaX := Packet[1];
    if (Packet[0] and PacketXNegative) <> 0 then
      DeltaX := DeltaX - 256;
    DeltaY := Packet[2];
    if (Packet[0] and PacketYNegative) <> 0 then
      DeltaY := DeltaY - 256;
    { The mouse counts up as positive; the screen counts down. }
    if (DeltaX <> 0) or (DeltaY <> 0) then
      SendEvent(InputEventMotion, 0, 0, DeltaX, -DeltaY);
  end;
  Held := Packet[0] and (PacketLeft or PacketRight or PacketMiddle);
  ReportButton(PacketLeft, ButtonLeft, Held);
  ReportButton(PacketRight, ButtonRight, Held);
  ReportButton(PacketMiddle, ButtonMiddle, Held);
  if IsExplorer then
  begin
    HandleExplorerByte(Held);
    Exit;
  end;
  ButtonsHeld := Held;
  if HasWheel then
  begin
    Wheel := Packet[3] and $0F;
    if Wheel >= 8 then
      Wheel := Wheel - 16;
    if Wheel <> 0 then
      SendEvent(InputEventWheel, 0, -Wheel, 0, 0);
  end;
end;

procedure HandleMouseByte(Value: Byte);
begin
  { The first byte always has bit 3 set: anything else is out of step. }
  if (PacketFill = 0) and ((Value and PacketAlwaysSet) = 0) then
    Exit;
  Packet[PacketFill] := Value;
  Inc(PacketFill);
  if PacketFill = PacketSize then
  begin
    PacketFill := 0;
    HandlePacket;
  end;
end;

procedure HandleMouseInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  { Keyboard bytes waiting are taken too, for the keyboard's driver. }
  Ps2ServiceController;
end;

{ --- Setting up ---------------------------------------------------------- }

function SetSampleRate(Rate: Byte): Boolean;
begin
  Result := Ps2SendToMouse(MouseSetSampleRate) and Ps2SendToMouse(Rate);
end;

{ The port on, the mouse reset, the wheel asked for, reporting on. }
function SetUpMouseByPolling: Boolean;
var
  Configuration: Byte;
  Answer: Byte;
begin
  Result := False;
  Ps2SendCommand(Ps2CommandEnableSecondPort);
  if not Ps2ReadConfiguration(Configuration) then
    Exit;
  Configuration := (Configuration or Ps2ConfigurationSecondPortInterrupt) and
    not Ps2ConfigurationSecondPortClockOff;
  { Interrupts off while the mouse answers by polling. }
  Ps2WriteConfiguration(Configuration and not Ps2ConfigurationSecondPortInterrupt);
  if not Ps2SendToMouse(MouseReset) then
    Exit;
  { After the reset: the self test result and the id (0). }
  if not Ps2ReadFromMouse(Answer) or (Answer <> MouseSelfTestPassed) then
    Exit;
  Ps2ReadFromMouse(Answer);
  if not Ps2SendToMouse(MouseSetDefaults) then
    Exit;
  HasWheel := SetSampleRate(200) and SetSampleRate(100) and SetSampleRate(80) and Ps2SendToMouse(MouseGetId) and
    Ps2ReadFromMouse(Answer) and (Answer = MouseIdWithWheel);
  IsExplorer := HasWheel and SetSampleRate(200) and SetSampleRate(200) and SetSampleRate(80) and
    Ps2SendToMouse(MouseGetId) and Ps2ReadFromMouse(Answer) and (Answer = MouseIdExplorer);
  PacketSize := 3;
  if HasWheel then
    PacketSize := 4;
  PacketFill := 0;
  ButtonsHeld := 0;
  if not Ps2SendToMouse(MouseEnableReporting) then
    Exit;
  Ps2WriteConfiguration(Configuration);
  Result := True;
end;

function SetUpMouse: Boolean;
begin
  Ps2BeginPolling;
  Result := SetUpMouseByPolling;
  Ps2EndPolling;
end;

{ Waking from suspend to RAM reset the mouse (the keyboard's resume, run
  before, turned the port off again). }
procedure ResumeMouse(Context: Pointer);
begin
  if not MouseStopped then
    SetUpMouse;
end;

procedure StartPs2Mouse;
begin
  InitializePs2Mouse;
end;

function InitializePs2Mouse: Boolean;
begin
  Result := False;
  if not Ps2ControllerIsPresent or not SetUpMouse then
    Exit;
  Source := NewInputSource;
  SetPs2MouseRoutine(@HandleMouseByte);
  if not ConnectIsaLineInterrupt(MouseIrq, @HandleMouseInterrupt, nil) then
    Exit;
  MousePresent := True;
  RegisterPowerHandler('PS/2 mouse', PowerStageDevices, nil, @ResumeMouse, nil);
  DebugBeginMessage;
  DebugWriteTag('input');
  if HasWheel then
    DebugWriteLine('PS/2 mouse on IRQ 12, with a wheel')
  else
    DebugWriteLine('PS/2 mouse on IRQ 12');
  DebugEndMessage;
  Result := True;
end;

{ --- Stop and start (docs/architecture/stop-and-start.md) ------------------ }

function Ps2MouseIsPresent: Boolean;
begin
  Result := MousePresent;
end;

{ In turn with the interrupts: a release event for each button held. }
procedure ReleaseButtonsInTurn;
begin
  ReportButton(PacketLeft, ButtonLeft, 0);
  ReportButton(PacketRight, ButtonRight, 0);
  ReportButton(PacketMiddle, ButtonMiddle, 0);
  ReportButton(PacketFourth, ButtonFourth, 0);
  ReportButton(PacketFifth, ButtonFifth, 0);
  ButtonsHeld := 0;
  PacketFill := 0;
end;

procedure ReleasePs2Buttons(Context: Pointer);
begin
  if MousePresent then
    Ps2RunInTurnWithInterrupts(@ReleaseButtonsInTurn);
end;

procedure DetachMouseInTurn;
begin
  SetPs2MouseRoutine(nil);
  ReleaseButtonsInTurn;
end;

procedure AttachMouseInTurn;
begin
  PacketFill := 0;
  SetPs2MouseRoutine(@HandleMouseByte);
end;

procedure TurnSecondPortOffByPolling;
var
  Configuration: Byte;
begin
  Ps2SendCommand(Ps2CommandDisableSecondPort);
  Ps2FlushOutputBuffer;
  if Ps2ReadConfiguration(Configuration) then
    Ps2WriteConfiguration((Configuration and not Ps2ConfigurationSecondPortInterrupt) or
      Ps2ConfigurationSecondPortClockOff);
end;

procedure StopPs2Mouse;
begin
  if not MousePresent or MouseStopped then
    Exit;
  MouseStopped := True;
  Ps2BeginPolling;
  TurnSecondPortOffByPolling;
  Ps2EndPolling;
  DisconnectIsaLineInterrupt(MouseIrq, @HandleMouseInterrupt, nil);
  Ps2RunInTurnWithInterrupts(@DetachMouseInTurn);
end;

function RestartPs2Mouse: Boolean;
var
  WereEnabled: Boolean;
begin
  Result := not MouseStopped;
  if not MousePresent or Result then
    Exit;
  { The routine first: while the mouse is set up (polling) it gets
    nothing; a packet that comes before the interrupt is connected is
    taken below. }
  Ps2RunInTurnWithInterrupts(@AttachMouseInTurn);
  Result := SetUpMouse and ConnectIsaLineInterrupt(MouseIrq, @HandleMouseInterrupt, nil);
  if not Result then
  begin
    Ps2RunInTurnWithInterrupts(@DetachMouseInTurn);
    Exit;
  end;
  MouseStopped := False;
  WereEnabled := SaveAndDisableInterrupts;
  Ps2ServiceController;
  RestoreInterrupts(WereEnabled);
end;

end.
