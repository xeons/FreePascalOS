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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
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
  The conditions of rtw88's PHY tables, without the hardware (the host
  test runs them): rtw_phy_setup_phy_cond (the cut, 15 for cut A; the
  package, 15 for 0; platform 4; the RFE option; PCIe) and
  rtw_parse_tbl_phy_cond with check_positive (a pair whose address word
  has bit 31 set opens an if/elif/else/endif branch, bit 30 closes the
  condition; the pairs are applied while the branch matches).
}
unit RealtekWirelessAc.PhyTables;

{$mode objfpc}
{$pointermath on}

interface

type
  { struct rtw_phy_cond in its 32 bits: rfe 7:0, intf 11:8, pkg 15:12,
    plat 19:16, cut 27:24, branch 29:28, neg 30, pos 31. }
  TPhyCondition = LongWord;

  TPhyPairHandler = procedure(Context: Pointer; Address, Data: LongWord);

{ rtw_phy_setup_phy_cond for PCIe. }
function MakePhyCondition(CutVersion, PackageType, RfeOption: Byte): TPhyCondition;
{ check_positive (rtw88's non-8812A/8821A rule: cut, package and
  interface when given, the RFE option exactly). }
function ConditionMatches(TableCondition, DriverCondition: TPhyCondition): Boolean;
{ rtw_parse_tbl_phy_cond: Table holds PairCount address/data pairs;
  Handler is called for each pair that applies. Returns how many did. }
function WalkPhyTable(Table: PLongWord; PairCount: Integer; DriverCondition: TPhyCondition;
  Handler: TPhyPairHandler; Context: Pointer): Integer;

implementation

const
  InterfacePcie = 1;
  PlatformDefault = 4;
  BranchElse = 2;
  BranchEndif = 3;

function MakePhyCondition(CutVersion, PackageType, RfeOption: Byte): TPhyCondition;
var
  Cut, Package: LongWord;
begin
  if CutVersion <> 0 then
    Cut := CutVersion and $0F
  else
    Cut := 15;
  if PackageType <> 0 then
    Package := PackageType and $0F
  else
    Package := 15;
  Result := RfeOption or (LongWord(InterfacePcie) shl 8) or (Package shl 12) or
    (LongWord(PlatformDefault) shl 16) or (Cut shl 24);
end;

function ConditionMatches(TableCondition, DriverCondition: TPhyCondition): Boolean;
var
  Cut, Package, InterfaceKind: LongWord;
begin
  Cut := (TableCondition shr 24) and $0F;
  Package := (TableCondition shr 12) and $0F;
  InterfaceKind := (TableCondition shr 8) and $0F;
  if (Cut <> 0) and (Cut <> ((DriverCondition shr 24) and $0F)) then
    Exit(False);
  if (Package <> 0) and (Package <> ((DriverCondition shr 12) and $0F)) then
    Exit(False);
  if (InterfaceKind <> 0) and (InterfaceKind <> ((DriverCondition shr 8) and $0F)) then
    Exit(False);
  Result := (TableCondition and $FF) = (DriverCondition and $FF);
end;

function WalkPhyTable(Table: PLongWord; PairCount: Integer; DriverCondition: TPhyCondition;
  Handler: TPhyPairHandler; Context: Pointer): Integer;
var
  Index: Integer;
  Address, Data: LongWord;
  Positive: TPhyCondition;
  Matched, Skipped: Boolean;
begin
  Result := 0;
  Positive := 0;
  Matched := True;
  Skipped := False;
  for Index := 0 to PairCount - 1 do
  begin
    Address := Table[Index * 2];
    Data := Table[Index * 2 + 1];
    if (Address and $80000000) <> 0 then
    begin
      case (Address shr 28) and 3 of
        BranchEndif:
          begin
            Matched := True;
            Skipped := False;
          end;
        BranchElse:
          Matched := not Skipped;
      else
        { BRANCH_IF, BRANCH_ELIF. }
        Positive := Address;
      end;
    end
    else if (Address and $40000000) <> 0 then
    begin
      if not Skipped then
      begin
        if ConditionMatches(Positive, DriverCondition) then
        begin
          Matched := True;
          Skipped := True;
        end
        else
        begin
          Matched := False;
          Skipped := False;
        end;
      end
      else
        Matched := False;
    end
    else if Matched then
    begin
      Handler(Context, Address, Data);
      Inc(Result);
    end;
  end;
end;

end.
