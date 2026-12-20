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

{ The standard initialization against a made-up controller: the
  commands Linux's hci_sync would send, in its order, with its values
  (written down here from its rules, not from our code): a command is
  sent only when the controller lists it, the event masks and the link
  policy come from the features, nothing is written that Linux does not
  write. }
unit BluetoothTest.InitPlan;

{$mode objfpc}
{$H+}

interface

procedure TestInitPlan;

implementation

uses
  SysUtils,
  TestChecks,
  Bluetooth.InitSequence;

type
  TFakeController = record
    Features: string;
    ExtendedPage1: string;
    ExtendedPage2: string;
    Commands: TByteArray;
    LeFeatures: string;
    Version: Byte;
  end;

function FakeReply(const Fake: TFakeController; const Command: TInitCommand): TByteArray;
var
  Index: Integer;
begin
  case Command.Opcode of
    $1003: Result := HexToBytes('00' + Fake.Features);
    $1001: Result := HexToBytes('00' + IntToHex(Fake.Version, 2) + '0000' + '0c' + '0200' + '1225');
    $1009: Result := HexToBytes('00112233445566');
    $1002:
      begin
        SetLength(Result, 65);
        Result[0] := 0;
        for Index := 0 to 63 do
          Result[1 + Index] := Fake.Commands[Index];
      end;
    $1004:
      if Command.Parameters[0] = 1 then
        Result := HexToBytes('000102' + Fake.ExtendedPage1)
      else
        Result := HexToBytes('000202' + Fake.ExtendedPage2);
    $1005: Result := HexToBytes('00fd0378040006000000');
    $2003: Result := HexToBytes('00' + Fake.LeFeatures);
    $2002: Result := HexToBytes('00fb0006');
    $0C1B: Result := HexToBytes('0000081200');
    $0C46: Result := HexToBytes('0000');
    $0C5A: Result := HexToBytes('0000');
    $0C23: Result := HexToBytes('00000000');
    $0C58: Result := HexToBytes('0004');
    $202F: Result := HexToBytes('00fb004808fb004808');
    $FC1E: Result := HexToBytes('00003f0000000000000000');
    $100B: Result := HexToBytes('0002020500');
  else
    Result := HexToBytes('00');
  end;
end;

function Simulate(const Fake: TFakeController; Quirks: LongWord; Microsoft: Word): string;
var
  State: TInitState;
  Step: TInitStep;
  Command: TInitCommand;
  Reply: TByteArray;
begin
  Result := '';
  StartInitState(State);
  State.Quirks := Quirks;
  State.MicrosoftOpcode := Microsoft;
  State.WantedClass[2] := $28;
  State.UuidCount := 1;
  State.Uuids[0] := $110A;
  for Step := Low(TInitStep) to High(TInitStep) do
    repeat
      if not PlanInitStep(Step, State, Command) then
        Break;
      if (Command.Opcode = $0C13) or (Command.Opcode = $0C52) then
        Result := Result + IntToHex(Command.Opcode, 4) + ' '
      else
        Result := Result + IntToHex(Command.Opcode, 4) + '(' + LowerCase(BytesToHex(@Command.Parameters[0],
          Command.Length)) + ') ';
      Reply := FakeReply(Fake, Command);
      AbsorbInitReply(State, Command, @Reply[0], Length(Reply));
    until not InitStepRepeats(Step, State);
  Result := Trim(Result);
end;

procedure SetCommand(var Fake: TFakeController; Index: Integer; Mask: Byte);
begin
  Fake.Commands[Index] := Fake.Commands[Index] or Mask;
end;

function IntelLike: TFakeController;
begin
  Result.Features := 'bffe0ffedbff7b87';
  Result.ExtendedPage1 := '0100000000000000';
  Result.ExtendedPage2 := '0003000000000000';
  Result.LeFeatures := 'ff59000000000000';
  Result.Version := $0C;
  SetLength(Result.Commands, 64);
  FillChar(Result.Commands[0], 64, 0);
  SetCommand(Result, 5, $10);
  SetCommand(Result, 6, $20 or $80);
  SetCommand(Result, 8, $01);
  SetCommand(Result, 9, $04);
  SetCommand(Result, 13, $01);
  SetCommand(Result, 18, $04 or $08);
  SetCommand(Result, 22, $04);
  SetCommand(Result, 25, $40);
  SetCommand(Result, 26, $08 or $10 or $40 or $80);
  SetCommand(Result, 27, $04 or $20);
  SetCommand(Result, 29, $20);
  SetCommand(Result, 34, $02 or $04 or $20 or $40);
  SetCommand(Result, 35, $04 or $20 or $40);
  SetCommand(Result, 37, $20 or $40);
  SetCommand(Result, 41, $08);
end;

procedure TestInitPlan;
const
  Expected =
    { Stage 1. }
    '0C03() 1003() 1001() 1009() ' +
    { Stage 2: SSP on (no empty EIR), inquiry mode 2 (extended), TX
      power, page 1, BR/EDR reads, accept timeout 7D00h, LE reads (no
      ISO: the v1 buffer size). }
    '1002() 0C56(01) 0C45(02) 0C58() 1004(01) 1005() 0C23() 0C14() 0C25() 0C38() 0C39() 0C16(007d) ' +
    '2003() 2002() 201C() ' +
    { Stage 3: the event mask from the features, link policy role switch
      and sniff (no hold, no park), page 2 (max page 2). }
    '0C01(fffffbff07f8bf3d) 0C0D(00000000000001) 080F(0500) 0C1B() 0C5A() 0C46() 1004(02) ' +
    { LE: the event mask, no advertising TX power (extended advertising),
      the lists, RPA timeout 900 s, data lengths, advertising sets, LE
      host support. }
    '2001(ff1f0a0000000000) 200F() 2010() 202A() 2029() 202E(8403) 202F() 2023() 203B() 0C6D(0100) ' +
    { Stage 4: ping in event mask page 2, codecs v1 (no capability
      reads unlisted), pairing options, SC, erroneous data reporting on
      for wideband speech, LE default data length from 202Fh, PHYs 1M,
      2M and coded. }
    '0C12(00000000000001) 0C63(0000800000000000) 100B() 100C() 0C7A(01) 0C5B(01) 2024(fb004808) 2031(000707) ' +
    { MSFT: features, then the filter (LE advertisement monitor). }
    'FC1E(00) FC1E(0501) ' +
    { Powering on: SSP and LE host already set; LE address resolution;
      page scan activity and type already the defaults; page scan;
      class; name; EIR. }
    '202D(01) 0C1A(02) 0C24(0c0128) 0C13 0C52';
var
  Fake: TFakeController;
  Sequence: string;
  Eir: array[0..239] of Byte;
  State: TInitState;
begin
  Fake := IntelLike;
  Sequence := Simulate(Fake, 0, $FC1E);
  Check(Sequence = Expected, 'Intel-like controller: Linux''s command sequence' + LineEnding + '  got:  ' +
    Sequence + LineEnding + '  want: ' + Expected);
  Check(Pos('0C18', Sequence) = 0, 'no Write Page Timeout (Linux never writes it at init)');

  { Legacy bootloaders (11h-14h) have the broken LE coded PHY quirk. }
  Sequence := Simulate(Fake, InitQuirkBrokenLeCoded, $FC1E);
  Check(Pos('2031(000303)', Sequence) > 0, 'broken LE coded: PHYs 1M and 2M only');

  { Nothing listed: none of the commands that need listing goes. }
  FillChar(Fake.Commands[0], 64, 0);
  Sequence := Simulate(Fake, 0, 0);
  Check((Pos('0C25', Sequence) = 0) and (Pos('080F', Sequence) = 0) and (Pos('0C1B', Sequence) = 0) and
    (Pos('0C0D', Sequence) = 0) and (Pos('0C12', Sequence) = 0) and (Pos('0C63', Sequence) = 0) and
    (Pos('2010', Sequence) = 0) and (Pos('202E', Sequence) = 0) and (Pos('2031', Sequence) = 0) and
    (Pos('100B', Sequence) = 0) and (Pos('0C5B', Sequence) = 0) and (Pos('FC1E', Sequence) = 0),
    'commands the controller does not list are not sent: ' + Sequence);
  Check(Pos('2001(70060a0000000000)', Sequence) > 0, 'LE event mask without the listed commands: ' + Sequence);

  { An LE-only controller's event mask. }
  Fake := IntelLike;
  Fake.Features := 'bffe0ffefbff7b87';
  Sequence := Simulate(Fake, 0, 0);
  Check(Pos('0C01(80e0000006f8bf3d)', Sequence) > 0, 'LE-only event mask: ' + Sequence);
  Check(Pos('1005', Sequence) = 0, 'LE-only: no BR/EDR reads');

  { EIR: complete name, TX power, the 16-bit UUIDs. }
  StartInitState(State);
  State.InquiryTxPower := 4;
  State.UuidCount := 2;
  State.Uuids[0] := $110A;
  State.Uuids[1] := $1200;
  BuildInitEir(State, Eir);
  CheckBytes(@Eir[0], 21, '0d09' + LowerCase(BytesToHex(PByte(PChar('FreePascalOS')), 12)) + '020a04' + '03030a11',
    'EIR: name, TX power, UUIDs without PnP Information');
end;

end.
