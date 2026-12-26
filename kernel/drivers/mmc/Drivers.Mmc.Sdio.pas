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
  SDIO cards (Linux 7.3.7's drivers/mmc/core/sdio_ops.c, sdio.c,
  sdio_cis.c, sdio_io.c and sdio_irq.c; include/linux/mmc/sdio.h).

  The commands (sdio_ops.c): CMD5 IO_SEND_OP_COND with its R4 answer
  (up to 100 tries 10 ms apart until the card is ready, one for a
  probe with OCR 0), CMD52 IO_RW_DIRECT (one byte of a function's
  17-bit address space, read, write or read after write; the R5 flags
  ERROR, FUNCTION_NUMBER and OUT_OF_RANGE fail it with EIO, EINVAL and
  ERANGE), CMD53 IO_RW_EXTENDED (byte mode, 512 written as 0, or block
  mode with the block count; incrementing or fixed address; no CMD12
  after it), and sdio_reset (the CCCR's ABORT with RES set).

  Bringing a card up (mmc_attach_sdio, mmc_sdio_init_card): CMD5 with
  OCR 0 for the card's voltages, mmc_select_voltage, CMD5 with them
  until ready, CMD3 for the RCA, CMD7 to select it, the CCCR read
  (sdio_read_cccr: its version, multi-block, low speed, 4-bit low speed,
  master power control, the high speed support; UHS-I modes and driver
  types with CCCR 3.00 and 1.8 V, the asynchronous interrupt), the
  common CIS (sdio_read_cis: CISTPL_VERS_1, MANFID, FUNCE's common
  block size and maximum speed; other tuples kept), high speed set
  where card and host have it (SDIO_CCCR_SPEED's EHS) with the SD HS
  timing, the clock at 50 MHz or the CIS's speed, the 4-bit bus
  (SDIO_CCCR_IF), then each function's FBR (its interface class, the
  extended code for 0xF) and CIS (MANFID, FUNCE's block size and
  enable timeout), its vendor and device the card's when its CIS has
  none. A card with memory too (a combo card) is taken as SDIO only.
  The UHS-I path (sdio_set_bus_speed_mode, tuning) needs a host that
  switches to 1.8 V (mmc_host_can_uhs).

  Its I/O (sdio_io.c): enabling a function (IOEx, then IORx polled up
  to the CIS's enable timeout), disabling it, its block size (the FBR's
  two bytes; 0 picks min(max_blksize, host max_blk_size, 512)),
  sdio_align_size, the byte and block split of sdio_io_rw_ext_helper
  (blocks while what is left is more than one byte-mode transfer, at
  most 511 a command, then byte-mode pieces of at most
  min(host max_blk_size, max_blksize, 512)), the byte, word and long
  accessors, memcpy_fromio/toio (incrementing), readsb/writesb (one
  address), and function 0's bytes (sdio_f0_readb/writeb).

  Interrupts (sdio_irq.c): sdio_claim_irq (the function's IENx bit and
  the master bit), sdio_release_irq (the master bit off with the last
  function), process_sdio_pending_irqs (INTx read and each pending
  function's handler called; a single claimed function on a host with
  its own SDIO interrupt called without the read). Who runs them is
  Drivers.Mmc.SdioInterrupts' (the kernel's worker; a host test calls
  SdioProcessPendingInterrupts itself).

  Every routine but the interrupt ones expects the host claimed
  (sdio_claim_host); errors are Linux's negative errno values.
}
unit Drivers.Mmc.Sdio;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Mmc.Host;

const
  SdIoSendOperatingCondition = 5;
  SdIoReadWriteDirect = 52;
  SdIoReadWriteExtended = 53;

  { R4. }
  R4OneEightVoltPresent = LongWord(1) shl 24;
  R4MemoryPresent = LongWord(1) shl 27;
  MmcCardBusy = LongWord($80000000);
  { R5. }
  R5CommandCrcError = LongWord(1) shl 15;
  R5IllegalCommand = LongWord(1) shl 14;
  R5Error = LongWord(1) shl 11;
  R5FunctionNumber = LongWord(1) shl 9;
  R5OutOfRange = LongWord(1) shl 8;

  { The CCCR (function 0). }
  SdioCccrCccr = $00;
  SdioCccrRevision100 = 0;
  SdioCccrRevision110 = 1;
  SdioCccrRevision120 = 2;
  SdioCccrRevision300 = 3;
  SdioSdioRevision100 = 0;
  SdioCccrSd = $01;
  SdioCccrIoEnable = $02;
  SdioCccrIoReady = $03;
  SdioCccrInterruptEnable = $04;
  SdioCccrInterruptPending = $05;
  SdioCccrAbort = $06;
  SdioCccrInterface = $07;
  SdioBusWidthMask = $03;
  SdioBusWidth1Bit = $00;
  SdioBusWidthReserved = $01;
  SdioBusWidth4Bit = $02;
  SdioBusAsyncInterrupt = $20;
  SdioBusCardDetectDisable = $80;
  SdioCccrCapabilities = $08;
  SdioCccrCapabilityDirectDuringData = $01;
  SdioCccrCapabilityMultiBlock = $02;
  SdioCccrCapabilityReadWait = $04;
  SdioCccrCapabilitySuspend = $08;
  SdioCccrCapabilityLowSpeed = $40;
  SdioCccrCapability4BitLowSpeed = $80;
  SdioCccrCis = $09;
  SdioCccrSuspend = $0C;
  SdioCccrSelect = $0D;
  SdioCccrExecute = $0E;
  SdioCccrReady = $0F;
  SdioCccrBlockSize = $10;
  SdioCccrPower = $12;
  SdioPowerSupportsMasterControl = $01;
  SdioPowerEnableMasterControl = $02;
  SdioCccrSpeed = $13;
  SdioSpeedSupportsHighSpeed = $01;
  SdioSpeedBusSpeedShift = 1;
  SdioSpeedBusSpeedMask = 7 shl SdioSpeedBusSpeedShift;
  SdioSpeedSdr12 = 0 shl SdioSpeedBusSpeedShift;
  SdioSpeedSdr25 = 1 shl SdioSpeedBusSpeedShift;
  SdioSpeedSdr50 = 2 shl SdioSpeedBusSpeedShift;
  SdioSpeedSdr104 = 3 shl SdioSpeedBusSpeedShift;
  SdioSpeedDdr50 = 4 shl SdioSpeedBusSpeedShift;
  SdioSpeedEnableHighSpeed = SdioSpeedSdr25;
  SdioCccrUhs = $14;
  SdioUhsSdr50 = $01;
  SdioUhsSdr104 = $02;
  SdioUhsDdr50 = $04;
  SdioCccrDriveStrength = $15;
  SdioDriveTypeA = $01;
  SdioDriveTypeC = $02;
  SdioDriveTypeD = $04;
  SdioCccrInterruptExtension = $16;
  SdioInterruptExtensionSupportsAsync = $01;
  SdioInterruptExtensionEnableAsync = $02;

  { A function's FBR. }
  SdioFbrStandardInterface = $00;
  SdioFbrStandardInterfaceExtension = $01;
  SdioFbrPower = $02;
  SdioFbrCis = $09;
  SdioFbrCsa = $0C;
  SdioFbrCsaData = $0F;
  SdioFbrBlockSize = $10;

  SdioMaximumFunctions = 7;
  SdioClassNone = 0;

  { Errors (Linux's errno values, negative). }
  SdioOk = 0;
  SdioErrorIo = -5;
  SdioErrorNoMemory = -12;
  SdioErrorBusy = -16;
  SdioErrorInvalid = -22;
  SdioErrorRange = -34;
  SdioErrorTime = -62;
  SdioErrorIllegalSequence = -84;
  SdioErrorTimedOut = -110;
  SdioErrorNoMedium = -123;

  { Unknown CIS tuples kept per function (and for the card). }
  SdioTupleBytes = 512;

type
  PSdioCard = ^TSdioCard;
  PSdioFunction = ^TSdioFunction;

  { Called with the host claimed, from the SDIO interrupt worker. }
  TSdioInterruptHandler = procedure(Func: PSdioFunction);

  { The tuples the CIS parsing did not take (code, size, data each). }
  TSdioTuples = record
    Count: Integer;
    Bytes: LongWord;
    Data: array[0..SdioTupleBytes - 1] of Byte;
  end;

  TSdioFunction = record
    Card: PSdioCard;
    Number: Byte;
    InterfaceClass: Byte;
    Vendor: Word;
    Device: Word;
    MaximumBlockSize: Word;
    CurrentBlockSize: Word;
    EnableTimeoutMilliseconds: LongWord;
    MajorRevision: Byte;
    MinorRevision: Byte;
    InterruptHandler: TSdioInterruptHandler;
    { The function driver's. }
    DriverContext: Pointer;
    Tuples: TSdioTuples;
    { The bus's (Drivers.Mmc.SdioBus): the device tree node below the
      host whose reg is the function's number (sdio_set_of_node, -1 for
      none), and the driver bound. }
    TreeNode: LongInt;
    Driver: Pointer;
    { Its function sub-node (a PDeviceNode), nil without one. }
    Node: Pointer;
  end;

  TSdioCccr = record
    SdioVersion: Byte;
    CccrVersion: Byte;
    MultiBlock: Boolean;
    LowSpeed: Boolean;
    WideBus: Boolean;
    HighPower: Boolean;
    HighSpeed: Boolean;
    EnableAsyncInterrupt: Boolean;
  end;

  TSdioCard = record
    Host: PMmcHost;
    Rca: LongWord;
    { The card's CMD5 answer (its voltages, function count, memory). }
    CardOcr: LongWord;
    { The voltages chosen. }
    Ocr: LongWord;
    Cccr: TSdioCccr;
    { The CCCR 3.00 UHS modes and driver types (sw_caps). }
    Sd3BusMode: LongWord;
    Sd3DriverType: LongWord;
    Sda300: Boolean;
    HighSpeedMaximumHertz: LongWord;
    { The common CIS (card->cis). }
    CisVendor: Word;
    CisDevice: Word;
    CisBlockSize: Word;
    CisMaximumHertz: LongWord;
    MajorRevision: Byte;
    MinorRevision: Byte;
    { The first CISTPL_VERS_1 strings, NUL-separated. }
    InfoCount: Integer;
    Info: array[0..127] of Char;
    Tuples: TSdioTuples;
    { In high speed (mmc_card_hs). }
    InHighSpeed: Boolean;
    { MMC_QUIRK_LENIENT_FN0 (a driver's): function 0 writes anywhere. }
    LenientFunction0: Boolean;
    FourBitBus: Boolean;
    ClockHertz: LongWord;
    FunctionCount: Integer;
    Functions: array[1..SdioMaximumFunctions] of TSdioFunction;
    { sdio_irqs, sdio_single_irq, sdio_irq_pending. }
    InterruptClaims: Integer;
    SingleInterrupt: PSdioFunction;
    InterruptPending: Boolean;
    { Set by Drivers.Mmc.SdioInterrupts: wake its worker. }
    WakeWorker: procedure(Card: PSdioCard);
    WorkerContext: Pointer;
  end;

{ sdio_ops.c. }
function MmcSendIoOperatingCondition(Host: PMmcHost; Ocr: LongWord; out CardOcr: LongWord): LongInt;
function MmcIoReadWriteDirectHost(Host: PMmcHost; Write: Boolean; Fn: LongWord; Address: LongWord; Value: Byte;
  Output: PByte): LongInt;
function MmcIoReadWriteDirect(Card: PSdioCard; Write: Boolean; Fn: LongWord; Address: LongWord; Value: Byte;
  Output: PByte): LongInt;
function MmcIoReadWriteExtended(Card: PSdioCard; Write: Boolean; Fn: LongWord; Address: LongWord;
  IncrementAddress: Boolean; Buffer: PByte; Blocks, BlockSize: LongWord): LongInt;
function SdioReset(Host: PMmcHost): LongInt;

{ mmc_attach_sdio on a host powered up and idle (Drivers.Mmc.Rescan):
  SdioOk, or the error and Failure (a phrase for the log). }
function MmcAttachSdio(Host: PMmcHost; Card: PSdioCard; out Failure: PChar): LongInt;
{ mmc_sdio_remove's part for the card: interrupts given back. }
procedure MmcRemoveSdio(Card: PSdioCard);

{ sdio_io.c. }
function SdioEnableFunction(Func: PSdioFunction): LongInt;
function SdioDisableFunction(Func: PSdioFunction): LongInt;
function SdioSetBlockSize(Func: PSdioFunction; BlockSize: LongWord): LongInt;
function SdioMaximumByteSize(Func: PSdioFunction): LongWord;
function SdioAlignSize(Func: PSdioFunction; Size: LongWord): LongWord;
function SdioReadByte(Func: PSdioFunction; Address: LongWord; out Error: LongInt): Byte;
procedure SdioWriteByte(Func: PSdioFunction; Value: Byte; Address: LongWord; out Error: LongInt);
function SdioWriteReadByte(Func: PSdioFunction; Value: Byte; Address: LongWord; out Error: LongInt): Byte;
function SdioReadWord(Func: PSdioFunction; Address: LongWord; out Error: LongInt): Word;
procedure SdioWriteWord(Func: PSdioFunction; Value: Word; Address: LongWord; out Error: LongInt);
function SdioReadLong(Func: PSdioFunction; Address: LongWord; out Error: LongInt): LongWord;
procedure SdioWriteLong(Func: PSdioFunction; Value: LongWord; Address: LongWord; out Error: LongInt);
function SdioMemcpyFromIo(Func: PSdioFunction; Destination: PByte; Address: LongWord; Count: LongWord): LongInt;
function SdioMemcpyToIo(Func: PSdioFunction; Address: LongWord; Source: PByte; Count: LongWord): LongInt;
function SdioReadsb(Func: PSdioFunction; Destination: PByte; Address: LongWord; Count: LongWord): LongInt;
function SdioWritesb(Func: PSdioFunction; Address: LongWord; Source: PByte; Count: LongWord): LongInt;
function SdioFunction0ReadByte(Func: PSdioFunction; Address: LongWord; out Error: LongInt): Byte;
procedure SdioFunction0WriteByte(Func: PSdioFunction; Value: Byte; Address: LongWord; out Error: LongInt);

{ sdio_irq.c. }
function SdioClaimInterrupt(Func: PSdioFunction; Handler: TSdioInterruptHandler): LongInt;
function SdioReleaseInterrupt(Func: PSdioFunction): LongInt;
{ process_sdio_pending_irqs: how many handlers ran, or an error. }
function SdioProcessPendingInterrupts(Card: PSdioCard): LongInt;
{ sdio_signal_irq: the host saw the card's interrupt (dispatch level). }
procedure SdioSignalInterrupt(Card: PSdioCard);
{ sdio_run_irqs (the host claimed by the caller): the pending handlers,
  then the host's interrupt enabled again (ack_sdio_irq). }
procedure SdioRunInterrupts(Card: PSdioCard);
{ The host has its own SDIO interrupt (MMC_CAP_SDIO_IRQ). }
function SdioHostHasInterrupt(Host: PMmcHost): Boolean;

{ The errno name of an error, for the log. }
function SdioErrorText(Error: LongInt): PChar;

implementation

uses
  Runtime.Memory,
  {$ifdef DRIVER_LIBRARY}Driver.MmcPlatform{$else}Kernel.Scheduler, Kernel.Clock{$endif},
  Drivers.Mmc.Commands;

const
  SdioMaximumBlocksPerCommand = 511;
  DefaultHostMaximumBlockBytes = 512;
  DefaultHostMaximumBlockCount = 65535;
  DefaultEnableTimeoutMilliseconds = 1000;
  HighSpeedHertz = 50000000;
  DefaultSpeedHertz = 25000000;
  OperatingConditionTries = 100;
  OperatingConditionDelayMilliseconds = 10;
  AbortReset = $08;

  { CISTPL_FUNCE's speed codes (sdio_cis.c). }
  SpeedValues: array[0..15] of Byte = (0, 10, 12, 13, 15, 20, 25, 30, 35, 40, 45, 50, 55, 60, 70, 80);
  SpeedUnits: array[0..7] of LongWord = (10000, 100000, 1000000, 10000000, 0, 0, 0, 0);

  { SD_MODE_UHS_* and SD_DRIVER_TYPE_* (sd.h). }
  SdModeUhsSdr12 = 1 shl 0;
  SdModeUhsSdr25 = 1 shl 1;
  SdModeUhsSdr50 = 1 shl 2;
  SdModeUhsSdr104 = 1 shl 3;
  SdModeUhsDdr50 = 1 shl 4;
  SdDriverTypeA = $02;
  SdDriverTypeC = $04;
  SdDriverTypeD = $08;

function NowMilliseconds: QWord;
begin
  Result := UptimeMilliseconds;
end;

function SdioErrorText(Error: LongInt): PChar;
begin
  case Error of
    SdioOk: Result := 'ok';
    SdioErrorIo: Result := 'EIO';
    SdioErrorNoMemory: Result := 'ENOMEM';
    SdioErrorBusy: Result := 'EBUSY';
    SdioErrorInvalid: Result := 'EINVAL';
    SdioErrorRange: Result := 'ERANGE';
    SdioErrorTime: Result := 'ETIME';
    SdioErrorIllegalSequence: Result := 'EILSEQ';
    SdioErrorTimedOut: Result := 'ETIMEDOUT';
    SdioErrorNoMedium: Result := 'ENOMEDIUM';
  else
    Result := 'error';
  end;
end;

function ErrorOfCommand(constref Command: TMmcCommand): LongInt;
begin
  case Command.Error of
    MmcErrorNone: Result := SdioOk;
    MmcErrorTimedOut: Result := SdioErrorTimedOut;
    MmcErrorIllegalSequence: Result := SdioErrorIllegalSequence;
    MmcErrorNoMedium: Result := SdioErrorNoMedium;
    MmcErrorInvalid: Result := SdioErrorInvalid;
  else
    Result := SdioErrorIo;
  end;
end;

{ --- sdio_ops.c ---------------------------------------------------------------- }

function MmcSendIoOperatingCondition(Host: PMmcHost; Ocr: LongWord; out CardOcr: LongWord): LongInt;
var
  Command: TMmcCommand;
  Attempt: Integer;
begin
  Result := SdioOk;
  Command.Response[0] := 0;
  for Attempt := OperatingConditionTries downto 1 do
  begin
    if not MmcWaitForCommand(Host, SdIoSendOperatingCondition, Ocr, MmcResponseR4, Command) then
    begin
      Result := ErrorOfCommand(Command);
      Break;
    end;
    { A probe: one pass. }
    if Ocr = 0 then
      Break;
    if (Command.Response[0] and MmcCardBusy) <> 0 then
      Break;
    Result := SdioErrorTimedOut;
    SleepMilliseconds(OperatingConditionDelayMilliseconds);
  end;
  CardOcr := Command.Response[0];
end;

function MmcIoReadWriteDirectHost(Host: PMmcHost; Write: Boolean; Fn: LongWord; Address: LongWord; Value: Byte;
  Output: PByte): LongInt;
var
  Command: TMmcCommand;
  Argument: LongWord;
begin
  if Fn > 7 then
    Exit(SdioErrorInvalid);
  if (Address and not LongWord($1FFFF)) <> 0 then
    Exit(SdioErrorInvalid);
  Argument := 0;
  if Write then
    Argument := $80000000;
  Argument := Argument or (Fn shl 28);
  if Write and (Output <> nil) then
    Argument := Argument or $08000000;
  Argument := Argument or (Address shl 9) or Value;
  if not MmcWaitForCommand(Host, SdIoReadWriteDirect, Argument, MmcResponseR5, Command) then
    Exit(ErrorOfCommand(Command));
  if (Command.Response[0] and R5Error) <> 0 then
    Exit(SdioErrorIo);
  if (Command.Response[0] and R5FunctionNumber) <> 0 then
    Exit(SdioErrorInvalid);
  if (Command.Response[0] and R5OutOfRange) <> 0 then
    Exit(SdioErrorRange);
  if Output <> nil then
    Output^ := Byte(Command.Response[0] and $FF);
  Result := SdioOk;
end;

function MmcIoReadWriteDirect(Card: PSdioCard; Write: Boolean; Fn: LongWord; Address: LongWord; Value: Byte;
  Output: PByte): LongInt;
begin
  Result := MmcIoReadWriteDirectHost(Card^.Host, Write, Fn, Address, Value, Output);
end;

function MmcIoReadWriteExtended(Card: PSdioCard; Write: Boolean; Fn: LongWord; Address: LongWord;
  IncrementAddress: Boolean; Buffer: PByte; Blocks, BlockSize: LongWord): LongInt;
var
  Command: TMmcCommand;
  Data: TMmcData;
  Argument: LongWord;
begin
  if BlockSize = 0 then
    Exit(SdioErrorInvalid);
  if (Address and not LongWord($1FFFF)) <> 0 then
    Exit(SdioErrorInvalid);
  Argument := 0;
  if Write then
    Argument := $80000000;
  Argument := Argument or (Fn shl 28);
  if IncrementAddress then
    Argument := Argument or $04000000;
  Argument := Argument or (Address shl 9);
  if Blocks = 0 then
  begin
    { Byte mode: 512 is written as 0. }
    if BlockSize <> 512 then
      Argument := Argument or BlockSize;
  end
  else
    Argument := Argument or $08000000 or Blocks;
  ZeroMemory(@Command, SizeOf(Command));
  Command.Opcode := SdIoReadWriteExtended;
  Command.Argument := Argument;
  Command.ResponseType := MmcResponseR5;
  Data.IsRead := not Write;
  Data.BlockSize := BlockSize;
  if Blocks = 0 then
    Data.BlockCount := 1
  else
    Data.BlockCount := Blocks;
  Data.Buffer := Buffer;
  Data.NoStop := True;
  Command.Data := @Data;
  if not MmcRunRequest(Card^.Host, Command) then
    Exit(ErrorOfCommand(Command));
  if (Command.Response[0] and R5Error) <> 0 then
    Result := SdioErrorIo
  else if (Command.Response[0] and R5FunctionNumber) <> 0 then
    Result := SdioErrorInvalid
  else if (Command.Response[0] and R5OutOfRange) <> 0 then
    Result := SdioErrorRange
  else
    Result := SdioOk;
end;

function SdioReset(Host: PMmcHost): LongInt;
var
  Abort: Byte;
begin
  if MmcIoReadWriteDirectHost(Host, False, 0, SdioCccrAbort, 0, @Abort) <> SdioOk then
    Abort := AbortReset
  else
    Abort := Abort or AbortReset;
  Result := MmcIoReadWriteDirectHost(Host, True, 0, SdioCccrAbort, Abort, nil);
end;

{ --- sdio_cis.c ----------------------------------------------------------------- }

procedure KeepTuple(var Tuples: TSdioTuples; Code: Byte; Data: PByte; Size: LongWord);
var
  Index: LongWord;
begin
  if Tuples.Bytes + 2 + Size > SdioTupleBytes then
    Exit;
  Tuples.Data[Tuples.Bytes] := Code;
  Tuples.Data[Tuples.Bytes + 1] := Byte(Size);
  if Size > 0 then
    for Index := 0 to Size - 1 do
      Tuples.Data[Tuples.Bytes + 2 + Index] := Data[Index];
  Tuples.Bytes := Tuples.Bytes + 2 + Size;
  Inc(Tuples.Count);
end;

{ cistpl_vers_1. }
function ParseVersion1(Card: PSdioCard; Func: PSdioFunction; Data: PByte; Size: LongWord): LongInt;
var
  Strings: Integer;
  Index: LongWord;
  Kept: LongWord;
begin
  Result := SdioOk;
  if Size < 2 then
    Exit;
  if Func <> nil then
  begin
    Func^.MajorRevision := Data[0];
    Func^.MinorRevision := Data[1];
    Exit;
  end;
  Card^.MajorRevision := Data[0];
  Card^.MinorRevision := Data[1];
  Strings := 0;
  Kept := 0;
  Index := 2;
  while (Index < Size) and (Data[Index] <> $FF) do
  begin
    if Data[Index] = 0 then
      Inc(Strings);
    if Kept < High(Card^.Info) then
    begin
      Card^.Info[Kept] := Char(Data[Index]);
      Inc(Kept);
    end;
    Inc(Index);
  end;
  Card^.Info[Kept] := #0;
  Card^.InfoCount := Strings;
end;

function ParseFunctionExtension(Card: PSdioCard; Func: PSdioFunction; Data: PByte; Size: LongWord): LongInt;
var
  Version: Byte;
  MinimumSize: LongWord;
begin
  if Size < 1 then
    Exit(SdioErrorInvalid);
  case Data[0] of
    $00:
      begin
        { cistpl_funce_common. }
        if Size < 4 then
          Exit(SdioErrorInvalid);
        if Func <> nil then
          Exit(SdioErrorInvalid);
        Card^.CisBlockSize := Data[1] or (Word(Data[2]) shl 8);
        Card^.CisMaximumHertz := SpeedValues[(Data[3] shr 3) and 15] * SpeedUnits[Data[3] and 7];
        Result := SdioOk;
      end;
    $01:
      begin
        { cistpl_funce_func. }
        if Func = nil then
          Exit(SdioErrorInvalid);
        Version := Card^.Cccr.SdioVersion;
        if Version = SdioSdioRevision100 then
          MinimumSize := 28
        else
          MinimumSize := 42;
        if (Size = 28) and (Version = 1) then
          Version := SdioSdioRevision100
        else if Size < MinimumSize then
          Exit(SdioErrorInvalid);
        Func^.MaximumBlockSize := Data[12] or (Word(Data[13]) shl 8);
        if Version > SdioSdioRevision100 then
          Func^.EnableTimeoutMilliseconds := (Data[28] or (LongWord(Data[29]) shl 8)) * 10
        else
          Func^.EnableTimeoutMilliseconds := DefaultEnableTimeoutMilliseconds;
        Result := SdioOk;
      end;
    $04:
      { CISTPL_FUNCE_LAN_NODE_ID: known, not parsed. }
      if Size < 1 + 1 + 6 then
        Result := SdioErrorInvalid
      else
        Result := SdioErrorIllegalSequence;
  else
    Result := -2; { ENOENT }
  end;
end;

{ cis_tpl_parse over cis_tpl_list: 0 parsed, EILSEQ known and not
  parsed, ENOENT unknown. }
function ParseTuple(Card: PSdioCard; Func: PSdioFunction; Code: Byte; Data: PByte; Size: LongWord): LongInt;
begin
  case Code of
    $15: if Size >= 3 then Result := ParseVersion1(Card, Func, Data, Size) else Result := SdioErrorInvalid;
    $20:
      if Size >= 4 then
      begin
        if Func <> nil then
        begin
          Func^.Vendor := Data[0] or (Word(Data[1]) shl 8);
          Func^.Device := Data[2] or (Word(Data[3]) shl 8);
        end
        else
        begin
          Card^.CisVendor := Data[0] or (Word(Data[1]) shl 8);
          Card^.CisDevice := Data[2] or (Word(Data[3]) shl 8);
        end;
        Result := SdioOk;
      end
      else
        Result := SdioErrorInvalid;
    $21: if Size >= 2 then Result := SdioErrorIllegalSequence else Result := SdioErrorInvalid;
    $22:
      begin
        Result := ParseFunctionExtension(Card, Func, Data, Size);
        { An unknown FUNCE is kept like an unknown tuple. }
      end;
    $91: if Size >= 2 then Result := SdioErrorIllegalSequence else Result := SdioErrorInvalid;
  else
    Result := -2;
  end;
end;

function ReadCis(Card: PSdioCard; Func: PSdioFunction): LongInt;
var
  Pointer24: LongWord;
  Index: LongWord;
  Value: Byte;
  Fn: LongWord;
  Code: Byte;
  Link: Byte;
  Data: array[0..255] of Byte;
begin
  Pointer24 := 0;
  if Func <> nil then
    Fn := Func^.Number
  else
    Fn := 0;
  for Index := 0 to 2 do
  begin
    Result := MmcIoReadWriteDirect(Card, False, 0, Fn * $100 + SdioFbrCis + Index, 0, @Value);
    if Result <> SdioOk then
      Exit;
    Pointer24 := Pointer24 or (LongWord(Value) shl (Index * 8));
  end;
  repeat
    Result := MmcIoReadWriteDirect(Card, False, 0, Pointer24, 0, @Code);
    Inc(Pointer24);
    if Result <> SdioOk then
      Break;
    if Code = $FF then
      Break;
    if Code = $00 then
      Continue;
    Result := MmcIoReadWriteDirect(Card, False, 0, Pointer24, 0, @Link);
    Inc(Pointer24);
    if Result <> SdioOk then
      Break;
    if Link = $FF then
      Break;
    if Link > 0 then
      for Index := 0 to Link - 1 do
      begin
        Result := MmcIoReadWriteDirect(Card, False, 0, Pointer24 + Index, 0, @Data[Index]);
        if Result <> SdioOk then
          Break;
      end;
    if Result <> SdioOk then
      Break;
    Result := ParseTuple(Card, Func, Code, @Data[0], Link);
    if (Result = SdioErrorIllegalSequence) or (Result = -2) then
    begin
      if Func <> nil then
        KeepTuple(Func^.Tuples, Code, @Data[0], Link)
      else
        KeepTuple(Card^.Tuples, Code, @Data[0], Link);
      Result := SdioOk;
    end;
    Pointer24 := Pointer24 + Link;
  until Result <> SdioOk;
end;

{ sdio_read_func_cis. }
function ReadFunctionCis(Func: PSdioFunction): LongInt;
begin
  Result := ReadCis(Func^.Card, Func);
  if Result <> SdioOk then
    Exit;
  if Func^.Vendor = 0 then
  begin
    Func^.Vendor := Func^.Card^.CisVendor;
    Func^.Device := Func^.Card^.CisDevice;
  end;
end;

{ --- sdio.c -------------------------------------------------------------------- }

function ReadFbr(Func: PSdioFunction): LongInt;
var
  Data: Byte;
begin
  Result := MmcIoReadWriteDirect(Func^.Card, False, 0, Func^.Number * $100 + SdioFbrStandardInterface, 0, @Data);
  if Result <> SdioOk then
    Exit;
  Data := Data and $0F;
  if Data = $0F then
  begin
    Result := MmcIoReadWriteDirect(Func^.Card, False, 0, Func^.Number * $100 + SdioFbrStandardInterfaceExtension,
      0, @Data);
    if Result <> SdioOk then
      Exit;
  end;
  Func^.InterfaceClass := Data;
end;

function InitializeFunction(Card: PSdioCard; Fn: Integer): LongInt;
var
  Func: PSdioFunction;
begin
  if Fn > SdioMaximumFunctions then
    Exit(SdioErrorInvalid);
  Func := @Card^.Functions[Fn];
  ZeroMemory(Func, SizeOf(TSdioFunction));
  Func^.Card := Card;
  Func^.Number := Fn;
  Result := ReadFbr(Func);
  if Result <> SdioOk then
    Exit;
  Result := ReadFunctionCis(Func);
end;

function ReadCccr(Card: PSdioCard; Ocr: LongWord): LongInt;
var
  Data: Byte;
  Speed: Byte;
  Version: Byte;
  Uhs: Boolean;
begin
  Uhs := (Ocr and R4OneEightVoltPresent) <> 0;
  Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrCccr, 0, @Data);
  if Result <> SdioOk then
    Exit;
  Version := Data and $0F;
  if Version > SdioCccrRevision300 then
    Exit(SdioErrorInvalid);
  Card^.Cccr.CccrVersion := Version;
  Card^.Cccr.SdioVersion := (Data and $F0) shr 4;
  Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrCapabilities, 0, @Data);
  if Result <> SdioOk then
    Exit;
  Card^.Cccr.MultiBlock := (Data and SdioCccrCapabilityMultiBlock) <> 0;
  Card^.Cccr.LowSpeed := (Data and SdioCccrCapabilityLowSpeed) <> 0;
  Card^.Cccr.WideBus := (Data and SdioCccrCapability4BitLowSpeed) <> 0;
  if Version >= SdioCccrRevision110 then
  begin
    Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrPower, 0, @Data);
    if Result <> SdioOk then
      Exit;
    Card^.Cccr.HighPower := (Data and SdioPowerSupportsMasterControl) <> 0;
  end;
  if Version >= SdioCccrRevision120 then
  begin
    Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrSpeed, 0, @Speed);
    if Result <> SdioOk then
      Exit;
    Card^.Sda300 := False;
    Card^.Sd3BusMode := 0;
    Card^.Sd3DriverType := 0;
    if (Version >= SdioCccrRevision300) and Uhs then
    begin
      Card^.Sda300 := True;
      Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrUhs, 0, @Data);
      if Result <> SdioOk then
        Exit;
      if MmcHostCanUhs(Card^.Host) then
      begin
        if (Data and SdioUhsDdr50) <> 0 then
          Card^.Sd3BusMode := Card^.Sd3BusMode or SdModeUhsDdr50 or SdModeUhsSdr50 or SdModeUhsSdr25 or
            SdModeUhsSdr12;
        if (Data and SdioUhsSdr50) <> 0 then
          Card^.Sd3BusMode := Card^.Sd3BusMode or SdModeUhsSdr50 or SdModeUhsSdr25 or SdModeUhsSdr12;
        if (Data and SdioUhsSdr104) <> 0 then
          Card^.Sd3BusMode := Card^.Sd3BusMode or SdModeUhsSdr104 or SdModeUhsSdr50 or SdModeUhsSdr25 or
            SdModeUhsSdr12;
      end;
      Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrDriveStrength, 0, @Data);
      if Result <> SdioOk then
        Exit;
      if (Data and SdioDriveTypeA) <> 0 then
        Card^.Sd3DriverType := Card^.Sd3DriverType or SdDriverTypeA;
      if (Data and SdioDriveTypeC) <> 0 then
        Card^.Sd3DriverType := Card^.Sd3DriverType or SdDriverTypeC;
      if (Data and SdioDriveTypeD) <> 0 then
        Card^.Sd3DriverType := Card^.Sd3DriverType or SdDriverTypeD;
      Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrInterruptExtension, 0, @Data);
      if Result <> SdioOk then
        Exit;
      if (Data and SdioInterruptExtensionSupportsAsync) <> 0 then
      begin
        Data := Data or SdioInterruptExtensionEnableAsync;
        Result := MmcIoReadWriteDirect(Card, True, 0, SdioCccrInterruptExtension, Data, nil);
        if Result <> SdioOk then
          Exit;
        Card^.Cccr.EnableAsyncInterrupt := True;
      end;
    end;
    if Card^.Sd3BusMode = 0 then
    begin
      if (Speed and SdioSpeedSupportsHighSpeed) <> 0 then
      begin
        Card^.Cccr.HighSpeed := True;
        Card^.HighSpeedMaximumHertz := HighSpeedHertz;
      end
      else
      begin
        Card^.Cccr.HighSpeed := False;
        Card^.HighSpeedMaximumHertz := DefaultSpeedHertz;
      end;
    end;
  end;
end;

{ sdio_enable_wide: 1 if the card went to 4 bits, 0 if left. }
function EnableWide(Card: PSdioCard): LongInt;
var
  Control: Byte;
begin
  if (Card^.Host^.Capabilities and MmcCapFourBitData) = 0 then
    Exit(0);
  if Card^.Cccr.LowSpeed and not Card^.Cccr.WideBus then
    Exit(0);
  Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrInterface, 0, @Control);
  if Result <> SdioOk then
    Exit;
  Control := (Control and not Byte(SdioBusWidthMask)) or SdioBusWidth4Bit;
  Result := MmcIoReadWriteDirect(Card, True, 0, SdioCccrInterface, Control, nil);
  if Result <> SdioOk then
    Exit;
  Result := 1;
end;

{ sdio_enable_4bit_bus (an SDIO-only card). }
function Enable4BitBus(Card: PSdioCard): LongInt;
begin
  Result := EnableWide(Card);
  if Result <= 0 then
    Exit;
  MmcSetBusWidth(Card^.Host, MmcBusWidth4);
  Card^.FourBitBus := True;
  Result := SdioOk;
end;

{ mmc_sdio_switch_hs(card, true): 1 if switched. }
function EnableHighSpeed(Card: PSdioCard): LongInt;
var
  Speed: Byte;
begin
  if (Card^.Host^.Capabilities and MmcCapSdHighSpeed) = 0 then
    Exit(0);
  if not Card^.Cccr.HighSpeed then
    Exit(0);
  Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrSpeed, 0, @Speed);
  if Result <> SdioOk then
    Exit;
  Speed := Speed or SdioSpeedEnableHighSpeed;
  Result := MmcIoReadWriteDirect(Card, True, 0, SdioCccrSpeed, Speed, nil);
  if Result <> SdioOk then
    Exit;
  Result := 1;
end;

function MaximumClock(Card: PSdioCard): LongWord;
begin
  if Card^.InHighSpeed then
    Result := HighSpeedHertz
  else
    Result := Card^.CisMaximumHertz;
end;

{ mmc_sdio_init_card (no old card; a host without 1.8 V signalling:
  the 3.3 V path). }
function InitializeCard(Host: PMmcHost; Card: PSdioCard; Ocr: LongWord; out Failure: PChar): LongInt;
var
  CardOcr: LongWord;
  Command: TMmcCommand;
begin
  Failure := nil;
  if MmcHostCanUhs(Host) then
    Ocr := Ocr or R4OneEightVoltPresent;
  Result := MmcSendIoOperatingCondition(Host, Ocr, CardOcr);
  if Result <> SdioOk then
  begin
    Failure := 'CMD5 with the voltages chosen did not complete';
    Exit;
  end;
  Card^.CardOcr := CardOcr;
  Card^.Ocr := Ocr and not R4OneEightVoltPresent;
  { 1.8 V (mmc_set_uhs_voltage) needs a host that switches: without
    one the R4 bit is not asked, and the card stays at 3.3 V. }
  if (CardOcr and Ocr and R4OneEightVoltPresent) <> 0 then
    if not MmcSetSignalVoltage(Host, True) then
      Ocr := Ocr and not R4OneEightVoltPresent;
  if not MmcWaitForCommand(Host, SdSendRelativeAddress, 0, MmcResponseR6, Command) then
  begin
    Failure := 'no RCA (CMD3)';
    Exit(ErrorOfCommand(Command));
  end;
  Card^.Rca := Command.Response[0] shr 16;
  if not MmcWaitForCommand(Host, MmcSelectCard, Card^.Rca shl 16, MmcResponseR1, Command) then
  begin
    Failure := 'not selected (CMD7)';
    Exit(ErrorOfCommand(Command));
  end;
  Result := ReadCccr(Card, Ocr);
  if Result <> SdioOk then
  begin
    Failure := 'the CCCR could not be read';
    Exit;
  end;
  Result := ReadCis(Card, nil);
  if Result <> SdioOk then
  begin
    Failure := 'the common CIS could not be read';
    Exit;
  end;
  Result := EnableHighSpeed(Card);
  if Result > 0 then
  begin
    Card^.InHighSpeed := True;
    MmcSetTiming(Host, MmcTimingSdHighSpeed);
  end
  else if Result < 0 then
  begin
    Failure := 'high speed could not be set';
    Exit;
  end;
  Card^.ClockHertz := MaximumClock(Card);
  MmcSetClock(Host, Card^.ClockHertz);
  Result := Enable4BitBus(Card);
  if Result < 0 then
  begin
    Failure := 'the 4-bit bus could not be set';
    Exit;
  end;
  Result := SdioOk;
end;

function MmcAttachSdio(Host: PMmcHost; Card: PSdioCard; out Failure: PChar): LongInt;
var
  Ocr: LongWord;
  Rocr: LongWord;
  Functions: Integer;
  Index: Integer;
begin
  Failure := nil;
  ZeroMemory(Card, SizeOf(TSdioCard));
  Card^.Host := Host;
  Result := MmcSendIoOperatingCondition(Host, 0, Ocr);
  if Result <> SdioOk then
  begin
    Failure := 'no answer to CMD5';
    Exit;
  end;
  Rocr := MmcSelectVoltage(Host, Ocr);
  if Rocr = 0 then
  begin
    Failure := 'no voltage the host and card share';
    Exit(SdioErrorInvalid);
  end;
  Result := InitializeCard(Host, Card, Rocr, Failure);
  if Result <> SdioOk then
    Exit;
  Card^.CardOcr := Ocr;
  Functions := (Ocr and $70000000) shr 28;
  Card^.FunctionCount := 0;
  for Index := 1 to Functions do
  begin
    Result := InitializeFunction(Card, Index);
    if Result <> SdioOk then
    begin
      Failure := 'a function''s FBR or CIS could not be read';
      Exit;
    end;
    Inc(Card^.FunctionCount);
  end;
  Result := SdioOk;
end;

procedure MmcRemoveSdio(Card: PSdioCard);
var
  Index: Integer;
begin
  for Index := 1 to Card^.FunctionCount do
    if Assigned(Card^.Functions[Index].InterruptHandler) then
      SdioReleaseInterrupt(@Card^.Functions[Index]);
end;

{ --- sdio_io.c ---------------------------------------------------------------- }

function HostMaximumBlockBytes(Host: PMmcHost): LongWord;
begin
  Result := Host^.MaximumBlockBytes;
  if Result = 0 then
    Result := DefaultHostMaximumBlockBytes;
end;

function HostMaximumBlockCount(Host: PMmcHost): LongWord;
begin
  Result := Host^.MaximumBlockCount;
  if Result = 0 then
    Result := DefaultHostMaximumBlockCount;
end;

function SdioEnableFunction(Func: PSdioFunction): LongInt;
var
  Value: Byte;
  Deadline: QWord;
begin
  if Func = nil then
    Exit(SdioErrorInvalid);
  Result := MmcIoReadWriteDirect(Func^.Card, False, 0, SdioCccrIoEnable, 0, @Value);
  if Result <> SdioOk then
    Exit;
  Value := Value or Byte(1 shl Func^.Number);
  Result := MmcIoReadWriteDirect(Func^.Card, True, 0, SdioCccrIoEnable, Value, nil);
  if Result <> SdioOk then
    Exit;
  Deadline := NowMilliseconds + Func^.EnableTimeoutMilliseconds;
  repeat
    Result := MmcIoReadWriteDirect(Func^.Card, False, 0, SdioCccrIoReady, 0, @Value);
    if Result <> SdioOk then
      Exit;
    if (Value and (1 shl Func^.Number)) <> 0 then
      Exit(SdioOk);
    if NowMilliseconds > Deadline then
      Exit(SdioErrorTime);
  until False;
end;

function SdioDisableFunction(Func: PSdioFunction): LongInt;
var
  Value: Byte;
begin
  if Func = nil then
    Exit(SdioErrorInvalid);
  Result := MmcIoReadWriteDirect(Func^.Card, False, 0, SdioCccrIoEnable, 0, @Value);
  if Result <> SdioOk then
    Exit;
  Value := Value and not Byte(1 shl Func^.Number);
  Result := MmcIoReadWriteDirect(Func^.Card, True, 0, SdioCccrIoEnable, Value, nil);
end;

function SdioSetBlockSize(Func: PSdioFunction; BlockSize: LongWord): LongInt;
var
  HostBytes: LongWord;
begin
  HostBytes := HostMaximumBlockBytes(Func^.Card^.Host);
  if BlockSize > HostBytes then
    Exit(SdioErrorInvalid);
  if BlockSize = 0 then
  begin
    BlockSize := Func^.MaximumBlockSize;
    if HostBytes < BlockSize then
      BlockSize := HostBytes;
    if BlockSize > 512 then
      BlockSize := 512;
  end;
  Result := MmcIoReadWriteDirect(Func^.Card, True, 0, Func^.Number * $100 + SdioFbrBlockSize, BlockSize and $FF, nil);
  if Result <> SdioOk then
    Exit;
  Result := MmcIoReadWriteDirect(Func^.Card, True, 0, Func^.Number * $100 + SdioFbrBlockSize + 1,
    (BlockSize shr 8) and $FF, nil);
  if Result <> SdioOk then
    Exit;
  Func^.CurrentBlockSize := BlockSize;
end;

{ sdio_max_byte_size (no MMC_QUIRK_BLKSZ_FOR_BYTE_MODE or broken 512
  byte mode cards here). }
function SdioMaximumByteSize(Func: PSdioFunction): LongWord;
begin
  Result := HostMaximumBlockBytes(Func^.Card^.Host);
  if Func^.MaximumBlockSize < Result then
    Result := Func^.MaximumBlockSize;
  if Result > 512 then
    Result := 512;
end;

function Align4(Size: LongWord): LongWord;
begin
  Result := (Size + 3) and not LongWord(3);
end;

function SdioAlignSize(Func: PSdioFunction; Size: LongWord): LongWord;
var
  Original: LongWord;
  BlockBytes: LongWord;
  ByteBytes: LongWord;
  Chunk: LongWord;
begin
  Original := Size;
  Size := Align4(Size);
  if Size <= SdioMaximumByteSize(Func) then
    Exit(Size);
  if Func^.Card^.Cccr.MultiBlock then
  begin
    if (Size mod Func^.CurrentBlockSize) = 0 then
      Exit(Size);
    BlockBytes := ((Size + Func^.CurrentBlockSize - 1) div Func^.CurrentBlockSize) * Func^.CurrentBlockSize;
    BlockBytes := Align4(BlockBytes);
    if (BlockBytes mod Func^.CurrentBlockSize) = 0 then
      Exit(BlockBytes);
    ByteBytes := Align4(Size mod Func^.CurrentBlockSize);
    if ByteBytes <= SdioMaximumByteSize(Func) then
      Exit((Size div Func^.CurrentBlockSize) * Func^.CurrentBlockSize + ByteBytes);
  end
  else
  begin
    Chunk := Align4(SdioMaximumByteSize(Func));
    if Chunk = SdioMaximumByteSize(Func) then
    begin
      ByteBytes := Original mod Chunk;
      if ByteBytes <> 0 then
        ByteBytes := Align4(ByteBytes);
      Exit((Original div Chunk) * Chunk + ByteBytes);
    end;
  end;
  Result := Original;
end;

{ sdio_io_rw_ext_helper. }
function ReadWriteExtendedHelper(Func: PSdioFunction; Write: Boolean; Address: LongWord; IncrementAddress: Boolean;
  Buffer: PByte; Size: LongWord): LongInt;
var
  Remainder: LongWord;
  MaximumBlocks: LongWord;
  Blocks: LongWord;
  Piece: LongWord;
begin
  if (Func = nil) or (Func^.Number > 7) then
    Exit(SdioErrorInvalid);
  Remainder := Size;
  if Func^.Card^.Cccr.MultiBlock and (Size > SdioMaximumByteSize(Func)) and (Func^.CurrentBlockSize > 0) then
  begin
    MaximumBlocks := HostMaximumBlockCount(Func^.Card^.Host);
    if MaximumBlocks > SdioMaximumBlocksPerCommand then
      MaximumBlocks := SdioMaximumBlocksPerCommand;
    while Remainder >= Func^.CurrentBlockSize do
    begin
      Blocks := Remainder div Func^.CurrentBlockSize;
      if Blocks > MaximumBlocks then
        Blocks := MaximumBlocks;
      Piece := Blocks * Func^.CurrentBlockSize;
      Result := MmcIoReadWriteExtended(Func^.Card, Write, Func^.Number, Address, IncrementAddress, Buffer, Blocks,
        Func^.CurrentBlockSize);
      if Result <> SdioOk then
        Exit;
      Remainder := Remainder - Piece;
      Buffer := Buffer + Piece;
      if IncrementAddress then
        Address := Address + Piece;
    end;
  end;
  while Remainder > 0 do
  begin
    Piece := Remainder;
    if Piece > SdioMaximumByteSize(Func) then
      Piece := SdioMaximumByteSize(Func);
    Result := MmcIoReadWriteExtended(Func^.Card, Write, Func^.Number, Address, IncrementAddress, Buffer, 0, Piece);
    if Result <> SdioOk then
      Exit;
    Remainder := Remainder - Piece;
    Buffer := Buffer + Piece;
    if IncrementAddress then
      Address := Address + Piece;
  end;
  Result := SdioOk;
end;

function SdioReadByte(Func: PSdioFunction; Address: LongWord; out Error: LongInt): Byte;
begin
  if Func = nil then
  begin
    Error := SdioErrorInvalid;
    Exit($FF);
  end;
  Error := MmcIoReadWriteDirect(Func^.Card, False, Func^.Number, Address, 0, @Result);
  if Error <> SdioOk then
    Result := $FF;
end;

procedure SdioWriteByte(Func: PSdioFunction; Value: Byte; Address: LongWord; out Error: LongInt);
begin
  if Func = nil then
  begin
    Error := SdioErrorInvalid;
    Exit;
  end;
  Error := MmcIoReadWriteDirect(Func^.Card, True, Func^.Number, Address, Value, nil);
end;

function SdioWriteReadByte(Func: PSdioFunction; Value: Byte; Address: LongWord; out Error: LongInt): Byte;
begin
  Error := MmcIoReadWriteDirect(Func^.Card, True, Func^.Number, Address, Value, @Result);
  if Error <> SdioOk then
    Result := $FF;
end;

function SdioReadWord(Func: PSdioFunction; Address: LongWord; out Error: LongInt): Word;
var
  Bytes: array[0..1] of Byte;
begin
  Error := ReadWriteExtendedHelper(Func, False, Address, True, @Bytes[0], 2);
  if Error <> SdioOk then
    Exit($FFFF);
  Result := Bytes[0] or (Word(Bytes[1]) shl 8);
end;

procedure SdioWriteWord(Func: PSdioFunction; Value: Word; Address: LongWord; out Error: LongInt);
var
  Bytes: array[0..1] of Byte;
begin
  Bytes[0] := Byte(Value);
  Bytes[1] := Byte(Value shr 8);
  Error := ReadWriteExtendedHelper(Func, True, Address, True, @Bytes[0], 2);
end;

function SdioReadLong(Func: PSdioFunction; Address: LongWord; out Error: LongInt): LongWord;
var
  Bytes: array[0..3] of Byte;
begin
  Error := ReadWriteExtendedHelper(Func, False, Address, True, @Bytes[0], 4);
  if Error <> SdioOk then
    Exit($FFFFFFFF);
  Result := Bytes[0] or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or (LongWord(Bytes[3]) shl 24);
end;

procedure SdioWriteLong(Func: PSdioFunction; Value: LongWord; Address: LongWord; out Error: LongInt);
var
  Bytes: array[0..3] of Byte;
begin
  Bytes[0] := Byte(Value);
  Bytes[1] := Byte(Value shr 8);
  Bytes[2] := Byte(Value shr 16);
  Bytes[3] := Byte(Value shr 24);
  Error := ReadWriteExtendedHelper(Func, True, Address, True, @Bytes[0], 4);
end;

function SdioMemcpyFromIo(Func: PSdioFunction; Destination: PByte; Address: LongWord; Count: LongWord): LongInt;
begin
  Result := ReadWriteExtendedHelper(Func, False, Address, True, Destination, Count);
end;

function SdioMemcpyToIo(Func: PSdioFunction; Address: LongWord; Source: PByte; Count: LongWord): LongInt;
begin
  Result := ReadWriteExtendedHelper(Func, True, Address, True, Source, Count);
end;

function SdioReadsb(Func: PSdioFunction; Destination: PByte; Address: LongWord; Count: LongWord): LongInt;
begin
  Result := ReadWriteExtendedHelper(Func, False, Address, False, Destination, Count);
end;

function SdioWritesb(Func: PSdioFunction; Address: LongWord; Source: PByte; Count: LongWord): LongInt;
begin
  Result := ReadWriteExtendedHelper(Func, True, Address, False, Source, Count);
end;

function SdioFunction0ReadByte(Func: PSdioFunction; Address: LongWord; out Error: LongInt): Byte;
begin
  if Func = nil then
  begin
    Error := SdioErrorInvalid;
    Exit($FF);
  end;
  Error := MmcIoReadWriteDirect(Func^.Card, False, 0, Address, 0, @Result);
  if Error <> SdioOk then
    Result := $FF;
end;

procedure SdioFunction0WriteByte(Func: PSdioFunction; Value: Byte; Address: LongWord; out Error: LongInt);
begin
  if Func = nil then
  begin
    Error := SdioErrorInvalid;
    Exit;
  end;
  { Writes to the vendor area (0xF0-0xFF) only, as sdio_f0_writeb
    allows, unless the card has MMC_QUIRK_LENIENT_FN0. }
  if ((Address < $F0) or (Address > $FF)) and not Func^.Card^.LenientFunction0 then
  begin
    Error := SdioErrorInvalid;
    Exit;
  end;
  Error := MmcIoReadWriteDirect(Func^.Card, True, 0, Address, Value, nil);
end;

{ --- sdio_irq.c --------------------------------------------------------------- }

function SdioHostHasInterrupt(Host: PMmcHost): Boolean;
begin
  Result := Assigned(Host^.EnableSdioInterrupt);
end;

procedure SetSingleInterrupt(Card: PSdioCard);
var
  Index: Integer;
begin
  Card^.SingleInterrupt := nil;
  if SdioHostHasInterrupt(Card^.Host) and (Card^.InterruptClaims = 1) then
    for Index := 1 to Card^.FunctionCount do
      if Assigned(Card^.Functions[Index].InterruptHandler) then
      begin
        Card^.SingleInterrupt := @Card^.Functions[Index];
        Break;
      end;
end;

function SdioClaimInterrupt(Func: PSdioFunction; Handler: TSdioInterruptHandler): LongInt;
var
  Value: Byte;
  Card: PSdioCard;
begin
  if Func = nil then
    Exit(SdioErrorInvalid);
  if Assigned(Func^.InterruptHandler) then
    Exit(SdioErrorBusy);
  Card := Func^.Card;
  Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrInterruptEnable, 0, @Value);
  if Result <> SdioOk then
    Exit;
  Value := Value or Byte(1 shl Func^.Number) or 1;
  Result := MmcIoReadWriteDirect(Card, True, 0, SdioCccrInterruptEnable, Value, nil);
  if Result <> SdioOk then
    Exit;
  Func^.InterruptHandler := Handler;
  { sdio_card_irq_get: the host's interrupt on with the first (sdhci's
    MMC_CAP2_SDIO_IRQ_NOTHREAD), the worker polls otherwise. }
  Inc(Card^.InterruptClaims);
  if (Card^.InterruptClaims = 1) and SdioHostHasInterrupt(Card^.Host) then
    Card^.Host^.EnableSdioInterrupt(Card^.Host^.Context, True);
  SetSingleInterrupt(Card);
  if Assigned(Card^.WakeWorker) then
    Card^.WakeWorker(Card);
end;

function SdioReleaseInterrupt(Func: PSdioFunction): LongInt;
var
  Value: Byte;
  Card: PSdioCard;
begin
  if Func = nil then
    Exit(SdioErrorInvalid);
  Card := Func^.Card;
  if Assigned(Func^.InterruptHandler) then
  begin
    Func^.InterruptHandler := nil;
    if Card^.InterruptClaims > 0 then
    begin
      Dec(Card^.InterruptClaims);
      if (Card^.InterruptClaims = 0) and SdioHostHasInterrupt(Card^.Host) then
        Card^.Host^.EnableSdioInterrupt(Card^.Host^.Context, False);
    end;
    SetSingleInterrupt(Card);
  end;
  Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrInterruptEnable, 0, @Value);
  if Result <> SdioOk then
    Exit;
  Value := Value and not Byte(1 shl Func^.Number);
  if (Value and $FE) = 0 then
    Value := 0;
  Result := MmcIoReadWriteDirect(Card, True, 0, SdioCccrInterruptEnable, Value, nil);
end;

function SdioProcessPendingInterrupts(Card: PSdioCard): LongInt;
var
  WasPending: Boolean;
  Pending: Byte;
  Index: Integer;
  Count: Integer;
  Func: PSdioFunction;
begin
  WasPending := Card^.InterruptPending;
  Card^.InterruptPending := False;
  Func := Card^.SingleInterrupt;
  if (Func <> nil) and WasPending then
  begin
    Func^.InterruptHandler(Func);
    Exit(1);
  end;
  Result := MmcIoReadWriteDirect(Card, False, 0, SdioCccrInterruptPending, 0, @Pending);
  if Result <> SdioOk then
    Exit;
  Count := 0;
  for Index := 1 to 7 do
    if (Pending and (1 shl Index)) <> 0 then
    begin
      if Index > Card^.FunctionCount then
        Result := SdioErrorInvalid
      else if Assigned(Card^.Functions[Index].InterruptHandler) then
      begin
        Card^.Functions[Index].InterruptHandler(@Card^.Functions[Index]);
        Inc(Count);
      end
      else
        Result := SdioErrorInvalid;
    end;
  if Count > 0 then
    Result := Count;
end;

procedure SdioSignalInterrupt(Card: PSdioCard);
begin
  Card^.InterruptPending := True;
  if Assigned(Card^.WakeWorker) then
    Card^.WakeWorker(Card);
end;

procedure SdioRunInterrupts(Card: PSdioCard);
begin
  if Card^.InterruptClaims = 0 then
    Exit;
  SdioProcessPendingInterrupts(Card);
  if not Card^.InterruptPending and SdioHostHasInterrupt(Card^.Host) then
    Card^.Host^.EnableSdioInterrupt(Card^.Host^.Context, True);
end;

end.
