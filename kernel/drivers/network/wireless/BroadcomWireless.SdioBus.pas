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
  brcmfmac's SDIO bus (Linux 7.3.7's brcmfmac/bcmsdh.c and sdio.c).

  bcmsdh.c: the backplane window (SBADDRLOW/MID/HIGH, 32K windows), the
  32-bit register reads and writes through function 1 with the 2/4-byte
  access flag, RAM reads and writes in window-sized pieces, frames read
  from and written to function 2 at chipcommon's address (rounded up to
  4 bytes; function 2 reads at a fixed FIFO address, readsb), the abort
  through CCCR ABORT, the function 1 and 2 block sizes (64; 512, or the
  4373's 256, the 4329's 128, the 435x's 256) and function 2's enable
  timeout of 3 seconds, and the in-band interrupt on functions 1 and 2.

  sdio.c: the probe (ChipClkCSR forced to ALP request with hardware
  clock requests off and read back, the chip attached through the
  backplane with the ALP wait of buscoreprep, KSO enabled on SDIO core
  revision 12 or later, the card control's WLAN reset, the PMU's
  resource reload, function 2 off, the clock down to SD only), the
  download (code at the RAM base, NVRAM at the RAM's end, the ARM made
  active with the reset vector of the code's first word after the SDIO
  core's interrupts are cleared and the vector written at 0), the bring
  up after it (HT forced, the SDPCM protocol version 4 in the to-SB
  mailbox data, function 2 enabled, the host interrupt mask, the 43455's
  and other chips' F2 watermark and MESBUSYCTRL, save and restore set up
  where the chip has it (wake-up control, CMD14 card capabilities, HT
  forced) or the clock put back), and the data path: the SDPCM frame
  header (the hardware's length and its complement; the software's
  sequence, channel, next length, data offset, flow control bits and
  the transmit window), the receive loop (a 64-byte first read, the
  control, event, data and glom channels, the next frame's length read
  ahead, the superframe descriptor and its subframes read in one go as
  without scatter-gather, rxfail's terminate, NAK and skip), the
  mailbox (NAK handled, device and firmware ready with the version
  check, the flow control bits, the firmware halt), the credit window
  (tx_max from each header; control needs one credit, data keeps two
  for a pending control frame), transmit with the block roundup of 512
  and 4-byte head alignment, and the DPC of brcmf_sdio_dpc.

  Not done: transmit glomming and scatter-gather (the host has no
  scatter lists, so Linux would not use them either: sg_support is the
  host's max_segs), the idle clock stop and the bus sleep (the clock
  stays up while the interface is up), the out-of-band interrupt (no
  Pi names one), the firmware console and the forensic dumps, the
  drive strength tables (4330, 4334, 43143, 43362 only; nothing for
  the 43455), the ULP chips' ALP wait, and the freezer.
}
unit BroadcomWireless.SdioBus;

{$mode objfpc}

interface

uses
  Runtime.Memory,
  Drivers.Mmc.Host,
  Drivers.Mmc.Sdio,
  BroadcomWireless.Chip;

const
  SdioVendorBroadcom = $02D0;
  SdioVendorCypress = $04B4;
  SdioDevice43143 = $A887;
  SdioDevice43241 = $4324;
  SdioDevice4329 = $4329;
  SdioDevice4330 = $4330;
  SdioDevice4334 = $4334;
  SdioDevice43340 = $A94C;
  SdioDevice43341 = $A94D;
  SdioDevice43362 = $A962;
  SdioDevice43364 = $A9A4;
  SdioDevice4335_4339 = $4335;
  SdioDevice4339 = $4339;
  SdioDevice43430 = $A9A6;
  SdioDevice43439 = $A9AF;
  SdioDevice4345 = $4345;
  SdioDevice43455 = $A9BF;
  SdioDevice4354 = $4354;
  SdioDevice4356 = $4356;
  SdioDevice4359 = $4359;
  SdioDevice43751 = $AAE7;
  SdioDevice43752 = $AAE8;
  SdioDeviceCypress4373 = $4373;
  SdioDeviceCypress43012 = $A804;
  SdioDeviceCypress89359 = $4355;
  SdioDeviceCypress43439Cypress = $BD3D;

  { sdio.h: function 1's registers. }
  SbsdioWatermark = $10008;
  SbsdioDeviceControl = $10009;
  SbsdioFunction1SbAddressLow = $1000A;
  SbsdioFunction1FrameControl = $1000D;
  SbsdioFunction1ChipClockCsr = $1000E;
  SbsdioFunction1SdioPullUp = $1000F;
  SbsdioFunction1WriteFrameByteCountLow = $10019;
  SbsdioFunction1WriteFrameByteCountHigh = $1001A;
  SbsdioFunction1ReadFrameByteCountLow = $1001B;
  SbsdioFunction1ReadFrameByteCountHigh = $1001C;
  SbsdioFunction1MesBusyControl = $1001D;
  SbsdioFunction1WakeupControl = $1001E;
  SbsdioFunction1SleepCsr = $1001F;
  SbsdioFunction1WakeupHtWaitShift = 1;
  SbsdioFunction1SleepCsrKsoMask = $1;
  SbsdioFunction1SleepCsrKsoEnable = 1;
  SbsdioMesBusyControlEnable = $80;
  SbsdioSbOffsetAddressMask = $07FFF;
  SbsdioSbOffsetAddressLimit = $08000;
  SbsdioSbAccess24ByteFlag = $08000;
  SbsdioSbWindowMask = $FFFF8000;
  SdioCccrBroadcomCardCapabilities = $F0;
  SdioCccrBroadcomCardCapabilitiesCmd14Support = $02;
  SdioCccrBroadcomCardCapabilitiesCmd14Extended = $04;
  SdioCccrBroadcomCardCapabilitiesCmdNoDecode = $08;
  SdioCccrBroadcomCardControl = $F1;
  SdioCccrBroadcomCardControlWlanReset = $02;
  SdioCccrAbort = $06;

  { sdio.c. }
  SbsdioDeviceControlCaInterruptOnly = $04;
  SbsdioDeviceControlF2WatermarkEnable = $10;
  SbsdioForceAlp = $01;
  SbsdioForceHt = $02;
  SbsdioAlpAvailableRequest = $08;
  SbsdioHtAvailableRequest = $10;
  SbsdioForceHardwareClockRequestOff = $20;
  SbsdioAlpAvailable = $40;
  SbsdioHtAvailable = $80;
  SbsdioAvailableBits = SbsdioHtAvailable or SbsdioAlpAvailable;
  InitialClockControl = SbsdioForceHardwareClockRequestOff or SbsdioAlpAvailableRequest;

  { struct sdpcmd_regs. }
  SdioCoreInterruptStatus = $20;
  SdioCoreHostInterruptMask = $24;
  SdioCoreToSbMailbox = $40;
  SdioCoreToHostMailbox = $44;
  SdioCoreToSbMailboxData = $48;
  SdioCoreToHostMailboxData = $4C;

  InterruptHostMailboxMask = $000000F0;
  InterruptHostFlowControlState = $10;
  InterruptHostFlowControlChange = $20;
  InterruptHostFrameIndication = $40;
  InterruptHostHostInterrupt = $80;
  InterruptWriteOutOfSync = 1 shl 8;
  InterruptReadOutOfSync = 1 shl 9;
  InterruptSbInterrupt = 1 shl 28;
  InterruptChipActive = 1 shl 29;
  HostInterruptMask = InterruptHostMailboxMask or InterruptChipActive;

  SmbNak = 1 shl 0;
  SmbInterruptAck = 1 shl 1;
  SmbDataVersionShift = 16;
  HmbDataNakHandled = $0001;
  HmbDataDeviceReady = $0002;
  HmbDataFlowControl = $0004;
  HmbDataFirmwareReady = $0008;
  HmbDataFirmwareHalt = $0010;
  HmbDataFlowControlDataMask = $FF000000;
  HmbDataFlowControlDataShift = 24;
  HmbDataVersionMask = $00FF0000;
  HmbDataVersionShift = 16;
  SfcReadFrameTerminate = 1 shl 0;
  SfcWriteFrameTerminate = 1 shl 1;

  SdpcmProtocolVersion = 4;
  SdpcmHardwareHeaderBytes = 4;
  SdpcmSoftwareHeaderBytes = 8;
  SdpcmHeaderBytes = SdpcmHardwareHeaderBytes + SdpcmSoftwareHeaderBytes;
  SdpcmSequenceMask = $000000FF;
  SdpcmSequenceWrap = 256;
  SdpcmChannelMask = $00000F00;
  SdpcmChannelShift = 8;
  SdpcmControlChannel = 0;
  SdpcmEventChannel = 1;
  SdpcmDataChannel = 2;
  SdpcmGlomChannel = 3;
  SdpcmNextLengthMask = $00FF0000;
  SdpcmNextLengthShift = 16;
  SdpcmDataOffsetMask = $FF000000;
  SdpcmDataOffsetShift = 24;
  SdpcmFlowControlMask = $000000FF;
  SdpcmWindowMask = $0000FF00;
  SdpcmWindowShift = 8;

  FirstRead = 1 shl 6;
  MaximumReceiveData = 2048;
  MaximumHeaderRead = 1 shl 6;
  ReceiveBound = 50;
  TransmitBound = 20;
  TransmitMinimumWhileReceiving = 1;
  TransmitControlCredits = 2;
  TransmitRetries = 2;
  MaximumRoundup = 512;
  Function1BlockSize = 64;
  Function2BlockSize = 512;
  Function2BlockSize4373 = 256;
  Function2BlockSize435x = 256;
  Function2BlockSize4329 = 128;
  Function2ReadyWaitMilliseconds = 3000;
  PmuMaximumTransitionMicroseconds = 15000;
  DefaultF2Watermark = $8;
  Cypress4373F2Watermark = $40;
  Cypress43012F2Watermark = $60;
  Cypress43012MesWatermark = $50;
  Cypress4339F2Watermark = 48;
  Cypress4339MesWatermark = 80;
  Cypress43455F2Watermark = $60;
  Cypress43455MesWatermark = $50;
  Cypress435xF2Watermark = $40;
  { ALIGNMENT: 8 with 64-bit DMA addresses. }
  BusAlignment = 8;
  { core.h, bcdc.c: the largest control message (BRCMF_DCMD_MAXLEN with
    the dcmd header and ROUND_UP_MARGIN). }
  DcmdMaximumBytes = 8192;
  MaximumControlBytes = DcmdMaximumBytes + 16 + 2048;
  ControlBufferBytes = MaximumControlBytes + MaximumRoundup + SdpcmHeaderBytes + 64;
  TransmitQueueCapacity = 64;
  MaximumFrameBytes = 2048 + 64;

  ClockNone = 0;
  ClockSdOnly = 1;
  ClockPending = 2;
  ClockAvailable = 3;

  StateDown = 0;
  StateData = 1;
  StateNoMedium = 2;

type
  { What the bus hands up (core.c's brcmf_rx_frame, brcmf_rx_event). }
  TBusReceiveRoutine = procedure(Context: Pointer; Frame: PByte; Length: Integer; IsEvent: Boolean);
  { The bus thread's wake, and the waits of a control request
    (dcmd_resp_wait, ctrl_wait): until Flag^ is Wanted (True) or the
    time is up (False). }
  TBusWakeRoutine = procedure(Context: Pointer);
  TBusWaitRoutine = function(Context: Pointer; Flag: PBoolean; Wanted: Boolean; Milliseconds: LongWord): Boolean;

  TTransmitSlot = record
    Length: Integer;
    Priority: Byte;
    Bytes: array[0..MaximumFrameBytes - 1] of Byte;
  end;

  TBroadcomSdioBus = record
    Card: PSdioCard;
    Function1: PSdioFunction;
    Function2: PSdioFunction;
    DeviceId: Word;
    Chip: TBroadcomChip;
    SdioCore: PChipCore;
    CommonCore: PChipCore;
    State: Integer;
    WindowAddress: LongWord;
    ClockState: Integer;
    AlpOnly: Boolean;
    SaveRestoreEnabled: Boolean;
    BlockSize: LongWord;
    Roundup: LongWord;
    HeadAlign: LongWord;
    TransmitHeaderBytes: LongWord;
    HostInterruptMask: LongWord;
    SdpcmVersion: LongWord;
    { The SDPCM sequence state and the credit window. }
    TransmitSequence: Byte;
    TransmitMaximum: Byte;
    ReceiveSequence: Byte;
    FlowControl: Byte;
    ReceiveSkip: Boolean;
    ReceivePending: Boolean;
    { cur_read: the next frame's length learnt ahead (0: read the first
      64 bytes). }
    ReadLength: LongWord;
    ReadNextLength: LongWord;
    ReadChannel: LongWord;
    ReadDataOffset: LongWord;
    { The glom descriptor's subframe lengths (glomd). }
    GlomCount: Integer;
    GlomLengths: array[0..63] of Word;
    { Interrupt status gathered (atomic in Linux), pending interrupt. }
    InterruptStatus: PtrUInt;
    InterruptPending: PtrUInt;
    FlowControlState: Boolean;
    DpcTriggered: Boolean;
    FirmwareHalted: Boolean;
    { The control frame waiting for the DPC (ctrl_frame_stat). }
    ControlFramePending: Boolean;
    ControlFrameError: LongInt;
    ControlFrame: PByte;
    ControlFrameLength: LongWord;
    { The control response (rxctl). }
    ControlResponseReady: Boolean;
    ControlResponseLength: LongWord;
    ControlResponse: array[0..ControlBufferBytes - 1] of Byte;
    ControlTransmit: array[0..ControlBufferBytes - 1] of Byte;
    Header: array[0..MaximumHeaderRead + 15] of Byte;
    ReceiveBuffer: array[0..65535] of Byte;
    { One producer (SdioBusSendData) moves the tail, the DPC the head. }
    TransmitHead: LongWord;
    TransmitTail: LongWord;
    TransmitQueue: array[0..TransmitQueueCapacity - 1] of TTransmitSlot;
    Receive: TBusReceiveRoutine;
    Wake: TBusWakeRoutine;
    Wait: TBusWaitRoutine;
    UpperContext: Pointer;
    { Counters. }
    ReceiveFailures: LongWord;
    TransmitFailures: LongWord;
    FramesReceived: LongWord;
    FramesSent: LongWord;
    { Why the last step failed. }
    Failure: PChar;
  end;
  PBroadcomSdioBus = ^TBroadcomSdioBus;

{ brcmf_ops_sdio_probe's function 2 part with brcmf_sdiod_probe and
  brcmf_sdio_probe up to the firmware request: 0 or a negative errno. }
function ProbeSdioBus(Bus: PBroadcomSdioBus; Function2: PSdioFunction): LongInt;
{ brcmf_sdio_firmware_callback's download and bring-up, to the
  interrupt registered: 0 or a negative errno. }
function StartSdioBus(Bus: PBroadcomSdioBus; Code: PByte; CodeLength: LongWord; Nvram: PByte;
  NvramLength: LongWord): LongInt;
{ brcmf_sdio_bus_preinit's buffer and header part (the iovars are the
  caller's). }
procedure PreinitializeSdioBus(Bus: PBroadcomSdioBus);
{ brcmf_sdio_bus_stop: function 2 off, the clock down, interrupts
  released. }
procedure StopSdioBus(Bus: PBroadcomSdioBus);
{ brcmf_sdio_dpc with the host claimed by it. }
procedure RunSdioBusDpc(Bus: PBroadcomSdioBus);
{ brcmf_sdio_isr from the in-band handler (the host claimed by the
  interrupt worker). }
procedure SdioBusInterrupt(Bus: PBroadcomSdioBus);
{ The watchdog's poll (brcmf_sdio_bus_watchdog without the idle clock
  stop): the interrupt status read as if the interrupt came. }
procedure PollSdioBus(Bus: PBroadcomSdioBus);
{ brcmf_sdio_bus_txctl: the frame (room for the SDPCM header before
  Frame is not needed: it is copied); 0 or a negative errno. }
function SdioBusSendControl(Bus: PBroadcomSdioBus; Frame: PByte; Length: LongWord): LongInt;
{ brcmf_sdio_bus_rxctl: the response's length, or a negative errno. }
function SdioBusReceiveControl(Bus: PBroadcomSdioBus; Buffer: PByte; Capacity: LongWord): LongInt;
{ brcmf_sdio_bus_txdata: queued (False: the queue is full). }
function SdioBusSendData(Bus: PBroadcomSdioBus; Frame: PByte; Length: Integer; Priority: Byte): Boolean;
{ brcmf_sdiod_readl, writel (the host claimed). }
function SdioBusRead32(Bus: PBroadcomSdioBus; Address: LongWord; out Error: LongInt): LongWord;
procedure SdioBusWrite32(Bus: PBroadcomSdioBus; Address, Value: LongWord; out Error: LongInt);
{ brcmf_sdiod_ramrw (claims the host). }
function SdioBusRamReadWrite(Bus: PBroadcomSdioBus; Write: Boolean; Address: LongWord; Data: PByte;
  Size: LongWord): LongInt;

implementation

uses
  Runtime.Atomic,
  BroadcomWireless.Platform;

{ --- bcmsdh.c ------------------------------------------------------------------------------------- }

function SetBackplaneWindow(Bus: PBroadcomSdioBus; Address: LongWord): LongInt;
var
  Bar, Value: LongWord;
  Index: Integer;
begin
  Result := 0;
  Bar := Address and SbsdioSbWindowMask;
  if Bar = Bus^.WindowAddress then
    Exit;
  Value := Bar shr 8;
  for Index := 0 to 2 do
  begin
    SdioWriteByte(Bus^.Function1, Value and $FF, SbsdioFunction1SbAddressLow + LongWord(Index), Result);
    if Result <> 0 then
      Exit;
    Value := Value shr 8;
  end;
  Bus^.WindowAddress := Bar;
end;

function ReadByte(Bus: PBroadcomSdioBus; Address: LongWord; out Error: LongInt): Byte;
begin
  Result := SdioReadByte(Bus^.Function1, Address, Error);
end;

procedure WriteByte(Bus: PBroadcomSdioBus; Address: LongWord; Value: Byte; out Error: LongInt);
begin
  SdioWriteByte(Bus^.Function1, Value, Address, Error);
end;

function SdioBusRead32(Bus: PBroadcomSdioBus; Address: LongWord; out Error: LongInt): LongWord;
begin
  Result := 0;
  Error := SetBackplaneWindow(Bus, Address);
  if Error <> 0 then
    Exit;
  Result := SdioReadLong(Bus^.Function1, (Address and SbsdioSbOffsetAddressMask) or SbsdioSbAccess24ByteFlag, Error);
end;

procedure SdioBusWrite32(Bus: PBroadcomSdioBus; Address, Value: LongWord; out Error: LongInt);
begin
  Error := SetBackplaneWindow(Bus, Address);
  if Error <> 0 then
    Exit;
  SdioWriteLong(Bus^.Function1, Value, (Address and SbsdioSbOffsetAddressMask) or SbsdioSbAccess24ByteFlag, Error);
end;

procedure NoteNoMedium(Bus: PBroadcomSdioBus; Error: LongInt);
begin
  if Error = SdioErrorNoMedium then
    Bus^.State := StateNoMedium;
end;

{ brcmf_sdiod_skbuff_read/write: the length rounded up to 4. }
function TransferFrame(Bus: PBroadcomSdioBus; Func: PSdioFunction; Write: Boolean; Address: LongWord; Data: PByte;
  Length: LongWord): LongInt;
begin
  Length := (Length + 3) and not LongWord(3);
  if Write then
    Result := SdioMemcpyToIo(Func, Address, Data, Length)
  else if Func^.Number = 2 then
    Result := SdioReadsb(Func, Data, Address, Length)
  else
    Result := SdioMemcpyFromIo(Func, Data, Address, Length);
  NoteNoMedium(Bus, Result);
end;

function Function2Address(Bus: PBroadcomSdioBus; out Address: LongWord): LongInt;
begin
  Address := Bus^.CommonCore^.Base;
  Result := SetBackplaneWindow(Bus, Address);
  Address := (Address and SbsdioSbOffsetAddressMask) or SbsdioSbAccess24ByteFlag;
end;

function ReceiveBuffer(Bus: PBroadcomSdioBus; Buffer: PByte; Length: LongWord): LongInt;
var
  Address: LongWord;
begin
  Result := Function2Address(Bus, Address);
  if Result = 0 then
    Result := TransferFrame(Bus, Bus^.Function2, False, Address, Buffer, Length);
end;

function SendBuffer(Bus: PBroadcomSdioBus; Buffer: PByte; Length: LongWord): LongInt;
var
  Address: LongWord;
begin
  Result := Function2Address(Bus, Address);
  if Result = 0 then
    Result := TransferFrame(Bus, Bus^.Function2, True, Address, Buffer, Length);
end;

function SdioBusRamReadWrite(Bus: PBroadcomSdioBus; Write: Boolean; Address: LongWord; Data: PByte;
  Size: LongWord): LongInt;
var
  Offset, Piece: LongWord;
begin
  Result := 0;
  Offset := Address and SbsdioSbOffsetAddressMask;
  if ((Offset + Size) and SbsdioSbWindowMask) <> 0 then
    Piece := SbsdioSbOffsetAddressLimit - Offset
  else
    Piece := Size;
  ClaimMmcHost(Bus^.Card^.Host);
  while Size > 0 do
  begin
    Result := SetBackplaneWindow(Bus, Address);
    if Result <> 0 then
      Break;
    Offset := (Offset and SbsdioSbOffsetAddressMask) or SbsdioSbAccess24ByteFlag;
    Result := TransferFrame(Bus, Bus^.Function1, Write, Offset, Data, Piece);
    if Result <> 0 then
    begin
      Bus^.Failure := 'membytes transfer failed';
      Break;
    end;
    Dec(Size, Piece);
    if Size > 0 then
    begin
      Inc(Data, Piece);
      Inc(Address, Piece);
      Offset := 0;
      if Size > SbsdioSbOffsetAddressLimit then
        Piece := SbsdioSbOffsetAddressLimit
      else
        Piece := Size;
    end;
  end;
  ReleaseMmcHost(Bus^.Card^.Host);
end;

procedure Abort(Bus: PBroadcomSdioBus; Func: PSdioFunction);
var
  Error: LongInt;
begin
  SdioFunction0WriteByte(Bus^.Function2, Func^.Number, SdioCccrAbort, Error);
end;

{ --- Chip access for chip.c ---------------------------------------------------------------------------- }

function BusRead32(Context: Pointer; Address: LongWord): LongWord;
var
  Error: LongInt;
begin
  Result := SdioBusRead32(PBroadcomSdioBus(Context), Address, Error);
  { The 4339 says it is a 4335 (brcmf_sdio_buscore_read32). }
  if (Address = SiEnumBaseDefault + ChipCommonChipId) and
    ((PBroadcomSdioBus(Context)^.DeviceId = SdioDevice4339) or
    (PBroadcomSdioBus(Context)^.DeviceId = SdioDevice4335_4339)) and
    (((Result and ChipRevisionMask) shr ChipRevisionShift) >= 2) then
    Result := (Result and not LongWord(ChipIdMask)) or ChipBcm4339;
end;

procedure BusWrite32(Context: Pointer; Address, Value: LongWord);
var
  Error: LongInt;
begin
  SdioBusWrite32(PBroadcomSdioBus(Context), Address, Value, Error);
end;

{ brcmf_sdio_buscoreprep. }
function BusPrepare(Context: Pointer): LongInt;
var
  Bus: PBroadcomSdioBus;
  Error: LongInt;
  Value, Wanted: Byte;
  Waited: LongWord;
begin
  Bus := PBroadcomSdioBus(Context);
  Wanted := SbsdioForceHardwareClockRequestOff or SbsdioAlpAvailableRequest;
  WriteByte(Bus, SbsdioFunction1ChipClockCsr, Wanted, Error);
  if Error <> 0 then
    Exit(Error);
  Value := ReadByte(Bus, SbsdioFunction1ChipClockCsr, Error);
  if (Value and not SbsdioAvailableBits) <> Wanted then
    Exit(-13);
  Waited := 0;
  while ((Value and SbsdioAvailableBits) = 0) and (Waited < PmuMaximumTransitionMicroseconds) do
  begin
    MicrosecondDelay(10);
    Inc(Waited, 10);
    Value := ReadByte(Bus, SbsdioFunction1ChipClockCsr, Error);
  end;
  if (Value and SbsdioAvailableBits) = 0 then
    Exit(-16);
  WriteByte(Bus, SbsdioFunction1ChipClockCsr, SbsdioForceHardwareClockRequestOff or SbsdioForceAlp, Error);
  MicrosecondDelay(65);
  WriteByte(Bus, SbsdioFunction1SdioPullUp, 0, Error);
  Result := 0;
end;

{ brcmf_sdio_buscore_activate. }
procedure BusActivate(Context: Pointer; ResetVector: LongWord);
var
  Bus: PBroadcomSdioBus;
  Error: LongInt;
  Vector: array[0..3] of Byte;
begin
  Bus := PBroadcomSdioBus(Context);
  SdioBusWrite32(Bus, Bus^.SdioCore^.Base + SdioCoreInterruptStatus, $FFFFFFFF, Error);
  if ResetVector <> 0 then
  begin
    Vector[0] := ResetVector and $FF;
    Vector[1] := (ResetVector shr 8) and $FF;
    Vector[2] := (ResetVector shr 16) and $FF;
    Vector[3] := ResetVector shr 24;
    { The host is claimed already: brcmf_sdiod_ramrw claims again, which
      Linux allows to the claimer. }
    Error := SetBackplaneWindow(Bus, 0);
    if Error = 0 then
      TransferFrame(Bus, Bus^.Function1, True, SbsdioSbAccess24ByteFlag, @Vector[0], 4);
  end;
end;

{ --- Clocks ---------------------------------------------------------------------------------------- }

function HtClock(Bus: PBroadcomSdioBus; IsOn: Boolean): LongInt;
var
  Request, Value: Byte;
  Error: LongInt;
  Deadline: QWord;
  function Available: Boolean;
  begin
    if Bus^.AlpOnly then
      Result := (Value and SbsdioAvailableBits) <> 0
    else
      Result := (Value and SbsdioAvailableBits) = SbsdioAvailableBits;
  end;
begin
  Result := 0;
  if Bus^.SaveRestoreEnabled then
  begin
    if IsOn then
      Bus^.ClockState := ClockAvailable
    else
      Bus^.ClockState := ClockSdOnly;
    Exit;
  end;
  if IsOn then
  begin
    if Bus^.AlpOnly then
      Request := SbsdioAlpAvailableRequest
    else
      Request := SbsdioHtAvailableRequest;
    WriteByte(Bus, SbsdioFunction1ChipClockCsr, Request, Error);
    if Error <> 0 then
    begin
      Bus^.Failure := 'HT Avail request error';
      Exit(-52);
    end;
    Value := ReadByte(Bus, SbsdioFunction1ChipClockCsr, Error);
    if Error <> 0 then
    begin
      Bus^.Failure := 'HT Avail read error';
      Exit(-52);
    end;
    Deadline := BroadcomUptimeMilliseconds + PmuMaximumTransitionMicroseconds div 1000;
    while not Available do
    begin
      Value := ReadByte(Bus, SbsdioFunction1ChipClockCsr, Error);
      if BroadcomUptimeMilliseconds > Deadline then
        Break;
      BroadcomSleepMilliseconds(5);
    end;
    if Error <> 0 then
    begin
      Bus^.Failure := 'HT Avail request error';
      Exit(-52);
    end;
    if not Available then
    begin
      Bus^.Failure := 'HT Avail timeout';
      Exit(-52);
    end;
    Bus^.ClockState := ClockAvailable;
  end
  else
  begin
    Bus^.ClockState := ClockSdOnly;
    WriteByte(Bus, SbsdioFunction1ChipClockCsr, 0, Error);
    if Error <> 0 then
      Exit(-52);
  end;
end;

procedure ClockControl(Bus: PBroadcomSdioBus; Target: Integer);
begin
  if Bus^.ClockState = Target then
    Exit;
  case Target of
    ClockAvailable:
      begin
        if Bus^.ClockState = ClockNone then
          Bus^.ClockState := ClockSdOnly;
        HtClock(Bus, True);
      end;
    ClockSdOnly:
      if Bus^.ClockState = ClockNone then
        Bus^.ClockState := ClockSdOnly
      else if Bus^.ClockState = ClockAvailable then
        HtClock(Bus, False);
    ClockNone:
      begin
        if Bus^.ClockState = ClockAvailable then
          HtClock(Bus, False);
        Bus^.ClockState := ClockNone;
      end;
  end;
end;

{ --- Probe ------------------------------------------------------------------------------------------- }

function KsoInitialize(Bus: PBroadcomSdioBus): LongInt;
var
  Value: Byte;
begin
  Result := 0;
  if Bus^.SdioCore^.Revision < 12 then
    Exit;
  Value := ReadByte(Bus, SbsdioFunction1SleepCsr, Result);
  if Result <> 0 then
    Exit;
  if (Value and SbsdioFunction1SleepCsrKsoMask) = 0 then
  begin
    Value := Value or SbsdioFunction1SleepCsrKsoEnable;
    WriteByte(Bus, SbsdioFunction1SleepCsr, Value, Result);
  end;
end;

function ProbeAttach(Bus: PBroadcomSdioBus): LongInt;
var
  Operations: TChipBusOperations;
  Error: LongInt;
  Value: LongWord;
  ClockValue: Byte;
  Pmu: PChipCore;
begin
  Result := -52;
  ClaimMmcHost(Bus^.Card^.Host);
  WriteByte(Bus, SbsdioFunction1ChipClockCsr, InitialClockControl, Error);
  ClockValue := 0;
  if Error = 0 then
    ClockValue := ReadByte(Bus, SbsdioFunction1ChipClockCsr, Error);
  if (Error <> 0) or ((ClockValue and not SbsdioAvailableBits) <> InitialClockControl) then
  begin
    Bus^.Failure := 'ChipClkCSR access failed (the card does not take function 1 writes)';
    ReleaseMmcHost(Bus^.Card^.Host);
    Exit;
  end;
  Operations.Context := Bus;
  Operations.Read32 := @BusRead32;
  Operations.Write32 := @BusWrite32;
  Operations.Prepare := @BusPrepare;
  Operations.Activate := @BusActivate;
  if AttachChip(Bus^.Chip, Operations, Bus^.DeviceId) < 0 then
  begin
    Bus^.Failure := Bus^.Chip.Failure;
    ReleaseMmcHost(Bus^.Card^.Host);
    Exit;
  end;
  Bus^.SdioCore := FindChipCore(Bus^.Chip, CoreSdioDevice);
  Bus^.CommonCore := FindChipCore(Bus^.Chip, CoreChipCommon);
  if (Bus^.SdioCore = nil) or (Bus^.CommonCore = nil) then
  begin
    Bus^.Failure := 'no SDIO device or chipcommon core';
    ReleaseMmcHost(Bus^.Card^.Host);
    Exit;
  end;
  Bus^.HeadAlign := BusAlignment;
  if KsoInitialize(Bus) <> 0 then
  begin
    Bus^.Failure := 'error enabling KSO';
    ReleaseMmcHost(Bus^.Card^.Host);
    Exit;
  end;
  { Card control: an SDIO card reset resets the WLAN backplane. }
  Value := SdioFunction0ReadByte(Bus^.Function2, SdioCccrBroadcomCardControl, Error);
  if Error = 0 then
    SdioFunction0WriteByte(Bus^.Function2, Value or SdioCccrBroadcomCardControlWlanReset,
      SdioCccrBroadcomCardControl, Error);
  if Error = 0 then
  begin
    Pmu := ChipPmuCore(Bus^.Chip);
    Value := SdioBusRead32(Bus, Pmu^.Base + ChipCommonPmuControl, Error);
    if Error = 0 then
      SdioBusWrite32(Bus, Pmu^.Base + ChipCommonPmuControl, Value or (PmuControlResourceReload shl
        PmuControlResourceShift), Error);
  end;
  ReleaseMmcHost(Bus^.Card^.Host);
  if Error <> 0 then
  begin
    Bus^.Failure := 'card control or PMU control access failed';
    Exit;
  end;
  Result := 0;
end;

function ProbeSdioBus(Bus: PBroadcomSdioBus; Function2: PSdioFunction): LongInt;
var
  BlockSize: LongWord;
  Error: LongInt;
begin
  Bus^.Card := Function2^.Card;
  Bus^.Function1 := @Function2^.Card^.Functions[1];
  Bus^.Function2 := Function2;
  Bus^.DeviceId := Function2^.Device;
  Bus^.Card^.LenientFunction0 := True;
  Bus^.State := StateDown;
  Bus^.WindowAddress := 0;
  ClaimMmcHost(Bus^.Card^.Host);
  Result := SdioSetBlockSize(Bus^.Function1, Function1BlockSize);
  if Result <> 0 then
  begin
    ReleaseMmcHost(Bus^.Card^.Host);
    Bus^.Failure := 'Failed to set F1 blocksize';
    Exit;
  end;
  case Function2^.Device of
    SdioDevice43752, SdioDeviceCypress4373:
      BlockSize := Function2BlockSize4373;
    SdioDevice4359, SdioDevice4354, SdioDevice4356:
      BlockSize := Function2BlockSize435x;
    SdioDevice4329:
      BlockSize := Function2BlockSize4329;
  else
    BlockSize := Function2BlockSize;
  end;
  Result := SdioSetBlockSize(Function2, BlockSize);
  if Result <> 0 then
  begin
    ReleaseMmcHost(Bus^.Card^.Host);
    Bus^.Failure := 'Failed to set F2 blocksize';
    Exit;
  end;
  Function2^.EnableTimeoutMilliseconds := Function2ReadyWaitMilliseconds;
  Result := SdioEnableFunction(Bus^.Function1);
  ReleaseMmcHost(Bus^.Card^.Host);
  if Result <> 0 then
  begin
    Bus^.Failure := 'Failed to enable F1';
    Exit;
  end;
  { brcmf_sdio_probe. }
  Bus^.TransmitSequence := SdpcmSequenceWrap - 1;
  Result := ProbeAttach(Bus);
  if Result <> 0 then
    Exit;
  Bus^.TransmitHeaderBytes := SdpcmHardwareHeaderBytes + SdpcmSoftwareHeaderBytes;
  Bus^.BlockSize := Function2^.CurrentBlockSize;
  Bus^.Roundup := Bus^.BlockSize;
  if Bus^.Roundup > MaximumRoundup then
    Bus^.Roundup := MaximumRoundup;
  ClaimMmcHost(Bus^.Card^.Host);
  SdioDisableFunction(Function2);
  WriteByte(Bus, SbsdioFunction1ChipClockCsr, 0, Error);
  ReleaseMmcHost(Bus^.Card^.Host);
  Bus^.ClockState := ClockSdOnly;
  Result := 0;
end;

{ --- Download and bring-up ------------------------------------------------------------------------- }

procedure InBandInterrupt(Func: PSdioFunction);
begin
  if Func^.DriverContext <> nil then
    SdioBusInterrupt(PBroadcomSdioBus(Func^.DriverContext));
end;

procedure Function2Interrupt(Func: PSdioFunction);
begin
end;

{ brcmf_sdio_sr_init. }
procedure SaveRestoreInitialize(Bus: PBroadcomSdioBus);
var
  Value, CardCapabilities: Byte;
  Error: LongInt;
begin
  if (Bus^.Chip.Chip = ChipBcm43751) or (Bus^.Chip.Chip = ChipBcm43752) or (Bus^.Chip.Chip = ChipCypress43012) then
    CardCapabilities := SdioCccrBroadcomCardCapabilitiesCmdNoDecode
  else
    CardCapabilities := SdioCccrBroadcomCardCapabilitiesCmd14Support or SdioCccrBroadcomCardCapabilitiesCmd14Extended;
  Value := ReadByte(Bus, SbsdioFunction1WakeupControl, Error);
  if Error <> 0 then
    Exit;
  WriteByte(Bus, SbsdioFunction1WakeupControl, Value or (1 shl SbsdioFunction1WakeupHtWaitShift), Error);
  if Error <> 0 then
    Exit;
  SdioFunction0WriteByte(Bus^.Function2, CardCapabilities, SdioCccrBroadcomCardCapabilities, Error);
  if Error <> 0 then
    Exit;
  WriteByte(Bus, SbsdioFunction1ChipClockCsr, SbsdioForceHt, Error);
  if Error <> 0 then
    Exit;
  Bus^.SaveRestoreEnabled := True;
end;

procedure SetWatermark(Bus: PBroadcomSdioBus; Watermark, MesBusy: Byte; out Error: LongInt);
var
  Control: Byte;
begin
  WriteByte(Bus, SbsdioWatermark, Watermark, Error);
  Control := ReadByte(Bus, SbsdioDeviceControl, Error);
  WriteByte(Bus, SbsdioDeviceControl, Control or SbsdioDeviceControlF2WatermarkEnable, Error);
  WriteByte(Bus, SbsdioFunction1MesBusyControl, MesBusy, Error);
end;

function StartSdioBus(Bus: PBroadcomSdioBus; Code: PByte; CodeLength: LongWord; Nvram: PByte;
  NvramLength: LongWord): LongInt;
var
  ResetVector: LongWord;
  SavedClock: Byte;
  Error: LongInt;
begin
  { brcmf_sdio_download_firmware, with alp_only. }
  Bus^.AlpOnly := True;
  ClaimMmcHost(Bus^.Card^.Host);
  ClockControl(Bus, ClockAvailable);
  ReleaseMmcHost(Bus^.Card^.Host);
  ResetVector := Code[0] or (LongWord(Code[1]) shl 8) or (LongWord(Code[2]) shl 16) or (LongWord(Code[3]) shl 24);
  Result := SdioBusRamReadWrite(Bus, True, Bus^.Chip.RamBase, Code, CodeLength);
  if Result <> 0 then
  begin
    Bus^.Failure := 'dongle image file download failed';
    Exit;
  end;
  Result := SdioBusRamReadWrite(Bus, True, Bus^.Chip.RamSize - NvramLength + Bus^.Chip.RamBase, Nvram, NvramLength);
  if Result <> 0 then
  begin
    Bus^.Failure := 'dongle nvram file download failed';
    Exit;
  end;
  ClaimMmcHost(Bus^.Card^.Host);
  if not SetChipActive(Bus^.Chip, ResetVector) then
  begin
    ClockControl(Bus, ClockSdOnly);
    ReleaseMmcHost(Bus^.Card^.Host);
    Bus^.Failure := 'error getting out of ARM core reset';
    Exit(-5);
  end;
  ClockControl(Bus, ClockSdOnly);
  Bus^.AlpOnly := False;
  { The bring-up of brcmf_sdio_firmware_callback. }
  ClockControl(Bus, ClockAvailable);
  if Bus^.ClockState <> ClockAvailable then
  begin
    ReleaseMmcHost(Bus^.Card^.Host);
    Bus^.Failure := 'no HT clock after the download (the firmware did not start)';
    Exit(-52);
  end;
  SavedClock := ReadByte(Bus, SbsdioFunction1ChipClockCsr, Error);
  if Error = 0 then
    WriteByte(Bus, SbsdioFunction1ChipClockCsr, SavedClock or SbsdioForceHt, Error);
  if Error <> 0 then
  begin
    ReleaseMmcHost(Bus^.Card^.Host);
    Bus^.Failure := 'Failed to force clock for F2';
    Exit(Error);
  end;
  SdioBusWrite32(Bus, Bus^.SdioCore^.Base + SdioCoreToSbMailboxData, SdpcmProtocolVersion shl SmbDataVersionShift,
    Error);
  Result := SdioEnableFunction(Bus^.Function2);
  if Result <> 0 then
  begin
    SdioDisableFunction(Bus^.Function2);
    ReleaseMmcHost(Bus^.Card^.Host);
    Bus^.Failure := 'function 2 did not become ready (the firmware did not come up)';
    Exit;
  end;
  Bus^.HostInterruptMask := HostInterruptMask;
  SdioBusWrite32(Bus, Bus^.SdioCore^.Base + SdioCoreHostInterruptMask, Bus^.HostInterruptMask, Error);
  case Bus^.DeviceId of
    SdioDevice43751, SdioDevice43752, SdioDeviceCypress4373:
      SetWatermark(Bus, Cypress4373F2Watermark, Cypress4373F2Watermark or SbsdioMesBusyControlEnable, Error);
    SdioDeviceCypress43012:
      SetWatermark(Bus, Cypress43012F2Watermark, Cypress43012MesWatermark or SbsdioMesBusyControlEnable, Error);
    SdioDevice4329, SdioDevice4339:
      SetWatermark(Bus, Cypress4339F2Watermark, Cypress4339MesWatermark or SbsdioMesBusyControlEnable, Error);
    SdioDevice43455:
      SetWatermark(Bus, Cypress43455F2Watermark, Cypress43455MesWatermark or SbsdioMesBusyControlEnable, Error);
    SdioDevice4359, SdioDevice4354, SdioDevice4356:
      SetWatermark(Bus, Cypress435xF2Watermark, Cypress435xF2Watermark or SbsdioMesBusyControlEnable, Error);
  else
    WriteByte(Bus, SbsdioWatermark, DefaultF2Watermark, Error);
  end;
  if ChipSaveRestoreCapable(Bus^.Chip) then
    SaveRestoreInitialize(Bus)
  else
    WriteByte(Bus, SbsdioFunction1ChipClockCsr, SavedClock, Error);
  if Error = 0 then
  begin
    Bus^.State := StateData;
    { brcmf_sdiod_intr_register, in-band. }
    Bus^.Function1^.DriverContext := Bus;
    Error := SdioClaimInterrupt(Bus^.Function1, @InBandInterrupt);
    if Error = 0 then
      Error := SdioClaimInterrupt(Bus^.Function2, @Function2Interrupt);
  end;
  if Error <> 0 then
  begin
    ClockControl(Bus, ClockNone);
    ReleaseMmcHost(Bus^.Card^.Host);
    Bus^.Failure := 'the bus could not be brought up after the download';
    Exit(Error);
  end;
  ReleaseMmcHost(Bus^.Card^.Host);
  Result := 0;
end;

procedure PreinitializeSdioBus(Bus: PBroadcomSdioBus);
begin
  Bus^.TransmitHeaderBytes := SdpcmHardwareHeaderBytes + SdpcmSoftwareHeaderBytes;
end;

procedure StopSdioBus(Bus: PBroadcomSdioBus);
var
  Error: LongInt;
begin
  ClaimMmcHost(Bus^.Card^.Host);
  if Bus^.State = StateData then
  begin
    SdioReleaseInterrupt(Bus^.Function2);
    SdioReleaseInterrupt(Bus^.Function1);
    Bus^.Function1^.DriverContext := nil;
    SdioBusWrite32(Bus, Bus^.SdioCore^.Base + SdioCoreHostInterruptMask, 0, Error);
    WriteByte(Bus, SbsdioDeviceControl, 0, Error);
    SdioDisableFunction(Bus^.Function2);
    ClockControl(Bus, ClockNone);
  end;
  Bus^.State := StateDown;
  ReleaseMmcHost(Bus^.Card^.Host);
end;

{ --- Frames ------------------------------------------------------------------------------------------ }

function GetLe16(Bytes: PByte): Word; inline;
begin
  Result := Bytes[0] or (Word(Bytes[1]) shl 8);
end;

function GetLe32(Bytes: PByte): LongWord; inline;
begin
  Result := Bytes[0] or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or (LongWord(Bytes[3]) shl 24);
end;

procedure PutLe32(Bytes: PByte; Value: LongWord); inline;
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := (Value shr 8) and $FF;
  Bytes[2] := (Value shr 16) and $FF;
  Bytes[3] := Value shr 24;
end;

function RoundUp(Value, Unit_: LongWord): LongWord; inline;
begin
  Result := ((Value + Unit_ - 1) div Unit_) * Unit_;
end;

procedure ReceiveFail(Bus: PBroadcomSdioBus; DoAbort, Retransmit: Boolean);
var
  Retries: LongWord;
  High, Low: Byte;
  Error: LongInt;
begin
  Inc(Bus^.ReceiveFailures);
  if DoAbort then
    Abort(Bus, Bus^.Function2);
  WriteByte(Bus, SbsdioFunction1FrameControl, SfcReadFrameTerminate, Error);
  Retries := $FFFF;
  while Retries > 0 do
  begin
    High := ReadByte(Bus, SbsdioFunction1ReadFrameByteCountHigh, Error);
    Low := ReadByte(Bus, SbsdioFunction1ReadFrameByteCountLow, Error);
    if (High = 0) and (Low = 0) then
      Break;
    Dec(Retries);
  end;
  if Retransmit then
  begin
    SdioBusWrite32(Bus, Bus^.SdioCore^.Base + SdioCoreToSbMailbox, SmbNak, Error);
    if Error = 0 then
      Bus^.ReceiveSkip := True;
  end;
  Bus^.ReadLength := 0;
end;

procedure TransmitFail(Bus: PBroadcomSdioBus);
var
  Index: Integer;
  High, Low: Byte;
  Error: LongInt;
begin
  Inc(Bus^.TransmitFailures);
  Abort(Bus, Bus^.Function2);
  WriteByte(Bus, SbsdioFunction1FrameControl, SfcWriteFrameTerminate, Error);
  for Index := 0 to 2 do
  begin
    High := ReadByte(Bus, SbsdioFunction1WriteFrameByteCountHigh, Error);
    Low := ReadByte(Bus, SbsdioFunction1WriteFrameByteCountLow, Error);
    if (High = 0) and (Low = 0) then
      Break;
  end;
end;

type
  TFrameType = (FrameNormal, FrameSuper, FrameSub);
  THeaderInfo = record
    Length: LongWord;
    Channel: LongWord;
    DataOffset: LongWord;
    NextLength: LongWord;
    Sequence: Byte;
  end;

{ brcmf_sdio_hdparse: 0, -61 (no data), or another negative errno. }
function ParseHeader(Bus: PBroadcomSdioBus; Header: PByte; var Info: THeaderInfo; Kind: TFrameType): LongInt;
var
  Length, Check: Word;
  Software: LongWord;
  Sequence, Window: Byte;
begin
  Length := GetLe16(Header);
  Check := GetLe16(Header + 2);
  if (Length or Check) = 0 then
  begin
    Bus^.ReceivePending := False;
    Exit(-61);
  end;
  if Word(not (Length xor Check)) <> 0 then
  begin
    ReceiveFail(Bus, False, False);
    Exit(-5);
  end;
  if Length < SdpcmHeaderBytes then
    Exit(-71);
  if (Kind = FrameSuper) and (RoundUp(Length, Bus^.BlockSize) <> Info.Length) then
    Exit(-71);
  if (Kind = FrameSub) and (Length > Info.Length) then
    Exit(-71);
  Info.Length := Length;
  Software := GetLe32(Header + SdpcmHardwareHeaderBytes);
  if (Kind = FrameSuper) and ((Header[SdpcmHardwareHeaderBytes + 1] and $80) <> 0) then
  begin
    Info.Length := 0;
    Exit(-22);
  end;
  Sequence := Software and SdpcmSequenceMask;
  Info.Channel := (Software and SdpcmChannelMask) shr SdpcmChannelShift;
  if (Length > MaximumReceiveData) and (Info.Channel <> SdpcmControlChannel) and (Kind <> FrameSuper) then
  begin
    ReceiveFail(Bus, False, False);
    Info.Length := 0;
    Exit(-71);
  end;
  if (Kind = FrameSuper) and (Info.Channel <> SdpcmGlomChannel) then
  begin
    Info.Length := 0;
    Exit(-22);
  end;
  if (Kind = FrameSub) and (Info.Channel <> SdpcmDataChannel) and (Info.Channel <> SdpcmEventChannel) then
  begin
    Info.Length := 0;
    Exit(-22);
  end;
  Info.DataOffset := (Software and SdpcmDataOffsetMask) shr SdpcmDataOffsetShift;
  if (Info.DataOffset < SdpcmHeaderBytes) or (Info.DataOffset > Info.Length) then
  begin
    ReceiveFail(Bus, False, False);
    Info.Length := 0;
    Exit(-6);
  end;
  if Info.Sequence <> Sequence then
    Info.Sequence := Sequence;
  if Kind = FrameSub then
    Exit(0);
  Info.NextLength := (Software and SdpcmNextLengthMask) shr SdpcmNextLengthShift;
  if (Info.NextLength shl 4) > MaximumReceiveData then
    Info.NextLength := 0;
  Software := GetLe32(Header + SdpcmHardwareHeaderBytes + 4);
  Bus^.FlowControl := Software and SdpcmFlowControlMask;
  Window := (Software and SdpcmWindowMask) shr SdpcmWindowShift;
  if Byte(Window - Bus^.TransmitSequence) > $40 then
    Window := Byte(Bus^.TransmitSequence + 2);
  Bus^.TransmitMaximum := Window;
  Result := 0;
end;

{ brcmf_sdio_hdpack without transmit glomming. }
procedure PackHeader(Header: PByte; Length: LongWord; Channel, DataOffset: LongWord; Sequence: Byte);
begin
  Header[0] := Length and $FF;
  Header[1] := (Length shr 8) and $FF;
  Header[2] := (not Length) and $FF;
  Header[3] := ((not Length) shr 8) and $FF;
  PutLe32(Header + SdpcmHardwareHeaderBytes, Sequence or ((Channel shl SdpcmChannelShift) and SdpcmChannelMask) or
    ((DataOffset shl SdpcmDataOffsetShift) and SdpcmDataOffsetMask));
  PutLe32(Header + SdpcmHardwareHeaderBytes + 4, 0);
end;

procedure Deliver(Bus: PBroadcomSdioBus; Frame: PByte; Length: LongWord; IsEvent: Boolean);
begin
  if Length = 0 then
    Exit;
  Inc(Bus^.FramesReceived);
  if Assigned(Bus^.Receive) then
    Bus^.Receive(Bus^.UpperContext, Frame, Length, IsEvent);
end;

{ brcmf_sdio_read_control. }
procedure ReadControl(Bus: PBroadcomSdioBus; Header: PByte; Length, DataOffset: LongWord);
var
  ReadLength, Pad: LongWord;
  Error: LongInt;
  Buffer: PByte;
begin
  Buffer := @Bus^.ReceiveBuffer[0];
  MoveMemory(Buffer, Header, FirstRead);
  if Length > FirstRead then
  begin
    ReadLength := Length - FirstRead;
    if (Bus^.Roundup <> 0) and (Bus^.BlockSize <> 0) and (ReadLength > Bus^.BlockSize) then
    begin
      Pad := Bus^.BlockSize - (ReadLength mod Bus^.BlockSize);
      if (Pad <= Bus^.Roundup) and (Pad < Bus^.BlockSize) and
        (Length + Pad < MaximumControlBytes + Bus^.Roundup) then
        Inc(ReadLength, Pad);
    end
    else if (ReadLength mod Bus^.HeadAlign) <> 0 then
      Inc(ReadLength, Bus^.HeadAlign - ReadLength mod Bus^.HeadAlign);
    if (ReadLength + FirstRead > MaximumControlBytes + Bus^.Roundup) or
      (Length - DataOffset > MaximumControlBytes + Bus^.Roundup) then
    begin
      ReceiveFail(Bus, False, False);
      Exit;
    end;
    Error := ReceiveBuffer(Bus, Buffer + FirstRead, ReadLength);
    if Error < 0 then
    begin
      ReceiveFail(Bus, True, True);
      Exit;
    end;
  end;
  if Bus^.ControlResponseReady then
    { The last control frame is being processed. }
    Exit;
  Bus^.ControlResponseLength := Length - DataOffset;
  MoveMemory(@Bus^.ControlResponse[0], @Buffer[DataOffset], Bus^.ControlResponseLength);
  Bus^.ControlResponseReady := True;
end;

procedure PadReadLength(Bus: PBroadcomSdioBus; var ReadLength: LongWord);
var
  Pad: LongWord;
begin
  if (Bus^.Roundup <> 0) and (Bus^.BlockSize <> 0) and (ReadLength > Bus^.BlockSize) then
  begin
    Pad := Bus^.BlockSize - (ReadLength mod Bus^.BlockSize);
    if (Pad <= Bus^.Roundup) and (Pad < Bus^.BlockSize) and (ReadLength + Pad + FirstRead < MaximumReceiveData) then
      Inc(ReadLength, Pad);
  end
  else if (ReadLength mod Bus^.HeadAlign) <> 0 then
    Inc(ReadLength, Bus^.HeadAlign - ReadLength mod Bus^.HeadAlign);
end;

{ brcmf_sdio_rxglom without scatter-gather: the descriptor's subframes
  read in one go (recv_chain's glom_skb), the superframe header checked,
  then each subframe's header (at the descriptor's offsets, the first
  after the superframe's data offset) and each handed up. }
function ReceiveGlom(Bus: PBroadcomSdioBus; Sequence: Byte): Integer;
var
  Index, Count: Integer;
  Total, Offset, Start, SubLength, DataOffset, Software: LongWord;
  Info: THeaderInfo;
  Error: LongInt;
  Frame: PByte;
  Lengths: array[0..63] of Word;
begin
  Result := 0;
  Count := Bus^.GlomCount;
  Bus^.GlomCount := 0;
  Total := 0;
  for Index := 0 to Count - 1 do
  begin
    Lengths[Index] := Bus^.GlomLengths[Index];
    Inc(Total, Lengths[Index]);
  end;
  Bus^.ReadLength := 0;
  if (Total = 0) or (Total > SizeOf(Bus^.ReceiveBuffer)) then
    Exit;
  Error := ReceiveBuffer(Bus, @Bus^.ReceiveBuffer[0], Total);
  if Error < 0 then
  begin
    ReceiveFail(Bus, True, False);
    Exit;
  end;
  Info.Sequence := Sequence;
  Info.Length := Total;
  Info.NextLength := 0;
  Error := ParseHeader(Bus, @Bus^.ReceiveBuffer[0], Info, FrameSuper);
  Bus^.ReadLength := Info.NextLength shl 4;
  if Error <> 0 then
  begin
    ReceiveFail(Bus, True, False);
    Bus^.ReadLength := 0;
    Exit;
  end;
  { Every subframe's header first, as Linux checks them all before
    handing any up. }
  Offset := 0;
  for Index := 0 to Count - 1 do
  begin
    Start := Offset;
    if Index = 0 then
      Inc(Start, Info.DataOffset);
    Frame := @Bus^.ReceiveBuffer[Start];
    Info.Length := Offset + Lengths[Index] - Start;
    Info.Sequence := Sequence;
    Inc(Sequence);
    if ParseHeader(Bus, Frame, Info, FrameSub) <> 0 then
    begin
      ReceiveFail(Bus, True, False);
      Bus^.ReadLength := 0;
      Exit(0);
    end;
    Inc(Offset, Lengths[Index]);
  end;
  Offset := 0;
  for Index := 0 to Count - 1 do
  begin
    Start := Offset;
    if Index = 0 then
      Inc(Start, Info.DataOffset);
    Frame := @Bus^.ReceiveBuffer[Start];
    SubLength := GetLe16(Frame);
    Software := GetLe32(Frame + SdpcmHardwareHeaderBytes);
    DataOffset := (Software and SdpcmDataOffsetMask) shr SdpcmDataOffsetShift;
    if SubLength > DataOffset then
      Deliver(Bus, Frame + DataOffset, SubLength - DataOffset,
        ((Software and SdpcmChannelMask) shr SdpcmChannelShift) = SdpcmEventChannel);
    Inc(Offset, Lengths[Index]);
  end;
  Result := Count;
end;

{ brcmf_sdio_readframes. }
function ReadFrames(Bus: PBroadcomSdioBus; MaximumFrames: LongWord): LongWord;
var
  Left: LongWord;
  Sequence: Byte;
  Info, Fresh: THeaderInfo;
  HeadRead, ReadLength, Count: LongWord;
  Error: LongInt;
  Frame: PByte;
  Index: Integer;
begin
  Bus^.ReceivePending := True;
  Sequence := Bus^.ReceiveSequence;
  Left := MaximumFrames;
  while not Bus^.ReceiveSkip and (Left > 0) and (Bus^.State = StateData) do
  begin
    if Bus^.GlomCount > 0 then
    begin
      Count := ReceiveGlom(Bus, Sequence);
      Sequence := Byte(Integer(Sequence) + Integer(Count) - 1);
      if Left > Count then
        Dec(Left, Count)
      else
        Left := 1;
      Sequence := Byte(Sequence + 1);
      Dec(Left);
      Continue;
    end;
    HeadRead := 0;
    Info.Sequence := Sequence;
    Info.Length := Bus^.ReadLength;
    Info.Channel := Bus^.ReadChannel;
    Info.DataOffset := Bus^.ReadDataOffset;
    Info.NextLength := 0;
    ReadLength := Info.Length;
    if Info.Length = 0 then
    begin
      Error := ReceiveBuffer(Bus, @Bus^.Header[0], FirstRead);
      if Error < 0 then
      begin
        ReceiveFail(Bus, True, True);
        Sequence := Byte(Sequence + 1);
        Dec(Left);
        Continue;
      end;
      Error := ParseHeader(Bus, @Bus^.Header[0], Info, FrameNormal);
      if Error <> 0 then
      begin
        if not Bus^.ReceivePending then
          Break;
        Sequence := Byte(Sequence + 1);
        Dec(Left);
        Continue;
      end;
      if Info.Channel = SdpcmControlChannel then
      begin
        ReadControl(Bus, @Bus^.Header[0], Info.Length, Info.DataOffset);
        Bus^.ReadLength := Info.NextLength shl 4;
        Bus^.ReadChannel := SdpcmEventChannel;
        Sequence := Byte(Sequence + 1);
        Dec(Left);
        Continue;
      end;
      if Info.Length > FirstRead then
        ReadLength := Info.Length - FirstRead
      else
        ReadLength := 0;
      HeadRead := FirstRead;
    end;
    PadReadLength(Bus, ReadLength);
    if ReadLength + HeadRead > SizeOf(Bus^.ReceiveBuffer) then
    begin
      ReceiveFail(Bus, False, True);
      Sequence := Byte(Sequence + 1);
      Dec(Left);
      Continue;
    end;
    Frame := @Bus^.ReceiveBuffer[0];
    Error := 0;
    if ReadLength > 0 then
      Error := ReceiveBuffer(Bus, Frame + HeadRead, ReadLength);
    if Error < 0 then
    begin
      ReceiveFail(Bus, True, True);
      Sequence := Byte(Sequence + 1);
      Dec(Left);
      Continue;
    end;
    if HeadRead <> 0 then
      MoveMemory(Frame, @Bus^.Header[0], HeadRead)
    else
    begin
      { The length was learnt ahead: the header is in the frame. }
      MoveMemory(@Bus^.Header[0], Frame, SdpcmHeaderBytes);
      Fresh.Sequence := Sequence;
      Fresh.Length := 0;
      if ParseHeader(Bus, @Bus^.Header[0], Fresh, FrameNormal) <> 0 then
      begin
        Bus^.ReadLength := 0;
        ReceiveFail(Bus, True, True);
        Sequence := Byte(Sequence + 1);
        Dec(Left);
        Continue;
      end;
      if Info.Length <> RoundUp(Fresh.Length, 16) then
      begin
        Bus^.ReadLength := 0;
        ReceiveFail(Bus, True, True);
        Sequence := Byte(Sequence + 1);
        Dec(Left);
        Continue;
      end;
      Info.NextLength := Fresh.NextLength;
      Info.Channel := Fresh.Channel;
      Info.DataOffset := Fresh.DataOffset;
      Info.Length := Fresh.Length;
      if Fresh.Channel = SdpcmControlChannel then
      begin
        Bus^.ReadLength := 0;
        ReceiveFail(Bus, False, True);
        Sequence := Byte(Sequence + 1);
        Dec(Left);
        Continue;
      end;
    end;
    if Info.Channel = SdpcmGlomChannel then
    begin
      if (Bus^.Header[SdpcmHardwareHeaderBytes + 1] and $80) <> 0 then
      begin
        { The descriptor: the subframes' lengths after the header. }
        Bus^.GlomCount := 0;
        Index := SdpcmHeaderBytes;
        while (Index + 1 < Integer(Info.Length)) and (Bus^.GlomCount < Length(Bus^.GlomLengths)) do
        begin
          Bus^.GlomLengths[Bus^.GlomCount] := GetLe16(@Frame[Index]);
          Inc(Bus^.GlomCount);
          Inc(Index, 2);
        end;
        { The last subframe is padded to the block (rxglom). }
        Count := 0;
        for Index := 0 to Bus^.GlomCount - 1 do
          Inc(Count, Bus^.GlomLengths[Index]);
        if Bus^.GlomCount > 0 then
          Inc(Bus^.GlomLengths[Bus^.GlomCount - 1], RoundUp(Count, Bus^.BlockSize) - Count);
      end
      else
        ReceiveFail(Bus, False, False);
      Bus^.ReadLength := Info.NextLength shl 4;
      Bus^.ReadChannel := SdpcmEventChannel;
      Sequence := Byte(Sequence + 1);
      Dec(Left);
      Continue;
    end;
    Deliver(Bus, Frame + Info.DataOffset, Info.Length - Info.DataOffset, Info.Channel = SdpcmEventChannel);
    Bus^.ReadLength := Info.NextLength shl 4;
    Bus^.ReadChannel := SdpcmEventChannel;
    Sequence := Byte(Sequence + 1);
    Dec(Left);
  end;
  Result := MaximumFrames - Left;
  if Bus^.ReceiveSkip then
    Sequence := Byte(Sequence - 1);
  Bus^.ReceiveSequence := Sequence;
end;

{ brcmf_sdio_hostmail. }
function HostMail(Bus: PBroadcomSdioBus): LongWord;
var
  Data: LongWord;
  Error: LongInt;
begin
  Result := 0;
  Data := SdioBusRead32(Bus, Bus^.SdioCore^.Base + SdioCoreToHostMailboxData, Error);
  if Error = 0 then
    SdioBusWrite32(Bus, Bus^.SdioCore^.Base + SdioCoreToSbMailbox, SmbInterruptAck, Error);
  if (Data and HmbDataFirmwareHalt) <> 0 then
    Bus^.FirmwareHalted := True;
  if (Data and HmbDataNakHandled) <> 0 then
  begin
    Bus^.ReceiveSkip := False;
    Result := Result or InterruptHostFrameIndication;
  end;
  if (Data and (HmbDataDeviceReady or HmbDataFirmwareReady)) <> 0 then
    Bus^.SdpcmVersion := (Data and HmbDataVersionMask) shr HmbDataVersionShift;
  if (Data and HmbDataFlowControl) <> 0 then
    Bus^.FlowControl := (Data and HmbDataFlowControlDataMask) shr HmbDataFlowControlDataShift;
end;

function ReadInterruptStatus(Bus: PBroadcomSdioBus): LongInt;
var
  Value: LongWord;
begin
  Value := SdioBusRead32(Bus, Bus^.SdioCore^.Base + SdioCoreInterruptStatus, Result);
  if Result <> 0 then
    Exit;
  Value := Value and Bus^.HostInterruptMask;
  Bus^.FlowControlState := (Value and InterruptHostFlowControlState) <> 0;
  if Value <> 0 then
  begin
    SdioBusWrite32(Bus, Bus^.SdioCore^.Base + SdioCoreInterruptStatus, Value, Result);
    AtomicOr(Bus^.InterruptStatus, Value);
  end;
end;

procedure SdioBusInterrupt(Bus: PBroadcomSdioBus);
begin
  if Bus^.State <> StateData then
    Exit;
  { The host is the interrupt worker's: the status is read here, as
    brcmf_sdio_isr does without in_isr. }
  ReadInterruptStatus(Bus);
  Bus^.DpcTriggered := True;
  if Assigned(Bus^.Wake) then
    Bus^.Wake(Bus^.UpperContext);
end;

procedure PollSdioBus(Bus: PBroadcomSdioBus);
begin
  if Bus^.State <> StateData then
    Exit;
  AtomicExchange(Bus^.InterruptPending, 1);
  Bus^.DpcTriggered := True;
end;

function DataWindowOpen(Bus: PBroadcomSdioBus): Boolean;
var
  Reserve, Window: Byte;
begin
  Reserve := 0;
  if Bus^.ControlFramePending then
    Reserve := TransmitControlCredits;
  Window := Byte(Bus^.TransmitMaximum - Bus^.TransmitSequence - Reserve);
  Result := (Window <> 0) and ((Window and $80) = 0);
end;

function ControlWindowOpen(Bus: PBroadcomSdioBus): Boolean;
var
  Window: Byte;
begin
  Window := Byte(Bus^.TransmitMaximum - Bus^.TransmitSequence);
  Result := (Window <> 0) and ((Window and $80) = 0);
end;

{ brcmf_sdio_tx_ctrlframe: the frame is in ControlTransmit after the
  header's room. }
function SendControlFrame(Bus: PBroadcomSdioBus): LongInt;
var
  Frame: PByte;
  Length, Pad: LongWord;
  Retries: Integer;
begin
  Frame := @Bus^.ControlTransmit[0];
  Length := Bus^.ControlFrameLength + Bus^.TransmitHeaderBytes;
  Pad := 0;
  if (Bus^.Roundup <> 0) and (Bus^.BlockSize <> 0) and (Length > Bus^.BlockSize) then
  begin
    Pad := Bus^.BlockSize - (Length mod Bus^.BlockSize);
    if (Pad > Bus^.Roundup) or (Pad >= Bus^.BlockSize) then
      Pad := 0;
  end
  else if (Length mod Bus^.HeadAlign) <> 0 then
    Pad := Bus^.HeadAlign - (Length mod Bus^.HeadAlign);
  ZeroMemory(@Frame[Length], Pad);
  PackHeader(Frame, Length, SdpcmControlChannel, Bus^.TransmitHeaderBytes, Bus^.TransmitSequence);
  Inc(Length, Pad);
  Retries := 0;
  repeat
    Result := SendBuffer(Bus, Frame, Length);
    if Result < 0 then
      TransmitFail(Bus)
    else
      Bus^.TransmitSequence := Byte((Bus^.TransmitSequence + 1) mod SdpcmSequenceWrap);
    Inc(Retries);
  until (Result >= 0) or (Retries > TransmitRetries);
  if Result >= 0 then
    Inc(Bus^.FramesSent);
end;

{ brcmf_sdio_sendfromq with one frame per write (no transmit glom). }
function SendFromQueue(Bus: PBroadcomSdioBus; MaximumFrames: LongWord): LongWord;
var
  Slot: ^TTransmitSlot;
  Frame: array[0..MaximumFrameBytes + 64 + MaximumRoundup - 1] of Byte;
  Length, Pad: LongWord;
  Error: LongInt;
begin
  Result := 0;
  while (Result < MaximumFrames) and (Bus^.TransmitTail <> Bus^.TransmitHead) and DataWindowOpen(Bus) and
    not Bus^.FlowControlState do
  begin
    Slot := @Bus^.TransmitQueue[Bus^.TransmitHead mod TransmitQueueCapacity];
    if (Bus^.FlowControl and (1 shl (Slot^.Priority and 7))) <> 0 then
      Break;
    Length := Bus^.TransmitHeaderBytes + LongWord(Slot^.Length);
    ZeroMemory(@Frame[0], Bus^.TransmitHeaderBytes);
    MoveMemory(@Frame[Bus^.TransmitHeaderBytes], @Slot^.Bytes[0], Slot^.Length);
    PackHeader(@Frame[0], Length, SdpcmDataChannel, Bus^.TransmitHeaderBytes, Bus^.TransmitSequence);
    { brcmf_sdio_txpkt: the block roundup (txpkt_prep_sg's tail pad is
      for glomming; one frame goes as its 4-byte rounding). }
    Pad := 0;
    if (Length mod 4) <> 0 then
      Pad := 4 - Length mod 4;
    ZeroMemory(@Frame[Length], Pad);
    ClaimMmcHost(Bus^.Card^.Host);
    Error := SendBuffer(Bus, @Frame[0], Length + Pad);
    if Error < 0 then
      TransmitFail(Bus);
    ReleaseMmcHost(Bus^.Card^.Host);
    Bus^.TransmitSequence := Byte((Bus^.TransmitSequence + 1) mod SdpcmSequenceWrap);
    Inc(Bus^.TransmitHead);
    if Error >= 0 then
      Inc(Bus^.FramesSent);
    Inc(Result);
  end;
end;

procedure RunSdioBusDpc(Bus: PBroadcomSdioBus);
var
  Status, Fresh: LongWord;
  Error: LongInt;
  Frames: LongWord;
begin
  Bus^.DpcTriggered := False;
  Error := 0;
  ClaimMmcHost(Bus^.Card^.Host);
  if AtomicExchange(Bus^.InterruptPending, 0) > 0 then
    Error := ReadInterruptStatus(Bus);
  Status := LongWord(AtomicExchange(Bus^.InterruptStatus, 0));
  if (Status and InterruptHostFlowControlChange) <> 0 then
  begin
    Status := Status and not LongWord(InterruptHostFlowControlChange);
    SdioBusWrite32(Bus, Bus^.SdioCore^.Base + SdioCoreInterruptStatus, InterruptHostFlowControlChange, Error);
    Fresh := SdioBusRead32(Bus, Bus^.SdioCore^.Base + SdioCoreInterruptStatus, Error);
    Bus^.FlowControlState := (Fresh and (InterruptHostFlowControlState or InterruptHostFlowControlChange)) <> 0;
    Status := Status or (Fresh and Bus^.HostInterruptMask);
  end;
  if (Status and InterruptHostHostInterrupt) <> 0 then
  begin
    Status := Status and not LongWord(InterruptHostHostInterrupt);
    Status := Status or HostMail(Bus);
  end;
  Status := Status and not LongWord(InterruptWriteOutOfSync or InterruptReadOutOfSync or InterruptSbInterrupt or
    InterruptChipActive);
  if Bus^.ReceiveSkip then
    Status := Status and not LongWord(InterruptHostFrameIndication);
  if ((Status and InterruptHostFrameIndication) <> 0) and (Bus^.ClockState = ClockAvailable) then
  begin
    ReadFrames(Bus, ReceiveBound);
    if not Bus^.ReceivePending then
      Status := Status and not LongWord(InterruptHostFrameIndication);
  end;
  if Status <> 0 then
    AtomicOr(Bus^.InterruptStatus, Status);
  if Bus^.ControlFramePending and (Bus^.ClockState = ClockAvailable) and ControlWindowOpen(Bus) then
  begin
    Bus^.ControlFrameError := SendControlFrame(Bus);
    Bus^.ControlFramePending := False;
  end;
  ReleaseMmcHost(Bus^.Card^.Host);
  if (Bus^.ClockState = ClockAvailable) and not Bus^.FlowControlState and (Bus^.TransmitTail <> Bus^.TransmitHead) and
    DataWindowOpen(Bus) then
  begin
    if Bus^.ReceivePending then
      Frames := TransmitMinimumWhileReceiving
    else
      Frames := TransmitBound;
    SendFromQueue(Bus, Frames);
  end;
  if (Bus^.State <> StateData) or (Error <> 0) then
  begin
    Bus^.InterruptStatus := 0;
    if Bus^.ControlFramePending then
    begin
      Bus^.ControlFrameError := -19;
      Bus^.ControlFramePending := False;
    end;
  end
  else if (Bus^.InterruptStatus <> 0) or (Bus^.InterruptPending > 0) or
    (not Bus^.FlowControlState and (Bus^.TransmitTail <> Bus^.TransmitHead) and DataWindowOpen(Bus)) then
    Bus^.DpcTriggered := True;
end;

function SdioBusSendControl(Bus: PBroadcomSdioBus; Frame: PByte; Length: LongWord): LongInt;
begin
  if Bus^.State <> StateData then
    Exit(-5);
  if Length + Bus^.TransmitHeaderBytes + MaximumRoundup > SizeOf(Bus^.ControlTransmit) then
    Exit(-22);
  ZeroMemory(@Bus^.ControlTransmit[0], Bus^.TransmitHeaderBytes);
  MoveMemory(@Bus^.ControlTransmit[Bus^.TransmitHeaderBytes], Frame, Length);
  Bus^.ControlFrameLength := Length;
  Bus^.ControlFrameError := 0;
  Bus^.ControlFramePending := True;
  Bus^.DpcTriggered := True;
  if Assigned(Bus^.Wake) then
    Bus^.Wake(Bus^.UpperContext);
  if Bus^.ControlFramePending then
    Bus^.Wait(Bus^.UpperContext, @Bus^.ControlFramePending, False, 2500);
  if Bus^.ControlFramePending then
  begin
    Bus^.ControlFramePending := False;
    Exit(-110);
  end;
  Result := Bus^.ControlFrameError;
  if Result > 0 then
    Result := 0;
end;

function SdioBusReceiveControl(Bus: PBroadcomSdioBus; Buffer: PByte; Capacity: LongWord): LongInt;
var
  Ready: Boolean;
  Length: LongWord;
begin
  Ready := Bus^.ControlResponseReady;
  if not Ready then
  begin
    Bus^.Wait(Bus^.UpperContext, @Bus^.ControlResponseReady, True, 2500);
    Ready := Bus^.ControlResponseReady;
  end;
  if not Ready then
    Exit(-110);
  Length := Bus^.ControlResponseLength;
  if Length > Capacity then
    Length := Capacity;
  MoveMemory(Buffer, @Bus^.ControlResponse[0], Length);
  Bus^.ControlResponseReady := False;
  Result := Length;
end;

function TransmitQueued(Bus: PBroadcomSdioBus): LongWord;
begin
  Result := Bus^.TransmitTail - Bus^.TransmitHead;
end;

function SdioBusSendData(Bus: PBroadcomSdioBus; Frame: PByte; Length: Integer; Priority: Byte): Boolean;
var
  Slot: LongWord;
begin
  if (Bus^.State <> StateData) or (Length > MaximumFrameBytes) or (TransmitQueued(Bus) >= TransmitQueueCapacity) then
    Exit(False);
  Slot := Bus^.TransmitTail mod TransmitQueueCapacity;
  Bus^.TransmitQueue[Slot].Length := Length;
  Bus^.TransmitQueue[Slot].Priority := Priority;
  MoveMemory(@Bus^.TransmitQueue[Slot].Bytes[0], Frame, Length);
  FullMemoryBarrier;
  Inc(Bus^.TransmitTail);
  Bus^.DpcTriggered := True;
  if Assigned(Bus^.Wake) then
    Bus^.Wake(Bus^.UpperContext);
  Result := True;
end;

end.
