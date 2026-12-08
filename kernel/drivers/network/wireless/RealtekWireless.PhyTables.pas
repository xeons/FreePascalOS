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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Realtek PHY register tables (rtw89's phy.c: rtw89_phy_sel_headline,
  rtw89_phy_init_reg): a table of address/data pairs starts with
  headlines (address bits 31-28 = 0xF) naming the RFE types and chip
  versions it has variants for; the driver chooses one - the RFE type
  and CV matching, else the RFE matching with any CV, else the RFE
  matching with the highest CV, else any RFE with the highest CV - and
  then walks the rest: IF/ELIF lines name a variant, CHECK closes the
  condition, ELSE and END end the branches, and the plain pairs inside
  a matching branch (or outside any) are written. The caller's routine
  does the writing (BB registers, RF registers through the RF access,
  the delays 0xF9-0xFE).

  Pure: the host test walks linux-firmware's tables.
}
unit RealtekWireless.PhyTables;

{$mode objfpc}
{$pointermath on}

interface

type
  { Writes one pair; Context is the caller's. }
  TPhyRegisterWriter = procedure(Context: Pointer; Address, Data: LongWord);

const
  PhyConditionDontCare = $FF;

{ Walks Count pairs at Pairs for the chip's RFE type and CV; False (and
  nothing written) when no headline fits. Written: how many pairs went
  to Writer. }
function WalkPhyTable(Pairs: PByte; Count: Integer; RfeType, Cv: Byte; Writer: TPhyRegisterWriter;
  Context: Pointer; out Written: Integer): Boolean;

implementation

const
  HeadlineValid = $F;
  BranchIf = $8;
  BranchElseIf = $9;
  BranchElse = $A;
  BranchEnd = $B;
  ConditionCheck = $4;

function AddressAt(Pairs: PByte; Index: Integer): LongWord;
begin
  Result := PLongWord(Pairs + Index * 8)^;
end;

function DataAt(Pairs: PByte; Index: Integer): LongWord;
begin
  Result := PLongWord(Pairs + Index * 8 + 4)^;
end;

function Target(Address: LongWord): LongWord;
begin
  Result := Address and $0FFFFFFF;
end;

function Compare(Rfe, Cv: LongWord): LongWord;
begin
  Result := (Rfe shl 16) or Cv;
end;

function SelectHeadline(Pairs: PByte; Count: Integer; Rfe, Cv: Byte; out HeadlineCount, Chosen: Integer): Boolean;
var
  Index: Integer;
  RfePart, CvPart, CvMaximum: LongWord;
  Matched: Boolean;
begin
  Result := False;
  Chosen := 0;
  HeadlineCount := 0;
  while (HeadlineCount < Count) and ((AddressAt(Pairs, HeadlineCount) shr 28) = HeadlineValid) do
    Inc(HeadlineCount);
  if HeadlineCount = 0 then
    Exit(True);
  { 1: RFE and CV. }
  for Index := 0 to HeadlineCount - 1 do
    if Target(AddressAt(Pairs, Index)) = Compare(Rfe, Cv) then
    begin
      Chosen := Index;
      Exit(True);
    end;
  { 2: RFE, any CV. }
  for Index := 0 to HeadlineCount - 1 do
    if Target(AddressAt(Pairs, Index)) = Compare(Rfe, PhyConditionDontCare) then
    begin
      Chosen := Index;
      Exit(True);
    end;
  { 3: RFE, the highest CV; 4: any RFE, the highest CV. }
  CvMaximum := 0;
  Matched := False;
  for Index := 0 to HeadlineCount - 1 do
  begin
    RfePart := (AddressAt(Pairs, Index) shr 16) and $FF;
    CvPart := AddressAt(Pairs, Index) and $FF;
    if (RfePart = Rfe) and (CvPart >= CvMaximum) then
    begin
      CvMaximum := CvPart;
      Chosen := Index;
      Matched := True;
    end;
  end;
  if Matched then
    Exit(True);
  for Index := 0 to HeadlineCount - 1 do
  begin
    RfePart := (AddressAt(Pairs, Index) shr 16) and $FF;
    CvPart := AddressAt(Pairs, Index) and $FF;
    if (RfePart = PhyConditionDontCare) and (CvPart >= CvMaximum) then
    begin
      CvMaximum := CvPart;
      Chosen := Index;
      Matched := True;
    end;
  end;
  Result := Matched;
end;

function WalkPhyTable(Pairs: PByte; Count: Integer; RfeType, Cv: Byte; Writer: TPhyRegisterWriter;
  Context: Pointer; out Written: Integer): Boolean;
var
  HeadlineCount, Chosen, Index: Integer;
  ChosenTarget, Branch, Address: LongWord;
  Matched, Found: Boolean;
begin
  Written := 0;
  Result := SelectHeadline(Pairs, Count, RfeType, Cv, HeadlineCount, Chosen);
  if not Result then
    Exit;
  if HeadlineCount > 0 then
    ChosenTarget := Target(AddressAt(Pairs, Chosen))
  else
    ChosenTarget := 0;
  Branch := 0;
  Matched := True;
  Found := False;
  for Index := HeadlineCount to Count - 1 do
  begin
    Address := AddressAt(Pairs, Index);
    case Address shr 28 of
      BranchIf, BranchElseIf:
        Branch := Target(Address);
      BranchElse:
        begin
          Matched := False;
          { rtw89 gives up on a table whose ELSE comes
            without a matching branch. }
          if not Found then
            Exit(False);
        end;
      BranchEnd:
        begin
          Matched := True;
          Found := False;
        end;
      ConditionCheck:
        if Found then
          Matched := False
        else if Branch = ChosenTarget then
        begin
          Matched := True;
          Found := True;
        end
        else
        begin
          Matched := False;
          Found := False;
        end;
    else
      if Matched then
      begin
        Writer(Context, Address, DataAt(Pairs, Index));
        Inc(Written);
      end;
    end;
  end;
end;

end.
