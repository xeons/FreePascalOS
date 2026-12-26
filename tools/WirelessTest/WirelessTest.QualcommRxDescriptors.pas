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
  QualcommWireless.RxDescriptors against hw.c's accessors compiled on the
  host (WirelessTest.QualcommRxDescriptors.inc): the same pseudo-random
  descriptors, every function of every layout through the operations
  table that names it.
}
unit WirelessTest.QualcommRxDescriptors;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestQualcommRxDescriptors;

implementation

uses
  SysUtils,
  TestChecks,
  QualcommWireless.HalDefinitions,
  QualcommWireless.RxDescriptors;

{$I WirelessTest.QualcommRxDescriptors.inc}

var
  Generator: LongWord;

function NextByte: Byte;
begin
  Generator := LongWord(QWord(Generator) * 1103515245 + 12345);
  Result := Byte(Generator shr 16);
end;

function Hash(Data: PByte; Count: Integer): LongWord;
var
  Index: Integer;
begin
  Result := 2166136261;
  for Index := 0 to Count - 1 do
  begin
    Result := Result xor Data[Index];
    Result := LongWord(QWord(Result) * 16777619);
  end;
end;

procedure TestQualcommRxDescriptors;
var
  Descriptor, Second, Work: array[0..511] of Byte;
  MpduInfo, TclCommand, Command: array[0..63] of Byte;
  Seed, Index, Position: Integer;
  Got: LongWord;
  Failures: Integer;
begin
  Check(Ath11kRxDescriptorBytes = $188, 'ath11k rx descriptors: struct hal_rx_desc is the WCN6855 size, $188');
  Failures := 0;
  for Seed := 0 to RxDescriptorSeeds - 1 do
  begin
    Generator := RxDescriptorSeedValues[Seed];
    for Position := 0 to High(Descriptor) do
      Descriptor[Position] := NextByte;
    for Position := 0 to High(Second) do
      Second[Position] := NextByte;
    for Position := 0 to High(MpduInfo) do
      MpduInfo[Position] := NextByte;
    for Position := 0 to High(TclCommand) do
      TclCommand[Position] := NextByte;
    for Index := 0 to High(RxDescriptorCases) do
    begin
      case RxDescriptorCases[Index].Kind of
        3:
          begin
            Command := TclCommand;
            CallRxDescriptorMember(Ath11kRxDescriptorOperations(RxDescriptorCases[Index].Operation),
              RxDescriptorCases[Index].Member, @Descriptor[0], @Second[0], @MpduInfo[0], @Command[0], 0);
            Got := Hash(@Command[0], SizeOf(Command));
          end;
        4:
          begin
            Work := Second;
            CallRxDescriptorMember(Ath11kRxDescriptorOperations(RxDescriptorCases[Index].Operation),
              RxDescriptorCases[Index].Member, @Descriptor[0], @Work[0], @MpduInfo[0], @TclCommand[0], 0);
            Got := Hash(@Work[0], SizeOf(Work));
          end;
        5:
          begin
            Work := Descriptor;
            CallRxDescriptorMember(Ath11kRxDescriptorOperations(RxDescriptorCases[Index].Operation),
              RxDescriptorCases[Index].Member, @Work[0], @Second[0], @MpduInfo[0], @TclCommand[0],
              $1357 + Seed * $2222);
            Got := Hash(@Work[0], SizeOf(Work));
          end;
      else
        Got := CallRxDescriptorMember(Ath11kRxDescriptorOperations(RxDescriptorCases[Index].Operation),
          RxDescriptorCases[Index].Member, @Descriptor[0], @Second[0], @MpduInfo[0], @TclCommand[0], 0);
      end;
      if Got <> RxDescriptorCases[Index].Expected[Seed] then
      begin
        Inc(Failures);
        Check(False, Format('ath11k rx descriptors: %s on descriptor %d reads %u, Linux %u',
          [RxDescriptorCases[Index].Name, Seed, Got, RxDescriptorCases[Index].Expected[Seed]]));
      end;
    end;
  end;
  Check(Failures = 0, Format('ath11k rx descriptors: %d functions of hw.c on %d descriptors as Linux reads them',
    [Length(RxDescriptorCases), RxDescriptorSeeds]));
end;

end.
