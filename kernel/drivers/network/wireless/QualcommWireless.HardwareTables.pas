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

  Generated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/core.c and
  hw.c, licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2020 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the conditions of the BSD-3-Clause-Clear
  licence are met; NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT
  RIGHTS ARE GRANTED BY THIS LICENSE.
}
{
  ath11k's hardware tables, made by tools/WirelessTest/make-qualcomm-hardware.py
  from Linux's source with the values gcc has: core.c's ath11k_hw_params
  (the fields the driver uses) and hw.c's register tables. Do not edit;
  run the script again.
}

unit QualcommWireless.HardwareTables;

{$mode objfpc}

interface

const
  Ath11kHardwareIpq8074 = 0;
  Ath11kHardwareQca6390Hw20 = 1;
  Ath11kHardwareIpq6018Hw10 = 2;
  Ath11kHardwareQcn9074Hw10 = 3;
  Ath11kHardwareWcn6855Hw20 = 4;
  Ath11kHardwareWcn6855Hw21 = 5;
  Ath11kHardwareWcn6750Hw10 = 6;
  Ath11kHardwareIpq5018Hw10 = 7;
  Ath11kHardwareQca2066Hw21 = 8;
  Ath11kHardwareQca6698aqHw21 = 9;
  Ath11kHardwareParameterCount = 10;
  Ath11kRegisterTableCount = 6;

type
  { struct ath11k_hw_regs. }
  TAth11kHardwareRegisters = record
    HalTcl1RingBaseLsb: LongWord;
    HalTcl1RingBaseMsb: LongWord;
    HalTcl1RingId: LongWord;
    HalTcl1RingMisc: LongWord;
    HalTcl1RingTpAddrLsb: LongWord;
    HalTcl1RingTpAddrMsb: LongWord;
    HalTcl1RingConsumerIntSetupIx0: LongWord;
    HalTcl1RingConsumerIntSetupIx1: LongWord;
    HalTcl1RingMsi1BaseLsb: LongWord;
    HalTcl1RingMsi1BaseMsb: LongWord;
    HalTcl1RingMsi1Data: LongWord;
    HalTcl2RingBaseLsb: LongWord;
    HalTclRingBaseLsb: LongWord;
    HalTclStatusRingBaseLsb: LongWord;
    HalReo1RingBaseLsb: LongWord;
    HalReo1RingBaseMsb: LongWord;
    HalReo1RingId: LongWord;
    HalReo1RingMisc: LongWord;
    HalReo1RingHpAddrLsb: LongWord;
    HalReo1RingHpAddrMsb: LongWord;
    HalReo1RingProducerIntSetup: LongWord;
    HalReo1RingMsi1BaseLsb: LongWord;
    HalReo1RingMsi1BaseMsb: LongWord;
    HalReo1RingMsi1Data: LongWord;
    HalReo2RingBaseLsb: LongWord;
    HalReo1AgingThreshIx0: LongWord;
    HalReo1AgingThreshIx1: LongWord;
    HalReo1AgingThreshIx2: LongWord;
    HalReo1AgingThreshIx3: LongWord;
    HalReo1RingHp: LongWord;
    HalReo1RingTp: LongWord;
    HalReo2RingHp: LongWord;
    HalReoTclRingBaseLsb: LongWord;
    HalReoTclRingHp: LongWord;
    HalReoStatusRingBaseLsb: LongWord;
    HalReoStatusHp: LongWord;
    HalReoCmdRingBaseLsb: LongWord;
    HalReoCmdRingHp: LongWord;
    HalSw2reoRingBaseLsb: LongWord;
    HalSw2reoRingHp: LongWord;
    HalSeqWcssUmacCe0SrcReg: LongWord;
    HalSeqWcssUmacCe0DstReg: LongWord;
    HalSeqWcssUmacCe1SrcReg: LongWord;
    HalSeqWcssUmacCe1DstReg: LongWord;
    HalWbmIdleLinkRingBaseLsb: LongWord;
    HalWbmIdleLinkRingMisc: LongWord;
    HalWbmReleaseRingBaseLsb: LongWord;
    HalWbm0ReleaseRingBaseLsb: LongWord;
    HalWbm1ReleaseRingBaseLsb: LongWord;
    PcieQserdesSysclkEnSel: LongWord;
    PciePcsOscDtctConfigBase: LongWord;
    HalShadowBaseAddr: LongWord;
    HalReo1MiscCtl: LongWord;
  end;
  PAth11kHardwareRegisters = ^TAth11kHardwareRegisters;

  { struct ath11k_hw_params, the fields the driver uses. }
  TAth11kHardwareParameters = record
    Name: PChar;
    FirmwareDirectory: PChar;
    RegisterTable: LongWord;
    HardwareRevision: LongWord;
    BoardSize: LongWord;
    CalibrationOffset: LongWord;
    MaximumRadios: LongWord;
    BoardDataAddress: LongWord;
    InternalSleepClock: Boolean;
    QmiServiceInstance: LongWord;
    CopyEngineCount: LongWord;
    TargetCopyEngineCount: LongWord;
    ServiceMapLength: LongWord;
    SinglePdevOnly: Boolean;
    Rxdma1Enable: Boolean;
    RxdmaPerPdev: LongWord;
    RxMacBufferRing: Boolean;
    VdevStartDelay: Boolean;
    HttPeerMapV2: Boolean;
    SupportsMonitor: Boolean;
    SupportsShadowRegisters: Boolean;
    IdlePowerSave: Boolean;
    SupportsStationPowerSave: Boolean;
    ColdBootCalibrationMissionMode: Boolean;
    ColdBootCalibrationFactoryMode: Boolean;
    ColdBootCalibrationRestart: Boolean;
    FirmwareMemoryMode: LongWord;
    VdevCount: LongWord;
    PeerCount: LongWord;
    SupportsSuspend: Boolean;
    SupportsRegulatoryDatabase: Boolean;
    FixL1ss: Boolean;
    CreditFlow: Boolean;
    SupportsDynamicSmps6Ghz: Boolean;
    AllocateCacheableMemory: Boolean;
    SupportsRssiStats: Boolean;
    FirmwareWmiDiagnosticEvent: Boolean;
    CurrentCountryCodeSupport: Boolean;
    GlobalReset: Boolean;
    M3FirmwareSupport: Boolean;
    FixedBoardDataAddress: Boolean;
    FixedMemoryRegion: Boolean;
    StaticWindowMap: Boolean;
    HybridBusType: Boolean;
    FixedFirmwareMemory: Boolean;
    SupportsOffChannelTransmit: Boolean;
    SupportsMultipleBssid: Boolean;
    SramDumpStart: LongWord;
    SramDumpEnd: LongWord;
    TclRingRetry: Boolean;
    Smp2pWowExit: Boolean;
    SupportsFirmwareMacSequence: Boolean;
    SupportsDualStations: Boolean;
    PdevSuspend: Boolean;
    HalDescriptorSize: LongWord;
  end;
  PAth11kHardwareParameters = ^TAth11kHardwareParameters;

const
  Ath11kRegisterTableNames: array[0..5] of PChar = ('ipq8074_regs', 'qca6390_regs', 'qcn9074_regs', 'wcn6855_regs', 'wcn6750_regs', 'ipq5018_regs');
  Ath11kRegisterTables: array[0..5] of TAth11kHardwareRegisters = (
    (HalTcl1RingBaseLsb: $00000510; HalTcl1RingBaseMsb: $00000514; HalTcl1RingId: $00000518;
     HalTcl1RingMisc: $00000520; HalTcl1RingTpAddrLsb: $0000052C; HalTcl1RingTpAddrMsb: $00000530;
     HalTcl1RingConsumerIntSetupIx0: $00000540; HalTcl1RingConsumerIntSetupIx1: $00000544;
     HalTcl1RingMsi1BaseLsb: $00000558; HalTcl1RingMsi1BaseMsb: $0000055C; HalTcl1RingMsi1Data: $00000560;
     HalTcl2RingBaseLsb: $00000568; HalTclRingBaseLsb: $00000618; HalTclStatusRingBaseLsb: $00000720;
     HalReo1RingBaseLsb: $0000029C; HalReo1RingBaseMsb: $000002A0; HalReo1RingId: $000002A4;
     HalReo1RingMisc: $000002AC; HalReo1RingHpAddrLsb: $000002B0; HalReo1RingHpAddrMsb: $000002B4;
     HalReo1RingProducerIntSetup: $000002C0; HalReo1RingMsi1BaseLsb: $000002E4;
     HalReo1RingMsi1BaseMsb: $000002E8; HalReo1RingMsi1Data: $000002EC; HalReo2RingBaseLsb: $000002F4;
     HalReo1AgingThreshIx0: $00000564; HalReo1AgingThreshIx1: $00000568; HalReo1AgingThreshIx2: $0000056C;
     HalReo1AgingThreshIx3: $00000570; HalReo1RingHp: $00003038; HalReo1RingTp: $0000303C;
     HalReo2RingHp: $00003040; HalReoTclRingBaseLsb: $000003FC; HalReoTclRingHp: $00003058;
     HalReoStatusRingBaseLsb: $00000504; HalReoStatusHp: $00003070; HalReoCmdRingBaseLsb: $00000194;
     HalReoCmdRingHp: $00003020; HalSw2reoRingBaseLsb: $000001EC; HalSw2reoRingHp: $00003028;
     HalSeqWcssUmacCe0SrcReg: $00A00000; HalSeqWcssUmacCe0DstReg: $00A01000;
     HalSeqWcssUmacCe1SrcReg: $00A02000; HalSeqWcssUmacCe1DstReg: $00A03000;
     HalWbmIdleLinkRingBaseLsb: $00000860; HalWbmIdleLinkRingMisc: $00000870;
     HalWbmReleaseRingBaseLsb: $000001D8; HalWbm0ReleaseRingBaseLsb: $00000910;
     HalWbm1ReleaseRingBaseLsb: $00000968; PcieQserdesSysclkEnSel: $00000000;
     PciePcsOscDtctConfigBase: $00000000; HalShadowBaseAddr: $00000000; HalReo1MiscCtl: $00000000),
    (HalTcl1RingBaseLsb: $00000684; HalTcl1RingBaseMsb: $00000688; HalTcl1RingId: $0000068C;
     HalTcl1RingMisc: $00000694; HalTcl1RingTpAddrLsb: $000006A0; HalTcl1RingTpAddrMsb: $000006A4;
     HalTcl1RingConsumerIntSetupIx0: $000006B4; HalTcl1RingConsumerIntSetupIx1: $000006B8;
     HalTcl1RingMsi1BaseLsb: $000006CC; HalTcl1RingMsi1BaseMsb: $000006D0; HalTcl1RingMsi1Data: $000006D4;
     HalTcl2RingBaseLsb: $000006DC; HalTclRingBaseLsb: $0000078C; HalTclStatusRingBaseLsb: $00000894;
     HalReo1RingBaseLsb: $00000244; HalReo1RingBaseMsb: $00000248; HalReo1RingId: $0000024C;
     HalReo1RingMisc: $00000254; HalReo1RingHpAddrLsb: $00000258; HalReo1RingHpAddrMsb: $0000025C;
     HalReo1RingProducerIntSetup: $00000268; HalReo1RingMsi1BaseLsb: $0000028C;
     HalReo1RingMsi1BaseMsb: $00000290; HalReo1RingMsi1Data: $00000294; HalReo2RingBaseLsb: $0000029C;
     HalReo1AgingThreshIx0: $0000050C; HalReo1AgingThreshIx1: $00000510; HalReo1AgingThreshIx2: $00000514;
     HalReo1AgingThreshIx3: $00000518; HalReo1RingHp: $00003030; HalReo1RingTp: $00003034;
     HalReo2RingHp: $00003038; HalReoTclRingBaseLsb: $000003A4; HalReoTclRingHp: $00003050;
     HalReoStatusRingBaseLsb: $000004AC; HalReoStatusHp: $00003068; HalReoCmdRingBaseLsb: $00000194;
     HalReoCmdRingHp: $00003020; HalSw2reoRingBaseLsb: $000001EC; HalSw2reoRingHp: $00003028;
     HalSeqWcssUmacCe0SrcReg: $00A00000; HalSeqWcssUmacCe0DstReg: $00A01000;
     HalSeqWcssUmacCe1SrcReg: $00A02000; HalSeqWcssUmacCe1DstReg: $00A03000;
     HalWbmIdleLinkRingBaseLsb: $00000860; HalWbmIdleLinkRingMisc: $00000870;
     HalWbmReleaseRingBaseLsb: $000001D8; HalWbm0ReleaseRingBaseLsb: $00000910;
     HalWbm1ReleaseRingBaseLsb: $00000968; PcieQserdesSysclkEnSel: $01E0C0AC;
     PciePcsOscDtctConfigBase: $01E0C628; HalShadowBaseAddr: $000008FC; HalReo1MiscCtl: $00000000),
    (HalTcl1RingBaseLsb: $000004F0; HalTcl1RingBaseMsb: $000004F4; HalTcl1RingId: $000004F8;
     HalTcl1RingMisc: $00000500; HalTcl1RingTpAddrLsb: $0000050C; HalTcl1RingTpAddrMsb: $00000510;
     HalTcl1RingConsumerIntSetupIx0: $00000520; HalTcl1RingConsumerIntSetupIx1: $00000524;
     HalTcl1RingMsi1BaseLsb: $00000538; HalTcl1RingMsi1BaseMsb: $0000053C; HalTcl1RingMsi1Data: $00000540;
     HalTcl2RingBaseLsb: $00000548; HalTclRingBaseLsb: $000005F8; HalTclStatusRingBaseLsb: $00000700;
     HalReo1RingBaseLsb: $0000029C; HalReo1RingBaseMsb: $000002A0; HalReo1RingId: $000002A4;
     HalReo1RingMisc: $000002AC; HalReo1RingHpAddrLsb: $000002B0; HalReo1RingHpAddrMsb: $000002B4;
     HalReo1RingProducerIntSetup: $000002C0; HalReo1RingMsi1BaseLsb: $000002E4;
     HalReo1RingMsi1BaseMsb: $000002E8; HalReo1RingMsi1Data: $000002EC; HalReo2RingBaseLsb: $000002F4;
     HalReo1AgingThreshIx0: $00000564; HalReo1AgingThreshIx1: $00000568; HalReo1AgingThreshIx2: $0000056C;
     HalReo1AgingThreshIx3: $00000570; HalReo1RingHp: $00003038; HalReo1RingTp: $0000303C;
     HalReo2RingHp: $00003040; HalReoTclRingBaseLsb: $000003FC; HalReoTclRingHp: $00003058;
     HalReoStatusRingBaseLsb: $00000504; HalReoStatusHp: $00003070; HalReoCmdRingBaseLsb: $00000194;
     HalReoCmdRingHp: $00003020; HalSw2reoRingBaseLsb: $000001EC; HalSw2reoRingHp: $00003028;
     HalSeqWcssUmacCe0SrcReg: $01B80000; HalSeqWcssUmacCe0DstReg: $01B81000;
     HalSeqWcssUmacCe1SrcReg: $01B82000; HalSeqWcssUmacCe1DstReg: $01B83000;
     HalWbmIdleLinkRingBaseLsb: $00000874; HalWbmIdleLinkRingMisc: $00000884;
     HalWbmReleaseRingBaseLsb: $000001EC; HalWbm0ReleaseRingBaseLsb: $00000924;
     HalWbm1ReleaseRingBaseLsb: $0000097C; PcieQserdesSysclkEnSel: $01E0E0A8;
     PciePcsOscDtctConfigBase: $01E0F45C; HalShadowBaseAddr: $00000000; HalReo1MiscCtl: $00000000),
    (HalTcl1RingBaseLsb: $00000690; HalTcl1RingBaseMsb: $00000694; HalTcl1RingId: $00000698;
     HalTcl1RingMisc: $000006A0; HalTcl1RingTpAddrLsb: $000006AC; HalTcl1RingTpAddrMsb: $000006B0;
     HalTcl1RingConsumerIntSetupIx0: $000006C0; HalTcl1RingConsumerIntSetupIx1: $000006C4;
     HalTcl1RingMsi1BaseLsb: $000006D8; HalTcl1RingMsi1BaseMsb: $000006DC; HalTcl1RingMsi1Data: $000006E0;
     HalTcl2RingBaseLsb: $000006E8; HalTclRingBaseLsb: $00000798; HalTclStatusRingBaseLsb: $000008A0;
     HalReo1RingBaseLsb: $00000244; HalReo1RingBaseMsb: $00000248; HalReo1RingId: $0000024C;
     HalReo1RingMisc: $00000254; HalReo1RingHpAddrLsb: $00000258; HalReo1RingHpAddrMsb: $0000025C;
     HalReo1RingProducerIntSetup: $00000268; HalReo1RingMsi1BaseLsb: $0000028C;
     HalReo1RingMsi1BaseMsb: $00000290; HalReo1RingMsi1Data: $00000294; HalReo2RingBaseLsb: $0000029C;
     HalReo1AgingThreshIx0: $000005BC; HalReo1AgingThreshIx1: $000005C0; HalReo1AgingThreshIx2: $000005C4;
     HalReo1AgingThreshIx3: $000005C8; HalReo1RingHp: $00003030; HalReo1RingTp: $00003034;
     HalReo2RingHp: $00003038; HalReoTclRingBaseLsb: $00000454; HalReoTclRingHp: $00003060;
     HalReoStatusRingBaseLsb: $0000055C; HalReoStatusHp: $00003078; HalReoCmdRingBaseLsb: $00000194;
     HalReoCmdRingHp: $00003020; HalSw2reoRingBaseLsb: $000001EC; HalSw2reoRingHp: $00003028;
     HalSeqWcssUmacCe0SrcReg: $01B80000; HalSeqWcssUmacCe0DstReg: $01B81000;
     HalSeqWcssUmacCe1SrcReg: $01B82000; HalSeqWcssUmacCe1DstReg: $01B83000;
     HalWbmIdleLinkRingBaseLsb: $00000870; HalWbmIdleLinkRingMisc: $00000880;
     HalWbmReleaseRingBaseLsb: $000001E8; HalWbm0ReleaseRingBaseLsb: $00000920;
     HalWbm1ReleaseRingBaseLsb: $00000978; PcieQserdesSysclkEnSel: $01E0C0AC;
     PciePcsOscDtctConfigBase: $01E0C628; HalShadowBaseAddr: $000008FC; HalReo1MiscCtl: $00000630),
    (HalTcl1RingBaseLsb: $00000694; HalTcl1RingBaseMsb: $00000698; HalTcl1RingId: $0000069C;
     HalTcl1RingMisc: $000006A4; HalTcl1RingTpAddrLsb: $000006B0; HalTcl1RingTpAddrMsb: $000006B4;
     HalTcl1RingConsumerIntSetupIx0: $000006C4; HalTcl1RingConsumerIntSetupIx1: $000006C8;
     HalTcl1RingMsi1BaseLsb: $000006DC; HalTcl1RingMsi1BaseMsb: $000006E0; HalTcl1RingMsi1Data: $000006E4;
     HalTcl2RingBaseLsb: $000006EC; HalTclRingBaseLsb: $0000079C; HalTclStatusRingBaseLsb: $000008A4;
     HalReo1RingBaseLsb: $000001EC; HalReo1RingBaseMsb: $000001F0; HalReo1RingId: $000001F4;
     HalReo1RingMisc: $000001FC; HalReo1RingHpAddrLsb: $00000200; HalReo1RingHpAddrMsb: $00000204;
     HalReo1RingProducerIntSetup: $00000210; HalReo1RingMsi1BaseLsb: $00000234;
     HalReo1RingMsi1BaseMsb: $00000238; HalReo1RingMsi1Data: $0000023C; HalReo2RingBaseLsb: $00000244;
     HalReo1AgingThreshIx0: $00000564; HalReo1AgingThreshIx1: $00000568; HalReo1AgingThreshIx2: $0000056C;
     HalReo1AgingThreshIx3: $00000570; HalReo1RingHp: $00003028; HalReo1RingTp: $0000302C;
     HalReo2RingHp: $00003030; HalReoTclRingBaseLsb: $000003FC; HalReoTclRingHp: $00003058;
     HalReoStatusRingBaseLsb: $00000504; HalReoStatusHp: $00003070; HalReoCmdRingBaseLsb: $000000E4;
     HalReoCmdRingHp: $00003010; HalSw2reoRingBaseLsb: $0000013C; HalSw2reoRingHp: $00003018;
     HalSeqWcssUmacCe0SrcReg: $01B80000; HalSeqWcssUmacCe0DstReg: $01B81000;
     HalSeqWcssUmacCe1SrcReg: $01B82000; HalSeqWcssUmacCe1DstReg: $01B83000;
     HalWbmIdleLinkRingBaseLsb: $00000874; HalWbmIdleLinkRingMisc: $00000884;
     HalWbmReleaseRingBaseLsb: $000001EC; HalWbm0ReleaseRingBaseLsb: $00000924;
     HalWbm1ReleaseRingBaseLsb: $0000097C; PcieQserdesSysclkEnSel: $00000000;
     PciePcsOscDtctConfigBase: $00000000; HalShadowBaseAddr: $00000504; HalReo1MiscCtl: $000005D8),
    (HalTcl1RingBaseLsb: $00000694; HalTcl1RingBaseMsb: $00000698; HalTcl1RingId: $0000069C;
     HalTcl1RingMisc: $000006A4; HalTcl1RingTpAddrLsb: $000006B0; HalTcl1RingTpAddrMsb: $000006B4;
     HalTcl1RingConsumerIntSetupIx0: $000006C4; HalTcl1RingConsumerIntSetupIx1: $000006C8;
     HalTcl1RingMsi1BaseLsb: $000006DC; HalTcl1RingMsi1BaseMsb: $000006E0; HalTcl1RingMsi1Data: $000006E4;
     HalTcl2RingBaseLsb: $000006EC; HalTclRingBaseLsb: $0000079C; HalTclStatusRingBaseLsb: $000008A4;
     HalReo1RingBaseLsb: $000001EC; HalReo1RingBaseMsb: $000001F0; HalReo1RingId: $000001F4;
     HalReo1RingMisc: $000001FC; HalReo1RingHpAddrLsb: $00000200; HalReo1RingHpAddrMsb: $00000204;
     HalReo1RingProducerIntSetup: $00000210; HalReo1RingMsi1BaseLsb: $00000234;
     HalReo1RingMsi1BaseMsb: $00000238; HalReo1RingMsi1Data: $0000023C; HalReo2RingBaseLsb: $00000244;
     HalReo1AgingThreshIx0: $00000564; HalReo1AgingThreshIx1: $00000568; HalReo1AgingThreshIx2: $0000056C;
     HalReo1AgingThreshIx3: $00000570; HalReo1RingHp: $00003028; HalReo1RingTp: $0000302C;
     HalReo2RingHp: $00003030; HalReoTclRingBaseLsb: $000003FC; HalReoTclRingHp: $00003058;
     HalReoStatusRingBaseLsb: $00000504; HalReoStatusHp: $00003070; HalReoCmdRingBaseLsb: $000000E4;
     HalReoCmdRingHp: $00003010; HalSw2reoRingBaseLsb: $0000013C; HalSw2reoRingHp: $00003018;
     HalSeqWcssUmacCe0SrcReg: $00000000; HalSeqWcssUmacCe0DstReg: $00001000;
     HalSeqWcssUmacCe1SrcReg: $00002000; HalSeqWcssUmacCe1DstReg: $00003000;
     HalWbmIdleLinkRingBaseLsb: $00000874; HalWbmIdleLinkRingMisc: $00000884;
     HalWbmReleaseRingBaseLsb: $000001EC; HalWbm0ReleaseRingBaseLsb: $00000924;
     HalWbm1ReleaseRingBaseLsb: $0000097C; PcieQserdesSysclkEnSel: $00000000;
     PciePcsOscDtctConfigBase: $00000000; HalShadowBaseAddr: $00000000; HalReo1MiscCtl: $00000000));
  Ath11kHardwareParameterTable: array[0..9] of TAth11kHardwareParameters = (
    (Name: 'ipq8074 hw2.0'; FirmwareDirectory: 'IPQ8074/hw2.0'; RegisterTable: 0; HardwareRevision: $0;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $3; BoardDataAddress: $4B0C0000;
     InternalSleepClock: False; QmiServiceInstance: $2; CopyEngineCount: $C; TargetCopyEngineCount: $B;
     ServiceMapLength: $15; SinglePdevOnly: False; Rxdma1Enable: True; RxdmaPerPdev: $1;
     RxMacBufferRing: False; VdevStartDelay: False; HttPeerMapV2: True; SupportsMonitor: True;
     SupportsShadowRegisters: False; IdlePowerSave: False; SupportsStationPowerSave: False;
     ColdBootCalibrationMissionMode: True; ColdBootCalibrationFactoryMode: True;
     ColdBootCalibrationRestart: True; FirmwareMemoryMode: $0; VdevCount: $11; PeerCount: $200;
     SupportsSuspend: False; SupportsRegulatoryDatabase: False; FixL1ss: True; CreditFlow: False;
     SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: True; SupportsRssiStats: False;
     FirmwareWmiDiagnosticEvent: False; CurrentCountryCodeSupport: False; GlobalReset: False;
     M3FirmwareSupport: False; FixedBoardDataAddress: True; FixedMemoryRegion: True; StaticWindowMap: False;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: False;
     SupportsMultipleBssid: False; SramDumpStart: $0; SramDumpEnd: $0; TclRingRetry: True; Smp2pWowExit: False;
     SupportsFirmwareMacSequence: False; SupportsDualStations: False; PdevSuspend: False;
     HalDescriptorSize: $180),
    (Name: 'ipq6018 hw1.0'; FirmwareDirectory: 'IPQ6018/hw1.0'; RegisterTable: 0; HardwareRevision: $2;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $2; BoardDataAddress: $4ABC0000;
     InternalSleepClock: False; QmiServiceInstance: $2; CopyEngineCount: $C; TargetCopyEngineCount: $B;
     ServiceMapLength: $13; SinglePdevOnly: False; Rxdma1Enable: True; RxdmaPerPdev: $1;
     RxMacBufferRing: False; VdevStartDelay: False; HttPeerMapV2: True; SupportsMonitor: True;
     SupportsShadowRegisters: False; IdlePowerSave: False; SupportsStationPowerSave: False;
     ColdBootCalibrationMissionMode: True; ColdBootCalibrationFactoryMode: True;
     ColdBootCalibrationRestart: True; FirmwareMemoryMode: $0; VdevCount: $11; PeerCount: $200;
     SupportsSuspend: False; SupportsRegulatoryDatabase: False; FixL1ss: True; CreditFlow: False;
     SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: True; SupportsRssiStats: False;
     FirmwareWmiDiagnosticEvent: False; CurrentCountryCodeSupport: False; GlobalReset: False;
     M3FirmwareSupport: False; FixedBoardDataAddress: True; FixedMemoryRegion: True; StaticWindowMap: False;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: False;
     SupportsMultipleBssid: False; SramDumpStart: $0; SramDumpEnd: $0; TclRingRetry: True; Smp2pWowExit: False;
     SupportsFirmwareMacSequence: False; SupportsDualStations: False; PdevSuspend: False;
     HalDescriptorSize: $180),
    (Name: 'qca6390 hw2.0'; FirmwareDirectory: 'QCA6390/hw2.0'; RegisterTable: 1; HardwareRevision: $1;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $3; BoardDataAddress: $4B0C0000;
     InternalSleepClock: True; QmiServiceInstance: $1; CopyEngineCount: $9; TargetCopyEngineCount: $9;
     ServiceMapLength: $E; SinglePdevOnly: True; Rxdma1Enable: False; RxdmaPerPdev: $2; RxMacBufferRing: True;
     VdevStartDelay: True; HttPeerMapV2: False; SupportsMonitor: False; SupportsShadowRegisters: True;
     IdlePowerSave: True; SupportsStationPowerSave: True; ColdBootCalibrationMissionMode: False;
     ColdBootCalibrationFactoryMode: False; ColdBootCalibrationRestart: False; FirmwareMemoryMode: $0;
     VdevCount: $4; PeerCount: $200; SupportsSuspend: True; SupportsRegulatoryDatabase: False; FixL1ss: True;
     CreditFlow: True; SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: False; SupportsRssiStats: True;
     FirmwareWmiDiagnosticEvent: True; CurrentCountryCodeSupport: True; GlobalReset: True;
     M3FirmwareSupport: True; FixedBoardDataAddress: False; FixedMemoryRegion: False; StaticWindowMap: False;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: True;
     SupportsMultipleBssid: True; SramDumpStart: $1400000; SramDumpEnd: $171FFFF; TclRingRetry: True;
     Smp2pWowExit: False; SupportsFirmwareMacSequence: True; SupportsDualStations: True; PdevSuspend: False;
     HalDescriptorSize: $180),
    (Name: 'qcn9074 hw1.0'; FirmwareDirectory: 'QCN9074/hw1.0'; RegisterTable: 2; HardwareRevision: $3;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $1; BoardDataAddress: $0;
     InternalSleepClock: False; QmiServiceInstance: $7; CopyEngineCount: $6; TargetCopyEngineCount: $9;
     ServiceMapLength: $12; SinglePdevOnly: False; Rxdma1Enable: True; RxdmaPerPdev: $1;
     RxMacBufferRing: False; VdevStartDelay: False; HttPeerMapV2: True; SupportsMonitor: True;
     SupportsShadowRegisters: False; IdlePowerSave: False; SupportsStationPowerSave: False;
     ColdBootCalibrationMissionMode: False; ColdBootCalibrationFactoryMode: True;
     ColdBootCalibrationRestart: True; FirmwareMemoryMode: $2; VdevCount: $8; PeerCount: $80;
     SupportsSuspend: False; SupportsRegulatoryDatabase: False; FixL1ss: True; CreditFlow: False;
     SupportsDynamicSmps6Ghz: True; AllocateCacheableMemory: True; SupportsRssiStats: False;
     FirmwareWmiDiagnosticEvent: False; CurrentCountryCodeSupport: False; GlobalReset: False;
     M3FirmwareSupport: True; FixedBoardDataAddress: False; FixedMemoryRegion: False; StaticWindowMap: True;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: False;
     SupportsMultipleBssid: False; SramDumpStart: $0; SramDumpEnd: $0; TclRingRetry: True; Smp2pWowExit: False;
     SupportsFirmwareMacSequence: False; SupportsDualStations: False; PdevSuspend: False;
     HalDescriptorSize: $180),
    (Name: 'wcn6855 hw2.0'; FirmwareDirectory: 'WCN6855/hw2.0'; RegisterTable: 3; HardwareRevision: $4;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $3; BoardDataAddress: $4B0C0000;
     InternalSleepClock: True; QmiServiceInstance: $1; CopyEngineCount: $9; TargetCopyEngineCount: $9;
     ServiceMapLength: $E; SinglePdevOnly: True; Rxdma1Enable: False; RxdmaPerPdev: $2; RxMacBufferRing: True;
     VdevStartDelay: True; HttPeerMapV2: False; SupportsMonitor: False; SupportsShadowRegisters: True;
     IdlePowerSave: True; SupportsStationPowerSave: True; ColdBootCalibrationMissionMode: False;
     ColdBootCalibrationFactoryMode: False; ColdBootCalibrationRestart: False; FirmwareMemoryMode: $0;
     VdevCount: $4; PeerCount: $200; SupportsSuspend: True; SupportsRegulatoryDatabase: True; FixL1ss: False;
     CreditFlow: True; SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: False; SupportsRssiStats: True;
     FirmwareWmiDiagnosticEvent: True; CurrentCountryCodeSupport: True; GlobalReset: True;
     M3FirmwareSupport: True; FixedBoardDataAddress: False; FixedMemoryRegion: False; StaticWindowMap: False;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: True;
     SupportsMultipleBssid: True; SramDumpStart: $1400000; SramDumpEnd: $177FFFF; TclRingRetry: True;
     Smp2pWowExit: False; SupportsFirmwareMacSequence: True; SupportsDualStations: True; PdevSuspend: False;
     HalDescriptorSize: $188),
    (Name: 'wcn6855 hw2.1'; FirmwareDirectory: 'WCN6855/hw2.1'; RegisterTable: 3; HardwareRevision: $5;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $3; BoardDataAddress: $4B0C0000;
     InternalSleepClock: True; QmiServiceInstance: $1; CopyEngineCount: $9; TargetCopyEngineCount: $9;
     ServiceMapLength: $E; SinglePdevOnly: True; Rxdma1Enable: False; RxdmaPerPdev: $2; RxMacBufferRing: True;
     VdevStartDelay: True; HttPeerMapV2: False; SupportsMonitor: False; SupportsShadowRegisters: True;
     IdlePowerSave: True; SupportsStationPowerSave: True; ColdBootCalibrationMissionMode: False;
     ColdBootCalibrationFactoryMode: False; ColdBootCalibrationRestart: False; FirmwareMemoryMode: $0;
     VdevCount: $4; PeerCount: $200; SupportsSuspend: True; SupportsRegulatoryDatabase: True; FixL1ss: False;
     CreditFlow: True; SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: False; SupportsRssiStats: True;
     FirmwareWmiDiagnosticEvent: True; CurrentCountryCodeSupport: True; GlobalReset: True;
     M3FirmwareSupport: True; FixedBoardDataAddress: False; FixedMemoryRegion: False; StaticWindowMap: False;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: True;
     SupportsMultipleBssid: True; SramDumpStart: $1400000; SramDumpEnd: $177FFFF; TclRingRetry: True;
     Smp2pWowExit: False; SupportsFirmwareMacSequence: True; SupportsDualStations: True; PdevSuspend: False;
     HalDescriptorSize: $188),
    (Name: 'wcn6750 hw1.0'; FirmwareDirectory: 'WCN6750/hw1.0'; RegisterTable: 4; HardwareRevision: $6;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $1; BoardDataAddress: $4B0C0000;
     InternalSleepClock: False; QmiServiceInstance: $3; CopyEngineCount: $9; TargetCopyEngineCount: $9;
     ServiceMapLength: $E; SinglePdevOnly: True; Rxdma1Enable: False; RxdmaPerPdev: $1; RxMacBufferRing: True;
     VdevStartDelay: True; HttPeerMapV2: False; SupportsMonitor: False; SupportsShadowRegisters: True;
     IdlePowerSave: True; SupportsStationPowerSave: True; ColdBootCalibrationMissionMode: True;
     ColdBootCalibrationFactoryMode: True; ColdBootCalibrationRestart: False; FirmwareMemoryMode: $0;
     VdevCount: $3; PeerCount: $200; SupportsSuspend: False; SupportsRegulatoryDatabase: True; FixL1ss: False;
     CreditFlow: True; SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: False; SupportsRssiStats: True;
     FirmwareWmiDiagnosticEvent: True; CurrentCountryCodeSupport: True; GlobalReset: False;
     M3FirmwareSupport: False; FixedBoardDataAddress: False; FixedMemoryRegion: False; StaticWindowMap: True;
     HybridBusType: True; FixedFirmwareMemory: True; SupportsOffChannelTransmit: True;
     SupportsMultipleBssid: True; SramDumpStart: $0; SramDumpEnd: $0; TclRingRetry: False; Smp2pWowExit: True;
     SupportsFirmwareMacSequence: True; SupportsDualStations: False; PdevSuspend: True;
     HalDescriptorSize: $180),
    (Name: 'ipq5018 hw1.0'; FirmwareDirectory: 'IPQ5018/hw1.0'; RegisterTable: 5; HardwareRevision: $7;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $1; BoardDataAddress: $4BA00000;
     InternalSleepClock: False; QmiServiceInstance: $2; CopyEngineCount: $6; TargetCopyEngineCount: $9;
     ServiceMapLength: $11; SinglePdevOnly: False; Rxdma1Enable: True; RxdmaPerPdev: $1;
     RxMacBufferRing: False; VdevStartDelay: False; HttPeerMapV2: True; SupportsMonitor: False;
     SupportsShadowRegisters: False; IdlePowerSave: False; SupportsStationPowerSave: False;
     ColdBootCalibrationMissionMode: True; ColdBootCalibrationFactoryMode: True;
     ColdBootCalibrationRestart: True; FirmwareMemoryMode: $0; VdevCount: $11; PeerCount: $200;
     SupportsSuspend: False; SupportsRegulatoryDatabase: False; FixL1ss: True; CreditFlow: False;
     SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: True; SupportsRssiStats: False;
     FirmwareWmiDiagnosticEvent: False; CurrentCountryCodeSupport: False; GlobalReset: False;
     M3FirmwareSupport: False; FixedBoardDataAddress: True; FixedMemoryRegion: True; StaticWindowMap: False;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: False;
     SupportsMultipleBssid: False; SramDumpStart: $0; SramDumpEnd: $0; TclRingRetry: True; Smp2pWowExit: False;
     SupportsFirmwareMacSequence: False; SupportsDualStations: False; PdevSuspend: False;
     HalDescriptorSize: $180),
    (Name: 'qca2066 hw2.1'; FirmwareDirectory: 'QCA2066/hw2.1'; RegisterTable: 3; HardwareRevision: $8;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $3; BoardDataAddress: $4B0C0000;
     InternalSleepClock: True; QmiServiceInstance: $1; CopyEngineCount: $9; TargetCopyEngineCount: $9;
     ServiceMapLength: $E; SinglePdevOnly: True; Rxdma1Enable: False; RxdmaPerPdev: $2; RxMacBufferRing: True;
     VdevStartDelay: True; HttPeerMapV2: False; SupportsMonitor: False; SupportsShadowRegisters: True;
     IdlePowerSave: True; SupportsStationPowerSave: True; ColdBootCalibrationMissionMode: False;
     ColdBootCalibrationFactoryMode: False; ColdBootCalibrationRestart: False; FirmwareMemoryMode: $0;
     VdevCount: $4; PeerCount: $200; SupportsSuspend: True; SupportsRegulatoryDatabase: True; FixL1ss: False;
     CreditFlow: True; SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: False; SupportsRssiStats: True;
     FirmwareWmiDiagnosticEvent: True; CurrentCountryCodeSupport: True; GlobalReset: True;
     M3FirmwareSupport: True; FixedBoardDataAddress: False; FixedMemoryRegion: False; StaticWindowMap: False;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: True;
     SupportsMultipleBssid: True; SramDumpStart: $1400000; SramDumpEnd: $177FFFF; TclRingRetry: True;
     Smp2pWowExit: False; SupportsFirmwareMacSequence: True; SupportsDualStations: True; PdevSuspend: False;
     HalDescriptorSize: $188),
    (Name: 'qca6698aq hw2.1'; FirmwareDirectory: 'QCA6698AQ/hw2.1'; RegisterTable: 3; HardwareRevision: $9;
     BoardSize: $40000; CalibrationOffset: $20000; MaximumRadios: $3; BoardDataAddress: $4B0C0000;
     InternalSleepClock: True; QmiServiceInstance: $1; CopyEngineCount: $9; TargetCopyEngineCount: $9;
     ServiceMapLength: $E; SinglePdevOnly: True; Rxdma1Enable: False; RxdmaPerPdev: $2; RxMacBufferRing: True;
     VdevStartDelay: True; HttPeerMapV2: False; SupportsMonitor: False; SupportsShadowRegisters: True;
     IdlePowerSave: True; SupportsStationPowerSave: True; ColdBootCalibrationMissionMode: False;
     ColdBootCalibrationFactoryMode: False; ColdBootCalibrationRestart: False; FirmwareMemoryMode: $0;
     VdevCount: $4; PeerCount: $200; SupportsSuspend: True; SupportsRegulatoryDatabase: True; FixL1ss: False;
     CreditFlow: True; SupportsDynamicSmps6Ghz: False; AllocateCacheableMemory: False; SupportsRssiStats: True;
     FirmwareWmiDiagnosticEvent: True; CurrentCountryCodeSupport: True; GlobalReset: True;
     M3FirmwareSupport: True; FixedBoardDataAddress: False; FixedMemoryRegion: False; StaticWindowMap: False;
     HybridBusType: False; FixedFirmwareMemory: False; SupportsOffChannelTransmit: True;
     SupportsMultipleBssid: True; SramDumpStart: $1400000; SramDumpEnd: $177FFFF; TclRingRetry: True;
     Smp2pWowExit: False; SupportsFirmwareMacSequence: True; SupportsDualStations: True; PdevSuspend: False;
     HalDescriptorSize: $188));

implementation

end.
