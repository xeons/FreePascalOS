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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  A Realtek PCI Express card reader as a modelled PCI function
  (Driver.PciModel's TPciModelBus) for the rtsx-pci driver's tests: the
  model of tools/RtsxPciReplayTest/linux/harness.c, the same on both
  sides, so the Pascal PCR's accesses can be compared line by line
  with Linux's own code's (see there for the model's rules):

    internal registers (16384, the 14-bit address) behind HAIMR and the
    command buffer; the PHY behind PHYRWCTL; the eFuse controls'
    transfer end; the command buffer run when HCBCTLR is started, its
    READ and CHECK results at the buffer's start, TRANS_OK_INT or
    TRANS_FAIL_INT after; BIPR's presence bits the test's, the rest
    write-1-to-clear, the message interrupt raised for BIPR & BIER;
    every access logged (Trace) once Logging is on

  An SD card can sit in the slot (TModelSdCard, set Card): a command
  run that starts SD_TRANSFER does the card's part there (Linux's SD
  host programs it so, rtsx_pci_sdmmc.c): the command's response in
  SD_CMD0-4 or the ping-pong buffer, short data through the ping-pong
  buffer, block data by the ADMA table at HDBAR when HDBCTLR is
  triggered (the rest of the run waits for it, as the chip's does).
}
unit RtsxReaderModel;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Relay.PciPolicy,
  Driver.PciModel;

const
  ModelInterruptBits = LongWord($FFC00000);
  ModelStatusBits = LongWord($000F0000);
  ModelTransOk = LongWord(1) shl 29;
  ModelTransFail = LongWord(1) shl 28;
  ModelDataDone = LongWord(1) shl 30;
  ModelSdInt = LongWord(1) shl 25;
  ModelSdExist = LongWord(1) shl 16;
  ModelSdWriteProtect = LongWord(1) shl 19;
  ModelSdOcInt = LongWord(1) shl 22;
  ModelRegisterCount = 16384;

type
  TModelSdCard = class;

  TRtsxReaderModel = class(TPciModelBus)
  private
    FHaimr: LongWord;
    { A run waiting for the DMA (the command index to go on from). }
    FParked: Boolean;
    FParkedIndex: LongInt;
    FParkedCount: LongInt;
    FParkedResults: LongInt;
    FParkedAddress: QWord;
    FInWrite: Boolean;
    function Mmio32(Offset: LongWord): LongWord;
    procedure SetMmio32(Offset: LongWord; Value: LongWord);
    procedure RunCommands(Control: LongWord);
    procedure ContinueRun;
    procedure FinishRun(Failed: Boolean);
    procedure TriggerDma(Control: LongWord);
  protected
    function ReadBar(Index: LongWord; Offset: QWord; Width: LongWord): LongWord; override;
    procedure WriteBar(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord); override;
  public
    Regs: array[0..ModelRegisterCount - 1] of Byte;
    Phy: array[0..255] of Word;
    Mmio: array[0..63] of Byte;
    Bipr: LongWord;
    Trace: TStringList;
    Logging: Boolean;
    Card: TModelSdCard;
    { The golden SD host replay's card (model_card of linux/model.inc),
      when there is no Card: a run starting SD_TRANSFER ends it at once,
      the response the command's own bytes (SD_CMD0's start bits
      cleared); a DMA one (SD_TM_AUTO_READ_2, SD_TM_AUTO_WRITE_3 from
      the ring buffer) waits for HDBCTLR, which logs the ADMA table. }
    EchoCard: Boolean;
    { The card's interrupt: the interrupt resource raised. }
    InterruptResource: LongWord;
    { Counters. }
    CommandRuns: LongInt;
    DmaRuns: LongInt;
    constructor Create(DeviceId: Word; Pattern: Boolean);
    destructor Destroy; override;
    procedure Line(const Text: string);
    procedure RegisterWrite(Address: LongWord; Mask, Data: Byte);
    { SD_BUS_STAT's line bits from the card. }
    procedure UpdateLines;
    { BIPR & BIER: the interrupt raised. True if it was. }
    function RaiseIfPending: Boolean;
    function ReadConfig(Offset, Width: LongWord; out Value: LongWord): LongInt; override;
    function WriteConfig(Offset, Width: LongWord; Value: LongWord): LongInt; override;
    { The slot's presence bits (and an SD_INT to tell it). }
    procedure SetPresence(Exist: LongWord; Interrupt: LongWord);
  end;

  { What a card did with a command: its response, or none (a timeout). }
  TModelResponse = record
    Answered: Boolean;
    Bytes: array[0..16] of Byte;
  end;

  { An SD card (SDHC, 4-bit, UHS-I SDR104 if asked) behind the reader:
    the SD Physical Layer's states as the MMC core walks them. }
  TModelSdCard = class
  private
    FModel: TRtsxReaderModel;
    FState: LongInt;
    FApplication: Boolean;
    FRca: Word;
    FSelected: Boolean;
    FBlockLength: LongWord;
    FMultipleAddress: LongWord;
    FMultipleIsRead: Boolean;
    FMultipleActive: Boolean;
    FSwitchArgument: LongWord;
    function Status: LongWord;
    procedure R1(var Response: TModelResponse; Opcode: Byte; Value: LongWord);
  public
    Blocks: array of Byte;
    BlockCount: LongWord;
    Uhs: Boolean;
    Signal180: Boolean;
    { CMD11 answered, the lines held low until the host's clock stops
      for the voltage switch. }
    Switching: Boolean;
    { The RX sample points at which a tuning block reads well (bit per
      phase; 0: tuning fails). }
    GoodPhases: LongWord;
    { Taken out: answers nothing from now. }
    Removed: Boolean;
    { Taken out after this many blocks moved (0: not). }
    RemoveAfterBlocks: LongWord;
    BlocksMoved: LongWord;
    WriteProtect: Boolean;
    { Counters. }
    Commands: LongInt;
    TuningBlocks: LongInt;
    LastOpcode: Byte;
    constructor Create(Model: TRtsxReaderModel; Count: LongWord);
    { Taken out of the slot: no answers, the slot empty, SD_INT. }
    procedure TakeOut;
    { The command in SD_CMD0-4 (the response bytes as the chip keeps
      them: SD_CMD0-4 for a 48-bit one, the ping-pong buffer's 16 for
      R2). }
    function Command(Opcode: Byte; Argument: LongWord): TModelResponse;
    { A block's data for a read (Into: Bytes) and a write's taken. }
    function ReadData(Opcode: Byte; Into: PByte; Bytes: LongWord): Boolean;
    function WriteData(From: PByte; Bytes: LongWord): Boolean;
  end;

function LowHex(Value: QWord; Digits: LongInt): string;

implementation

const
  RtsxHcbar = $00;
  RtsxHcbctlr = $04;
  RtsxHdbar = $08;
  RtsxHdbctlr = $0C;
  RtsxHaimr = $10;
  RtsxBipr = $14;
  RtsxBier = $18;
  RtsxDumReg = $1C;
  HaimrWrite = LongWord(1) shl 30;
  { Internal registers (rtsx_pci.h), 14-bit. }
  PhyRwCtl = $FE3C and $3FFF;
  PhyData0 = $FE3D and $3FFF;
  PhyData1 = $FE3E and $3FFF;
  PhyAddr = $FE3F and $3FFF;
  EfuseCtl5261 = $FC30 and $3FFF;
  EfuseCtl525A = $FC32 and $3FFF;
  SdCmd0 = $FDA9 and $3FFF;
  SdCfg2 = $FDA1 and $3FFF;
  SdByteCntL = $FDAF and $3FFF;
  SdByteCntH = $FDB0 and $3FFF;
  SdBlockCntL = $FDB1 and $3FFF;
  SdBlockCntH = $FDB2 and $3FFF;
  SdTransfer = $FDB3 and $3FFF;
  { SD_BUS_STAT: SD_CLK_FORCE_STOP 40, SD_DAT3..0_STATUS 10..02,
    SD_CMD_STATUS 01. }
  SdBusStat = $FDA5 and $3FFF;
  SdClkForceStop = $40;
  SdLineStatus = $1F;
  SdVprxCtl = $FC2B and $3FFF;
  CardDataSource = $FD5B and $3FFF;
  PpbufBase2 = $FA00 and $3FFF;
  SdTransferStart = $80;
  SdTransferEnd = $40;
  SdStatIdle = $20;
  SdTransferErr = $10;
  SdTmModeMask = $0F;
  SdTmNormalRead = $0C;
  SdTmAutoRead2 = $0E;
  SdTmAutoWrite3 = $01;
  SdTmCmdRsp = $08;
  SdTmAutoTuning = $0F;
  { SD_CFG2's response length: 0 none, 1 six bytes, 2 seventeen. }
  SdRspLengthMask = $03;
  SdRspLength6 = $01;
  SdRspLength17 = $02;
  { CARD_DATA_SOURCE: PINGPONG_BUFFER (else RING_BUFFER, the DMA). }
  PingpongBuffer = $01;
  WriteRegCmd = 1;
  ReadRegCmd = 0;
  CheckRegCmd = 2;
  ModelDmaBase = QWord($10000000);
  { The SD states (the card status's CURRENT_STATE). }
  StateIdle = 0;
  StateReady = 1;
  StateIdent = 2;
  StateStandby = 3;
  StateTransfer = 4;
  StateData = 5;
  StateReceive = 6;

function LowHex(Value: QWord; Digits: LongInt): string;
begin
  Result := LowerCase(IntToHex(Value, Digits));
end;

constructor TRtsxReaderModel.Create(DeviceId: Word; Pattern: Boolean);
var
  Index: LongInt;
begin
  inherited Create($10EC, DeviceId, $FF0000);
  Trace := TStringList.Create;
  Identity.ConfigurationBytes := 4096;
  Identity.SubsystemVendorId := $17AA;
  Identity.SubsystemId := $504A;
  Layout.ConfigurationBytes := 4096;
  SetBar(0, GrantResourceMemory, $1000, True);
  SetBar(1, GrantResourceMemory, $1000, True);
  SetMessageInterrupt(GrantPciMessageMsi);
  InterruptResource := GrantPciMessageResource;
  FillChar(Regs, SizeOf(Regs), 0);
  FillChar(Phy, SizeOf(Phy), 0);
  FillChar(Mmio, SizeOf(Mmio), 0);
  if Pattern then
  begin
    for Index := 0 to ModelRegisterCount - 1 do
      Regs[Index] := Byte(Index * 131 + 7);
    for Index := 0 to 255 do
      Phy[Index] := Word(Index * $0101 + $1234);
    for Index := $700 to $8FF do
      Config[Index] := Byte(Index * 29 + 3);
    Mmio[RtsxDumReg] := $5A;
  end;
  FHaimr := 0;
  Bipr := ModelSdExist;
  Config[$2C] := $AA;
  Config[$2D] := $17;
  Config[$2E] := $4A;
  Config[$2F] := $50;
  { PCI Express, version 2, an endpoint. }
  AddCapability($40, $10, 60);
  Config[$42] := $02;
  if Pattern then
  begin
    Config[$50] := $03;
    Config[$51] := $01;
    Config[$69] := $04;
    Config[$108] := $0F;
  end
  else
    Config[$50] := $02;
  Config[$100] := $1E;
  Config[$102] := $01;
end;

destructor TRtsxReaderModel.Destroy;
begin
  Card.Free;
  Trace.Free;
  inherited Destroy;
end;

procedure TRtsxReaderModel.Line(const Text: string);
begin
  if Logging then
    Trace.Add(Text);
end;

function TRtsxReaderModel.Mmio32(Offset: LongWord): LongWord;
begin
  Result := PLongWord(@Mmio[Offset])^;
end;

procedure TRtsxReaderModel.SetMmio32(Offset: LongWord; Value: LongWord);
begin
  PLongWord(@Mmio[Offset])^ := Value;
end;

procedure TRtsxReaderModel.RegisterWrite(Address: LongWord; Mask, Data: Byte);
var
  Value: Byte;
  PhyAddress: Byte;
begin
  Address := Address and $3FFF;
  Regs[Address] := (Regs[Address] and not Mask) or (Data and Mask);
  if Address = PhyRwCtl then
  begin
    Value := Regs[Address];
    if (Value and $80) <> 0 then
    begin
      PhyAddress := Regs[PhyAddr];
      if (Value and $01) <> 0 then
        Phy[PhyAddress] := Regs[PhyData0] or (Word(Regs[PhyData1]) shl 8)
      else
      begin
        Regs[PhyData0] := Byte(Phy[PhyAddress]);
        Regs[PhyData1] := Byte(Phy[PhyAddress] shr 8);
      end;
      Regs[Address] := Regs[Address] and $7F;
    end;
  end;
  if (Address = EfuseCtl5261) or (Address = EfuseCtl525A) then
    Regs[Address] := Regs[Address] and $7F;
  if (Address = SdBusStat) and (Card <> nil) then
  begin
    { The voltage switch stops the clock: the card switched lets its
      lines go. }
    if (Mask and Data and SdClkForceStop) <> 0 then
      Card.Switching := False;
    UpdateLines;
  end;
end;

procedure TRtsxReaderModel.UpdateLines;
begin
  { The CMD and DAT lines: high unless a card holds them low (CMD11's
    switch under way, or no card). }
  Regs[SdBusStat] := Regs[SdBusStat] and not SdLineStatus;
  if (Card <> nil) and not Card.Removed and not Card.Switching then
    Regs[SdBusStat] := Regs[SdBusStat] or SdLineStatus;
end;

function TRtsxReaderModel.RaiseIfPending: Boolean;
begin
  Result := (Bipr and Mmio32(RtsxBier) and ModelInterruptBits) <> 0;
  if Result then
    RaiseInterrupt(InterruptResource);
end;

procedure TRtsxReaderModel.SetPresence(Exist: LongWord; Interrupt: LongWord);
begin
  Bipr := (Bipr and not ModelStatusBits) or Exist or Interrupt;
end;

procedure TRtsxReaderModel.FinishRun(Failed: Boolean);
begin
  if Failed then
    Bipr := Bipr or ModelTransFail
  else
    Bipr := Bipr or ModelTransOk;
  RaiseIfPending;
end;

{ The card's part of a run: SD_TRANSFER started. False: the transfer
  did not end (its CHECK fails the run). Parks the run for ADMA. }
function CardTransfer(Model: TRtsxReaderModel; Value: Byte; out Park: Boolean): Boolean;
var
  Card: TModelSdCard;
  Mode: Byte;
  Opcode: Byte;
  Argument: LongWord;
  Response: TModelResponse;
  Index: LongInt;
  ResponseType: Byte;
  Bytes: LongWord;
begin
  Park := False;
  Result := True;
  Card := Model.Card;
  Mode := Value and SdTmModeMask;
  Opcode := Model.Regs[SdCmd0] and $3F;
  Argument := (LongWord(Model.Regs[SdCmd0 + 1]) shl 24) or (LongWord(Model.Regs[SdCmd0 + 2]) shl 16) or
    (LongWord(Model.Regs[SdCmd0 + 3]) shl 8) or Model.Regs[SdCmd0 + 4];
  ResponseType := Model.Regs[SdCfg2];
  Model.Regs[SdTransfer] := Model.Regs[SdTransfer] and not (SdTransferEnd or SdStatIdle or SdTransferErr);
  if (Card = nil) or Card.Removed then
    Exit(False);
  if Mode = SdTmAutoWrite3 then
  begin
    { The data of a command sent before: from the ping-pong buffer
      (sd_write_data) or by ADMA (sd_write_long_data). }
    Bytes := LongWord(Model.Regs[SdByteCntL] or (Model.Regs[SdByteCntH] shl 8)) *
      LongWord(Model.Regs[SdBlockCntL] or (Model.Regs[SdBlockCntH] shl 8));
    if (Model.Regs[CardDataSource] and PingpongBuffer) <> 0 then
    begin
      Result := Card.WriteData(@Model.Regs[PpbufBase2], Bytes);
      Model.Regs[SdTransfer] := Model.Regs[SdTransfer] or SdTransferEnd or SdStatIdle;
      Exit;
    end;
    Park := True;
    Exit;
  end;
  { The command (and its data for a read). }
  Response := Card.Command(Opcode, Argument);
  if not Response.Answered then
    Exit(False);
  if (ResponseType and SdRspLengthMask) = SdRspLength17 then
  begin
    for Index := 0 to 15 do
      Model.Regs[PpbufBase2 + LongWord(Index)] := Response.Bytes[Index];
  end
  else if (ResponseType and SdRspLengthMask) = SdRspLength6 then
    for Index := 0 to 4 do
      Model.Regs[SdCmd0 + LongWord(Index)] := Response.Bytes[Index];
  case Mode of
    SdTmNormalRead, SdTmAutoTuning:
      begin
        Bytes := LongWord(Model.Regs[SdByteCntL] or (Model.Regs[SdByteCntH] shl 8));
        if Bytes > 512 then
          Bytes := 512;
        if Mode = SdTmAutoTuning then
        begin
          Inc(Card.TuningBlocks);
          if (Card.GoodPhases and (LongWord(1) shl (Model.Regs[SdVprxCtl] and $1F))) = 0 then
            Exit(False);
        end;
        if not Card.ReadData(Opcode, @Model.Regs[PpbufBase2], Bytes) then
          Exit(False);
      end;
    SdTmAutoRead2:
      begin
        Park := True;
        Exit;
      end;
  end;
  Model.Regs[SdTransfer] := Model.Regs[SdTransfer] or SdTransferEnd or SdStatIdle;
end;

procedure TRtsxReaderModel.RunCommands(Control: LongWord);
begin
  FParkedCount := LongInt((Control and $00FFFFFF) div 4);
  FParkedAddress := Mmio32(RtsxHcbar);
  FParkedIndex := 0;
  FParkedResults := 0;
  Inc(CommandRuns);
  if DeviceMemory(FParkedAddress, QWord(FParkedCount) * 4) = nil then
  begin
    Line('CMD fault ' + LowHex(FParkedAddress, 8));
    Exit;
  end;
  ContinueRun;
end;

procedure TRtsxReaderModel.ContinueRun;
var
  Buffer: PByte;
  Entry: LongWord;
  Kind: LongWord;
  Address: LongWord;
  Mask, Data, Now: Byte;
  Failed: Boolean;
  Park: Boolean;
begin
  Buffer := DeviceMemory(FParkedAddress, QWord(FParkedCount) * 4);
  Failed := False;
  FParked := False;
  while (FParkedIndex < FParkedCount) and not Failed do
  begin
    Entry := PLongWord(Buffer + FParkedIndex * 4)^;
    Inc(FParkedIndex);
    Kind := Entry shr 30;
    Address := (Entry shr 16) and $3FFF;
    Mask := (Entry shr 8) and $FF;
    Data := Entry and $FF;
    case Kind of
      WriteRegCmd:
        begin
          Line(Format('CMD W %s %s %s', [LowHex(Address, 4), LowHex(Mask, 2), LowHex(Data, 2)]));
          RegisterWrite(Address, Mask, Data);
          if (Address = SdTransfer) and ((Data and SdTransferStart) <> 0) and (Card <> nil) then
          begin
            if not CardTransfer(Self, Data, Park) then
              Regs[SdTransfer] := Regs[SdTransfer] or SdTransferErr
            else if Park then
            begin
              FParked := True;
              Exit;
            end;
          end
          else if (Address = SdTransfer) and ((Data and SdTransferStart) <> 0) and EchoCard then
          begin
            Regs[SdTransfer] := Regs[SdTransfer] and not (SdTransferEnd or SdStatIdle or SdTransferErr);
            Regs[SdCmd0] := Regs[SdCmd0] and $3F;
            if ((Data and SdTmModeMask) = SdTmAutoRead2) or (((Data and SdTmModeMask) = SdTmAutoWrite3) and
              ((Regs[CardDataSource] and PingpongBuffer) = 0)) then
            begin
              FParked := True;
              Exit;
            end;
            Regs[SdTransfer] := Regs[SdTransfer] or SdTransferEnd or SdStatIdle;
          end;
        end;
      ReadRegCmd:
        begin
          Now := Regs[Address];
          Line(Format('CMD R %s = %s', [LowHex(Address, 4), LowHex(Now, 2)]));
          Buffer[FParkedResults] := Now;
          Inc(FParkedResults);
        end;
      CheckRegCmd:
        begin
          Now := Regs[Address];
          Line(Format('CMD C %s %s %s = %s', [LowHex(Address, 4), LowHex(Mask, 2), LowHex(Data, 2),
            LowHex(Now, 2)]));
          Buffer[FParkedResults] := Now;
          Inc(FParkedResults);
          if (Now and Mask) <> (Data and Mask) then
            Failed := True;
        end;
    else
      Line('CMD ? ' + LowHex(Entry, 8));
    end;
  end;
  FinishRun(Failed);
end;

procedure TRtsxReaderModel.TriggerDma(Control: LongWord);
var
  Table: PByte;
  Entry: QWord;
  Index: LongInt;
  Address: QWord;
  Length: LongWord;
  Memory: PByte;
  IsRead: Boolean;
  Good: Boolean;
begin
  Inc(DmaRuns);
  IsRead := ((Control shr 29) and 1) <> 0;
  if EchoCard and (Card = nil) then
  begin
    for Index := 0 to 63 do
    begin
      Table := DeviceMemory(Mmio32(RtsxHdbar) + QWord(Index) * 8, 8);
      if Table = nil then
      begin
        Line('DMA fault ' + LowHex(Mmio32(RtsxHdbar), 8));
        Break;
      end;
      Entry := PQWord(Table)^;
      Line('DMA ' + LowHex(Entry, 16));
      if (Entry and $02) <> 0 then
        Break;
    end;
    if not FParked then
    begin
      Bipr := Bipr or ModelTransFail;
      RaiseIfPending;
      Exit;
    end;
    Regs[SdTransfer] := Regs[SdTransfer] or SdTransferEnd or SdStatIdle;
    Bipr := Bipr or ModelDataDone;
    ContinueRun;
    Exit;
  end;
  if not FParked or (Card = nil) then
  begin
    Bipr := Bipr or ModelTransFail;
    RaiseIfPending;
    Exit;
  end;
  Table := DeviceMemory(Mmio32(RtsxHdbar), 8);
  Good := Table <> nil;
  Index := 0;
  while Good do
  begin
    Table := DeviceMemory(Mmio32(RtsxHdbar) + QWord(Index) * 8, 8);
    if Table = nil then
    begin
      Good := False;
      Break;
    end;
    Entry := PQWord(Table)^;
    Address := Entry shr 32;
    if (Identity.DeviceId = $5261) or (Identity.DeviceId = $5228) then
      Length := ((Entry shr 16) and $FFFF) or (((Entry shr 6) and $3FF) shl 16)
    else
      Length := (Entry shr 12) and $FFFFF;
    Memory := DeviceMemory(Address, Length);
    if Memory = nil then
    begin
      Good := False;
      Break;
    end;
    if IsRead then
      Good := Card.ReadData(Card.LastOpcode, Memory, Length)
    else
      Good := Card.WriteData(Memory, Length);
    if (Entry and $02) <> 0 then
      Break;
    Inc(Index);
  end;
  if Good then
  begin
    Regs[SdTransfer] := Regs[SdTransfer] or SdTransferEnd or SdStatIdle;
    Bipr := Bipr or ModelDataDone;
  end
  else
    Regs[SdTransfer] := Regs[SdTransfer] or SdTransferErr;
  ContinueRun;
end;

function TRtsxReaderModel.ReadBar(Index: LongWord; Offset: QWord; Width: LongWord): LongWord;
begin
  case Width of
    1: Result := Mmio[Offset];
    2: Result := PWord(@Mmio[Offset])^;
  else
    if Offset = RtsxHaimr then
      Result := FHaimr
    else if Offset = RtsxBipr then
      Result := Bipr
    else
      Result := Mmio32(Offset);
  end;
  case Width of
    1: Line(Format('R8 %s = %s', [LowHex(Offset, 2), LowHex(Result, 2)]));
    2: Line(Format('R16 %s = %s', [LowHex(Offset, 2), LowHex(Result, 4)]));
  else
    Line(Format('R32 %s = %s', [LowHex(Offset, 2), LowHex(Result, 8)]));
  end;
end;

procedure TRtsxReaderModel.WriteBar(Index: LongWord; Offset: QWord; Width: LongWord; Value: LongWord);
begin
  case Width of
    1:
      begin
        Line(Format('W8 %s %s', [LowHex(Offset, 2), LowHex(Value, 2)]));
        Mmio[Offset] := Byte(Value);
        Exit;
      end;
    2:
      begin
        Line(Format('W16 %s %s', [LowHex(Offset, 2), LowHex(Value, 4)]));
        PWord(@Mmio[Offset])^ := Word(Value);
        Exit;
      end;
  end;
  Line(Format('W32 %s %s', [LowHex(Offset, 2), LowHex(Value, 8)]));
  case Offset of
    RtsxHaimr:
      if (Value and HaimrWrite) <> 0 then
      begin
        RegisterWrite((Value shr 16) and $3FFF, (Value shr 8) and $FF, Value and $FF);
        FHaimr := Value and $FF;
      end
      else
        FHaimr := Regs[(Value shr 16) and $3FFF];
    RtsxBipr:
      Bipr := Bipr and not (Value and ModelInterruptBits);
    RtsxHcbctlr:
      begin
        SetMmio32(Offset, Value);
        if (Value and (LongWord(1) shl 31)) <> 0 then
          RunCommands(Value);
      end;
    RtsxHdbctlr:
      begin
        SetMmio32(Offset, Value);
        if (Value and (LongWord(1) shl 31)) <> 0 then
          TriggerDma(Value);
      end;
  else
    SetMmio32(Offset, Value);
  end;
end;

function TRtsxReaderModel.ReadConfig(Offset, Width: LongWord; out Value: LongWord): LongInt;
begin
  Result := inherited ReadConfig(Offset, Width, Value);
  if (Result = ErrorNone) and not FInWrite then
    Line(Format('CR%d %s = %s', [Width, LowHex(Offset, 3), LowHex(Value, Width * 2)]));
end;

function TRtsxReaderModel.WriteConfig(Offset, Width: LongWord; Value: LongWord): LongInt;
begin
  Line(Format('CW%d %s %s', [Width, LowHex(Offset, 3), LowHex(Value, Width * 2)]));
  { The policy's own read of the register is not the driver's. }
  FInWrite := True;
  try
    Result := inherited WriteConfig(Offset, Width, Value);
  finally
    FInWrite := False;
  end;
  if Result <> ErrorNone then
    Line(Format('CW refused %s (%d)', [LowHex(Offset, 3), Result]));
end;

{ --- TModelSdCard ------------------------------------------------------------- }

constructor TModelSdCard.Create(Model: TRtsxReaderModel; Count: LongWord);
var
  Index: LongInt;
begin
  inherited Create;
  FModel := Model;
  BlockCount := Count;
  SetLength(Blocks, QWord(Count) * 512);
  for Index := 0 to LongInt(Count) * 512 - 1 do
    Blocks[Index] := Byte(Index * 7 + Index div 512);
  FState := StateIdle;
  FBlockLength := 512;
  FRca := $1234;
  Uhs := True;
  GoodPhases := $00FFFF00;
end;

procedure TModelSdCard.TakeOut;
begin
  Removed := True;
  FModel.SetPresence(0, ModelSdInt);
end;

function TModelSdCard.Status: LongWord;
begin
  Result := (LongWord(FState) shl 9) or (LongWord(1) shl 8);
  if FApplication then
    Result := Result or (LongWord(1) shl 5);
end;

procedure TModelSdCard.R1(var Response: TModelResponse; Opcode: Byte; Value: LongWord);
begin
  Response.Answered := True;
  Response.Bytes[0] := Opcode and $3F;
  Response.Bytes[1] := Byte(Value shr 24);
  Response.Bytes[2] := Byte(Value shr 16);
  Response.Bytes[3] := Byte(Value shr 8);
  Response.Bytes[4] := Byte(Value);
end;

function TModelSdCard.Command(Opcode: Byte; Argument: LongWord): TModelResponse;
var
  Application: Boolean;
  Ocr: LongWord;
  Cid: array[0..15] of Byte = ($03, $53, $44, $53, $44, $31, $36, $47, $80, $12, $34, $56, $78, $01, $6A, $01);
  Csd: array[0..15] of Byte;
  CSize: LongWord;
  Index: LongInt;
begin
  Result := Default(TModelResponse);
  if Removed then
    Exit;
  Inc(Commands);
  LastOpcode := Opcode;
  Application := FApplication;
  FApplication := False;
  if Application then
    case Opcode of
      6:
        begin
          R1(Result, Opcode, Status);
          Exit;
        end;
      41:
        begin
          { ACMD41: ready, SDHC, 1.8 V accepted when asked (S18A). }
          Ocr := LongWord($80FF8000) or (LongWord(1) shl 30);
          if Uhs and ((Argument and (LongWord(1) shl 24)) <> 0) then
            Ocr := Ocr or (LongWord(1) shl 24);
          if FState = StateIdle then
            FState := StateReady;
          { R3: no CRC; the index bits all ones. }
          R1(Result, $3F, Ocr);
          Exit;
        end;
      13, 22, 51:
        begin
          R1(Result, Opcode, Status);
          if Opcode = 51 then
            FState := StateData;
          Exit;
        end;
    end;
  case Opcode of
    0:
      begin
        FState := StateIdle;
        FSelected := False;
        Signal180 := False;
        Result.Answered := True;
      end;
    8:
      R1(Result, Opcode, Argument and $FFF);
    55:
      begin
        FApplication := True;
        R1(Result, Opcode, Status or (LongWord(1) shl 5));
      end;
    11:
      begin
        Signal180 := True;
        Switching := True;
        R1(Result, Opcode, Status);
        FModel.UpdateLines;
      end;
    2:
      begin
        FState := StateIdent;
        Result.Answered := True;
        Result.Bytes[0] := $3F;
        for Index := 0 to 14 do
          Result.Bytes[Index + 1] := Cid[Index];
      end;
    3:
      begin
        FState := StateStandby;
        R1(Result, Opcode, (LongWord(FRca) shl 16) or $0500);
      end;
    9:
      begin
        { CSD version 2.0: C_SIZE from the block count (512 KiB units). }
        FillChar(Csd, SizeOf(Csd), 0);
        CSize := BlockCount div 1024 - 1;
        Csd[0] := $40;
        Csd[1] := $0E;
        Csd[3] := $32;
        Csd[4] := $5B;
        Csd[5] := $59;
        Csd[7] := Byte(CSize shr 16) and $3F;
        Csd[8] := Byte(CSize shr 8);
        Csd[9] := Byte(CSize);
        Csd[10] := $7F;
        Csd[11] := $80;
        Csd[12] := $0A;
        Csd[13] := $40;
        if WriteProtect then
          Csd[14] := $10;
        Result.Answered := True;
        Result.Bytes[0] := $3F;
        for Index := 0 to 14 do
          Result.Bytes[Index + 1] := Csd[Index];
      end;
    7:
      begin
        FSelected := (Argument shr 16) = FRca;
        if FSelected then
          FState := StateTransfer
        else
          FState := StateStandby;
        R1(Result, Opcode, Status);
      end;
    13:
      R1(Result, Opcode, Status);
    16:
      begin
        FBlockLength := Argument;
        R1(Result, Opcode, Status);
      end;
    6, 19:
      begin
        if Opcode = 6 then
          FSwitchArgument := Argument;
        R1(Result, Opcode, Status);
        FState := StateData;
      end;
    17, 18:
      begin
        if Argument >= BlockCount then
          R1(Result, Opcode, Status or (LongWord(1) shl 31))
        else
          R1(Result, Opcode, Status);
        FMultipleAddress := Argument;
        FMultipleIsRead := True;
        FMultipleActive := Opcode = 18;
        FState := StateData;
      end;
    24, 25:
      begin
        if Argument >= BlockCount then
          R1(Result, Opcode, Status or (LongWord(1) shl 31))
        else
          R1(Result, Opcode, Status);
        FMultipleAddress := Argument;
        FMultipleIsRead := False;
        FMultipleActive := Opcode = 25;
        FState := StateReceive;
      end;
    12:
      begin
        FMultipleActive := False;
        FState := StateTransfer;
        R1(Result, Opcode, Status);
      end;
  else
    Result.Answered := False;
  end;
end;

{ CMD6's argument's group: 0xF (no change) reads as the default. }
function SwitchedFunction(Argument: LongWord): Byte;
begin
  Result := Argument and $0F;
  if Result = $0F then
    Result := 0;
end;

function TModelSdCard.ReadData(Opcode: Byte; Into: PByte; Bytes: LongWord): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if Removed then
    Exit;
  FState := StateTransfer;
  case Opcode of
    51:
      begin
        { SCR: version 2 (3.0), 4-bit and 1-bit, CMD23 support off. }
        FillChar(Into^, Bytes, 0);
        if Bytes >= 8 then
        begin
          Into[0] := $02;
          Into[1] := $35;
          Into[2] := $80;
        end;
        Exit(True);
      end;
    13:
      begin
        { SD status: 4-bit bus, the rest zero. }
        FillChar(Into^, Bytes, 0);
        Into[0] := $80;
        Exit(True);
      end;
    6:
      begin
        { CMD6's status: every function's group 1 and 4 supported up to
          SDR104 (UHS) or high speed, the asked one switched. }
        FillChar(Into^, Bytes, 0);
        if Bytes >= 64 then
        begin
          Into[0] := $00;
          Into[1] := $C8;
          { Group 4 (current limit) all, group 1 (bus speed) default
            and high speed, or every UHS-I mode. }
          Into[7] := $0F;
          Into[12] := $80;
          Into[13] := $03;
          if Uhs then
            Into[13] := $1F;
          { The functions switched to (or that would be): group 1 in
            byte 16's low half, group 3 and 4 in byte 15's. }
          Into[16] := SwitchedFunction(FSwitchArgument);
          Into[15] := (SwitchedFunction(FSwitchArgument shr 8) shl 4) or SwitchedFunction(FSwitchArgument shr 12);
        end;
        Exit(True);
      end;
    19:
      begin
        { The tuning block (SD Physical Layer 4.2.4.5). }
        for Index := 0 to LongInt(Bytes) - 1 do
          Into[Index] := Byte(Index * 13);
        Exit(True);
      end;
    17, 18:
      begin
        Index := 0;
        while LongWord(Index) < Bytes div 512 do
        begin
          if (RemoveAfterBlocks <> 0) and (BlocksMoved >= RemoveAfterBlocks) then
          begin
            TakeOut;
            Exit(False);
          end;
          if FMultipleAddress >= BlockCount then
            Exit(False);
          Move(Blocks[QWord(FMultipleAddress) * 512], Into[Index * 512], 512);
          Inc(FMultipleAddress);
          Inc(BlocksMoved);
          Inc(Index);
        end;
        Exit(True);
      end;
  end;
end;

function TModelSdCard.WriteData(From: PByte; Bytes: LongWord): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if Removed then
    Exit;
  FState := StateTransfer;
  Index := 0;
  while LongWord(Index) < Bytes div 512 do
  begin
    if (RemoveAfterBlocks <> 0) and (BlocksMoved >= RemoveAfterBlocks) then
    begin
      TakeOut;
      Exit(False);
    end;
    if FMultipleAddress >= BlockCount then
      Exit(False);
    Move(From[Index * 512], Blocks[QWord(FMultipleAddress) * 512], 512);
    Inc(FMultipleAddress);
    Inc(BlocksMoved);
    Inc(Index);
  end;
  Result := True;
end;

end.
