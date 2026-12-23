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
  The USB interface bus over its grant (DriverBusUsbInterface): the
  grant describes the interface (ControlGrantUsbDescribe) and opens its
  bus ring (ControlGrantUsbOpenRing: a section like the request
  stream's, with two events), in which this side submits and the kernel
  completes. Transfer data goes through the ring's pool, one 4 KiB slot
  a transfer (an isochronous transfer's packet table too); the stream
  pool (ControlGrantUsbOpenStream) and a class device's pool
  (ControlGrantMapClassPool) are sections mapped here. The kernel's event is signalled only when it said it
  sleeps, and the host sleeps on the completion event the same way
  (PrepareToSleep).

  After the relay revoked the grant (the driver is being restarted) the
  calls fail with ErrorNoDevice; the ring's handles go with the
  process.
}
unit Driver.GrantUsbBus;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  DriverRings,
  Driver.Bus,
  Driver.UsbBus;

type
  TOutstandingTransfer = record
    InUse: Boolean;
    RequestId: QWord;
    Tag: QWord;
    Operation: LongWord;
    Endpoint: Byte;
    Slot: LongInt;
    Length: LongWord;
    PacketCount: LongInt;
    InPool: Boolean;
  end;

  TGrantUsbBus = class(TUsbDeviceBus)
  private
    FGrant: Int64;
    FSection: Int64;
    FSubmitEvent: Int64;
    FCompleteEvent: Int64;
    FBase: PByte;
    FSubmission: TDriverRingView;
    FCompletion: TDriverRingView;
    FOutstanding: array[0..DriverRingEntries - 1] of TOutstandingTransfer;
    FSlotUsed: array[0..DriverRingPoolBytes div UsbMaximumTransfer - 1] of Boolean;
    FNextId: QWord;
    FOutstandingCount: LongInt;
    FViolation: Boolean;
    FStreamSection: Int64;
    FStreamPool: PByte;
    FStreamBytes: LongWord;
    function FreeSlot: LongInt;
    function Put(const Entry: TAbiDriverRingEntry): Boolean;
  public
    constructor Create(Grant: Int64);
    destructor Destroy; override;
    { Opens the bus ring; an Abi error if the grant refused. }
    function Open: LongInt;
    function DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt; override;
    function Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt; override;
    procedure CancelTransfer(TransferId: QWord); override;
    function TakeCompletion(out Completion: TUsbCompletion): Boolean; override;
    function Outstanding: LongInt; override;
    function OpenStreamPool(Bytes: LongWord): LongInt; override;
    function StreamPool: PByte; override;
    function StreamPoolBytes: LongWord; override;
    function MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt; override;
    procedure UnmapClassPool(var Pool: TClassPool); override;
    function ReadConfiguration(out Data: TBytes): LongInt; override;
    function EventHandle: Int64; override;
    function PrepareToSleep: Boolean; override;
    procedure Woken; override;
    property Violation: Boolean read FViolation;
  end;

implementation

uses
  Sys.Kernel,
  Sys.Objects,
  Driver.GrantBus;

constructor TGrantUsbBus.Create(Grant: Int64);
begin
  inherited Create;
  FGrant := Grant;
  FSection := -1;
  FSubmitEvent := -1;
  FCompleteEvent := -1;
  FStreamSection := -1;
end;

destructor TGrantUsbBus.Destroy;
begin
  if FStreamPool <> nil then
    UnmapSection(FStreamPool);
  if FStreamSection >= 0 then
    CloseHandle(FStreamSection);
  if FBase <> nil then
    UnmapSection(FBase);
  if FSection >= 0 then
    CloseHandle(FSection);
  if FSubmitEvent >= 0 then
    CloseHandle(FSubmitEvent);
  if FCompleteEvent >= 0 then
    CloseHandle(FCompleteEvent);
  if FGrant >= 0 then
    CloseHandle(FGrant);
  inherited Destroy;
end;

function TGrantUsbBus.Open: LongInt;
var
  Ring: TAbiGrantUsbRing;
begin
  if FBase <> nil then
    Exit(ErrorNone);
  Ring := Default(TAbiGrantUsbRing);
  Ring.Size := SizeOf(Ring);
  Result := StatusOf(KernelControlHandleWithData(FGrant, ControlGrantUsbOpenRing, @Ring, SizeOf(Ring),
    ControlDataIn or ControlDataOut));
  if Result <> ErrorNone then
    Exit;
  FSection := Ring.Section;
  FSubmitEvent := Ring.SubmitEvent;
  FCompleteEvent := Ring.CompleteEvent;
  if (Ring.SectionBytes <> DriverRingSectionBytes) or (Ring.EntryCount <> DriverRingEntries) then
    Exit(ErrorInvalidArgument);
  FBase := MapSection(FSection, 0, DriverRingSectionBytes);
  if FBase = nil then
    Exit(ErrorOutOfMemory);
  if not RingHeaderIsValid(FBase, DriverRingSectionBytes) then
    Exit(ErrorInvalidArgument);
  ViewSubmissionRing(FBase, FSubmission);
  ViewCompletionRing(FBase, FCompletion);
end;

function TGrantUsbBus.DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt;
begin
  Description := Default(TAbiGrantUsbDescription);
  Description.Size := SizeOf(Description);
  Result := StatusOf(KernelControlHandleWithData(FGrant, ControlGrantUsbDescribe, @Description, SizeOf(Description),
    ControlDataIn or ControlDataOut));
end;

function TGrantUsbBus.OpenStreamPool(Bytes: LongWord): LongInt;
var
  Request: TAbiGrantUsbStream;
begin
  if FStreamPool <> nil then
    Exit(ErrorBusy);
  Request := Default(TAbiGrantUsbStream);
  Request.Size := SizeOf(Request);
  Request.Bytes := Bytes;
  Result := StatusOf(KernelControlHandleWithData(FGrant, ControlGrantUsbOpenStream, @Request, SizeOf(Request),
    ControlDataIn or ControlDataOut));
  if Result <> ErrorNone then
    Exit;
  FStreamSection := Request.Section;
  FStreamPool := MapSection(FStreamSection, 0, Bytes);
  if FStreamPool = nil then
    Exit(ErrorOutOfMemory);
  FStreamBytes := Bytes;
end;

function TGrantUsbBus.ReadConfiguration(out Data: TBytes): LongInt;
var
  Buffer: array of Byte;
  Piece: ^TAbiGrantUsbConfigurationPiece;
  Offset: LongWord;
begin
  Data := nil;
  SetLength(Buffer, SizeOf(TAbiGrantUsbConfigurationPiece) + GrantUsbConfigurationPieceBytes);
  Piece := @Buffer[0];
  Offset := 0;
  repeat
    FillChar(Buffer[0], Length(Buffer), 0);
    Piece^.Size := SizeOf(TAbiGrantUsbConfigurationPiece);
    Piece^.Offset := Offset;
    Result := StatusOf(KernelControlHandleWithData(FGrant, ControlGrantUsbReadConfiguration, @Buffer[0],
      Length(Buffer), ControlDataIn or ControlDataOut));
    if Result <> ErrorNone then
      Exit;
    if Length(Data) = 0 then
      SetLength(Data, Piece^.TotalLength);
    if (Piece^.TotalLength <> LongWord(Length(Data))) or (Piece^.Length > Piece^.TotalLength - Offset) then
      Exit(ErrorInvalidArgument);
    if Piece^.Length > 0 then
      Move(Buffer[SizeOf(TAbiGrantUsbConfigurationPiece)], Data[Offset], Piece^.Length);
    Inc(Offset, Piece^.Length);
  until (Piece^.Length = 0) or (Offset >= Piece^.TotalLength);
  if Offset <> LongWord(Length(Data)) then
    Result := ErrorIo;
end;

function TGrantUsbBus.StreamPool: PByte;
begin
  Result := FStreamPool;
end;

function TGrantUsbBus.StreamPoolBytes: LongWord;
begin
  Result := FStreamBytes;
end;

function TGrantUsbBus.MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt;
var
  Request: TAbiGrantClassPool;
begin
  Pool := Default(TClassPool);
  Pool.Handle := -1;
  Request := Default(TAbiGrantClassPool);
  Request.Size := SizeOf(Request);
  Request.Serial := Serial;
  Result := StatusOf(KernelControlHandleWithData(FGrant, ControlGrantMapClassPool, @Request, SizeOf(Request),
    ControlDataIn or ControlDataOut));
  if Result <> ErrorNone then
    Exit;
  Pool.Handle := Request.Section;
  Pool.Base := MapSection(Request.Section, 0, Request.Bytes);
  if Pool.Base = nil then
  begin
    CloseHandle(Pool.Handle);
    Pool.Handle := -1;
    Exit(ErrorOutOfMemory);
  end;
  Pool.Bytes := Request.Bytes;
  Pool.BufferCount := Request.BufferCount;
  Pool.BufferBytes := Request.BufferBytes;
  Pool.Serial := Serial;
end;

procedure TGrantUsbBus.UnmapClassPool(var Pool: TClassPool);
begin
  if Pool.Base <> nil then
    UnmapSection(Pool.Base);
  if Pool.Handle >= 0 then
    CloseHandle(Pool.Handle);
  Pool := Default(TClassPool);
  Pool.Handle := -1;
end;

function TGrantUsbBus.FreeSlot: LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FSlotUsed) do
    if not FSlotUsed[Index] then
      Exit(Index);
  Result := -1;
end;

function TGrantUsbBus.Put(const Entry: TAbiDriverRingEntry): Boolean;
begin
  Result := PutEntry(FSubmission, Entry) = RingPut;
  if Result and ConsumerWantsSignal(FSubmission) then
    SetEvent(FSubmitEvent);
end;

function TGrantUsbBus.Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt;
var
  Entry: TAbiDriverRingEntry;
  Index: LongInt;
  Unused: LongInt;
  Slot: LongInt;
  IsIsochronous: Boolean;
  SlotBytes: LongWord;
begin
  TransferId := 0;
  if FBase = nil then
    Exit(ErrorNoDevice);
  IsIsochronous := Transfer.Operation in [DriverUsbIsochronousIn, DriverUsbIsochronousOut];
  if IsIsochronous then
  begin
    if (Length(Transfer.Packets) = 0) or (Length(Transfer.Packets) > DriverUsbIsochronousMaximumPackets) then
      Exit(ErrorInvalidArgument);
    SlotBytes := Length(Transfer.Packets) * SizeOf(TAbiUsbIsochronousPacket);
  end
  else if Transfer.InPool then
  begin
    if (Transfer.Length = 0) or (Transfer.Length > DriverUsbStreamTransferMaximum) then
      Exit(ErrorInvalidArgument);
    SlotBytes := 0;
  end
  else
  begin
    if Transfer.Length > UsbMaximumTransfer then
      Exit(ErrorInvalidArgument);
    SlotBytes := Transfer.Length;
  end;
  Unused := -1;
  for Index := 0 to High(FOutstanding) do
    if not FOutstanding[Index].InUse then
    begin
      Unused := Index;
      Break;
    end;
  if Unused < 0 then
    Exit(ErrorBusy);
  Slot := -1;
  if SlotBytes > 0 then
  begin
    Slot := FreeSlot;
    if Slot < 0 then
      Exit(ErrorBusy);
  end;
  Inc(FNextId);
  Entry := Default(TAbiDriverRingEntry);
  Entry.RequestId := FNextId;
  Entry.Operation := Transfer.Operation;
  Entry.Deadline := Transfer.Deadline;
  if Transfer.Operation in [DriverUsbControl, DriverUsbSetInterface] then
    Entry.Code := Transfer.Setup
  else
    Entry.Code := Transfer.Endpoint;
  if IsIsochronous then
  begin
    Entry.Value := Length(Transfer.Packets);
    Entry.BufferOffset := LongWord(Slot) * UsbMaximumTransfer;
    Entry.BufferLength := SlotBytes;
    Move(Transfer.Packets[0], FBase[DriverRingPoolOffset + Entry.BufferOffset], SlotBytes);
  end
  else if Transfer.InPool then
  begin
    Entry.Flags := DriverEntryStreamPool;
    Entry.BufferOffset := Transfer.PoolOffset;
    Entry.BufferLength := Transfer.Length;
  end
  else if Slot >= 0 then
  begin
    Entry.BufferOffset := LongWord(Slot) * UsbMaximumTransfer;
    Entry.BufferLength := Transfer.Length;
    if Length(Transfer.Data) >= Int64(Transfer.Length) then
      Move(Transfer.Data[0], FBase[DriverRingPoolOffset + Entry.BufferOffset], Transfer.Length)
    else if Length(Transfer.Data) > 0 then
      Move(Transfer.Data[0], FBase[DriverRingPoolOffset + Entry.BufferOffset], Length(Transfer.Data));
  end;
  if not Put(Entry) then
    Exit(ErrorBusy);
  if Slot >= 0 then
    FSlotUsed[Slot] := True;
  FOutstanding[Unused].InUse := True;
  FOutstanding[Unused].RequestId := Entry.RequestId;
  FOutstanding[Unused].Tag := Transfer.Tag;
  FOutstanding[Unused].Operation := Transfer.Operation;
  FOutstanding[Unused].Endpoint := Byte(Entry.Code);
  FOutstanding[Unused].Slot := Slot;
  FOutstanding[Unused].Length := Transfer.Length;
  FOutstanding[Unused].PacketCount := Length(Transfer.Packets);
  FOutstanding[Unused].InPool := Transfer.InPool;
  Inc(FOutstandingCount);
  TransferId := Entry.RequestId;
  Result := ErrorNone;
end;

procedure TGrantUsbBus.CancelTransfer(TransferId: QWord);
var
  Entry: TAbiDriverRingEntry;
begin
  if FBase = nil then
    Exit;
  Entry := Default(TAbiDriverRingEntry);
  Entry.RequestId := TransferId;
  Entry.Operation := DriverRequestCancel;
  Put(Entry);
end;

function TGrantUsbBus.TakeCompletion(out Completion: TUsbCompletion): Boolean;
var
  Entry: TAbiDriverRingEntry;
  Index: LongInt;
  Outcome: TRingTake;
  Moved: LongWord;
begin
  Completion := Default(TUsbCompletion);
  Result := False;
  if FBase = nil then
    Exit;
  repeat
    Outcome := TakeEntry(FCompletion, Entry);
    if Outcome = RingViolation then
      FViolation := True;
    if Outcome <> RingTaken then
      Exit;
    for Index := 0 to High(FOutstanding) do
      if FOutstanding[Index].InUse and (FOutstanding[Index].RequestId = Entry.RequestId) then
      begin
        Completion.Tag := FOutstanding[Index].Tag;
        Completion.TransferId := Entry.RequestId;
        Completion.Operation := FOutstanding[Index].Operation;
        Completion.Endpoint := FOutstanding[Index].Endpoint;
        Completion.Status := Entry.Status;
        Completion.ReportTime := Entry.Offset;
        Moved := 0;
        if (Entry.Status = ErrorNone) and (Entry.Value > 0) then
        begin
          Moved := FOutstanding[Index].Length;
          if Entry.Value < Int64(Moved) then
            Moved := LongWord(Entry.Value);
        end;
        Completion.Moved := Moved;
        if FOutstanding[Index].PacketCount > 0 then
        begin
          { The packet table, as the kernel filled it in. }
          SetLength(Completion.Packets, FOutstanding[Index].PacketCount);
          Move(FBase[DriverRingPoolOffset + LongWord(FOutstanding[Index].Slot) * UsbMaximumTransfer],
            Completion.Packets[0], FOutstanding[Index].PacketCount * SizeOf(TAbiUsbIsochronousPacket));
        end
        else if (Moved > 0) and not FOutstanding[Index].InPool and (FOutstanding[Index].Slot >= 0) and
           ((Completion.Operation in [DriverUsbInterruptIn, DriverUsbBulkIn]) or
            ((Completion.Operation = DriverUsbControl) and ((Byte(Entry.Code) and UsbDirectionIn) <> 0))) then
        begin
          SetLength(Completion.Data, Moved);
          Move(FBase[DriverRingPoolOffset + LongWord(FOutstanding[Index].Slot) * UsbMaximumTransfer],
            Completion.Data[0], Moved);
        end;
        if FOutstanding[Index].Slot >= 0 then
          FSlotUsed[FOutstanding[Index].Slot] := False;
        FOutstanding[Index].InUse := False;
        Dec(FOutstandingCount);
        Exit(True);
      end;
    { One the kernel had no business completing. }
    FViolation := True;
  until False;
end;

function TGrantUsbBus.Outstanding: LongInt;
begin
  Result := FOutstandingCount;
end;

function TGrantUsbBus.EventHandle: Int64;
begin
  Result := FCompleteEvent;
end;

function TGrantUsbBus.PrepareToSleep: Boolean;
begin
  if FBase = nil then
    Exit(True);
  Result := DriverRings.PrepareToSleep(FCompletion);
end;

procedure TGrantUsbBus.Woken;
begin
  if FBase <> nil then
    CancelSleep(FCompletion);
end;

end.
