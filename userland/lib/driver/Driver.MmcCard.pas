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
  An SD (or MMC) card on a user-mode card host, as a disk of the relay's
  block class (Relay.BlockClass, DriverClassBlock): the kernel's MMC/SD
  core (Drivers.Mmc.Rescan, SdCard, SdUhs, Voltage, Transfer: Linux's
  drivers/mmc/core, built into libdriver) brings the card up on the
  host's operations (TMmcHost), and this unit is what Linux's
  drivers/mmc/core/block.c and bus.c are around it:

    a card coming (the host's card detect, mmc_rescan): the rescan
      round (MmcAttachCard), then the disk published with a block
      event (DriverBlockPublished: 512-byte blocks, the count, read only
      when the slot's switch says so or the card has no block write
      command class (mmc_blk_readonly), removable unless the host is
      MmcCapNonRemovable, the CID folded as the medium's identity, the
      model "SD card NAME" as the kernel's disk has it)
    a card going (mmc_sd_detect: the slot empty, or CMD13 unanswered
      while it says a card is there): DriverBlockMediumGone, the bus
      powered off, and the card looked for again
    reads and writes at byte offsets of whole blocks (CMD17/18,
      CMD24/25, Drivers.Mmc.Transfer); a write to a read-only card
      fails with ErrorReadOnly, any transfer without a card with
      ErrorNoDevice, a failed one with ErrorIo (and the card checked)
    flushes (DriverControlBlockFlush): nothing is cached (the SD cache
      extension is not turned on), so done at once

  The block events are reads the relay keeps posted; one with nothing
  to say waits, an event with no read waiting is kept until one comes.
}
unit Driver.MmcCard;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard;

type
  TMmcBlockCard = class
  private
    FDriver: TDriver;
    FHost: PMmcHost;
    FCard: TMmcCard;
    FHasCard: Boolean;
    FReadOnly: Boolean;
    FEventReads: array of TDriverRequest;
    FEvents: array of TAbiDriverBlockEvent;
    FLastFailure: string;
    procedure SendEvent(const Event: TAbiDriverBlockEvent);
    procedure Publish;
    procedure CardGone;
    function TryAttach: Boolean;
    function CardAnswers: Boolean;
    procedure Transfer(const Request: TDriverRequest; IsWrite: Boolean);
  public
    { Counters (for the tests and the driver's log). }
    Attached: LongWord;
    Removed: LongWord;
    Failures: LongWord;
    constructor Create(Driver: TDriver; Host: PMmcHost);
    { The slot's card detect changed (or the driver starts): the card
      brought up, or its going noted. }
    procedure CardChanged;
    { A block class request: True if it was one (and it is answered or
      kept). }
    function Serve(const Request: TDriverRequest): Boolean;
    function Cancel(RequestId: QWord): Boolean;
    { The driver stops: the bus off; the waiting reads answered. }
    procedure Stop;
    property HasCard: Boolean read FHasCard;
    property Card: TMmcCard read FCard;
    property ReadOnly: Boolean read FReadOnly;
    { Why the last card did not come up ("" if it did). }
    property LastFailure: string read FLastFailure;
  end;

implementation

uses
  Drivers.Mmc.Commands,
  Drivers.Mmc.Rescan,
  Drivers.Mmc.Transfer;

const
  { CCC_BLOCK_WRITE (include/linux/mmc/card.h's command classes). }
  CommandClassBlockWrite = LongWord(1) shl 4;
  { The card's address in a command's argument (bits 31-16). }
  RcaShift = 16;

constructor TMmcBlockCard.Create(Driver: TDriver; Host: PMmcHost);
begin
  inherited Create;
  FDriver := Driver;
  FHost := Host;
end;

procedure TMmcBlockCard.SendEvent(const Event: TAbiDriverBlockEvent);
var
  Request: TDriverRequest;
begin
  if Length(FEventReads) = 0 then
  begin
    SetLength(FEvents, Length(FEvents) + 1);
    FEvents[High(FEvents)] := Event;
    Exit;
  end;
  Request := FEventReads[0];
  Delete(FEventReads, 0, 1);
  if (Request.Data = nil) or (Request.Entry.BufferLength < SizeOf(Event)) then
  begin
    FDriver.Complete(Request, ErrorInvalidArgument, 0);
    Exit;
  end;
  Move(Event, Request.Data^, SizeOf(Event));
  FDriver.Complete(Request, ErrorNone, SizeOf(Event));
end;

procedure TMmcBlockCard.Publish;
var
  Event: TAbiDriverBlockEvent;
  Model: string;
begin
  Event := Default(TAbiDriverBlockEvent);
  Event.Size := SizeOf(Event);
  Event.Kind := DriverBlockPublished;
  Event.BlockBytes := SdBlockSize;
  Event.BlockCount := FCard.BlockCount;
  Event.MediumIdentity := MmcCardIdentity(FCard);
  if FReadOnly then
    Event.Flags := Event.Flags or DriverBlockReadOnly;
  if (FHost^.Capabilities and MmcCapNonRemovable) = 0 then
    Event.Flags := Event.Flags or DriverBlockRemovable;
  if not FCard.IsMmc then
    Model := 'SD card '
  else if (FHost^.Capabilities and MmcCapNonRemovable) <> 0 then
    Model := 'eMMC '
  else
    Model := 'MMC ';
  Model := Model + StrPas(@FCard.ProductName[0]);
  if Length(Model) > DriverBlockModelLength - 1 then
    SetLength(Model, DriverBlockModelLength - 1);
  if Model <> '' then
    Move(Model[1], Event.Model[0], Length(Model));
  SendEvent(Event);
end;

function TMmcBlockCard.TryAttach: Boolean;
var
  Failure: TMmcAttachFailure;
begin
  Result := False;
  ClaimMmcHost(FHost);
  try
    if not MmcCardIsPresent(FHost) then
      Exit;
    if not MmcAttachCard(FHost, FCard, Failure) then
    begin
      Inc(Failures);
      FLastFailure := 'no card came up';
      if Failure.Power <> nil then
        FLastFailure := StrPas(Failure.Power)
      else if Failure.Sd <> nil then
        FLastFailure := 'SD: ' + StrPas(Failure.Sd)
      else if Failure.Mmc <> nil then
        FLastFailure := 'MMC: ' + StrPas(Failure.Mmc);
      Exit;
    end;
    FReadOnly := MmcCardIsReadOnly(FHost) or
      ((not FCard.IsMmc) and ((FCard.CommandClasses and CommandClassBlockWrite) = 0));
  finally
    ReleaseMmcHost(FHost);
  end;
  FLastFailure := '';
  FHasCard := True;
  Inc(Attached);
  Publish;
  Result := True;
end;

procedure TMmcBlockCard.CardGone;
var
  Event: TAbiDriverBlockEvent;
begin
  if not FHasCard then
    Exit;
  FHasCard := False;
  Inc(Removed);
  ClaimMmcHost(FHost);
  try
    MmcPowerOff(FHost);
  finally
    ReleaseMmcHost(FHost);
  end;
  Event := Default(TAbiDriverBlockEvent);
  Event.Size := SizeOf(Event);
  Event.Kind := DriverBlockMediumGone;
  SendEvent(Event);
end;

{ mmc_sd_alive: CMD13 to the card's address. }
function TMmcBlockCard.CardAnswers: Boolean;
var
  Command: TMmcCommand;
begin
  ClaimMmcHost(FHost);
  try
    Result := MmcCardIsPresent(FHost) and
      MmcWaitForCommand(FHost, MmcSendStatus, FCard.Rca shl RcaShift, MmcResponseR1, Command);
  finally
    ReleaseMmcHost(FHost);
  end;
end;

procedure TMmcBlockCard.CardChanged;
begin
  if FHasCard and not CardAnswers then
    CardGone;
  if not FHasCard and MmcCardIsPresent(FHost) then
    TryAttach;
end;

procedure TMmcBlockCard.Transfer(const Request: TDriverRequest; IsWrite: Boolean);
var
  Moved: Boolean;
begin
  if not FHasCard then
  begin
    FDriver.Complete(Request, ErrorNoDevice, 0);
    Exit;
  end;
  if (Request.Data = nil) or (Request.Entry.BufferLength = 0) or
     (Request.Entry.BufferLength mod SdBlockSize <> 0) or (Request.Entry.Offset mod SdBlockSize <> 0) or
     ((Request.Entry.Offset + Request.Entry.BufferLength) div SdBlockSize > FCard.BlockCount) then
  begin
    FDriver.Complete(Request, ErrorInvalidArgument, 0);
    Exit;
  end;
  if IsWrite and FReadOnly then
  begin
    FDriver.Complete(Request, ErrorReadOnly, 0);
    Exit;
  end;
  ClaimMmcHost(FHost);
  try
    Moved := MmcMoveBlocks(FHost, FCard, IsWrite, Request.Entry.Offset div SdBlockSize,
      Request.Entry.BufferLength div SdBlockSize, Request.Data);
  finally
    ReleaseMmcHost(FHost);
  end;
  if Moved then
  begin
    FDriver.Complete(Request, ErrorNone, Request.Entry.BufferLength);
    Exit;
  end;
  { A card taken out mid-transfer: its going is told first. }
  if not CardAnswers then
  begin
    CardGone;
    FDriver.Complete(Request, ErrorNoDevice, 0);
  end
  else
    FDriver.Complete(Request, ErrorIo, 0);
end;

function TMmcBlockCard.Serve(const Request: TDriverRequest): Boolean;
var
  Event: TAbiDriverBlockEvent;
begin
  Result := True;
  case Request.Entry.Operation of
    DriverRequestRead:
      if Request.Entry.Code = DriverControlBlockEvent then
      begin
        SetLength(FEventReads, Length(FEventReads) + 1);
        FEventReads[High(FEventReads)] := Request;
        if Length(FEvents) > 0 then
        begin
          Event := FEvents[0];
          Delete(FEvents, 0, 1);
          SendEvent(Event);
        end;
      end
      else if Request.Entry.Code = 0 then
        Transfer(Request, False)
      else
        Result := False;
    DriverRequestWrite:
      if Request.Entry.Code = 0 then
        Transfer(Request, True)
      else
        Result := False;
    DriverRequestControl:
      if Request.Entry.Code = DriverControlBlockFlush then
      begin
        if FHasCard then
          FDriver.Complete(Request, ErrorNone, 0)
        else
          FDriver.Complete(Request, ErrorNoDevice, 0);
      end
      else
        Result := False;
  else
    Result := False;
  end;
end;

function TMmcBlockCard.Cancel(RequestId: QWord): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to High(FEventReads) do
    if FEventReads[Index].Entry.RequestId = RequestId then
    begin
      FDriver.Complete(FEventReads[Index], ErrorCanceled, 0);
      Delete(FEventReads, Index, 1);
      Exit(True);
    end;
end;

procedure TMmcBlockCard.Stop;
var
  Index: LongInt;
begin
  if FHasCard then
  begin
    ClaimMmcHost(FHost);
    try
      MmcPowerOff(FHost);
    finally
      ReleaseMmcHost(FHost);
    end;
  end;
  FHasCard := False;
  for Index := 0 to High(FEventReads) do
    FDriver.Complete(FEventReads[Index], ErrorCanceled, 0);
  FEventReads := nil;
end;

end.
