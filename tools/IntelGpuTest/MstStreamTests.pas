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
  The MST stream steps (Drivers.IntelDpMstStreams) against Linux 7.3.7's
  intel_dp_mst.c order and intel_ddi.c's MST transcoder function value.
}
unit MstStreamTests;

{$mode objfpc}

interface

procedure RunMstStreamTests;

implementation

uses
  Drivers.IntelDpMstStreams,
  IntelTestSupport;

var
  Steps: string;
  Registers: array[0..7] of LongWord;
  Addresses: array[0..7] of LongWord;
  RegisterCount: LongInt;
  ActComes: Boolean;

function Slot(Address: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to RegisterCount - 1 do
    if Addresses[Index] = Address then
      Exit(Index);
  Result := RegisterCount;
  Addresses[Result] := Address;
  Registers[Result] := 0;
  Inc(RegisterCount);
end;

function ModelRead(Context: Pointer; Address: LongWord): LongWord;
begin
  Result := Registers[Slot(Address)];
end;

procedure ModelWrite(Context: Pointer; Address, Value: LongWord);
begin
  if Address = TigerLakeDpTransportStatusA + $1000 then
  begin
    { ACT_SENT is write-one-to-clear; the hardware sets it after the
      VC payload allocation bit changes. }
    Steps := Steps + 'clear-act ';
    Registers[Slot(Address)] := 0;
    Exit;
  end;
  if (Address = IntelTranscoderDdiFunctionControl(1)) and ActComes and
     (((Value xor Registers[Slot(Address)]) and TransDdiDpVcPayloadAllocate) <> 0) then
    Registers[Slot(TigerLakeDpTransportStatusA + $1000)] := DpTransportStatusActSent;
  Registers[Slot(Address)] := Value;
  if Address = IntelTranscoderDdiFunctionControl(1) then
  begin
    if (Value and TransDdiDpVcPayloadAllocate) <> 0 then
      Steps := Steps + 'vc-alloc '
    else
      Steps := Steps + 'func ';
  end;
end;

procedure ModelDelay(Context: Pointer; Microseconds: LongWord);
begin
end;

function Part1(Context: Pointer): LongInt;
begin
  Steps := Steps + 'part1 ';
  Result := 0;
end;

function Act(Context: Pointer): LongInt;
begin
  Steps := Steps + 'act ';
  Result := 0;
end;

function Part2(Context: Pointer): LongInt;
begin
  Steps := Steps + 'part2 ';
  Result := 0;
end;

procedure Remove1(Context: Pointer);
begin
  Steps := Steps + 'remove1 ';
end;

procedure Remove2(Context: Pointer);
begin
  Steps := Steps + 'remove2 ';
end;

procedure Phy(Context: Pointer; PowerUp: Boolean);
begin
  if PowerUp then
    Steps := Steps + 'phy-up '
  else
    Steps := Steps + 'phy-down ';
end;

procedure Primary(Context: Pointer);
begin
  Steps := Steps + 'primary ';
end;

procedure PrimaryOff(Context: Pointer);
begin
  Steps := Steps + 'primary-off ';
end;

procedure Clock(Context: Pointer; Enable: Boolean);
begin
  if Enable then
    Steps := Steps + 'clock '
  else
    Steps := Steps + 'clock-off ';
end;

procedure Transcoder(Context: Pointer; Enable: Boolean);
begin
  if Enable then
    Steps := Steps + 'trans '
  else
    Steps := Steps + 'trans-off ';
end;

procedure RunMstStreamTests;
var
  Stream: TIntelMstStream;
  Access: TIntelMstStreamAccess;
  Sent: Boolean;
begin
  FillChar(Stream, SizeOf(Stream), 0);
  Stream.DisplayVersion := 12;
  Stream.Transcoder := 1;
  Stream.MasterTranscoder := 0;
  Stream.Port := 3;
  Stream.PipeBpp := 24;
  Stream.LaneCount := 4;
  CheckNumber(IntelMstTranscoderFunction(Stream), $A3000006, 'TGL MST, transcoder B on port D, master A, 4 lanes');
  Stream.MasterTranscoder := 1;
  Stream.PipeBpp := 30;
  Stream.LaneCount := 2;
  Stream.PositiveHsync := True;
  CheckNumber(IntelMstTranscoderFunction(Stream), $A3110402, 'master B, 10 bpc, 2 lanes, +hsync');
  Stream.DisplayVersion := 11;
  Stream.LaneCount := 3;
  CheckNumber(IntelMstTranscoderFunction(Stream), $B3110008, 'ICL: port in bits 30:28, 3 lanes encode as 4');
  CheckNumber(IntelDpTransportStatus(11, 1, 3), $64344, 'DP_TP_STATUS(port D) before display 12');
  CheckNumber(IntelDpTransportStatus(12, 1, 3), $61544, 'TGL_DP_TP_STATUS(transcoder B)');
  Stream.DisplayVersion := 13;
  Stream.MasterTranscoder := 0;
  Stream.PositiveHsync := False;
  Stream.PipeBpp := 24;
  Stream.LaneCount := 4;
  FillChar(Access, SizeOf(Access), 0);
  Access.Read := @ModelRead;
  Access.Write := @ModelWrite;
  Access.Delay := @ModelDelay;
  Access.PayloadPart1 := @Part1;
  Access.CheckAct := @Act;
  Access.PayloadPart2 := @Part2;
  Access.RemovePart1 := @Remove1;
  Access.RemovePart2 := @Remove2;
  Access.PowerUpDownPhy := @Phy;
  Access.PrimaryPreEnable := @Primary;
  Access.PrimaryPostDisable := @PrimaryOff;
  Access.EnableTranscoderClock := @Clock;
  Access.EnableTranscoder := @Transcoder;
  RegisterCount := 0;
  ActComes := True;
  Registers[Slot(IntelChickenTranscoder(1))] := FecStallDisableDpStreamDpTg or 1;
  Steps := '';
  IntelMstStreamPreEnable(Stream, Access, False);
  IntelMstStreamEnable(Stream, Access, Sent);
  Check(Steps = 'phy-up part1 clock func func clear-act vc-alloc act part2 trans ',
    'ADL-P second stream on: ' + Steps);
  Check(Sent, 'ACT sent');
  CheckNumber(Registers[Slot($420C4)], 1, 'CHICKEN_TRANS_B: FECSTALL_DIS_DPTSTREAM_DPTTG cleared without FEC');
  CheckNumber(IntelChickenTranscoder(3), $420D8, 'CHICKEN_TRANS_D');
  Steps := '';
  IntelMstStreamPostDisable(Stream, Access, False, Sent);
  Check(Steps = 'trans-off remove1 clear-act func act remove2 func phy-down clock-off ',
    'second stream off: ' + Steps);
  Check(Sent, 'ACT sent on removal');
  CheckNumber(Registers[Slot(IntelTranscoderDdiFunctionControl(1))], $00000006,
    'a slave transcoder loses its port and mode');
  Steps := '';
  ActComes := False;
  IntelMstStreamPreEnable(Stream, Access, True);
  IntelMstStreamEnable(Stream, Access, Sent);
  Check(Steps = 'phy-up primary part1 func clear-act vc-alloc act part2 trans ', 'first stream on: ' + Steps);
  Check(not Sent, 'no ACT_SENT: reported');
end;

end.
