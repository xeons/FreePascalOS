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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Which Intel Wi-Fi adapters the driver takes (iwlwifi's pcie/drv.c, the
  Ty and So devices of cfg/ax210.c) and what each needs: the AX210 is a
  discrete card (8086:2725, the "Ty" MAC); the AX211 is the CNVi of
  Alder Lake, Raptor Lake and Meteor Lake platforms (8086:51F0, 51F1,
  54F0, 7A70, 7AF0, 7F70, the "So" MAC with the radio module in the
  M.2 slot). The firmware's name comes from the MAC and the radio
  (CSR_HW_RF_ID): "so-a0-gf-a0" for So with the GF (AX211) radio,
  "so-a0-hr-b0" with HR (AX201), "ty-a0-gf-a0" for the AX210. Pure.
}
unit IntelWireless.Models;

{$mode objfpc}

interface

const
  IntelVendorId = $8086;
  { The firmware API versions tried, highest first (Linux 7.3: 89). }
  HighestFirmwareApi = 89;
  { API 59-74 lack the MLD interface: IntelWireless.LegacyStation. }
  LowestFirmwareApi = 59;

type
  TIntelWirelessModel = record
    DeviceId: Word;
    Name: PChar;
    Integrated: Boolean;
    { SOC configuration (fw/init.c): low-latency crystal, its latency
      in microseconds and the LTR delay code. }
    LowLatencyCrystal: Boolean;
    CrystalLatency: LongWord;
    LtrDelay: LongWord;
    ImrEnabled: Boolean;
  end;
  PIntelWirelessModel = ^TIntelWirelessModel;

function FindIntelWirelessModel(DeviceId: Word): PIntelWirelessModel;
{ Every model, for the driver's match table. }
function IntelWirelessModelCount: Integer;
function IntelWirelessModelAt(Index: Integer): PIntelWirelessModel;
{ The firmware file's stem for a MAC and radio type ("iwlwifi-so-a0-gf-a0"),
  nil for a combination the driver does not know. }
function FirmwareStem(MacType, RadioType: LongWord): PChar;
{ "intel/iwlwifi/<stem>-<api>.ucode" into Buffer (at least 64). }
procedure FirmwareName(Stem: PChar; Api: Integer; Buffer: PChar);
procedure PnvmName(Stem: PChar; Buffer: PChar);
{ A friendlier name by the radio: "Intel Wi-Fi 6E AX211 160MHz". }
function RadioName(MacType, RadioType: LongWord; Fallback: PChar): PChar;

implementation

uses
  IntelWireless.Registers;

const
  ModelCount = 7;
  Models: array[0..ModelCount - 1] of TIntelWirelessModel = (
    (DeviceId: $2725; Name: 'Intel Wi-Fi 6E AX210 160MHz'; Integrated: False; LowLatencyCrystal: False;
      CrystalLatency: 500; LtrDelay: 0; ImrEnabled: False),
    (DeviceId: $51F0; Name: 'Intel Wi-Fi 6E AX211 160MHz'; Integrated: True; LowLatencyCrystal: True;
      CrystalLatency: 12000; LtrDelay: 2; ImrEnabled: False),
    (DeviceId: $51F1; Name: 'Intel Wi-Fi 6E AX211 160MHz'; Integrated: True; LowLatencyCrystal: True;
      CrystalLatency: 12000; LtrDelay: 2; ImrEnabled: True),
    (DeviceId: $54F0; Name: 'Intel Wi-Fi 6E AX211 160MHz'; Integrated: True; LowLatencyCrystal: True;
      CrystalLatency: 12000; LtrDelay: 2; ImrEnabled: False),
    (DeviceId: $7A70; Name: 'Intel Wi-Fi 6E AX211 160MHz'; Integrated: True; LowLatencyCrystal: True;
      CrystalLatency: 12000; LtrDelay: 2; ImrEnabled: True),
    (DeviceId: $7AF0; Name: 'Intel Wi-Fi 6E AX211 160MHz'; Integrated: True; LowLatencyCrystal: False;
      CrystalLatency: 500; LtrDelay: 1; ImrEnabled: False),
    (DeviceId: $7F70; Name: 'Intel Wi-Fi 6E AX211 160MHz'; Integrated: True; LowLatencyCrystal: False;
      CrystalLatency: 500; LtrDelay: 1; ImrEnabled: False));

function IntelWirelessModelCount: Integer;
begin
  Result := ModelCount;
end;

function IntelWirelessModelAt(Index: Integer): PIntelWirelessModel;
begin
  Result := @Models[Index];
end;

function FindIntelWirelessModel(DeviceId: Word): PIntelWirelessModel;
var
  Index: Integer;
begin
  for Index := 0 to ModelCount - 1 do
    if Models[Index].DeviceId = DeviceId then
      Exit(@Models[Index]);
  Result := nil;
end;

function FirmwareStem(MacType, RadioType: LongWord): PChar;
begin
  Result := nil;
  case MacType of
    MacTypeTy:
      if RadioType = RadioTypeGf then
        Result := 'iwlwifi-ty-a0-gf-a0';
    MacTypeSo:
      if RadioType = RadioTypeGf then
        Result := 'iwlwifi-so-a0-gf-a0'
      else if (RadioType = RadioTypeHr2) or (RadioType = RadioTypeHr1) then
        Result := 'iwlwifi-so-a0-hr-b0';
  end;
end;

procedure Append(Buffer: PChar; var Position: Integer; Text: PChar);
begin
  while Text^ <> #0 do
  begin
    Buffer[Position] := Text^;
    Inc(Position);
    Inc(Text);
  end;
  Buffer[Position] := #0;
end;

procedure FirmwareName(Stem: PChar; Api: Integer; Buffer: PChar);
var
  Position: Integer;
  Digits: array[0..3] of Char;
begin
  Position := 0;
  Append(Buffer, Position, 'intel/iwlwifi/');
  Append(Buffer, Position, Stem);
  Append(Buffer, Position, '-');
  Digits[0] := Char(Ord('0') + (Api div 10) mod 10);
  Digits[1] := Char(Ord('0') + Api mod 10);
  Digits[2] := #0;
  Append(Buffer, Position, @Digits[0]);
  Append(Buffer, Position, '.ucode');
end;

procedure PnvmName(Stem: PChar; Buffer: PChar);
var
  Position: Integer;
begin
  Position := 0;
  Append(Buffer, Position, 'intel/iwlwifi/');
  Append(Buffer, Position, Stem);
  Append(Buffer, Position, '.pnvm');
end;

function RadioName(MacType, RadioType: LongWord; Fallback: PChar): PChar;
begin
  if (MacType = MacTypeSo) and ((RadioType = RadioTypeHr2) or (RadioType = RadioTypeHr1)) then
    Result := 'Intel Wi-Fi 6 AX201 160MHz'
  else
    Result := Fallback;
end;

end.
