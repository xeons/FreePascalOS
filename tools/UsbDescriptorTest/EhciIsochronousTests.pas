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
  EHCI's isochronous schedule (Drivers.EhciIsochronous) against Linux
  7.3.7's ehci-sched.c: iso_stream_init's shapes worked out by hand from
  usb_calc_bus_time, itd_slot_ok, sitd_slot_ok and the bandwidth
  reserved, the iTD and siTD words (itd_patch, sitd_patch), then a model
  controller that walks the frame list microframe by microframe as the
  EHCI specification's periodic schedule says (iTDs and siTDs before the
  queue heads; an iTD's transaction in its microframe; a siTD's start
  and complete splits as its masks say), while the driver's scan and
  refill run at each frame's end: a high speed IN stream of three
  packets a microframe, full speed OUT and IN streams through a TT, the
  schedule wrapping around a 256-frame list many times, missed frames,
  errors, stopping and closing.
}
unit EhciIsochronousTests;

{$mode objfpc}

interface

procedure TestEhciIsochronous;

implementation

uses
  Drivers.EhciRules,
  Drivers.EhciIsochronous,
  Drivers.UsbIsochronous,
  Drivers.UsbTopology,
  UsbTestChecks;

const
  FrameListSize = 256;
  { The queue head every frame ends at (the interrupt tree). }
  TreeEntry = $00007000 or EhciTypeQh;
  ModelRegions = 3;

type
  TModelSource = record
    NextTag: QWord;
    Total: QWord;
    Base: QWord;
    Bytes: LongWord;
    Expected: QWord;
    InOrder: Boolean;
    Done: Integer;
    Missed: Integer;
    Failed: Integer;
    Stopped: Integer;
    Moved: QWord;
    ShortMoves: Integer;
  end;
  PModelSource = ^TModelSource;

  TModelRegion = record
    Bus: LongWord;
    Memory: PByte;
    Size: LongWord;
  end;

var
  FrameList: array[0..FrameListSize - 1] of LongWord;
  Shadow: array[0..FrameListSize - 1] of PEhciIsoDescriptor;
  Regions: array[0..ModelRegions - 1] of TModelRegion;
  RegionCount: Integer;
  OrderBroken: Boolean;
  BadLink: Boolean;
  ItdTransactions: Integer;
  SplitTransactions: Integer;
  { Model's IN answers: bytes a high speed and a full speed packet bring. }
  HighSpeedReceived: LongWord;
  FullSpeedReceived: LongWord;
  BabbleNext: Boolean;
  BusyOn: Integer;
  BusyOff: Integer;

function NextPacket(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
var
  Source: PModelSource;
begin
  Source := PModelSource(Context);
  FillChar(Packet, SizeOf(Packet), 0);
  if Source^.NextTag >= Source^.Total then
    Exit(False);
  Packet.PieceCount := 1;
  Packet.Physical[0] := Source^.Base + (Source^.NextTag mod 64) * Source^.Bytes;
  Packet.DeviceAddress[0] := Packet.Physical[0];
  Packet.Length[0] := Source^.Bytes;
  Packet.Tag := Source^.NextTag;
  Inc(Source^.NextTag);
  Result := True;
end;

procedure PacketDone(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Source: PModelSource;
begin
  Source := PModelSource(Context);
  if Tag <> Source^.Expected then
    Source^.InOrder := False;
  Source^.Expected := Tag + 1;
  case Status of
    IsochronousPacketDone: Inc(Source^.Done);
    IsochronousPacketMissed: Inc(Source^.Missed);
    IsochronousPacketFailed: Inc(Source^.Failed);
    IsochronousPacketStopped: Inc(Source^.Stopped);
  end;
  Source^.Moved := Source^.Moved + Length;
  if (Status = IsochronousPacketDone) and (Length < Source^.Bytes) then
    Inc(Source^.ShortMoves);
end;

procedure BusyChanged(Context: Pointer; Busy: Boolean);
begin
  if Busy then
    Inc(BusyOn)
  else
    Inc(BusyOff);
end;

procedure ResetSource(out Source: TModelSource; Total: QWord; Base: QWord; Bytes: LongWord);
begin
  FillChar(Source, SizeOf(Source), 0);
  Source.Total := Total;
  Source.Base := Base;
  Source.Bytes := Bytes;
  Source.InOrder := True;
end;

function AddRegion(Bus: LongWord; Count: Integer): PByte;
begin
  Regions[RegionCount].Bus := Bus;
  Regions[RegionCount].Size := LongWord(Count) * EhciIsoDescriptorBytes;
  Regions[RegionCount].Memory := AllocMem(Regions[RegionCount].Size);
  Result := Regions[RegionCount].Memory;
  Inc(RegionCount);
end;

function HardwareAt(Bus: LongWord): PLongWord;
var
  Index: Integer;
begin
  for Index := 0 to RegionCount - 1 do
    if (Bus >= Regions[Index].Bus) and (Bus < Regions[Index].Bus + Regions[Index].Size) then
      Exit(PLongWord(Regions[Index].Memory + (Bus - Regions[Index].Bus)));
  Result := nil;
end;

function HighestBit(Mask: LongWord): Integer;
begin
  Result := -1;
  while Mask <> 0 do
  begin
    Inc(Result);
    Mask := Mask shr 1;
  end;
end;

{ One microframe of the periodic schedule as the controller runs it. }
procedure RunMicroframe(Frame, Microframe: LongWord);
var
  Link: LongWord;
  Kind: LongWord;
  Hardware: PLongWord;
  Transaction: LongWord;
  Results: LongWord;
  StartMask: LongWord;
  CompleteMask: LongWord;
  Requested: LongWord;
  Received: LongWord;
  SeenItd: Boolean;
  Steps: Integer;
begin
  Link := FrameList[Frame];
  SeenItd := False;
  Steps := 0;
  while (Link and EhciListEnd) = 0 do
  begin
    Inc(Steps);
    if Steps > 64 then
    begin
      BadLink := True;
      Exit;
    end;
    Kind := Link and 6;
    if Kind = EhciTypeQh then
    begin
      if Link <> TreeEntry then
        BadLink := True;
      Exit;
    end;
    Hardware := HardwareAt(Link and not LongWord($1F));
    if Hardware = nil then
    begin
      BadLink := True;
      Exit;
    end;
    if Kind = EhciTypeItd then
    begin
      SeenItd := True;
      Transaction := Hardware[ItdTransactionWord + Microframe];
      if (Transaction and ItdActive) <> 0 then
      begin
        Inc(ItdTransactions);
        if BabbleNext then
        begin
          BabbleNext := False;
          Transaction := (Transaction and not ItdActive) or ItdBabble;
        end
        else if (Hardware[ItdBufferWord + 1] and (1 shl 11)) <> 0 then
        begin
          Received := HighSpeedReceived;
          if Received > ((Transaction shr 16) and $FFF) then
            Received := (Transaction shr 16) and $FFF;
          Transaction := (Transaction and not (ItdActive or LongWord($0FFF0000))) or (Received shl 16);
        end
        else
          Transaction := Transaction and not ItdActive;
        Hardware[ItdTransactionWord + Microframe] := Transaction;
      end;
    end
    else if Kind = EhciTypeSitd then
    begin
      { siTDs come first in a frame. }
      if SeenItd then
        OrderBroken := True;
      Results := Hardware[SitdResultsWord];
      StartMask := Hardware[SitdMicroframesWord] and $FF;
      CompleteMask := (Hardware[SitdMicroframesWord] shr 8) and $FF;
      if (Results and SitdActive) <> 0 then
      begin
        Requested := (Results shr 16) and $3FF;
        if (Hardware[SitdEndpointWord] and (LongWord(1) shl 31)) <> 0 then
        begin
          { IN: the data arrives with the last complete split. }
          if (CompleteMask <> 0) and (LongInt(Microframe) = HighestBit(CompleteMask)) then
          begin
            Inc(SplitTransactions);
            Received := FullSpeedReceived;
            if Received > Requested then
              Received := Requested;
            Results := (Results and not (SitdActive or (LongWord($3FF) shl 16))) or ((Requested - Received) shl 16);
            Hardware[SitdResultsWord] := Results;
          end;
        end
        else if LongInt(Microframe) = HighestBit(StartMask) then
        begin
          { OUT: sent with its start splits. }
          Inc(SplitTransactions);
          Hardware[SitdResultsWord] := Results and not (SitdActive or (LongWord($3FF) shl 16));
        end;
      end;
    end
    else
      BadLink := True;
    Link := Hardware[0];
  end;
end;

procedure InitializeFrameList(out Schedule: TEhciIsoSchedule; Threshold: LongWord);
var
  Frame: Integer;
begin
  for Frame := 0 to FrameListSize - 1 do
  begin
    FrameList[Frame] := TreeEntry;
    Shadow[Frame] := nil;
  end;
  InitializeEhciIsoSchedule(Schedule, @FrameList[0], FrameListSize, @Shadow[0], Threshold, False, 0);
  Schedule.BusyChanged := @BusyChanged;
end;

function FrameListClean: Boolean;
var
  Frame: Integer;
begin
  for Frame := 0 to FrameListSize - 1 do
    if (FrameList[Frame] <> TreeEntry) or (Shadow[Frame] <> nil) then
      Exit(False);
  Result := True;
end;

type
  TModelStreams = array[0..2] of PEhciIsoStream;

{ Frames of the controller's running: each frame's eight microframes,
  then the driver's scan and refill (its interrupt). SkipFrames frames
  from SkipAt are not run (the controller was too late for them). }
procedure RunFrames(var Schedule: TEhciIsoSchedule; const Streams: TModelStreams; var Now: LongWord;
  Frames: Integer; SkipAt: Integer = -1; SkipFrames: Integer = 0);
var
  Count: Integer;
  Microframe: Integer;
  Index: Integer;
  Skip: Boolean;
begin
  for Count := 0 to Frames - 1 do
  begin
    Skip := (SkipAt >= 0) and (Count >= SkipAt) and (Count < SkipAt + SkipFrames);
    for Microframe := 0 to 7 do
    begin
      if not Skip then
        RunMicroframe((Now shr 3) and (FrameListSize - 1), Now and 7);
      Now := (Now + 1) and (FrameListSize * 8 - 1);
    end;
    ScanEhciIsochronous(Schedule, Now, True);
    for Index := 0 to High(Streams) do
      if Streams[Index] <> nil then
        FillEhciIsoStream(Schedule, Streams[Index]^, Now);
  end;
end;

procedure TestShapes;
var
  Shape: TEhciIsoShape;
  Bandwidth: TEhciBandwidth;
  Translator: TEhciTranslatorBandwidth;
  Budget: TEhciBudget;
  RandomFrame: LongWord;
begin
  CheckNumber(EhciIsoUrbInterval(UsbSpeedHigh, 1), 1, 'ehci iso: bInterval 1 at high speed: every microframe');
  CheckNumber(EhciIsoUrbInterval(UsbSpeedHigh, 4), 8, 'ehci iso: bInterval 4 at high speed: every 8 microframes');
  CheckNumber(EhciIsoUrbInterval(UsbSpeedFull, 1), 1, 'ehci iso: bInterval 1 at full speed: every frame');
  CheckNumber(EhciIsoUrbInterval(UsbSpeedFull, 4), 8, 'ehci iso: bInterval 4 at full speed: every 8 frames');
  CheckNumber(EhciIsoUrbInterval(UsbSpeedFull, 17), 0, 'ehci iso: bInterval 17 is refused');
  CheckNumber(EhciIsoThreshold($80), 0, 'ehci iso: a controller caching a frame: threshold 0 (a whole frame)');
  CheckNumber(EhciIsoThreshold($10), 3, 'ehci iso: IST 1: 2 + 1 microframes');
  CheckNumber(EhciIsoThreshold($00), 2, 'ehci iso: IST 0: 2 microframes');

  { High speed IN, 1024 bytes three times a microframe (a camera). }
  Check(EhciIsoStreamShape(UsbSpeedHigh, True, 1, 5, $1400, 1, 0, 0, 0, FrameListSize, Shape),
    'ehci iso: a high speed 3x1024 IN stream has a shape');
  CheckNumber(Shape.MaximumPacket, 3072, 'ehci iso: 3072 bytes a microframe');
  CheckNumber(Shape.Periodic.Usecs, 61, 'ehci iso: HS_USECS_ISO(3072) is 61 us');
  CheckNumber(Shape.Microperiod, 1, 'ehci iso: every microframe');
  CheckNumber(Shape.Periodic.BandwidthMicroperiod, 1, 'ehci iso: its bandwidth every microframe');
  CheckNumber(Shape.Bandwidth, 488, 'ehci iso: 488 us a frame');
  CheckNumber(Shape.Buffer0, $0105, 'ehci iso: buffer 0: endpoint 1, address 5');
  CheckNumber(Shape.Buffer1, 1024 or (1 shl 11), 'ehci iso: buffer 1: 1024 bytes, IN');
  CheckNumber(Shape.Buffer2, 3, 'ehci iso: buffer 2: three transactions');
  FillChar(Bandwidth, SizeOf(Bandwidth), 0);
  FillChar(Translator, SizeOf(Translator), 0);
  FillChar(Budget, SizeOf(Budget), 0);
  RandomFrame := 0;
  Check(EhciScheduleIsoStream(Shape, Bandwidth, Translator, Budget, RandomFrame), 'ehci iso: it fits');
  CheckNumber(Shape.Periodic.Phase, 0, 'ehci iso: phase 0');
  CheckNumber(Shape.Periodic.PhaseMicroframe, 0, 'ehci iso: microframe 0');
  EhciReserveIso(Shape, Bandwidth, Translator, 1);
  CheckNumber(Bandwidth[0], 61, 'ehci iso: microframe 0 reserved');
  CheckNumber(Bandwidth[63], 61, 'ehci iso: and every one after');
  { A second one does not fit (61 + 61 > 100). }
  RandomFrame := 0;
  Check(not EhciScheduleIsoStream(Shape, Bandwidth, Translator, Budget, RandomFrame),
    'ehci iso: a second 3x1024 stream finds no room (-ENOSPC)');
  EhciReserveIso(Shape, Bandwidth, Translator, -1);
  CheckNumber(Bandwidth[17], 0, 'ehci iso: given back');

  { Full speed OUT 192 bytes (48 kHz stereo 16-bit) through a TT. }
  Check(EhciIsoStreamShape(UsbSpeedFull, False, 2, 7, 192, 1, 3, 4, 666, FrameListSize, Shape),
    'ehci iso: a full speed 192-byte OUT stream has a shape');
  CheckNumber(Shape.Periodic.Usecs, 5, 'ehci iso: its start splits take HS_USECS_ISO(192) = 5 us');
  CheckNumber(Shape.Periodic.CompleteUsecs, 0, 'ehci iso: an OUT has no complete splits');
  CheckNumber(Shape.Periodic.TranslatorUsecs, 158, 'ehci iso: 158 us of the TT''s frame (think time included)');
  CheckNumber(Shape.Periodic.Masks, $03, 'ehci iso: two start splits (smask_out[1])');
  CheckNumber(Shape.Address, (4 shl 24) or (3 shl 16) or (2 shl 8) or 7, 'ehci iso: port 4 of hub 3, endpoint 2, address 7');
  CheckNumber(Shape.Microperiod, 8, 'ehci iso: every 8 microframes');
  RandomFrame := 0;
  Check(EhciScheduleIsoStream(Shape, Bandwidth, Translator, Budget, RandomFrame), 'ehci iso: it fits the TT');
  { 158 us from microframe 5 would carry 3 us past microframe 6's 30
    (tt_available's carryover_tt_bandwidth): microframe 4. }
  CheckNumber(Shape.Periodic.PhaseMicroframe, 4, 'ehci iso: the TT''s carry-over leaves microframe 4');
  CheckNumber(Shape.Splits, $03 shl 4, 'ehci iso: start splits in microframes 4 and 5');
  EhciReserveIso(Shape, Bandwidth, Translator, 1);
  CheckNumber(Bandwidth[4], 5, 'ehci iso: microframe 4 reserved');
  CheckNumber(Bandwidth[5], 5, 'ehci iso: and 5');
  CheckNumber(Bandwidth[6], 0, 'ehci iso: not 6');
  CheckNumber(Bandwidth[60], 5, 'ehci iso: in every frame');
  CheckNumber(Translator[0], 158, 'ehci iso: the TT''s frames reserved');
  CheckNumber(Translator[7], 158, 'ehci iso: all eight');
  EhciReserveIso(Shape, Bandwidth, Translator, -1);
  CheckNumber(Translator[3], 0, 'ehci iso: the TT''s time given back');

  { Full speed IN 192 bytes. }
  Check(EhciIsoStreamShape(UsbSpeedFull, True, 1, 7, 192, 1, 3, 4, 666, FrameListSize, Shape),
    'ehci iso: a full speed 192-byte IN stream has a shape');
  CheckNumber(Shape.Periodic.Usecs, 1, 'ehci iso: its start split HS_USECS_ISO(1) = 1 us');
  CheckNumber(Shape.Periodic.CompleteUsecs, 5, 'ehci iso: its complete splits 5 us');
  CheckNumber(Shape.Periodic.TranslatorUsecs, 159, 'ehci iso: 159 us of the TT''s frame');
  CheckNumber(Shape.Periodic.Masks, $3C01, 'ehci iso: S-mask 01h, C-mask 3Ch (11.18.4 3.c)');
  CheckNumber(Shape.Bandwidth, 6, 'ehci iso: 6 us a frame');
  RandomFrame := 0;
  Check(EhciScheduleIsoStream(Shape, Bandwidth, Translator, Budget, RandomFrame), 'ehci iso: it fits');
  CheckNumber(Shape.Periodic.PhaseMicroframe, 2, 'ehci iso: microframe 2 (its complete splits end in 7)');
  CheckNumber(Shape.Splits, $3C01 shl 2, 'ehci iso: masks moved to microframe 2');
  { A TT that is full. }
  FillChar(Translator, SizeOf(Translator), 0);
  Translator[0] := 800;
  Translator[1] := 800;
  Translator[2] := 800;
  Translator[3] := 800;
  Translator[4] := 800;
  Translator[5] := 800;
  Translator[6] := 800;
  Translator[7] := 800;
  Check(EhciIsoStreamShape(UsbSpeedFull, True, 1, 7, 192, 1, 3, 4, 666, FrameListSize, Shape), 'ehci iso: again');
  RandomFrame := 0;
  Check(not EhciScheduleIsoStream(Shape, Bandwidth, Translator, Budget, RandomFrame),
    'ehci iso: a TT with 800 us of each frame taken has no room (tt_available)');
  Check(not EhciIsoStreamShape(UsbSpeedFull, True, 1, 7, 1024, 1, 3, 4, 666, FrameListSize, Shape),
    'ehci iso: full speed packets are at most 1023 bytes');
end;

procedure TestDescriptorWords;
var
  Shape: TEhciIsoShape;
  Fields: TEhciItdFields;
  SitdFields: TEhciSitdFields;
  Packet: TIsochronousPacket;
  Length: LongWord;
begin
  Check(EhciIsoStreamShape(UsbSpeedHigh, False, 3, 9, 512, 1, 0, 0, 0, FrameListSize, Shape), 'ehci iso: HS OUT 512');
  EhciInitializeItd(Shape, Fields);
  FillChar(Packet, SizeOf(Packet), 0);
  Packet.PieceCount := 1;
  Packet.DeviceAddress[0] := $12345E00;
  Packet.Length[0] := 512;
  Check(EhciItdAddPacket(Fields, 0, Packet, False), 'ehci iso: a packet in microframe 0');
  { It ends on the page boundary: the next page goes in (itd_sched_init's cross). }
  CheckNumber(Fields.PagesUsed, 2, 'ehci iso: a packet ending on a page boundary takes the next page too');
  CheckNumber(Fields.Transactions[0], ItdActive or (512 shl 16) or $E00, 'ehci iso: active, 512 bytes, offset E00h, page 0');
  CheckNumber(Fields.Buffers[0], $12345000 or (3 shl 8) or 9, 'ehci iso: page 0 with endpoint and address');
  CheckNumber(Fields.Buffers[1], $12346000 or 512, 'ehci iso: page 1 with the packet size, OUT');
  Packet.DeviceAddress[0] := $12346000;
  Check(EhciItdAddPacket(Fields, 1, Packet, True), 'ehci iso: the next packet');
  CheckNumber(Fields.PagesUsed, 2, 'ehci iso: it reuses page 1');
  CheckNumber(Fields.Transactions[1], ItdActive or ItdInterruptOnComplete or (512 shl 16) or (1 shl 12),
    'ehci iso: page 1, offset 0, interrupt on completion');
  { Two pieces meeting at a page boundary (a ring's wrap). }
  EhciInitializeItd(Shape, Fields);
  Packet.PieceCount := 2;
  Packet.DeviceAddress[0] := $10000F00;
  Packet.Length[0] := 256;
  Packet.DeviceAddress[1] := $20000000;
  Packet.Length[1] := 256;
  Check(EhciItdAddPacket(Fields, 2, Packet, False), 'ehci iso: a packet in two pieces');
  CheckNumber(Fields.Buffers[1] and $FFFFF000, $20000000, 'ehci iso: its second piece''s page next');
  CheckNumber(Fields.Transactions[2], ItdActive or (512 shl 16) or $F00, 'ehci iso: 512 bytes from F00h');
  Packet.DeviceAddress[1] := $20000010;
  Check(not EhciItdAddPacket(Fields, 3, Packet, False), 'ehci iso: two pieces not meeting at a page are refused');

  Check(EhciIsoStreamShape(UsbSpeedFull, False, 2, 7, 192, 1, 3, 4, 666, FrameListSize, Shape), 'ehci iso: FS OUT');
  Shape.Splits := $60;
  Packet.PieceCount := 2;
  Packet.DeviceAddress[0] := $3000FF80;
  Packet.Length[0] := 128;
  Packet.DeviceAddress[1] := $50000000;
  Packet.Length[1] := 64;
  Check(EhciFillSitd(Shape, Packet, True, SitdFields), 'ehci iso: a siTD');
  CheckNumber(SitdFields.Results, SitdActive or SitdInterruptOnComplete or (192 shl 16), 'ehci iso: 192 bytes, active, IOC');
  CheckNumber(SitdFields.Buffers[0], $3000FF80, 'ehci iso: its first page and offset');
  CheckNumber(SitdFields.Buffers[1], $50000000 or SitdPositionBegin or 2, 'ehci iso: its second page, BEGIN, two splits');
  CheckNumber(SitdFields.Microframes, $60, 'ehci iso: the masks');
  CheckNumber(SitdFields.Endpoint, Shape.Address, 'ehci iso: the TT''s address');

  { Status words (itd_complete, sitd_complete). }
  Check(EhciItdPacketStatus(100 shl 16, Length) = IsochronousPacketDone, 'ehci iso: done');
  CheckNumber(Length, 100, 'ehci iso: 100 bytes');
  Check(EhciItdPacketStatus(ItdActive or (100 shl 16), Length) = IsochronousPacketMissed, 'ehci iso: still active: missed');
  Check(EhciItdPacketStatus(ItdBabble or (100 shl 16), Length) = IsochronousPacketFailed, 'ehci iso: babble fails');
  CheckNumber(Length, 0, 'ehci iso: no length after babble');
  Check(EhciItdPacketStatus(ItdTransactionError or (100 shl 16), Length) = IsochronousPacketFailed,
    'ehci iso: a transaction error fails');
  CheckNumber(Length, 100, 'ehci iso: with its length');
  Check(EhciSitdPacketStatus(2 shl 16, 192, Length) = IsochronousPacketDone, 'ehci iso: a siTD done');
  CheckNumber(Length, 190, 'ehci iso: 190 of 192 bytes');
  Check(EhciSitdPacketStatus(SitdMissedMicroframe, 192, Length) = IsochronousPacketMissed,
    'ehci iso: a missed microframe alone is missed');
  Check(EhciSitdPacketStatus(SitdMissedMicroframe or SitdTransactionError, 192, Length) = IsochronousPacketFailed,
    'ehci iso: with a transaction error it fails');
end;

procedure SetUpStream(var Stream: TEhciIsoStream; var Source: TModelSource; Speed: LongWord; IsInput: Boolean;
  RawMaximumPacket: Word; Bus: LongWord; Limit, InterruptEvery: Integer; var Bandwidth: TEhciBandwidth;
  var Translator: TEhciTranslatorBandwidth; var RandomFrame: LongWord);
var
  Shape: TEhciIsoShape;
  Budget: TEhciBudget;
  Routines: TIsochronousRoutines;
  Memory: PByte;
  Count: Integer;
begin
  FillChar(Budget, SizeOf(Budget), 0);
  Check(EhciIsoStreamShape(Speed, IsInput, 1, 5, RawMaximumPacket, 1, 2, 1, 666, FrameListSize, Shape),
    'ehci iso model: the stream has a shape');
  Check(EhciScheduleIsoStream(Shape, Bandwidth, Translator, Budget, RandomFrame), 'ehci iso model: it is scheduled');
  EhciReserveIso(Shape, Bandwidth, Translator, 1);
  Routines.NextPacket := @NextPacket;
  Routines.PacketDone := @PacketDone;
  Count := 2 * Limit + 16;
  Memory := AddRegion(Bus, Count);
  InitializeEhciIsoStream(Stream, Shape, Limit, InterruptEvery, Routines, @Source, Memory, Bus, Count);
  Stream.Streaming := True;
end;

procedure TestModel;
var
  Schedule: TEhciIsoSchedule;
  HighSpeed: PEhciIsoStream;
  FullOut: PEhciIsoStream;
  FullIn: PEhciIsoStream;
  HighSource: TModelSource;
  OutSource: TModelSource;
  InSource: TModelSource;
  Streams: TModelStreams;
  Bandwidth: TEhciBandwidth;
  Translator: TEhciTranslatorBandwidth;
  RandomFrame: LongWord;
  Now: LongWord;
  Index: Integer;
  Region: Integer;
begin
  RegionCount := 0;
  OrderBroken := False;
  BadLink := False;
  ItdTransactions := 0;
  SplitTransactions := 0;
  BusyOn := 0;
  BusyOff := 0;
  HighSpeedReceived := 3000;
  FullSpeedReceived := 180;
  BabbleNext := False;
  InitializeFrameList(Schedule, EhciIsoThreshold(0));
  FillChar(Bandwidth, SizeOf(Bandwidth), 0);
  FillChar(Translator, SizeOf(Translator), 0);
  RandomFrame := 0;
  New(HighSpeed);
  New(FullOut);
  New(FullIn);
  { 2000 microframes of a camera, 400 frames of a speaker and of a
    microphone; the frame list (256 frames) wraps around many times. }
  ResetSource(HighSource, 2000, $40000000, 3072);
  ResetSource(OutSource, 400, $41000000, 192);
  ResetSource(InSource, 400, $42000000, 192);
  SetUpStream(HighSpeed^, HighSource, UsbSpeedHigh, True, $1400, $10000000, 24, 8, Bandwidth, Translator, RandomFrame);
  SetUpStream(FullOut^, OutSource, UsbSpeedFull, False, 192, $20000000, 12, 4, Bandwidth, Translator, RandomFrame);
  SetUpStream(FullIn^, InSource, UsbSpeedFull, True, 192, $30000000, 12, 4, Bandwidth, Translator, RandomFrame);
  Streams[0] := HighSpeed;
  Streams[1] := FullOut;
  Streams[2] := FullIn;
  Now := 77 * 8 + 3;
  for Index := 0 to High(Streams) do
    FillEhciIsoStream(Schedule, Streams[Index]^, Now);
  CheckNumber(BusyOn, 1, 'ehci iso model: the PLL quirk''s hook told the schedule is busy');
  CheckNumber(EhciIsoPacketsInFlight(HighSpeed^), 24, 'ehci iso model: 24 camera packets queued');
  CheckNumber(EhciIsoPacketsInFlight(FullOut^), 12, 'ehci iso model: 12 speaker packets queued');
  RunFrames(Schedule, Streams, Now, 520);
  Check(not BadLink, 'ehci iso model: every link the controller follows is good and ends at the tree');
  Check(not OrderBroken, 'ehci iso model: siTDs before iTDs in each frame');
  CheckNumber(HighSource.Done, 2000, 'ehci iso model: all 2000 camera packets arrived');
  CheckNumber(HighSource.Missed + HighSource.Failed + HighSource.Stopped, 0, 'ehci iso model: none missed');
  CheckNumber(HighSource.Moved, 2000 * 3000, 'ehci iso model: with 3000 bytes each');
  Check(HighSource.InOrder, 'ehci iso model: in order');
  CheckNumber(ItdTransactions, 2000, 'ehci iso model: the controller ran 2000 iTD transactions');
  CheckNumber(OutSource.Done, 400, 'ehci iso model: all 400 speaker packets sent');
  CheckNumber(OutSource.Moved, 400 * 192, 'ehci iso model: 192 bytes each');
  Check(OutSource.InOrder, 'ehci iso model: in order');
  CheckNumber(InSource.Done, 400, 'ehci iso model: all 400 microphone packets arrived');
  CheckNumber(InSource.Moved, 400 * 180, 'ehci iso model: 180 bytes each (short packets)');
  CheckNumber(InSource.ShortMoves, 400, 'ehci iso model: reported short');
  CheckNumber(SplitTransactions, 800, 'ehci iso model: 800 split transactions');
  CheckNumber(Schedule.LinkedCount, 0, 'ehci iso model: nothing linked once all finished');
  CheckNumber(BusyOff, 1, 'ehci iso model: and the hook told it is idle');
  Check(FrameListClean, 'ehci iso model: every frame back at the tree');

  { Frames the controller missed, and a babble. }
  ResetSource(HighSource, 400, $40000000, 3072);
  ResetSource(InSource, 100, $42000000, 192);
  Streams[1] := nil;
  for Index := 0 to High(Streams) do
    if Streams[Index] <> nil then
      FillEhciIsoStream(Schedule, Streams[Index]^, Now);
  BabbleNext := True;
  RunFrames(Schedule, Streams, Now, 120, 10, 2);
  CheckNumber(HighSource.Failed, 1, 'ehci iso model: the babbled packet failed');
  CheckNumber(HighSource.Missed, 16, 'ehci iso model: two frames missed: 16 camera packets');
  CheckNumber(HighSource.Done, 400 - 17, 'ehci iso model: the rest arrived');
  Check(HighSource.InOrder, 'ehci iso model: in order');
  CheckNumber(InSource.Missed, 2, 'ehci iso model: two microphone packets missed');
  CheckNumber(InSource.Done, 98, 'ehci iso model: the rest arrived');
  Check(not BadLink and FrameListClean, 'ehci iso model: the frame list clean again');

  { Stopping: what is queued finishes, nothing more is queued. }
  ResetSource(HighSource, 1000000, $40000000, 3072);
  ResetSource(OutSource, 1000000, $41000000, 192);
  Streams[1] := FullOut;
  for Index := 0 to High(Streams) do
    FillEhciIsoStream(Schedule, Streams[Index]^, Now);
  RunFrames(Schedule, Streams, Now, 30);
  HighSpeed^.Streaming := False;
  RunFrames(Schedule, Streams, Now, 6);
  CheckNumber(EhciIsoPacketsInFlight(HighSpeed^), 0, 'ehci iso model: a stopped stream''s packets all finish');
  CheckNumber(HighSource.Stopped + HighSource.Missed + HighSource.Failed, 0, 'ehci iso model: as done');
  Check(EhciIsoPacketsInFlight(FullOut^) > 0, 'ehci iso model: the speaker beside it goes on');
  Index := OutSource.Done;
  RunFrames(Schedule, Streams, Now, 10);
  CheckNumber(OutSource.Done - Index, 10, 'ehci iso model: ten more frames of the speaker');
  { Started again: from its phase after the threshold. }
  HighSpeed^.Streaming := True;
  Index := HighSource.Done;
  RunFrames(Schedule, Streams, Now, 10);
  Check(HighSource.Done - Index >= 64, 'ehci iso model: the camera started again');
  CheckNumber(HighSource.Missed, 0, 'ehci iso model: none missed');
  { Closing with packets in flight: stopped, the frame list clean. }
  FinishStoppedEhciIsoStream(Schedule, HighSpeed^);
  FinishStoppedEhciIsoStream(Schedule, FullOut^);
  FinishStoppedEhciIsoStream(Schedule, FullIn^);
  Check(HighSource.Stopped > 0, 'ehci iso model: the camera''s queued packets finished as stopped');
  Check(OutSource.Stopped > 0, 'ehci iso model: the speaker''s too');
  Check(HighSource.InOrder and OutSource.InOrder, 'ehci iso model: in order');
  CheckNumber(EhciIsoPacketsInFlight(HighSpeed^) + EhciIsoPacketsInFlight(FullOut^), 0, 'ehci iso model: none left');
  CheckNumber(Schedule.LinkedCount, 0, 'ehci iso model: nothing linked');
  Check(FrameListClean, 'ehci iso model: every frame back at the tree after closing');
  CheckNumber(BusyOn, BusyOff, 'ehci iso model: the PLL hook balanced');
  ReleaseEhciIsoStream(HighSpeed^);
  Dispose(HighSpeed);
  Dispose(FullOut);
  Dispose(FullIn);
  for Region := 0 to RegionCount - 1 do
    FreeMem(Regions[Region].Memory);
  RegionCount := 0;
end;

procedure TestEhciIsochronous;
begin
  TestShapes;
  TestDescriptorWords;
  TestModel;
end;

end.
