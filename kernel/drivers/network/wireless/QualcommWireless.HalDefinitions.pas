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

  Generated from Linux 7.3.7's drivers/net/wireless/ath/ath11k (hw.h, hal*.h, rx_desc.h, ce.h, htc.h, dp*.h, core.h, hw.c, ce.c, hal.c, core.c),
  licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2020 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the conditions of the BSD-3-Clause-Clear
  licence are met; NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT
  RIGHTS ARE GRANTED BY THIS LICENSE.
}

{
  ath11k's HAL, copy engine, HTC and HTT definitions, made by
  tools/WirelessTest/make-qualcomm-wlan.py from Linux's headers with the
  numbers gcc has: records laid out at gcc's offsets, #defines and enum
  members, and hw.c's, ce.c's and hal.c's tables. Do not edit; run the
  script again.
}
unit QualcommWireless.HalDefinitions;

{$mode objfpc}

interface

const
  Nl80211Band2ghz = 0;
  Nl80211Band5ghz = 1;
  Nl80211Band60ghz = 2;
  Nl80211Band6ghz = 3;
  Nl80211BandS1ghz = 4;
  Nl80211BandLc = 5;
  NumNl80211Bands = 6;
  BufferAddrInfo0Addr = $FFFFFFFF;
  BufferAddrInfo1Addr = $FF;
  BufferAddrInfo1RetBufMgr = $700;
  BufferAddrInfo1SwCookie = $FFFFF800;
  HalTlvHdrTag = $3FE;
  HalTlvHdrLen = $3FFFC00;
  HalTlvUsrId = $FC000000;
  HalTlvAlign = 4;
  RxMpduDescInfo0MsduCount = $FF;
  RxMpduDescInfo0SeqNum = $FFF00;
  RxMpduDescInfo0FragFlag = $100000;
  RxMpduDescInfo0MpduRetry = $200000;
  RxMpduDescInfo0AmpduFlag = $400000;
  RxMpduDescInfo0BarFrame = $800000;
  RxMpduDescInfo0ValidPn = $1000000;
  RxMpduDescInfo0ValidSa = $2000000;
  RxMpduDescInfo0SaIdxTimeout = $4000000;
  RxMpduDescInfo0ValidDa = $8000000;
  RxMpduDescInfo0DaMcbc = $10000000;
  RxMpduDescInfo0DaIdxTimeout = $20000000;
  RxMpduDescInfo0RawMpdu = $40000000;
  RxMpduDescMetaDataPeerId = $FFFF;
  RxMsduDescInfo0FirstMsduInMpdu = 1;
  RxMsduDescInfo0LastMsduInMpdu = 2;
  RxMsduDescInfo0MsduContinuation = 4;
  RxMsduDescInfo0MsduLength = $1FFF8;
  RxMsduDescInfo0ReoDestInd = $3E0000;
  RxMsduDescInfo0MsduDrop = $400000;
  RxMsduDescInfo0ValidSa = $800000;
  RxMsduDescInfo0SaIdxTimeout = $1000000;
  RxMsduDescInfo0ValidDa = $2000000;
  RxMsduDescInfo0DaMcbc = $4000000;
  RxMsduDescInfo0DaIdxTimeout = $8000000;
  HalReoDestRingInfo0QueueAddrHi = $FF;
  HalReoDestRingInfo0BufferType = $100;
  HalReoDestRingInfo0PushReason = $600;
  HalReoDestRingInfo0ErrorCode = $F800;
  HalReoDestRingInfo0RxQueueNum = $FFFF0000;
  HalReoDestRingInfo1ReorderInfoValid = 1;
  HalReoDestRingInfo1ReorderOpcode = $1E;
  HalReoDestRingInfo1ReorderSlotIdx = $1FE0;
  HalReoDestRingInfo2RingId = $FF00000;
  HalReoDestRingInfo2LoopingCount = $F0000000;
  HalReoEntrRingInfo0QueueAddrHi = $FF;
  HalReoEntrRingInfo0MpduByteCount = $3FFF00;
  HalReoEntrRingInfo0DestInd = $7C00000;
  HalReoEntrRingInfo0FramelessBar = $8000000;
  HalReoEntrRingInfo1RxdmaPushReason = 3;
  HalReoEntrRingInfo1RxdmaErrorCode = $7C;
  HalSwMonRingInfo0RxdmaPushReason = 3;
  HalSwMonRingInfo0RxdmaErrorCode = $7C;
  HalSwMonRingInfo0MpduFragNumber = $780;
  HalSwMonRingInfo0FramelessBar = $800;
  HalSwMonRingInfo0StatusBufCnt = $F000;
  HalSwMonRingInfo0EndOfPpdu = $10000;
  HalSwMonRingInfo1PhyPpduId = $FFFF;
  HalSwMonRingInfo1RingId = $FF00000;
  HalSwMonRingInfo1LoopingCount = $F0000000;
  HalReoCmdHdrInfo0CmdNumber = $FFFF;
  HalReoCmdHdrInfo0StatusRequired = $10000;
  HalReoGetQueueStatsInfo0QueueAddrHi = $FF;
  HalReoGetQueueStatsInfo0ClearStats = $100;
  HalReoFlushQueueInfo0DescAddrHi = $FF;
  HalReoFlushQueueInfo0BlockDescAddr = $100;
  HalReoFlushQueueInfo0BlockResrcIdx = $600;
  HalReoFlushCacheInfo0CacheAddrHi = $FF;
  HalReoFlushCacheInfo0FwdAllMpdus = $100;
  HalReoFlushCacheInfo0ReleaseBlockIdx = $200;
  HalReoFlushCacheInfo0BlockResrcIdx = $C00;
  HalReoFlushCacheInfo0FlushWoInvalidate = $1000;
  HalReoFlushCacheInfo0BlockCacheUsage = $2000;
  HalReoFlushCacheInfo0FlushAll = $4000;
  HalTclDataCmdInfo0DescType = 1;
  HalTclDataCmdInfo0Epd = 2;
  HalTclDataCmdInfo0EncapType = $C;
  HalTclDataCmdInfo0EncryptType = $F0;
  HalTclDataCmdInfo0SrcBufSwap = $100;
  HalTclDataCmdInfo0LnkMetaSwap = $200;
  HalTclDataCmdInfo0SearchType = $3000;
  HalTclDataCmdInfo0AddrEn = $C000;
  HalTclDataCmdInfo0CmdNum = $FFFF0000;
  HalTclDataCmdInfo1DataLen = $FFFF;
  HalTclDataCmdInfo1Ip4CksumEn = $10000;
  HalTclDataCmdInfo1Udp4CksumEn = $20000;
  HalTclDataCmdInfo1Udp6CksumEn = $40000;
  HalTclDataCmdInfo1Tcp4CksumEn = $80000;
  HalTclDataCmdInfo1Tcp6CksumEn = $100000;
  HalTclDataCmdInfo1ToFw = $200000;
  HalTclDataCmdInfo1PktOffset = $FF800000;
  HalTclDataCmdInfo2BufTimestamp = $7FFFF;
  HalTclDataCmdInfo2BufTValid = $80000;
  HalIpq8074TclDataCmdInfo2MeshEnable = $100000;
  HalTclDataCmdInfo2TidOverwrite = $200000;
  HalTclDataCmdInfo2Tid = $3C00000;
  HalTclDataCmdInfo2LmacId = $C000000;
  HalTclDataCmdInfo3DscpTidTableIdx = $3F;
  HalTclDataCmdInfo3SearchIndex = $3FFFFC0;
  HalTclDataCmdInfo3CacheSetNum = $3C000000;
  HalQcn9074TclDataCmdInfo3MeshEnable = $C0000000;
  HalTclDataCmdInfo4RingId = $FF00000;
  HalTclDataCmdInfo4LoopingCount = $F0000000;
  HalTclDescLen = $1C;
  HalTclGseCmdInfo0CtrlBufAddrHi = $FF;
  HalTclGseCmdInfo0GseCtrl = $F00;
  HalTclGseCmdInfo0GseSel = $1000;
  HalTclGseCmdInfo0StatusDestRingId = $2000;
  HalTclGseCmdInfo0Swap = $4000;
  HalTclGseCmdInfo1RingId = $FF00000;
  HalTclGseCmdInfo1LoopingCount = $F0000000;
  HalTclStatusRingInfo0GseCtrl = $F;
  HalTclStatusRingInfo0GseSel = $10;
  HalTclStatusRingInfo0CacheOpRes = $60;
  HalTclStatusRingInfo0MsduCnt = $FFFFFF00;
  HalTclStatusRingInfo1HashIdx = $FFFFF;
  HalTclStatusRingInfo2RingId = $FF00000;
  HalTclStatusRingInfo2LoopingCount = $F0000000;
  HalCeSrcDescAddrInfoAddrHi = $FF;
  HalCeSrcDescAddrInfoHashEn = $100;
  HalCeSrcDescAddrInfoByteSwap = $200;
  HalCeSrcDescAddrInfoDestSwap = $400;
  HalCeSrcDescAddrInfoGather = $800;
  HalCeSrcDescAddrInfoLen = $FFFF0000;
  HalCeSrcDescMetaInfoData = $FFFF;
  HalCeSrcDescFlagsRingId = $FF00000;
  HalCeSrcDescFlagsLoopCnt = $F0000000;
  HalCeDestDescAddrInfoAddrHi = $FF;
  HalCeDestDescAddrInfoRingId = $FF00000;
  HalCeDestDescAddrInfoLoopCnt = $F0000000;
  HalCeDstStatusDescFlagsHashEn = $100;
  HalCeDstStatusDescFlagsByteSwap = $200;
  HalCeDstStatusDescFlagsDestSwap = $400;
  HalCeDstStatusDescFlagsGather = $800;
  HalCeDstStatusDescFlagsLen = $FFFF0000;
  HalCeDstStatusDescMetaInfoData = $FFFF;
  HalCeDstStatusDescMetaInfoRingId = $FF00000;
  HalCeDstStatusDescMetaInfoLoopCnt = $F0000000;
  HalTxRateStatsInfo0Valid = 1;
  HalTxRateStatsInfo0Bw = 6;
  HalTxRateStatsInfo0PktType = $78;
  HalTxRateStatsInfo0Stbc = $80;
  HalTxRateStatsInfo0Ldpc = $100;
  HalTxRateStatsInfo0Sgi = $600;
  HalTxRateStatsInfo0Mcs = $7800;
  HalTxRateStatsInfo0OfdmaTx = $8000;
  HalTxRateStatsInfo0TonesInRu = $FFF0000;
  HalWbmReleaseInfo0RelSrcModule = 7;
  HalWbmReleaseInfo0BmAction = $38;
  HalWbmReleaseInfo0DescType = $1C0;
  HalWbmReleaseInfo0FirstMsduIdx = $1E00;
  HalWbmReleaseInfo0TqmReleaseReason = $1E000;
  HalWbmReleaseInfo0RxdmaPushReason = $60000;
  HalWbmReleaseInfo0RxdmaErrorCode = $F80000;
  HalWbmReleaseInfo0ReoPushReason = $3000000;
  HalWbmReleaseInfo0ReoErrorCode = $7C000000;
  HalWbmReleaseInfo0WbmInternalError = $80000000;
  HalWbmReleaseInfo1TqmStatusNumber = $FFFFFF;
  HalWbmReleaseInfo1TransmitCount = $7F000000;
  HalWbmReleaseInfo2AckFrameRssi = $FF;
  HalWbmReleaseInfo2SwRelDetailsValid = $100;
  HalWbmReleaseInfo2FirstMsdu = $200;
  HalWbmReleaseInfo2LastMsdu = $400;
  HalWbmReleaseInfo2MsduInAmsdu = $800;
  HalWbmReleaseInfo2FwTxNotifFrame = $1000;
  HalWbmReleaseInfo2BufferTimestamp = $FFFFE000;
  HalWbmReleaseInfo3PeerId = $FFFF;
  HalWbmReleaseInfo3Tid = $F0000;
  HalWbmReleaseInfo3RingId = $FF00000;
  HalWbmReleaseInfo3LoopingCount = $F0000000;
  HalWbmRelHttTxCompInfo0Status = $1E00;
  HalWbmRelHttTxCompInfo0ReinjReason = $1E000;
  HalWbmRelHttTxCompInfo0ExpFrame = $20000;
  HalDescReoOwned = 4;
  HalDescReoQueueDesc = 8;
  HalDescReoQueueExtDesc = 9;
  HalDescReoNonQosTid = $10;
  HalDescHdrInfo0Owner = $F;
  HalDescHdrInfo0BufType = $F0;
  HalDescHdrInfo0DbgReserved = $FFFFFF00;
  HalRxMsduLnkInfo0RxQueueNumber = $FFFF;
  HalRxMsduLnkInfo0FirstMsduLnk = $10000;
  HalRxReoQueueRxQueueNumber = $FFFF;
  HalRxReoQueueInfo0Vld = 1;
  HalRxReoQueueInfo0AssocLnkDescCounter = 6;
  HalRxReoQueueInfo0DisDupDetection = 8;
  HalRxReoQueueInfo0SoftReorderEn = $10;
  HalRxReoQueueInfo0Ac = $60;
  HalRxReoQueueInfo0Bar = $80;
  HalRxReoQueueInfo0Retry = $100;
  HalRxReoQueueInfo0Check2kMode = $200;
  HalRxReoQueueInfo0OorMode = $400;
  HalRxReoQueueInfo0BaWindowSize = $7F800;
  HalRxReoQueueInfo0PnCheck = $80000;
  HalRxReoQueueInfo0EvenPn = $100000;
  HalRxReoQueueInfo0UnevenPn = $200000;
  HalRxReoQueueInfo0PnHandleEnable = $400000;
  HalRxReoQueueInfo0PnSize = $1800000;
  HalRxReoQueueInfo0IgnoreAmpduFlg = $2000000;
  HalRxReoQueueInfo1Svld = 1;
  HalRxReoQueueInfo1Ssn = $1FFE;
  HalRxReoQueueInfo1CurrentIdx = $1FE000;
  HalRxReoQueueInfo1Seq2kErr = $200000;
  HalRxReoQueueInfo1PnErr = $400000;
  HalRxReoQueueInfo1PnValid = $80000000;
  HalRxReoQueueInfo2MpduCount = $7F;
  HalRxReoQueueInfo2MsduCount = 7;
  HalRxReoQueueInfo3TimeoutCount = $3F0;
  HalRxReoQueueInfo3FwdDueToBarCnt = $FC00;
  HalRxReoQueueInfo3DuplicateCount = $FFFF0000;
  HalRxReoQueueInfo4FrameInOrdCount = $FFFFFF;
  HalRxReoQueueInfo4BarRecvdCount = $FF000000;
  HalRxReoQueueInfo5LateRxMpduCount = $FFF;
  HalRxReoQueueInfo5WindowJump2k = $F000;
  HalRxReoQueueInfo5HoleCount = $FFFF0000;
  HalReoUpdRxQueueInfo0QueueAddrHi = $FF;
  HalReoUpdRxQueueInfo0UpdRxQueueNum = $100;
  HalReoUpdRxQueueInfo0UpdVld = $200;
  HalReoUpdRxQueueInfo0UpdAssocLnkDescCnt = $400;
  HalReoUpdRxQueueInfo0UpdDisDupDetection = $800;
  HalReoUpdRxQueueInfo0UpdSoftReorderEn = $1000;
  HalReoUpdRxQueueInfo0UpdAc = $2000;
  HalReoUpdRxQueueInfo0UpdBar = $4000;
  HalReoUpdRxQueueInfo0UpdRetry = $8000;
  HalReoUpdRxQueueInfo0UpdCheck2kMode = $10000;
  HalReoUpdRxQueueInfo0UpdOorMode = $20000;
  HalReoUpdRxQueueInfo0UpdBaWindowSize = $40000;
  HalReoUpdRxQueueInfo0UpdPnCheck = $80000;
  HalReoUpdRxQueueInfo0UpdEvenPn = $100000;
  HalReoUpdRxQueueInfo0UpdUnevenPn = $200000;
  HalReoUpdRxQueueInfo0UpdPnHandleEnable = $400000;
  HalReoUpdRxQueueInfo0UpdPnSize = $800000;
  HalReoUpdRxQueueInfo0UpdIgnoreAmpduFlg = $1000000;
  HalReoUpdRxQueueInfo0UpdSvld = $2000000;
  HalReoUpdRxQueueInfo0UpdSsn = $4000000;
  HalReoUpdRxQueueInfo0UpdSeq2kErr = $8000000;
  HalReoUpdRxQueueInfo0UpdPnErr = $10000000;
  HalReoUpdRxQueueInfo0UpdPnValid = $20000000;
  HalReoUpdRxQueueInfo0UpdPn = $40000000;
  HalReoUpdRxQueueInfo1RxQueueNumber = $FFFF;
  HalReoUpdRxQueueInfo1Vld = $10000;
  HalReoUpdRxQueueInfo1AssocLnkDescCounter = $60000;
  HalReoUpdRxQueueInfo1DisDupDetection = $80000;
  HalReoUpdRxQueueInfo1SoftReorderEn = $100000;
  HalReoUpdRxQueueInfo1Ac = $600000;
  HalReoUpdRxQueueInfo1Bar = $800000;
  HalReoUpdRxQueueInfo1Retry = $1000000;
  HalReoUpdRxQueueInfo1Check2kMode = $2000000;
  HalReoUpdRxQueueInfo1OorMode = $4000000;
  HalReoUpdRxQueueInfo1PnCheck = $8000000;
  HalReoUpdRxQueueInfo1EvenPn = $10000000;
  HalReoUpdRxQueueInfo1UnevenPn = $20000000;
  HalReoUpdRxQueueInfo1PnHandleEnable = $40000000;
  HalReoUpdRxQueueInfo1IgnoreAmpduFlg = $80000000;
  HalReoUpdRxQueueInfo2BaWindowSize = $FF;
  HalReoUpdRxQueueInfo2PnSize = $300;
  HalReoUpdRxQueueInfo2Svld = $400;
  HalReoUpdRxQueueInfo2Ssn = $7FF800;
  HalReoUpdRxQueueInfo2Seq2kErr = $800000;
  HalReoUpdRxQueueInfo2PnErr = $1000000;
  HalReoUpdRxQueueInfo2PnValid = $2000000;
  HalReoUnblockCacheInfo0UnblkCache = 1;
  HalReoUnblockCacheInfo0ResourceIdx = 6;
  HalReoStatusHdrInfo0StatusNum = $FFFF;
  HalReoStatusHdrInfo0ExecTime = $3FF0000;
  HalReoStatusHdrInfo0ExecStatus = $C000000;
  HalReoGetQueueStatsStatusInfo0Ssn = $FFF;
  HalReoGetQueueStatsStatusInfo0CurIdx = $FF000;
  HalReoGetQueueStatsStatusInfo1MpduCount = $7F;
  HalReoGetQueueStatsStatusInfo1MsduCount = $FFFFFF80;
  HalReoGetQueueStatsStatusInfo2TimeoutCount = $3F0;
  HalReoGetQueueStatsStatusInfo2FdtbCount = $FC00;
  HalReoGetQueueStatsStatusInfo2DuplicateCount = $FFFF0000;
  HalReoGetQueueStatsStatusInfo3FioCount = $FFFFFF;
  HalReoGetQueueStatsStatusInfo3BarRcvdCnt = $FF000000;
  HalReoGetQueueStatsStatusInfo4LateRxMpdu = $FFF;
  HalReoGetQueueStatsStatusInfo4WindowJmp2k = $F000;
  HalReoGetQueueStatsStatusInfo4HoleCount = $FFFF0000;
  HalReoGetQueueStatsStatusInfo5LoopingCnt = $F0000000;
  HalReoStatusLoopCnt = $F0000000;
  HalReoFlushQueueInfo0ErrDetected = 1;
  HalReoFlushQueueInfo0Rsvd = $FFFFFFFE;
  HalReoFlushQueueInfo1Rsvd = $FFFFFFF;
  HalReoFlushCacheStatusInfo0IsErr = 1;
  HalReoFlushCacheStatusInfo0BlockErrCode = 6;
  HalReoFlushCacheStatusInfo0FlushStatusHit = $100;
  HalReoFlushCacheStatusInfo0FlushDescType = $E00;
  HalReoFlushCacheStatusInfo0FlushClientId = $F000;
  HalReoFlushCacheStatusInfo0FlushErr = $30000;
  HalReoFlushCacheStatusInfo0FlushCount = $3FC0000;
  HalReoUnblockCacheStatusInfo0IsErr = 1;
  HalReoUnblockCacheStatusInfo0Type = 2;
  HalReoFlushTimeoutStatusInfo0IsErr = 1;
  HalReoFlushTimeoutStatusInfo0ListEmpty = 2;
  HalReoFlushTimeoutStatusInfo1RelDescCount = $FFFF;
  HalReoFlushTimeoutStatusInfo1FwdBufCount = $FFFF0000;
  HalReoDescThreshStatusInfo0ThreshIndex = 3;
  HalReoDescThreshStatusInfo1LinkDescCounter0 = $FFFFFF;
  HalReoDescThreshStatusInfo2LinkDescCounter1 = $FFFFFF;
  HalReoDescThreshStatusInfo3LinkDescCounter2 = $FFFFFF;
  HalReoDescThreshStatusInfo4LinkDescCounterSum = $3FFFFFF;
  HalMactxCbfStart = 0;
  HalPhyrxData = 1;
  HalPhyrxCbfDataResp = 2;
  HalPhyrxAbortRequest = 3;
  HalPhyrxUserAbortNotification = 4;
  HalMactxDataResp = 5;
  HalMactxCbfData = 6;
  HalMactxCbfDone = 7;
  HalMacrxCbfReadRequest = 8;
  HalMacrxCbfDataRequest = 9;
  HalMacrxExpectNdpReception = $A;
  HalMacrxFreezeCaptureChannel = $B;
  HalMacrxNdpTimeout = $C;
  HalMacrxAbortAck = $D;
  HalMacrxReqImplicitFb = $E;
  HalMacrxChainMask = $F;
  HalMacrxNapUser = $10;
  HalMacrxAbortRequest = $11;
  HalPhytxOtherTransmitInfo16 = $12;
  HalPhytxAbortAck = $13;
  HalPhytxAbortRequest = $14;
  HalPhytxPktEnd = $15;
  HalPhytxPpduHeaderInfoRequest = $16;
  HalPhytxRequestCtrlInfo = $17;
  HalPhytxDataRequest = $18;
  HalPhytxBfCvLoadingDone = $19;
  HalPhytxNapAck = $1A;
  HalPhytxNapDone = $1B;
  HalPhytxOffAck = $1C;
  HalPhytxOnAck = $1D;
  HalPhytxSynthOffAck = $1E;
  HalPhytxDebug16 = $1F;
  HalMactxAbortRequest = $20;
  HalMactxAbortAck = $21;
  HalMactxPktEnd = $22;
  HalMactxPrePhyDesc = $23;
  HalMactxBfParamsCommon = $24;
  HalMactxBfParamsPerUser = $25;
  HalMactxPrefetchCv = $26;
  HalMactxUserDescCommon = $27;
  HalMactxUserDescPerUser = $28;
  HalExampleUserTlv16 = $29;
  HalExampleTlv16 = $2A;
  HalMactxPhyOff = $2B;
  HalMactxPhyOn = $2C;
  HalMactxSynthOff = $2D;
  HalMactxExpectCbfCommon = $2E;
  HalMactxExpectCbfPerUser = $2F;
  HalMactxPhyDesc = $30;
  HalMactxLSigA = $31;
  HalMactxLSigB = $32;
  HalMactxHtSig = $33;
  HalMactxVhtSigA = $34;
  HalMactxVhtSigBSu20 = $35;
  HalMactxVhtSigBSu40 = $36;
  HalMactxVhtSigBSu80 = $37;
  HalMactxVhtSigBSu160 = $38;
  HalMactxVhtSigBMu20 = $39;
  HalMactxVhtSigBMu40 = $3A;
  HalMactxVhtSigBMu80 = $3B;
  HalMactxVhtSigBMu160 = $3C;
  HalMactxService = $3D;
  HalMactxHeSigASu = $3E;
  HalMactxHeSigAMuDl = $3F;
  HalMactxHeSigAMuUl = $40;
  HalMactxHeSigB1Mu = $41;
  HalMactxHeSigB2Mu = $42;
  HalMactxHeSigB2Ofdma = $43;
  HalMactxDeleteCv = $44;
  HalMactxMuUplinkCommon = $45;
  HalMactxMuUplinkUserSetup = $46;
  HalMactxOtherTransmitInfo = $47;
  HalMactxPhyNap = $48;
  HalMactxDebug = $49;
  HalPhyrxAbortAck = $4A;
  HalPhyrxGeneratedCbfDetails = $4B;
  HalPhyrxRssiLegacy = $4C;
  HalPhyrxRssiHt = $4D;
  HalPhyrxUserInfo = $4E;
  HalPhyrxPktEnd = $4F;
  HalPhyrxDebug = $50;
  HalPhyrxCbfTransferDone = $51;
  HalPhyrxCbfTransferAbort = $52;
  HalPhyrxLSigA = $53;
  HalPhyrxLSigB = $54;
  HalPhyrxHtSig = $55;
  HalPhyrxVhtSigA = $56;
  HalPhyrxVhtSigBSu20 = $57;
  HalPhyrxVhtSigBSu40 = $58;
  HalPhyrxVhtSigBSu80 = $59;
  HalPhyrxVhtSigBSu160 = $5A;
  HalPhyrxVhtSigBMu20 = $5B;
  HalPhyrxVhtSigBMu40 = $5C;
  HalPhyrxVhtSigBMu80 = $5D;
  HalPhyrxVhtSigBMu160 = $5E;
  HalPhyrxHeSigASu = $5F;
  HalPhyrxHeSigAMuDl = $60;
  HalPhyrxHeSigAMuUl = $61;
  HalPhyrxHeSigB1Mu = $62;
  HalPhyrxHeSigB2Mu = $63;
  HalPhyrxHeSigB2Ofdma = $64;
  HalPhyrxOtherReceiveInfo = $65;
  HalPhyrxCommonUserInfo = $66;
  HalPhyrxDataDone = $67;
  HalReceiveRssiInfo = $68;
  HalReceiveUserInfo = $69;
  HalMimoControlInfo = $6A;
  HalRxLocationInfo = $6B;
  HalCoexTxReq = $6C;
  HalDummy = $6D;
  HalRxTimingOffsetInfo = $6E;
  HalExampleTlv32Name = $6F;
  HalMpduLimit = $70;
  HalNaLengthEnd = $71;
  HalOleBufStatus = $72;
  HalPcuPpduSetupDone = $73;
  HalPcuPpduSetupEnd = $74;
  HalPcuPpduSetupInit = $75;
  HalPcuPpduSetupStart = $76;
  HalPdgFesSetup = $77;
  HalPdgResponse = $78;
  HalPdgTxReq = $79;
  HalSchWaitInstr = $7A;
  HalSchedulerTlv = $7B;
  HalTqmFlowEmptyStatus = $7C;
  HalTqmFlowNotEmptyStatus = $7D;
  HalTqmGenMpduLengthList = $7E;
  HalTqmGenMpduLengthListStatus = $7F;
  HalTqmGenMpdus = $80;
  HalTqmGenMpdusStatus = $81;
  HalTqmRemoveMpdu = $82;
  HalTqmRemoveMpduStatus = $83;
  HalTqmRemoveMsdu = $84;
  HalTqmRemoveMsduStatus = $85;
  HalTqmUpdateTxMpduCount = $86;
  HalTqmWriteCmd = $87;
  HalOfdmaTriggerDetails = $88;
  HalTxData = $89;
  HalTxFesSetup = $8A;
  HalRxPacket = $8B;
  HalExpectedResponse = $8C;
  HalTxMpduEnd = $8D;
  HalTxMpduStart = $8E;
  HalTxMsduEnd = $8F;
  HalTxMsduStart = $90;
  HalTxSwModeSetup = $91;
  HalTxpcuBufferStatus = $92;
  HalTxpcuUserBufferStatus = $93;
  HalDataToTimeConfig = $94;
  HalExampleUserTlv32 = $95;
  HalMpduInfo = $96;
  HalPdgUserSetup = $97;
  HalTx11ahSetup = $98;
  HalReoUpdateRxReoQueueStatus = $99;
  HalTxPeerEntry = $9A;
  HalTxRawOrNativeFrameSetup = $9B;
  HalExampleStructName = $9C;
  HalPcuPpduSetupEndInfo = $9D;
  HalPpduRateSetting = $9E;
  HalProtRateSetting = $9F;
  HalRxMpduDetails = $A0;
  HalExampleUserTlv42 = $A1;
  HalRxMsduLink = $A2;
  HalRxReoQueue = $A3;
  HalAddrSearchEntry = $A4;
  HalSchedulerCmd = $A5;
  HalTxFlush = $A6;
  HalTqmEntranceRing = $A7;
  HalTxDataWord = $A8;
  HalTxMpduDetails = $A9;
  HalTxMpduLink = $AA;
  HalTxMpduLinkPtr = $AB;
  HalTxMpduQueueHead = $AC;
  HalTxMpduQueueExt = $AD;
  HalTxMpduQueueExtPtr = $AE;
  HalTxMsduDetails = $AF;
  HalTxMsduExtension = $B0;
  HalTxMsduFlow = $B1;
  HalTxMsduLink = $B2;
  HalTxMsduLinkEntryPtr = $B3;
  HalResponseRateSetting = $B4;
  HalTxpcuBufferBasics = $B5;
  HalUniformDescriptorHeader = $B6;
  HalUniformTqmCmdHeader = $B7;
  HalUniformTqmStatusHeader = $B8;
  HalUserRateSetting = $B9;
  HalWbmBufferRing = $BA;
  HalWbmLinkDescriptorRing = $BB;
  HalWbmReleaseRing = $BC;
  HalTxFlushReq = $BD;
  HalRxMsduDetails = $BE;
  HalTqmWriteCmdStatus = $BF;
  HalTqmGetMpduQueueStats = $C0;
  HalTqmGetMsduFlowStats = $C1;
  HalExampleUserCtlv32 = $C2;
  HalTxFesStatusStart = $C3;
  HalTxFesStatusUserPpdu = $C4;
  HalTxFesStatusUserResponse = $C5;
  HalTxFesStatusEnd = $C6;
  HalRxTrigInfo = $C7;
  HalRxpcuTxSetupClear = $C8;
  HalRxFrameBitmapReq = $C9;
  HalRxFrameBitmapAck = $CA;
  HalCoexRxStatus = $CB;
  HalRxStartParam = $CC;
  HalRxPpduStart = $CD;
  HalRxPpduEnd = $CE;
  HalRxMpduStart = $CF;
  HalRxMpduEnd = $D0;
  HalRxMsduStart = $D1;
  HalRxMsduEnd = $D2;
  HalRxAttention = $D3;
  HalReceivedResponseInfo = $D4;
  HalRxPhySleep = $D5;
  HalRxHeader = $D6;
  HalRxPeerEntry = $D7;
  HalRxFlush = $D8;
  HalRxResponseRequiredInfo = $D9;
  HalRxFramelessBarDetails = $DA;
  HalTqmGetMpduQueueStatsStatus = $DB;
  HalTqmGetMsduFlowStatsStatus = $DC;
  HalTxCbfInfo = $DD;
  HalPcuPpduSetupUser = $DE;
  HalRxMpduPcuStart = $DF;
  HalRxPmInfo = $E0;
  HalRxUserPpduEnd = $E1;
  HalRxPrePpduStart = $E2;
  HalRxPreamble = $E3;
  HalTxFesSetupComplete = $E4;
  HalTxLastMpduFetched = $E5;
  HalTxdmaStopRequest = $E6;
  HalRxpcuSetup = $E7;
  HalRxpcuUserSetup = $E8;
  HalTxFesStatusAckOrBa = $E9;
  HalTqmAckedMpdu = $EA;
  HalCoexTxResp = $EB;
  HalCoexTxStatus = $EC;
  HalMactxCoexPhyCtrl = $ED;
  HalCoexStatusBroadcast = $EE;
  HalResponseStartStatus = $EF;
  HalResponseEndStatus = $F0;
  HalCryptoStatus = $F1;
  HalReceivedTriggerInfo = $F2;
  HalReoEntranceRing = $F3;
  HalRxMpduLink = $F4;
  HalCoexTxStopCtrl = $F5;
  HalRxPpduAckReport = $F6;
  HalRxPpduNoAckReport = $F7;
  HalSchCoexStatus = $F8;
  HalSchedulerCommandStatus = $F9;
  HalSchedulerRxPpduNoResponseStatus = $FA;
  HalTxFesStatusProt = $FB;
  HalTxFesStatusStartPpdu = $FC;
  HalTxFesStatusStartProt = $FD;
  HalTxpcuPhytxDebug32 = $FE;
  HalTxpcuPhytxOtherTransmitInfo32 = $FF;
  HalTxMpduCountTransferEnd = $100;
  HalWhoAnchorOffset = $101;
  HalWhoAnchorValue = $102;
  HalWhoCceInfo = $103;
  HalWhoCommit = $104;
  HalWhoCommitDone = $105;
  HalWhoFlush = $106;
  HalWhoL2Llc = $107;
  HalWhoL2Payload = $108;
  HalWhoL3Checksum = $109;
  HalWhoL3Info = $10A;
  HalWhoL4Checksum = $10B;
  HalWhoL4Info = $10C;
  HalWhoMsdu = $10D;
  HalWhoMsduMisc = $10E;
  HalWhoPacketData = $10F;
  HalWhoPacketHdr = $110;
  HalWhoPpduEnd = $111;
  HalWhoPpduStart = $112;
  HalWhoTso = $113;
  HalWhoWmacHeaderPv0 = $114;
  HalWhoWmacHeaderPv1 = $115;
  HalWhoWmacIv = $116;
  HalMpduInfoEnd = $117;
  HalMpduInfoBitmap = $118;
  HalTxQueueExtension = $119;
  HalRxPeerEntryDetails = $11A;
  HalRxReoQueueReference = $11B;
  HalRxReoQueueExt = $11C;
  HalSchedulerSelfgenResponseStatus = $11D;
  HalTqmUpdateTxMpduCountStatus = $11E;
  HalTqmAckedMpduStatus = $11F;
  HalTqmAddMsduStatus = $120;
  HalRxMpduLinkPtr = $121;
  HalReoDestinationRing = $122;
  HalTqmListGenDone = $123;
  HalWhoTerminate = $124;
  HalTxLastMpduEnd = $125;
  HalTxCvData = $126;
  HalTclEntranceFromPpeRing = $127;
  HalPpduTxEnd = $128;
  HalProtTxEnd = $129;
  HalPdgResponseRateSetting = $12A;
  HalMpduInfoGlobalEnd = $12B;
  HalTqmSchInstrGlobalEnd = $12C;
  HalRxPpduEndUserStats = $12D;
  HalRxPpduEndUserStatsExt = $12E;
  HalNoAckReport = $12F;
  HalAckReport = $130;
  HalUniformReoCmdHeader = $131;
  HalReoGetQueueStats = $132;
  HalReoFlushQueue = $133;
  HalReoFlushCache = $134;
  HalReoUnblockCache = $135;
  HalUniformReoStatusHeader = $136;
  HalReoGetQueueStatsStatus = $137;
  HalReoFlushQueueStatus = $138;
  HalReoFlushCacheStatus = $139;
  HalReoUnblockCacheStatus = $13A;
  HalTqmFlushCache = $13B;
  HalTqmUnblockCache = $13C;
  HalTqmFlushCacheStatus = $13D;
  HalTqmUnblockCacheStatus = $13E;
  HalRxPpduEndStatusDone = $13F;
  HalRxStatusBufferDone = $140;
  HalBufferAddrInfo = $141;
  HalRxMsduDescInfo = $142;
  HalRxMpduDescInfo = $143;
  HalTclDataCmd = $144;
  HalTclGseCmd = $145;
  HalTclExitBase = $146;
  HalTclCompactExitRing = $147;
  HalTclRegularExitRing = $148;
  HalTclExtendedExitRing = $149;
  HalUplinkCommonInfo = $14A;
  HalUplinkUserSetupInfo = $14B;
  HalTxDataSync = $14C;
  HalPhyrxCbfReadRequestAck = $14D;
  HalTclStatusRing = $14E;
  HalTqmGetMpduHeadInfo = $14F;
  HalTqmSyncCmd = $150;
  HalTqmGetMpduHeadInfoStatus = $151;
  HalTqmSyncCmdStatus = $152;
  HalTqmThresholdDropNotificationStatus = $153;
  HalTqmDescriptorThresholdReachedStatus = $154;
  HalReoFlushTimeoutList = $155;
  HalReoFlushTimeoutListStatus = $156;
  HalReoToPpeRing = $157;
  HalRxMpduInfo = $158;
  HalReoDescriptorThresholdReachedStatus = $159;
  HalSchedulerRxSifsResponseTriggerStatus = $15A;
  HalExampleUserTlv32Name = $15B;
  HalRxPpduStartUserInfo = $15C;
  HalRxRxpcuClassificationOverview = $15D;
  HalRxRingMask = $15E;
  HalWhoClassifyInfo = $15F;
  HalTxptClassifyInfo = $160;
  HalRxptClassifyInfo = $161;
  HalTxFlowSearchEntry = $162;
  HalRxFlowSearchEntry = $163;
  HalReceivedTriggerInfoDetails = $164;
  HalCoexMacNap = $165;
  HalMacrxAbortRequestInfo = $166;
  HalMactxAbortRequestInfo = $167;
  HalPhyrxAbortRequestInfo = $168;
  HalPhytxAbortRequestInfo = $169;
  HalRxpcuPpduEndInfo = $16A;
  HalWhoMeshControl = $16B;
  HalLSigAInfo = $16C;
  HalLSigBInfo = $16D;
  HalHtSigInfo = $16E;
  HalVhtSigAInfo = $16F;
  HalVhtSigBSu20Info = $170;
  HalVhtSigBSu40Info = $171;
  HalVhtSigBSu80Info = $172;
  HalVhtSigBSu160Info = $173;
  HalVhtSigBMu20Info = $174;
  HalVhtSigBMu40Info = $175;
  HalVhtSigBMu80Info = $176;
  HalVhtSigBMu160Info = $177;
  HalServiceInfo = $178;
  HalHeSigASuInfo = $179;
  HalHeSigAMuDlInfo = $17A;
  HalHeSigAMuUlInfo = $17B;
  HalHeSigB1MuInfo = $17C;
  HalHeSigB2MuInfo = $17D;
  HalHeSigB2OfdmaInfo = $17E;
  HalPdgSwModeBwStart = $17F;
  HalPdgSwModeBwEnd = $180;
  HalPdgWaitForMacRequest = $181;
  HalPdgWaitForPhyRequest = $182;
  HalSchedulerEnd = $183;
  HalPeerTableEntry = $184;
  HalSwPeerInfo = $185;
  HalRxoleCceClassifyInfo = $186;
  HalTclCceClassifyInfo = $187;
  HalRxoleCceInfo = $188;
  HalTclCceInfo = $189;
  HalTclCceSuperrule = $18A;
  HalCceRule = $18B;
  HalRxPpduStartDropped = $18C;
  HalRxPpduEndDropped = $18D;
  HalRxPpduEndStatusDoneDropped = $18E;
  HalRxMpduStartDropped = $18F;
  HalRxMsduStartDropped = $190;
  HalRxMsduEndDropped = $191;
  HalRxMpduEndDropped = $192;
  HalRxAttentionDropped = $193;
  HalTxpcuUserSetup = $194;
  HalRxpcuUserSetupExt = $195;
  HalCeSrcDesc = $196;
  HalCeStatDesc = $197;
  HalRxoleCceSuperrule = $198;
  HalTxRateStatsInfo = $199;
  HalCmdPart0End = $19A;
  HalMactxSynthOn = $19B;
  HalSchCriticalTlvReference = $19C;
  HalTqmMpduGlobalStart = $19D;
  HalExampleTlv32 = $19E;
  HalTqmUpdateTxMsduFlow = $19F;
  HalTqmUpdateTxMpduQueueHead = $1A0;
  HalTqmUpdateTxMsduFlowStatus = $1A1;
  HalTqmUpdateTxMpduQueueHeadStatus = $1A2;
  HalReoUpdateRxReoQueue = $1A3;
  HalCeDstDesc = $1A4;
  HalTlvBase = $1FF;
  HalRxMsduDescReoDestIndTcl = 0;
  HalRxMsduDescReoDestIndSw1 = 1;
  HalRxMsduDescReoDestIndSw2 = 2;
  HalRxMsduDescReoDestIndSw3 = 3;
  HalRxMsduDescReoDestIndSw4 = 4;
  HalRxMsduDescReoDestIndRelease = 5;
  HalRxMsduDescReoDestIndFw = 6;
  HalReoDestRingBufferTypeMsdu = 0;
  HalReoDestRingBufferTypeLinkDesc = 1;
  HalReoDestRingPushReasonErrDetected = 0;
  HalReoDestRingPushReasonRoutingInstruction = 1;
  HalReoDestRingErrorCodeDescAddrZero = 0;
  HalReoDestRingErrorCodeDescInvalid = 1;
  HalReoDestRingErrorCodeAmpduInNonBa = 2;
  HalReoDestRingErrorCodeNonBaDuplicate = 3;
  HalReoDestRingErrorCodeBaDuplicate = 4;
  HalReoDestRingErrorCodeFrame2kJump = 5;
  HalReoDestRingErrorCodeBar2kJump = 6;
  HalReoDestRingErrorCodeFrameOor = 7;
  HalReoDestRingErrorCodeBarOor = 8;
  HalReoDestRingErrorCodeNoBaSession = 9;
  HalReoDestRingErrorCodeFrameSnEqualsSsn = $A;
  HalReoDestRingErrorCodePnCheckFailed = $B;
  HalReoDestRingErrorCode2kErrFlagSet = $C;
  HalReoDestRingErrorCodePnErrFlagSet = $D;
  HalReoDestRingErrorCodeDescBlocked = $E;
  HalReoDestRingErrorCodeMax = $F;
  HalReoEntrRingRxdmaEcodeOverflowErr = 0;
  HalReoEntrRingRxdmaEcodeMpduLenErr = 1;
  HalReoEntrRingRxdmaEcodeFcsErr = 2;
  HalReoEntrRingRxdmaEcodeDecryptErr = 3;
  HalReoEntrRingRxdmaEcodeTkipMicErr = 4;
  HalReoEntrRingRxdmaEcodeUnecryptedErr = 5;
  HalReoEntrRingRxdmaEcodeMsduLenErr = 6;
  HalReoEntrRingRxdmaEcodeMsduLimitErr = 7;
  HalReoEntrRingRxdmaEcodeWifiParseErr = 8;
  HalReoEntrRingRxdmaEcodeAmsduParseErr = 9;
  HalReoEntrRingRxdmaEcodeSaTimeoutErr = $A;
  HalReoEntrRingRxdmaEcodeDaTimeoutErr = $B;
  HalReoEntrRingRxdmaEcodeFlowTimeoutErr = $C;
  HalReoEntrRingRxdmaEcodeFlushRequestErr = $D;
  HalReoEntrRingRxdmaEcodeMax = $E;
  HalEncryptTypeWep40 = 0;
  HalEncryptTypeWep104 = 1;
  HalEncryptTypeTkipNoMic = 2;
  HalEncryptTypeWep128 = 3;
  HalEncryptTypeTkipMic = 4;
  HalEncryptTypeWapi = 5;
  HalEncryptTypeCcmp128 = 6;
  HalEncryptTypeOpen = 7;
  HalEncryptTypeCcmp256 = 8;
  HalEncryptTypeGcmp128 = 9;
  HalEncryptTypeAesGcmp256 = $A;
  HalEncryptTypeWapiGcmSm4 = $B;
  HalTclEncapTypeRaw = 0;
  HalTclEncapTypeNativeWifi = 1;
  HalTclEncapTypeEthernet = 2;
  HalTclEncapType8023 = 3;
  HalTclDescTypeBuffer = 0;
  HalTclDescTypeExtDesc = 1;
  HalWbmRelHttTxCompStatusOk = 0;
  HalWbmRelHttTxCompStatusDrop = 1;
  HalWbmRelHttTxCompStatusTtl = 2;
  HalWbmRelHttTxCompStatusReinj = 3;
  HalWbmRelHttTxCompStatusInspect = 4;
  HalWbmRelHttTxCompStatusMecNotify = 5;
  HalTclGseCtrlRdStat = 0;
  HalTclGseCtrlSrchDis = 1;
  HalTclGseCtrlWrBkSingle = 2;
  HalTclGseCtrlWrBkAll = 3;
  HalTclGseCtrlInvalSingle = 4;
  HalTclGseCtrlInvalAll = 5;
  HalTclGseCtrlWrBkInvalSingle = 6;
  HalTclGseCtrlWrBkInvalAll = 7;
  HalTclGseCtrlClrStatSingle = 8;
  HalTclCacheOpResDone = 0;
  HalTclCacheOpResNotFound = 1;
  HalTclCacheOpResTimeout = 2;
  HalTxRateStatsBw20 = 0;
  HalTxRateStatsBw40 = 1;
  HalTxRateStatsBw80 = 2;
  HalTxRateStatsBw160 = 3;
  HalTxRateStatsPktType11a = 0;
  HalTxRateStatsPktType11b = 1;
  HalTxRateStatsPktType11n = 2;
  HalTxRateStatsPktType11ac = 3;
  HalTxRateStatsPktType11ax = 4;
  HalTxRateStatsSgi08us = 0;
  HalTxRateStatsSgi04us = 1;
  HalTxRateStatsSgi16us = 2;
  HalTxRateStatsSgi32us = 3;
  HalWbmRelSrcModuleTqm = 0;
  HalWbmRelSrcModuleRxdma = 1;
  HalWbmRelSrcModuleReo = 2;
  HalWbmRelSrcModuleFw = 3;
  HalWbmRelSrcModuleSw = 4;
  HalWbmRelDescTypeRelMsdu = 0;
  HalWbmRelDescTypeMsduLink = 1;
  HalWbmRelDescTypeMpduLink = 2;
  HalWbmRelDescTypeMsduExt = 3;
  HalWbmRelDescTypeQueueExt = 4;
  HalWbmRelBmActPutInIdle = 0;
  HalWbmRelBmActRelMsdu = 1;
  HalWbmTqmRelReasonFrameAcked = 0;
  HalWbmTqmRelReasonCmdRemoveMpdu = 1;
  HalWbmTqmRelReasonCmdRemoveTx = 2;
  HalWbmTqmRelReasonCmdRemoveNotx = 3;
  HalWbmTqmRelReasonCmdRemoveAgedFrames = 4;
  HalWbmTqmRelReasonCmdRemoveReseaon1 = 5;
  HalWbmTqmRelReasonCmdRemoveReseaon2 = 6;
  HalWbmTqmRelReasonCmdRemoveReseaon3 = 7;
  HalDescOwnerWbm = 0;
  HalDescOwnerSw = 1;
  HalDescOwnerTqm = 2;
  HalDescOwnerRxdma = 3;
  HalDescOwnerReo = 4;
  HalDescOwnerSwitch = 5;
  HalDescBufTypeTxMsduLink = 0;
  HalDescBufTypeTxMpduLink = 1;
  HalDescBufTypeTxMpduQueueHead = 2;
  HalDescBufTypeTxMpduQueueExt = 3;
  HalDescBufTypeTxFlow = 4;
  HalDescBufTypeTxBuffer = 5;
  HalDescBufTypeRxMsduLink = 6;
  HalDescBufTypeRxMpduLink = 7;
  HalDescBufTypeRxReoQueue = 8;
  HalDescBufTypeRxReoQueueExt = 9;
  HalDescBufTypeRxBuffer = $A;
  HalDescBufTypeIdleLink = $B;
  HalRxReoQueuePnSize24 = 0;
  HalRxReoQueuePnSize48 = 1;
  HalRxReoQueuePnSize128 = 2;
  HalReoExecStatusSuccess = 0;
  HalReoExecStatusBlocked = 1;
  HalReoExecStatusFailed = 2;
  HalReoExecStatusResourceBlocked = 3;
  HalLinkDescSize = $80;
  HalLinkDescAlign = $80;
  HalNumMpdusPerLinkDesc = 6;
  HalNumTxMsdusPerLinkDesc = 7;
  HalNumRxMsdusPerLinkDesc = 6;
  HalNumMpduLinksPerQueueDesc = $C;
  HalMaxAvailBlkRes = 3;
  HalRingBaseAlign = 8;
  HalWbmIdleScatterBufSizeMax = $7FC0;
  HalWbmIdleScatterNextPtrSize = 8;
  HalWbmIdleScatterBufSize = $7FB8;
  HalDscpTidMapTblNumEntriesMax = $30;
  HalDscpTidTblSize = $18;
  HalShadowNumRegs = $24;
  HalHpOffsetInRegStart = 1;
  HalOffsetFromHpToTp = 4;
  HalSeqWcssUmacOffset = $A00000;
  HalSeqWcssUmacReoReg = $A38000;
  HalSeqWcssUmacTclReg = $A44000;
  HalSeqWcssUmacWbmReg = $A34000;
  HalCeWfssCeRegBase = $1B80000;
  HalWlaonRegBase = $1F80000;
  HalTcl1RingCmnCtrlReg = $14;
  HalTcl1RingDscpTidMap = $2C;
  HalTcl1RingHp = $2000;
  HalTcl1RingTp = $2004;
  HalTcl2RingHp = $2008;
  HalTclRingHp = $2018;
  HalTcl1RingTpOffset = 4;
  HalTclStatusRingHp = $2030;
  HalReo1GenEnable = 0;
  HalReo1DestRingCtrlIx0 = 4;
  HalReo1DestRingCtrlIx1 = 8;
  HalReo1DestRingCtrlIx2 = $C;
  HalReo1DestRingCtrlIx3 = $10;
  HalCeDstRingBaseLsb = 0;
  HalCeDstStatusRingBaseLsb = $58;
  HalCeDstRingCtrl = $B0;
  HalCeDstRingHp = $400;
  HalCeDstStatusRingHp = $408;
  HalWbmR0IdleListControlAddr = $48;
  HalWbmR0IdleListSizeAddr = $4C;
  HalWbmScatteredRingBaseLsb = $58;
  HalWbmScatteredRingBaseMsb = $5C;
  HalWbmScatteredDescPtrHeadInfoIx0 = $68;
  HalWbmScatteredDescPtrHeadInfoIx1 = $6C;
  HalWbmScatteredDescPtrTailInfoIx0 = $78;
  HalWbmScatteredDescPtrTailInfoIx1 = $7C;
  HalWbmScatteredDescPtrHpAddr = $84;
  HalWbmIdleLinkRingHp = $30B0;
  HalWbmReleaseRingHp = $3018;
  HalWbm0ReleaseRingHp = $30C0;
  HalWbm1ReleaseRingHp = $30C8;
  HalTcl1RingBaseMsbRingSize = $FFFFF00;
  HalTcl1RingBaseMsbRingBaseAddrMsb = $FF;
  HalTcl1RingIdEntrySize = $FF;
  HalTcl1RingMiscMsiLoopcntDisable = 2;
  HalTcl1RingMiscMsiSwap = 8;
  HalTcl1RingMiscHostFwSwap = $10;
  HalTcl1RingMiscDataTlvSwap = $20;
  HalTcl1RingMiscSrngEnable = $40;
  HalTcl1RingConsrIntSetupIx0IntrTmrThold = $FFFF0000;
  HalTcl1RingConsrIntSetupIx0BatchCounterThold = $7FFF;
  HalTcl1RingConsrIntSetupIx1LowThold = $FFFF;
  HalTcl1RingMsi1BaseMsbMsi1Enable = $100;
  HalTcl1RingMsi1BaseMsbAddr = $FF;
  HalTcl1RingCmnCtrlDscpTidMapProgEn = $20000;
  HalTcl1RingFieldDscpTidMap = $FFFFFFFF;
  HalTcl1RingFieldDscpTidMap0 = 7;
  HalTcl1RingFieldDscpTidMap1 = $38;
  HalTcl1RingFieldDscpTidMap2 = $1C0;
  HalTcl1RingFieldDscpTidMap3 = $E00;
  HalTcl1RingFieldDscpTidMap4 = $7000;
  HalTcl1RingFieldDscpTidMap5 = $38000;
  HalTcl1RingFieldDscpTidMap6 = $1C0000;
  HalTcl1RingFieldDscpTidMap7 = $E00000;
  HalReo1RingBaseMsbRingSize = $FFFFF00;
  HalReo1RingBaseMsbRingBaseAddrMsb = $FF;
  HalReo1RingIdRingId = $FF00;
  HalReo1RingIdEntrySize = $FF;
  HalReo1RingMiscMsiSwap = 8;
  HalReo1RingMiscHostFwSwap = $10;
  HalReo1RingMiscDataTlvSwap = $20;
  HalReo1RingMiscSrngEnable = $40;
  HalReo1RingPrdrIntSetupIntrTmrThold = $FFFF0000;
  HalReo1RingPrdrIntSetupBatchCounterThold = $7FFF;
  HalReo1RingMsi1BaseMsbMsi1Enable = $100;
  HalReo1RingMsi1BaseMsbAddr = $FF;
  HalReo1GenEnableFragDstRing = $3800000;
  HalReo1GenEnableAgingListEnable = 4;
  HalReo1GenEnableAgingFlushEnable = 8;
  HalReo1MiscCtlFragmentDstRing = $1E0000;
  HalCeDstR0DestCtrlMaxLen = $FFFF;
  HalAddrLsbRegMask = $FFFFFFFF;
  HalAddrMsbRegShift = $20;
  HalWbmLinkDescIdleListMode = 2;
  HalWbmScatterBufferSize = $7FC;
  HalWbmScatterRingSizeOfIdleLinkDescList = $FFFF0000;
  HalWbmScatteredDescMsbBaseAddr3932 = $FF;
  HalWbmScatteredDescMsbBaseAddrMatchTag = $FFFFFF00;
  HalWbmScatteredDescHeadPOffsetIx1 = $1FFF00;
  HalWbmScatteredDescTailPOffsetIx1 = $1FFF00;
  BaseAddrMatchTagVal = 5;
  HalReoReo2sw1RingBaseMsbRingSize = $FFFFF;
  HalReoReo2tclRingBaseMsbRingSize = $FFFFF;
  HalReoSw2reoRingBaseMsbRingSize = $FFFF;
  HalReoCmdRingBaseMsbRingSize = $FFFF;
  HalReoStatusRingBaseMsbRingSize = $FFFF;
  HalSw2tcl1RingBaseMsbRingSize = $FFFFF;
  HalSw2tcl1CmdRingBaseMsbRingSize = $FFFFF;
  HalTclStatusRingBaseMsbRingSize = $FFFF;
  HalCeSrcRingBaseMsbRingSize = $FFFF;
  HalCeDstRingBaseMsbRingSize = $FFFF;
  HalCeDstStatusRingBaseMsbRingSize = $FFFF;
  HalWbmIdleLinkRingBaseMsbRingSize = $FFFF;
  HalSw2wbmReleaseRingBaseMsbRingSize = $FFFF;
  HalWbm2swReleaseRingBaseMsbRingSize = $FFFFF;
  HalRxdmaRingMaxSize = $FFFF;
  HalIpq5018CeWfssRegBase = $8400000;
  HalIpq5018CeSize = $200000;
  HalSrngRegGrpR0 = 0;
  HalSrngRegGrpR2 = 1;
  HalSrngNumRegGrp = 2;
  HalSrngNumLmacs = 3;
  HalSrngReoException = 0;
  HalSrngRingsPerLmac = $F;
  HalSrngNumLmacRings = $2D;
  HalSrngRingIdMax = $AC;
  HalRxMaxBaWindow = $100;
  HalDefaultReoTimeoutUsec = $9C40;
  HalSrngFlagsMsiSwap = 8;
  HalSrngFlagsRingPtrSwap = $10;
  HalSrngFlagsDataTlvSwap = $20;
  HalSrngFlagsLowThreshIntrEn = $10000;
  HalSrngFlagsMsiIntr = $20000;
  HalSrngFlagsCached = $20000000;
  HalSrngFlagsLmacRing = $80000000;
  HalSrngFlagsRemapCeRing = $10000000;
  HalSrngTlvHdrTag = $3FE;
  HalSrngTlvHdrLen = $3FFFC00;
  HalSrngIntBatchThresholdTx = $100;
  HalSrngIntBatchThresholdRx = $80;
  HalSrngIntBatchThresholdOther = 1;
  HalSrngIntTimerThresholdTx = $3E8;
  HalSrngIntTimerThresholdRx = $1F4;
  HalSrngIntTimerThresholdOther = $100;
  HalSrngDescLoopCnt = $F0000000;
  HalReoCmdFlgNeedStatus = 1;
  HalReoCmdFlgStatsClear = 2;
  HalReoCmdFlgFlushBlockLater = 4;
  HalReoCmdFlgFlushReleaseBlocking = 8;
  HalReoCmdFlgFlushNoInval = $10;
  HalReoCmdFlgFlushFwdAllMpdus = $20;
  HalReoCmdFlgFlushAll = $40;
  HalReoCmdFlgUnblkResource = $80;
  HalReoCmdFlgUnblkCache = $100;
  HalReoCmdUpd0RxQueueNum = $100;
  HalReoCmdUpd0Vld = $200;
  HalReoCmdUpd0Aldc = $400;
  HalReoCmdUpd0DisDupDetection = $800;
  HalReoCmdUpd0SoftReorderEn = $1000;
  HalReoCmdUpd0Ac = $2000;
  HalReoCmdUpd0Bar = $4000;
  HalReoCmdUpd0Retry = $8000;
  HalReoCmdUpd0Check2kMode = $10000;
  HalReoCmdUpd0OorMode = $20000;
  HalReoCmdUpd0BaWindowSize = $40000;
  HalReoCmdUpd0PnCheck = $80000;
  HalReoCmdUpd0EvenPn = $100000;
  HalReoCmdUpd0UnevenPn = $200000;
  HalReoCmdUpd0PnHandleEnable = $400000;
  HalReoCmdUpd0PnSize = $800000;
  HalReoCmdUpd0IgnoreAmpduFlg = $1000000;
  HalReoCmdUpd0Svld = $2000000;
  HalReoCmdUpd0Ssn = $4000000;
  HalReoCmdUpd0Seq2kErr = $8000000;
  HalReoCmdUpd0PnErr = $10000000;
  HalReoCmdUpd0PnValid = $20000000;
  HalReoCmdUpd0Pn = $40000000;
  HalReoCmdUpd1Vld = $10000;
  HalReoCmdUpd1Aldc = $60000;
  HalReoCmdUpd1DisDupDetection = $80000;
  HalReoCmdUpd1SoftReorderEn = $100000;
  HalReoCmdUpd1Ac = $600000;
  HalReoCmdUpd1Bar = $800000;
  HalReoCmdUpd1Retry = $1000000;
  HalReoCmdUpd1Check2kMode = $2000000;
  HalReoCmdUpd1OorMode = $4000000;
  HalReoCmdUpd1PnCheck = $8000000;
  HalReoCmdUpd1EvenPn = $10000000;
  HalReoCmdUpd1UnevenPn = $20000000;
  HalReoCmdUpd1PnHandleEnable = $40000000;
  HalReoCmdUpd1IgnoreAmpduFlg = $80000000;
  HalReoCmdUpd2Svld = $400;
  HalReoCmdUpd2Ssn = $7FF800;
  HalReoCmdUpd2Seq2kErr = $800000;
  HalReoCmdUpd2PnErr = $1000000;
  HalReoDestRingCtrlHashRingMap = $FFFFFF00;
  HalHashRoutingRingTcl = 0;
  HalHashRoutingRingSw1 = 1;
  HalHashRoutingRingSw2 = 2;
  HalHashRoutingRingSw3 = 3;
  HalHashRoutingRingSw4 = 4;
  HalHashRoutingRingRel = 5;
  HalHashRoutingRingFw = 6;
  HalSrngRingIdReo2sw1 = 0;
  HalSrngRingIdReo2sw2 = 1;
  HalSrngRingIdReo2sw3 = 2;
  HalSrngRingIdReo2sw4 = 3;
  HalSrngRingIdReo2tcl = 4;
  HalSrngRingIdSw2reo = 5;
  HalSrngRingIdReoCmd = 8;
  HalSrngRingIdReoStatus = 9;
  HalSrngRingIdSw2tcl1 = $10;
  HalSrngRingIdSw2tcl2 = $11;
  HalSrngRingIdSw2tcl3 = $12;
  HalSrngRingIdSw2tcl4 = $13;
  HalSrngRingIdSw2tclCmd = $18;
  HalSrngRingIdTclStatus = $19;
  HalSrngRingIdCe0Src = $20;
  HalSrngRingIdCe1Src = $21;
  HalSrngRingIdCe2Src = $22;
  HalSrngRingIdCe3Src = $23;
  HalSrngRingIdCe4Src = $24;
  HalSrngRingIdCe5Src = $25;
  HalSrngRingIdCe6Src = $26;
  HalSrngRingIdCe7Src = $27;
  HalSrngRingIdCe8Src = $28;
  HalSrngRingIdCe9Src = $29;
  HalSrngRingIdCe10Src = $2A;
  HalSrngRingIdCe11Src = $2B;
  HalSrngRingIdCe0Dst = $38;
  HalSrngRingIdCe1Dst = $39;
  HalSrngRingIdCe2Dst = $3A;
  HalSrngRingIdCe3Dst = $3B;
  HalSrngRingIdCe4Dst = $3C;
  HalSrngRingIdCe5Dst = $3D;
  HalSrngRingIdCe6Dst = $3E;
  HalSrngRingIdCe7Dst = $3F;
  HalSrngRingIdCe8Dst = $40;
  HalSrngRingIdCe9Dst = $41;
  HalSrngRingIdCe10Dst = $42;
  HalSrngRingIdCe11Dst = $43;
  HalSrngRingIdCe0DstStatus = $50;
  HalSrngRingIdCe1DstStatus = $51;
  HalSrngRingIdCe2DstStatus = $52;
  HalSrngRingIdCe3DstStatus = $53;
  HalSrngRingIdCe4DstStatus = $54;
  HalSrngRingIdCe5DstStatus = $55;
  HalSrngRingIdCe6DstStatus = $56;
  HalSrngRingIdCe7DstStatus = $57;
  HalSrngRingIdCe8DstStatus = $58;
  HalSrngRingIdCe9DstStatus = $59;
  HalSrngRingIdCe10DstStatus = $5A;
  HalSrngRingIdCe11DstStatus = $5B;
  HalSrngRingIdWbmIdleLink = $68;
  HalSrngRingIdWbmSwRelease = $69;
  HalSrngRingIdWbm2sw0Release = $6A;
  HalSrngRingIdWbm2sw1Release = $6B;
  HalSrngRingIdWbm2sw2Release = $6C;
  HalSrngRingIdWbm2sw3Release = $6D;
  HalSrngRingIdWbm2sw4Release = $6E;
  HalSrngRingIdUmacIdEnd = $7F;
  HalSrngRingIdLmac1IdStart = $80;
  HalSrngRingIdWmac1Sw2rxdma0Buf = $80;
  HalSrngRingIdWmac1Sw2rxdma1Buf = $81;
  HalSrngRingIdWmac1Sw2rxdma2Buf = $82;
  HalSrngRingIdWmac1Sw2rxdma0Statbuf = $83;
  HalSrngRingIdWmac1Sw2rxdma1Statbuf = $84;
  HalSrngRingIdWmac1Rxdma2sw0 = $85;
  HalSrngRingIdWmac1Rxdma2sw1 = $86;
  HalSrngRingIdWmac1Sw2rxdma1Desc = $87;
  HalSrngRingIdRxdmaDirBuf = $88;
  HalSrngRingIdLmac1IdEnd = $8F;
  HalReoDst = 0;
  HalReoException = 1;
  HalReoReinject = 2;
  HalReoCmd = 3;
  HalReoStatus = 4;
  HalTclData = 5;
  HalTclCmd = 6;
  HalTclStatus = 7;
  HalCeSrc = 8;
  HalCeDst = 9;
  HalCeDstStatus = $A;
  HalWbmIdleLink = $B;
  HalSw2wbmRelease = $C;
  HalWbm2swRelease = $D;
  HalRxdmaBuf = $E;
  HalRxdmaDst = $F;
  HalRxdmaMonitorBuf = $10;
  HalRxdmaMonitorStatus = $11;
  HalRxdmaMonitorDst = $12;
  HalRxdmaMonitorDesc = $13;
  HalRxdmaDirBuf = $14;
  HalMaxRingTypes = $15;
  HalReoCmdGetQueueStats = 0;
  HalReoCmdFlushQueue = 1;
  HalReoCmdFlushCache = 2;
  HalReoCmdUnblockCache = 3;
  HalReoCmdFlushTimeoutList = 4;
  HalReoCmdUpdateRxQueue = 5;
  HalReoCmdSuccess = 0;
  HalReoCmdBlocked = 1;
  HalReoCmdFailed = 2;
  HalReoCmdResourceBlocked = 3;
  HalReoCmdDrain = $FF;
  HalSrngDirSrc = 0;
  HalSrngDirDst = 1;
  HalRxBufRbmWbmIdleBufList = 0;
  HalRxBufRbmWbmIdleDescList = 1;
  HalRxBufRbmFwBm = 2;
  HalRxBufRbmSw0Bm = 3;
  HalRxBufRbmSw1Bm = 4;
  HalRxBufRbmSw2Bm = 5;
  HalRxBufRbmSw3Bm = 6;
  HalRxBufRbmSw4Bm = 7;
  HalPnTypeNone = 0;
  HalPnTypeWpa = 1;
  HalPnTypeWapiEven = 2;
  HalPnTypeWapiUneven = 3;
  HalCeDescSrc = 0;
  HalCeDescDst = 1;
  HalCeDescDstStatus = 2;
  HalReoStatusFlushCacheErrCodeSuccess = 0;
  HalReoStatusFlushCacheErrCodeInUse = 1;
  HalReoStatusFlushCacheErrCodeNotFound = 2;
  HalReoStatusUnblockBlockingResource = 0;
  HalReoStatusUnblockEntireCacheUsage = 1;
  HalReoThresholdIdxDescCounter0 = 0;
  HalReoThresholdIdxDescCounter1 = 1;
  HalReoThresholdIdxDescCounter2 = 2;
  HalReoThresholdIdxDescCounterSum = 3;
  HalInvalidPeerid = $FFFF;
  VhtSigSuNssMask = 7;
  HalRxMaxMcs = $C;
  HalRxMaxNss = 8;
  HalRxFcsLen = 4;
  HalTlvStatusPpduNotDone = 0;
  HalTlvStatusPpduDone = 1;
  HalTlvStatusBufDone = 2;
  HalRxPpduStartInfo0PpduId = $FFFF;
  HalRxPpduEndUserStatsInfo0MpduCntFcsErr = $3FF0000;
  HalRxPpduEndUserStatsInfo1MpduCntFcsOk = $1FF;
  HalRxPpduEndUserStatsInfo1FcValid = $200;
  HalRxPpduEndUserStatsInfo1QosCtrlValid = $400;
  HalRxPpduEndUserStatsInfo1HtCtrlValid = $800;
  HalRxPpduEndUserStatsInfo1PktType = $F00000;
  HalRxPpduEndUserStatsInfo2AstIndex = $FFFF;
  HalRxPpduEndUserStatsInfo2FrameCtrl = $FFFF0000;
  HalRxPpduEndUserStatsInfo3QosCtrl = $FFFF0000;
  HalRxPpduEndUserStatsInfo4UdpMsduCnt = $FFFF;
  HalRxPpduEndUserStatsInfo4TcpMsduCnt = $FFFF0000;
  HalRxPpduEndUserStatsInfo5OtherMsduCnt = $FFFF;
  HalRxPpduEndUserStatsInfo5TcpAckMsduCnt = $FFFF0000;
  HalRxPpduEndUserStatsInfo7TidBitmap = $FFFF;
  HalRxPpduEndUserStatsInfo7TidEospBitmap = $FFFF0000;
  HalRxPpduEndUserStatsInfo8MpduOkByteCount = $1FFFFFF;
  HalRxPpduEndUserStatsInfo9MpduErrByteCount = $1FFFFFF;
  HalRxHtSigInfoInfo0Mcs = $7F;
  HalRxHtSigInfoInfo0Bw = $80;
  HalRxHtSigInfoInfo1Stbc = $30;
  HalRxHtSigInfoInfo1FecCoding = $40;
  HalRxHtSigInfoInfo1Gi = $80;
  HalRxLsigBInfoInfo0Rate = $F;
  HalRxLsigBInfoInfo0Len = $FFF0;
  HalRxLsigAInfoInfo0Rate = $F;
  HalRxLsigAInfoInfo0Len = $1FFE0;
  HalRxLsigAInfoInfo0PktType = $F000000;
  HalRxVhtSigAInfoInfo0Bw = 3;
  HalRxVhtSigAInfoInfo0Stbc = 8;
  HalRxVhtSigAInfoInfo0GroupId = $3F0;
  HalRxVhtSigAInfoInfo0Nsts = $3FFC00;
  HalRxVhtSigAInfoInfo1GiSetting = 3;
  HalRxVhtSigAInfoInfo1SuMuCoding = 4;
  HalRxVhtSigAInfoInfo1Mcs = $F0;
  HalRxVhtSigAInfoInfo1Beamformed = $100;
  HalRxSuMuCodingLdpc = 1;
  HeGi08 = 0;
  HeGi04 = 1;
  HeGi16 = 2;
  HeGi32 = 3;
  HeLtf1X = 0;
  HeLtf2X = 1;
  HeLtf4X = 2;
  HeLtfUnknown = 3;
  HalRxHeSigASuInfoInfo0TransmitMcs = $78;
  HalRxHeSigASuInfoInfo0Dcm = $80;
  HalRxHeSigASuInfoInfo0TransmitBw = $180000;
  HalRxHeSigASuInfoInfo0CpLtfSize = $600000;
  HalRxHeSigASuInfoInfo0Nsts = $3800000;
  HalRxHeSigASuInfoInfo0BssColor = $3F00;
  HalRxHeSigASuInfoInfo0SpatialReuse = $78000;
  HalRxHeSigASuInfoInfo0FormatInd = 1;
  HalRxHeSigASuInfoInfo0BeamChange = 2;
  HalRxHeSigASuInfoInfo0DlUlFlag = 4;
  HalRxHeSigASuInfoInfo1TxopDuration = $7F;
  HalRxHeSigASuInfoInfo1Coding = $80;
  HalRxHeSigASuInfoInfo1LdpcExtra = $100;
  HalRxHeSigASuInfoInfo1Stbc = $200;
  HalRxHeSigASuInfoInfo1Txbf = $400;
  HalRxHeSigASuInfoInfo1PktExtFactor = $1800;
  HalRxHeSigASuInfoInfo1PktExtPeDisam = $2000;
  HalRxHeSigASuInfoInfo1DopplerInd = $8000;
  HalRxHeSigAMuDlInfoInfo0UlFlag = 2;
  HalRxHeSigAMuDlInfoInfo0McsOfSigb = $E;
  HalRxHeSigAMuDlInfoInfo0DcmOfSigb = $10;
  HalRxHeSigAMuDlInfoInfo0BssColor = $7E0;
  HalRxHeSigAMuDlInfoInfo0SpatialReuse = $7800;
  HalRxHeSigAMuDlInfoInfo0TransmitBw = $38000;
  HalRxHeSigAMuDlInfoInfo0NumSigbSymb = $3C0000;
  HalRxHeSigAMuDlInfoInfo0CompModeSigb = $400000;
  HalRxHeSigAMuDlInfoInfo0CpLtfSize = $1800000;
  HalRxHeSigAMuDlInfoInfo0DopplerIndication = $2000000;
  HalRxHeSigAMuDlInfoInfo1TxopDuration = $7F;
  HalRxHeSigAMuDlInfoInfo1Coding = $80;
  HalRxHeSigAMuDlInfoInfo1NumLtfSymb = $700;
  HalRxHeSigAMuDlInfoInfo1LdpcExtra = $800;
  HalRxHeSigAMuDlInfoInfo1Stbc = $1000;
  HalRxHeSigAMuDlInfoInfo1Txbf = $400;
  HalRxHeSigAMuDlInfoInfo1PktExtFactor = $6000;
  HalRxHeSigAMuDlInfoInfo1PktExtPeDisam = $8000;
  HalRxHeSigB1MuInfoInfo0RuAllocation = $FF;
  HalRxHeSigB2MuInfoInfo0StaId = $7FF;
  HalRxHeSigB2MuInfoInfo0StaMcs = $78000;
  HalRxHeSigB2MuInfoInfo0StaCoding = $100000;
  HalRxHeSigB2MuInfoInfo0StaNsts = $E0000000;
  HalRxHeSigB2OfdmaInfoInfo0StaId = $7FF;
  HalRxHeSigB2OfdmaInfoInfo0StaNsts = $3800;
  HalRxHeSigB2OfdmaInfoInfo0StaTxbf = $80000;
  HalRxHeSigB2OfdmaInfoInfo0StaMcs = $78000;
  HalRxHeSigB2OfdmaInfoInfo0StaDcm = $80000;
  HalRxHeSigB2OfdmaInfoInfo0StaCoding = $100000;
  HalRxPhyrxRssiLegacyInfoInfo0RssiComb = $FF00;
  HalRxPhyrxRssiPreamblePri20 = $FF;
  HalRxMpduInfoInfo0Peerid = $FFFF0000;
  HalRxMpduInfoInfo0PeeridWcn6855 = $FFFF;
  HalRxMpduInfoInfo1MpduLen = $3FFF;
  HalRxPpduEndDuration = $FFFFFF;
  HalRxNumMsduDesc = 6;
  ReoQueueDescMagicDebugPattern0 = $DDBEEF;
  ReoQueueDescMagicDebugPattern1 = $ADBEEF;
  ReoQueueDescMagicDebugPattern2 = $BDBEEF;
  ReoQueueDescMagicDebugPattern3 = $CDBEEF;
  HalRxSuMuCodingBcc = 0;
  HalRxGi08Us = 0;
  HalRxGi04Us = 1;
  HalRxGi16Us = 2;
  HalRxGi32Us = 3;
  HalRxGiMax = 4;
  HalRxBw20mhz = 0;
  HalRxBw40mhz = 1;
  HalRxBw80mhz = 2;
  HalRxBw160mhz = 3;
  HalRxBwMax = 4;
  HalRxPreamble11a = 0;
  HalRxPreamble11b = 1;
  HalRxPreamble11n = 2;
  HalRxPreamble11ac = 3;
  HalRxPreamble11ax = 4;
  HalRxPreambleMax = 5;
  HalRxReceptionTypeSu = 0;
  HalRxReceptionTypeMuMimo = 1;
  HalRxReceptionTypeMuOfdma = 2;
  HalRxReceptionTypeMuOfdmaMimo = 3;
  HalRxReceptionTypeMax = 4;
  HalRxMonStatusPpduNotDone = 0;
  HalRxMonStatusPpduDone = 1;
  HalRxMonStatusBufDone = 2;
  HalRxVhtSigANormalGi = 0;
  HalRxVhtSigAShortGi = 1;
  HalRxVhtSigAShortGiAmbiguity = 3;
  HalTxAddrxEn = 1;
  HalTxAddryEn = 2;
  HalTxAddrSearchDefault = 0;
  HalTxAddrSearchIndex = 1;
  HalTxStatusFlagsFirstMsdu = 1;
  HalTxStatusFlagsLastMsdu = 2;
  HalTxStatusFlagsMsduInAmsdu = 4;
  HalTxStatusFlagsRateStatsValid = 8;
  HalTxStatusFlagsRateLdpc = $10;
  HalTxStatusFlagsRateStbc = $20;
  HalTxStatusFlagsOfdma = $40;
  HalTxStatusDescLen = $20;
  RxDescInfo0RxpcuMpduFitler = 3;
  RxDescInfo0SwFrameGrpId = $1FC;
  RxAttentionInfo1FirstMpdu = 1;
  RxAttentionInfo1Rsvd1a = 2;
  RxAttentionInfo1McastBcast = 4;
  RxAttentionInfo1AstIdxNotFound = 8;
  RxAttentionInfo1AstIdxTimedout = $10;
  RxAttentionInfo1PowerMgmt = $20;
  RxAttentionInfo1NonQos = $40;
  RxAttentionInfo1NullData = $80;
  RxAttentionInfo1MgmtType = $100;
  RxAttentionInfo1CtrlType = $200;
  RxAttentionInfo1MoreData = $400;
  RxAttentionInfo1Eosp = $800;
  RxAttentionInfo1AMsduError = $1000;
  RxAttentionInfo1Fragment = $2000;
  RxAttentionInfo1Order = $4000;
  RxAttentionInfo1CceMatch = $8000;
  RxAttentionInfo1OverflowErr = $10000;
  RxAttentionInfo1MsduLenErr = $20000;
  RxAttentionInfo1TcpUdpCksumFail = $40000;
  RxAttentionInfo1IpCksumFail = $80000;
  RxAttentionInfo1SaIdxInvalid = $100000;
  RxAttentionInfo1DaIdxInvalid = $200000;
  RxAttentionInfo1Rsvd1b = $400000;
  RxAttentionInfo1RxInTxDecryptByp = $800000;
  RxAttentionInfo1EncryptRequired = $1000000;
  RxAttentionInfo1Directed = $2000000;
  RxAttentionInfo1BufferFragment = $4000000;
  RxAttentionInfo1MpduLenErr = $8000000;
  RxAttentionInfo1TkipMicErr = $10000000;
  RxAttentionInfo1DecryptErr = $20000000;
  RxAttentionInfo1UndecryptFrameErr = $40000000;
  RxAttentionInfo1FcsErr = $80000000;
  RxAttentionInfo2FlowIdxTimeout = 1;
  RxAttentionInfo2FlowIdxInvalid = 2;
  RxAttentionInfo2WifiParserErr = 4;
  RxAttentionInfo2AmsduParserErr = 8;
  RxAttentionInfo2SaIdxTimeout = $10;
  RxAttentionInfo2DaIdxTimeout = $20;
  RxAttentionInfo2MsduLimitErr = $40;
  RxAttentionInfo2DaIsValid = $80;
  RxAttentionInfo2DaIsMcbc = $100;
  RxAttentionInfo2SaIsValid = $200;
  RxAttentionInfo2DcryptStatusCode = $1C00;
  RxAttentionInfo2RxBitmapNotUpded = $2000;
  RxAttentionInfo2MsduDone = $80000000;
  RxMpduStartInfo0NdpFrame = $200;
  RxMpduStartInfo0PhyErr = $400;
  RxMpduStartInfo0PhyErrMpduHdr = $800;
  RxMpduStartInfo0ProtoVerErr = $1000;
  RxMpduStartInfo0AstLookupValid = $2000;
  RxMpduStartInfo1MpduFctrlValid = 1;
  RxMpduStartInfo1MpduDurValid = 2;
  RxMpduStartInfo1MacAddr1Valid = 4;
  RxMpduStartInfo1MacAddr2Valid = 8;
  RxMpduStartInfo1MacAddr3Valid = $10;
  RxMpduStartInfo1MacAddr4Valid = $20;
  RxMpduStartInfo1MpduSeqCtrlValid = $40;
  RxMpduStartInfo1MpduQosCtrlValid = $80;
  RxMpduStartInfo1MpduHtCtrlValid = $100;
  RxMpduStartInfo1EncryptInfoValid = $200;
  RxMpduStartInfo1MpduFragNumber = $3C00;
  RxMpduStartInfo1MoreFragFlag = $4000;
  RxMpduStartInfo1FromDs = $10000;
  RxMpduStartInfo1ToDs = $20000;
  RxMpduStartInfo1Encrypted = $40000;
  RxMpduStartInfo1MpduRetry = $80000;
  RxMpduStartInfo1MpduSeqNum = $FFF00000;
  RxMpduStartInfo2EpdEn = 1;
  RxMpduStartInfo2AllFrameEncpd = 2;
  RxMpduStartInfo2EncType = $3C;
  RxMpduStartInfo2VarWepKeyWidth = $C0;
  RxMpduStartInfo2MeshSta = $100;
  RxMpduStartInfo2BssidHit = $200;
  RxMpduStartInfo2BssidNum = $3C00;
  RxMpduStartInfo2Tid = $3C000;
  RxMpduStartInfo2TidWcn6855 = $78000;
  RxMpduStartInfo3ReoDestInd = $1F;
  RxMpduStartInfo3FlowIdToeplitz = $80;
  RxMpduStartInfo3PktSelFpUcastData = $100;
  RxMpduStartInfo3PktSelFpMcastData = $200;
  RxMpduStartInfo3PktSelFpCtrlBar = $400;
  RxMpduStartInfo3Rxdma0SrcRingSel = $1800;
  RxMpduStartInfo3Rxdma0DstRingSel = $6000;
  RxMpduStartInfo4ReoQueueDescHi = $FF;
  RxMpduStartInfo4RecvQueueNum = $FFFF00;
  RxMpduStartInfo4PreDelimErrWarn = $1000000;
  RxMpduStartInfo4FirstDelimErr = $2000000;
  RxMpduStartInfo5KeyId = $FF;
  RxMpduStartInfo5NewPeerEntry = $100;
  RxMpduStartInfo5DecryptNeeded = $200;
  RxMpduStartInfo5DecapType = $C00;
  RxMpduStartInfo5VlanTagCPadding = $1000;
  RxMpduStartInfo5VlanTagSPadding = $2000;
  RxMpduStartInfo5StripVlanTagC = $4000;
  RxMpduStartInfo5StripVlanTagS = $8000;
  RxMpduStartInfo5PreDelimCount = $FFF0000;
  RxMpduStartInfo5AmpduFlag = $10000000;
  RxMpduStartInfo5BarFrame = $20000000;
  RxMpduStartInfo6MpduLen = $3FFF;
  RxMpduStartInfo6FirstMpdu = $4000;
  RxMpduStartInfo6McastBcast = $8000;
  RxMpduStartInfo6AstIdxNotFound = $10000;
  RxMpduStartInfo6AstIdxTimeout = $20000;
  RxMpduStartInfo6PowerMgmt = $40000;
  RxMpduStartInfo6NonQos = $80000;
  RxMpduStartInfo6NullData = $100000;
  RxMpduStartInfo6MgmtType = $200000;
  RxMpduStartInfo6CtrlType = $400000;
  RxMpduStartInfo6MoreData = $800000;
  RxMpduStartInfo6Eosp = $1000000;
  RxMpduStartInfo6Fragment = $2000000;
  RxMpduStartInfo6Order = $4000000;
  RxMpduStartInfo6UapsdTrigger = $8000000;
  RxMpduStartInfo6EncryptRequired = $10000000;
  RxMpduStartInfo6Directed = $20000000;
  RxMpduStartRawMpdu = 1;
  RxMpduStartInfo7ReoDestInd = $1F;
  RxMpduStartInfo7LmacPeerIdMsb = $60;
  RxMpduStartInfo7FlowIdToeplitz = $80;
  RxMpduStartInfo7PktSelFpUcastData = $100;
  RxMpduStartInfo7PktSelFpMcastData = $200;
  RxMpduStartInfo7PktSelFpCtrlBar = $400;
  RxMpduStartInfo7Rxdma0SrcRingSel = $1800;
  RxMpduStartInfo7Rxdma0DstRingSel = $6000;
  RxMpduStartInfo8ReoQueueDescHi = $FF;
  RxMpduStartInfo8RecvQueueNum = $FFFF00;
  RxMpduStartInfo8PreDelimErrWarn = $1000000;
  RxMpduStartInfo8FirstDelimErr = $2000000;
  RxMpduStartInfo9EpdEn = 1;
  RxMpduStartInfo9AllFrameEncpd = 2;
  RxMpduStartInfo9EncType = $3C;
  RxMpduStartInfo9VarWepKeyWidth = $C0;
  RxMpduStartInfo9MeshSta = $300;
  RxMpduStartInfo9BssidHit = $400;
  RxMpduStartInfo9BssidNum = $7800;
  RxMpduStartInfo9Tid = $78000;
  RxMpduStartInfo10RxpcuMpduFltr = 3;
  RxMpduStartInfo10SwFrameGrpId = $1FC;
  RxMpduStartInfo10NdpFrame = $200;
  RxMpduStartInfo10PhyErr = $400;
  RxMpduStartInfo10PhyErrMpduHdr = $800;
  RxMpduStartInfo10ProtoVerErr = $1000;
  RxMpduStartInfo10AstLookupValid = $2000;
  RxMpduStartInfo11MpduFctrlValid = 1;
  RxMpduStartInfo11MpduDurValid = 2;
  RxMpduStartInfo11MacAddr1Valid = 4;
  RxMpduStartInfo11MacAddr2Valid = 8;
  RxMpduStartInfo11MacAddr3Valid = $10;
  RxMpduStartInfo11MacAddr4Valid = $20;
  RxMpduStartInfo11MpduSeqCtrlValid = $40;
  RxMpduStartInfo11MpduQosCtrlValid = $80;
  RxMpduStartInfo11MpduHtCtrlValid = $100;
  RxMpduStartInfo11EncryptInfoValid = $200;
  RxMpduStartInfo11MpduFragNumber = $3C00;
  RxMpduStartInfo11MoreFragFlag = $4000;
  RxMpduStartInfo11FromDs = $10000;
  RxMpduStartInfo11ToDs = $20000;
  RxMpduStartInfo11Encrypted = $40000;
  RxMpduStartInfo11MpduRetry = $80000;
  RxMpduStartInfo11MpduSeqNum = $FFF00000;
  RxMpduStartInfo12KeyId = $FF;
  RxMpduStartInfo12NewPeerEntry = $100;
  RxMpduStartInfo12DecryptNeeded = $200;
  RxMpduStartInfo12DecapType = $C00;
  RxMpduStartInfo12VlanTagCPadding = $1000;
  RxMpduStartInfo12VlanTagSPadding = $2000;
  RxMpduStartInfo12StripVlanTagC = $4000;
  RxMpduStartInfo12StripVlanTagS = $8000;
  RxMpduStartInfo12PreDelimCount = $FFF0000;
  RxMpduStartInfo12AmpduFlag = $10000000;
  RxMpduStartInfo12BarFrame = $20000000;
  RxMpduStartInfo12RawMpdu = $40000000;
  RxMpduStartInfo13MpduLen = $3FFF;
  RxMpduStartInfo13FirstMpdu = $4000;
  RxMpduStartInfo13McastBcast = $8000;
  RxMpduStartInfo13AstIdxNotFound = $10000;
  RxMpduStartInfo13AstIdxTimeout = $20000;
  RxMpduStartInfo13PowerMgmt = $40000;
  RxMpduStartInfo13NonQos = $80000;
  RxMpduStartInfo13NullData = $100000;
  RxMpduStartInfo13MgmtType = $200000;
  RxMpduStartInfo13CtrlType = $400000;
  RxMpduStartInfo13MoreData = $800000;
  RxMpduStartInfo13Eosp = $1000000;
  RxMpduStartInfo13Fragment = $2000000;
  RxMpduStartInfo13Order = $4000000;
  RxMpduStartInfo13UapsdTrigger = $8000000;
  RxMpduStartInfo13EncryptRequired = $10000000;
  RxMpduStartInfo13Directed = $20000000;
  RxMpduStartInfo13AmsduPresent = $40000000;
  RxMsduStartInfo1MsduLength = $3FFF;
  RxMsduStartInfo1Rsvd1a = $4000;
  RxMsduStartInfo1IpsecEsp = $8000;
  RxMsduStartInfo1L3Offset = $7F0000;
  RxMsduStartInfo1IpsecAh = $800000;
  RxMsduStartInfo1L4Offset = $FF000000;
  RxMsduStartInfo2MsduNumber = $FF;
  RxMsduStartInfo2DecapType = $300;
  RxMsduStartInfo2Ipv4 = $400;
  RxMsduStartInfo2Ipv6 = $800;
  RxMsduStartInfo2Tcp = $1000;
  RxMsduStartInfo2Udp = $2000;
  RxMsduStartInfo2IpFrag = $4000;
  RxMsduStartInfo2TcpOnlyAck = $8000;
  RxMsduStartInfo2DaIsBcastMcast = $10000;
  RxMsduStartInfo2SelectedToeplitzHash = $60000;
  RxMsduStartInfo2IpFixedHdrValid = $80000;
  RxMsduStartInfo2IpExtnHdrValid = $100000;
  RxMsduStartInfo2IpTcpUdpHdrValid = $200000;
  RxMsduStartInfo2MeshCtrlPresent = $400000;
  RxMsduStartInfo2Ldpc = $800000;
  RxMsduStartInfo2Ip4Ip6NxtHdr = $FF000000;
  RxMsduStartInfo2DecapFormat = $300;
  RxMsduStartInfo3UserRssi = $FF;
  RxMsduStartInfo3PktType = $F00;
  RxMsduStartInfo3Stbc = $1000;
  RxMsduStartInfo3Sgi = $6000;
  RxMsduStartInfo3RateMcs = $78000;
  RxMsduStartInfo3RecvBw = $180000;
  RxMsduStartInfo3ReceptionType = $E00000;
  RxMsduStartInfo3MimoSsBitmap = $FF000000;
  RxMsduEndInfo0RxpcuMpduFitler = 3;
  RxMsduEndInfo0SwFrameGrpId = $1FC;
  RxMsduEndInfo1KeyId = $FF;
  RxMsduEndInfo1CceSuperRule = $3F00;
  RxMsduEndInfo1CcndTruncate = $4000;
  RxMsduEndInfo1CcndCceDis = $8000;
  RxMsduEndInfo1ExtWapiPn = $FFFF0000;
  RxMsduEndInfo2ReportedMpduLen = $3FFF;
  RxMsduEndInfo2FirstMsdu = $4000;
  RxMsduEndInfo2FirstMsduWcn6855 = $10000000;
  RxMsduEndInfo2LastMsdu = $8000;
  RxMsduEndInfo2LastMsduWcn6855 = $20000000;
  RxMsduEndInfo2SaIdxTimeout = $10000;
  RxMsduEndInfo2DaIdxTimeout = $20000;
  RxMsduEndInfo2MsduLimitErr = $40000;
  RxMsduEndInfo2FlowIdxTimeout = $80000;
  RxMsduEndInfo2FlowIdxInvalid = $100000;
  RxMsduEndInfo2WifiParserErr = $200000;
  RxMsduEndInfo2AmsduParsetErr = $400000;
  RxMsduEndInfo2SaIsValid = $800000;
  RxMsduEndInfo2DaIsValid = $1000000;
  RxMsduEndInfo2DaIsMcbc = $2000000;
  RxMsduEndInfo2L3HdrPadding = $C000000;
  RxMsduEndInfo3TcpFlag = $1FF;
  RxMsduEndInfo3LroEligible = $200;
  RxMsduEndInfo4DaOffset = $3F;
  RxMsduEndInfo4SaOffset = $FC0;
  RxMsduEndInfo4DaOffsetValid = $1000;
  RxMsduEndInfo4SaOffsetValid = $2000;
  RxMsduEndInfo4L3Type = $FFFF0000;
  RxMsduEndInfo5MsduDrop = 1;
  RxMsduEndInfo5ReoDestInd = $3E;
  RxMsduEndInfo5FlowIdx = $3FFFFC0;
  RxMsduEndMpduLengthInfo = $3FFF;
  RxMsduEndInfo2DaOffset = $3F;
  RxMsduEndInfo2SaOffset = $FC0;
  RxMsduEndInfo2DaOffsetValid = $1000;
  RxMsduEndInfo2SaOffsetValid = $2000;
  RxMsduEndInfo2L3Type = $FFFF0000;
  RxMsduEndInfo4SaIdxTimeout = 1;
  RxMsduEndInfo4DaIdxTimeout = 2;
  RxMsduEndInfo4MsduLimitErr = 4;
  RxMsduEndInfo4FlowIdxTimeout = 8;
  RxMsduEndInfo4FlowIdxInvalid = $10;
  RxMsduEndInfo4WifiParserErr = $20;
  RxMsduEndInfo4AmsduParserErr = $40;
  RxMsduEndInfo4SaIsValid = $80;
  RxMsduEndInfo4DaIsValid = $100;
  RxMsduEndInfo4DaIsMcbc = $200;
  RxMsduEndInfo4L3HdrPadding = $C00;
  RxMsduEndInfo4FirstMsdu = $1000;
  RxMsduEndInfo4LastMsdu = $2000;
  RxMsduEndInfo6AggrCount = $FF;
  RxMsduEndInfo6FlowAggrContn = $100;
  RxMsduEndInfo6FisaTimeout = $200;
  RxMpduEndInfo1UnsupKtypeShortFrame = $800;
  RxMpduEndInfo1RxInTxDecryptByt = $1000;
  RxMpduEndInfo1OverflowErr = $2000;
  RxMpduEndInfo1MpduLenErr = $4000;
  RxMpduEndInfo1TkipMicErr = $8000;
  RxMpduEndInfo1DecryptErr = $10000;
  RxMpduEndInfo1UnencryptedFrameErr = $20000;
  RxMpduEndInfo1PnFieldsValid = $40000;
  RxMpduEndInfo1FcsErr = $80000;
  RxMpduEndInfo1MsduLenErr = $100000;
  RxMpduEndInfo1Rxdma0DestRing = $600000;
  RxMpduEndInfo1Rxdma1DestRing = $1800000;
  RxMpduEndInfo1DecryptStatusCode = $E000000;
  RxMpduEndInfo1RxBitmapNotUpd = $10000000;
  HalRxDescPadding0Bytes = 4;
  HalRxDescPadding1Bytes = $10;
  HalRxDescHdrStatusLen = $78;
  HalRxRuAllocTypeMax = 6;
  Ru26 = 1;
  Ru52 = 2;
  Ru106 = 4;
  Ru242 = 9;
  Ru484 = $12;
  Ru996 = $25;
  RxDescRxpcuFilterPass = 0;
  RxDescRxpcuFilterMonitorClient = 1;
  RxDescRxpcuFilterMonitorOther = 2;
  RxDescSwFrameGrpIdNdpFrame = 0;
  RxDescSwFrameGrpIdMcastData = 1;
  RxDescSwFrameGrpIdUcastData = 2;
  RxDescSwFrameGrpIdNullData = 3;
  RxDescSwFrameGrpIdMgmt0000 = 4;
  RxDescSwFrameGrpIdMgmt0001 = 5;
  RxDescSwFrameGrpIdMgmt0010 = 6;
  RxDescSwFrameGrpIdMgmt0011 = 7;
  RxDescSwFrameGrpIdMgmt0100 = 8;
  RxDescSwFrameGrpIdMgmt0101 = 9;
  RxDescSwFrameGrpIdMgmt0110 = $A;
  RxDescSwFrameGrpIdMgmt0111 = $B;
  RxDescSwFrameGrpIdMgmt1000 = $C;
  RxDescSwFrameGrpIdMgmt1001 = $D;
  RxDescSwFrameGrpIdMgmt1010 = $E;
  RxDescSwFrameGrpIdMgmt1011 = $F;
  RxDescSwFrameGrpIdMgmt1100 = $10;
  RxDescSwFrameGrpIdMgmt1101 = $11;
  RxDescSwFrameGrpIdMgmt1110 = $12;
  RxDescSwFrameGrpIdMgmt1111 = $13;
  RxDescSwFrameGrpIdCtrl0000 = $14;
  RxDescSwFrameGrpIdCtrl0001 = $15;
  RxDescSwFrameGrpIdCtrl0010 = $16;
  RxDescSwFrameGrpIdCtrl0011 = $17;
  RxDescSwFrameGrpIdCtrl0100 = $18;
  RxDescSwFrameGrpIdCtrl0101 = $19;
  RxDescSwFrameGrpIdCtrl0110 = $1A;
  RxDescSwFrameGrpIdCtrl0111 = $1B;
  RxDescSwFrameGrpIdCtrl1000 = $1C;
  RxDescSwFrameGrpIdCtrl1001 = $1D;
  RxDescSwFrameGrpIdCtrl1010 = $1E;
  RxDescSwFrameGrpIdCtrl1011 = $1F;
  RxDescSwFrameGrpIdCtrl1100 = $20;
  RxDescSwFrameGrpIdCtrl1101 = $21;
  RxDescSwFrameGrpIdCtrl1110 = $22;
  RxDescSwFrameGrpIdCtrl1111 = $23;
  RxDescSwFrameGrpIdUnsupported = $24;
  RxDescSwFrameGrpIdPhyErr = $25;
  RxDescDecapTypeRaw = 0;
  RxDescDecapTypeNativeWifi = 1;
  RxDescDecapTypeEthernet2Dix = 2;
  RxDescDecapType8023 = 3;
  RxDescDecryptStatusCodeOk = 0;
  RxDescDecryptStatusCodeUnprotectedFrame = 1;
  RxDescDecryptStatusCodeDataErr = 2;
  RxDescDecryptStatusCodeKeyInvalid = 3;
  RxDescDecryptStatusCodePeerEntryInvalid = 4;
  RxDescDecryptStatusCodeOther = 5;
  RxMsduStartPktType11a = 0;
  RxMsduStartPktType11b = 1;
  RxMsduStartPktType11n = 2;
  RxMsduStartPktType11ac = 3;
  RxMsduStartPktType11ax = 4;
  RxMsduStartSgi08Us = 0;
  RxMsduStartSgi04Us = 1;
  RxMsduStartSgi16Us = 2;
  RxMsduStartSgi32Us = 3;
  RxMsduStartRecvBw20mhz = 0;
  RxMsduStartRecvBw40mhz = 1;
  RxMsduStartRecvBw80mhz = 2;
  RxMsduStartRecvBw160mhz = 3;
  RxMsduStartReceptionTypeSu = 0;
  RxMsduStartReceptionTypeDlMuMimo = 1;
  RxMsduStartReceptionTypeDlMuOfdma = 2;
  RxMsduStartReceptionTypeDlMuOfdmaMimo = 3;
  RxMsduStartReceptionTypeUlMuMimo = 4;
  RxMsduStartReceptionTypeUlMuOfdma = 5;
  RxMsduStartReceptionTypeUlMuOfdmaMimo = 6;
  RxMpduEndRxdmaDestRingRelease = 0;
  RxMpduEndRxdmaDestRingFw = 1;
  RxMpduEndRxdmaDestRingSw = 2;
  RxMpduEndRxdmaDestRingReo = 3;
  CeCountMax = $C;
  CeAttrByteSwapData = 2;
  CeAttrDisIntr = 8;
  CeAttrFlags = 0;
  Ath11kCeUsageThreshold = $20;
  PipedirNone = 0;
  PipedirIn = 1;
  PipedirOut = 2;
  PipedirInout = 3;
  PipedirInoutH2h = 4;
  CeHostIeAddress = $A1803C;
  CeHostIe2Address = $A18040;
  CeHostIe3Address = $A1803C;
  CeHostIpq5018IeAddress = $841804C;
  CeHostIpq5018Ie2Address = $8418050;
  CeHostIpq5018Ie3Address = $841804C;
  CeHostIe3Shift = $C;
  Ath11kCeRxPostRetryJiffies = $32;
  CeDescRingAlign = 8;
  HtcHdrEndpointid = $FF;
  HtcHdrFlags = $FF00;
  HtcHdrPayloadlen = $FFFF0000;
  HtcHdrControlbytes0 = $FF;
  HtcHdrControlbytes1 = $FF00;
  HtcHdrReserved = $FFFF0000;
  HtcSvcMsgServiceId = $FFFF0000;
  HtcSvcMsgConnectionflags = $FFFF;
  HtcSvcMsgServicemetalength = $FF0000;
  HtcReadyMsgCreditcount = $FFFF0000;
  HtcReadyMsgCreditsize = $FFFF;
  HtcReadyMsgMaxendpoints = $FF0000;
  HtcReadyExMsgHtcversion = $FF;
  HtcReadyExMsgMaxmsgsperhtcbundle = $FF00;
  HtcSvcRespMsgServiceid = $FFFF0000;
  HtcSvcRespMsgStatus = $FF;
  HtcSvcRespMsgEndpointid = $FF00;
  HtcSvcRespMsgMaxmsgsize = $FFFF0000;
  HtcSvcRespMsgServicemetalength = $FF;
  HtcMsgMessageid = $FFFF;
  HtcSetupCompleteExMsgSetupflags = $FFFFFFFF;
  HtcSetupCompleteExMsgMaxmsgsperbundledrecv = $FF;
  HtcSetupCompleteExMsgRsvd0 = $FF00;
  HtcSetupCompleteExMsgRsvd1 = $FF0000;
  HtcSetupCompleteExMsgRsvd2 = $FF000000;
  Ath11kHtcConnFlagsThresholdLevelMask = 3;
  Ath11kHtcConnFlagsRecvAlloc = $FF00;
  Ath11kGlobalDisableCreditFlow = 2;
  Ath11kNumControlTxBuffers = 2;
  Ath11kHtcMaxLen = $1000;
  Ath11kHtcMaxCtrlMsgLen = $100;
  Ath11kHtcWaitTimeoutHz = $3E8;
  Ath11kHtcControlBufferSize = $108;
  Ath11kHtcConnSvcTimeoutHz = $3E8;
  Ath11kHtcMaxServiceAllocEntries = 8;
  Ath11kHtcFlagNeedCreditUpdate = 1;
  Ath11kHtcFlagSendBundle = 2;
  Ath11kHtcFlagTrailerPresent = 2;
  Ath11kHtcFlagBundleMask = $F0;
  Ath11kHtcMsgReadyId = 1;
  Ath11kHtcMsgConnectServiceId = 2;
  Ath11kHtcMsgConnectServiceRespId = 3;
  Ath11kHtcMsgSetupCompleteId = 4;
  Ath11kHtcMsgSetupCompleteExId = 5;
  Ath11kHtcMsgSendSuspendComplete = 6;
  Ath11kHtcMsgNackSuspend = 7;
  Ath11kHtcMsgWakeupFromSuspendId = 8;
  Ath11kHtcVersion2p0 = 0;
  Ath11kHtcVersion2p1 = 1;
  Ath11kHtcConnFlagsThresholdLevelOneFourth = 0;
  Ath11kHtcConnFlagsThresholdLevelOneHalf = 1;
  Ath11kHtcConnFlagsThresholdLevelThreeFourths = 2;
  Ath11kHtcConnFlagsThresholdLevelUnity = 3;
  Ath11kHtcConnFlagsReduceCreditDribble = 4;
  Ath11kHtcConnFlagsDisableCreditFlowCtrl = 8;
  Ath11kHtcConnSvcStatusSuccess = 0;
  Ath11kHtcConnSvcStatusNotFound = 1;
  Ath11kHtcConnSvcStatusFailed = 2;
  Ath11kHtcConnSvcStatusNoResources = 3;
  Ath11kHtcConnSvcStatusNoMoreEp = 4;
  Ath11kHtcRecordNull = 0;
  Ath11kHtcRecordCredits = 1;
  Ath11kHtcSvcGrpRsvd = 0;
  Ath11kHtcSvcGrpWmi = 1;
  Ath11kHtcSvcGrpNmi = 2;
  Ath11kHtcSvcGrpHtt = 3;
  Ath11kHtcSvcGrpCfg = 4;
  Ath11kHtcSvcGrpIpa = 5;
  Ath11kHtcSvcGrpPktlog = 6;
  Ath11kHtcSvcGrpTest = $FE;
  Ath11kHtcSvcGrpLast = $FF;
  Ath11kHtcSvcIdReserved = 0;
  Ath11kHtcSvcIdUnused = 0;
  Ath11kHtcSvcIdRsvdCtrl = 1;
  Ath11kHtcSvcIdWmiControl = $100;
  Ath11kHtcSvcIdWmiDataBe = $101;
  Ath11kHtcSvcIdWmiDataBk = $102;
  Ath11kHtcSvcIdWmiDataVi = $103;
  Ath11kHtcSvcIdWmiDataVo = $104;
  Ath11kHtcSvcIdWmiControlMac1 = $105;
  Ath11kHtcSvcIdWmiControlMac2 = $106;
  Ath11kHtcSvcIdNmiControl = $200;
  Ath11kHtcSvcIdNmiData = $201;
  Ath11kHtcSvcIdHttDataMsg = $300;
  Ath11kHtcSvcIdTestRawStreams = $FE00;
  Ath11kHtcSvcIdIpaTx = $500;
  Ath11kHtcSvcIdPktLog = $600;
  Ath11kHtcEpUnused = -1;
  Ath11kHtcEp0 = 0;
  Ath11kHtcEp1 = 1;
  Ath11kHtcEp2 = 2;
  Ath11kHtcEp3 = 3;
  Ath11kHtcEp4 = 4;
  Ath11kHtcEp5 = 5;
  Ath11kHtcEp6 = 6;
  Ath11kHtcEp7 = 7;
  Ath11kHtcEp8 = 8;
  Ath11kHtcEpCount = 9;
  MaxRxdmaPerPdev = 2;
  DpReoDescFreeThreshold = $40;
  DpReoDescFreeTimeoutMs = $3E8;
  DpMonPurgeTimeoutMs = $64;
  DpMonServiceBudget = $80;
  DpLinkDescAllocSizeThresh = $200000;
  DpLinkDescBanksMax = 8;
  DpRxDescCookieIndexMax = $3FFFF;
  DpRxDescCookiePoolIdMax = $1C0000;
  DpRxDescCookieMax = $1FFFFF;
  DpNotPpduIdWrapAround = $4E20;
  DpNumClientsMax = $40;
  DpAvgTidsPerClient = 2;
  DpNumTidsMax = $80;
  DpAvgMsdusPerFlow = $80;
  DpAvgFlowsPerTid = 2;
  DpAvgMpdusPerTidMax = $80;
  DpAvgMsdusPerMpdu = 4;
  DpRxHashEnable = 1;
  DpBaWinSzMax = $100;
  DpTclNumRingMax = 3;
  DpIdleScatterBufsMax = $10;
  DpWbmReleaseRingSize = $40;
  DpTclDataRingSize = $200;
  DpTclDataRingSizeWcn6750 = $800;
  DpTxCompRingSize = $8000;
  DpTxIdrSize = $8000;
  DpTclCmdRingSize = $20;
  DpTclStatusRingSize = $20;
  DpReoDstRingMax = 4;
  DpReoDstRingSize = $800;
  DpReoReinjectRingSize = $20;
  DpRxReleaseRingSize = $400;
  DpReoExceptionRingSize = $80;
  DpReoCmdRingSize = $100;
  DpReoStatusRingSize = $800;
  DpRxdmaBufRingSize = $1000;
  DpRxdmaRefillRingSize = $800;
  DpRxdmaErrDstRingSize = $400;
  DpRxdmaMonStatusRingSize = $400;
  DpRxdmaMonitorBufRingSize = $1000;
  DpRxdmaMonitorDstRingSize = $800;
  DpRxdmaMonitorDescRingSize = $1000;
  DpRxReleaseRingNum = 3;
  DpRxBufferSize = $800;
  DpRxBufferSizeLite = $400;
  DpRxBufferAlignSize = $80;
  DpRxdmaBufCookieBufId = $3FFFF;
  DpRxdmaBufCookiePdevId = $1C0000;
  DpTxDescIdMacId = 3;
  DpTxDescIdMsduId = $7FFFC;
  DpTxDescIdPoolId = $180000;
  Ath11kShadowDpTimerInterval = $14;
  Ath11kShadowCtrlTimerInterval = $A;
  HttTclMetaDataType = 1;
  HttTclMetaDataValidHtt = 2;
  HttTclMetaDataVdevId = $3FC;
  HttTclMetaDataPdevId = $C00;
  HttTclMetaDataHostInspected = $1000;
  HttTclMetaDataPeerId = $FFFC;
  HttTxWbmCompStatusOffset = 8;
  HttInvalidPeerId = $FFFF;
  HttTxWbmCompInfo0Status = $1E00;
  HttTxWbmCompInfo0ReinjectReason = $1E000;
  HttTxWbmCompInfo1AckRssi = $FF000000;
  HttTxWbmCompInfo2SwPeerId = $FFFF;
  HttTxWbmCompInfo2Valid = $200000;
  HttVerReqInfoMsgId = $FF;
  HttSrngSetupCmdInfo0MsgType = $FF;
  HttSrngSetupCmdInfo0PdevId = $FF00;
  HttSrngSetupCmdInfo0RingId = $FF0000;
  HttSrngSetupCmdInfo0RingType = $FF000000;
  HttSrngSetupCmdInfo1RingSize = $FFFF;
  HttSrngSetupCmdInfo1RingEntrySize = $FF0000;
  HttSrngSetupCmdInfo1RingLoopCntDis = $2000000;
  HttSrngSetupCmdInfo1RingFlagsMsiSwap = $8000000;
  HttSrngSetupCmdInfo1RingFlagsHostFwSwap = $10000000;
  HttSrngSetupCmdInfo1RingFlagsTlvSwap = $20000000;
  HttSrngSetupCmdIntrInfoBatchCounterThresh = $7FFF;
  HttSrngSetupCmdIntrInfoSwIntrMode = $8000;
  HttSrngSetupCmdIntrInfoIntrTimerThresh = $FFFF0000;
  HttSrngSetupCmdInfo2IntrLowThresh = $FFFF;
  HttSrngSetupCmdInfo2PreFetchTimerCfg = $10000;
  HttSrngSetupCmdInfo2ResponseRequired = $80000;
  HttPpduStatsCfgMsgType = $FF;
  HttPpduStatsCfgSocStats = $100;
  HttPpduStatsCfgPdevId = $FE00;
  HttPpduStatsCfgTlvTypeBitmask = $FFFF0000;
  HttPpduStatsTagDefault = $E67;
  HttPpduStatsTagPktlog = $3FFF;
  HttRxRingSelectionCfgCmdInfo0MsgType = $FF;
  HttRxRingSelectionCfgCmdInfo0PdevId = $FF00;
  HttRxRingSelectionCfgCmdInfo0RingId = $FF0000;
  HttRxRingSelectionCfgCmdInfo0Ss = $1000000;
  HttRxRingSelectionCfgCmdInfo0Ps = $2000000;
  HttRxRingSelectionCfgCmdInfo1BufSize = $FFFF;
  HttRxFpMgmtFilterFlags0 = $9049249;
  HttRxMdMgmtFilterFlags0 = $12092492;
  HttRxMoMgmtFilterFlags0 = $24124924;
  HttRxFpMgmtFilterFlags1 = $1249;
  HttRxMdMgmtFilterFlags1 = $2492;
  HttRxMoMgmtFilterFlags1 = $4924;
  HttRxFpCtrlFilterFlasg2 = $9200000;
  HttRxMdCtrlFilterFlasg2 = $12400000;
  HttRxMoCtrlFilterFlasg2 = $24800000;
  HttRxFpCtrlFilterFlasg3 = $9249;
  HttRxMdCtrlFilterFlasg3 = $12492;
  HttRxMoCtrlFilterFlasg3 = $24924;
  HttRxFpDataFilterFlasg3 = $1240000;
  HttRxMdDataFilterFlasg3 = $2480000;
  HttRxMoDataFilterFlasg3 = $4900000;
  HttRxMonFpMgmtFilterFlags0 = $9249249;
  HttRxMonMoMgmtFilterFlags0 = $24924924;
  HttRxMonFpMgmtFilterFlags1 = $9249;
  HttRxMonMoMgmtFilterFlags1 = $24924;
  HttRxMonFpCtrlFilterFlasg2 = $9249249;
  HttRxMonMoCtrlFilterFlasg2 = $24924924;
  HttRxMonFpCtrlFilterFlasg3 = $9249;
  HttRxMonMoCtrlFilterFlasg3 = $24924;
  HttRxMonFpDataFilterFlasg3 = $1240000;
  HttRxMonMoDataFilterFlasg3 = $4900000;
  HttRxMonFilterTlvFlags = $1F01;
  HttRxMonFilterTlvFlagsMonStatusRing = $1F01;
  HttRxMonFilterTlvFlagsMonBufRing = $FF;
  HttRxFullMonModeCfgCmdInfo0MsgType = $FF;
  HttRxFullMonModeCfgCmdInfo0PdevId = $FF00;
  HttRxFullMonModeCfgCmdCfgEnable = 1;
  HttRxFullMonModeCfgCmdCfgZeroMpdusEnd = 2;
  HttRxFullMonModeCfgCmdCfgNonZeroMpdusEnd = 4;
  HttRxFullMonModeCfgCmdCfgReleaseRing = $7F8;
  HttTargetVersionMajor = 3;
  HttT2hMsgType = $FF;
  HttT2hVersionConfMinor = $FF00;
  HttT2hVersionConfMajor = $FF0000;
  HttT2hPeerMapInfoVdevId = $FF00;
  HttT2hPeerMapInfoPeerId = $FFFF0000;
  HttT2hPeerMapInfo1MacAddrH16 = $FFFF;
  HttT2hPeerMapInfo1HwPeerId = $FFFF0000;
  HttT2hPeerMapInfo2AstHashVal = $FFFF;
  HttT2hPeerMapInfo2NextHopM = $10000;
  HttT2hPeerMapInfo2NextHopS = $10;
  HttT2hPeerUnmapInfoVdevId = $FF00;
  HttT2hPeerUnmapInfoPeerId = $FFFF0000;
  HttT2hPeerUnmapInfo1MacAddrH16 = $FFFF;
  HttT2hPeerMapInfo1NextHopM = $10000;
  HttT2hPeerMapInfo1NextHopS = $10;
  HttBackpressureEventPdevIdM = $FF00;
  HttBackpressureEventRingTypeM = $FF0000;
  HttBackpressureEventRingIdM = $FF000000;
  HttBackpressureEventHpM = $FFFF;
  HttBackpressureEventTpM = $FFFF0000;
  HttBackpressureUmacRingType = 0;
  HttBackpressureLmacRingType = 1;
  HttT2hPpduStatsInfoPdevId = $C00;
  HttT2hPpduStatsInfoPayloadSize = $FFFF0000;
  HttTlvTag = $FFF;
  HttTlvLen = $FFF000;
  HttPpduStatsCmnFlagsFrameTypeM = $FF;
  HttPpduStatsCmnFlagsQueueTypeM = $FF00;
  HttPpduStatsCmnFlagsBwM = $F0000;
  HttPpduStatsUserRateInfo0UserPosM = $F;
  HttPpduStatsUserRateInfo0MuGroupIdM = $FF0;
  HttPpduStatsUserRateInfo1RespTypeValdM = 1;
  HttPpduStatsUserRateInfo1PpduTypeM = $3E;
  HttPpduStatsUserRateFlagsLtfSizeM = 3;
  HttPpduStatsUserRateFlagsStbcM = 4;
  HttPpduStatsUserRateFlagsHeReM = 8;
  HttPpduStatsUserRateFlagsTxbfM = $F0;
  HttPpduStatsUserRateFlagsBwM = $F00;
  HttPpduStatsUserRateFlagsNssM = $F000;
  HttPpduStatsUserRateFlagsMcsM = $F0000;
  HttPpduStatsUserRateFlagsPreambleM = $F00000;
  HttPpduStatsUserRateFlagsGiM = $F000000;
  HttPpduStatsUserRateFlagsDcmM = $10000000;
  HttPpduStatsUserRateFlagsLdpcM = $20000000;
  HttPpduStatsUserRateRespFlagsLtfSizeM = 3;
  HttPpduStatsUserRateRespFlagsStbcM = 4;
  HttPpduStatsUserRateRespFlagsHeReM = 8;
  HttPpduStatsUserRateRespFlagsTxbfM = $F0;
  HttPpduStatsUserRateRespFlagsBwM = $F00;
  HttPpduStatsUserRateRespFlagsNssM = $F000;
  HttPpduStatsUserRateRespFlagsMcsM = $F0000;
  HttPpduStatsUserRateRespFlagsPreambleM = $F00000;
  HttPpduStatsUserRateRespFlagsGiM = $F000000;
  HttPpduStatsUserRateRespFlagsDcmM = $10000000;
  HttPpduStatsUserRateRespFlagsLdpcM = $20000000;
  HttPpduStatsTxInfoFlagsRatecodeM = $FF;
  HttPpduStatsTxInfoFlagsIsAmpduM = $100;
  HttPpduStatsTxInfoFlagsBaAckFailedM = $600;
  HttPpduStatsTxInfoFlagsBwM = $3800;
  HttPpduStatsTxInfoFlagsSgiM = $4000;
  HttPpduStatsTxInfoFlagsPeeridM = $FFFF0000;
  HttPpduStatsUsrCmpltnCmnFlagsLongRetryM = $F;
  HttPpduStatsUsrCmpltnCmnFlagsShortRetryM = $F0;
  HttPpduStatsUsrCmpltnCmnFlagsIsAmpduM = $100;
  HttPpduStatsUsrCmpltnCmnFlagsRespTypeM = $1E00;
  HttPpduStatsAckBaInfoNumMpduM = $1FF;
  HttPpduStatsAckBaInfoNumMsduM = $1FFFE00;
  HttPpduStatsAckBaInfoTidNum = $FE000000;
  HttPpduStatsNonQosTid = $10;
  HttPpduStatsMaxUsers = 8;
  HttPpduDescMaxDepth = $10;
  HttStatDefaultResetStartOffset = 0;
  HttStatDefaultCfg0AllHwqs = $FFFFFFFF;
  HttStatDefaultCfg0AllTxqs = $FFFFFFFF;
  HttStatDefaultCfg0AllCmdqs = $FFFF;
  HttStatDefaultCfg0AllRings = $FFFF;
  HttStatDefaultCfg0ActivePeers = $FF;
  HttStatDefaultCfg0CcaCumulative = 0;
  HttStatDefaultCfg0ActiveVdevs = 0;
  HttStatPeerInfoMacAddr = 1;
  HttStatDefaultPeerReqType = $7F;
  HttT2hExtStatsInfo1Done = $800;
  HttT2hExtStatsInfo1Length = $FFFF0000;
  HttMacAddrL320 = $FF;
  HttMacAddrL321 = $FF00;
  HttMacAddrL322 = $FF0000;
  HttMacAddrL323 = $FF000000;
  HttMacAddrH160 = $FF;
  HttMacAddrH161 = $FF00;
  DpMonStatusMatch = 0;
  DpMonStatusNoDma = 1;
  DpMonStatusLag = 2;
  DpMonStatusLead = 3;
  DpMonStatusReplinish = 4;
  DpPpduStatusStart = 0;
  DpPpduStatusDone = 1;
  HttH2tMsgTypeVersionReq = 0;
  HttH2tMsgTypeSringSetup = $B;
  HttH2tMsgTypeRxRingSelectionCfg = $C;
  HttH2tMsgTypeExtStatsCfg = $10;
  HttH2tMsgTypePpduStatsCfg = $11;
  HttH2tMsgTypeRxFullMonitorMode = $17;
  HttHwToSwRing = 0;
  HttSwToHwRing = 1;
  HttSwToSwRing = 2;
  HttRxdmaHostBufRing = 0;
  HttRxdmaMonitorStatusRing = 1;
  HttRxdmaMonitorBufRing = 2;
  HttRxdmaMonitorDescRing = 3;
  HttRxdmaMonitorDestRing = 4;
  HttHost1ToFwRxbufRing = 5;
  HttHost2ToFwRxbufRing = 6;
  HttRxdmaNonMonitorDestRing = 7;
  HttPpduStatsTagCommon = 0;
  HttPpduStatsTagUsrCommon = 1;
  HttPpduStatsTagUsrRate = 2;
  HttPpduStatsTagUsrMpduEnqBitmap64 = 3;
  HttPpduStatsTagUsrMpduEnqBitmap256 = 4;
  HttPpduStatsTagSchCmdStatus = 5;
  HttPpduStatsTagUsrCompltnCommon = 6;
  HttPpduStatsTagUsrCompltnBaBitmap64 = 7;
  HttPpduStatsTagUsrCompltnBaBitmap256 = 8;
  HttPpduStatsTagUsrCompltnAckBaStatus = 9;
  HttPpduStatsTagUsrCompltnFlush = $A;
  HttPpduStatsTagUsrCommonArray = $B;
  HttPpduStatsTagInfo = $C;
  HttPpduStatsTagTxMgmtctrlPayload = $D;
  HttPpduStatsTagMax = $E;
  HttRxFilterTlvFlagsMpduStart = 1;
  HttRxFilterTlvFlagsMsduStart = 2;
  HttRxFilterTlvFlagsRxPacket = 4;
  HttRxFilterTlvFlagsMsduEnd = 8;
  HttRxFilterTlvFlagsMpduEnd = $10;
  HttRxFilterTlvFlagsPacketHeader = $20;
  HttRxFilterTlvFlagsPerMsduHeader = $40;
  HttRxFilterTlvFlagsAttention = $80;
  HttRxFilterTlvFlagsPpduStart = $100;
  HttRxFilterTlvFlagsPpduEnd = $200;
  HttRxFilterTlvFlagsPpduEndUserStats = $400;
  HttRxFilterTlvFlagsPpduEndUserStatsExt = $800;
  HttRxFilterTlvFlagsPpduEndStatusDone = $1000;
  HttRxFpMgmtPktFilterTlvFlags0AssocReq = 1;
  HttRxMdMgmtPktFilterTlvFlags0AssocReq = 2;
  HttRxMoMgmtPktFilterTlvFlags0AssocReq = 4;
  HttRxFpMgmtPktFilterTlvFlags0AssocResp = 8;
  HttRxMdMgmtPktFilterTlvFlags0AssocResp = $10;
  HttRxMoMgmtPktFilterTlvFlags0AssocResp = $20;
  HttRxFpMgmtPktFilterTlvFlags0ReassocReq = $40;
  HttRxMdMgmtPktFilterTlvFlags0ReassocReq = $80;
  HttRxMoMgmtPktFilterTlvFlags0ReassocReq = $100;
  HttRxFpMgmtPktFilterTlvFlags0ReassocResp = $200;
  HttRxMdMgmtPktFilterTlvFlags0ReassocResp = $400;
  HttRxMoMgmtPktFilterTlvFlags0ReassocResp = $800;
  HttRxFpMgmtPktFilterTlvFlags0ProbeReq = $1000;
  HttRxMdMgmtPktFilterTlvFlags0ProbeReq = $2000;
  HttRxMoMgmtPktFilterTlvFlags0ProbeReq = $4000;
  HttRxFpMgmtPktFilterTlvFlags0ProbeResp = $8000;
  HttRxMdMgmtPktFilterTlvFlags0ProbeResp = $10000;
  HttRxMoMgmtPktFilterTlvFlags0ProbeResp = $20000;
  HttRxFpMgmtPktFilterTlvFlags0ProbeTimingAdv = $40000;
  HttRxMdMgmtPktFilterTlvFlags0ProbeTimingAdv = $80000;
  HttRxMoMgmtPktFilterTlvFlags0ProbeTimingAdv = $100000;
  HttRxFpMgmtPktFilterTlvFlags0Reserved7 = $200000;
  HttRxMdMgmtPktFilterTlvFlags0Reserved7 = $400000;
  HttRxMoMgmtPktFilterTlvFlags0Reserved7 = $800000;
  HttRxFpMgmtPktFilterTlvFlags0Beacon = $1000000;
  HttRxMdMgmtPktFilterTlvFlags0Beacon = $2000000;
  HttRxMoMgmtPktFilterTlvFlags0Beacon = $4000000;
  HttRxFpMgmtPktFilterTlvFlags0Atim = $8000000;
  HttRxMdMgmtPktFilterTlvFlags0Atim = $10000000;
  HttRxMoMgmtPktFilterTlvFlags0Atim = $20000000;
  HttRxFpMgmtPktFilterTlvFlags1Disassoc = 1;
  HttRxMdMgmtPktFilterTlvFlags1Disassoc = 2;
  HttRxMoMgmtPktFilterTlvFlags1Disassoc = 4;
  HttRxFpMgmtPktFilterTlvFlags1Auth = 8;
  HttRxMdMgmtPktFilterTlvFlags1Auth = $10;
  HttRxMoMgmtPktFilterTlvFlags1Auth = $20;
  HttRxFpMgmtPktFilterTlvFlags1Deauth = $40;
  HttRxMdMgmtPktFilterTlvFlags1Deauth = $80;
  HttRxMoMgmtPktFilterTlvFlags1Deauth = $100;
  HttRxFpMgmtPktFilterTlvFlags1Action = $200;
  HttRxMdMgmtPktFilterTlvFlags1Action = $400;
  HttRxMoMgmtPktFilterTlvFlags1Action = $800;
  HttRxFpMgmtPktFilterTlvFlags1ActionNoack = $1000;
  HttRxMdMgmtPktFilterTlvFlags1ActionNoack = $2000;
  HttRxMoMgmtPktFilterTlvFlags1ActionNoack = $4000;
  HttRxFpMgmtPktFilterTlvFlags1Reserved15 = $8000;
  HttRxMdMgmtPktFilterTlvFlags1Reserved15 = $10000;
  HttRxMoMgmtPktFilterTlvFlags1Reserved15 = $20000;
  HttRxFpCtrlPktFilterTlvFlags2CtrlReserved1 = 1;
  HttRxMdCtrlPktFilterTlvFlags2CtrlReserved1 = 2;
  HttRxMoCtrlPktFilterTlvFlags2CtrlReserved1 = 4;
  HttRxFpCtrlPktFilterTlvFlags2CtrlReserved2 = 8;
  HttRxMdCtrlPktFilterTlvFlags2CtrlReserved2 = $10;
  HttRxMoCtrlPktFilterTlvFlags2CtrlReserved2 = $20;
  HttRxFpCtrlPktFilterTlvFlags2CtrlTrigger = $40;
  HttRxMdCtrlPktFilterTlvFlags2CtrlTrigger = $80;
  HttRxMoCtrlPktFilterTlvFlags2CtrlTrigger = $100;
  HttRxFpCtrlPktFilterTlvFlags2CtrlReserved4 = $200;
  HttRxMdCtrlPktFilterTlvFlags2CtrlReserved4 = $400;
  HttRxMoCtrlPktFilterTlvFlags2CtrlReserved4 = $800;
  HttRxFpCtrlPktFilterTlvFlags2CtrlBfRepPoll = $1000;
  HttRxMdCtrlPktFilterTlvFlags2CtrlBfRepPoll = $2000;
  HttRxMoCtrlPktFilterTlvFlags2CtrlBfRepPoll = $4000;
  HttRxFpCtrlPktFilterTlvFlags2CtrlVhtNdp = $8000;
  HttRxMdCtrlPktFilterTlvFlags2CtrlVhtNdp = $10000;
  HttRxMoCtrlPktFilterTlvFlags2CtrlVhtNdp = $20000;
  HttRxFpCtrlPktFilterTlvFlags2CtrlFrameExt = $40000;
  HttRxMdCtrlPktFilterTlvFlags2CtrlFrameExt = $80000;
  HttRxMoCtrlPktFilterTlvFlags2CtrlFrameExt = $100000;
  HttRxFpCtrlPktFilterTlvFlags2CtrlWrapper = $200000;
  HttRxMdCtrlPktFilterTlvFlags2CtrlWrapper = $400000;
  HttRxMoCtrlPktFilterTlvFlags2CtrlWrapper = $800000;
  HttRxFpCtrlPktFilterTlvFlags2Bar = $1000000;
  HttRxMdCtrlPktFilterTlvFlags2Bar = $2000000;
  HttRxMoCtrlPktFilterTlvFlags2Bar = $4000000;
  HttRxFpCtrlPktFilterTlvFlags2Ba = $8000000;
  HttRxMdCtrlPktFilterTlvFlags2Ba = $10000000;
  HttRxMoCtrlPktFilterTlvFlags2Ba = $20000000;
  HttRxFpCtrlPktFilterTlvFlags3Pspoll = 1;
  HttRxMdCtrlPktFilterTlvFlags3Pspoll = 2;
  HttRxMoCtrlPktFilterTlvFlags3Pspoll = 4;
  HttRxFpCtrlPktFilterTlvFlags3Rts = 8;
  HttRxMdCtrlPktFilterTlvFlags3Rts = $10;
  HttRxMoCtrlPktFilterTlvFlags3Rts = $20;
  HttRxFpCtrlPktFilterTlvFlags3Cts = $40;
  HttRxMdCtrlPktFilterTlvFlags3Cts = $80;
  HttRxMoCtrlPktFilterTlvFlags3Cts = $100;
  HttRxFpCtrlPktFilterTlvFlags3Ack = $200;
  HttRxMdCtrlPktFilterTlvFlags3Ack = $400;
  HttRxMoCtrlPktFilterTlvFlags3Ack = $800;
  HttRxFpCtrlPktFilterTlvFlags3Cfend = $1000;
  HttRxMdCtrlPktFilterTlvFlags3Cfend = $2000;
  HttRxMoCtrlPktFilterTlvFlags3Cfend = $4000;
  HttRxFpCtrlPktFilterTlvFlags3CfendAck = $8000;
  HttRxMdCtrlPktFilterTlvFlags3CfendAck = $10000;
  HttRxMoCtrlPktFilterTlvFlags3CfendAck = $20000;
  HttRxFpDataPktFilterTlvFlasg3Mcast = $40000;
  HttRxMdDataPktFilterTlvFlasg3Mcast = $80000;
  HttRxMoDataPktFilterTlvFlasg3Mcast = $100000;
  HttRxFpDataPktFilterTlvFlasg3Ucast = $200000;
  HttRxMdDataPktFilterTlvFlasg3Ucast = $400000;
  HttRxMoDataPktFilterTlvFlasg3Ucast = $800000;
  HttRxFpDataPktFilterTlvFlasg3NullData = $1000000;
  HttRxMdDataPktFilterTlvFlasg3NullData = $2000000;
  HttRxMoDataPktFilterTlvFlasg3NullData = $4000000;
  HttRxMonRingReo = 0;
  HttRxMonRingFw = 1;
  HttRxMonRingSw = 2;
  HttRxMonRingRelease = 3;
  HttT2hMsgTypeVersionConf = 0;
  HttT2hMsgTypePeerMap = 3;
  HttT2hMsgTypePeerUnmap = 4;
  HttT2hMsgTypeRxAddba = 5;
  HttT2hMsgTypePktlog = 8;
  HttT2hMsgTypeSecInd = $B;
  HttT2hMsgTypePeerMap2 = $1E;
  HttT2hMsgTypePeerUnmap2 = $1F;
  HttT2hMsgTypePpduStatsInd = $1D;
  HttT2hMsgTypeExtStatsConf = $1C;
  HttT2hMsgTypeBkpressureEventInd = $24;
  HttSwRingIdxReoReo2sw1Ring = 0;
  HttSwRingIdxReoReo2sw2Ring = 1;
  HttSwRingIdxReoReo2sw3Ring = 2;
  HttSwRingIdxReoReo2sw4Ring = 3;
  HttSwRingIdxReoWbm2reoLinkRing = 4;
  HttSwRingIdxReoReo2tclRing = 5;
  HttSwRingIdxReoReo2fwRing = 6;
  HttSwRingIdxReoReoReleaseRing = 7;
  HttSwRingIdxWbmPpeReleaseRing = 8;
  HttSwRingIdxTclTcl2tqmRing = 9;
  HttSwRingIdxWbmTqmReleaseRing = $A;
  HttSwRingIdxWbmReoReleaseRing = $B;
  HttSwRingIdxWbmWbm2sw0ReleaseRing = $C;
  HttSwRingIdxWbmWbm2sw1ReleaseRing = $D;
  HttSwRingIdxWbmWbm2sw2ReleaseRing = $E;
  HttSwRingIdxWbmWbm2sw3ReleaseRing = $F;
  HttSwRingIdxReoReoCmdRing = $10;
  HttSwRingIdxReoReoStatusRing = $11;
  HttSwUmacRingIdxMax = $12;
  HttSwRingIdxFw2rxdmaBufRing = 0;
  HttSwRingIdxFw2rxdmaStatusRing = 1;
  HttSwRingIdxFw2rxdmaLinkRing = 2;
  HttSwRingIdxSw2rxdmaBufRing = 3;
  HttSwRingIdxWbm2rxdmaLinkRing = 4;
  HttSwRingIdxRxdma2fwRing = 5;
  HttSwRingIdxRxdma2swRing = 6;
  HttSwRingIdxRxdma2releaseRing = 7;
  HttSwRingIdxRxdma2reoRing = 8;
  HttSwRingIdxMonitorStatusRing = 9;
  HttSwRingIdxMonitorBufRing = $A;
  HttSwRingIdxMonitorDescRing = $B;
  HttSwRingIdxMonitorDestRing = $C;
  HttSwLmacRingIdxMax = $D;
  HttPpduStatsBandwidth5mhz = 0;
  HttPpduStatsBandwidth10mhz = 1;
  HttPpduStatsBandwidth20mhz = 2;
  HttPpduStatsBandwidth40mhz = 3;
  HttPpduStatsBandwidth80mhz = 4;
  HttPpduStatsBandwidth160mhz = 5;
  HttPpduStatsBandwidthDyn = 6;
  HttPpduStatsSgi08Us = 0;
  HttPpduStatsSgi04Us = 1;
  HttPpduStatsSgi16Us = 2;
  HttPpduStatsSgi32Us = 3;
  HttPpduStatsUserStatusOk = 0;
  HttPpduStatsUserStatusFiltered = 1;
  HttPpduStatsUserStatusRespTimeout = 2;
  HttPpduStatsUserStatusRespMismatch = 3;
  HttPpduStatsUserStatusAbort = 4;
  DpMaxNwifiHdrLen = $1E;
  DpRxMpduErrFcs = 1;
  DpRxMpduErrDecrypt = 2;
  DpRxMpduErrTkipMic = 4;
  DpRxMpduErrAmsduErr = 8;
  DpRxMpduErrOverflow = $10;
  DpRxMpduErrMsduLen = $20;
  DpRxMpduErrMpduLen = $40;
  DpRxMpduErrUnencryptedFrame = $80;
  DpRxDecapTypeRaw = 0;
  DpRxDecapTypeNativeWifi = 1;
  DpRxDecapTypeEthernet2Dix = 2;
  DpRxDecapType8023 = 3;
  TargetNumPeerKeys = 2;
  TargetAstSkidLimit = $10;
  TargetNumOffldPeers = 4;
  TargetNumOffldReorderBuffs = 4;
  TargetTxChainMask = $17;
  TargetRxChainMask = $17;
  TargetRxTimeoutLoPri = $64;
  TargetRxTimeoutHiPri = $28;
  TargetDecapModeRaw = 0;
  TargetDecapModeNativeWifi = 1;
  TargetDecapModeEth = 2;
  TargetScanMaxPendingReqs = 4;
  TargetBmissOffloadMaxVdev = 3;
  TargetRoamOffloadMaxVdev = 3;
  TargetRoamOffloadMaxApProfiles = 8;
  TargetGtkOffloadMaxVdev = 3;
  TargetNumMcastGroups = $C;
  TargetNumMcastTableElems = $40;
  TargetMcast2ucastMode = 2;
  TargetTxDbgLogSize = $400;
  TargetRxSkipDefragTimeoutDupDetectionCheck = 1;
  TargetVowConfig = 0;
  TargetNumMsduDesc = $9C4;
  TargetMaxFragEntries = 6;
  TargetMaxBcnOffld = $10;
  TargetNumWdsEntries = $20;
  TargetDmaBurstSize = 1;
  TargetRxBatchmode = 1;
  TargetEmaMaxProfilePeriod = 8;
  Ath11kHwMaxQueues = 4;
  Ath11kQueueLen = $1000;
  ATH11kHwRatecodeCckShortPreamMask = 4;
  Ath11kFwDir = 'ath11k';
  Ath11kBoardMagic = 'QCA-ATH11K-BOARD';
  Ath11kBoardApi2File = 'board-2.bin';
  Ath11kDefaultBoardFile = 'board.bin';
  Ath11kDefaultCalFile = 'caldata.bin';
  Ath11kAmssFile = 'amss.bin';
  Ath11kM3File = 'm3.bin';
  Ath11kRegdbFileName = 'regdb.bin';
  Ath11kExtIrqGrpNumMax = $B;
  Ath11kHwRateCckLp11m = 0;
  Ath11kHwRateCckLp55m = 1;
  Ath11kHwRateCckLp2m = 2;
  Ath11kHwRateCckLp1m = 3;
  Ath11kHwRateCckSp11m = 4;
  Ath11kHwRateCckSp55m = 5;
  Ath11kHwRateCckSp2m = 6;
  Ath11kHwRateOfdm48m = 0;
  Ath11kHwRateOfdm24m = 1;
  Ath11kHwRateOfdm12m = 2;
  Ath11kHwRateOfdm6m = 3;
  Ath11kHwRateOfdm54m = 4;
  Ath11kHwRateOfdm36m = 5;
  Ath11kHwRateOfdm18m = 6;
  Ath11kHwRateOfdm9m = 7;
  Ath11kBusAhb = 0;
  Ath11kBusPci = 1;
  Ath11kBdIeBoardName = 0;
  Ath11kBdIeBoardData = 1;
  Ath11kBdIeRegdbName = 0;
  Ath11kBdIeRegdbData = 1;
  Ath11kBdIeBoard = 0;
  Ath11kBdIeRegdb = 1;
  Ath11kTxMgmtNumPendingMax = $200;
  Ath11kTxMgmtTargetMaxSupportWmi = $40;
  Ath11kPrbRspDropThreshold = $30;
  Ath11kInvalidHwMacId = $FF;
  Ath11kConnectionLossHz = $BB8;
  Ath11kSmbiosBdfExtType = $F8;
  Ath11kSmbiosBdfExtLength = 9;
  Ath11kSmbiosBdfExtMagic = 'BDF_';
  Ath11kScanTimeoutHz = $4E20;
  Ath11kMonTimerInterval = $A;
  Ath11kResetTimeoutHz = $4E20;
  Ath11kResetMaxFailCountFirst = 3;
  Ath11kResetMaxFailCountFinal = 5;
  Ath11kResetFailTimeoutHz = $4E20;
  Ath11kReconfigureTimeoutHz = $2710;
  Ath11kRecoverStartTimeoutHz = $4E20;
  Ath11kHtMcsMax = 7;
  Ath11kVhtMcsMax = 9;
  Ath11kHeMcsMax = $B;
  Ath11kIrqNumMax = $34;
  Ath11kExtIrqNumMax = $10;
  HehandleCapPhyinfoSize = 3;
  HecapPhyinfoSize = 9;
  HecapMacinfoSize = 5;
  HecapTxrxMcsNssSize = 2;
  HecapPpet16Ppet8MaxSize = $19;
  HePpet16Ppet8Size = 8;
  MaxRadios = 3;
  MaxRadios5018 = 1;
  CeCnt5018 = 6;
  TargetCeCnt5018 = 9;
  SvcCeMapLen5018 = $11;
  RxdmaPerPdev5018 = 1;
  Ath11kIpv6UcType = 0;
  Ath11kIpv6AcType = 1;
  Ath11kIpv6MaxCount = $10;
  Ath11kIpv4MaxCount = 2;
  Ath11kNumPwrLevels = 8;
  Ath11kHeMcsNum = $C;
  Ath11kVhtMcsNum = $A;
  Ath11kBwNum = 4;
  Ath11kNssNum = 4;
  Ath11kLegacyNum = $C;
  Ath11kGiNum = 4;
  Ath11kHtMcsNum = $20;
  Ath11kMin5gFreq = $1036;
  Ath11kMin6gFreq = $1725;
  Ath11kMax6gFreq = $1BCB;
  Ath11kNumChans = $66;
  Ath11kMax5gChan = $B1;
  Ath11kDefaultNoiseFloor = -95;
  Ath11kInvalidRssiFull = -1;
  Ath11kInvalidRssiEmpty = -128;
  MaxModuleIdBitmapWords = $10;
  Ath11kFlushTimeout = $1388;
  Ath11kVdevDeleteTimeoutHz = $1388;
  Ipq8074CcFreqHertz = $4E200;
  Ath11kBw20 = 0;
  Ath11kBw40 = 1;
  Ath11kBw80 = 2;
  Ath11kBw160 = 3;
  Ath11kBdfSearchDefault = 0;
  Ath11kBdfSearchBusAndBoard = 1;
  WmeAcBe = 0;
  WmeAcBk = 1;
  WmeAcVi = 2;
  WmeAcVo = 3;
  WmeNumAc = 4;
  Ath11kCryptModeHw = 0;
  Ath11kCryptModeSw = 1;
  Ath11kSkbHw80211Encap = 1;
  Ath11kSkbCipherSet = 2;
  Ath11kHwIpq8074 = 0;
  Ath11kHwQca6390Hw20 = 1;
  Ath11kHwIpq6018Hw10 = 2;
  Ath11kHwQcn9074Hw10 = 3;
  Ath11kHwWcn6855Hw20 = 4;
  Ath11kHwWcn6855Hw21 = 5;
  Ath11kHwWcn6750Hw10 = 6;
  Ath11kHwIpq5018Hw10 = 7;
  Ath11kHwQca2066Hw21 = 8;
  Ath11kHwQca6698aqHw21 = 9;
  Ath11kFirmwareModeNormal = 0;
  Ath11kFirmwareModeFtm = 1;
  Ath11kFirmwareModeColdBoot = 7;
  Ath11kSmbiosCcDisable = 0;
  Ath11kSmbiosCcIso = 1;
  Ath11kSmbiosCcWw = 2;
  WmiHostTpScaleMax = 0;
  WmiHostTpScale50 = 1;
  WmiHostTpScale25 = 2;
  WmiHostTpScale12 = 3;
  WmiHostTpScaleMin = 4;
  WmiHostTpScaleSize = 5;
  Ath11kScanIdle = 0;
  Ath11kScanStarting = 1;
  Ath11kScanRunning = 2;
  Ath11kScanAborting = 3;
  Ath11k11dIdle = 0;
  Ath11k11dPreparing = 1;
  Ath11k11dRunning = 2;
  Ath11kCacRunning = 0;
  Ath11kFlagCoreRegistered = 1;
  Ath11kFlagCrashFlush = 2;
  Ath11kFlagRawMode = 3;
  Ath11kFlagHwCryptoDisabled = 4;
  Ath11kFlagBtcoex = 5;
  Ath11kFlagRecovery = 6;
  Ath11kFlagUnregistering = 7;
  Ath11kFlagRegistered = 8;
  Ath11kFlagQmiFail = 9;
  Ath11kFlagHtcSuspendComplete = $A;
  Ath11kFlagCeIrqEnabled = $B;
  Ath11kFlagExtIrqEnabled = $C;
  Ath11kFlagFixedMemRgn = $D;
  Ath11kFlagDeviceInitDone = $E;
  Ath11kFlagMultiMsiVectors = $F;
  Ath11kFlagFtmSegmented = $10;
  Ath11kFlagMonitorConfEnabled = 0;
  Ath11kFlagMonitorStarted = 1;
  Ath11kFlagMonitorVdevCreated = 2;
  Ath11kPktRxErrFcs = 0;
  Ath11kPktRxErrTkip = 1;
  Ath11kPktRxErrCrypt = 2;
  Ath11kPktRxErrPeerIdxInval = 3;
  Ath11kPktRxErrMax = 4;
  Ath11kAmpduSubfrmNum10 = 0;
  Ath11kAmpduSubfrmNum20 = 1;
  Ath11kAmpduSubfrmNum30 = 2;
  Ath11kAmpduSubfrmNum40 = 3;
  Ath11kAmpduSubfrmNum50 = 4;
  Ath11kAmpduSubfrmNum60 = 5;
  Ath11kAmpduSubfrmNumMore = 6;
  Ath11kAmpduSubfrmNumMax = 7;
  Ath11kAmsduSubfrmNum1 = 0;
  Ath11kAmsduSubfrmNum2 = 1;
  Ath11kAmsduSubfrmNum3 = 2;
  Ath11kAmsduSubfrmNum4 = 3;
  Ath11kAmsduSubfrmNumMore = 4;
  Ath11kAmsduSubfrmNumMax = 5;
  Ath11kCounterTypeBytes = 0;
  Ath11kCounterTypePkts = 1;
  Ath11kCounterTypeMax = 2;
  Ath11kStatsTypeSucc = 0;
  Ath11kStatsTypeFail = 1;
  Ath11kStatsTypeRetry = 2;
  Ath11kStatsTypeAmpdu = 3;
  Ath11kStatsTypeMax = 4;
  Ath11kStateOff = 0;
  Ath11kStateOn = 1;
  Ath11kStateRestarting = 2;
  Ath11kStateRestarted = 3;
  Ath11kStateWedged = 4;
  Ath11kStateFtm = 5;
  Ath11kPmDefault = 0;
  Ath11kPmWow = 1;
  Ath11kRegPhyBitmapNo11ax = $20;
  Ath11kDfsRegUnset = 0;
  Ath11kDfsRegFcc = 1;
  Ath11kDfsRegEtsi = 2;
  Ath11kDfsRegMkk = 3;
  Ath11kDfsRegCn = 4;
  Ath11kDfsRegKr = 5;
  Ath11kDfsRegMkkN = 6;
  Ath11kDfsRegUndef = 7;
  Ath11kKickoutThreshold = $140;
  Ath11kKeepaliveMinIdle = $EA3;
  Ath11kKeepaliveMaxIdle = $F37;
  Ath11kKeepaliveMaxUnresponsive = $F3C;
  WmiHostRcDsFlag = 1;
  WmiHostRcCw40Flag = 2;
  WmiHostRcSgiFlag = 4;
  WmiHostRcHtFlag = 8;
  WmiHostRcRtsctsFlag = $10;
  WmiHostRcTxStbcFlag = $20;
  WmiHostRcRxStbcFlag = $C0;
  WmiHostRcRxStbcFlagS = 6;
  WmiHostRcWepTkipFlag = $100;
  WmiHostRcTsFlag = $200;
  WmiHostRcUapsdFlag = $400;
  WmiHtCapEnabled = 1;
  WmiHtCapHt20Sgi = 2;
  WmiHtCapDynamicSmps = 4;
  WmiHtCapTxStbc = 8;
  WmiHtCapTxStbcMaskShift = 3;
  WmiHtCapRxStbc = $30;
  WmiHtCapRxStbcMaskShift = 4;
  WmiHtCapLdpc = $40;
  WmiHtCapLSigTxopProt = $80;
  WmiHtCapMpduDensity = $700;
  WmiHtCapMpduDensityMaskShift = 8;
  WmiHtCapHt40Sgi = $800;
  WmiHtCapRxLdpc = $1000;
  WmiHtCapTxLdpc = $2000;
  WmiHtCapIbfBfer = $4000;
  WmiHtCapRxStbc1ss = $10;
  WmiHtCapRxStbc2ss = $20;
  WmiHtCapRxStbc3ss = $30;
  WmiHtCapDefaultAll = $87B;
  WmiVhtCapMaxMpduLenMask = 3;
  WmiVhtCapRxLdpc = $10;
  WmiVhtCapSgi80mhz = $20;
  WmiVhtCapSgi160mhz = $40;
  WmiVhtCapTxStbc = $80;
  WmiVhtCapRxStbcMask = $300;
  WmiVhtCapRxStbcMaskShift = 8;
  WmiVhtCapSuBfer = $800;
  WmiVhtCapSuBfee = $1000;
  WmiVhtCapMaxCsAntMask = $E000;
  WmiVhtCapMaxCsAntMaskShift = $D;
  WmiVhtCapMaxSndDimMask = $70000;
  WmiVhtCapMaxSndDimMaskShift = $10;
  WmiVhtCapMuBfer = $80000;
  WmiVhtCapMuBfee = $100000;
  WmiVhtCapMaxAmpduLenExp = $3800000;
  WmiVhtCapMaxAmpduLenExpShit = $17;
  WmiVhtCapRxFixedAnt = $10000000;
  WmiVhtCapTxFixedAnt = $20000000;
  WmiVhtCapMaxMpduLen11454 = 2;
  WmiVhtCapRxStbc1ss = $100;
  WmiVhtCapRxStbc2ss = $200;
  WmiVhtCapRxStbc3ss = $300;
  WmiVhtCapDefaultAll = $338003B2;
  Ieee80211VhtMcsSupport011Mask = $FF0000;
  Ieee80211DisableVhtMcsSupport011 = $1000000;
  WmiMaxSpatialStream = 3;
  Ath11kChanWidthNum = 8;
  Ath11kBwNssMapEnable = $80000000;
  Ath11kPeerRxNss160mhz = 7;
  Ath11kPeerRxNss8080mhz = $38;
  Ath11kObssPdMaxThreshold = -82;
  Ath11kObssPdNonSrgMaxThreshold = -62;
  Ath11kObssPdThresholdInDbm = $20000000;
  Ath11kObssPdSrgEn = $40000000;
  Ath11kObssPdNonSrgEn = $80000000;
  Ath11kScan11dInterval = $927C0;
  Ath11k11dInvalidVdevId = $FFFF;
  Ath11kDbgAhb = 1;
  Ath11kDbgWmi = 2;
  Ath11kDbgHtc = 4;
  Ath11kDbgDpHtt = 8;
  Ath11kDbgMac = $10;
  Ath11kDbgBoot = $20;
  Ath11kDbgQmi = $40;
  Ath11kDbgData = $80;
  Ath11kDbgMgmt = $100;
  Ath11kDbgReg = $200;
  Ath11kDbgTestmode = $400;
  Ath11kDbgHal = $800;
  Ath11kDbgPci = $1000;
  Ath11kDbgDpTx = $2000;
  Ath11kDbgDpRx = $4000;
  Ath11kDbgCe = $8000;
  Ath11kDbgCfr = $10000;
  Ath11kDbgCfrDump = $20000;
  HttTargetVersionTimeoutHz = $BB8;
  Ath11kHostVersionString = 'WIN';
  Ath11kTxRingMask0 = 1;
  Ath11kTxRingMask1 = 2;
  Ath11kTxRingMask2 = 4;
  Ath11kTxRingMask3 = 8;
  Ath11kTxRingMask4 = $10;
  Ath11kRxRingMask0 = 1;
  Ath11kRxRingMask1 = 2;
  Ath11kRxRingMask2 = 4;
  Ath11kRxRingMask3 = 8;
  Ath11kRxErrRingMask0 = 1;
  Ath11kRxWbmRelRingMask0 = 1;
  Ath11kReoStatusRingMask0 = 1;
  Ath11kRxdma2hostRingMask0 = 1;
  Ath11kRxdma2hostRingMask1 = 2;
  Ath11kRxdma2hostRingMask2 = 4;
  Ath11kHost2rxdmaRingMask0 = 1;
  Ath11kHost2rxdmaRingMask1 = 2;
  Ath11kHost2rxdmaRingMask2 = 4;
  Ath11kRxMonStatusRingMask0 = 1;
  Ath11kRxMonStatusRingMask1 = 2;
  Ath11kRxMonStatusRingMask2 = 4;

type
  { struct ath11k_buffer_addr (hal_desc.h), 8 bytes. }
  TAth11kBufferAddr = packed record
    Info0: LongWord;
    Info1: LongWord;
  end;
  PAth11kBufferAddr = ^TAth11kBufferAddr;

  { struct hal_tlv_hdr (hal_desc.h), 4 bytes. }
  THalTlvHdr = packed record
    Tl: LongWord;
  end;
  PHalTlvHdr = ^THalTlvHdr;

  { struct rx_mpdu_desc (hal_desc.h), 8 bytes. }
  TRxMpduDesc = packed record
    Info0: LongWord;
    MetaData: LongWord;
  end;
  PRxMpduDesc = ^TRxMpduDesc;

  { struct rx_msdu_desc (hal_desc.h), 8 bytes. }
  TRxMsduDesc = packed record
    Info0: LongWord;
    Rsvd0: LongWord;
  end;
  PRxMsduDesc = ^TRxMsduDesc;

  { struct hal_reo_dest_ring (hal_desc.h), 64 bytes. }
  THalReoDestRing = packed record
    BufAddrInfo: TAth11kBufferAddr;
    RxMpduInfo: TRxMpduDesc;
    RxMsduInfo: TRxMsduDesc;
    QueueAddrLo: LongWord;
    Info0: LongWord;
    Info1: LongWord;
    Rsvd0: LongWord;
    Rsvd1: LongWord;
    Rsvd2: LongWord;
    Rsvd3: LongWord;
    Rsvd4: LongWord;
    Rsvd5: LongWord;
    Info2: LongWord;
  end;
  PHalReoDestRing = ^THalReoDestRing;

  { struct hal_reo_entrance_ring (hal_desc.h), 32 bytes. }
  THalReoEntranceRing = packed record
    BufAddrInfo: TAth11kBufferAddr;
    RxMpduInfo: TRxMpduDesc;
    QueueAddrLo: LongWord;
    Info0: LongWord;
    Info1: LongWord;
    Info2: LongWord;
  end;
  PHalReoEntranceRing = ^THalReoEntranceRing;

  { struct hal_sw_monitor_ring (hal_desc.h), 32 bytes. }
  THalSwMonitorRing = packed record
    BufAddrInfo: TAth11kBufferAddr;
    RxMpduInfo: TRxMpduDesc;
    StatusBufAddrInfo: TAth11kBufferAddr;
    Info0: LongWord;
    Info1: LongWord;
  end;
  PHalSwMonitorRing = ^THalSwMonitorRing;

  { struct hal_reo_cmd_hdr (hal_desc.h), 4 bytes. }
  THalReoCmdHdr = packed record
    Info0: LongWord;
  end;
  PHalReoCmdHdr = ^THalReoCmdHdr;

  { struct hal_reo_get_queue_stats (hal_desc.h), 36 bytes. }
  THalReoGetQueueStats = packed record
    Cmd: THalReoCmdHdr;
    QueueAddrLo: LongWord;
    Info0: LongWord;
    Rsvd0: array[0..5] of LongWord;
  end;
  PHalReoGetQueueStats = ^THalReoGetQueueStats;

  { struct hal_reo_flush_queue (hal_desc.h), 36 bytes. }
  THalReoFlushQueue = packed record
    Cmd: THalReoCmdHdr;
    DescAddrLo: LongWord;
    Info0: LongWord;
    Rsvd0: array[0..5] of LongWord;
  end;
  PHalReoFlushQueue = ^THalReoFlushQueue;

  { struct hal_reo_flush_cache (hal_desc.h), 36 bytes. }
  THalReoFlushCache = packed record
    Cmd: THalReoCmdHdr;
    CacheAddrLo: LongWord;
    Info0: LongWord;
    Rsvd0: array[0..5] of LongWord;
  end;
  PHalReoFlushCache = ^THalReoFlushCache;

  { struct hal_tcl_data_cmd (hal_desc.h), 28 bytes. }
  THalTclDataCmd = packed record
    BufAddrInfo: TAth11kBufferAddr;
    Info0: LongWord;
    Info1: LongWord;
    Info2: LongWord;
    Info3: LongWord;
    Info4: LongWord;
  end;
  PHalTclDataCmd = ^THalTclDataCmd;

  { struct hal_tcl_gse_cmd (hal_desc.h), 28 bytes. }
  THalTclGseCmd = packed record
    CtrlBufAddrLo: LongWord;
    Info0: LongWord;
    MetaData: array[0..1] of LongWord;
    Rsvd0: array[0..1] of LongWord;
    Info1: LongWord;
  end;
  PHalTclGseCmd = ^THalTclGseCmd;

  { struct hal_tcl_status_ring (hal_desc.h), 32 bytes. }
  THalTclStatusRing = packed record
    Info0: LongWord;
    MsduByteCount: LongWord;
    MsduTimestamp: LongWord;
    MetaData: array[0..1] of LongWord;
    Info1: LongWord;
    Rsvd0: LongWord;
    Info2: LongWord;
  end;
  PHalTclStatusRing = ^THalTclStatusRing;

  { struct hal_ce_srng_src_desc (hal_desc.h), 16 bytes. }
  THalCeSrngSrcDesc = packed record
    BufferAddrLow: LongWord;
    BufferAddrInfo: LongWord;
    MetaInfo: LongWord;
    Flags: LongWord;
  end;
  PHalCeSrngSrcDesc = ^THalCeSrngSrcDesc;

  { struct hal_ce_srng_dest_desc (hal_desc.h), 8 bytes. }
  THalCeSrngDestDesc = packed record
    BufferAddrLow: LongWord;
    BufferAddrInfo: LongWord;
  end;
  PHalCeSrngDestDesc = ^THalCeSrngDestDesc;

  { struct hal_ce_srng_dst_status_desc (hal_desc.h), 16 bytes. }
  THalCeSrngDstStatusDesc = packed record
    Flags: LongWord;
    ToeplitzHash0: LongWord;
    ToeplitzHash1: LongWord;
    MetaInfo: LongWord;
  end;
  PHalCeSrngDstStatusDesc = ^THalCeSrngDstStatusDesc;

  { struct hal_tx_rate_stats (hal_desc.h), 8 bytes. }
  THalTxRateStats = packed record
    Info0: LongWord;
    Tsf: LongWord;
  end;
  PHalTxRateStats = ^THalTxRateStats;

  { struct hal_wbm_link_desc (hal_desc.h), 8 bytes. }
  THalWbmLinkDesc = packed record
    BufAddrInfo: TAth11kBufferAddr;
  end;
  PHalWbmLinkDesc = ^THalWbmLinkDesc;

  { struct hal_wbm_release_ring (hal_desc.h), 32 bytes. }
  THalWbmReleaseRing = packed record
    BufAddrInfo: TAth11kBufferAddr;
    Info0: LongWord;
    Info1: LongWord;
    Info2: LongWord;
    RateStats: THalTxRateStats;
    Info3: LongWord;
  end;
  PHalWbmReleaseRing = ^THalWbmReleaseRing;

  { struct hal_wbm_buffer_ring (hal_desc.h), 8 bytes. }
  THalWbmBufferRing = packed record
    BufAddrInfo: TAth11kBufferAddr;
  end;
  PHalWbmBufferRing = ^THalWbmBufferRing;

  { struct hal_desc_header (hal_desc.h), 4 bytes. }
  THalDescHeader = packed record
    Info0: LongWord;
  end;
  PHalDescHeader = ^THalDescHeader;

  { struct hal_rx_mpdu_link_ptr (hal_desc.h), 8 bytes. }
  THalRxMpduLinkPtr = packed record
    AddrInfo: TAth11kBufferAddr;
  end;
  PHalRxMpduLinkPtr = ^THalRxMpduLinkPtr;

  { struct hal_rx_msdu_details (hal_desc.h), 16 bytes. }
  THalRxMsduDetails = packed record
    BufAddrInfo: TAth11kBufferAddr;
    RxMsduInfo: TRxMsduDesc;
  end;
  PHalRxMsduDetails = ^THalRxMsduDetails;

  { struct hal_rx_msdu_link (hal_desc.h), 128 bytes. }
  THalRxMsduLink = packed record
    DescHdr: THalDescHeader;
    BufAddrInfo: TAth11kBufferAddr;
    Info0: LongWord;
    Pn: array[0..3] of LongWord;
    MsduLink: array[0..5] of THalRxMsduDetails;
  end;
  PHalRxMsduLink = ^THalRxMsduLink;

  { struct hal_rx_reo_queue_ext (hal_desc.h), 128 bytes. }
  THalRxReoQueueExt = packed record
    DescHdr: THalDescHeader;
    Rsvd: LongWord;
    MpduLink: array[0..14] of THalRxMpduLinkPtr;
  end;
  PHalRxReoQueueExt = ^THalRxReoQueueExt;

  { struct hal_rx_reo_queue (hal_desc.h), 128 bytes. }
  THalRxReoQueue = packed record
    DescHdr: THalDescHeader;
    RxQueueNum: LongWord;
    Info0: LongWord;
    Info1: LongWord;
    Pn: array[0..3] of LongWord;
    LastRxEnqueueTimestamp: LongWord;
    LastRxDequeueTimestamp: LongWord;
    NextAgingQueue: array[0..1] of LongWord;
    PrevAgingQueue: array[0..1] of LongWord;
    RxBitmap: array[0..7] of LongWord;
    Info2: LongWord;
    Info3: LongWord;
    Info4: LongWord;
    ProcessedMpdus: LongWord;
    ProcessedMsdus: LongWord;
    ProcessedTotalBytes: LongWord;
    Info5: LongWord;
    Rsvd: array[0..2] of LongWord;
  end;
  PHalRxReoQueue = ^THalRxReoQueue;

  { struct hal_reo_update_rx_queue (hal_desc.h), 36 bytes. }
  THalReoUpdateRxQueue = packed record
    Cmd: THalReoCmdHdr;
    QueueAddrLo: LongWord;
    Info0: LongWord;
    Info1: LongWord;
    Info2: LongWord;
    Pn: array[0..3] of LongWord;
  end;
  PHalReoUpdateRxQueue = ^THalReoUpdateRxQueue;

  { struct hal_reo_unblock_cache (hal_desc.h), 36 bytes. }
  THalReoUnblockCache = packed record
    Cmd: THalReoCmdHdr;
    Info0: LongWord;
    Rsvd: array[0..6] of LongWord;
  end;
  PHalReoUnblockCache = ^THalReoUnblockCache;

  { struct hal_reo_status_hdr (hal_desc.h), 8 bytes. }
  THalReoStatusHdr = packed record
    Info0: LongWord;
    Timestamp: LongWord;
  end;
  PHalReoStatusHdr = ^THalReoStatusHdr;

  { struct hal_reo_get_queue_stats_status (hal_desc.h), 100 bytes. }
  THalReoGetQueueStatsStatus = packed record
    Hdr: THalReoStatusHdr;
    Info0: LongWord;
    Pn: array[0..3] of LongWord;
    LastRxEnqueueTimestamp: LongWord;
    LastRxDequeueTimestamp: LongWord;
    RxBitmap: array[0..7] of LongWord;
    Info1: LongWord;
    Info2: LongWord;
    Info3: LongWord;
    NumMpduFrames: LongWord;
    NumMsduFrames: LongWord;
    TotalBytes: LongWord;
    Info4: LongWord;
    Info5: LongWord;
  end;
  PHalReoGetQueueStatsStatus = ^THalReoGetQueueStatsStatus;

  { struct hal_reo_flush_queue_status (hal_desc.h), 100 bytes. }
  THalReoFlushQueueStatus = packed record
    Hdr: THalReoStatusHdr;
    Info0: LongWord;
    Rsvd0: array[0..20] of LongWord;
    Info1: LongWord;
  end;
  PHalReoFlushQueueStatus = ^THalReoFlushQueueStatus;

  { struct hal_reo_flush_cache_status (hal_desc.h), 100 bytes. }
  THalReoFlushCacheStatus = packed record
    Hdr: THalReoStatusHdr;
    Info0: LongWord;
    Rsvd0: array[0..20] of LongWord;
    Info1: LongWord;
  end;
  PHalReoFlushCacheStatus = ^THalReoFlushCacheStatus;

  { struct hal_reo_unblock_cache_status (hal_desc.h), 100 bytes. }
  THalReoUnblockCacheStatus = packed record
    Hdr: THalReoStatusHdr;
    Info0: LongWord;
    Rsvd0: array[0..20] of LongWord;
    Info1: LongWord;
  end;
  PHalReoUnblockCacheStatus = ^THalReoUnblockCacheStatus;

  { struct hal_reo_flush_timeout_list_status (hal_desc.h), 100 bytes. }
  THalReoFlushTimeoutListStatus = packed record
    Hdr: THalReoStatusHdr;
    Info0: LongWord;
    Info1: LongWord;
    Rsvd0: array[0..19] of LongWord;
    Info2: LongWord;
  end;
  PHalReoFlushTimeoutListStatus = ^THalReoFlushTimeoutListStatus;

  { struct hal_reo_desc_thresh_reached_status (hal_desc.h), 100 bytes. }
  THalReoDescThreshReachedStatus = packed record
    Hdr: THalReoStatusHdr;
    Info0: LongWord;
    Info1: LongWord;
    Info2: LongWord;
    Info3: LongWord;
    Info4: LongWord;
    Rsvd0: array[0..16] of LongWord;
    Info5: LongWord;
  end;
  PHalReoDescThreshReachedStatus = ^THalReoDescThreshReachedStatus;

  { struct hal_srng_config (hal.h), 32 bytes. }
  THalSrngConfig = packed record
    StartRingId: LongInt;
    MaxRings: Word;
    EntrySize: Word;
    RegStart: array[0..1] of LongWord;
    RegSize: array[0..1] of Word;
    LmacRing: Byte;
    Reserved21: array[0..2] of Byte;
    RingDir: LongWord;
    MaxSize: LongWord;
  end;
  PHalSrngConfig = ^THalSrngConfig;

  { struct ath11k_hal_reo_cmd (hal.h), 52 bytes. }
  TAth11kHalReoCmd = packed record
    AddrLo: LongWord;
    Flag: LongWord;
    Upd0: LongWord;
    Upd1: LongWord;
    Upd2: LongWord;
    Pn: array[0..3] of LongWord;
    RxQueueNum: Word;
    MinRel: Word;
    MinFwd: Word;
    AddrHi: Byte;
    AcList: Byte;
    BlockingIdx: Byte;
    Reserved45: array[0..0] of Byte;
    BaWindowSize: Word;
    PnSize: Byte;
    Reserved49: array[0..2] of Byte;
  end;
  PAth11kHalReoCmd = ^TAth11kHalReoCmd;

  { struct hal_reo_status_header (hal.h), 16 bytes. }
  THalReoStatusHeader = packed record
    CmdNum: Word;
    Reserved2: array[0..1] of Byte;
    CmdStatus: LongWord;
    CmdExeTime: Word;
    Reserved10: array[0..1] of Byte;
    Timestamp: LongWord;
  end;
  PHalReoStatusHeader = ^THalReoStatusHeader;

  { struct hal_reo_status_queue_stats (hal.h), 100 bytes. }
  THalReoStatusQueueStats = packed record
    Ssn: Word;
    CurrIdx: Word;
    Pn: array[0..3] of LongWord;
    LastRxQueueTs: LongWord;
    LastRxDequeueTs: LongWord;
    RxBitmap: array[0..7] of LongWord;
    CurrMpduCnt: LongWord;
    CurrMsduCnt: LongWord;
    FwdDueToBarCnt: Word;
    DupCnt: Word;
    FramesInOrderCnt: LongWord;
    NumMpduProcessedCnt: LongWord;
    NumMsduProcessedCnt: LongWord;
    TotalNumProcessedByteCnt: LongWord;
    LateRxMpduCnt: LongWord;
    ReorderHoleCnt: LongWord;
    TimeoutCnt: Byte;
    BarRxCnt: Byte;
    NumWindow2kJumpCnt: Byte;
    Reserved99: array[0..0] of Byte;
  end;
  PHalReoStatusQueueStats = ^THalReoStatusQueueStats;

  { struct hal_reo_status_flush_queue (hal.h), 1 bytes. }
  THalReoStatusFlushQueue = packed record
    ErrDetected: Boolean;
  end;
  PHalReoStatusFlushQueue = ^THalReoStatusFlushQueue;

  { struct hal_reo_status_flush_cache (hal.h), 16 bytes. }
  THalReoStatusFlushCache = packed record
    ErrDetected: Boolean;
    Reserved1: array[0..2] of Byte;
    ErrCode: LongWord;
    CacheControllerFlushStatusHit: Boolean;
    CacheControllerFlushStatusDescType: Byte;
    CacheControllerFlushStatusClientId: Byte;
    CacheControllerFlushStatusErr: Byte;
    CacheControllerFlushStatusCnt: Byte;
    Reserved13: array[0..2] of Byte;
  end;
  PHalReoStatusFlushCache = ^THalReoStatusFlushCache;

  { struct hal_reo_status_unblock_cache (hal.h), 8 bytes. }
  THalReoStatusUnblockCache = packed record
    ErrDetected: Boolean;
    Reserved1: array[0..2] of Byte;
    UnblockType: LongWord;
  end;
  PHalReoStatusUnblockCache = ^THalReoStatusUnblockCache;

  { struct hal_reo_status_flush_timeout_list (hal.h), 6 bytes. }
  THalReoStatusFlushTimeoutList = packed record
    ErrDetected: Boolean;
    ListEmpty: Boolean;
    ReleaseDescCnt: Word;
    FwdBufCnt: Word;
  end;
  PHalReoStatusFlushTimeoutList = ^THalReoStatusFlushTimeoutList;

  { struct hal_reo_status_desc_thresh_reached (hal.h), 20 bytes. }
  THalReoStatusDescThreshReached = packed record
    ThresholdIdx: LongWord;
    LinkDescCounter0: LongWord;
    LinkDescCounter1: LongWord;
    LinkDescCounter2: LongWord;
    LinkDescCounterSum: LongWord;
  end;
  PHalReoStatusDescThreshReached = ^THalReoStatusDescThreshReached;

  { struct hal_reo_status (hal.h), 120 bytes. }
  THalReoStatus = packed record
    UniformHdr: THalReoStatusHeader;
    LoopCnt: Byte;
    Reserved17: array[0..2] of Byte;
    U: array[0..99] of Byte;
  end;
  PHalReoStatus = ^THalReoStatus;

  { struct hal_rx_wbm_rel_info (hal_rx.h), 20 bytes. }
  THalRxWbmRelInfo = packed record
    Cookie: LongWord;
    ErrRelSrc: LongWord;
    PushReason: LongWord;
    ErrCode: LongWord;
    FirstMsdu: Boolean;
    LastMsdu: Boolean;
    Reserved18: array[0..1] of Byte;
  end;
  PHalRxWbmRelInfo = ^THalRxWbmRelInfo;

  { struct hal_rx_mon_status_tlv_hdr (hal_rx.h), 4 bytes. }
  THalRxMonStatusTlvHdr = packed record
    Hdr: LongWord;
  end;
  PHalRxMonStatusTlvHdr = ^THalRxMonStatusTlvHdr;

  { struct hal_rx_user_status (hal_rx.h), 92 bytes. }
  THalRxUserStatus = packed record
    Reserved0: array[0..3] of Byte;
    UlOfdmaUserV0Word0: LongWord;
    UlOfdmaUserV0Word1: LongWord;
    AstIndex: LongWord;
    Tid: LongWord;
    TcpMsduCount: Word;
    UdpMsduCount: Word;
    OtherMsduCount: Word;
    FrameControl: Word;
    FrameControlInfoValid: Byte;
    DataSequenceControlInfoValid: Byte;
    FirstDataSeqCtrl: Word;
    PreambleType: LongWord;
    HtFlags: Word;
    VhtFlags: Word;
    HeFlags: Word;
    RsFlags: Byte;
    Reserved43: array[0..0] of Byte;
    MpduCntFcsOk: LongWord;
    MpduCntFcsErr: LongWord;
    MpduFcsOkBitmap: array[0..7] of LongWord;
    MpduOkByteCount: LongWord;
    MpduErrByteCount: LongWord;
  end;
  PHalRxUserStatus = ^THalRxUserStatus;

  { struct hal_rx_mon_ppdu_info (hal_rx.h), 312 bytes. }
  THalRxMonPpduInfo = packed record
    PpduId: LongWord;
    PpduTs: LongWord;
    NumMpduFcsOk: LongWord;
    NumMpduFcsErr: LongWord;
    PreambleType: LongWord;
    ChanNum: Word;
    TcpMsduCount: Word;
    TcpAckMsduCount: Word;
    UdpMsduCount: Word;
    OtherMsduCount: Word;
    PeerId: Word;
    Rate: Byte;
    Mcs: Byte;
    Nss: Byte;
    Bw: Byte;
    VhtFlagValues1: Byte;
    VhtFlagValues2: Byte;
    VhtFlagValues3: array[0..3] of Byte;
    VhtFlagValues4: Byte;
    VhtFlagValues5: Byte;
    VhtFlagValues6: Word;
    IsStbc: Byte;
    Gi: Byte;
    Ldpc: Byte;
    Beamformed: Byte;
    RssiComb: Byte;
    RssiChainPri20: array[0..7] of Byte;
    Reserved59: array[0..0] of Byte;
    Tid: Word;
    HtFlags: Word;
    VhtFlags: Word;
    HeFlags: Word;
    HeMuFlags: Word;
    Dcm: Byte;
    RuAlloc: Byte;
    ReceptionType: Byte;
    Reserved73: array[0..6] of Byte;
    Tsft: QWord;
    RxDuration: QWord;
    FrameControl: Word;
    Reserved98: array[0..1] of Byte;
    AstIndex: LongWord;
    RsFcsErr: Byte;
    RsFlags: Byte;
    CckFlag: Byte;
    OfdmFlag: Byte;
    UlofdmaFlag: Byte;
    FrameControlInfoValid: Byte;
    HePerUser1: Word;
    HePerUser2: Word;
    HePerUserPosition: Byte;
    HePerUserKnown: Byte;
    HeFlags1: Word;
    HeFlags2: Word;
    HeRu: array[0..3] of Byte;
    HeData1: Word;
    HeData2: Word;
    HeData3: Word;
    HeData4: Word;
    HeData5: Word;
    HeData6: Word;
    PpduLen: LongWord;
    PrevPpduId: LongWord;
    DeviceId: LongWord;
    FirstDataSeqCtrl: Word;
    MonitorDirectUsed: Byte;
    DataSequenceControlInfoValid: Byte;
    LtfSize: Byte;
    RxpcuFilterPass: Byte;
    RssiChain: array[0..63] of Char;
    Reserved218: array[0..1] of Byte;
    Userstats: THalRxUserStatus;
  end;
  PHalRxMonPpduInfo = ^THalRxMonPpduInfo;

  { struct hal_rx_ppdu_start (hal_rx.h), 12 bytes. }
  THalRxPpduStart = packed record
    Info0: LongWord;
    ChanNum: LongWord;
    PpduStartTs: LongWord;
  end;
  PHalRxPpduStart = ^THalRxPpduStart;

  { struct hal_rx_ppdu_end_user_stats (hal_rx.h), 92 bytes. }
  THalRxPpduEndUserStats = packed record
    Rsvd0: array[0..1] of LongWord;
    Info0: LongWord;
    Info1: LongWord;
    Info2: LongWord;
    Info3: LongWord;
    HtCtrl: LongWord;
    Rsvd1: array[0..1] of LongWord;
    Info4: LongWord;
    Info5: LongWord;
    Info6: LongWord;
    Info7: LongWord;
    Rsvd2: array[0..3] of LongWord;
    Info8: LongWord;
    Rsvd3: LongWord;
    Info9: LongWord;
    Rsvd4: array[0..1] of LongWord;
    Info10: LongWord;
  end;
  PHalRxPpduEndUserStats = ^THalRxPpduEndUserStats;

  { struct hal_rx_ppdu_end_user_stats_ext (hal_rx.h), 28 bytes. }
  THalRxPpduEndUserStatsExt = packed record
    Info0: LongWord;
    Info1: LongWord;
    Info2: LongWord;
    Info3: LongWord;
    Info4: LongWord;
    Info5: LongWord;
    Info6: LongWord;
  end;
  PHalRxPpduEndUserStatsExt = ^THalRxPpduEndUserStatsExt;

  { struct hal_rx_ht_sig_info (hal_rx.h), 8 bytes. }
  THalRxHtSigInfo = packed record
    Info0: LongWord;
    Info1: LongWord;
  end;
  PHalRxHtSigInfo = ^THalRxHtSigInfo;

  { struct hal_rx_lsig_b_info (hal_rx.h), 4 bytes. }
  THalRxLsigBInfo = packed record
    Info0: LongWord;
  end;
  PHalRxLsigBInfo = ^THalRxLsigBInfo;

  { struct hal_rx_lsig_a_info (hal_rx.h), 4 bytes. }
  THalRxLsigAInfo = packed record
    Info0: LongWord;
  end;
  PHalRxLsigAInfo = ^THalRxLsigAInfo;

  { struct hal_rx_vht_sig_a_info (hal_rx.h), 8 bytes. }
  THalRxVhtSigAInfo = packed record
    Info0: LongWord;
    Info1: LongWord;
  end;
  PHalRxVhtSigAInfo = ^THalRxVhtSigAInfo;

  { struct hal_rx_he_sig_a_su_info (hal_rx.h), 8 bytes. }
  THalRxHeSigASuInfo = packed record
    Info0: LongWord;
    Info1: LongWord;
  end;
  PHalRxHeSigASuInfo = ^THalRxHeSigASuInfo;

  { struct hal_rx_he_sig_a_mu_dl_info (hal_rx.h), 8 bytes. }
  THalRxHeSigAMuDlInfo = packed record
    Info0: LongWord;
    Info1: LongWord;
  end;
  PHalRxHeSigAMuDlInfo = ^THalRxHeSigAMuDlInfo;

  { struct hal_rx_he_sig_b1_mu_info (hal_rx.h), 4 bytes. }
  THalRxHeSigB1MuInfo = packed record
    Info0: LongWord;
  end;
  PHalRxHeSigB1MuInfo = ^THalRxHeSigB1MuInfo;

  { struct hal_rx_he_sig_b2_mu_info (hal_rx.h), 4 bytes. }
  THalRxHeSigB2MuInfo = packed record
    Info0: LongWord;
  end;
  PHalRxHeSigB2MuInfo = ^THalRxHeSigB2MuInfo;

  { struct hal_rx_he_sig_b2_ofdma_info (hal_rx.h), 4 bytes. }
  THalRxHeSigB2OfdmaInfo = packed record
    Info0: LongWord;
  end;
  PHalRxHeSigB2OfdmaInfo = ^THalRxHeSigB2OfdmaInfo;

  { struct hal_rx_phyrx_chain_rssi (hal_rx.h), 8 bytes. }
  THalRxPhyrxChainRssi = packed record
    Rssi2040: LongWord;
    Rssi80: LongWord;
  end;
  PHalRxPhyrxChainRssi = ^THalRxPhyrxChainRssi;

  { struct hal_rx_phyrx_rssi_legacy_info (hal_rx.h), 144 bytes. }
  THalRxPhyrxRssiLegacyInfo = packed record
    Rsvd: array[0..2] of LongWord;
    PreRssi: array[0..7] of THalRxPhyrxChainRssi;
    Preamble: array[0..7] of THalRxPhyrxChainRssi;
    Info0: LongWord;
  end;
  PHalRxPhyrxRssiLegacyInfo = ^THalRxPhyrxRssiLegacyInfo;

  { struct hal_rx_mpdu_info_ipq8074 (hal_rx.h), 92 bytes. }
  THalRxMpduInfoIpq8074 = packed record
    Rsvd0: LongWord;
    Info0: LongWord;
    Rsvd1: array[0..10] of LongWord;
    Info1: LongWord;
    Rsvd2: array[0..8] of LongWord;
  end;
  PHalRxMpduInfoIpq8074 = ^THalRxMpduInfoIpq8074;

  { struct hal_rx_mpdu_info_qcn9074 (hal_rx.h), 92 bytes. }
  THalRxMpduInfoQcn9074 = packed record
    Rsvd0: array[0..9] of LongWord;
    Info0: LongWord;
    Rsvd1: array[0..1] of LongWord;
    Info1: LongWord;
    Rsvd2: array[0..8] of LongWord;
  end;
  PHalRxMpduInfoQcn9074 = ^THalRxMpduInfoQcn9074;

  { struct hal_rx_mpdu_info_wcn6855 (hal_rx.h), 92 bytes. }
  THalRxMpduInfoWcn6855 = packed record
    Rsvd0: array[0..7] of LongWord;
    Info0: LongWord;
    Rsvd1: array[0..13] of LongWord;
  end;
  PHalRxMpduInfoWcn6855 = ^THalRxMpduInfoWcn6855;

  { struct hal_rx_mpdu_info (hal_rx.h), 92 bytes. }
  THalRxMpduInfo = packed record
    U: array[0..91] of Byte;
  end;
  PHalRxMpduInfo = ^THalRxMpduInfo;

  { struct hal_rx_ppdu_end_duration (hal_rx.h), 56 bytes. }
  THalRxPpduEndDuration = packed record
    Rsvd0: array[0..8] of LongWord;
    Info0: LongWord;
    Rsvd1: array[0..3] of LongWord;
  end;
  PHalRxPpduEndDuration = ^THalRxPpduEndDuration;

  { struct hal_rx_rxpcu_classification_overview (hal_rx.h), 4 bytes. }
  THalRxRxpcuClassificationOverview = packed record
    Rsvd0: LongWord;
  end;
  PHalRxRxpcuClassificationOverview = ^THalRxRxpcuClassificationOverview;

  { struct hal_rx_msdu_desc_info (hal_rx.h), 8 bytes. }
  THalRxMsduDescInfo = packed record
    MsduFlags: LongWord;
    MsduLen: Word;
    Reserved6: array[0..1] of Byte;
  end;
  PHalRxMsduDescInfo = ^THalRxMsduDescInfo;

  { struct hal_rx_msdu_list (hal_rx.h), 80 bytes. }
  THalRxMsduList = packed record
    MsduInfo: array[0..5] of THalRxMsduDescInfo;
    SwCookie: array[0..5] of LongWord;
    Rbm: array[0..5] of Byte;
    Reserved78: array[0..1] of Byte;
  end;
  PHalRxMsduList = ^THalRxMsduList;

  { struct hal_tx_info (hal_tx.h), 56 bytes. }
  THalTxInfo = packed record
    MetaDataFlags: Word;
    RingId: Byte;
    Reserved3: array[0..0] of Byte;
    DescId: LongWord;
    Kind: LongWord;
    EncapType: LongWord;
    Paddr: QWord;
    DataLen: LongWord;
    PktOffset: LongWord;
    EncryptType: LongWord;
    Flags0: LongWord;
    Flags1: LongWord;
    AddrSearchFlags: Word;
    BssAstHash: Word;
    BssAstIdx: Word;
    Tid: Byte;
    SearchType: Byte;
    LmacId: Byte;
    DscpTidTblIdx: Byte;
    EnableMesh: Boolean;
    RbmId: Byte;
  end;
  PHalTxInfo = ^THalTxInfo;

  { struct hal_tx_status (hal_tx.h), 28 bytes. }
  THalTxStatus = packed record
    BufRelSource: LongWord;
    Status: LongWord;
    AckRssi: ShortInt;
    Reserved9: array[0..2] of Byte;
    Flags: LongWord;
    PpduId: LongWord;
    TryCnt: Byte;
    Tid: Byte;
    PeerId: Word;
    RateStats: LongWord;
  end;
  PHalTxStatus = ^THalTxStatus;

  { struct rx_attention (rx_desc.h), 12 bytes. }
  TRxAttention = packed record
    Info0: Word;
    PhyPpduId: Word;
    Info1: LongWord;
    Info2: LongWord;
  end;
  PRxAttention = ^TRxAttention;

  { struct rx_mpdu_start_ipq8074 (rx_desc.h), 96 bytes. }
  TRxMpduStartIpq8074 = packed record
    Info0: Word;
    PhyPpduId: Word;
    AstIndex: Word;
    SwPeerId: Word;
    Info1: LongWord;
    Info2: LongWord;
    Pn: array[0..3] of LongWord;
    PeerMetaData: LongWord;
    Info3: LongWord;
    ReoQueueDescLo: LongWord;
    Info4: LongWord;
    Info5: LongWord;
    Info6: LongWord;
    FrameCtrl: Word;
    Duration: Word;
    Addr1: array[0..5] of Byte;
    Addr2: array[0..5] of Byte;
    Addr3: array[0..5] of Byte;
    SeqCtrl: Word;
    Addr4: array[0..5] of Byte;
    QosCtrl: Word;
    HtCtrl: LongWord;
    Raw: LongWord;
  end;
  PRxMpduStartIpq8074 = ^TRxMpduStartIpq8074;

  { struct rx_mpdu_start_qcn9074 (rx_desc.h), 92 bytes. }
  TRxMpduStartQcn9074 = packed record
    Info7: LongWord;
    ReoQueueDescLo: LongWord;
    Info8: LongWord;
    Pn: array[0..3] of LongWord;
    Info9: LongWord;
    PeerMetaData: LongWord;
    Info10: Word;
    PhyPpduId: Word;
    AstIndex: Word;
    SwPeerId: Word;
    Info11: LongWord;
    Info12: LongWord;
    Info13: LongWord;
    FrameCtrl: Word;
    Duration: Word;
    Addr1: array[0..5] of Byte;
    Addr2: array[0..5] of Byte;
    Addr3: array[0..5] of Byte;
    SeqCtrl: Word;
    Addr4: array[0..5] of Byte;
    QosCtrl: Word;
    HtCtrl: LongWord;
  end;
  PRxMpduStartQcn9074 = ^TRxMpduStartQcn9074;

  { struct rx_mpdu_start_wcn6855 (rx_desc.h), 92 bytes. }
  TRxMpduStartWcn6855 = packed record
    Info3: LongWord;
    ReoQueueDescLo: LongWord;
    Info4: LongWord;
    Pn: array[0..3] of LongWord;
    Info2: LongWord;
    PeerMetaData: LongWord;
    Info0: Word;
    PhyPpduId: Word;
    AstIndex: Word;
    SwPeerId: Word;
    Info1: LongWord;
    Info5: LongWord;
    Info6: LongWord;
    FrameCtrl: Word;
    Duration: Word;
    Addr1: array[0..5] of Byte;
    Addr2: array[0..5] of Byte;
    Addr3: array[0..5] of Byte;
    SeqCtrl: Word;
    Addr4: array[0..5] of Byte;
    QosCtrl: Word;
    HtCtrl: LongWord;
  end;
  PRxMpduStartWcn6855 = ^TRxMpduStartWcn6855;

  { struct rx_msdu_start_ipq8074 (rx_desc.h), 32 bytes. }
  TRxMsduStartIpq8074 = packed record
    Info0: Word;
    PhyPpduId: Word;
    Info1: LongWord;
    Info2: LongWord;
    ToeplitzHash: LongWord;
    FlowIdToeplitz: LongWord;
    Info3: LongWord;
    PpduStartTimestamp: LongWord;
    PhyMetaData: LongWord;
  end;
  PRxMsduStartIpq8074 = ^TRxMsduStartIpq8074;

  { struct rx_msdu_start_qcn9074 (rx_desc.h), 36 bytes. }
  TRxMsduStartQcn9074 = packed record
    Info0: Word;
    PhyPpduId: Word;
    Info1: LongWord;
    Info2: LongWord;
    ToeplitzHash: LongWord;
    FlowIdToeplitz: LongWord;
    Info3: LongWord;
    PpduStartTimestamp: LongWord;
    PhyMetaData: LongWord;
    VlanCtagC1: Word;
    VlanStagC1: Word;
  end;
  PRxMsduStartQcn9074 = ^TRxMsduStartQcn9074;

  { struct rx_msdu_start_wcn6855 (rx_desc.h), 36 bytes. }
  TRxMsduStartWcn6855 = packed record
    Info0: Word;
    PhyPpduId: Word;
    Info1: LongWord;
    Info2: LongWord;
    ToeplitzHash: LongWord;
    FlowIdToeplitz: LongWord;
    Info3: LongWord;
    PpduStartTimestamp: LongWord;
    PhyMetaData: LongWord;
    VlanCtagCi: Word;
    VlanStagCi: Word;
  end;
  PRxMsduStartWcn6855 = ^TRxMsduStartWcn6855;

  { struct rx_msdu_end_ipq8074 (rx_desc.h), 68 bytes. }
  TRxMsduEndIpq8074 = packed record
    Info0: Word;
    PhyPpduId: Word;
    IpHdrCksum: Word;
    TcpUdpCksum: Word;
    Info1: LongWord;
    ExtWapiPn: array[0..1] of LongWord;
    Info2: LongWord;
    Ipv6OptionsCrc: LongWord;
    TcpSeqNum: LongWord;
    TcpAckNum: LongWord;
    Info3: Word;
    WindowSize: Word;
    Info4: LongWord;
    RuleIndication: array[0..1] of LongWord;
    SaIdx: Word;
    DaIdx: Word;
    Info5: LongWord;
    FseMetadata: LongWord;
    CceMetadata: Word;
    SaSwPeerId: Word;
  end;
  PRxMsduEndIpq8074 = ^TRxMsduEndIpq8074;

  { struct rx_msdu_end_wcn6855 (rx_desc.h), 76 bytes. }
  TRxMsduEndWcn6855 = packed record
    Info0: Word;
    PhyPpduId: Word;
    IpHdrCksum: Word;
    ReportedMpduLen: Word;
    Info1: LongWord;
    ExtWapiPn: array[0..1] of LongWord;
    Info4: LongWord;
    Ipv6OptionsCrc: LongWord;
    TcpSeqNum: LongWord;
    TcpAckNum: LongWord;
    Info3: Word;
    WindowSize: Word;
    Info2: LongWord;
    SaIdx: Word;
    DaIdx: Word;
    Info5: LongWord;
    FseMetadata: LongWord;
    CceMetadata: Word;
    SaSwPeerId: Word;
    RuleIndication: array[0..1] of LongWord;
    Info6: LongWord;
    Info7: LongWord;
  end;
  PRxMsduEndWcn6855 = ^TRxMsduEndWcn6855;

  { struct rx_msdu_end_qcn9074 (rx_desc.h), 68 bytes. }
  TRxMsduEndQcn9074 = packed record
    Info0: Word;
    PhyPpduId: Word;
    IpHdrCksum: Word;
    MpduLengthInfo: Word;
    Info1: LongWord;
    RuleIndication: array[0..1] of LongWord;
    Info2: LongWord;
    Ipv6OptionsCrc: LongWord;
    TcpSeqNum: LongWord;
    TcpAckNum: LongWord;
    Info3: Word;
    WindowSize: Word;
    TcpUdpCksum: Word;
    Info4: Word;
    SaIdx: Word;
    DaIdx: Word;
    Info5: LongWord;
    FseMetadata: LongWord;
    CceMetadata: Word;
    SaSwPeerId: Word;
    Info6: LongWord;
    CumL4Cksum: Word;
    CumIpLength: Word;
  end;
  PRxMsduEndQcn9074 = ^TRxMsduEndQcn9074;

  { struct rx_mpdu_end (rx_desc.h), 8 bytes. }
  TRxMpduEnd = packed record
    Info0: Word;
    PhyPpduId: Word;
    Info1: LongWord;
  end;
  PRxMpduEnd = ^TRxMpduEnd;

  { struct hal_rx_desc_ipq8074 (rx_desc.h), 384 bytes. }
  THalRxDescIpq8074 = packed record
    MsduEndTag: LongWord;
    MsduEnd: TRxMsduEndIpq8074;
    RxAttnTag: LongWord;
    Attention: TRxAttention;
    MsduStartTag: LongWord;
    MsduStart: TRxMsduStartIpq8074;
    RxPadding0: array[0..3] of Byte;
    MpduStartTag: LongWord;
    MpduStart: TRxMpduStartIpq8074;
    MpduEndTag: LongWord;
    MpduEnd: TRxMpduEnd;
    RxPadding1: array[0..15] of Byte;
    HdrStatusTag: LongWord;
    PhyPpduId: LongWord;
    HdrStatus: array[0..119] of Byte;
  end;
  PHalRxDescIpq8074 = ^THalRxDescIpq8074;

  { struct hal_rx_desc_qcn9074 (rx_desc.h), 384 bytes. }
  THalRxDescQcn9074 = packed record
    MsduEndTag: LongWord;
    MsduEnd: TRxMsduEndQcn9074;
    RxAttnTag: LongWord;
    Attention: TRxAttention;
    MsduStartTag: LongWord;
    MsduStart: TRxMsduStartQcn9074;
    RxPadding0: array[0..3] of Byte;
    MpduStartTag: LongWord;
    MpduStart: TRxMpduStartQcn9074;
    MpduEndTag: LongWord;
    MpduEnd: TRxMpduEnd;
    RxPadding1: array[0..15] of Byte;
    HdrStatusTag: LongWord;
    PhyPpduId: LongWord;
    HdrStatus: array[0..119] of Byte;
  end;
  PHalRxDescQcn9074 = ^THalRxDescQcn9074;

  { struct hal_rx_desc_wcn6855 (rx_desc.h), 392 bytes. }
  THalRxDescWcn6855 = packed record
    MsduEndTag: LongWord;
    MsduEnd: TRxMsduEndWcn6855;
    RxAttnTag: LongWord;
    Attention: TRxAttention;
    MsduStartTag: LongWord;
    MsduStart: TRxMsduStartWcn6855;
    RxPadding0: array[0..3] of Byte;
    MpduStartTag: LongWord;
    MpduStart: TRxMpduStartWcn6855;
    MpduEndTag: LongWord;
    MpduEnd: TRxMpduEnd;
    RxPadding1: array[0..15] of Byte;
    HdrStatusTag: LongWord;
    PhyPpduId: LongWord;
    HdrStatus: array[0..119] of Byte;
  end;
  PHalRxDescWcn6855 = ^THalRxDescWcn6855;

  { struct hal_rx_desc (rx_desc.h), 392 bytes. }
  THalRxDesc = packed record
    U: array[0..391] of Byte;
  end;
  PHalRxDesc = ^THalRxDesc;

  { struct service_to_pipe (ce.h), 12 bytes. }
  TServiceToPipe = packed record
    ServiceId: LongWord;
    Pipedir: LongWord;
    Pipenum: LongWord;
  end;
  PServiceToPipe = ^TServiceToPipe;

  { struct ce_pipe_config (ce.h), 24 bytes. }
  TCePipeConfig = packed record
    Pipenum: LongWord;
    Pipedir: LongWord;
    Nentries: LongWord;
    NbytesMax: LongWord;
    Flags: LongWord;
    Reserved: LongWord;
  end;
  PCePipeConfig = ^TCePipeConfig;

  { struct ce_ie_addr (ce.h), 12 bytes. }
  TCeIeAddr = packed record
    Ie1RegAddr: LongWord;
    Ie2RegAddr: LongWord;
    Ie3RegAddr: LongWord;
  end;
  PCeIeAddr = ^TCeIeAddr;

  { struct ce_remap (ce.h), 8 bytes. }
  TCeRemap = packed record
    Base: LongWord;
    Size: LongWord;
  end;
  PCeRemap = ^TCeRemap;

  { struct ath11k_htc_hdr (htc.h), 8 bytes. }
  TAth11kHtcHdr = packed record
    HtcInfo: LongWord;
    CtrlInfo: LongWord;
  end;
  PAth11kHtcHdr = ^TAth11kHtcHdr;

  { struct ath11k_htc_ready (htc.h), 8 bytes. }
  TAth11kHtcReady = packed record
    IdCreditCount: LongWord;
    SizeEp: LongWord;
  end;
  PAth11kHtcReady = ^TAth11kHtcReady;

  { struct ath11k_htc_ready_extended (htc.h), 12 bytes. }
  TAth11kHtcReadyExtended = packed record
    Base: TAth11kHtcReady;
    VerBundle: LongWord;
  end;
  PAth11kHtcReadyExtended = ^TAth11kHtcReadyExtended;

  { struct ath11k_htc_conn_svc (htc.h), 8 bytes. }
  TAth11kHtcConnSvc = packed record
    MsgSvcId: LongWord;
    FlagsLen: LongWord;
  end;
  PAth11kHtcConnSvc = ^TAth11kHtcConnSvc;

  { struct ath11k_htc_conn_svc_resp (htc.h), 12 bytes. }
  TAth11kHtcConnSvcResp = packed record
    MsgSvcId: LongWord;
    FlagsLen: LongWord;
    SvcMetaPad: LongWord;
  end;
  PAth11kHtcConnSvcResp = ^TAth11kHtcConnSvcResp;

  { struct ath11k_htc_setup_complete_extended (htc.h), 12 bytes. }
  TAth11kHtcSetupCompleteExtended = packed record
    MsgId: LongWord;
    Flags: LongWord;
    MaxMsgsPerBundledRecv: LongWord;
  end;
  PAth11kHtcSetupCompleteExtended = ^TAth11kHtcSetupCompleteExtended;

  { struct ath11k_htc_msg (htc.h), 8 bytes. }
  TAth11kHtcMsg = packed record
    MsgSvcId: LongWord;
    FlagsLen: LongWord;
  end;
  PAth11kHtcMsg = ^TAth11kHtcMsg;

  { struct ath11k_htc_record_hdr (htc.h), 4 bytes. }
  TAth11kHtcRecordHdr = packed record
    Id: Byte;
    Len: Byte;
    Pad0: Byte;
    Pad1: Byte;
  end;
  PAth11kHtcRecordHdr = ^TAth11kHtcRecordHdr;

  { struct ath11k_htc_credit_report (htc.h), 4 bytes. }
  TAth11kHtcCreditReport = packed record
    Eid: Byte;
    Credits: Byte;
    Pad0: Byte;
    Pad1: Byte;
  end;
  PAth11kHtcCreditReport = ^TAth11kHtcCreditReport;

  { struct ath11k_htc_record (htc.h), 4 bytes. }
  TAth11kHtcRecord = packed record
    Hdr: TAth11kHtcRecordHdr;
  end;
  PAth11kHtcRecord = ^TAth11kHtcRecord;

  { struct ath11k_htc_svc_conn_req (htc.h), 40 bytes. }
  TAth11kHtcSvcConnReq = packed record
    ServiceId: Word;
    Reserved2: array[0..5] of Byte;
    EpOps: array[0..23] of Byte;
    MaxSendQueueDepth: LongInt;
    Reserved36: array[0..3] of Byte;
  end;
  PAth11kHtcSvcConnReq = ^TAth11kHtcSvcConnReq;

  { struct ath11k_htc_svc_conn_resp (htc.h), 16 bytes. }
  TAth11kHtcSvcConnResp = packed record
    BufferLen: Byte;
    ActualLen: Byte;
    Reserved2: array[0..1] of Byte;
    Eid: LongWord;
    MaxMsgLen: LongWord;
    ConnectRespCode: Byte;
    Reserved13: array[0..2] of Byte;
  end;
  PAth11kHtcSvcConnResp = ^TAth11kHtcSvcConnResp;

  { struct ath11k_htc_svc_tx_credits (htc.h), 4 bytes. }
  TAth11kHtcSvcTxCredits = packed record
    ServiceId: Word;
    CreditAllocation: Byte;
    Reserved3: array[0..0] of Byte;
  end;
  PAth11kHtcSvcTxCredits = ^TAth11kHtcSvcTxCredits;

  { struct ath11k_pdev_mon_stats (dp.h), 56 bytes. }
  TAth11kPdevMonStats = packed record
    StatusPpduState: LongWord;
    StatusPpduStart: LongWord;
    StatusPpduEnd: LongWord;
    StatusPpduCompl: LongWord;
    StatusPpduStartMis: LongWord;
    StatusPpduEndMis: LongWord;
    StatusPpduDone: LongWord;
    DestPpduDone: LongWord;
    DestMpduDone: LongWord;
    DestMpduDrop: LongWord;
    DupMonLinkdescCnt: LongWord;
    DupMonBufCnt: LongWord;
    DestMonStuck: LongWord;
    DestMonNotReaped: LongWord;
  end;
  PAth11kPdevMonStats = ^TAth11kPdevMonStats;

  { struct htt_tx_wbm_completion (dp.h), 16 bytes. }
  THttTxWbmCompletion = packed record
    Info0: LongWord;
    Info1: LongWord;
    Info2: LongWord;
    Info3: LongWord;
  end;
  PHttTxWbmCompletion = ^THttTxWbmCompletion;

  { struct htt_ver_req_cmd (dp.h), 4 bytes. }
  THttVerReqCmd = packed record
    VerRegInfo: LongWord;
  end;
  PHttVerReqCmd = ^THttVerReqCmd;

  { struct htt_srng_setup_cmd (dp.h), 52 bytes. }
  THttSrngSetupCmd = packed record
    Info0: LongWord;
    RingBaseAddrLo: LongWord;
    RingBaseAddrHi: LongWord;
    Info1: LongWord;
    RingHeadOff32RemoteAddrLo: LongWord;
    RingHeadOff32RemoteAddrHi: LongWord;
    RingTailOff32RemoteAddrLo: LongWord;
    RingTailOff32RemoteAddrHi: LongWord;
    RingMsiAddrLo: LongWord;
    RingMsiAddrHi: LongWord;
    MsiData: LongWord;
    IntrInfo: LongWord;
    Info2: LongWord;
  end;
  PHttSrngSetupCmd = ^THttSrngSetupCmd;

  { struct htt_ppdu_stats_cfg_cmd (dp.h), 4 bytes. }
  THttPpduStatsCfgCmd = packed record
    Msg: LongWord;
  end;
  PHttPpduStatsCfgCmd = ^THttPpduStatsCfgCmd;

  { struct htt_rx_ring_selection_cfg_cmd (dp.h), 28 bytes. }
  THttRxRingSelectionCfgCmd = packed record
    Info0: LongWord;
    Info1: LongWord;
    PktTypeEnFlags0: LongWord;
    PktTypeEnFlags1: LongWord;
    PktTypeEnFlags2: LongWord;
    PktTypeEnFlags3: LongWord;
    RxFilterTlv: LongWord;
  end;
  PHttRxRingSelectionCfgCmd = ^THttRxRingSelectionCfgCmd;

  { struct htt_rx_ring_tlv_filter (dp.h), 20 bytes. }
  THttRxRingTlvFilter = packed record
    RxFilter: LongWord;
    PktFilterFlags0: LongWord;
    PktFilterFlags1: LongWord;
    PktFilterFlags2: LongWord;
    PktFilterFlags3: LongWord;
  end;
  PHttRxRingTlvFilter = ^THttRxRingTlvFilter;

  { struct htt_rx_full_monitor_mode_cfg_cmd (dp.h), 8 bytes. }
  THttRxFullMonitorModeCfgCmd = packed record
    Info0: LongWord;
    Cfg: LongWord;
  end;
  PHttRxFullMonitorModeCfgCmd = ^THttRxFullMonitorModeCfgCmd;

  { struct htt_t2h_version_conf_msg (dp.h), 4 bytes. }
  THttT2hVersionConfMsg = packed record
    Version: LongWord;
  end;
  PHttT2hVersionConfMsg = ^THttT2hVersionConfMsg;

  { struct htt_t2h_peer_map_event (dp.h), 16 bytes. }
  THttT2hPeerMapEvent = packed record
    Info: LongWord;
    MacAddrL32: LongWord;
    Info1: LongWord;
    Info2: LongWord;
  end;
  PHttT2hPeerMapEvent = ^THttT2hPeerMapEvent;

  { struct htt_t2h_peer_unmap_event (dp.h), 12 bytes. }
  THttT2hPeerUnmapEvent = packed record
    Info: LongWord;
    MacAddrL32: LongWord;
    Info1: LongWord;
  end;
  PHttT2hPeerUnmapEvent = ^THttT2hPeerUnmapEvent;

  { struct htt_resp_msg (dp.h), 16 bytes. }
  THttRespMsg = packed record
    VersionMsg: THttT2hVersionConfMsg;
    Reserved4: array[0..11] of Byte;
  end;
  PHttRespMsg = ^THttRespMsg;

  { struct ath11k_htt_ppdu_stats_msg (dp.h), 16 bytes. }
  TAth11kHttPpduStatsMsg = packed record
    Info: LongWord;
    PpduId: LongWord;
    Timestamp: LongWord;
    Rsvd: LongWord;
  end;
  PAth11kHttPpduStatsMsg = ^TAth11kHttPpduStatsMsg;

  { struct htt_tlv (dp.h), 4 bytes. }
  THttTlv = packed record
    Header: LongWord;
  end;
  PHttTlv = ^THttTlv;

  { struct htt_ppdu_stats_common (dp.h), 36 bytes. }
  THttPpduStatsCommon = packed record
    PpduId: LongWord;
    SchedCmdid: Word;
    RingId: Byte;
    NumUsers: Byte;
    Flags: LongWord;
    ChainMask: LongWord;
    FesDurationUs: LongWord;
    PpduSchEvalStartTstmpUs: LongWord;
    PpduSchEndTstmpUs: LongWord;
    PpduStartTstmpUs: LongWord;
    PhyMode: Word;
    BwMhz: Word;
  end;
  PHttPpduStatsCommon = ^THttPpduStatsCommon;

  { struct htt_ppdu_stats_user_rate (dp.h), 28 bytes. }
  THttPpduStatsUserRate = packed record
    TidNum: Byte;
    Reserved0: Byte;
    SwPeerId: Word;
    Info0: LongWord;
    RuEnd: Word;
    RuStart: Word;
    RespRuEnd: Word;
    RespRuStart: Word;
    Info1: LongWord;
    RateFlags: LongWord;
    RespRateFlags: LongWord;
  end;
  PHttPpduStatsUserRate = ^THttPpduStatsUserRate;

  { struct htt_ppdu_stats_usr_cmpltn_cmn (dp.h), 16 bytes. }
  THttPpduStatsUsrCmpltnCmn = packed record
    Status: Byte;
    TidNum: Byte;
    SwPeerId: Word;
    AckRssi: LongWord;
    MpduTried: Word;
    MpduSuccess: Word;
    Flags: LongWord;
  end;
  PHttPpduStatsUsrCmpltnCmn = ^THttPpduStatsUsrCmpltnCmn;

  { struct htt_ppdu_stats_usr_cmpltn_ack_ba_status (dp.h), 20 bytes. }
  THttPpduStatsUsrCmpltnAckBaStatus = packed record
    PpduId: LongWord;
    SwPeerId: Word;
    Reserved0: Word;
    Info: LongWord;
    CurrentSeq: Word;
    StartSeq: Word;
    SuccessBytes: LongWord;
  end;
  PHttPpduStatsUsrCmpltnAckBaStatus = ^THttPpduStatsUsrCmpltnAckBaStatus;

  { struct htt_ppdu_user_stats (dp.h), 76 bytes. }
  THttPpduUserStats = packed record
    PeerId: Word;
    Reserved2: array[0..1] of Byte;
    TlvFlags: LongWord;
    IsValidPeerId: Boolean;
    Rate: THttPpduStatsUserRate;
    CmpltnCmn: THttPpduStatsUsrCmpltnCmn;
    AckBa: THttPpduStatsUsrCmpltnAckBaStatus;
    Reserved73: array[0..2] of Byte;
  end;
  PHttPpduUserStats = ^THttPpduUserStats;

  { struct htt_ppdu_stats (dp.h), 644 bytes. }
  THttPpduStats = packed record
    Common: THttPpduStatsCommon;
    UserStats: array[0..7] of THttPpduUserStats;
  end;
  PHttPpduStats = ^THttPpduStats;

  { struct htt_pktlog_msg (dp.h), 4 bytes. }
  THttPktlogMsg = packed record
    Hdr: LongWord;
  end;
  PHttPktlogMsg = ^THttPktlogMsg;

  { struct htt_ext_stats_cfg_hdr (dp.h), 4 bytes. }
  THttExtStatsCfgHdr = packed record
    MsgType: Byte;
    PdevMask: Byte;
    StatsType: Byte;
    Reserved: Byte;
  end;
  PHttExtStatsCfgHdr = ^THttExtStatsCfgHdr;

  { struct htt_ext_stats_cfg_cmd (dp.h), 32 bytes. }
  THttExtStatsCfgCmd = packed record
    Hdr: THttExtStatsCfgHdr;
    CfgParam0: LongWord;
    CfgParam1: LongWord;
    CfgParam2: LongWord;
    CfgParam3: LongWord;
    Reserved: LongWord;
    CookieLsb: LongWord;
    CookieMsb: LongWord;
  end;
  PHttExtStatsCfgCmd = ^THttExtStatsCfgCmd;

  { struct htt_ext_stats_cfg_params (dp.h), 16 bytes. }
  THttExtStatsCfgParams = packed record
    Cfg0: LongWord;
    Cfg1: LongWord;
    Cfg2: LongWord;
    Cfg3: LongWord;
  end;
  PHttExtStatsCfgParams = ^THttExtStatsCfgParams;

  { struct ath11k_htt_extd_stats_msg (dp.h), 16 bytes. }
  TAth11kHttExtdStatsMsg = packed record
    Info0: LongWord;
    Cookie: QWord;
    Info1: LongWord;
  end;
  PAth11kHttExtdStatsMsg = ^TAth11kHttExtdStatsMsg;

  { struct htt_mac_addr (dp.h), 8 bytes. }
  THttMacAddr = packed record
    MacAddrL32: LongWord;
    MacAddrH16: LongWord;
  end;
  PHttMacAddr = ^THttMacAddr;

  { struct ath11k_dp_htt_wbm_tx_status (dp_tx.h), 8 bytes. }
  TAth11kDpHttWbmTxStatus = packed record
    MsduId: LongWord;
    Acked: Boolean;
    AckRssi: ShortInt;
    PeerId: Word;
  end;
  PAth11kDpHttWbmTxStatus = ^TAth11kDpHttWbmTxStatus;

  { struct ath11k_dp_amsdu_subframe_hdr (dp_rx.h), 14 bytes. }
  TAth11kDpAmsduSubframeHdr = packed record
    Dst: array[0..5] of Byte;
    Src: array[0..5] of Byte;
    Len: Word;
  end;
  PAth11kDpAmsduSubframeHdr = ^TAth11kDpAmsduSubframeHdr;

  { struct ath11k_dp_rfc1042_hdr (dp_rx.h), 8 bytes. }
  TAth11kDpRfc1042Hdr = packed record
    LlcDsap: Byte;
    LlcSsap: Byte;
    LlcCtrl: Byte;
    SnapOui: array[0..2] of Byte;
    SnapType: Word;
  end;
  PAth11kDpRfc1042Hdr = ^TAth11kDpRfc1042Hdr;

  { struct ath11k_hw_ring_mask (hw.h), 88 bytes. }
  TAth11kHwRingMask = packed record
    Tx: array[0..10] of Byte;
    RxMonStatus: array[0..10] of Byte;
    Rx: array[0..10] of Byte;
    RxErr: array[0..10] of Byte;
    RxWbmRel: array[0..10] of Byte;
    ReoStatus: array[0..10] of Byte;
    Rxdma2host: array[0..10] of Byte;
    Host2rxdma: array[0..10] of Byte;
  end;
  PAth11kHwRingMask = ^TAth11kHwRingMask;

  { struct ath11k_hw_tcl2wbm_rbm_map (hw.h), 3 bytes. }
  TAth11kHwTcl2wbmRbmMap = packed record
    TclRingNum: Byte;
    WbmRingNum: Byte;
    RbmId: Byte;
  end;
  PAth11kHwTcl2wbmRbmMap = ^TAth11kHwTcl2wbmRbmMap;

  { struct ath11k_fw_ie (hw.h), 8 bytes. }
  TAth11kFwIe = packed record
    Id: LongWord;
    Len: LongWord;
  end;
  PAth11kFwIe = ^TAth11kFwIe;

  { struct ath11k_hw_regs (hw.h), 212 bytes. }
  TAth11kHwRegs = packed record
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
  PAth11kHwRegs = ^TAth11kHwRegs;

  { struct ath11k_smbios_bdf (core.h), 9 bytes. }
  TAth11kSmbiosBdf = packed record
    Hdr: array[0..3] of Byte;
    FeaturesDisabled: Byte;
    CountryCodeFlag: Byte;
    CcCode: Word;
    BdfEnabled: Byte;
  end;
  PAth11kSmbiosBdf = ^TAth11kSmbiosBdf;


  { struct ce_pipe_config (hw.c's target tables). }
  TAth11kTargetPipe = record
    PipeNumber, Direction, Entries, MaximumBytes, Flags, Reserved: LongWord;
  end;
  { struct service_to_pipe. }
  TAth11kServicePipe = record
    ServiceId, Direction, PipeNumber: LongWord;
  end;
  { struct ce_attr (ce.c's host tables); the callbacks by Ath11kCopyEngineHandler*. }
  TAth11kCopyEngineAttributes = record
    Flags, SourceEntries, SourceMaximumBytes, DestinationEntries: LongWord;
    ReceiveHandler, SendHandler: LongWord;
  end;
  { struct hal_srng_config as ath11k_hal_srng_create_config makes it. }
  TAth11kSrngConfiguration = record
    StartRingId: LongInt;
    MaximumRings, EntrySize: LongWord;
    RegisterStart: array[0..1] of LongWord;
    RegisterSize: array[0..1] of LongWord;
    LmacRing: Boolean;
    RingDirection, MaximumSize: LongWord;
  end;
  { struct ath11k_hw_tcl2wbm_rbm_map. }
  TAth11kTclToWbmMap = record
    TclRing, WbmRing, ReturnBufferManager: LongWord;
  end;
  { struct ath11k_hw_hal_params. }
  TAth11kHalParameters = record
    ReceiveBufferManager: LongWord;
    MapTable: LongInt;
    TransmitRingCount: LongWord;
  end;
  { The tables an ath11k_hw_params entry names (indexes into the arrays below), with the fields
    QualcommWireless.HardwareTables leaves out. }
  PAth11kTargetPipe = ^TAth11kTargetPipe;
  PAth11kServicePipe = ^TAth11kServicePipe;
  PAth11kCopyEngineAttributes = ^TAth11kCopyEngineAttributes;
  PAth11kTclToWbmMap = ^TAth11kTclToWbmMap;
  TAth11kParameterTables = record
    HostCopyEngineTable: LongInt;
    TargetCopyEngineTable: LongInt;
    ServiceMapTable: LongInt;
    RingMaskTable: LongInt;
    HalParametersTable: LongInt;
    Operations: LongInt;
    HalDescriptorSize: LongWord;
    TransmitRingSize: LongWord;
    FullMonitorMode: Boolean;
    DirectBufferDebugSupport: Boolean;
    ChannelFrequencyResponseSupport: Boolean;
    InterfaceModes: LongWord;
  end;

const
  Ath11kCopyEngineHandlerHtcTxCompletionHandler = 1;
  Ath11kCopyEngineHandlerHtcRxCompletionHandler = 2;
  Ath11kCopyEngineHandlerDpHttHtcT2hMsgHandler = 3;
  Ath11kOperationsIpq5018 = 0;
  Ath11kOperationsIpq6018 = 1;
  Ath11kOperationsIpq8074 = 2;
  Ath11kOperationsQca6390 = 3;
  Ath11kOperationsQcn9074 = 4;
  Ath11kOperationsWcn6750 = 5;
  Ath11kOperationsWcn6855 = 6;
  Ath11kHardwareOperationInitWmiConfigIpq8074 = 0;
  Ath11kHardwareOperationInitWmiConfigQca6390 = 1;
  { hw_ops->wmi_init_config of each operations entry. }
  Ath11kOperationsWmiInitConfig: array[0..6] of Byte = (0, 0, 0, 1, 0, 1, 1);
  { ath11k_target_ce_config_wlan_ipq8074 }
  Ath11kTargetCeConfigWlanIpq8074: array[0..10] of TAth11kTargetPipe = (
    (PipeNumber: 0; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 1; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 2; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 3; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 4; Direction: 2; Entries: 256; MaximumBytes: 256; Flags: $8; Reserved: 0),
    (PipeNumber: 5; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 6; Direction: 3; Entries: 32; MaximumBytes: 65535; Flags: $0; Reserved: 0),
    (PipeNumber: 7; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 8; Direction: 3; Entries: 32; MaximumBytes: 65535; Flags: $0; Reserved: 0),
    (PipeNumber: 9; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 10; Direction: 4; Entries: 0; MaximumBytes: 0; Flags: $0; Reserved: 0));
  { ath11k_target_ce_config_wlan_qca6390 }
  Ath11kTargetCeConfigWlanQca6390: array[0..8] of TAth11kTargetPipe = (
    (PipeNumber: 0; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 1; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 2; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 3; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 4; Direction: 2; Entries: 256; MaximumBytes: 256; Flags: $8; Reserved: 0),
    (PipeNumber: 5; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 6; Direction: 3; Entries: 32; MaximumBytes: 16384; Flags: $0; Reserved: 0),
    (PipeNumber: 7; Direction: 4; Entries: 0; MaximumBytes: 0; Flags: $8; Reserved: 0),
    (PipeNumber: 8; Direction: 3; Entries: 32; MaximumBytes: 16384; Flags: $0; Reserved: 0));
  { ath11k_target_ce_config_wlan_qcn9074 }
  Ath11kTargetCeConfigWlanQcn9074: array[0..8] of TAth11kTargetPipe = (
    (PipeNumber: 0; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 1; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 2; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 3; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 4; Direction: 2; Entries: 256; MaximumBytes: 256; Flags: $8; Reserved: 0),
    (PipeNumber: 5; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 6; Direction: 3; Entries: 32; MaximumBytes: 16384; Flags: $0; Reserved: 0),
    (PipeNumber: 7; Direction: 4; Entries: 0; MaximumBytes: 0; Flags: $8; Reserved: 0),
    (PipeNumber: 8; Direction: 3; Entries: 32; MaximumBytes: 16384; Flags: $0; Reserved: 0));
  { ath11k_target_ce_config_wlan_ipq5018 }
  Ath11kTargetCeConfigWlanIpq5018: array[0..8] of TAth11kTargetPipe = (
    (PipeNumber: 0; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 1; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 2; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 3; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 4; Direction: 2; Entries: 256; MaximumBytes: 256; Flags: $8; Reserved: 0),
    (PipeNumber: 5; Direction: 1; Entries: 32; MaximumBytes: 2048; Flags: $0; Reserved: 0),
    (PipeNumber: 6; Direction: 3; Entries: 32; MaximumBytes: 16384; Flags: $0; Reserved: 0),
    (PipeNumber: 7; Direction: 2; Entries: 32; MaximumBytes: 2048; Flags: $2000; Reserved: 0),
    (PipeNumber: 8; Direction: 3; Entries: 32; MaximumBytes: 16384; Flags: $0; Reserved: 0));
  { ath11k_target_service_to_ce_map_wlan_ipq8074 }
  Ath11kTargetServiceToCeMapWlanIpq8074: array[0..21] of TAth11kServicePipe = (
    (ServiceId: $104; Direction: 2; PipeNumber: 3),
    (ServiceId: $104; Direction: 1; PipeNumber: 2),
    (ServiceId: $102; Direction: 2; PipeNumber: 3),
    (ServiceId: $102; Direction: 1; PipeNumber: 2),
    (ServiceId: $101; Direction: 2; PipeNumber: 3),
    (ServiceId: $101; Direction: 1; PipeNumber: 2),
    (ServiceId: $103; Direction: 2; PipeNumber: 3),
    (ServiceId: $103; Direction: 1; PipeNumber: 2),
    (ServiceId: $100; Direction: 2; PipeNumber: 3),
    (ServiceId: $100; Direction: 1; PipeNumber: 2),
    (ServiceId: $105; Direction: 2; PipeNumber: 7),
    (ServiceId: $105; Direction: 1; PipeNumber: 2),
    (ServiceId: $106; Direction: 2; PipeNumber: 9),
    (ServiceId: $106; Direction: 1; PipeNumber: 2),
    (ServiceId: $1; Direction: 2; PipeNumber: 0),
    (ServiceId: $1; Direction: 1; PipeNumber: 1),
    (ServiceId: $FE00; Direction: 2; PipeNumber: 0),
    (ServiceId: $FE00; Direction: 1; PipeNumber: 1),
    (ServiceId: $300; Direction: 2; PipeNumber: 4),
    (ServiceId: $300; Direction: 1; PipeNumber: 1),
    (ServiceId: $600; Direction: 1; PipeNumber: 5),
    (ServiceId: $0; Direction: 0; PipeNumber: 0));
  { ath11k_target_service_to_ce_map_wlan_ipq6018 }
  Ath11kTargetServiceToCeMapWlanIpq6018: array[0..19] of TAth11kServicePipe = (
    (ServiceId: $104; Direction: 2; PipeNumber: 3),
    (ServiceId: $104; Direction: 1; PipeNumber: 2),
    (ServiceId: $102; Direction: 2; PipeNumber: 3),
    (ServiceId: $102; Direction: 1; PipeNumber: 2),
    (ServiceId: $101; Direction: 2; PipeNumber: 3),
    (ServiceId: $101; Direction: 1; PipeNumber: 2),
    (ServiceId: $103; Direction: 2; PipeNumber: 3),
    (ServiceId: $103; Direction: 1; PipeNumber: 2),
    (ServiceId: $100; Direction: 2; PipeNumber: 3),
    (ServiceId: $100; Direction: 1; PipeNumber: 2),
    (ServiceId: $105; Direction: 2; PipeNumber: 7),
    (ServiceId: $105; Direction: 1; PipeNumber: 2),
    (ServiceId: $1; Direction: 2; PipeNumber: 0),
    (ServiceId: $1; Direction: 1; PipeNumber: 1),
    (ServiceId: $FE00; Direction: 2; PipeNumber: 0),
    (ServiceId: $FE00; Direction: 1; PipeNumber: 1),
    (ServiceId: $300; Direction: 2; PipeNumber: 4),
    (ServiceId: $300; Direction: 1; PipeNumber: 1),
    (ServiceId: $600; Direction: 1; PipeNumber: 5),
    (ServiceId: $0; Direction: 0; PipeNumber: 0));
  { ath11k_target_service_to_ce_map_wlan_qca6390 }
  Ath11kTargetServiceToCeMapWlanQca6390: array[0..14] of TAth11kServicePipe = (
    (ServiceId: $104; Direction: 2; PipeNumber: 3),
    (ServiceId: $104; Direction: 1; PipeNumber: 2),
    (ServiceId: $102; Direction: 2; PipeNumber: 3),
    (ServiceId: $102; Direction: 1; PipeNumber: 2),
    (ServiceId: $101; Direction: 2; PipeNumber: 3),
    (ServiceId: $101; Direction: 1; PipeNumber: 2),
    (ServiceId: $103; Direction: 2; PipeNumber: 3),
    (ServiceId: $103; Direction: 1; PipeNumber: 2),
    (ServiceId: $100; Direction: 2; PipeNumber: 3),
    (ServiceId: $100; Direction: 1; PipeNumber: 2),
    (ServiceId: $1; Direction: 2; PipeNumber: 0),
    (ServiceId: $1; Direction: 1; PipeNumber: 2),
    (ServiceId: $300; Direction: 2; PipeNumber: 4),
    (ServiceId: $300; Direction: 1; PipeNumber: 1),
    (ServiceId: $0; Direction: 0; PipeNumber: 0));
  { ath11k_target_service_to_ce_map_wlan_qcn9074 }
  Ath11kTargetServiceToCeMapWlanQcn9074: array[0..17] of TAth11kServicePipe = (
    (ServiceId: $104; Direction: 2; PipeNumber: 3),
    (ServiceId: $104; Direction: 1; PipeNumber: 2),
    (ServiceId: $102; Direction: 2; PipeNumber: 3),
    (ServiceId: $102; Direction: 1; PipeNumber: 2),
    (ServiceId: $101; Direction: 2; PipeNumber: 3),
    (ServiceId: $101; Direction: 1; PipeNumber: 2),
    (ServiceId: $103; Direction: 2; PipeNumber: 3),
    (ServiceId: $103; Direction: 1; PipeNumber: 2),
    (ServiceId: $100; Direction: 2; PipeNumber: 3),
    (ServiceId: $100; Direction: 1; PipeNumber: 2),
    (ServiceId: $1; Direction: 2; PipeNumber: 0),
    (ServiceId: $1; Direction: 1; PipeNumber: 1),
    (ServiceId: $FE00; Direction: 2; PipeNumber: 0),
    (ServiceId: $FE00; Direction: 1; PipeNumber: 1),
    (ServiceId: $300; Direction: 2; PipeNumber: 4),
    (ServiceId: $300; Direction: 1; PipeNumber: 1),
    (ServiceId: $600; Direction: 1; PipeNumber: 5),
    (ServiceId: $0; Direction: 0; PipeNumber: 0));
  { ath11k_target_service_to_ce_map_wlan_ipq5018 }
  Ath11kTargetServiceToCeMapWlanIpq5018: array[0..17] of TAth11kServicePipe = (
    (ServiceId: $104; Direction: 2; PipeNumber: 3),
    (ServiceId: $104; Direction: 1; PipeNumber: 2),
    (ServiceId: $102; Direction: 2; PipeNumber: 3),
    (ServiceId: $102; Direction: 1; PipeNumber: 2),
    (ServiceId: $101; Direction: 2; PipeNumber: 3),
    (ServiceId: $101; Direction: 1; PipeNumber: 2),
    (ServiceId: $103; Direction: 2; PipeNumber: 3),
    (ServiceId: $103; Direction: 1; PipeNumber: 2),
    (ServiceId: $100; Direction: 2; PipeNumber: 3),
    (ServiceId: $100; Direction: 1; PipeNumber: 2),
    (ServiceId: $1; Direction: 2; PipeNumber: 0),
    (ServiceId: $1; Direction: 1; PipeNumber: 1),
    (ServiceId: $FE00; Direction: 2; PipeNumber: 0),
    (ServiceId: $FE00; Direction: 1; PipeNumber: 1),
    (ServiceId: $300; Direction: 2; PipeNumber: 4),
    (ServiceId: $300; Direction: 1; PipeNumber: 1),
    (ServiceId: $600; Direction: 1; PipeNumber: 5),
    (ServiceId: $0; Direction: 0; PipeNumber: 0));
  { ath11k_host_ce_config_ipq8074 }
  Ath11kHostCeConfigIpq8074: array[0..11] of TAth11kCopyEngineAttributes = (
    (Flags: $0; SourceEntries: 16; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 1),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 2; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 2; SendHandler: 0),
    (Flags: $0; SourceEntries: 32; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 1),
    (Flags: $8; SourceEntries: 2048; SourceMaximumBytes: 256; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 3; SendHandler: 0),
    (Flags: $8; SourceEntries: 0; SourceMaximumBytes: 0; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0),
    (Flags: $0; SourceEntries: 32; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 1),
    (Flags: $8; SourceEntries: 0; SourceMaximumBytes: 0; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0),
    (Flags: $0; SourceEntries: 32; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 1),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 2; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 0; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0));
  { ath11k_host_ce_config_qca6390 }
  Ath11kHostCeConfigQca6390: array[0..8] of TAth11kCopyEngineAttributes = (
    (Flags: $0; SourceEntries: 16; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 2; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 2; SendHandler: 0),
    (Flags: $0; SourceEntries: 32; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 1),
    (Flags: $8; SourceEntries: 2048; SourceMaximumBytes: 256; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 3; SendHandler: 0),
    (Flags: $8; SourceEntries: 0; SourceMaximumBytes: 0; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0),
    (Flags: $0; SourceEntries: 32; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 1),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 0; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0));
  { ath11k_host_ce_config_qcn9074 }
  Ath11kHostCeConfigQcn9074: array[0..5] of TAth11kCopyEngineAttributes = (
    (Flags: $0; SourceEntries: 16; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 2; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 32; ReceiveHandler: 2; SendHandler: 0),
    (Flags: $0; SourceEntries: 32; SourceMaximumBytes: 2048; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 1),
    (Flags: $8; SourceEntries: 2048; SourceMaximumBytes: 256; DestinationEntries: 0; ReceiveHandler: 0; SendHandler: 0),
    (Flags: $0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512; ReceiveHandler: 3; SendHandler: 0));
  { ath11k_hw_tcl2wbm_rbm_map_ipq5018 }
  Ath11kHwTcl2wbmRbmMapIpq5018: array[0..0] of TAth11kTclToWbmMap = (
    (TclRing: 0; WbmRing: 0; ReturnBufferManager: 3));
  { ath11k_hw_tcl2wbm_rbm_map_ipq8074 }
  Ath11kHwTcl2wbmRbmMapIpq8074: array[0..2] of TAth11kTclToWbmMap = (
    (TclRing: 0; WbmRing: 0; ReturnBufferManager: 3),
    (TclRing: 1; WbmRing: 1; ReturnBufferManager: 4),
    (TclRing: 2; WbmRing: 2; ReturnBufferManager: 5));
  { ath11k_hw_tcl2wbm_rbm_map_wcn6750 }
  Ath11kHwTcl2wbmRbmMapWcn6750: array[0..2] of TAth11kTclToWbmMap = (
    (TclRing: 0; WbmRing: 0; ReturnBufferManager: 3),
    (TclRing: 1; WbmRing: 4; ReturnBufferManager: 7),
    (TclRing: 2; WbmRing: 2; ReturnBufferManager: 5));
  { ath11k_hw_ring_mask_ipq8074: struct ath11k_hw_ring_mask's bytes (THwRingMask's fields in order) }
  Ath11kHwRingMaskIpq8074: array[0..87] of Byte = (
    1, 2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
    2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 4,
    8, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0,
    0, 0, 1, 2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 4,
    0, 0, 0, 0, 0, 0, 0, 0);
  { ath11k_hw_ring_mask_qca6390: struct ath11k_hw_ring_mask's bytes (THwRingMask's fields in order) }
  Ath11kHwRingMaskQca6390: array[0..87] of Byte = (
    1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
    2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 4,
    8, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 1, 2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0);
  { ath11k_hw_ring_mask_qcn9074: struct ath11k_hw_ring_mask's bytes (THwRingMask's fields in order) }
  Ath11kHwRingMaskQcn9074: array[0..87] of Byte = (
    1, 2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2,
    4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 4, 8, 0, 0,
    0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 0, 0, 0, 0, 0, 0, 0);
  { ath11k_hw_ring_mask_wcn6750: struct ath11k_hw_ring_mask's bytes (THwRingMask's fields in order) }
  Ath11kHwRingMaskWcn6750: array[0..87] of Byte = (
    1, 0, 4, 0, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 4,
    8, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 1, 2, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0);
  Ath11kHalParameterTables: array[0..3] of TAth11kHalParameters = (
    (ReceiveBufferManager: 6; MapTable: 0; TransmitRingCount: 1) { ath11k_hw_hal_params_ipq5018 },
    (ReceiveBufferManager: 6; MapTable: 1; TransmitRingCount: 3) { ath11k_hw_hal_params_ipq8074 },
    (ReceiveBufferManager: 4; MapTable: 0; TransmitRingCount: 1) { ath11k_hw_hal_params_qca6390 },
    (ReceiveBufferManager: 4; MapTable: 2; TransmitRingCount: 3) { ath11k_hw_hal_params_wcn6750 });
  Ath11kSrngRingTypes = 21;
  { hal.c's srng_config for each register table of QualcommWireless.HardwareTables, by ring type. }
  Ath11kSrngConfigurations: array[0..5, 0..20] of TAth11kSrngConfiguration = (
    ( { ipq8074_regs }
     (StartRingId: 0; MaximumRings: 4; EntrySize: 16; RegisterStart: ($A3829C, $A3B038); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 4; MaximumRings: 1; EntrySize: 16; RegisterStart: ($A383FC, $A3B058); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 5; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A381EC, $A3B028); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 8; MaximumRings: 1; EntrySize: 10; RegisterStart: ($A38194, $A3B020); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 9; MaximumRings: 1; EntrySize: 26; RegisterStart: ($A38504, $A3B070); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 16; MaximumRings: 3; EntrySize: 8; RegisterStart: ($A44510, $A46000); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 24; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A44618, $A46018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 25; MaximumRings: 1; EntrySize: 9; RegisterStart: ($A44720, $A46030); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 32; MaximumRings: 12; EntrySize: 4; RegisterStart: ($A00000, $A00400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 56; MaximumRings: 12; EntrySize: 2; RegisterStart: ($A01000, $A01400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 80; MaximumRings: 12; EntrySize: 4; RegisterStart: ($A01058, $A01408); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 104; MaximumRings: 1; EntrySize: 2; RegisterStart: ($A34860, $A370B0); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 105; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A341D8, $A37018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 106; MaximumRings: 5; EntrySize: 8; RegisterStart: ($A34910, $A370C0); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 128; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 133; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 130; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 132; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 134; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 135; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 136; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF)),
    ( { qca6390_regs }
     (StartRingId: 0; MaximumRings: 4; EntrySize: 16; RegisterStart: ($A38244, $A3B030); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 4; MaximumRings: 1; EntrySize: 16; RegisterStart: ($A383A4, $A3B050); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 5; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A381EC, $A3B028); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 8; MaximumRings: 1; EntrySize: 10; RegisterStart: ($A38194, $A3B020); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 9; MaximumRings: 1; EntrySize: 26; RegisterStart: ($A384AC, $A3B068); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 16; MaximumRings: 3; EntrySize: 8; RegisterStart: ($A44684, $A46000); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 24; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A4478C, $A46018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 25; MaximumRings: 1; EntrySize: 9; RegisterStart: ($A44894, $A46030); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 32; MaximumRings: 12; EntrySize: 4; RegisterStart: ($A00000, $A00400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 56; MaximumRings: 12; EntrySize: 2; RegisterStart: ($A01000, $A01400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 80; MaximumRings: 12; EntrySize: 4; RegisterStart: ($A01058, $A01408); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 104; MaximumRings: 1; EntrySize: 2; RegisterStart: ($A34860, $A370B0); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 105; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A341D8, $A37018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 106; MaximumRings: 5; EntrySize: 8; RegisterStart: ($A34910, $A370C0); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 128; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 133; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 130; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 132; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 134; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 135; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 136; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF)),
    ( { qcn9074_regs }
     (StartRingId: 0; MaximumRings: 4; EntrySize: 16; RegisterStart: ($A3829C, $A3B038); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 4; MaximumRings: 1; EntrySize: 16; RegisterStart: ($A383FC, $A3B058); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 5; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A381EC, $A3B028); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 8; MaximumRings: 1; EntrySize: 10; RegisterStart: ($A38194, $A3B020); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 9; MaximumRings: 1; EntrySize: 26; RegisterStart: ($A38504, $A3B070); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 16; MaximumRings: 3; EntrySize: 8; RegisterStart: ($A444F0, $A46000); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 24; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A445F8, $A46018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 25; MaximumRings: 1; EntrySize: 9; RegisterStart: ($A44700, $A46030); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 32; MaximumRings: 12; EntrySize: 4; RegisterStart: ($1B80000, $1B80400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 56; MaximumRings: 12; EntrySize: 2; RegisterStart: ($1B81000, $1B81400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 80; MaximumRings: 12; EntrySize: 4; RegisterStart: ($1B81058, $1B81408); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 104; MaximumRings: 1; EntrySize: 2; RegisterStart: ($A34874, $A370B0); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 105; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A341EC, $A37018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 106; MaximumRings: 5; EntrySize: 8; RegisterStart: ($A34924, $A370C0); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 128; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 133; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 130; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 132; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 134; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 135; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 136; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF)),
    ( { wcn6855_regs }
     (StartRingId: 0; MaximumRings: 4; EntrySize: 16; RegisterStart: ($A38244, $A3B030); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 4; MaximumRings: 1; EntrySize: 16; RegisterStart: ($A38454, $A3B060); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 5; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A381EC, $A3B028); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 8; MaximumRings: 1; EntrySize: 10; RegisterStart: ($A38194, $A3B020); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 9; MaximumRings: 1; EntrySize: 26; RegisterStart: ($A3855C, $A3B078); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 16; MaximumRings: 3; EntrySize: 8; RegisterStart: ($A44690, $A46000); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 24; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A44798, $A46018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 25; MaximumRings: 1; EntrySize: 9; RegisterStart: ($A448A0, $A46030); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 32; MaximumRings: 12; EntrySize: 4; RegisterStart: ($1B80000, $1B80400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 56; MaximumRings: 12; EntrySize: 2; RegisterStart: ($1B81000, $1B81400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 80; MaximumRings: 12; EntrySize: 4; RegisterStart: ($1B81058, $1B81408); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 104; MaximumRings: 1; EntrySize: 2; RegisterStart: ($A34870, $A370B0); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 105; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A341E8, $A37018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 106; MaximumRings: 5; EntrySize: 8; RegisterStart: ($A34920, $A370C0); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 128; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 133; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 130; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 132; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 134; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 135; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 136; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF)),
    ( { wcn6750_regs }
     (StartRingId: 0; MaximumRings: 4; EntrySize: 16; RegisterStart: ($A381EC, $A3B028); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 4; MaximumRings: 1; EntrySize: 16; RegisterStart: ($A383FC, $A3B058); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 5; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A3813C, $A3B018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 8; MaximumRings: 1; EntrySize: 10; RegisterStart: ($A380E4, $A3B010); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 9; MaximumRings: 1; EntrySize: 26; RegisterStart: ($A38504, $A3B070); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 16; MaximumRings: 3; EntrySize: 8; RegisterStart: ($A44694, $A46000); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 24; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A4479C, $A46018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 25; MaximumRings: 1; EntrySize: 9; RegisterStart: ($A448A4, $A46030); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 32; MaximumRings: 12; EntrySize: 4; RegisterStart: ($1B80000, $1B80400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 56; MaximumRings: 12; EntrySize: 2; RegisterStart: ($1B81000, $1B81400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 80; MaximumRings: 12; EntrySize: 4; RegisterStart: ($1B81058, $1B81408); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 104; MaximumRings: 1; EntrySize: 2; RegisterStart: ($A34874, $A370B0); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 105; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A341EC, $A37018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 106; MaximumRings: 5; EntrySize: 8; RegisterStart: ($A34924, $A370C0); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 128; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 133; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 130; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 132; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 134; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 135; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 136; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF)),
    ( { ipq5018_regs }
     (StartRingId: 0; MaximumRings: 4; EntrySize: 16; RegisterStart: ($A381EC, $A3B028); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 4; MaximumRings: 1; EntrySize: 16; RegisterStart: ($A383FC, $A3B058); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 5; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A3813C, $A3B018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 8; MaximumRings: 1; EntrySize: 10; RegisterStart: ($A380E4, $A3B010); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 9; MaximumRings: 1; EntrySize: 26; RegisterStart: ($A38504, $A3B070); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 16; MaximumRings: 3; EntrySize: 8; RegisterStart: ($A44694, $A46000); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 24; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A4479C, $A46018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFFF),
     (StartRingId: 25; MaximumRings: 1; EntrySize: 9; RegisterStart: ($A448A4, $A46030); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 32; MaximumRings: 12; EntrySize: 4; RegisterStart: ($0, $400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 56; MaximumRings: 12; EntrySize: 2; RegisterStart: ($1000, $1400); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 80; MaximumRings: 12; EntrySize: 4; RegisterStart: ($1058, $1408); RegisterSize: ($2000, $2000); LmacRing: False; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 104; MaximumRings: 1; EntrySize: 2; RegisterStart: ($A34874, $A370B0); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 105; MaximumRings: 1; EntrySize: 8; RegisterStart: ($A341EC, $A37018); RegisterSize: ($0, $0); LmacRing: False; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 106; MaximumRings: 5; EntrySize: 8; RegisterStart: ($A34924, $A370C0); RegisterSize: ($58, $8); LmacRing: False; RingDirection: 1; MaximumSize: $FFFFF),
     (StartRingId: 128; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 133; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 130; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 132; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 134; MaximumRings: 1; EntrySize: 8; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 1; MaximumSize: $FFFF),
     (StartRingId: 135; MaximumRings: 1; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF),
     (StartRingId: 136; MaximumRings: 2; EntrySize: 2; RegisterStart: ($0, $0); RegisterSize: ($0, $0); LmacRing: True; RingDirection: 0; MaximumSize: $FFFF)));
  { What every entry of core.c's ath11k_hw_params names, in its order. }
  Ath11kParameterTableIndexes: array[0..9] of TAth11kParameterTables = (
    (HostCopyEngineTable: 0; TargetCopyEngineTable: 0; ServiceMapTable: 0; RingMaskTable: 0; HalParametersTable: 1; Operations: 2; HalDescriptorSize: $180; TransmitRingSize: $200; FullMonitorMode: False; DirectBufferDebugSupport: True; ChannelFrequencyResponseSupport: True; InterfaceModes: $8C),
    (HostCopyEngineTable: 0; TargetCopyEngineTable: 0; ServiceMapTable: 1; RingMaskTable: 0; HalParametersTable: 1; Operations: 1; HalDescriptorSize: $180; TransmitRingSize: $200; FullMonitorMode: False; DirectBufferDebugSupport: True; ChannelFrequencyResponseSupport: False; InterfaceModes: $8C),
    (HostCopyEngineTable: 1; TargetCopyEngineTable: 1; ServiceMapTable: 2; RingMaskTable: 1; HalParametersTable: 2; Operations: 3; HalDescriptorSize: $180; TransmitRingSize: $200; FullMonitorMode: False; DirectBufferDebugSupport: False; ChannelFrequencyResponseSupport: False; InterfaceModes: $70C),
    (HostCopyEngineTable: 2; TargetCopyEngineTable: 2; ServiceMapTable: 3; RingMaskTable: 2; HalParametersTable: 1; Operations: 4; HalDescriptorSize: $180; TransmitRingSize: $200; FullMonitorMode: True; DirectBufferDebugSupport: True; ChannelFrequencyResponseSupport: False; InterfaceModes: $8C),
    (HostCopyEngineTable: 1; TargetCopyEngineTable: 1; ServiceMapTable: 2; RingMaskTable: 1; HalParametersTable: 2; Operations: 6; HalDescriptorSize: $188; TransmitRingSize: $200; FullMonitorMode: False; DirectBufferDebugSupport: False; ChannelFrequencyResponseSupport: False; InterfaceModes: $70C),
    (HostCopyEngineTable: 1; TargetCopyEngineTable: 1; ServiceMapTable: 2; RingMaskTable: 1; HalParametersTable: 2; Operations: 6; HalDescriptorSize: $188; TransmitRingSize: $200; FullMonitorMode: False; DirectBufferDebugSupport: False; ChannelFrequencyResponseSupport: True; InterfaceModes: $70C),
    (HostCopyEngineTable: 1; TargetCopyEngineTable: 1; ServiceMapTable: 2; RingMaskTable: 3; HalParametersTable: 3; Operations: 5; HalDescriptorSize: $180; TransmitRingSize: $800; FullMonitorMode: False; DirectBufferDebugSupport: False; ChannelFrequencyResponseSupport: False; InterfaceModes: $C),
    (HostCopyEngineTable: 2; TargetCopyEngineTable: 3; ServiceMapTable: 4; RingMaskTable: 0; HalParametersTable: 0; Operations: 0; HalDescriptorSize: $180; TransmitRingSize: $200; FullMonitorMode: False; DirectBufferDebugSupport: True; ChannelFrequencyResponseSupport: False; InterfaceModes: $8C),
    (HostCopyEngineTable: 1; TargetCopyEngineTable: 1; ServiceMapTable: 2; RingMaskTable: 1; HalParametersTable: 2; Operations: 6; HalDescriptorSize: $188; TransmitRingSize: $200; FullMonitorMode: False; DirectBufferDebugSupport: False; ChannelFrequencyResponseSupport: False; InterfaceModes: $70C),
    (HostCopyEngineTable: 1; TargetCopyEngineTable: 1; ServiceMapTable: 2; RingMaskTable: 1; HalParametersTable: 2; Operations: 6; HalDescriptorSize: $188; TransmitRingSize: $200; FullMonitorMode: False; DirectBufferDebugSupport: False; ChannelFrequencyResponseSupport: True; InterfaceModes: $70C));
  { The tables by index, as Ath11kParameterTableIndexes counts them. }
  Ath11kTargetPipeTables: array[0..3] of PAth11kTargetPipe = (@Ath11kTargetCeConfigWlanIpq8074[0], @Ath11kTargetCeConfigWlanQca6390[0], @Ath11kTargetCeConfigWlanQcn9074[0], @Ath11kTargetCeConfigWlanIpq5018[0]);
  Ath11kServicePipeTables: array[0..4] of PAth11kServicePipe = (@Ath11kTargetServiceToCeMapWlanIpq8074[0], @Ath11kTargetServiceToCeMapWlanIpq6018[0], @Ath11kTargetServiceToCeMapWlanQca6390[0], @Ath11kTargetServiceToCeMapWlanQcn9074[0], @Ath11kTargetServiceToCeMapWlanIpq5018[0]);
  Ath11kCopyEngineAttributeTables: array[0..2] of PAth11kCopyEngineAttributes = (@Ath11kHostCeConfigIpq8074[0], @Ath11kHostCeConfigQca6390[0], @Ath11kHostCeConfigQcn9074[0]);
  Ath11kRingMaskTables: array[0..3] of PByte = (@Ath11kHwRingMaskIpq8074[0], @Ath11kHwRingMaskQca6390[0], @Ath11kHwRingMaskQcn9074[0], @Ath11kHwRingMaskWcn6750[0]);
  Ath11kTclToWbmMapTables: array[0..2] of PAth11kTclToWbmMap = (@Ath11kHwTcl2wbmRbmMapIpq5018[0], @Ath11kHwTcl2wbmRbmMapIpq8074[0], @Ath11kHwTcl2wbmRbmMapWcn6750[0]);

type
  { hal.h's and hw.h's register macros of ab (ab->hw_params.regs), evaluated for a
    register table. }
  TAth11kHalRegisterMacros = record
    HalShadowBaseAddr: LongWord;
    HalSeqWcssUmacCe0SrcReg: LongWord;
    HalSeqWcssUmacCe0DstReg: LongWord;
    HalSeqWcssUmacCe1SrcReg: LongWord;
    HalSeqWcssUmacCe1DstReg: LongWord;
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
    HalTcl1RingMsi1BaseLsbOffset: LongWord;
    HalTcl1RingMsi1BaseMsbOffset: LongWord;
    HalTcl1RingMsi1DataOffset: LongWord;
    HalTcl1RingBaseMsbOffset: LongWord;
    HalTcl1RingIdOffset: LongWord;
    HalTcl1RingConsrIntSetupIx0Offset: LongWord;
    HalTcl1RingConsrIntSetupIx1Offset: LongWord;
    HalTcl1RingTpAddrLsbOffset: LongWord;
    HalTcl1RingTpAddrMsbOffset: LongWord;
    HalTcl1RingMiscOffset: LongWord;
    HalTclStatusRingBaseLsb: LongWord;
    HalReo1MiscCtl: LongWord;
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
    HalReo1RingMsi1BaseLsbOffset: LongWord;
    HalReo1RingMsi1BaseMsbOffset: LongWord;
    HalReo1RingMsi1DataOffset: LongWord;
    HalReo1RingBaseMsbOffset: LongWord;
    HalReo1RingIdOffset: LongWord;
    HalReo1RingProducerIntSetupOffset: LongWord;
    HalReo1RingHpAddrLsbOffset: LongWord;
    HalReo1RingHpAddrMsbOffset: LongWord;
    HalReo1RingMiscOffset: LongWord;
    HalReo1RingHp: LongWord;
    HalReo1RingTp: LongWord;
    HalReo2RingHp: LongWord;
    HalReo1RingTpOffset: LongWord;
    HalReoTclRingBaseLsb: LongWord;
    HalReoTclRingHp: LongWord;
    HalReoCmdRingBaseLsb: LongWord;
    HalReoCmdHp: LongWord;
    HalSw2reoRingBaseLsb: LongWord;
    HalSw2reoRingHp: LongWord;
    HalReoStatusRingBaseLsb: LongWord;
    HalReoStatusHp: LongWord;
    HalWbmIdleLinkRingBaseLsb: LongWord;
    HalWbmIdleLinkRingMiscAddr: LongWord;
    HalWbmReleaseRingBaseLsb: LongWord;
    HalWbm0ReleaseRingBaseLsb: LongWord;
    HalWbm1ReleaseRingBaseLsb: LongWord;
    Ath11kCeOffset: LongWord;
  end;
  PAth11kHalRegisterMacros = ^TAth11kHalRegisterMacros;

const
  { By register table, as QualcommWireless.HardwareTables orders them. }
  Ath11kHalRegisterMacroTables: array[0..5] of TAth11kHalRegisterMacros = (
    ( { ipq8074_regs }
     HalShadowBaseAddr: $0; HalSeqWcssUmacCe0SrcReg: $A00000; HalSeqWcssUmacCe0DstReg: $A01000;
     HalSeqWcssUmacCe1SrcReg: $A02000; HalSeqWcssUmacCe1DstReg: $A03000; HalTcl1RingBaseLsb: $510;
     HalTcl1RingBaseMsb: $514; HalTcl1RingId: $518; HalTcl1RingMisc: $520; HalTcl1RingTpAddrLsb: $52C;
     HalTcl1RingTpAddrMsb: $530; HalTcl1RingConsumerIntSetupIx0: $540; HalTcl1RingConsumerIntSetupIx1: $544;
     HalTcl1RingMsi1BaseLsb: $558; HalTcl1RingMsi1BaseMsb: $55C; HalTcl1RingMsi1Data: $560;
     HalTcl2RingBaseLsb: $568; HalTclRingBaseLsb: $618; HalTcl1RingMsi1BaseLsbOffset: $48;
     HalTcl1RingMsi1BaseMsbOffset: $4C; HalTcl1RingMsi1DataOffset: $50; HalTcl1RingBaseMsbOffset: $4;
     HalTcl1RingIdOffset: $8; HalTcl1RingConsrIntSetupIx0Offset: $30; HalTcl1RingConsrIntSetupIx1Offset: $34;
     HalTcl1RingTpAddrLsbOffset: $1C; HalTcl1RingTpAddrMsbOffset: $20; HalTcl1RingMiscOffset: $10;
     HalTclStatusRingBaseLsb: $720; HalReo1MiscCtl: $0; HalReo1RingBaseLsb: $29C; HalReo1RingBaseMsb: $2A0;
     HalReo1RingId: $2A4; HalReo1RingMisc: $2AC; HalReo1RingHpAddrLsb: $2B0; HalReo1RingHpAddrMsb: $2B4;
     HalReo1RingProducerIntSetup: $2C0; HalReo1RingMsi1BaseLsb: $2E4; HalReo1RingMsi1BaseMsb: $2E8;
     HalReo1RingMsi1Data: $2EC; HalReo2RingBaseLsb: $2F4; HalReo1AgingThreshIx0: $564;
     HalReo1AgingThreshIx1: $568; HalReo1AgingThreshIx2: $56C; HalReo1AgingThreshIx3: $570;
     HalReo1RingMsi1BaseLsbOffset: $48; HalReo1RingMsi1BaseMsbOffset: $4C; HalReo1RingMsi1DataOffset: $50;
     HalReo1RingBaseMsbOffset: $4; HalReo1RingIdOffset: $8; HalReo1RingProducerIntSetupOffset: $24;
     HalReo1RingHpAddrLsbOffset: $14; HalReo1RingHpAddrMsbOffset: $18; HalReo1RingMiscOffset: $10;
     HalReo1RingHp: $3038; HalReo1RingTp: $303C; HalReo2RingHp: $3040; HalReo1RingTpOffset: $4;
     HalReoTclRingBaseLsb: $3FC; HalReoTclRingHp: $3058; HalReoCmdRingBaseLsb: $194; HalReoCmdHp: $3020;
     HalSw2reoRingBaseLsb: $1EC; HalSw2reoRingHp: $3028; HalReoStatusRingBaseLsb: $504; HalReoStatusHp: $3070;
     HalWbmIdleLinkRingBaseLsb: $860; HalWbmIdleLinkRingMiscAddr: $870; HalWbmReleaseRingBaseLsb: $1D8;
     HalWbm0ReleaseRingBaseLsb: $910; HalWbm1ReleaseRingBaseLsb: $968; Ath11kCeOffset: $0),
    ( { qca6390_regs }
     HalShadowBaseAddr: $8FC; HalSeqWcssUmacCe0SrcReg: $A00000; HalSeqWcssUmacCe0DstReg: $A01000;
     HalSeqWcssUmacCe1SrcReg: $A02000; HalSeqWcssUmacCe1DstReg: $A03000; HalTcl1RingBaseLsb: $684;
     HalTcl1RingBaseMsb: $688; HalTcl1RingId: $68C; HalTcl1RingMisc: $694; HalTcl1RingTpAddrLsb: $6A0;
     HalTcl1RingTpAddrMsb: $6A4; HalTcl1RingConsumerIntSetupIx0: $6B4; HalTcl1RingConsumerIntSetupIx1: $6B8;
     HalTcl1RingMsi1BaseLsb: $6CC; HalTcl1RingMsi1BaseMsb: $6D0; HalTcl1RingMsi1Data: $6D4;
     HalTcl2RingBaseLsb: $6DC; HalTclRingBaseLsb: $78C; HalTcl1RingMsi1BaseLsbOffset: $48;
     HalTcl1RingMsi1BaseMsbOffset: $4C; HalTcl1RingMsi1DataOffset: $50; HalTcl1RingBaseMsbOffset: $4;
     HalTcl1RingIdOffset: $8; HalTcl1RingConsrIntSetupIx0Offset: $30; HalTcl1RingConsrIntSetupIx1Offset: $34;
     HalTcl1RingTpAddrLsbOffset: $1C; HalTcl1RingTpAddrMsbOffset: $20; HalTcl1RingMiscOffset: $10;
     HalTclStatusRingBaseLsb: $894; HalReo1MiscCtl: $0; HalReo1RingBaseLsb: $244; HalReo1RingBaseMsb: $248;
     HalReo1RingId: $24C; HalReo1RingMisc: $254; HalReo1RingHpAddrLsb: $258; HalReo1RingHpAddrMsb: $25C;
     HalReo1RingProducerIntSetup: $268; HalReo1RingMsi1BaseLsb: $28C; HalReo1RingMsi1BaseMsb: $290;
     HalReo1RingMsi1Data: $294; HalReo2RingBaseLsb: $29C; HalReo1AgingThreshIx0: $50C;
     HalReo1AgingThreshIx1: $510; HalReo1AgingThreshIx2: $514; HalReo1AgingThreshIx3: $518;
     HalReo1RingMsi1BaseLsbOffset: $48; HalReo1RingMsi1BaseMsbOffset: $4C; HalReo1RingMsi1DataOffset: $50;
     HalReo1RingBaseMsbOffset: $4; HalReo1RingIdOffset: $8; HalReo1RingProducerIntSetupOffset: $24;
     HalReo1RingHpAddrLsbOffset: $14; HalReo1RingHpAddrMsbOffset: $18; HalReo1RingMiscOffset: $10;
     HalReo1RingHp: $3030; HalReo1RingTp: $3034; HalReo2RingHp: $3038; HalReo1RingTpOffset: $4;
     HalReoTclRingBaseLsb: $3A4; HalReoTclRingHp: $3050; HalReoCmdRingBaseLsb: $194; HalReoCmdHp: $3020;
     HalSw2reoRingBaseLsb: $1EC; HalSw2reoRingHp: $3028; HalReoStatusRingBaseLsb: $4AC; HalReoStatusHp: $3068;
     HalWbmIdleLinkRingBaseLsb: $860; HalWbmIdleLinkRingMiscAddr: $870; HalWbmReleaseRingBaseLsb: $1D8;
     HalWbm0ReleaseRingBaseLsb: $910; HalWbm1ReleaseRingBaseLsb: $968; Ath11kCeOffset: $0),
    ( { qcn9074_regs }
     HalShadowBaseAddr: $0; HalSeqWcssUmacCe0SrcReg: $1B80000; HalSeqWcssUmacCe0DstReg: $1B81000;
     HalSeqWcssUmacCe1SrcReg: $1B82000; HalSeqWcssUmacCe1DstReg: $1B83000; HalTcl1RingBaseLsb: $4F0;
     HalTcl1RingBaseMsb: $4F4; HalTcl1RingId: $4F8; HalTcl1RingMisc: $500; HalTcl1RingTpAddrLsb: $50C;
     HalTcl1RingTpAddrMsb: $510; HalTcl1RingConsumerIntSetupIx0: $520; HalTcl1RingConsumerIntSetupIx1: $524;
     HalTcl1RingMsi1BaseLsb: $538; HalTcl1RingMsi1BaseMsb: $53C; HalTcl1RingMsi1Data: $540;
     HalTcl2RingBaseLsb: $548; HalTclRingBaseLsb: $5F8; HalTcl1RingMsi1BaseLsbOffset: $48;
     HalTcl1RingMsi1BaseMsbOffset: $4C; HalTcl1RingMsi1DataOffset: $50; HalTcl1RingBaseMsbOffset: $4;
     HalTcl1RingIdOffset: $8; HalTcl1RingConsrIntSetupIx0Offset: $30; HalTcl1RingConsrIntSetupIx1Offset: $34;
     HalTcl1RingTpAddrLsbOffset: $1C; HalTcl1RingTpAddrMsbOffset: $20; HalTcl1RingMiscOffset: $10;
     HalTclStatusRingBaseLsb: $700; HalReo1MiscCtl: $0; HalReo1RingBaseLsb: $29C; HalReo1RingBaseMsb: $2A0;
     HalReo1RingId: $2A4; HalReo1RingMisc: $2AC; HalReo1RingHpAddrLsb: $2B0; HalReo1RingHpAddrMsb: $2B4;
     HalReo1RingProducerIntSetup: $2C0; HalReo1RingMsi1BaseLsb: $2E4; HalReo1RingMsi1BaseMsb: $2E8;
     HalReo1RingMsi1Data: $2EC; HalReo2RingBaseLsb: $2F4; HalReo1AgingThreshIx0: $564;
     HalReo1AgingThreshIx1: $568; HalReo1AgingThreshIx2: $56C; HalReo1AgingThreshIx3: $570;
     HalReo1RingMsi1BaseLsbOffset: $48; HalReo1RingMsi1BaseMsbOffset: $4C; HalReo1RingMsi1DataOffset: $50;
     HalReo1RingBaseMsbOffset: $4; HalReo1RingIdOffset: $8; HalReo1RingProducerIntSetupOffset: $24;
     HalReo1RingHpAddrLsbOffset: $14; HalReo1RingHpAddrMsbOffset: $18; HalReo1RingMiscOffset: $10;
     HalReo1RingHp: $3038; HalReo1RingTp: $303C; HalReo2RingHp: $3040; HalReo1RingTpOffset: $4;
     HalReoTclRingBaseLsb: $3FC; HalReoTclRingHp: $3058; HalReoCmdRingBaseLsb: $194; HalReoCmdHp: $3020;
     HalSw2reoRingBaseLsb: $1EC; HalSw2reoRingHp: $3028; HalReoStatusRingBaseLsb: $504; HalReoStatusHp: $3070;
     HalWbmIdleLinkRingBaseLsb: $874; HalWbmIdleLinkRingMiscAddr: $884; HalWbmReleaseRingBaseLsb: $1EC;
     HalWbm0ReleaseRingBaseLsb: $924; HalWbm1ReleaseRingBaseLsb: $97C; Ath11kCeOffset: $0),
    ( { wcn6855_regs }
     HalShadowBaseAddr: $8FC; HalSeqWcssUmacCe0SrcReg: $1B80000; HalSeqWcssUmacCe0DstReg: $1B81000;
     HalSeqWcssUmacCe1SrcReg: $1B82000; HalSeqWcssUmacCe1DstReg: $1B83000; HalTcl1RingBaseLsb: $690;
     HalTcl1RingBaseMsb: $694; HalTcl1RingId: $698; HalTcl1RingMisc: $6A0; HalTcl1RingTpAddrLsb: $6AC;
     HalTcl1RingTpAddrMsb: $6B0; HalTcl1RingConsumerIntSetupIx0: $6C0; HalTcl1RingConsumerIntSetupIx1: $6C4;
     HalTcl1RingMsi1BaseLsb: $6D8; HalTcl1RingMsi1BaseMsb: $6DC; HalTcl1RingMsi1Data: $6E0;
     HalTcl2RingBaseLsb: $6E8; HalTclRingBaseLsb: $798; HalTcl1RingMsi1BaseLsbOffset: $48;
     HalTcl1RingMsi1BaseMsbOffset: $4C; HalTcl1RingMsi1DataOffset: $50; HalTcl1RingBaseMsbOffset: $4;
     HalTcl1RingIdOffset: $8; HalTcl1RingConsrIntSetupIx0Offset: $30; HalTcl1RingConsrIntSetupIx1Offset: $34;
     HalTcl1RingTpAddrLsbOffset: $1C; HalTcl1RingTpAddrMsbOffset: $20; HalTcl1RingMiscOffset: $10;
     HalTclStatusRingBaseLsb: $8A0; HalReo1MiscCtl: $630; HalReo1RingBaseLsb: $244; HalReo1RingBaseMsb: $248;
     HalReo1RingId: $24C; HalReo1RingMisc: $254; HalReo1RingHpAddrLsb: $258; HalReo1RingHpAddrMsb: $25C;
     HalReo1RingProducerIntSetup: $268; HalReo1RingMsi1BaseLsb: $28C; HalReo1RingMsi1BaseMsb: $290;
     HalReo1RingMsi1Data: $294; HalReo2RingBaseLsb: $29C; HalReo1AgingThreshIx0: $5BC;
     HalReo1AgingThreshIx1: $5C0; HalReo1AgingThreshIx2: $5C4; HalReo1AgingThreshIx3: $5C8;
     HalReo1RingMsi1BaseLsbOffset: $48; HalReo1RingMsi1BaseMsbOffset: $4C; HalReo1RingMsi1DataOffset: $50;
     HalReo1RingBaseMsbOffset: $4; HalReo1RingIdOffset: $8; HalReo1RingProducerIntSetupOffset: $24;
     HalReo1RingHpAddrLsbOffset: $14; HalReo1RingHpAddrMsbOffset: $18; HalReo1RingMiscOffset: $10;
     HalReo1RingHp: $3030; HalReo1RingTp: $3034; HalReo2RingHp: $3038; HalReo1RingTpOffset: $4;
     HalReoTclRingBaseLsb: $454; HalReoTclRingHp: $3060; HalReoCmdRingBaseLsb: $194; HalReoCmdHp: $3020;
     HalSw2reoRingBaseLsb: $1EC; HalSw2reoRingHp: $3028; HalReoStatusRingBaseLsb: $55C; HalReoStatusHp: $3078;
     HalWbmIdleLinkRingBaseLsb: $870; HalWbmIdleLinkRingMiscAddr: $880; HalWbmReleaseRingBaseLsb: $1E8;
     HalWbm0ReleaseRingBaseLsb: $920; HalWbm1ReleaseRingBaseLsb: $978; Ath11kCeOffset: $0),
    ( { wcn6750_regs }
     HalShadowBaseAddr: $504; HalSeqWcssUmacCe0SrcReg: $1B80000; HalSeqWcssUmacCe0DstReg: $1B81000;
     HalSeqWcssUmacCe1SrcReg: $1B82000; HalSeqWcssUmacCe1DstReg: $1B83000; HalTcl1RingBaseLsb: $694;
     HalTcl1RingBaseMsb: $698; HalTcl1RingId: $69C; HalTcl1RingMisc: $6A4; HalTcl1RingTpAddrLsb: $6B0;
     HalTcl1RingTpAddrMsb: $6B4; HalTcl1RingConsumerIntSetupIx0: $6C4; HalTcl1RingConsumerIntSetupIx1: $6C8;
     HalTcl1RingMsi1BaseLsb: $6DC; HalTcl1RingMsi1BaseMsb: $6E0; HalTcl1RingMsi1Data: $6E4;
     HalTcl2RingBaseLsb: $6EC; HalTclRingBaseLsb: $79C; HalTcl1RingMsi1BaseLsbOffset: $48;
     HalTcl1RingMsi1BaseMsbOffset: $4C; HalTcl1RingMsi1DataOffset: $50; HalTcl1RingBaseMsbOffset: $4;
     HalTcl1RingIdOffset: $8; HalTcl1RingConsrIntSetupIx0Offset: $30; HalTcl1RingConsrIntSetupIx1Offset: $34;
     HalTcl1RingTpAddrLsbOffset: $1C; HalTcl1RingTpAddrMsbOffset: $20; HalTcl1RingMiscOffset: $10;
     HalTclStatusRingBaseLsb: $8A4; HalReo1MiscCtl: $5D8; HalReo1RingBaseLsb: $1EC; HalReo1RingBaseMsb: $1F0;
     HalReo1RingId: $1F4; HalReo1RingMisc: $1FC; HalReo1RingHpAddrLsb: $200; HalReo1RingHpAddrMsb: $204;
     HalReo1RingProducerIntSetup: $210; HalReo1RingMsi1BaseLsb: $234; HalReo1RingMsi1BaseMsb: $238;
     HalReo1RingMsi1Data: $23C; HalReo2RingBaseLsb: $244; HalReo1AgingThreshIx0: $564;
     HalReo1AgingThreshIx1: $568; HalReo1AgingThreshIx2: $56C; HalReo1AgingThreshIx3: $570;
     HalReo1RingMsi1BaseLsbOffset: $48; HalReo1RingMsi1BaseMsbOffset: $4C; HalReo1RingMsi1DataOffset: $50;
     HalReo1RingBaseMsbOffset: $4; HalReo1RingIdOffset: $8; HalReo1RingProducerIntSetupOffset: $24;
     HalReo1RingHpAddrLsbOffset: $14; HalReo1RingHpAddrMsbOffset: $18; HalReo1RingMiscOffset: $10;
     HalReo1RingHp: $3028; HalReo1RingTp: $302C; HalReo2RingHp: $3030; HalReo1RingTpOffset: $4;
     HalReoTclRingBaseLsb: $3FC; HalReoTclRingHp: $3058; HalReoCmdRingBaseLsb: $E4; HalReoCmdHp: $3010;
     HalSw2reoRingBaseLsb: $13C; HalSw2reoRingHp: $3018; HalReoStatusRingBaseLsb: $504; HalReoStatusHp: $3070;
     HalWbmIdleLinkRingBaseLsb: $874; HalWbmIdleLinkRingMiscAddr: $884; HalWbmReleaseRingBaseLsb: $1EC;
     HalWbm0ReleaseRingBaseLsb: $924; HalWbm1ReleaseRingBaseLsb: $97C; Ath11kCeOffset: $0),
    ( { ipq5018_regs }
     HalShadowBaseAddr: $0; HalSeqWcssUmacCe0SrcReg: $0; HalSeqWcssUmacCe0DstReg: $1000;
     HalSeqWcssUmacCe1SrcReg: $2000; HalSeqWcssUmacCe1DstReg: $3000; HalTcl1RingBaseLsb: $694;
     HalTcl1RingBaseMsb: $698; HalTcl1RingId: $69C; HalTcl1RingMisc: $6A4; HalTcl1RingTpAddrLsb: $6B0;
     HalTcl1RingTpAddrMsb: $6B4; HalTcl1RingConsumerIntSetupIx0: $6C4; HalTcl1RingConsumerIntSetupIx1: $6C8;
     HalTcl1RingMsi1BaseLsb: $6DC; HalTcl1RingMsi1BaseMsb: $6E0; HalTcl1RingMsi1Data: $6E4;
     HalTcl2RingBaseLsb: $6EC; HalTclRingBaseLsb: $79C; HalTcl1RingMsi1BaseLsbOffset: $48;
     HalTcl1RingMsi1BaseMsbOffset: $4C; HalTcl1RingMsi1DataOffset: $50; HalTcl1RingBaseMsbOffset: $4;
     HalTcl1RingIdOffset: $8; HalTcl1RingConsrIntSetupIx0Offset: $30; HalTcl1RingConsrIntSetupIx1Offset: $34;
     HalTcl1RingTpAddrLsbOffset: $1C; HalTcl1RingTpAddrMsbOffset: $20; HalTcl1RingMiscOffset: $10;
     HalTclStatusRingBaseLsb: $8A4; HalReo1MiscCtl: $0; HalReo1RingBaseLsb: $1EC; HalReo1RingBaseMsb: $1F0;
     HalReo1RingId: $1F4; HalReo1RingMisc: $1FC; HalReo1RingHpAddrLsb: $200; HalReo1RingHpAddrMsb: $204;
     HalReo1RingProducerIntSetup: $210; HalReo1RingMsi1BaseLsb: $234; HalReo1RingMsi1BaseMsb: $238;
     HalReo1RingMsi1Data: $23C; HalReo2RingBaseLsb: $244; HalReo1AgingThreshIx0: $564;
     HalReo1AgingThreshIx1: $568; HalReo1AgingThreshIx2: $56C; HalReo1AgingThreshIx3: $570;
     HalReo1RingMsi1BaseLsbOffset: $48; HalReo1RingMsi1BaseMsbOffset: $4C; HalReo1RingMsi1DataOffset: $50;
     HalReo1RingBaseMsbOffset: $4; HalReo1RingIdOffset: $8; HalReo1RingProducerIntSetupOffset: $24;
     HalReo1RingHpAddrLsbOffset: $14; HalReo1RingHpAddrMsbOffset: $18; HalReo1RingMiscOffset: $10;
     HalReo1RingHp: $3028; HalReo1RingTp: $302C; HalReo2RingHp: $3030; HalReo1RingTpOffset: $4;
     HalReoTclRingBaseLsb: $3FC; HalReoTclRingHp: $3058; HalReoCmdRingBaseLsb: $E4; HalReoCmdHp: $3010;
     HalSw2reoRingBaseLsb: $13C; HalSw2reoRingHp: $3018; HalReoStatusRingBaseLsb: $504; HalReoStatusHp: $3070;
     HalWbmIdleLinkRingBaseLsb: $874; HalWbmIdleLinkRingMiscAddr: $884; HalWbmReleaseRingBaseLsb: $1EC;
     HalWbm0ReleaseRingBaseLsb: $924; HalWbm1ReleaseRingBaseLsb: $97C; Ath11kCeOffset: $0));

implementation

end.
