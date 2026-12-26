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
  The igc driver's pure units on the build machine (make igc-test).

  1. Against Linux's own code: tools/IgcLinuxTrace runs Linux 7.3.7's
     igc_mac.c, igc_phy.c, igc_nvm.c, igc_i225.c and igc_base.c on a
     modelled I225 (traces/15f3.trace) and I226 (traces/125c.trace) and
     writes every register access and wait phase by phase: the
     invariants, the reset, the NVM checksum and station address, the
     NVM and GPY firmware versions, init_hw with the 2.5G
     advertisement, EEE on and off, the PHY powered down and up with
     setup_link, the receive FIFO flush, the multicast table, the link
     at 1000 Mbit/s, down, and at 2500 Mbit/s. The Pascal routines run
     the same phases here: each read is answered from the trace, each
     write and wait must be the one Linux made, in order, and the
     routines' answers must be Linux's.
  2. The adapter (igc_main.c's part) on a register file: the queue and
     vector layout, igc_reset's flow control, igc_configure's registers
     (RSS key and table, RCTL, TCTL, SRRCTL, RXDCTL, TXDCTL, MRQC,
     RXCSUM, RLPML), MSI-X (GPIE, the IVARs, the masks), one frame sent
     (its descriptor, the tail, the clean), one received (handed up,
     the descriptor given back), and close (igc_down's writes). The
     expected values are worked out from igc_main.c, igc.h,
     igc_defines.h and igc_base.h by hand.
}
program IgcTest;

{$mode objfpc}{$H+}
{$pointermath on}

uses
  SysUtils,
  Classes,
  TestChecks,
  Drivers.Igc.Registers,
  Drivers.Igc.Hardware,
  Drivers.Igc.Mac,
  Drivers.Igc.Adapter,
  Drivers.Igc.Rings;

const
  TraceDirectory = 'tools/IgcTest/traces/';

{ --- 1. The replay -------------------------------------------------------------- }

type
  TReplay = record
    Name: string;
    Lines: TStringList;
    Position: Integer;
    Failed: Boolean;
    Phase: string;
  end;
  PReplay = ^TReplay;

function NextLine(Replay: PReplay): string;
begin
  if Replay^.Position >= Replay^.Lines.Count then
    Exit('');
  Result := Replay^.Lines[Replay^.Position];
  Inc(Replay^.Position);
end;

procedure Mismatch(Replay: PReplay; const Expected, Actual: string);
begin
  if Replay^.Failed then
    Exit;
  Replay^.Failed := True;
  Check(False, Format('igc %s, phase %s, line %d: Linux %s, Pascal %s',
    [Replay^.Name, Replay^.Phase, Replay^.Position, Expected, Actual]));
end;

function ReplayRead(Context: Pointer; Offset: LongWord): LongWord;
var
  Replay: PReplay;
  Line: string;
  Parts: TStringArray;
begin
  Replay := PReplay(Context);
  Result := 0;
  if Replay^.Failed then
    Exit;
  Line := NextLine(Replay);
  Parts := Line.Split(' ');
  if (Length(Parts) <> 3) or (Parts[0] <> 'R') or (StrToInt('$' + Parts[1]) <> Offset) then
  begin
    Mismatch(Replay, Line, 'R ' + LowerCase(IntToHex(Int64(Offset), 1)));
    Exit;
  end;
  Result := StrToInt64('$' + Parts[2]);
end;

procedure ReplayWrite(Context: Pointer; Offset: LongWord; Value: LongWord);
var
  Replay: PReplay;
  Line: string;
  Mine: string;
begin
  Replay := PReplay(Context);
  if Replay^.Failed then
    Exit;
  Line := NextLine(Replay);
  Mine := 'W ' + LowerCase(IntToHex(Int64(Offset), 1) + ' ' + IntToHex(Int64(Value), 8));
  if Line <> Mine then
    Mismatch(Replay, Line, Mine);
end;

procedure ReplayWait(Context: Pointer; Kind: TIgcWaitKind; Minimum, Maximum: LongWord);
const
  KindNames: array[TIgcWaitKind] of string = ('udelay', 'mdelay', 'usleep_range', 'msleep');
var
  Replay: PReplay;
  Line: string;
  Mine: string;
begin
  Replay := PReplay(Context);
  if Replay^.Failed then
    Exit;
  Line := NextLine(Replay);
  if Kind <> IgcWaitSleepRange then
    Maximum := 0;
  Mine := Format('D %s %d %d', [KindNames[Kind], Minimum, Maximum]);
  if Line <> Mine then
    Mismatch(Replay, Line, Mine);
end;

procedure BeginPhase(Replay: PReplay; const Name: string);
var
  Line: string;
begin
  if Replay^.Failed then
    Exit;
  Replay^.Phase := Name;
  Line := NextLine(Replay);
  if Line <> 'P ' + Name then
    Mismatch(Replay, Line, 'P ' + Name);
end;

procedure Answer(Replay: PReplay; const Mine: string);
var
  Line: string;
begin
  if Replay^.Failed then
    Exit;
  Line := NextLine(Replay);
  if Line <> '= ' + Mine then
    Mismatch(Replay, Line, '= ' + Mine);
end;

procedure ReplayDevice(const Name: string; DeviceId: Word);
var
  Replay: TReplay;
  Hardware: TIgcHardware;
  Version: Word;
  Speed: Word;
  Duplex: Word;
  Data: Word;
  Groups: array[0..11] of Byte = ($01, $00, $5E, $00, $00, $01, $33, $33, $00, $00, $00, $01);
begin
  Replay.Name := Name;
  Replay.Lines := TStringList.Create;
  Replay.Lines.LoadFromFile(TraceDirectory + Name + '.trace');
  Replay.Position := 0;
  Replay.Failed := False;
  FillChar(Hardware, SizeOf(Hardware), 0);
  Hardware.Access.Context := @Replay;
  Hardware.Access.Read := @ReplayRead;
  Hardware.Access.Write := @ReplayWrite;
  Hardware.Access.Wait := @ReplayWait;
  Hardware.DeviceId := DeviceId;
  Hardware.VendorId := $8086;

  BeginPhase(@Replay, 'invariants');
  Answer(@Replay, IntToStr(IgcGetInvariantsBase(Hardware)));
  BeginPhase(@Replay, 'reset');
  IgcResetHardwareBase(Hardware);
  BeginPhase(@Replay, 'nvm');
  if IgcFlashIsPresent(Hardware) then
    Answer(@Replay, IntToStr(IgcValidateNvmChecksum(Hardware)));
  Answer(@Replay, IntToStr(IgcReadMacAddress(Hardware)));
  BeginPhase(@Replay, 'versions');
  Version := 0;
  IgcReadNvm(Hardware, IgcNvmDevStarter, 1, @Version);
  Answer(@Replay, LowerCase(IntToHex(Version, 1)));
  Answer(@Replay, LowerCase(IntToHex(IgcReadPhyFirmwareVersion(Hardware), 1)));

  Hardware.Phy.AutonegAdvertised := $AF;
  Hardware.Mac.AutonegEnabled := True;
  Hardware.FlowControl.RequestedMode := IgcFcDefault;
  Hardware.FlowControl.CurrentMode := IgcFcDefault;
  Hardware.FlowControl.HighWater := ((IgcPba34k shl 10) - (1522 + MaxJumboFrameSize)) and $FFFFFFF0;
  Hardware.FlowControl.LowWater := Hardware.FlowControl.HighWater - 16;
  Hardware.FlowControl.PauseTime := $FFFF;
  Hardware.FlowControl.SendXon := True;
  Hardware.FlowControl.CurrentMode := Hardware.FlowControl.RequestedMode;
  BeginPhase(@Replay, 'init');
  IgcResetHardwareBase(Hardware);
  Answer(@Replay, IntToStr(IgcInitializeHardwareBase(Hardware)));
  BeginPhase(@Replay, 'eee-on');
  IgcSetEeeI225(Hardware, True, True, True);
  BeginPhase(@Replay, 'power-down');
  IgcPowerDownPhyCopperBase(Hardware);
  BeginPhase(@Replay, 'eee-off');
  IgcSetEeeI225(Hardware, False, False, False);

  BeginPhase(@Replay, 'power-up');
  IgcPhyHardwareReset(Hardware);
  IgcPowerUpPhyCopper(Hardware);
  Answer(@Replay, IntToStr(IgcSetupLink(Hardware)));
  BeginPhase(@Replay, 'fifo-flush');
  IgcReceiveFifoFlushBase(Hardware);
  BeginPhase(@Replay, 'multicast');
  IgcUpdateMulticastAddressList(Hardware, @Groups[0], 2);

  BeginPhase(@Replay, 'link-1000');
  Hardware.Mac.GetLinkStatus := True;
  Answer(@Replay, IntToStr(IgcCheckForCopperLink(Hardware)));
  IgcGetSpeedAndDuplex(Hardware, Speed, Duplex);
  Answer(@Replay, Format('%d %d', [Speed, Duplex]));
  Data := 0;
  IgcReadPhyRegister(Hardware, Phy1000tStatus, Data);
  Answer(@Replay, LowerCase(IntToHex(Data, 1)));
  BeginPhase(@Replay, 'link-down');
  Hardware.Mac.GetLinkStatus := True;
  Answer(@Replay, IntToStr(IgcCheckForCopperLink(Hardware)));
  BeginPhase(@Replay, 'link-2500');
  Hardware.Mac.GetLinkStatus := True;
  Answer(@Replay, IntToStr(IgcCheckForCopperLink(Hardware)));
  IgcGetSpeedAndDuplex(Hardware, Speed, Duplex);
  Answer(@Replay, Format('%d %d', [Speed, Duplex]));
  BeginPhase(@Replay, 'end');
  Check(not Replay.Failed and (Replay.Position = Replay.Lines.Count),
    Format('igc %s: all %d lines of Linux''s trace replayed', [Name, Replay.Lines.Count]));
  Check(Hardware.Mac.Address[0] = $00, Format('igc %s: station address from RAL/RAH', [Name]));
  Replay.Lines.Free;
end;

{ --- 2. The adapter on a register file ------------------------------------------- }

type
  TModel = record
    Registers: array[0..$20000 div 4 - 1] of LongWord;
    Writes: TStringList;
  end;
  PModel = ^TModel;

var
  Model: TModel;

function ModelRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := PModel(Context)^.Registers[Offset div 4];
  case Offset of
    IgcCtrl:
      Result := Result and not (IgcCtrlRst or IgcCtrlPhyRst);
    IgcEecd:
      Result := IgcEecdAutoRd or IgcEecdFlashDetectedI225;
    IgcI225Phpm:
      Result := Result or IgcPhyRstComp;
    IgcMdic:
      Result := Result or IgcMdicReady;
    IgcIcr:
      PModel(Context)^.Registers[Offset div 4] := 0;
  end;
end;

procedure ModelWrite(Context: Pointer; Offset: LongWord; Value: LongWord);
begin
  PModel(Context)^.Registers[Offset div 4] := Value;
  PModel(Context)^.Writes.Add(IntToHex(Int64(Offset), 1) + '=' + IntToHex(Int64(Value), 1));
end;

procedure ModelWait(Context: Pointer; Kind: TIgcWaitKind; Minimum, Maximum: LongWord);
begin
end;

var
  Delivered: Integer;
  DeliveredLength: LongWord;

procedure CountDelivery(Context: Pointer; Frame: PByte; Length: LongWord; RssHash: LongWord; RssType: LongWord);
begin
  Inc(Delivered);
  DeliveredLength := Length;
end;

procedure SetUpRing(var Ring: TIgcRing; Hardware: PIgcHardware; IsReceive: Boolean);
var
  Index: Integer;
begin
  Ring.Hardware := Hardware;
  Ring.Descriptors := AllocMem(LongWord(Ring.Count) * IgcDescriptorBytes);
  Ring.DescriptorsDeviceAddress := $12345000 + QWord(Ring.QueueIndex) * $10000 + Ord(IsReceive) * $100000000;
  Ring.Slots := AllocMem(SizeOf(TIgcSlot) * Ring.Count);
  for Index := 0 to Ring.Count - 1 do
  begin
    Ring.Slots[Index].Data := AllocMem(2048);
    Ring.Slots[Index].DeviceAddress := $80000000 + QWord(Index) * 2048;
  end;
  FillChar(Ring.Routines, SizeOf(Ring.Routines), 0);
  if IsReceive then
    Ring.Routines.Deliver := @CountDelivery;
end;

function Register(Offset: LongWord): LongWord;
begin
  Result := Model.Registers[Offset div 4];
end;

procedure TestAdapter;
var
  Adapter: PIgcAdapter;
  Index: Integer;
  Frame: array[0..59] of Byte;
  Descriptor: PByte;
  Outcome: TIgcCleanResult;
  Reta: LongWord;
  RetaGood: Boolean;
begin
  New(Adapter);
  FillChar(Adapter^, SizeOf(Adapter^), 0);
  FillChar(Model.Registers, SizeOf(Model.Registers), 0);
  Model.Writes := TStringList.Create;
  Adapter^.Hardware.Access.Context := @Model;
  Adapter^.Hardware.Access.Read := @ModelRead;
  Adapter^.Hardware.Access.Write := @ModelWrite;
  Adapter^.Hardware.Access.Wait := @ModelWait;
  Adapter^.Hardware.DeviceId := IgcDevIdI226V;
  Check(IgcGetInvariantsBase(Adapter^.Hardware) = 0, 'adapter: the invariants');

  { igc_sw_init with 8 processors: 4 RSS queues, paired (4 > 2), 4
    q-vectors and the other one. }
  IgcInitializeSoftware(Adapter^, 8);
  Check(Adapter^.RssQueues = 4, 'adapter: rss_queues = min(4, processors)');
  Check((Adapter^.Flags and IgcFlagQueuePairs) <> 0, 'adapter: queue pairs above 2 queues');
  Check(IgcInterruptVectorsNeeded(Adapter^) = 5, 'adapter: 5 MSI-X vectors (4 q-vectors + other)');
  Check(Adapter^.MaxFrameSize = 1522, 'adapter: max_frame_size 1500 + 14 + 4 + 4');
  Check((Adapter^.TxRingCount = 256) and (Adapter^.RxRingCount = 256), 'adapter: 256 descriptors a ring');
  IgcAssignQueueVectors(Adapter^);
  Check((Adapter^.QueueVectors[0].Rx.Ring = @Adapter^.RxRings[0]) and
    (Adapter^.QueueVectors[0].Tx.Ring = @Adapter^.TxRings[0]) and
    (Adapter^.QueueVectors[3].Rx.Ring = @Adapter^.RxRings[3]), 'adapter: paired q-vectors');
  Check(Adapter^.QueueVectors[0].ItrValue = 648, 'adapter: IGC_START_ITR');

  { With 2 processors: 2 queues, not paired, 4 q-vectors (rx first). }
  IgcInitializeQueueConfiguration(Adapter^, 2);
  Check(IgcInterruptVectorsNeeded(Adapter^) = 5, 'adapter: 2 queues unpaired: 2 rx + 2 tx + other');
  IgcAssignQueueVectors(Adapter^);
  Check((Adapter^.QueueVectors[0].Rx.Ring = @Adapter^.RxRings[0]) and (Adapter^.QueueVectors[0].Tx.Ring = nil) and
    (Adapter^.QueueVectors[2].Tx.Ring = @Adapter^.TxRings[0]) and (Adapter^.QueueVectors[2].Rx.Ring = nil),
    'adapter: rx-only vectors, then tx-only');
  IgcInitializeQueueConfiguration(Adapter^, 8);
  IgcInterruptVectorsNeeded(Adapter^);
  IgcAssignQueueVectors(Adapter^);
  IgcSetVectorItrRegisters(Adapter^);
  Check(Adapter^.QueueVectors[0].ItrRegister = IgcEitr(1), 'adapter: q-vector 0 on EITR(1)');

  for Index := 0 to IgcRssKeySize - 1 do
    Adapter^.RssKey[Index] := Index;
  for Index := 0 to 3 do
  begin
    SetUpRing(Adapter^.RxRings[Index], @Adapter^.Hardware, True);
    SetUpRing(Adapter^.TxRings[Index], @Adapter^.Hardware, False);
  end;
  Adapter^.Hardware.Mac.Address[0] := $00;
  Adapter^.Hardware.Mac.Address[1] := $A0;
  Adapter^.Hardware.Mac.Address[2] := $C9;
  Adapter^.Hardware.Mac.Address[3] := $12;
  Adapter^.Hardware.Mac.Address[4] := $34;
  Adapter^.Hardware.Mac.Address[5] := $56;
  Adapter^.Hardware.FlowControl.RequestedMode := IgcFcDefault;

  { igc_reset's flow control: (34 KiB << 10) - (1522 + 9728) = 23566,
    rounded down to 16. }
  IgcReset(Adapter^);
  Check(Adapter^.Hardware.FlowControl.HighWater = 23552, 'reset: high water');
  Check(Adapter^.Hardware.FlowControl.LowWater = 23536, 'reset: low water');
  Check(Register(IgcVet) = $8100, 'reset: VET = ETH_P_8021Q');

  Model.Registers[IgcRctl div 4] := 0;
  Model.Registers[IgcTctl div 4] := 0;
  IgcConfigure(Adapter^);
  Check(Register(IgcRssrk(0)) = $03020100, 'configure: RSS key, little endian words');
  Check(Register(IgcRssrk(9)) = $27262524, 'configure: RSS key, last word');
  RetaGood := True;
  for Index := 0 to 31 do
  begin
    Reta := Register(IgcReta(0) + LongWord(Index) * 4);
    { Entries 4i..4i+3: (j * 4) / 128 = j / 32, the same for all four. }
    if Reta <> LongWord(Index div 8) * $01010101 then
      RetaGood := False;
  end;
  Check(RetaGood, 'configure: RETA (j * rss_queues) / 128, four a register');
  Check(Register(IgcMrqc) = $00370002, 'configure: MRQC IPV4, IPV4_TCP, IPV6, IPV6_TCP, IPV6_TCP_EX, RSS_MQ');
  Check(Register(IgcRxcsum) = $2800, 'configure: RXCSUM PCSD | CRCOFL');
  Check(Register(IgcRctl) = $04008022, 'configure: RCTL EN | BAM | SECRC | LPE');
  Check(Register(IgcTctl) = $010000FA, 'configure: TCTL EN | PSP | RTLC | CT 15');
  Check(Register(IgcRlpml) = 1648, 'configure: RLPML IGC_MAX_FRAME_BUILD_SKB');
  Check(Register(IgcSrrctl(0)) = $02000402, 'configure: SRRCTL 256 header, 2 KiB, one buffer');
  Check(Register(IgcRxdctl(3)) = $02040808, 'configure: RXDCTL 8, 8, 4, enabled');
  Check(Register(IgcTxdctl(2)) = $02100108, 'configure: TXDCTL 8, 1, 16, enabled');
  Check(Register(IgcRdlen(1)) = 256 * 16, 'configure: RDLEN');
  Check((Register(IgcTdbal(1)) = $12355000) and (Register(IgcTdbah(1)) = 0), 'configure: TDBAL, TDBAH');
  Check(Register(IgcRdbah(0)) = 1, 'configure: RDBAH');
  Check(Register(IgcRdt(0)) = 255, 'configure: RDT after igc_alloc_rx_buffers');
  Check(PQWord(Adapter^.RxRings[0].Descriptors)^ = $80000000, 'configure: receive descriptor 0 has buffer 0');
  Check(Register(IgcRal(0)) = $12C9A000, 'configure: RAL(0)');
  Check(Register(IgcRah(0)) = $80005634, 'configure: RAH(0) with AV');

  { MSI-X. }
  Adapter^.UsesMsix := True;
  IgcConfigureMsix(Adapter^);
  Check(Register(IgcGpie) = $C0000011, 'msix: GPIE MSIX_MODE | PBA | EIAME | NSICR');
  Check(Register(IgcIvarMisc) = $8000, 'msix: IVAR_MISC vector 0');
  Check(Register(IgcIvar0) = $82828181, 'msix: IVAR0 queues 0 and 1 on vectors 1 and 2');
  Check(Register(IgcIvar0 + 4) = $84848383, 'msix: IVAR1 queues 2 and 3 on vectors 3 and 4');
  Check(Adapter^.EimsEnableMask = $1F, 'msix: eims_enable_mask');
  IgcInterruptsEnable(Adapter^);
  Check((Register(IgcEims) = $1F) and (Register(IgcEiac) = $1F) and (Register(IgcEiam) = $1F),
    'msix: EIMS, EIAC, EIAM');
  Check(Register(IgcIms) = $50000004, 'msix: IMS LSC | DOUTSYNC | DRSTA');
  Adapter^.QueueVectors[1].SetItr := True;
  IgcWriteItr(Adapter^, Adapter^.QueueVectors[1]);
  Check(Register(IgcEitr(2)) = (648 and $7FFC) or $80000000, 'itr: EITR write with CNT_IGNR');

  { One frame sent on queue 0. }
  Adapter^.IsDown := False;
  Adapter^.CarrierOk := True;
  for Index := 0 to High(Frame) do
    Frame[Index] := Index;
  Check(IgcTransmitFrame(Adapter^.TxRings[0], @Frame[0], 60, 1000), 'transmit: taken');
  Descriptor := Adapter^.TxRings[0].Descriptors;
  Check(PQWord(Descriptor)^ = $80000000, 'transmit: buffer address');
  Check(PLongWord(Descriptor + 8)^ = $2B30003C, 'transmit: DTYP_DATA | DEXT | IFCS | EOP | RS | 60');
  Check(PLongWord(Descriptor + 12)^ = 60 shl 14, 'transmit: PAYLEN');
  Check(Register(IgcTdt(0)) = 1, 'transmit: TDT');
  Check(CompareMem(Adapter^.TxRings[0].Slots[0].Data, @Frame[0], 60), 'transmit: the frame copied');
  Check(IgcTransmitFrame(Adapter^.TxRings[0], @Frame[0], 10, 1000), 'transmit: a short frame');
  Check(PLongWord(IgcDescriptor(Adapter^.TxRings[0], 1) + 8)^ and $FFFF = 17, 'transmit: padded to 17');
  PLongWord(Descriptor + 12)^ := IgcTxdStatDd;
  PLongWord(IgcDescriptor(Adapter^.TxRings[0], 1) + 12)^ := IgcTxdStatDd;
  Outcome := IgcCleanTransmitRing(Adapter^.TxRings[0], 128, 1001, True, 1000, False);
  Check((Outcome.Packets = 2) and (Outcome.Bytes = 77) and Outcome.Complete, 'transmit: two cleaned');

  { One frame received on queue 0. }
  Delivered := 0;
  Descriptor := Adapter^.RxRings[0].Descriptors;
  PLongWord(Descriptor + 8)^ := IgcRxdStatDd or IgcRxdStatEop;
  PWord(Descriptor + 12)^ := 64;
  Outcome := IgcCleanReceiveRing(Adapter^.RxRings[0], 64);
  Check((Outcome.Packets = 1) and (Delivered = 1) and (DeliveredLength = 64), 'receive: one frame handed up');
  Check(Outcome.Complete, 'receive: under budget');
  Check(Register(IgcRdt(0)) = 0, 'receive: the buffer given back (RDT moved on)');
  Check(PQWord(IgcDescriptor(Adapter^.RxRings[0], 255))^ = $80000000 + 255 * 2048,
    'receive: descriptor 255 filled');
  Check(PWord(Descriptor + 12)^ = 0, 'receive: the next descriptor''s length cleared');
  Descriptor := IgcDescriptor(Adapter^.RxRings[0], 1);
  PLongWord(Descriptor + 8)^ := IgcRxdStatDd or IgcRxdStatEop or IgcRxdextStaterrRxe;
  PWord(Descriptor + 12)^ := 64;
  Outcome := IgcCleanReceiveRing(Adapter^.RxRings[0], 64);
  Check((Outcome.Packets = 0) and (Adapter^.RxRings[0].Statistics.Errors = 1), 'receive: RXE dropped');

  { The interrupt causes. }
  Model.Registers[IgcIcr div 4] := IgcIcrLsc or IgcIcrDrsta;
  with IgcOtherInterrupt(Adapter^) do
    Check(LinkChange and Reset, 'interrupt: LSC and DRSTA from ICR');
  Check(Adapter^.Hardware.Mac.GetLinkStatus and (Register(IgcEims) = 1), 'interrupt: get_link_status, EIMS other');

  { Close: igc_down's writes. }
  Model.Registers[IgcRctl div 4] := $04008022;
  Model.Writes.Clear;
  IgcStopReceiveAndTransmit(Adapter^);
  Check((Model.Writes.Count >= 2) and (Model.Writes[0] = IntToHex(IgcRctl, 1) + '=' + IntToHex($04008020, 1)),
    'close: RCTL.EN off first');
  Check(Register(IgcTctl) = $010000F8, 'close: TCTL.EN off');
  Check((Register(IgcEimc) = $1F) and (Register(IgcImc) = $FFFFFFFF) and (Register(IgcIam) = 0),
    'close: interrupts masked');
  IgcDisableAllTransmitRings(Adapter^);
  Check(Register(IgcTxdctl(0)) = ($02100108 and not $02000000) or $04000000, 'close: TXDCTL SWFLUSH');
  Check(Adapter^.IsDown and not Adapter^.CarrierOk, 'close: down');

  { LEDs: igc_leds.c's mode fields. }
  Model.Registers[IgcLedctl div 4] := 0;
  IgcLedSet(Adapter^, 1, IgcLedctlModeLink2500, True);
  Check(Register(IgcLedctl) = (8 shl 8) or (1 shl 15), 'leds: LED1 LINK_2500 blinking');
  Check(IgcLedGet(Adapter^, 1) = 8, 'leds: read back');

  { The shutdown with wake on magic packet, link up. }
  Model.Registers[IgcStatus div 4] := IgcStatusLu;
  Check(IgcShutdownHardware(Adapter^, IgcWufcMag), 'shutdown: wakes');
  Check((Register(IgcWufc) = IgcWufcMag) and (Register(IgcWuc) = IgcWucPmeEn), 'shutdown: WUFC, WUC');
  Check(not IgcShutdownHardware(Adapter^, IgcWufcLnkc), 'shutdown: link change wake dropped while the link is up');
  Check(Register(IgcWufc) = 0, 'shutdown: WUFC cleared');
  Model.Writes.Free;
  Dispose(Adapter);
end;

begin
  ReplayDevice('15f3', IgcDevIdI225V);
  ReplayDevice('125c', IgcDevIdI226V);
  TestAdapter;
  FinishChecks('igc');
end.
