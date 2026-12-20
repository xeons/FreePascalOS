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
  The platform's power limits and regulatory switches sent to the
  firmware at bring-up, in iwl_mvm_up's order: LARI_CONFIG_CHANGE (the
  _DSM switches) after the SOC configuration; then, after the regulatory
  domain and the scan configuration, PPAG (approved makers only), SAR
  profile 1 on both chains (REDUCE_TX_POWER_CMD), the GEO offsets, and
  TAS. The tables are read once (IntelWireless.PlatformAcpi) and logged;
  a table the platform lacks leaves the firmware's own defaults, a
  command the firmware refuses is logged and the bring-up goes on.
}
unit IntelWireless.PlatformPower;

{$mode objfpc}

interface

uses
  IntelWireless.Operation;

{ Reads the tables (once per adapter) and logs them. }
procedure ReadPlatformPower(Device: PIntelDevice);
procedure SendLariConfiguration(Device: PIntelDevice);
procedure SendPowerLimits(Device: PIntelDevice);

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.FirmwareFile,
  IntelWireless.Commands,
  IntelWireless.Models,
  IntelWireless.Registers,
  IntelWireless.Transport,
  IntelWireless.PowerTables,
  IntelWireless.PlatformAcpi,
  Debug.Output;

const
  CommandReduceTxPower = $9F;
  CommandPerChainLimitOffset = $05;
  CommandPerPlatformAntennaGain = $07;
  CommandLariConfigChange = $01;
  CommandTasConfig = $03;
  ApiReduceTxPowerBit = 45;
  ApiSarTableVersionBit = 55;
  CapabilitySetPpagBit = 52;
  CapabilityTasConfigBit = 53;
  CapabilityTxPowerAckBit = 84;
  CapabilityOverrideUnii4UsCanadaBit = 96;
  CapabilityPpagChinaBiosBit = 112;
  CapabilityChina22Bit = 117;
  CapabilityOverride5G9ForCanadaBit = 123;
  CapabilityCanadaTasUhbBit = 124;
  CapabilityRawDsmBit = 4 * 32 + 1;

procedure Say(Device: PIntelDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteHex(Device^.Transport.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Transport.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Transport.Pci^.FunctionNumber);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SayResult(Name: PChar; Result: Integer);
begin
  DebugWrite(Name);
  case Result of
    TableOk: DebugWrite(' yes');
    TableInvalid: DebugWrite(' malformed');
  else
    DebugWrite(' no');
  end;
end;

function Versions(Device: PIntelDevice): TPowerCommandVersions;
var
  Image: PFirmwareImage;
begin
  Image := Device^.Image;
  FillChar(Result, SizeOf(Result), 0);
  Result.ReduceTxPower := CommandVersion(Image^, GroupLong, CommandReduceTxPower, 3);
  Result.Geo := CommandVersion(Image^, GroupPhyOperations, CommandPerChainLimitOffset, 0);
  Result.Ppag := CommandVersion(Image^, GroupPhyOperations, CommandPerPlatformAntennaGain, 1);
  Result.Tas := CommandVersion(Image^, GroupRegulatory, CommandTasConfig, 0);
  Result.Lari := CommandVersion(Image^, GroupRegulatory, CommandLariConfigChange, 1);
  Result.ApiReduceTxPower := HasApi(Image^, ApiReduceTxPowerBit);
  Result.ApiSarTableVersion := HasApi(Image^, ApiSarTableVersionBit);
  Result.CapabilityTxPowerAck := HasCapability(Image^, CapabilityTxPowerAckBit);
  Result.CapabilitySetPpag := HasCapability(Image^, CapabilitySetPpagBit);
  Result.CapabilityPpagChinaBios := HasCapability(Image^, CapabilityPpagChinaBiosBit);
  Result.CapabilityTasConfig := HasCapability(Image^, CapabilityTasConfigBit);
  Result.CapabilityCanadaTasUhb := HasCapability(Image^, CapabilityCanadaTasUhbBit);
  Result.CapabilityChina22 := HasCapability(Image^, CapabilityChina22Bit);
  Result.CapabilityRawDsm := HasCapability(Image^, CapabilityRawDsmBit);
  Result.CapabilityOverride5G9ForCanada := HasCapability(Image^, CapabilityOverride5G9ForCanadaBit);
  Result.CapabilityOverrideUnii4UsCanada := HasCapability(Image^, CapabilityOverrideUnii4UsCanadaBit);
  Result.RadioHrOrJf := (Device^.Transport.RadioType = RadioTypeHr1) or (Device^.Transport.RadioType = RadioTypeHr2) or
    (Device^.Transport.RadioType = RadioTypeJf1) or (Device^.Transport.RadioType = RadioTypeJf2);
end;

procedure ReadPlatformPower(Device: PIntelDevice);
var
  Facts: TPlatformFacts;
begin
  if Device^.PlatformRead then
    Exit;
  Device^.PlatformRead := True;
  ReadPlatformTables(Device^.Transport.Pci, Device^.PowerTables, Facts);
  Device^.PpagApproved := VendorApprovedForPpag(@Facts.SystemVendor[0], @Facts.BoardVendor[0]);
  Device^.TasApproved := VendorApprovedForTas(@Facts.SystemVendor[0], @Facts.BoardVendor[0]);
  Device^.BiosCountry := Device^.PowerTables.BiosCountry;
  Say(Device, 'platform tables');
  if not Facts.NodeFound then
    DebugWrite(': no ACPI device node for the adapter (the firmware keeps its defaults)')
  else
  begin
    DebugWrite(' (');
    DebugWrite(@Facts.NodePath[0]);
    DebugWrite('):');
    SayResult(' WRDS', Facts.WrdsResult);
    if Facts.WrdsResult = TableOk then
    begin
      if Device^.PowerTables.SarProfiles[0].Enabled then
        DebugWrite(' (SAR on)')
      else
        DebugWrite(' (SAR off)');
    end;
    SayResult(', EWRD', Facts.EwrdResult);
    SayResult(', WGDS', Facts.WgdsResult);
    if Facts.WgdsResult = TableOk then
    begin
      DebugWrite(' (revision ');
      DebugWriteDecimal(Device^.PowerTables.GeoRevision);
      DebugWrite(', ');
      DebugWriteDecimal(Device^.PowerTables.GeoProfileTotal);
      DebugWrite(' profiles)');
    end;
    SayResult(', PPAG', Facts.PpagResult);
    if Facts.PpagResult = TableOk then
    begin
      DebugWrite(' (revision ');
      DebugWriteDecimal(Device^.PowerTables.PpagRevision);
      DebugWrite(', flags 0x');
      DebugWriteHex(Device^.PowerTables.PpagFlags, 3);
      DebugWrite(')');
    end;
    SayResult(', WTAS', Facts.WtasResult);
    if Facts.WtasResult = TableOk then
    begin
      if Device^.PowerTables.TasEnabled then
        DebugWrite(' (on, ')
      else
        DebugWrite(' (off, ');
      DebugWriteDecimal(Device^.PowerTables.TasBlockCount);
      DebugWrite(' countries blocked)');
    end;
    SayResult(', WRDD', Facts.WrddResult);
    DebugWrite(', _DSM 0x');
    DebugWriteHex(Facts.DsmQuery, 4);
  end;
  DebugWrite('; maker "');
  DebugWrite(@Facts.SystemVendor[0]);
  DebugWrite('"');
  if Facts.BoardVendor[0] <> #0 then
  begin
    DebugWrite(', board "');
    DebugWrite(@Facts.BoardVendor[0]);
    DebugWrite('"');
  end;
  SayEnd;
end;

procedure SendTable(Device: PIntelDevice; Group, Command: Byte; Length: Integer; const Buffer: TCommandBuffer;
  Name: PChar; Version: Integer);
var
  Sent: Boolean;
begin
  if Length <= 0 then
    Exit;
  { Sent before the message is begun: a message holds the log's lock at
    the highest level, where the command's wait may not happen. }
  Sent := SendCommand(@Device^.Transport, Group, Command, @Buffer[0], Length);
  Say(Device, Name);
  if Sent then
    DebugWrite(' sent')
  else
    DebugWrite(' was not answered');
  DebugWrite(' (version ');
  DebugWriteDecimal(Version);
  DebugWrite(', ');
  DebugWriteDecimal(Length);
  DebugWrite(' bytes)');
  SayEnd;
end;

procedure SendLariConfiguration(Device: PIntelDevice);
var
  Buffer: TCommandBuffer;
  Known: TPowerCommandVersions;
begin
  if Device^.Options.NoPlatformTables then
    Exit;
  Known := Versions(Device);
  SendTable(Device, GroupRegulatory, CommandLariConfigChange, EncodeLari(@Buffer[0], Known, Device^.PowerTables),
    Buffer, 'LARI_CONFIG_CHANGE (the platform''s _DSM switches)', Known.Lari);
end;

procedure SendPowerLimits(Device: PIntelDevice);
var
  Buffer: TCommandBuffer;
  Known: TPowerCommandVersions;
begin
  if Device^.Options.NoPlatformTables then
    Exit;
  Known := Versions(Device);
  SendTable(Device, GroupPhyOperations, CommandPerPlatformAntennaGain, EncodePpag(@Buffer[0], Known,
    Device^.PowerTables, Device^.PpagApproved), Buffer, 'PPAG (antenna gain)', Known.Ppag);
  SendTable(Device, GroupLong, CommandReduceTxPower, EncodeReduceTxPower(@Buffer[0], Known, Device^.PowerTables, 1, 1),
    Buffer, 'SAR profile 1 (REDUCE_TX_POWER)', Known.ReduceTxPower);
  SendTable(Device, GroupPhyOperations, CommandPerChainLimitOffset, EncodeGeoProfiles(@Buffer[0], Known,
    Device^.PowerTables), Buffer, 'GEO offsets (PER_CHAIN_LIMIT_OFFSET)', Known.Geo);
  SendTable(Device, GroupRegulatory, CommandTasConfig, EncodeTas(@Buffer[0], Known, Device^.PowerTables,
    Device^.TasApproved), Buffer, 'TAS_CONFIG', Known.Tas);
end;

end.
