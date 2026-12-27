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
  The Memory Stick core (Linux's drivers/memstick/core/memstick.c),
  synchronous: a media driver's chain of requests (its next_request
  handlers) is straight code here, each request run to its end.

  - Requests (memstick_new_req, memstick_next_req): a request that
    fails is sent again, up to twice (cmd_retries 3: memstick_new_req's
    3 is replaced by cmd_retries - 1 as soon as the card's handler gives
    the chain's first request); memstick_init_req sets the TPC, the
    direction (TPC bit 3: write), up to 15 bytes, and the card's INT for
    SET_CMD and EX_SET_CMD.
  - The register window (memstick_set_rw_addr: SET_RW_REG_ADRS with the
    card's read and write offsets and lengths).
  - A card's identity (memstick_alloc_card): the window on the ID
    register (offset 4, 4 bytes both ways), READ_REG: type, interface
    mode, category, class.
  - The check (memstick_check): power on and the serial interface when
    no card is known, the card identified; a known card is kept if its
    window can be set again, its identity is the same and its driver
    still wants it (card->check), else it goes and the new one comes;
    no card at all: power off. Which driver takes a card is the
    caller's (Drivers.Memstick.Protocol's MemstickCardKind).
}
unit Drivers.Memstick.Core;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Memstick.Host,
  Drivers.Memstick.Protocol;

type
  PMemstickCard = ^TMemstickCard;
  TMemstickCard = record
    Host: PMemstickHost;
    Id: TMemstickId;
    { The register window (card->reg_addr). }
    ReadOffset: Byte;
    ReadLength: Byte;
    WriteOffset: Byte;
    WriteLength: Byte;
    { The request's retries left (host->retries). }
    Retries: Integer;
    { The last request (card->current_mrq). }
    Request: TMemstickRequest;
  end;

  TMemstickCheckResult = (
    { No card answers: the slot is powered off. }
    MemstickCheckNoCard,
    { The card known is still there (Known stays). }
    MemstickCheckSameCard,
    { A card to bring up (the one known, if any, is gone). }
    MemstickCheckNewCard,
    { The power did not come on. }
    MemstickCheckPowerFailed);

{ memstick_init_req: a short request (Data may be nil for a read). }
procedure MemstickInitializeRequest(var Request: TMemstickRequest; Tpc: Byte; Data: Pointer; Length: Integer);
{ memstick_init_req_sg: a long request of Length bytes at Buffer. }
procedure MemstickInitializeLongRequest(var Request: TMemstickRequest; Tpc: Byte; Buffer: PByte; Length: LongWord);
{ Runs Card^.Request as initialized, again while it fails and retries
  are left; its error. }
function MemstickRunRequest(Card: PMemstickCard): Integer;
{ memstick_set_rw_addr. }
function MemstickSetRegisterWindow(Card: PMemstickCard): Integer;
{ memstick_power_on: power, then the serial interface. }
function MemstickPowerOnSlot(Host: PMemstickHost): Integer;
procedure MemstickPowerOffSlot(Host: PMemstickHost);
{ memstick_alloc_card: the card's identity into Card (Card^.Host set,
  the window on the ID register). }
function MemstickReadIdentity(Card: PMemstickCard): Integer;
{ memstick_check. Known: the card brought up before (nil none) and
  KnownStillWanted its driver's check; NewCard: the card found. The
  host's lock is the caller's. }
function MemstickCheck(Host: PMemstickHost; Known: PMemstickCard; KnownStillWanted: Boolean;
  out NewCard: TMemstickCard): TMemstickCheckResult;

implementation

uses
  Runtime.Memory;

const
  CommandRetries = 3;

procedure MemstickInitializeRequest(var Request: TMemstickRequest; Tpc: Byte; Data: Pointer; Length: Integer);
begin
  Request.Tpc := Tpc;
  Request.IsRead := not TpcWrites(Tpc);
  if Length > SizeOf(Request.Data) then
    Length := SizeOf(Request.Data);
  if Length < 0 then
    Length := 0;
  Request.DataLength := Byte(Length);
  if not Request.IsRead and (Data <> nil) then
    CopyMemory(@Request.Data[0], Data, Length);
  Request.LongData := False;
  Request.Buffer := nil;
  Request.Length := 0;
  Request.NeedCardInterrupt := TpcNeedsInterrupt(Tpc);
  Request.InterruptRegister := 0;
  Request.Error := MemstickErrorNone;
end;

procedure MemstickInitializeLongRequest(var Request: TMemstickRequest; Tpc: Byte; Buffer: PByte; Length: LongWord);
begin
  Request.Tpc := Tpc;
  Request.IsRead := not TpcWrites(Tpc);
  Request.Buffer := Buffer;
  Request.Length := Length;
  Request.LongData := True;
  Request.DataLength := 0;
  Request.NeedCardInterrupt := TpcNeedsInterrupt(Tpc);
  Request.InterruptRegister := 0;
  Request.Error := MemstickErrorNone;
end;

function MemstickRunRequest(Card: PMemstickCard): Integer;
var
  Host: PMemstickHost;
begin
  Host := Card^.Host;
  Card^.Retries := CommandRetries - 1;
  repeat
    Card^.Request.Error := MemstickErrorNone;
    Card^.Request.InterruptRegister := 0;
    Host^.Operations.Request(Host^.Context, Card^.Request);
    if (Card^.Request.Error = MemstickErrorNone) or (Card^.Retries <= 0) then
      Break;
    Dec(Card^.Retries);
  until False;
  Result := Card^.Request.Error;
end;

function MemstickSetRegisterWindow(Card: PMemstickCard): Integer;
var
  Window: array[0..3] of Byte;
begin
  EncodeRegisterAddress(Card^.ReadOffset, Card^.ReadLength, Card^.WriteOffset, Card^.WriteLength, @Window[0]);
  MemstickInitializeRequest(Card^.Request, MsTpcSetReadWriteRegisterAddress, @Window[0], SizeOf(Window));
  Result := MemstickRunRequest(Card);
end;

function MemstickPowerOnSlot(Host: PMemstickHost): Integer;
begin
  Result := Host^.Operations.SetParameter(Host^.Context, MemstickParameterPower, MemstickPowerOn);
  if Result = MemstickErrorNone then
    Result := Host^.Operations.SetParameter(Host^.Context, MemstickParameterInterface, MemstickSerial);
end;

procedure MemstickPowerOffSlot(Host: PMemstickHost);
begin
  Host^.Operations.SetParameter(Host^.Context, MemstickParameterPower, MemstickPowerOff);
end;

function MemstickReadIdentity(Card: PMemstickCard): Integer;
begin
  Card^.ReadOffset := MemstickIdOffset;
  Card^.ReadLength := MemstickIdBytes;
  Card^.WriteOffset := MemstickIdOffset;
  Card^.WriteLength := MemstickIdBytes;
  Result := MemstickSetRegisterWindow(Card);
  if Result <> MemstickErrorNone then
    Exit;
  MemstickInitializeRequest(Card^.Request, MsTpcReadRegister, nil, MemstickIdBytes);
  Result := MemstickRunRequest(Card);
  if Result = MemstickErrorNone then
    Card^.Id := DecodeMemstickId(@Card^.Request.Data[0]);
end;

function SameIdentity(constref A, B: TMemstickId): Boolean;
begin
  Result := (A.CardType = B.CardType) and (A.Category = B.Category) and (A.CardClass = B.CardClass);
end;

function MemstickCheck(Host: PMemstickHost; Known: PMemstickCard; KnownStillWanted: Boolean;
  out NewCard: TMemstickCard): TMemstickCheckResult;
begin
  ZeroMemory(@NewCard, SizeOf(NewCard));
  NewCard.Host := Host;
  if Known = nil then
    if MemstickPowerOnSlot(Host) <> MemstickErrorNone then
    begin
      MemstickPowerOffSlot(Host);
      Exit(MemstickCheckPowerFailed);
    end;
  if MemstickReadIdentity(@NewCard) <> MemstickErrorNone then
  begin
    MemstickPowerOffSlot(Host);
    Exit(MemstickCheckNoCard);
  end;
  Result := MemstickCheckNewCard;
  if Known <> nil then
    { The known card's own window back, its identity the same, its
      driver still wanting it. }
    if (MemstickSetRegisterWindow(Known) = MemstickErrorNone) and SameIdentity(Known^.Id, NewCard.Id) and
       KnownStillWanted then
      Result := MemstickCheckSameCard;
end;

end.
