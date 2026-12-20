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
  USB4 router operations (USB4 specification 8.3.1): things a router
  does on request, through its router configuration space.

  The connection manager writes the metadata (ROUTER_CS_25) and any
  data (ROUTER_CS_9 to 24), then the opcode with the valid bit
  (ROUTER_CS_26); the router clears the valid bit when it is done and
  leaves a status (bits 29:24, 0 success) or "not supported" (bit 30),
  and its answer in the metadata and data registers.

  - DROM read (24h): metadata = byte address (14:2) and DWORD count
    (19:15, at most 16); the DWORDs come back in the data registers.
  - Buffer allocation request (33h): the router's buffer allocation
    parameters (index 15:0, value 31:16), metadata bits 7:0 the count.
  - Query and allocate DP resource (10h, 11h), deallocate (12h):
    metadata = the DP IN adapter number; status 0 means available or
    allocated. Routers without them have every DP IN available.

  Plain Pascal over Usb4.Access, host tested (make usb4-test).
}
unit Usb4.RouterOperations;

{$mode objfpc}
{$pointermath on}

interface

uses
  Usb4.Routes,
  Usb4.Access,
  Usb4.Topology;

const
  RouterOperationTimeoutMs = 500;

{ Runs router operation Opcode. Metadata is written before and read back
  after; Input (InputCount DWORDs) is written to the data registers
  first, Output (OutputCount) read from them after. Status is the
  router's (0 success). Usb4NotSupported when the router says so. }
function RunRouterOperation(constref Access: TUsb4Access; Route: TUsb4Route; Opcode: Word;
  var Metadata: LongWord; Input: PLongWord; InputCount: Integer; Output: PLongWord; OutputCount: Integer;
  out Status: Byte): TUsb4Result;
{ ByteCount bytes of the DROM from byte Address (DWORD aligned) into
  Buffer. }
function ReadDromBytes(constref Access: TUsb4Access; Route: TUsb4Route; Address: LongWord; Buffer: PByte;
  ByteCount: Integer): TUsb4Result;
{ The buffer allocation parameters into Router (CreditAllocation set
  when the router gave them). }
function ReadBufferAllocation(constref Access: TUsb4Access; var Router: TUsb4Router): TUsb4Result;
{ Whether DP IN adapter Adapter of the host router may be used (query),
  and taking it (allocate) or giving it back (deallocate). Routers
  without the operations count as having every DP IN available. }
function QueryDpResource(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): Boolean;
function AllocateDpResource(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): TUsb4Result;
function DeallocateDpResource(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): TUsb4Result;

implementation

uses
  Runtime.Memory,
  Usb4.ControlPackets,
  Usb4.Registers;

function RunRouterOperation(constref Access: TUsb4Access; Route: TUsb4Route; Opcode: Word;
  var Metadata: LongWord; Input: PLongWord; InputCount: Integer; Output: PLongWord; OutputCount: Integer;
  out Status: Byte): TUsb4Result;
var
  Value: LongWord;
begin
  Status := 0;
  if (InputCount > RouterOperationDataDwords) or (OutputCount > RouterOperationDataDwords) then
    Exit(Usb4BadData);
  Result := WriteDword(Access, Route, 0, Usb4SpaceRouter, RouterCs25, Metadata);
  if Result <> Usb4Success then
    Exit;
  if InputCount > 0 then
  begin
    Result := WriteDwords(Access, Route, 0, Usb4SpaceRouter, RouterCs9, InputCount, Input);
    if Result <> Usb4Success then
      Exit;
  end;
  Result := WriteDword(Access, Route, 0, Usb4SpaceRouter, RouterCs26, LongWord(Opcode) or RouterCs26Valid);
  if Result <> Usb4Success then
    Exit;
  Result := WaitForBits(Access, Route, 0, Usb4SpaceRouter, RouterCs26, RouterCs26Valid, 0,
    RouterOperationTimeoutMs, 1);
  if Result <> Usb4Success then
    Exit;
  Result := ReadDword(Access, Route, 0, Usb4SpaceRouter, RouterCs26, Value);
  if Result <> Usb4Success then
    Exit;
  if (Value and RouterCs26NotSupported) <> 0 then
    Exit(Usb4NotSupported);
  Status := (Value shr RouterCs26StatusShift) and RouterCs26StatusMask;
  Result := ReadDword(Access, Route, 0, Usb4SpaceRouter, RouterCs25, Metadata);
  if Result <> Usb4Success then
    Exit;
  if OutputCount > 0 then
    Result := ReadDwords(Access, Route, 0, Usb4SpaceRouter, RouterCs9, OutputCount, Output);
end;

function ReadDromBytes(constref Access: TUsb4Access; Route: TUsb4Route; Address: LongWord; Buffer: PByte;
  ByteCount: Integer): TUsb4Result;
var
  Block: array[0..RouterOperationDataDwords - 1] of LongWord;
  Metadata: LongWord;
  Status: Byte;
  Dwords: Integer;
  Done: Integer;
  Part: Integer;
  Index: Integer;
  Tries: Integer;
begin
  Result := Usb4Success;
  if (Address and 3) <> 0 then
    Exit(Usb4BadData);
  Done := 0;
  while Done < ByteCount do
  begin
    Part := ByteCount - Done;
    if Part > RouterOperationDataDwords * 4 then
      Part := RouterOperationDataDwords * 4;
    Dwords := (Part + 3) div 4;
    { The DROM read may fail once in a while (Linux tries three times). }
    Tries := 0;
    repeat
      Metadata := ((LongWord(Dwords) shl DromReadSizeShift) and DromReadSizeMask) or
        ((Address + LongWord(Done)) and DromReadAddressMask);
      Result := RunRouterOperation(Access, Route, RouterOperationDromRead, Metadata, nil, 0,
        @Block[0], Dwords, Status);
      if (Result = Usb4Success) and (Status <> 0) then
        Result := Usb4RouterError;
      Inc(Tries);
    until (Result = Usb4Success) or (Result = Usb4NotSupported) or (Tries >= 3);
    if Result <> Usb4Success then
      Exit;
    for Index := 0 to Part - 1 do
      Buffer[Done + Index] := Byte(Block[Index div 4] shr ((Index mod 4) * 8));
    Inc(Done, Part);
  end;
end;

function ReadBufferAllocation(constref Access: TUsb4Access; var Router: TUsb4Router): TUsb4Result;
var
  Data: array[0..RouterOperationDataDwords - 1] of LongWord;
  Metadata: LongWord;
  Status: Byte;
  Count: Integer;
  Index: Integer;
  Value: Word;
begin
  Router.CreditAllocation := False;
  ZeroMemory(@Data, SizeOf(Data));
  Metadata := 0;
  Result := RunRouterOperation(Access, Router.Route, RouterOperationBufferAllocation, Metadata, nil, 0,
    @Data[0], RouterOperationDataDwords, Status);
  if Result <> Usb4Success then
    Exit;
  if Status <> 0 then
    Exit(Usb4RouterError);
  Count := Metadata and $FF;
  if Count > RouterOperationDataDwords then
    Exit(Usb4BadData);
  for Index := 0 to Count - 1 do
  begin
    Value := Data[Index] shr 16;
    case Data[Index] and $FFFF of
      BufferAllocationMaximumUsb3: Router.MaxUsb3Credits := Value;
      BufferAllocationMinimumDpAux: Router.MinDpAuxCredits := Value;
      BufferAllocationMinimumDpMain: Router.MinDpMainCredits := Value;
      BufferAllocationMaximumPcie: Router.MaxPcieCredits := Value;
      BufferAllocationMaximumHostInterface: Router.MaxDmaCredits := Value;
    end;
  end;
  Router.CreditAllocation := Count > 0;
end;

function DpResourceOperation(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte; Opcode: Word;
  out Status: Byte): TUsb4Result;
var
  Metadata: LongWord;
begin
  Metadata := Adapter;
  Result := RunRouterOperation(Access, Route, Opcode, Metadata, nil, 0, nil, 0, Status);
end;

function QueryDpResource(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): Boolean;
var
  Status: Byte;
  Outcome: TUsb4Result;
begin
  Outcome := DpResourceOperation(Access, Route, Adapter, RouterOperationQueryDpResource, Status);
  if Outcome = Usb4NotSupported then
    Exit(True);
  Result := (Outcome = Usb4Success) and (Status = 0);
end;

function AllocateDpResource(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): TUsb4Result;
var
  Status: Byte;
begin
  Result := DpResourceOperation(Access, Route, Adapter, RouterOperationAllocateDpResource, Status);
  if Result = Usb4NotSupported then
    Exit(Usb4Success);
  if (Result = Usb4Success) and (Status <> 0) then
    Result := Usb4Busy;
end;

function DeallocateDpResource(constref Access: TUsb4Access; Route: TUsb4Route; Adapter: Byte): TUsb4Result;
var
  Status: Byte;
begin
  Result := DpResourceOperation(Access, Route, Adapter, RouterOperationDeallocateDpResource, Status);
  if Result = Usb4NotSupported then
    Result := Usb4Success;
end;

end.
