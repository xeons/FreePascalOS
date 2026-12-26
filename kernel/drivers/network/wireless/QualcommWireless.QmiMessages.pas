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

  Generated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/qmi.h and
  qmi.c, licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the conditions of the BSD-3-Clause-Clear
  licence are met; NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT
  RIGHTS ARE GRANTED BY THIS LICENSE.
}

{
  ath11k's QMI messages, made by tools/WirelessTest/make-qualcomm-qmi.py
  from Linux's source: the message structures laid out as gcc lays them
  out, the constants, and the element tables with the numbers the C
  compiler has. Do not edit; run the script again.
}

unit QualcommWireless.QmiMessages;

{$mode objfpc}
{$packrecords C}

interface

uses
  Qualcomm.QmiEncoding;

const
  Ath11kQmiWlanfwTimeoutMs = 10000;
  Ath11kQmiMaxBdfFileNameSize = 64;
  Ath11kQmiCaldbAddress = 1268776960;
  Ath11kQmiWlanfwMaxBuildIdLenV01 = 128;
  Ath11kQmiWlfwServiceVersV01 = 1;
  Ath11kQmiWlfwServiceInsIdV01 = 2;
  Ath11kQmiWlfwServiceInsIdV01Qca6390 = 1;
  Ath11kQmiWlfwServiceInsIdV01Ipq8074 = 2;
  Ath11kQmiWlfwServiceInsIdV01Qcn9074 = 7;
  Ath11kQmiWlfwServiceInsIdV01Wcn6750 = 3;
  Ath11kQmiWlanfwMaxTimestampLenV01 = 32;
  Ath11kQmiRespLenMax = 8192;
  Ath11kQmiWlanfwMaxNumMemSegV01 = 52;
  Ath11kQmiCaldbSize = 4718592;
  Ath11kQmiBdfExtStrLength = 32;
  Ath11kQmiFwMemReqSegmentCnt = 5;
  QmiWlfwRequestMemIndV01 = 53;
  QmiWlfwFwMemReadyIndV01 = 55;
  QmiWlfwColdBootCalDoneIndV01 = 62;
  QmiWlfwFwReadyIndV01 = 33;
  QmiWlfwFwInitDoneIndV01 = 56;
  QmiWlanfwMaxDataSizeV01 = 6144;
  Ath11kFirmwareModeOff = 4;
  Ath11kQmiDeviceBarSize = 2097152;
  QmiWlanfwHostCapReqMsgV01MaxLen = 261;
  QmiWlanfwHostCapReqV01 = 52;
  QmiWlanfwHostCapRespMsgV01MaxLen = 7;
  QmiWlfwHostCapRespV01 = 52;
  QmiWlfwMaxNumGpioV01 = 32;
  QmiIpq8074FwMemMode = 255;
  HostDdrRegionType = 1;
  BdfMemRegionType = 2;
  M3DumpRegionType = 3;
  CaldbMemRegionType = 4;
  PageableMemRegionType = 9;
  QmiWlanfwIndRegisterReqMsgV01MaxLen = 54;
  QmiWlanfwIndRegisterReqV01 = 32;
  QmiWlanfwIndRegisterRespMsgV01MaxLen = 18;
  QmiWlanfwIndRegisterRespV01 = 32;
  QmiWlanfwClientId = 1263420748;
  QmiWlanfwRequestMemIndMsgV01MaxLen = 1824;
  QmiWlanfwRespondMemReqMsgV01MaxLen = 888;
  QmiWlanfwRespondMemRespMsgV01MaxLen = 7;
  QmiWlanfwRequestMemIndV01 = 53;
  QmiWlanfwRespondMemReqV01 = 54;
  QmiWlanfwRespondMemRespV01 = 54;
  QmiWlanfwMaxNumMemCfgV01 = 2;
  QmiWlanfwCapReqMsgV01MaxLen = 0;
  QmiWlanfwCapRespMsgV01MaxLen = 235;
  QmiWlanfwCapReqV01 = 36;
  QmiWlanfwCapRespV01 = 36;
  QmiWlanfwDeviceInfoReqV01 = 76;
  QmiWlanfwDeviceInfoReqMsgV01MaxLen = 0;
  QmiWlanfwBdfDownloadReqMsgV01MaxLen = 6182;
  QmiWlanfwBdfDownloadRespMsgV01MaxLen = 7;
  QmiWlanfwBdfDownloadRespV01 = 37;
  QmiWlanfwBdfDownloadReqV01 = 37;
  QmiWlanfwM3InfoReqMsgV01MaxMsgLen = 18;
  QmiWlanfwM3InfoRespMsgV01MaxMsgLen = 7;
  QmiWlanfwM3InfoRespV01 = 60;
  QmiWlanfwM3InfoReqV01 = 60;
  QmiWlanfwWlanModeReqMsgV01MaxLen = 11;
  QmiWlanfwWlanModeRespMsgV01MaxLen = 7;
  QmiWlanfwWlanCfgReqMsgV01MaxLen = 803;
  QmiWlanfwWlanCfgRespMsgV01MaxLen = 7;
  QmiWlanfwWlanIniReqMsgV01MaxLen = 4;
  QmiWlanfwWlanModeReqV01 = 34;
  QmiWlanfwWlanModeRespV01 = 34;
  QmiWlanfwWlanCfgReqV01 = 35;
  QmiWlanfwWlanCfgRespV01 = 35;
  QmiWlanfwWlanIniReqV01 = 47;
  QmiWlanfwMaxStrLenV01 = 16;
  QmiWlanfwMaxNumCeV01 = 12;
  QmiWlanfwMaxNumSvcV01 = 24;
  QmiWlanfwMaxNumShadowRegV01 = 24;
  QmiWlanfwMaxNumShadowRegV2V01 = 36;
  Ath11kQmiFileTypeBdfGolden = 0;
  Ath11kQmiFileTypeCaldata = 2;
  Ath11kQmiFileTypeEeprom = 3;
  Ath11kQmiMaxFileType = 4;
  Ath11kQmiBdfTypeBin = 0;
  Ath11kQmiBdfTypeElf = 1;
  Ath11kQmiBdfTypeRegdb = 4;
  WlanfwMemTypeEnumMinValV01 = -2147483648;
  QmiWlanfwMemTypeMsaV01 = 0;
  QmiWlanfwMemTypeDdrV01 = 1;
  QmiWlanfwMemBdfV01 = 2;
  QmiWlanfwMemM3V01 = 3;
  QmiWlanfwMemCalV01 = 4;
  QmiWlanfwMemDpdV01 = 5;
  WlanfwMemTypeEnumMaxValV01 = 2147483647;
  QmiWlfwPipedirNoneV01 = 0;
  QmiWlfwPipedirInV01 = 1;
  QmiWlfwPipedirOutV01 = 2;
  QmiWlfwPipedirInoutV01 = 3;
  QmiWlanfwCalTempIdx0V01 = 0;
  QmiWlanfwCalTempIdx1V01 = 1;
  QmiWlanfwCalTempIdx2V01 = 2;
  QmiWlanfwCalTempIdx3V01 = 3;
  QmiWlanfwCalTempIdx4V01 = 4;
  QmiWlanfwCalTempIdMaxV01 = 255;

type
  TQmiWlanfwHostCapReqMsgV01 = record
    NumClientsValid: Byte;
    NumClients: LongWord;
    WakeMsiValid: Byte;
    WakeMsi: LongWord;
    GpiosValid: Byte;
    GpiosLen: LongWord;
    Gpios: array[0..31] of LongWord;
    NmModemValid: Byte;
    NmModem: Byte;
    BdfSupportValid: Byte;
    BdfSupport: Byte;
    BdfCacheSupportValid: Byte;
    BdfCacheSupport: Byte;
    M3SupportValid: Byte;
    M3Support: Byte;
    M3CacheSupportValid: Byte;
    M3CacheSupport: Byte;
    CalFilesysSupportValid: Byte;
    CalFilesysSupport: Byte;
    CalCacheSupportValid: Byte;
    CalCacheSupport: Byte;
    CalDoneValid: Byte;
    CalDone: Byte;
    MemBucketValid: Byte;
    MemBucket: LongWord;
    MemCfgModeValid: Byte;
    MemCfgMode: Byte;
  end;
  PQmiWlanfwHostCapReqMsgV01 = ^TQmiWlanfwHostCapReqMsgV01;
  TQmiWlanfwHostCapRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
  end;
  PQmiWlanfwHostCapRespMsgV01 = ^TQmiWlanfwHostCapRespMsgV01;
  TQmiWlanfwIndRegisterReqMsgV01 = record
    FwReadyEnableValid: Byte;
    FwReadyEnable: Byte;
    InitiateCalDownloadEnableValid: Byte;
    InitiateCalDownloadEnable: Byte;
    InitiateCalUpdateEnableValid: Byte;
    InitiateCalUpdateEnable: Byte;
    MsaReadyEnableValid: Byte;
    MsaReadyEnable: Byte;
    PinConnectResultEnableValid: Byte;
    PinConnectResultEnable: Byte;
    ClientIdValid: Byte;
    ClientId: LongWord;
    RequestMemEnableValid: Byte;
    RequestMemEnable: Byte;
    FwMemReadyEnableValid: Byte;
    FwMemReadyEnable: Byte;
    FwInitDoneEnableValid: Byte;
    FwInitDoneEnable: Byte;
    RejuvenateEnableValid: Byte;
    RejuvenateEnable: LongWord;
    XoCalEnableValid: Byte;
    XoCalEnable: Byte;
    CalDoneEnableValid: Byte;
    CalDoneEnable: Byte;
  end;
  PQmiWlanfwIndRegisterReqMsgV01 = ^TQmiWlanfwIndRegisterReqMsgV01;
  TQmiWlanfwIndRegisterRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
    FwStatusValid: Byte;
    FwStatus: QWord;
  end;
  PQmiWlanfwIndRegisterRespMsgV01 = ^TQmiWlanfwIndRegisterRespMsgV01;
  TQmiWlanfwMemCfgSV01 = record
    Offset: QWord;
    Size: LongWord;
    SecureFlag: Byte;
  end;
  PQmiWlanfwMemCfgSV01 = ^TQmiWlanfwMemCfgSV01;
  TQmiWlanfwMemSegSV01 = record
    Size: LongWord;
    Kind: LongInt;
    MemCfgLen: LongWord;
    MemCfg: array[0..1] of TQmiWlanfwMemCfgSV01;
  end;
  PQmiWlanfwMemSegSV01 = ^TQmiWlanfwMemSegSV01;
  TQmiWlanfwRequestMemIndMsgV01 = record
    MemSegLen: LongWord;
    MemSeg: array[0..51] of TQmiWlanfwMemSegSV01;
  end;
  PQmiWlanfwRequestMemIndMsgV01 = ^TQmiWlanfwRequestMemIndMsgV01;
  TQmiWlanfwMemSegRespSV01 = record
    Addr: QWord;
    Size: LongWord;
    Kind: LongInt;
    Restore: Byte;
  end;
  PQmiWlanfwMemSegRespSV01 = ^TQmiWlanfwMemSegRespSV01;
  TQmiWlanfwRespondMemReqMsgV01 = record
    MemSegLen: LongWord;
    MemSeg: array[0..51] of TQmiWlanfwMemSegRespSV01;
  end;
  PQmiWlanfwRespondMemReqMsgV01 = ^TQmiWlanfwRespondMemReqMsgV01;
  TQmiWlanfwRespondMemRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
  end;
  PQmiWlanfwRespondMemRespMsgV01 = ^TQmiWlanfwRespondMemRespMsgV01;
  TQmiWlanfwFwMemReadyIndMsgV01 = record
    Placeholder: Char;
  end;
  PQmiWlanfwFwMemReadyIndMsgV01 = ^TQmiWlanfwFwMemReadyIndMsgV01;
  TQmiWlanfwFwReadyIndMsgV01 = record
    Placeholder: Char;
  end;
  PQmiWlanfwFwReadyIndMsgV01 = ^TQmiWlanfwFwReadyIndMsgV01;
  TQmiWlanfwFwColdCalDoneIndMsgV01 = record
    Placeholder: Char;
  end;
  PQmiWlanfwFwColdCalDoneIndMsgV01 = ^TQmiWlanfwFwColdCalDoneIndMsgV01;
  TQmiWlfwFwInitDoneIndMsgV01 = record
    Placeholder: Char;
  end;
  PQmiWlfwFwInitDoneIndMsgV01 = ^TQmiWlfwFwInitDoneIndMsgV01;
  TQmiWlanfwCeTgtPipeCfgSV01 = record
    PipeNum: LongWord;
    PipeDir: LongWord;
    Nentries: LongWord;
    NbytesMax: LongWord;
    Flags: LongWord;
  end;
  PQmiWlanfwCeTgtPipeCfgSV01 = ^TQmiWlanfwCeTgtPipeCfgSV01;
  TQmiWlanfwCeSvcPipeCfgSV01 = record
    ServiceId: LongWord;
    PipeDir: LongWord;
    PipeNum: LongWord;
  end;
  PQmiWlanfwCeSvcPipeCfgSV01 = ^TQmiWlanfwCeSvcPipeCfgSV01;
  TQmiWlanfwShadowRegCfgSV01 = record
    Id: Word;
    Offset: Word;
  end;
  PQmiWlanfwShadowRegCfgSV01 = ^TQmiWlanfwShadowRegCfgSV01;
  TQmiWlanfwShadowRegV2CfgSV01 = record
    Addr: LongWord;
  end;
  PQmiWlanfwShadowRegV2CfgSV01 = ^TQmiWlanfwShadowRegV2CfgSV01;
  TQmiWlanfwMemoryRegionInfoSV01 = record
    RegionAddr: QWord;
    Size: LongWord;
    SecureFlag: Byte;
  end;
  PQmiWlanfwMemoryRegionInfoSV01 = ^TQmiWlanfwMemoryRegionInfoSV01;
  TQmiWlanfwRfChipInfoSV01 = record
    ChipId: LongWord;
    ChipFamily: LongWord;
  end;
  PQmiWlanfwRfChipInfoSV01 = ^TQmiWlanfwRfChipInfoSV01;
  TQmiWlanfwRfBoardInfoSV01 = record
    BoardId: LongWord;
  end;
  PQmiWlanfwRfBoardInfoSV01 = ^TQmiWlanfwRfBoardInfoSV01;
  TQmiWlanfwSocInfoSV01 = record
    SocId: LongWord;
  end;
  PQmiWlanfwSocInfoSV01 = ^TQmiWlanfwSocInfoSV01;
  TQmiWlanfwFwVersionInfoSV01 = record
    FwVersion: LongWord;
    FwBuildTimestamp: array[0..32] of Char;
  end;
  PQmiWlanfwFwVersionInfoSV01 = ^TQmiWlanfwFwVersionInfoSV01;
  TQmiWlanfwCapRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
    ChipInfoValid: Byte;
    ChipInfo: TQmiWlanfwRfChipInfoSV01;
    BoardInfoValid: Byte;
    BoardInfo: TQmiWlanfwRfBoardInfoSV01;
    SocInfoValid: Byte;
    SocInfo: TQmiWlanfwSocInfoSV01;
    FwVersionInfoValid: Byte;
    FwVersionInfo: TQmiWlanfwFwVersionInfoSV01;
    FwBuildIdValid: Byte;
    FwBuildId: array[0..128] of Char;
    NumMacsValid: Byte;
    NumMacs: Byte;
    VoltageMvValid: Byte;
    VoltageMv: LongWord;
    TimeFreqHzValid: Byte;
    TimeFreqHz: LongWord;
    OtpVersionValid: Byte;
    OtpVersion: LongWord;
    EepromReadTimeoutValid: Byte;
    EepromReadTimeout: LongWord;
  end;
  PQmiWlanfwCapRespMsgV01 = ^TQmiWlanfwCapRespMsgV01;
  TQmiWlanfwCapReqMsgV01 = record
    Placeholder: Char;
  end;
  PQmiWlanfwCapReqMsgV01 = ^TQmiWlanfwCapReqMsgV01;
  TQmiWlanfwDeviceInfoReqMsgV01 = record
    Placeholder: Char;
  end;
  PQmiWlanfwDeviceInfoReqMsgV01 = ^TQmiWlanfwDeviceInfoReqMsgV01;
  TQmiWlanfwDeviceInfoRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
    BarAddr: QWord;
    BarSize: LongWord;
    BarAddrValid: Byte;
    BarSizeValid: Byte;
  end;
  PQmiWlanfwDeviceInfoRespMsgV01 = ^TQmiWlanfwDeviceInfoRespMsgV01;
  TQmiWlanfwBdfDownloadReqMsgV01 = record
    Valid: Byte;
    FileIdValid: Byte;
    FileId: LongInt;
    TotalSizeValid: Byte;
    TotalSize: LongWord;
    SegIdValid: Byte;
    SegId: LongWord;
    DataValid: Byte;
    DataLen: LongWord;
    Data: array[0..6143] of Byte;
    EndValid: Byte;
    Final: Byte;
    BdfTypeValid: Byte;
    BdfType: Byte;
  end;
  PQmiWlanfwBdfDownloadReqMsgV01 = ^TQmiWlanfwBdfDownloadReqMsgV01;
  TQmiWlanfwBdfDownloadRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
  end;
  PQmiWlanfwBdfDownloadRespMsgV01 = ^TQmiWlanfwBdfDownloadRespMsgV01;
  TQmiWlanfwM3InfoReqMsgV01 = record
    Addr: QWord;
    Size: LongWord;
  end;
  PQmiWlanfwM3InfoReqMsgV01 = ^TQmiWlanfwM3InfoReqMsgV01;
  TQmiWlanfwM3InfoRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
  end;
  PQmiWlanfwM3InfoRespMsgV01 = ^TQmiWlanfwM3InfoRespMsgV01;
  TQmiWlanfwWlanModeReqMsgV01 = record
    Mode: LongWord;
    HwDebugValid: Byte;
    HwDebug: Byte;
  end;
  PQmiWlanfwWlanModeReqMsgV01 = ^TQmiWlanfwWlanModeReqMsgV01;
  TQmiWlanfwWlanModeRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
  end;
  PQmiWlanfwWlanModeRespMsgV01 = ^TQmiWlanfwWlanModeRespMsgV01;
  TQmiWlanfwWlanCfgReqMsgV01 = record
    HostVersionValid: Byte;
    HostVersion: array[0..16] of Char;
    TgtCfgValid: Byte;
    TgtCfgLen: LongWord;
    TgtCfg: array[0..11] of TQmiWlanfwCeTgtPipeCfgSV01;
    SvcCfgValid: Byte;
    SvcCfgLen: LongWord;
    SvcCfg: array[0..23] of TQmiWlanfwCeSvcPipeCfgSV01;
    ShadowRegValid: Byte;
    ShadowRegLen: LongWord;
    ShadowReg: array[0..23] of TQmiWlanfwShadowRegCfgSV01;
    ShadowRegV2Valid: Byte;
    ShadowRegV2Len: LongWord;
    ShadowRegV2: array[0..35] of TQmiWlanfwShadowRegV2CfgSV01;
  end;
  PQmiWlanfwWlanCfgReqMsgV01 = ^TQmiWlanfwWlanCfgReqMsgV01;
  TQmiWlanfwWlanCfgRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
  end;
  PQmiWlanfwWlanCfgRespMsgV01 = ^TQmiWlanfwWlanCfgRespMsgV01;
  TQmiWlanfwWlanIniReqMsgV01 = record
    EnablefwlogValid: Byte;
    Enablefwlog: Byte;
  end;
  PQmiWlanfwWlanIniReqMsgV01 = ^TQmiWlanfwWlanIniReqMsgV01;
  TQmiWlanfwWlanIniRespMsgV01 = record
    Resp: TQmiResponseTypeV01;
  end;
  PQmiWlanfwWlanIniRespMsgV01 = ^TQmiWlanfwWlanIniRespMsgV01;

const
  QmiWlanfwHostCapReqMsgV01Elements: array[0..27] of TQmiElementInfo = (
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 0; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $10; Offset: 4; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $11; Offset: 8; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $11; Offset: 12; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $12; Offset: 16; Elements: nil),
    (DataType: 2; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $12; Offset: 20; Elements: nil),
    (DataType: 5; ElementLength: 32; ElementSize: 4; ArrayType: 2; TlvType: $12; Offset: 24; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $13; Offset: 152; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $13; Offset: 153; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 154; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 155; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $15; Offset: 156; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $15; Offset: 157; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $16; Offset: 158; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $16; Offset: 159; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $17; Offset: 160; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $17; Offset: 161; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $18; Offset: 162; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $18; Offset: 163; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $19; Offset: 164; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $19; Offset: 165; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1A; Offset: 166; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1A; Offset: 167; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1B; Offset: 168; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $1B; Offset: 172; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1C; Offset: 176; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1C; Offset: 177; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwHostCapRespMsgV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwIndRegisterReqMsgV01Elements: array[0..24] of TQmiElementInfo = (
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 0; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 1; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $11; Offset: 2; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $11; Offset: 3; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $12; Offset: 4; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $12; Offset: 5; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $13; Offset: 6; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $13; Offset: 7; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 8; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 9; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $15; Offset: 10; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $15; Offset: 12; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $16; Offset: 16; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $16; Offset: 17; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $17; Offset: 18; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $17; Offset: 19; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $18; Offset: 20; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $18; Offset: 21; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $19; Offset: 22; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $19; Offset: 24; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1A; Offset: 28; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1A; Offset: 29; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1B; Offset: 30; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $1B; Offset: 31; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwIndRegisterRespMsgV01Elements: array[0..3] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 4; Elements: nil),
    (DataType: 6; ElementLength: 1; ElementSize: 8; ArrayType: 0; TlvType: $10; Offset: 8; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwMemCfgSV01Elements: array[0..3] of TQmiElementInfo = (
    (DataType: 6; ElementLength: 1; ElementSize: 8; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 8; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $00; Offset: 12; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwMemSegSV01Elements: array[0..4] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 8; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 4; Elements: nil),
    (DataType: 2; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $00; Offset: 8; Elements: nil),
    (DataType: 9; ElementLength: 2; ElementSize: 16; ArrayType: 2; TlvType: $00; Offset: 16; Elements: @QmiWlanfwMemCfgSV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwRequestMemIndMsgV01Elements: array[0..2] of TQmiElementInfo = (
    (DataType: 2; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $01; Offset: 0; Elements: nil),
    (DataType: 9; ElementLength: 52; ElementSize: 48; ArrayType: 2; TlvType: $01; Offset: 8; Elements: @QmiWlanfwMemSegSV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwMemSegRespSV01Elements: array[0..4] of TQmiElementInfo = (
    (DataType: 6; ElementLength: 1; ElementSize: 8; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 8; Elements: nil),
    (DataType: 8; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 12; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $00; Offset: 16; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwRespondMemReqMsgV01Elements: array[0..2] of TQmiElementInfo = (
    (DataType: 2; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $01; Offset: 0; Elements: nil),
    (DataType: 9; ElementLength: 52; ElementSize: 24; ArrayType: 2; TlvType: $01; Offset: 8; Elements: @QmiWlanfwMemSegRespSV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwRespondMemRespMsgV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwCapReqMsgV01Elements: array[0..0] of TQmiElementInfo = (
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwDeviceInfoReqMsgV01Elements: array[0..0] of TQmiElementInfo = (
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlfwDeviceInfoRespMsgV01Elements: array[0..5] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 20; Elements: nil),
    (DataType: 6; ElementLength: 1; ElementSize: 8; ArrayType: 0; TlvType: $10; Offset: 8; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $11; Offset: 21; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $11; Offset: 16; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwRfChipInfoSV01Elements: array[0..2] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 4; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwRfBoardInfoSV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwSocInfoSV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwFwVersionInfoSV01Elements: array[0..2] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 10; ElementLength: 33; ElementSize: 1; ArrayType: 0; TlvType: $00; Offset: 4; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwCapRespMsgV01Elements: array[0..21] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 4; Elements: nil),
    (DataType: 9; ElementLength: 1; ElementSize: 8; ArrayType: 0; TlvType: $10; Offset: 8; Elements: @QmiWlanfwRfChipInfoSV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $11; Offset: 16; Elements: nil),
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $11; Offset: 20; Elements: @QmiWlanfwRfBoardInfoSV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $12; Offset: 24; Elements: nil),
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $12; Offset: 28; Elements: @QmiWlanfwSocInfoSV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $13; Offset: 32; Elements: nil),
    (DataType: 9; ElementLength: 1; ElementSize: 40; ArrayType: 0; TlvType: $13; Offset: 36; Elements: @QmiWlanfwFwVersionInfoSV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 76; Elements: nil),
    (DataType: 10; ElementLength: 129; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 77; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $15; Offset: 206; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $15; Offset: 207; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $16; Offset: 208; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $16; Offset: 212; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $17; Offset: 216; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $17; Offset: 220; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $18; Offset: 224; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $18; Offset: 228; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $19; Offset: 232; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $19; Offset: 236; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwBdfDownloadReqMsgV01Elements: array[0..14] of TQmiElementInfo = (
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $01; Offset: 0; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 1; Elements: nil),
    (DataType: 8; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $10; Offset: 4; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $11; Offset: 8; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $11; Offset: 12; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $12; Offset: 16; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $12; Offset: 20; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $13; Offset: 24; Elements: nil),
    (DataType: 2; ElementLength: 1; ElementSize: 2; ArrayType: 0; TlvType: $13; Offset: 28; Elements: nil),
    (DataType: 3; ElementLength: 6144; ElementSize: 1; ArrayType: 2; TlvType: $13; Offset: 32; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 6176; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 6177; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $15; Offset: 6178; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $15; Offset: 6179; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwBdfDownloadRespMsgV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwM3InfoReqMsgV01Elements: array[0..2] of TQmiElementInfo = (
    (DataType: 6; ElementLength: 1; ElementSize: 8; ArrayType: 0; TlvType: $01; Offset: 0; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 8; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwM3InfoRespMsgV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwCeTgtPipeCfgSV01Elements: array[0..5] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 8; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 4; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 8; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 12; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 16; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwCeSvcPipeCfgSV01Elements: array[0..3] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 8; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 4; Elements: nil),
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 8; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwShadowRegCfgSV01Elements: array[0..2] of TQmiElementInfo = (
    (DataType: 4; ElementLength: 1; ElementSize: 2; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 4; ElementLength: 1; ElementSize: 2; ArrayType: 0; TlvType: $00; Offset: 2; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwShadowRegV2CfgSV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwWlanModeReqMsgV01Elements: array[0..3] of TQmiElementInfo = (
    (DataType: 5; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $01; Offset: 0; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 4; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 5; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwWlanModeRespMsgV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwWlanCfgReqMsgV01Elements: array[0..14] of TQmiElementInfo = (
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 0; Elements: nil),
    (DataType: 10; ElementLength: 17; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 1; Elements: nil),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $11; Offset: 18; Elements: nil),
    (DataType: 2; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $11; Offset: 20; Elements: nil),
    (DataType: 9; ElementLength: 12; ElementSize: 20; ArrayType: 2; TlvType: $11; Offset: 24; Elements: @QmiWlanfwCeTgtPipeCfgSV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $12; Offset: 264; Elements: nil),
    (DataType: 2; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $12; Offset: 268; Elements: nil),
    (DataType: 9; ElementLength: 24; ElementSize: 12; ArrayType: 2; TlvType: $12; Offset: 272; Elements: @QmiWlanfwCeSvcPipeCfgSV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $13; Offset: 560; Elements: nil),
    (DataType: 2; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $13; Offset: 564; Elements: nil),
    (DataType: 9; ElementLength: 24; ElementSize: 4; ArrayType: 2; TlvType: $13; Offset: 568; Elements: @QmiWlanfwShadowRegCfgSV01Elements[0]),
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 664; Elements: nil),
    (DataType: 2; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $14; Offset: 668; Elements: nil),
    (DataType: 9; ElementLength: 36; ElementSize: 4; ArrayType: 2; TlvType: $14; Offset: 672; Elements: @QmiWlanfwShadowRegV2CfgSV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwWlanCfgRespMsgV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwMemReadyIndMsgV01Elements: array[0..0] of TQmiElementInfo = (
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwFwReadyIndMsgV01Elements: array[0..0] of TQmiElementInfo = (
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwColdBootCalDoneIndMsgV01Elements: array[0..0] of TQmiElementInfo = (
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwWlanIniReqMsgV01Elements: array[0..2] of TQmiElementInfo = (
    (DataType: 1; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 0; Elements: nil),
    (DataType: 3; ElementLength: 1; ElementSize: 1; ArrayType: 0; TlvType: $10; Offset: 1; Elements: nil),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlanfwWlanIniRespMsgV01Elements: array[0..1] of TQmiElementInfo = (
    (DataType: 9; ElementLength: 1; ElementSize: 4; ArrayType: 0; TlvType: $02; Offset: 0; Elements: @QmiResponseTypeV01Elements[0]),
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));
  QmiWlfwFwInitDoneIndMsgV01Elements: array[0..0] of TQmiElementInfo = (
    (DataType: 0; ElementLength: 0; ElementSize: 0; ArrayType: 0; TlvType: $00; Offset: 0; Elements: nil));

implementation

end.
