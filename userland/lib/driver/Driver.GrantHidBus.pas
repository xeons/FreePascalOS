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
  The HID collection bus over its grant (DriverBusHidCollection): the
  descriptor and description are grant calls; GET_REPORT, SET_REPORT and
  the input reads go through the grant's bus ring (ControlGrantOpenBusRing).
  GET_REPORT and SET_REPORT are waited for (pool slot 0); input reads
  stay posted in slots 1 to MaximumPostedReads, their reports queued as
  their completions are taken (ServeBus's turn, or while a GET_REPORT
  waits).
}
unit Driver.GrantHidBus;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  DriverRings,
  Driver.Bus,
  Driver.GrantBus,
  Driver.HidBus;

const
  MaximumPostedReads = 4;
  HidSlotBytes = 4096;

type
  TPostedRead = record
    InUse: Boolean;
    RequestId: QWord;
  end;

  TGrantHidBus = class(THidCollectionBus)
  private
    FResources: TGrantBus;
    FSection: Int64;
    FSubmitEvent: Int64;
    FCompleteEvent: Int64;
    FBase: PByte;
    FSubmission: TDriverRingView;
    FCompletion: TDriverRingView;
    FNextId: QWord;
    FReads: array[1..MaximumPostedReads] of TPostedRead;
    FWanted: LongInt;
    FInputs: array of TBytes;
    FTimes: array of QWord;
    FViolation: Boolean;
    function Grant: Int64;
    function Put(const Entry: TAbiDriverRingEntry): Boolean;
    { Takes completions: input reads' reports queued; the one of WaitId
      (0: none) returned in Answer. }
    function Drain(WaitId: QWord; out Answer: TAbiDriverRingEntry): Boolean;
    procedure Repost;
  public
    constructor Create(AGrant: Int64);
    destructor Destroy; override;
    function Open: LongInt;
    function DescribeHid(out Description: TAbiGrantHidDescription): LongInt; override;
    function ReadDescriptor(out Data: TBytes): LongInt; override;
    function GetReport(Kind, Id: Byte; Capacity: LongWord; out Data: TBytes): LongInt; override;
    function SetReport(Kind, Id: Byte; const Data: TBytes): LongInt; override;
    function PostInputReads(Count: LongInt): LongInt; override;
    function TakeInput(out Report: TBytes; out ReportTime: QWord): Boolean; override;
    function EventHandle: Int64; override;
    function PrepareToSleep: Boolean; override;
    procedure Woken; override;
    property Violation: Boolean read FViolation;
  end;

implementation

uses
  Sys.Kernel,
  Sys.Objects,
  Sys.Time;

const
  WaitMilliseconds = 2000;

constructor TGrantHidBus.Create(AGrant: Int64);
begin
  inherited Create;
  FResources := TGrantBus.Create(AGrant);
  FSection := -1;
  FSubmitEvent := -1;
  FCompleteEvent := -1;
end;

destructor TGrantHidBus.Destroy;
begin
  if FBase <> nil then
    UnmapSection(FBase);
  if FSection >= 0 then
    CloseHandle(FSection);
  if FSubmitEvent >= 0 then
    CloseHandle(FSubmitEvent);
  if FCompleteEvent >= 0 then
    CloseHandle(FCompleteEvent);
  FResources.Free;
  inherited Destroy;
end;

function TGrantHidBus.Grant: Int64;
begin
  Result := FResources.Grant;
end;

function TGrantHidBus.Open: LongInt;
var
  Ring: TAbiGrantUsbRing;
begin
  if FBase <> nil then
    Exit(ErrorNone);
  Ring := Default(TAbiGrantUsbRing);
  Ring.Size := SizeOf(Ring);
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantOpenBusRing, @Ring, SizeOf(Ring),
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

function TGrantHidBus.DescribeHid(out Description: TAbiGrantHidDescription): LongInt;
begin
  Description := Default(TAbiGrantHidDescription);
  Description.Size := SizeOf(Description);
  Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantHidDescribe, @Description, SizeOf(Description),
    ControlDataIn or ControlDataOut));
end;

function TGrantHidBus.ReadDescriptor(out Data: TBytes): LongInt;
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
    Result := StatusOf(KernelControlHandleWithData(Grant, ControlGrantHidReadDescriptor, @Buffer[0], Length(Buffer),
      ControlDataIn or ControlDataOut));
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

function TGrantHidBus.Put(const Entry: TAbiDriverRingEntry): Boolean;
begin
  Result := PutEntry(FSubmission, Entry) = RingPut;
  if Result and ConsumerWantsSignal(FSubmission) then
    SetEvent(FSubmitEvent);
end;

function TGrantHidBus.Drain(WaitId: QWord; out Answer: TAbiDriverRingEntry): Boolean;
var
  Entry: TAbiDriverRingEntry;
  Outcome: TRingTake;
  Slot: LongInt;
  Found: Boolean;
  Length: LongWord;
begin
  Result := False;
  Answer := Default(TAbiDriverRingEntry);
  if FBase = nil then
    Exit;
  repeat
    Outcome := TakeEntry(FCompletion, Entry);
    if Outcome = RingViolation then
      FViolation := True;
    if Outcome <> RingTaken then
      Exit;
    if (WaitId <> 0) and (Entry.RequestId = WaitId) then
    begin
      Answer := Entry;
      Result := True;
      Exit;
    end;
    Found := False;
    for Slot := 1 to MaximumPostedReads do
      if FReads[Slot].InUse and (FReads[Slot].RequestId = Entry.RequestId) then
      begin
        Found := True;
        FReads[Slot].InUse := False;
        if (Entry.Status = ErrorNone) and (Entry.Value > 0) and (Entry.Value <= HidSlotBytes) then
        begin
          Length := LongWord(Entry.Value);
          SetLength(FInputs, System.Length(FInputs) + 1);
          SetLength(FInputs[High(FInputs)], Length);
          Move(FBase[DriverRingPoolOffset + LongWord(Slot) * HidSlotBytes], FInputs[High(FInputs)][0], Length);
          SetLength(FTimes, System.Length(FTimes) + 1);
          FTimes[High(FTimes)] := Entry.Offset;
        end;
      end;
    if not Found then
      { An answer to an operation given up on. }
      Continue;
  until False;
end;

procedure TGrantHidBus.Repost;
var
  Slot: LongInt;
  Posted: LongInt;
  Entry: TAbiDriverRingEntry;
begin
  if FBase = nil then
    Exit;
  Posted := 0;
  for Slot := 1 to MaximumPostedReads do
    if FReads[Slot].InUse then
      Inc(Posted);
  for Slot := 1 to MaximumPostedReads do
  begin
    if Posted >= FWanted then
      Break;
    if FReads[Slot].InUse then
      Continue;
    Inc(FNextId);
    Entry := Default(TAbiDriverRingEntry);
    Entry.RequestId := FNextId;
    Entry.Operation := DriverHidInputReport;
    Entry.Code := DriverHidAnyReport;
    Entry.BufferOffset := LongWord(Slot) * HidSlotBytes;
    Entry.BufferLength := HidSlotBytes;
    if not Put(Entry) then
      Break;
    FReads[Slot].InUse := True;
    FReads[Slot].RequestId := Entry.RequestId;
    Inc(Posted);
  end;
end;

function TGrantHidBus.GetReport(Kind, Id: Byte; Capacity: LongWord; out Data: TBytes): LongInt;
var
  Entry: TAbiDriverRingEntry;
  Answer: TAbiDriverRingEntry;
  GiveUp: QWord;
begin
  Data := nil;
  if FBase = nil then
    Exit(ErrorNoDevice);
  if (Capacity = 0) or (Capacity > HidSlotBytes) then
    Exit(ErrorInvalidArgument);
  Inc(FNextId);
  Entry := Default(TAbiDriverRingEntry);
  Entry.RequestId := FNextId;
  Entry.Operation := DriverHidGetReport;
  Entry.Code := Kind or (LongWord(Id) shl 8);
  Entry.BufferOffset := 0;
  Entry.BufferLength := Capacity;
  Entry.Deadline := UptimeMilliseconds + WaitMilliseconds;
  if not Put(Entry) then
    Exit(ErrorBusy);
  GiveUp := UptimeMilliseconds + WaitMilliseconds;
  repeat
    if Drain(Entry.RequestId, Answer) then
    begin
      Result := Answer.Status;
      if (Result = ErrorNone) and (Answer.Value > 0) and (Answer.Value <= Capacity) then
      begin
        SetLength(Data, Answer.Value);
        Move(FBase[DriverRingPoolOffset], Data[0], Answer.Value);
      end;
      Exit;
    end;
    if UptimeMilliseconds >= GiveUp then
      Exit(ErrorTimedOut);
    if DriverRings.PrepareToSleep(FCompletion) then
      WaitForHandles([FCompleteEvent], 20);
    CancelSleep(FCompletion);
  until False;
end;

function TGrantHidBus.SetReport(Kind, Id: Byte; const Data: TBytes): LongInt;
var
  Entry: TAbiDriverRingEntry;
  Answer: TAbiDriverRingEntry;
  GiveUp: QWord;
begin
  if FBase = nil then
    Exit(ErrorNoDevice);
  if (Length(Data) = 0) or (Length(Data) > HidSlotBytes) then
    Exit(ErrorInvalidArgument);
  Inc(FNextId);
  Entry := Default(TAbiDriverRingEntry);
  Entry.RequestId := FNextId;
  Entry.Operation := DriverHidSetReport;
  Entry.Code := Kind or (LongWord(Id) shl 8);
  Entry.BufferOffset := 0;
  Entry.BufferLength := Length(Data);
  Entry.Deadline := UptimeMilliseconds + WaitMilliseconds;
  Move(Data[0], FBase[DriverRingPoolOffset], Length(Data));
  if not Put(Entry) then
    Exit(ErrorBusy);
  GiveUp := UptimeMilliseconds + WaitMilliseconds;
  repeat
    if Drain(Entry.RequestId, Answer) then
      Exit(Answer.Status);
    if UptimeMilliseconds >= GiveUp then
      Exit(ErrorTimedOut);
    if DriverRings.PrepareToSleep(FCompletion) then
      WaitForHandles([FCompleteEvent], 20);
    CancelSleep(FCompletion);
  until False;
end;

function TGrantHidBus.PostInputReads(Count: LongInt): LongInt;
begin
  if Count > MaximumPostedReads then
    Count := MaximumPostedReads;
  FWanted := Count;
  Repost;
  Result := ErrorNone;
end;

function TGrantHidBus.TakeInput(out Report: TBytes; out ReportTime: QWord): Boolean;
var
  Unused: TAbiDriverRingEntry;
begin
  Report := nil;
  ReportTime := 0;
  if Length(FInputs) = 0 then
    Drain(0, Unused);
  Result := Length(FInputs) > 0;
  if Result then
  begin
    Report := FInputs[0];
    ReportTime := FTimes[0];
    Delete(FInputs, 0, 1);
    Delete(FTimes, 0, 1);
  end;
  Repost;
end;

function TGrantHidBus.EventHandle: Int64;
begin
  Result := FCompleteEvent;
end;

function TGrantHidBus.PrepareToSleep: Boolean;
begin
  if FBase = nil then
    Exit(True);
  Result := (Length(FInputs) = 0) and DriverRings.PrepareToSleep(FCompletion);
end;

procedure TGrantHidBus.Woken;
begin
  if FBase <> nil then
    CancelSleep(FCompletion);
end;

end.
