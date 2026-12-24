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
  The ME interface's PCI ids and configurations (Linux 7.3.7's
  pci-me.c table and hw-me.c's struct mei_cfg list): how many firmware
  status registers each has, whether the MKHI version query is
  supported (fw_ver_supported), whether ME_TRC is, and the quirk that
  turns a function without a usable interface away (Node Manager or
  SPS firmware). The Gemini Lake 319Ah and Apollo Lake 5A9Ah are
  MEI_ME_PCH8_CFG: six status registers, the version query, no quirk.
}
unit Drivers.MeiPciIds;

{$mode objfpc}

interface

type
  TMeiQuirk = (MeiQuirkNone, MeiQuirkNodeManager, MeiQuirkSps4, MeiQuirkSpsIgnition);
  TMeiKind = (MeiKindMei, MeiKindItouch, MeiKindIoe);
  TMeiConfig = (MeiConfigIch, MeiConfigIch10, MeiConfigPch6, MeiConfigPch7, MeiConfigCptPbg, MeiConfigPch8,
    MeiConfigPch8Itouch, MeiConfigPch8Sps4, MeiConfigPch12, MeiConfigPch12Sps4, MeiConfigPch12Sps,
    MeiConfigPch12SpsItouch, MeiConfigPch15, MeiConfigPch15Sps, MeiConfigPch22Ioe);

  TMeiConfigFacts = record
    StatusCount: Integer;
    FirmwareVersion: Boolean;
    Trace: Boolean;
    { dma_size: 128 KiB rings asked for (never set up here). }
    DmaRing: Boolean;
    Quirk: TMeiQuirk;
    Kind: TMeiKind;
  end;

  TMeiPciId = record
    DeviceId: Word;
    Config: TMeiConfig;
  end;

const
  MeiConfigFacts: array[TMeiConfig] of TMeiConfigFacts = (
    (StatusCount: 0; FirmwareVersion: False; Trace: False; DmaRing: False; Quirk: MeiQuirkNone; Kind: MeiKindMei),
    (StatusCount: 1; FirmwareVersion: False; Trace: False; DmaRing: False; Quirk: MeiQuirkNone; Kind: MeiKindMei),
    (StatusCount: 2; FirmwareVersion: False; Trace: False; DmaRing: False; Quirk: MeiQuirkNone; Kind: MeiKindMei),
    (StatusCount: 2; FirmwareVersion: True; Trace: False; DmaRing: False; Quirk: MeiQuirkNone; Kind: MeiKindMei),
    (StatusCount: 2; FirmwareVersion: True; Trace: False; DmaRing: False; Quirk: MeiQuirkNodeManager; Kind: MeiKindMei),
    (StatusCount: 6; FirmwareVersion: True; Trace: False; DmaRing: False; Quirk: MeiQuirkNone; Kind: MeiKindMei),
    (StatusCount: 6; FirmwareVersion: True; Trace: False; DmaRing: False; Quirk: MeiQuirkNone; Kind: MeiKindItouch),
    (StatusCount: 6; FirmwareVersion: True; Trace: False; DmaRing: False; Quirk: MeiQuirkSps4; Kind: MeiKindMei),
    (StatusCount: 6; FirmwareVersion: True; Trace: False; DmaRing: True; Quirk: MeiQuirkNone; Kind: MeiKindMei),
    (StatusCount: 6; FirmwareVersion: True; Trace: False; DmaRing: False; Quirk: MeiQuirkSps4; Kind: MeiKindMei),
    (StatusCount: 6; FirmwareVersion: True; Trace: False; DmaRing: True; Quirk: MeiQuirkSpsIgnition; Kind: MeiKindMei),
    (StatusCount: 6; FirmwareVersion: True; Trace: False; DmaRing: False; Quirk: MeiQuirkSpsIgnition; Kind: MeiKindItouch),
    (StatusCount: 6; FirmwareVersion: True; Trace: True; DmaRing: True; Quirk: MeiQuirkNone; Kind: MeiKindMei),
    (StatusCount: 6; FirmwareVersion: True; Trace: True; DmaRing: True; Quirk: MeiQuirkSpsIgnition; Kind: MeiKindMei),
    (StatusCount: 6; FirmwareVersion: True; Trace: True; DmaRing: True; Quirk: MeiQuirkNone; Kind: MeiKindIoe));

  MeiPciIdCount = 83;
  MeiPciIds: array[0..MeiPciIdCount - 1] of TMeiPciId = (
    (DeviceId: $2974; Config: MeiConfigIch), (DeviceId: $2984; Config: MeiConfigIch),
    (DeviceId: $2994; Config: MeiConfigIch), (DeviceId: $29A4; Config: MeiConfigIch),
    (DeviceId: $2A04; Config: MeiConfigIch), (DeviceId: $2A14; Config: MeiConfigIch),
    (DeviceId: $29B4; Config: MeiConfigIch), (DeviceId: $29C4; Config: MeiConfigIch),
    (DeviceId: $29D4; Config: MeiConfigIch), (DeviceId: $29E4; Config: MeiConfigIch),
    (DeviceId: $29F4; Config: MeiConfigIch),
    (DeviceId: $28B4; Config: MeiConfigIch), (DeviceId: $28C4; Config: MeiConfigIch),
    (DeviceId: $28D4; Config: MeiConfigIch), (DeviceId: $28E4; Config: MeiConfigIch),
    (DeviceId: $28F4; Config: MeiConfigIch), (DeviceId: $2A44; Config: MeiConfigIch),
    (DeviceId: $2A54; Config: MeiConfigIch), (DeviceId: $2A64; Config: MeiConfigIch),
    (DeviceId: $2A74; Config: MeiConfigIch),
    (DeviceId: $2E04; Config: MeiConfigIch10), (DeviceId: $2E14; Config: MeiConfigIch10),
    (DeviceId: $2E24; Config: MeiConfigIch10), (DeviceId: $2E34; Config: MeiConfigIch10),
    (DeviceId: $3B64; Config: MeiConfigPch6), (DeviceId: $3B65; Config: MeiConfigPch6),
    (DeviceId: $1C3A; Config: MeiConfigCptPbg), (DeviceId: $1D3A; Config: MeiConfigCptPbg),
    (DeviceId: $1E3A; Config: MeiConfigPch7), (DeviceId: $1CBA; Config: MeiConfigPch7),
    (DeviceId: $1DBA; Config: MeiConfigPch7),
    (DeviceId: $8C3A; Config: MeiConfigPch8Sps4), (DeviceId: $8D3A; Config: MeiConfigPch8Sps4),
    (DeviceId: $9C3A; Config: MeiConfigPch8), (DeviceId: $8CBA; Config: MeiConfigPch8Sps4),
    (DeviceId: $9CBA; Config: MeiConfigPch8), (DeviceId: $9CBB; Config: MeiConfigPch8),
    (DeviceId: $9D3A; Config: MeiConfigPch8), (DeviceId: $9D3B; Config: MeiConfigPch8),
    (DeviceId: $9D3E; Config: MeiConfigPch8Itouch), (DeviceId: $A13A; Config: MeiConfigPch8Sps4),
    (DeviceId: $A13B; Config: MeiConfigPch8Sps4), (DeviceId: $A1BA; Config: MeiConfigPch12Sps4),
    (DeviceId: $1A9A; Config: MeiConfigPch8), (DeviceId: $5A9A; Config: MeiConfigPch8),
    (DeviceId: $19E5; Config: MeiConfigPch8),
    (DeviceId: $319A; Config: MeiConfigPch8),
    (DeviceId: $A2BA; Config: MeiConfigPch8), (DeviceId: $A2BB; Config: MeiConfigPch8),
    (DeviceId: $A2BE; Config: MeiConfigPch8),
    (DeviceId: $9DE0; Config: MeiConfigPch12), (DeviceId: $9DE4; Config: MeiConfigPch8Itouch),
    (DeviceId: $A360; Config: MeiConfigPch12Sps), (DeviceId: $A364; Config: MeiConfigPch12SpsItouch),
    (DeviceId: $02E0; Config: MeiConfigPch12), (DeviceId: $02E4; Config: MeiConfigPch8Itouch),
    (DeviceId: $A3BA; Config: MeiConfigPch12), (DeviceId: $06E0; Config: MeiConfigPch12),
    (DeviceId: $06E4; Config: MeiConfigPch8Itouch),
    (DeviceId: $34E0; Config: MeiConfigPch12), (DeviceId: $34E4; Config: MeiConfigPch12SpsItouch),
    (DeviceId: $38E0; Config: MeiConfigPch12),
    (DeviceId: $A0E0; Config: MeiConfigPch15), (DeviceId: $43E0; Config: MeiConfigPch15Sps),
    (DeviceId: $4DE0; Config: MeiConfigPch15),
    (DeviceId: $4B70; Config: MeiConfigPch15), (DeviceId: $4B75; Config: MeiConfigPch8),
    (DeviceId: $18D3; Config: MeiConfigPch8),
    (DeviceId: $1BE0; Config: MeiConfigPch15Sps),
    (DeviceId: $7AE8; Config: MeiConfigPch15), (DeviceId: $7A60; Config: MeiConfigPch15),
    (DeviceId: $51E0; Config: MeiConfigPch15), (DeviceId: $54E0; Config: MeiConfigPch15),
    (DeviceId: $7A68; Config: MeiConfigPch15Sps),
    (DeviceId: $7E70; Config: MeiConfigPch15), (DeviceId: $7F68; Config: MeiConfigPch15),
    (DeviceId: $7770; Config: MeiConfigPch15),
    (DeviceId: $A870; Config: MeiConfigPch15),
    (DeviceId: $E370; Config: MeiConfigPch15), (DeviceId: $E470; Config: MeiConfigPch15),
    (DeviceId: $4D70; Config: MeiConfigPch15),
    (DeviceId: $6E68; Config: MeiConfigPch22Ioe), (DeviceId: $D370; Config: MeiConfigPch15));

{ The configuration of Intel's DeviceId; False if it is none of the
  table's. }
function FindMeiConfig(DeviceId: Word; out Config: TMeiConfig): Boolean;
{ The firmware status registers' offsets (PCI_CFG_HFS_1..6). }
function MeiStatusRegisterOffset(Index: Integer): Word;

implementation

function FindMeiConfig(DeviceId: Word; out Config: TMeiConfig): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to MeiPciIdCount - 1 do
    if MeiPciIds[Index].DeviceId = DeviceId then
    begin
      Config := MeiPciIds[Index].Config;
      Exit(True);
    end;
  Config := MeiConfigIch;
  Result := False;
end;

function MeiStatusRegisterOffset(Index: Integer): Word;
const
  Offsets: array[0..5] of Word = ($40, $48, $60, $64, $68, $6C);
begin
  Result := Offsets[Index];
end;

end.
