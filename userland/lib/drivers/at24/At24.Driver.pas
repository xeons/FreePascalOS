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
  The at24 package's driver: an I2C EEPROM's contents, read only, as
  Linux's at24 reads them (At24.Chips), published as a read-only memory
  (/dev/nvmemN, the nvmem class): a read at an offset answers the bytes
  there (none past the end), DriverControlNvmemSize the size. Writes
  are the relay's to refuse (the class is read only in user mode for
  now: at24's write path, page writes polled until the chip answers,
  is not taken).

  At the start, as at24_probe: the chip from the client's name or the
  firmware's compatible, the chip's other addresses claimed (a 24c04
  takes two: at24's dummy clients, banks of 256 bytes), a one-byte test read at
  offset 0 (no answer: the device is not there, ErrorNoDevice). It logs
  "at24: 256 byte 24c02 EEPROM, read-only (smbus-i2c-block)".
}
unit At24.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.Objects,
  Driver.I2cBus,
  At24.Chips;

type
  TClockFunction = function: QWord;

  TAt24Driver = class(TDriver)
  private
    FI2c: TI2cDeviceBus;
    FChip: TAt24Chip;
    FAccess: TAt24Access;
    FAdjust: LongWord;
    FReads: QWord;
    FRetries: QWord;
    function RawRead(Offset: LongWord; Count: LongWord; Buffer: PByte): LongInt;
    function ReadChunk(Offset: LongWord; Count: LongWord; Buffer: PByte): LongInt;
  public
    Clock: TClockFunction;
    Quiet: Boolean;
    function Name: string; override;
    function Version: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    { Count bytes at Offset into Buffer (at24_read); an Abi error. }
    function ReadRange(Offset, Count: LongWord; Buffer: PByte): LongInt;
    property Chip: TAt24Chip read FChip;
    property Access: TAt24Access read FAccess;
    property Reads: QWord read FReads;
    property Retries: QWord read FRetries;
  end;

implementation

function DefaultClock: QWord;
begin
  Result := GetTickCount64;
end;

function TAt24Driver.Name: string;
begin
  Result := 'at24';
end;

function TAt24Driver.Version: string;
begin
  Result := '1.0.0';
end;

function TAt24Driver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is TI2cDeviceBus) then
    Exit(ErrorInvalidArgument);
  FI2c := TI2cDeviceBus(DeviceBus);
  if not Assigned(Clock) then
    Clock := @DefaultClock;
end;

function TAt24Driver.StartDevice(out Classes: TClassDeviceList): LongInt;
var
  Description: TAbiGrantI2cDescription;
  ClientName: string;
  Probe: Byte;
  Writable: string;
  Addresses: TI2cAddressList;
  AddressText: string;
begin
  Classes := Default(TClassDeviceList);
  Addresses := nil;
  Result := FI2c.DescribeI2c(Description);
  if Result <> ErrorNone then
    Exit;
  Description.ClientName[High(Description.ClientName)] := #0;
  ClientName := StrPas(@Description.ClientName[0]);
  if not FindAt24Chip(ClientName, FChip) then
  begin
    WriteLn(StdErr, 'at24: no chip data for "', ClientName, '"');
    Exit(ErrorNoDevice);
  end;
  if At24AddressCount(FChip) > 1 then
  begin
    { at24_probe's dummy clients (at24_make_dummy_client): the chip's
      other addresses, claimed for the grant; one another device has
      fails the probe, as i2c_new_dummy_device's -EBUSY does. }
    Result := FI2c.ClaimAddresses(At24AddressCount(FChip), At24BankShift(FChip), Addresses);
    if Result <> ErrorNone then
    begin
      WriteLn(StdErr, 'at24: ', FChip.Name, ' takes ', At24AddressCount(FChip),
        ' addresses; claiming them failed (error ', Result, ')');
      Exit;
    end;
  end;
  FAccess := At24AccessOf(Description.Functionality, (FChip.Flags and At24FlagAddress16) <> 0);
  if FAccess = At24AccessNone then
  begin
    WriteLn(StdErr, 'at24: the controller cannot read this chip (functionality ',
      FunctionalityText(Description.Functionality), ')');
    Exit(ErrorUnsupported);
  end;
  FAdjust := At24OffsetAdjust(FChip);
  { The one-byte test read: no answer, no device. }
  Result := ReadRange(0, 1, @Probe);
  if Result <> ErrorNone then
  begin
    WriteLn(StdErr, 'at24: ', FChip.Name, ' does not answer (error ', Result, ')');
    Exit(ErrorNoDevice);
  end;
  Writable := 'read-only';
  AddressText := '';
  if Length(Addresses) > 1 then
    AddressText := Format(', addresses %.2xh to %.2xh', [Addresses[0], Addresses[High(Addresses)]]);
  if not Quiet then
    WriteLn(StdErr, 'at24: ', FChip.ByteLength, ' byte ', FChip.Name, ' EEPROM, ', Writable, ' (',
      At24AccessName(FAccess), ', first byte ', IntToHex(Probe, 2), AddressText, ')');
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassNvmem;
  Result := ErrorNone;
end;

function TAt24Driver.RawRead(Offset: LongWord; Count: LongWord; Buffer: PByte): LongInt;
var
  Address: TBytes;
  Data: TBytes;
  Limit: LongWord;
  Piece: LongWord;
  Done: LongWord;
  Value: LongInt;
begin
  case FAccess of
    At24AccessI2c:
      begin
        if (FChip.Flags and At24FlagAddress16) <> 0 then
        begin
          SetLength(Address, 2);
          Address[0] := Byte(Offset shr 8);
          Address[1] := Byte(Offset);
        end
        else
        begin
          SetLength(Address, 1);
          Address[0] := Byte(Offset);
        end;
        Result := FI2c.Transfer(Address, Count, Data);
        if (Result = ErrorNone) and (LongWord(Length(Data)) = Count) then
          Move(Data[0], Buffer^, Count)
        else if Result = ErrorNone then
          Result := ErrorIo;
      end;
    At24AccessI2cBlock:
      begin
        { regmap_bulk_read in pieces of max_raw_read. }
        Limit := At24RawReadLimit(FAccess);
        Done := 0;
        Result := ErrorNone;
        while (Done < Count) and (Result = ErrorNone) do
        begin
          Piece := Count - Done;
          if Piece > Limit then
            Piece := Limit;
          Result := FI2c.ReadI2cBlock(Byte(Offset + Done), Piece, Data);
          if (Result = ErrorNone) and (LongWord(Length(Data)) <> Piece) then
            Result := ErrorIo;
          if Result = ErrorNone then
          begin
            Move(Data[0], Buffer[Done], Piece);
            Inc(Done, Piece);
          end;
        end;
      end;
    At24AccessByte:
      begin
        Done := 0;
        Result := ErrorNone;
        while Done < Count do
        begin
          Value := FI2c.ReadByteData(Byte(Offset + Done));
          if Value < 0 then
            Exit(-Value);
          Buffer[Done] := Byte(Value);
          Inc(Done);
        end;
      end;
  else
    Result := ErrorUnsupported;
  end;
end;

function TAt24Driver.ReadChunk(Offset: LongWord; Count: LongWord; Buffer: PByte): LongInt;
var
  GiveUp: QWord;
  Started: QWord;
  Bank: LongWord;
  Within: LongWord;
begin
  { at24_translate_offset: the address of the bank, the offset in it;
    then offset_adj. }
  At24TranslateOffset(FChip, Offset, Bank, Within);
  FI2c.AddressIndex := Bank;
  { at24_regmap_read: retried until the write timeout (a chip busy with
    a write does not answer), the time taken before each try. }
  GiveUp := Clock() + At24WriteTimeoutMilliseconds;
  repeat
    Started := Clock();
    Result := RawRead(Within + FAdjust, Count, Buffer);
    if Result = ErrorNone then
      Exit;
    if Result in [ErrorUnsupported, ErrorAccessDenied, ErrorInvalidArgument, ErrorNoDevice] then
      Exit;
    Inc(FRetries);
    Sleep(1);
  until Started >= GiveUp;
  Result := ErrorTimedOut;
end;

function TAt24Driver.ReadRange(Offset, Count: LongWord; Buffer: PByte): LongInt;
var
  Done: LongWord;
  Chunk: LongWord;
begin
  if Count = 0 then
    Exit(ErrorNone);
  if (Offset >= FChip.ByteLength) or (Count > FChip.ByteLength - Offset) then
    Exit(ErrorInvalidArgument);
  Done := 0;
  while Done < Count do
  begin
    Chunk := At24ChunkLength(FChip, Offset + Done, Count - Done);
    Result := ReadChunk(Offset + Done, Chunk, @Buffer[Done]);
    if Result <> ErrorNone then
      Exit;
    Inc(Done, Chunk);
  end;
  Inc(FReads);
  Result := ErrorNone;
end;

procedure TAt24Driver.StartRequest(const Request: TDriverRequest);
var
  Offset: QWord;
  Count: LongWord;
  Status: LongInt;
begin
  case Request.Entry.Operation of
    DriverRequestRead:
      begin
        Offset := Request.Entry.Offset;
        Count := Request.Entry.BufferLength;
        if (Offset >= FChip.ByteLength) or (Count = 0) or (Request.Data = nil) then
        begin
          { Past the end: nothing more to read. }
          Complete(Request, ErrorNone, 0);
          Exit;
        end;
        if Count > FChip.ByteLength - Offset then
          Count := FChip.ByteLength - LongWord(Offset);
        Status := ReadRange(LongWord(Offset), Count, Request.Data);
        if Status = ErrorNone then
          Complete(Request, ErrorNone, Count)
        else
          Complete(Request, Status, 0);
      end;
    DriverRequestWrite:
      Complete(Request, ErrorReadOnly, 0);
    DriverRequestControl:
      if Request.Entry.Code = DriverControlNvmemSize then
        Complete(Request, ErrorNone, FChip.ByteLength)
      else
        Complete(Request, ErrorUnsupported, 0);
  else
    Complete(Request, ErrorInvalidArgument, 0);
  end;
end;

procedure TAt24Driver.Cancel(RequestId: QWord);
begin
  { Every request is completed as it is started. }
end;

end.
