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
  The rtsx-pci driver whole (RtsxPci.Driver: the PCR, the SD host, the
  MMC core, the block class card) on the reader model with a modelled
  SD card (TModelSdCard), as the driver host runs it: the card brought
  up at start and published (UHS-I: the 1.8 V switch, CMD11, SDR104
  and its tuning), blocks read and written through the block class,
  a flush; tuning that finds no phase (the card not published, why
  said); the slot's write-protect switch (a read-only disk, writes
  refused); a card put in and taken out after start (card detect from
  the interrupt, the timer's rescan); a card taken out mid-transfer
  (the request fails, the medium gone first).
}
unit RtsxSdStackTest;

{$mode objfpc}{$H+}

interface

procedure TestSdStack;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  TestChecks,
  Driver.Objects,
  Driver.Bus,
  Driver.Manifest,
  Relay.PciPolicy,
  Drivers.Mmc.Host,
  RtsxReaderModel,
  RtsxPci.Driver;

type
  TCompleted = record
    RequestId: QWord;
    Status: LongInt;
    Value: Int64;
  end;

  TListCompleter = class(TRequestCompleter)
  public
    Items: array of TCompleted;
    procedure Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64); override;
    function Take(Id: QWord; out Item: TCompleted): Boolean;
  end;

  { The PCR's delays counted, not slept. }
  TDelays = class
    Microseconds: QWord;
    procedure Delay(Count: LongWord);
  end;

  TStackRun = record
    Delays: TDelays;
    Model: TRtsxReaderModel;
    Card: TModelSdCard;
    Driver: TRtsxPciDriver;
    Completer: TListCompleter;
    NextId: QWord;
    Event: TAbiDriverBlockEvent;
    EventId: QWord;
  end;

const
  { 64 MiB. }
  CardBlocks = 131072;

procedure TDelays.Delay(Count: LongWord);
begin
  Inc(Microseconds, Count);
end;

procedure TListCompleter.Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64);
var
  Item: TCompleted;
begin
  Item.RequestId := Request.Entry.RequestId;
  Item.Status := Status;
  Item.Value := Value;
  Insert(Item, Items, Length(Items));
end;

function TListCompleter.Take(Id: QWord; out Item: TCompleted): Boolean;
var
  Index: LongInt;
begin
  Item := Default(TCompleted);
  for Index := 0 to High(Items) do
    if Items[Index].RequestId = Id then
    begin
      Item := Items[Index];
      Delete(Items, Index, 1);
      Exit(True);
    end;
  Result := False;
end;

{ The driver host's turn: the interrupts taken, the timers as they
  come due, until no card detect is waiting (2 s at most). }
procedure Settle(var Run: TStackRun);
var
  Count: QWord = 0;
  Interrupt: TDeviceInterrupt;
  Due: QWord;
  Deadline: QWord;
begin
  Deadline := GetTickCount64 + 2000;
  repeat
    if Run.Driver.InterruptCount > 0 then
    begin
      Interrupt := Run.Driver.InterruptAt(0);
      if (Interrupt.Take(Count) = ErrorNone) and (Count > 0) then
        Run.Driver.InterruptFired(Interrupt, Count);
    end;
    Due := Run.Driver.NextTimer;
    if (Due <> 0) and (Due <= GetTickCount64) then
      Run.Driver.TimerDue(GetTickCount64);
    if (Run.Driver.Pcr.CardDetectDue = 0) and (Run.Driver.NextTimer <> 1) then
      Break;
    Sleep(5);
  until GetTickCount64 > Deadline;
end;

{ A block event read posted; True if it was answered. }
function ReadEvent(var Run: TStackRun): Boolean;
var
  Request: TDriverRequest;
  Item: TCompleted;
begin
  if Run.EventId = 0 then
  begin
    Inc(Run.NextId);
    Run.EventId := Run.NextId;
    Request := Default(TDriverRequest);
    Request.Entry.RequestId := Run.EventId;
    Request.Entry.Operation := DriverRequestRead;
    Request.Entry.Code := DriverControlBlockEvent;
    Request.Entry.BufferLength := SizeOf(Run.Event);
    Request.Data := @Run.Event;
    Run.Driver.StartRequest(Request);
  end;
  Result := Run.Completer.Take(Run.EventId, Item) and (Item.Status = ErrorNone);
  if Result then
    Run.EventId := 0;
end;

function Call(var Run: TStackRun; Operation, Code: LongWord; Offset: QWord; Buffer: PByte; Length: LongWord): LongInt;
var
  Request: TDriverRequest;
  Item: TCompleted;
begin
  Inc(Run.NextId);
  Request := Default(TDriverRequest);
  Request.Entry.RequestId := Run.NextId;
  Request.Entry.Operation := Operation;
  Request.Entry.Code := Code;
  Request.Entry.Offset := Offset;
  Request.Entry.BufferLength := Length;
  Request.Data := Buffer;
  Run.Driver.StartRequest(Request);
  if not Run.Completer.Take(Run.NextId, Item) then
    Exit(-1);
  Result := Item.Status;
end;

function Start(out Run: TStackRun; DeviceId: Word; Present, WriteProtect: Boolean;
  GoodPhases: LongWord = $00FFFF00): Boolean;
var
  Classes: TClassDeviceList;
  Manifest: TDriverManifest;
  Entry: TAbiDriverServicePciPolicy;
begin
  Run := Default(TStackRun);
  Run.Model := TRtsxReaderModel.Create(DeviceId, False);
  Manifest := LoadDriverManifest('userland/lib/drivers/rtsx-pci/driver.toml');
  Entry := ManifestToPciPolicy(Manifest);
  LoadPciWritePolicy(Run.Model.Policy, Entry);
  Run.Card := TModelSdCard.Create(Run.Model, CardBlocks);
  Run.Card.GoodPhases := GoodPhases;
  Run.Model.Card := Run.Card;
  if not Present then
  begin
    { The model starts with a card in the slot. }
    Run.Model.SetPresence(0, 0);
    Run.Card.Removed := True;
  end
  else if WriteProtect then
    Run.Model.SetPresence(ModelSdExist or ModelSdWriteProtect, 0)
  else
    Run.Model.SetPresence(ModelSdExist, 0);
  Run.Completer := TListCompleter.Create;
  Run.Driver := TRtsxPciDriver.Create;
  Run.Driver.Completer := Run.Completer;
  Run.Delays := TDelays.Create;
  Run.Driver.DelayHook := @Run.Delays.Delay;
  Result := (Run.Driver.AddDevice(Run.Model, 'pci:10ec:' + LowerCase(IntToHex(DeviceId, 4)), 1, nil) = ErrorNone) and
    (Run.Driver.StartDevice(Classes) = ErrorNone) and (Classes.Count = 1) and
    (Classes.Classes[0] = DriverClassBlock);
end;

procedure Finish(var Run: TStackRun);
begin
  Run.Driver.StopDevice(DriverStopUnload);
  Run.Driver.Free;
  Run.Completer.Free;
  Run.Delays.Free;
  { The model frees its card. }
  Run.Model.Free;
end;

function Pattern(Index: LongWord): Byte;
begin
  Result := Byte(Index * 11 + 5);
end;

procedure TestPresentCard;
var
  Run: TStackRun;
  Buffer: array of Byte;
  Good: Boolean;
  Index: LongWord;
  Mmc: PMmcHost;
begin
  Check(Start(Run, $525A, True, False), 'sd stack: rtsx-pci starts on a 525A with a card, a block class device');
  try
    Settle(Run);
    Check(ReadEvent(Run) and (Run.Event.Kind = DriverBlockPublished) and (Run.Event.BlockBytes = 512) and
      (Run.Event.BlockCount = CardBlocks) and ((Run.Event.Flags and DriverBlockReadOnly) = 0) and
      ((Run.Event.Flags and DriverBlockRemovable) <> 0), 'sd stack: the card published, 64 MiB, writable, removable');
    Check(Pos('SD card', StrPas(@Run.Event.Model[0])) = 1, 'sd stack: its model "' +
      StrPas(@Run.Event.Model[0]) + '"');
    Mmc := Run.Driver.Slot.Mmc;
    Check(Run.Card.Signal180 and Mmc^.Signal180, 'sd stack: UHS: the card and the host at 1.8 V (CMD11)');
    Check((Mmc^.Ios.Timing = MmcTimingUhsSdr104) and (Mmc^.Ios.BusWidth = MmcBusWidth4) and
      (Run.Driver.Slot.Clock = 208000000), 'sd stack: SDR104, 4 bits, 208 MHz');
    Check(Run.Card.TuningBlocks > 0, Format('sd stack: tuned (%d tuning blocks)', [Run.Card.TuningBlocks]));
    { Reads: one block, then 8 (CMD18 by ADMA). }
    SetLength(Buffer, 4096);
    Check(Call(Run, DriverRequestRead, 0, 512 * 100, @Buffer[0], 512) = ErrorNone, 'sd stack: one block read');
    Check(CompareMem(@Buffer[0], @Run.Card.Blocks[512 * 100], 512), 'sd stack: its data the card''s');
    Check(Call(Run, DriverRequestRead, 0, 512 * 2000, @Buffer[0], 4096) = ErrorNone, 'sd stack: 8 blocks read');
    Check(CompareMem(@Buffer[0], @Run.Card.Blocks[512 * 2000], 4096), 'sd stack: their data the card''s');
    for Index := 0 to 4095 do
      Buffer[Index] := Pattern(Index);
    Check(Call(Run, DriverRequestWrite, 0, 512 * 3000, @Buffer[0], 4096) = ErrorNone, 'sd stack: 8 blocks written');
    Good := True;
    for Index := 0 to 4095 do
      if Run.Card.Blocks[512 * 3000 + Index] <> Pattern(Index) then
        Good := False;
    Check(Good, 'sd stack: the card holds them');
    Check(Call(Run, DriverRequestWrite, 0, 512 * 7, @Buffer[0], 512) = ErrorNone, 'sd stack: one block written');
    Check(Call(Run, DriverRequestRead, 0, 512 * 3000, @Buffer[0], 4096) = ErrorNone, 'sd stack: read back');
    Good := True;
    for Index := 0 to 4095 do
      if Buffer[Index] <> Pattern(Index) then
        Good := False;
    Check(Good, 'sd stack: the same data back');
    Check(Call(Run, DriverRequestRead, 0, 100, @Buffer[0], 512) = ErrorInvalidArgument,
      'sd stack: a read off a block boundary refused');
    Check(Call(Run, DriverRequestRead, 0, QWord(CardBlocks) * 512, @Buffer[0], 512) = ErrorInvalidArgument,
      'sd stack: a read past the end refused');
    Check(Call(Run, DriverRequestControl, DriverControlBlockFlush, 0, nil, 0) = ErrorNone, 'sd stack: a flush');
    { Taken out: the interrupt says so, the timer's rescan tells it. }
    Run.Model.SetPresence(0, ModelSdInt);
    Run.Card.Removed := True;
    Run.Model.RaiseIfPending;
    Settle(Run);
    Check(ReadEvent(Run) and (Run.Event.Kind = DriverBlockMediumGone), 'sd stack: taken out, the medium gone');
    Check(Call(Run, DriverRequestRead, 0, 0, @Buffer[0], 512) = ErrorNoDevice, 'sd stack: reads fail without it');
    { Put back. }
    Run.Card.Removed := False;
    Run.Model.SetPresence(ModelSdExist, ModelSdInt);
    Run.Model.RaiseIfPending;
    Settle(Run);
    Check(ReadEvent(Run) and (Run.Event.Kind = DriverBlockPublished) and (Run.Event.BlockCount = CardBlocks),
      'sd stack: put back, published again');
    Check(Call(Run, DriverRequestRead, 0, 512 * 3000, @Buffer[0], 512) = ErrorNone, 'sd stack: and read');
  finally
    Finish(Run);
  end;
end;

procedure TestTuningFails;
var
  Run: TStackRun;
begin
  { SDR104's tuning finds no good phase: mmc_sd_init_uhs_card fails,
    the card is not attached. }
  Check(Start(Run, $525A, True, False, 0), 'sd stack: tuning that fails: the driver starts');
  try
    Settle(Run);
    Check(not Run.Driver.Card.HasCard and not ReadEvent(Run), 'sd stack: tuning that fails: no disk published');
    Check(Run.Card.TuningBlocks > 0, Format('sd stack: tuning that fails: every phase tried (%d tuning blocks)',
      [Run.Card.TuningBlocks]));
    Check(Run.Driver.Card.LastFailure <> '', 'sd stack: tuning that fails: why said ("' +
      Run.Driver.Card.LastFailure + '")');
  finally
    Finish(Run);
  end;
end;

procedure TestWriteProtect;
var
  Run: TStackRun;
  Buffer: array[0..511] of Byte;
begin
  Check(Start(Run, $5249, True, True), 'sd stack: write protect: the driver starts on a 5249');
  try
    Settle(Run);
    Check(ReadEvent(Run) and (Run.Event.Kind = DriverBlockPublished) and
      ((Run.Event.Flags and DriverBlockReadOnly) <> 0), 'sd stack: write protect: published read only');
    FillChar(Buffer, SizeOf(Buffer), $5A);
    Check(Call(Run, DriverRequestWrite, 0, 0, @Buffer[0], 512) = ErrorReadOnly,
      'sd stack: write protect: a write refused (ErrorReadOnly)');
    Check(Call(Run, DriverRequestRead, 0, 0, @Buffer[0], 512) = ErrorNone, 'sd stack: write protect: reads go');
  finally
    Finish(Run);
  end;
end;

procedure TestLateCard;
var
  Run: TStackRun;
  Buffer: array[0..511] of Byte;
begin
  Check(Start(Run, $5260, False, False), 'sd stack: an empty slot: the driver starts on a 5260');
  try
    Settle(Run);
    Check(not ReadEvent(Run), 'sd stack: an empty slot: nothing published');
    Check(Call(Run, DriverRequestRead, 0, 0, @Buffer[0], 512) = ErrorNoDevice,
      'sd stack: an empty slot: reads fail (ErrorNoDevice)');
    Run.Card.Removed := False;
    Run.Model.SetPresence(ModelSdExist, ModelSdInt);
    Run.Model.RaiseIfPending;
    Settle(Run);
    Check(ReadEvent(Run) and (Run.Event.Kind = DriverBlockPublished), 'sd stack: a card put in: published');
    Check(Call(Run, DriverRequestRead, 0, 512 * 5, @Buffer[0], 512) = ErrorNone, 'sd stack: a card put in: read');
  finally
    Finish(Run);
  end;
end;

procedure TestRemovedMidTransfer;
var
  Run: TStackRun;
  Buffer: array of Byte;
  Status: LongInt;
begin
  Check(Start(Run, $5261, True, False), 'sd stack: taken out mid-transfer: the driver starts on a 5261');
  try
    Settle(Run);
    Check(ReadEvent(Run) and (Run.Event.Kind = DriverBlockPublished), 'sd stack: taken out mid-transfer: published');
    SetLength(Buffer, 65536);
    Run.Card.RemoveAfterBlocks := Run.Card.BlocksMoved + 40;
    Status := Call(Run, DriverRequestRead, 0, 0, @Buffer[0], 65536);
    Check(Status = ErrorNoDevice, Format('sd stack: taken out mid-transfer: the read fails (%d)', [Status]));
    Check(ReadEvent(Run) and (Run.Event.Kind = DriverBlockMediumGone),
      'sd stack: taken out mid-transfer: the medium gone');
    Settle(Run);
    Check(not Run.Driver.Card.HasCard and not ReadEvent(Run), 'sd stack: taken out mid-transfer: nothing more');
  finally
    Finish(Run);
  end;
end;

procedure TestSdStack;
begin
  TestPresentCard;
  TestTuningFails;
  TestWriteProtect;
  TestLateCard;
  TestRemovedMidTransfer;
end;

end.
