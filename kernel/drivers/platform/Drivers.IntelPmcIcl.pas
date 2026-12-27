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
  The Intel PMC core driver's tables for Linux 7.3.7's
  drivers/platform/x86/intel/pmc/icl.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcIcl;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes,
  Drivers.IntelPmcCnp;

const
  IclPfearMap: array[0..8] of TPmcBitMap = (
    (Name: 'RES_65'; Mask: $1; Block: 0),
    (Name: 'RES_66'; Mask: $2; Block: 0),
    (Name: 'RES_67'; Mask: $4; Block: 0),
    (Name: 'TAM'; Mask: $8; Block: 0),
    (Name: 'GBETSN'; Mask: $10; Block: 0),
    (Name: 'TBTLSX'; Mask: $20; Block: 0),
    (Name: 'RES_71'; Mask: $40; Block: 0),
    (Name: 'RES_72'; Mask: $80; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtIclPfearMap: array[0..2] of PPmcBitMap = (
    @CnpPfearMap[0],
    @IclPfearMap[0],
    nil);

  IclRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtIclPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: @CnpSlps0DbgMaps[0];
    LtrShowStatus: @CnpLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: nil;
    S0ixBlockerMaps: nil;
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 100;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $2000;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 9;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: $10B4;
    LtrIgnoreMaximum: 20;
    PmVric1Offset: 0;
    S0ixBlockerOffset: 0;
    S0ixBlockerCount: 0;
    BlockerRequirementOffset: 0;
    LpmMapCount: 0;
    LpmModeCount: 0;
    LpmResidencyCounterStepX2: 0;
    LpmStatusLatchEnableOffset: 0;
    LpmEnableOffset: 0;
    LpmPriorityOffset: 0;
    LpmResidencyOffset: 0;
    LpmStatusOffset: 0;
    LpmLiveStatusOffset: 0;
    Etr3Offset: $1048;
    LpmRegisterIndex: nil;
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: 0);


  IclPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: nil;
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 0;
    PmcList: nil;
    RegisterMapList: nil;
    Map: @IclRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: False;
    Setup: PmcInitializeGeneric;
    Requirements: PmcRequirementsNone;
    SsramHidden: False;
    DieC6Offset: 0;
    D3DeviceCount: 0;
    D3Devices: ($0000, $0000, $0000, $0000));

implementation

end.
