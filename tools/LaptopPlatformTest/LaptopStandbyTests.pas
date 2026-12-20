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
  Suspend to idle's pieces without hardware:
  - the LPS0 device's _DSM calls (Power.StandbyCalls): going in and
    coming out, on an AMD machine with both function sets (Linux's
    order), with only Microsoft's, on Intel, with masks lacking bit 0
    or some functions; the UUIDs' bytes;
  - the AMD PMC mailbox (Drivers.AmdPmcMailbox) against a played one:
    the register base from the SMN words, a message's writes in order
    (response cleared, argument, message), an answer read back, a busy
    and an unknown message, a mailbox that never answers timing out, an
    unmapped one refused, the version's bytes and the statistics
    table's fields.
}
unit LaptopStandbyTests;

{$mode objfpc}{$H+}

interface

procedure TestStandby;

implementation

uses
  SysUtils,
  Power.StandbyCalls,
  Drivers.AmdPmcMailbox,
  LaptopTestChecks;

function PlanText(constref Plan: TStandbyPlan): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Plan.Count - 1 do
  begin
    if Index > 0 then
      Result := Result + ' ';
    Result := Result + StandbySetName(Plan.Calls[Index].FunctionSet)[0] + IntToStr(Plan.Calls[Index].FunctionIndex);
  end;
end;

procedure TestStandbyOrder;
var
  Plan: TStandbyPlan;
begin
  { The Framework Laptop 16: AMD's set (functions 0-5 and 7, say) and
    Microsoft's (0-8). }
  PlanStandbyCalls(True, $1FF, $3F, True, Plan);
  Check(PlanText(Plan) = 'A4 M3 A2 M7 M5', 'AMD entry order: ' + PlanText(Plan));
  PlanStandbyCalls(False, $1FF, $3F, True, Plan);
  Check(PlanText(Plan) = 'M8 A3 M6 M4 A5', 'AMD exit order: ' + PlanText(Plan));
  PlanStandbyCalls(True, $1FF, 0, True, Plan);
  Check(PlanText(Plan) = 'M3 M7 M5', 'Microsoft only, entry: ' + PlanText(Plan));
  PlanStandbyCalls(True, 0, $3F, True, Plan);
  Check(PlanText(Plan) = 'A4 A2', 'AMD only, entry: ' + PlanText(Plan));
  PlanStandbyCalls(True, $1FF, $7F, False, Plan);
  Check(PlanText(Plan) = 'I3 M3 M7 M5 I5', 'Intel entry order: ' + PlanText(Plan));
  PlanStandbyCalls(False, $1FF, $7F, False, Plan);
  Check(PlanText(Plan) = 'M8 I6 M6 M4 I4', 'Intel exit order: ' + PlanText(Plan));
  PlanStandbyCalls(True, $1FE, $3E, True, Plan);
  CheckNumber(Plan.Count, 0, 'masks without bit 0 list nothing');
  PlanStandbyCalls(True, $61, $0D, True, Plan);
  Check(PlanText(Plan) = 'A2 M5', 'only listed functions: ' + PlanText(Plan));
  CheckNumber(AmdStandbyUuid[0], $52, 'AMD UUID first byte (little endian field)');
  CheckNumber(AmdStandbyUuid[8], $90, 'AMD UUID fourth field in order');
  CheckNumber(MicrosoftStandbyUuid[3], $11, 'Microsoft UUID first field');
  CheckNumber(MicrosoftStandbyUuid[15], $61, 'Microsoft UUID last byte');
  CheckNumber(StandbyRevision(StandbySetIntel), 1, 'Intel''s revision');
  CheckNumber(StandbyRevision(StandbySetAmd), 0, 'AMD''s revision');
end;

{ --- A played PMC mailbox ----------------------------------------------------------- }

type
  TPlayedPmc = record
    Response: LongWord;
    Argument: LongWord;
    Writes: string;
    { What the next message answers: a response, and an argument. }
    NextResponse: LongWord;
    NextArgument: LongWord;
    Silent: Boolean;
    Messages: string;
  end;

var
  Played: TPlayedPmc;

function PlayedRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  case Offset of
    PmcResponseRegister: Result := Played.Response;
    PmcArgumentRegister: Result := Played.Argument;
  else
    Result := 0;
  end;
end;

procedure PlayedWrite(Context: Pointer; Offset, Value: LongWord);
begin
  Played.Writes := Played.Writes + Format('%x=%x ', [Offset, Value]);
  case Offset of
    PmcResponseRegister: Played.Response := Value;
    PmcArgumentRegister: Played.Argument := Value;
    PmcMessageRegister:
      begin
        Played.Messages := Played.Messages + IntToStr(Value) + ' ';
        if not Played.Silent then
        begin
          Played.Response := Played.NextResponse;
          Played.Argument := Played.NextArgument;
        end;
      end;
  end;
end;

var
  StalledMicroseconds: QWord;

procedure PlayedStall(Microseconds: LongWord);
begin
  Inc(StalledMicroseconds, Microseconds);
end;

procedure TestMailbox;
var
  Mailbox: TPmcMailbox;
  Answer: LongWord;
  Response: LongInt;
  Version: TPmcVersion;
  Table: array[0..95] of Byte;
  Metrics: TPmcMetrics;
  Index: Integer;
begin
  CheckNumber(PmcRegisterBase($FE012345, $00000000), $FE010000, 'register base: low bits 31-20, plus 10000h');
  CheckNumber(PmcRegisterBase($FE000000, $FFFF0001), $1FE010000, 'register base: high bits 15-0');
  CheckNumber(PmcRegisterBase(0, 0), 0, 'no base');
  Check(PmcKnowsProcessor(AmdRootPhoenix), 'Phoenix is known');
  Check(not PmcKnowsProcessor($1450), 'a desktop root complex is not');
  CheckNumber(PmcIdleMaskRegister(AmdRootPhoenix), $D14, 'Phoenix idle mask register');
  Check(PmcResponseLooksAlive(1), 'a response of 1 looks alive');
  Check(not PmcResponseLooksAlive($FFFFFFFF), 'all ones is an unmapped address');
  Mailbox.Read32 := @PlayedRead;
  Mailbox.Write32 := @PlayedWrite;
  Mailbox.Stall := @PlayedStall;
  Mailbox.Context := nil;
  FillChar(Played, SizeOf(Played), 0);
  Played.Response := PmcResponseOk;
  Played.NextResponse := PmcResponseOk;
  Played.NextArgument := $004C4D05;
  Response := SendPmcMessage(Mailbox, PmcGetVersion, 0, True, Answer);
  CheckNumber(Response, PmcResponseOk, 'GET_VERSION done');
  Check(Played.Writes = '980=0 9BC=0 538=2 ', 'writes in order: ' + Played.Writes);
  CheckNumber(Answer, $004C4D05, 'the answer is read back');
  DecodePmcVersion(Answer, Version);
  CheckNumber(Version.Major, 76, 'version major');
  CheckNumber(Version.Minor, 77, 'version minor');
  CheckNumber(Version.Revision, 5, 'version revision');
  Played.Writes := '';
  Played.NextArgument := 0;
  Response := SendPmcMessage(Mailbox, PmcOsHint, 1, False, Answer);
  CheckNumber(Response, PmcResponseOk, 'OS hint done');
  Check(Played.Writes = '980=0 9BC=1 538=3 ', 'OS hint argument 1: ' + Played.Writes);
  Played.NextResponse := PmcResponseRejectBusy;
  CheckNumber(SendPmcMessage(Mailbox, PmcOsHint, 0, False, Answer), PmcResponseRejectBusy, 'busy');
  Played.NextResponse := PmcResponseUnknownCommand;
  CheckNumber(SendPmcMessage(Mailbox, $7F, 0, False, Answer), PmcResponseUnknownCommand, 'unknown message');
  { Busy with the previous one for good: nothing is written. }
  Played.Response := 0;
  Played.Writes := '';
  StalledMicroseconds := 0;
  CheckNumber(SendPmcMessage(Mailbox, PmcOsHint, 1, False, Answer), PmcResponseTimedOut,
    'a mailbox still busy times out');
  Check(Played.Writes = '', 'nothing written to a busy mailbox');
  Check((StalledMicroseconds >= PmcWaitMicroseconds) and (StalledMicroseconds < 2 * PmcWaitMicroseconds),
    'within about a second');
  Played.Response := PmcResponseOk;
  Played.Silent := True;
  CheckNumber(SendPmcMessage(Mailbox, PmcOsHint, 1, False, Answer), PmcResponseTimedOut,
    'a message never answered times out');
  for Index := 0 to High(Table) do
    Table[Index] := 0;
  Table[0] := 2;
  Table[4] := 7;
  Table[8] := 1;
  Table[48] := $40;
  Table[49] := $42;
  Table[50] := $0F;
  Table[56] := $80;
  Table[57] := $84;
  Table[58] := $1E;
  Check(DecodePmcMetrics(@Table[0], SizeOf(Table), Metrics), 'statistics decode');
  CheckNumber(Metrics.TableVersion, 2, 'table version');
  CheckNumber(Metrics.HintCount, 7, 'hint count');
  Check(Metrics.LastReachedS0i3, 'the last suspend reached S0i3');
  CheckNumber(Metrics.InS0i3Last, 1000000, 'a second in S0i3');
  CheckNumber(Metrics.InS0i3Total, 2000000, 'two seconds in all');
  Check(not DecodePmcMetrics(@Table[0], 40, Metrics), 'a short table is refused');
end;

procedure TestStandby;
begin
  TestStandbyOrder;
  TestMailbox;
end;

end.
