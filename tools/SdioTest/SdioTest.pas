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
  The MMC core's SDIO (kernel/drivers/mmc/Drivers.Mmc.Sdio, Rescan)
  against a modelled card (SdioCardModel): the rescan's SDIO first
  (sdio_reset, CMD0, CMD8, CMD5), the CCCR, the common and function
  CIS, high speed and the 4-bit bus, function enable and block size,
  the CMD52/CMD53 argument encodings, sdio_io_rw_ext_helper's split
  into block and byte mode, sdio_align_size, and the interrupt claim,
  pending read and release.
}
program SdioTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  TestChecks,
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard,
  Drivers.Mmc.Sdio,
  Drivers.Mmc.Rescan,
  SdioCardModel;

type
  TRamCard = class(TSdioCardModel)
  public
    Ram: array[1..2, 0..$1FFFF] of Byte;
    Pending: Byte;
    function ReadFunction(Fn: Integer; Address: LongWord): Byte; override;
    procedure WriteFunction(Fn: Integer; Address: LongWord; Value: Byte); override;
  end;

var
  HandlerCalls: Integer;

function TRamCard.ReadFunction(Fn: Integer; Address: LongWord): Byte;
begin
  Result := Ram[Fn, Address];
end;

procedure TRamCard.WriteFunction(Fn: Integer; Address: LongWord; Value: Byte);
begin
  Ram[Fn, Address] := Value;
end;

procedure CountHandler(Func: PSdioFunction);
begin
  Inc(HandlerCalls);
  { The card lets go of its interrupt once served. }
  TRamCard(Func^.DriverContext).Function0[SdioCccrInterruptPending] := 0;
end;

procedure SetUpCard(Card: TRamCard);
begin
  { CCCR 3.00 / SDIO 3.00, multi-block, high speed, master power. }
  Card.Function0[SdioCccrCccr] := $43;
  Card.Function0[SdioCccrSd] := $03;
  Card.Function0[SdioCccrCapabilities] := SdioCccrCapabilityMultiBlock or SdioCccrCapabilityDirectDuringData;
  Card.Function0[SdioCccrPower] := SdioPowerSupportsMasterControl;
  Card.Function0[SdioCccrSpeed] := SdioSpeedSupportsHighSpeed;
  { The common CIS at 0x1000: MANFID 02d0:4345, FUNCE common (block 64,
    25 MHz: code 0x32 = 2.5 * 10 MHz), VERS_1 "Broadcom". }
  Card.Function0[SdioCccrCis] := $00;
  Card.Function0[SdioCccrCis + 1] := $10;
  Card.Function0[SdioCccrCis + 2] := $00;
  Card.WriteCis($1000, [$20, $04, $D0, $02, $45, $43,
    $22, $04, $00, $40, $00, $32,
    $15, $0C, $01, $00, Ord('B'), Ord('r'), Ord('o'), Ord('a'), Ord('d'), Ord('c'), Ord('o'), Ord('m'), $00, $FF,
    $80, $02, $AA, $BB,
    $FF]);
  { Function 1: FBR class 0, CIS at 0x1100 (FUNCE function, 42 bytes:
    max block 64, enable timeout 10 x 10 ms), MANFID 02d0:4345.
    Function 2: class 0xF with extended 0x07, block 512. }
  Card.Function0[$100 + SdioFbrStandardInterface] := $00;
  Card.Function0[$100 + SdioFbrCis] := $00;
  Card.Function0[$100 + SdioFbrCis + 1] := $11;
  Card.WriteCis($1100, [$20, $04, $D0, $02, $45, $43, $22, 42, $01]);
  Card.Function0[$1100 + 9 + 12 - 1] := $40;
  Card.Function0[$1100 + 9 + 28 - 1] := 10;
  Card.Function0[$1100 + 9 + 42 - 1] := $FF;
  Card.Function0[$200 + SdioFbrStandardInterface] := $0F;
  Card.Function0[$200 + SdioFbrStandardInterfaceExtension] := $07;
  Card.Function0[$200 + SdioFbrCis] := $00;
  Card.Function0[$200 + SdioFbrCis + 1] := $12;
  Card.WriteCis($1200, [$22, 42, $01]);
  Card.Function0[$1200 + 2 + 13] := $02;
  Card.Function0[$1200 + 2 + 28] := 5;
  Card.Function0[$1200 + 2 + 42] := $FF;
end;

procedure TestAttach;
var
  Card: TRamCard;
  Sdio: TSdioCard;
  MemoryCard: TMmcCard;
  Failure: TMmcAttachFailure;
  IsSdio: Boolean;
  Error: LongInt;
  Buffer: array[0..1999] of Byte;
  Readback: array[0..1999] of Byte;
  Index: Integer;
  Value: LongWord;
begin
  Card := TRamCard.Create(2);
  SetUpCard(Card);
  Check(MmcAttachAnyCard(@Card.Host, MemoryCard, @Sdio, IsSdio, Failure) and IsSdio, 'an SDIO card attaches');
  Check(Card.Log[0] = '52 R f0 00006', 'the rescan reads ABORT first (sdio_reset)');
  Check(Card.Log[1] = '52 W f0 00006=08', 'and writes RES');
  Check(Card.OperatingConditionCalls = 2, 'CMD5 probe, then CMD5 with the voltages');
  Check(Card.Selected, 'the card selected (CMD7 with its RCA)');
  Check(Sdio.Rca = 1, 'the RCA kept');
  Check(Sdio.FunctionCount = 2, 'two functions');
  Check(Sdio.Cccr.CccrVersion = 3, 'CCCR 3.00');
  Check(Sdio.Cccr.SdioVersion = 4, 'SDIO 3.00');
  Check(Sdio.Cccr.MultiBlock, 'multi-block');
  Check(Sdio.Cccr.HighPower, 'master power control');
  Check(Sdio.Cccr.HighSpeed and (Sdio.HighSpeedMaximumHertz = 50000000), 'high speed, 50 MHz');
  Check((Sdio.CisVendor = $02D0) and (Sdio.CisDevice = $4345), 'common MANFID 02d0:4345');
  Check(Sdio.CisBlockSize = 64, 'FUNCE common block size 64');
  Check(Sdio.CisMaximumHertz = 25000000, 'FUNCE common speed 25 MHz');
  Check(StrComp(@Sdio.Info[0], 'Broadcom') = 0, 'VERS_1 string');
  Check(Sdio.Tuples.Count = 1, 'the vendor tuple 0x80 kept');
  Check(Sdio.InHighSpeed and (Card.Timing = MmcTimingSdHighSpeed), 'the SD HS timing');
  Check(Card.ClockHertz = 50000000, 'the clock at 50 MHz');
  Check((Card.BusWidth = MmcBusWidth4) and ((Card.Function0[SdioCccrInterface] and 3) = SdioBusWidth4Bit),
    'the 4-bit bus on card and host');
  Check((Card.Function0[SdioCccrSpeed] and SdioSpeedEnableHighSpeed) <> 0, 'EHS set');
  Check((Sdio.Functions[1].Vendor = $02D0) and (Sdio.Functions[1].Device = $4345), 'function 1 MANFID');
  Check(Sdio.Functions[1].MaximumBlockSize = 64, 'function 1 FUNCE block size');
  Check(Sdio.Functions[1].EnableTimeoutMilliseconds = 100, 'function 1 enable timeout (x10 ms)');
  Check(Sdio.Functions[2].InterfaceClass = 7, 'function 2 extended interface code');
  Check((Sdio.Functions[2].Vendor = $02D0) and (Sdio.Functions[2].Device = $4345),
    'function 2 without MANFID takes the card''s');
  Check(Sdio.Functions[2].MaximumBlockSize = 512, 'function 2 block size 512');

  Card.Log.Clear;
  Check(SdioEnableFunction(@Sdio.Functions[1]) = SdioOk, 'function 1 enabled');
  Check((Card.Function0[SdioCccrIoEnable] and 2) <> 0, 'IOEx bit 1');
  Check(SdioSetBlockSize(@Sdio.Functions[1], 64) = SdioOk, 'block size 64');
  Check((Card.Function0[$110] = 64) and (Card.Function0[$111] = 0), 'the FBR block size bytes');
  Check(SdioSetBlockSize(@Sdio.Functions[2], 0) = SdioOk, 'block size by default');
  Check(Sdio.Functions[2].CurrentBlockSize = 512, 'the default is min(512, max_blksize, host)');
  Check(SdioSetBlockSize(@Sdio.Functions[2], 1024) = SdioErrorInvalid, 'above the host''s max_blk_size refused');

  { CMD53: 1500 bytes with 64-byte blocks: 23 blocks (1472), then 28 in
    byte mode (sdio_io_rw_ext_helper). }
  for Index := 0 to High(Buffer) do
    Buffer[Index] := Byte(Index * 7);
  Card.Log.Clear;
  Error := SdioMemcpyToIo(@Sdio.Functions[1], $8000, @Buffer[0], 1500);
  Check(Error = SdioOk, 'memcpy_toio');
  Check((Card.Log.Count = 2) and (Card.Log[0] = '53 W f1 08000 inc block 23x64') and
    (Card.Log[1] = '53 W f1 085C0 inc bytes 28'), 'split into 23 blocks and 28 bytes: ' + Card.Log.CommaText);
  Error := SdioMemcpyFromIo(@Sdio.Functions[1], @Readback[0], $8000, 1500);
  Check((Error = SdioOk) and CompareMem(@Buffer[0], @Readback[0], 1500), 'read back the same');
  Card.Log.Clear;
  Error := SdioMemcpyToIo(@Sdio.Functions[1], $8000, @Buffer[0], 64);
  Check(Card.Log[0] = '53 W f1 08000 inc bytes 64', 'one block''s worth goes in byte mode');
  Card.Log.Clear;
  Error := SdioWritesb(@Sdio.Functions[2], $8000, @Buffer[0], 512);
  Check(Card.Log[0] = '53 W f2 08000 fix bytes 512', 'readsb/writesb: fixed address, 512 written as 0');
  Card.Log.Clear;
  Error := SdioWritesb(@Sdio.Functions[2], $8000, @Buffer[0], 2000);
  Check((Card.Log[0] = '53 W f2 08000 fix block 3x512') and (Card.Log[1] = '53 W f2 08000 fix bytes 464'),
    'f2: 3 blocks of 512 and 464 bytes');
  SdioWriteLong(@Sdio.Functions[1], $11223344, $1000C, Error);
  Value := SdioReadLong(@Sdio.Functions[1], $1000C, Error);
  Check((Error = SdioOk) and (Value = $11223344), 'readl/writel through CMD53');
  Check(Card.Ram[1, $1000C] = $44, 'little endian');
  SdioWriteByte(@Sdio.Functions[1], $5A, $1000A, Error);
  Check((Error = SdioOk) and (SdioReadByte(@Sdio.Functions[1], $1000A, Error) = $5A), 'readb/writeb');
  SdioFunction0WriteByte(@Sdio.Functions[1], 1, $10, Error);
  Check(Error = SdioErrorInvalid, 'f0 writes outside 0xF0-0xFF refused');
  SdioFunction0WriteByte(@Sdio.Functions[1], $A5, $F2, Error);
  Check((Error = SdioOk) and (Card.Function0[$F2] = $A5), 'f0 vendor byte written');

  { sdio_align_size with 64-byte blocks on function 1. }
  Check(SdioAlignSize(@Sdio.Functions[1], 1) = 4, 'align: 1 -> 4');
  Check(SdioAlignSize(@Sdio.Functions[1], 64) = 64, 'align: 64 -> 64');
  Check(SdioAlignSize(@Sdio.Functions[1], 65) = 128, 'align: 65 -> 128 (whole blocks)');
  Check(SdioAlignSize(@Sdio.Functions[2], 513) = 1024, 'align on f2: 513 -> 1024');

  { Interrupts. }
  HandlerCalls := 0;
  Sdio.Functions[1].DriverContext := Card;
  Check(SdioClaimInterrupt(@Sdio.Functions[1], @CountHandler) = SdioOk, 'interrupt claimed');
  Check(Card.Function0[SdioCccrInterruptEnable] = $03, 'IENx: function 1 and master');
  Check(SdioClaimInterrupt(@Sdio.Functions[1], @CountHandler) = SdioErrorBusy, 'a second claim is EBUSY');
  Card.Function0[SdioCccrInterruptPending] := $02;
  Check(SdioProcessPendingInterrupts(@Sdio) = 1, 'the pending function''s handler ran');
  Check(HandlerCalls = 1, 'once');
  Card.Function0[SdioCccrInterruptPending] := $04;
  Check(SdioProcessPendingInterrupts(@Sdio) = SdioErrorInvalid, 'pending with no handler: EINVAL');
  Check(SdioReleaseInterrupt(@Sdio.Functions[1]) = SdioOk, 'interrupt released');
  Check(Card.Function0[SdioCccrInterruptEnable] = 0, 'IENx cleared with the master bit');
  Check(SdioDisableFunction(@Sdio.Functions[1]) = SdioOk, 'function 1 disabled');
  Check((Card.Function0[SdioCccrIoEnable] and 2) = 0, 'IOEx bit cleared');
  Card.Free;
end;

procedure TestNoSdio;
var
  Card: TRamCard;
  Sdio: TSdioCard;
  Failure: PChar;
begin
  Card := TRamCard.Create(1);
  Card.VoltageWindow := 0;
  Check(MmcAttachSdio(@Card.Host, @Sdio, Failure) = SdioErrorInvalid, 'no shared voltage: EINVAL');
  Check(StrComp(Failure, 'no voltage the host and card share') = 0, 'and the reason');
  Card.Free;
end;

procedure TestEncodings;
var
  Card: TRamCard;
  Sdio: TSdioCard;
  Value: Byte;
begin
  Card := TRamCard.Create(1);
  Sdio.Host := @Card.Host;
  Check(MmcIoReadWriteDirect(@Sdio, False, 8, 0, 0, @Value) = SdioErrorInvalid, 'CMD52: function above 7 refused');
  Check(MmcIoReadWriteDirect(@Sdio, False, 1, $20000, 0, @Value) = SdioErrorInvalid,
    'CMD52: address above 17 bits refused');
  Check(MmcIoReadWriteDirect(@Sdio, False, 2, 0, 0, @Value) = SdioErrorInvalid,
    'R5 FUNCTION_NUMBER: EINVAL');
  Card.Free;
end;

begin
  TestAttach;
  TestNoSdio;
  TestEncodings;
  FinishChecks('SDIO core');
end.
