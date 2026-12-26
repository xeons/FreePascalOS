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
  xHCI bulk streams, the arithmetic and the fields (Linux 7.3.7's
  xhci.c xhci_alloc_streams and its helpers, xhci-mem.c
  xhci_alloc_stream_info and xhci_setup_streams_ep_input_ctx, the
  xhci.h and xhci-caps.h macros, xhci-pci.c's XHCI_BROKEN_STREAMS
  quirks), kept apart from the hardware so the host test
  (tools/UsbDescriptorTest) can check them:

  - the controller's primary stream array size (GET_MAX_PSA_SIZE:
    2^(MaxPSASize + 1)) and whether it can do streams (can_do_streams:
    no XHCI_BROKEN_STREAMS quirk and at least 4 stream contexts);
  - an endpoint's streams from its SuperSpeed companion
    (usb_ss_max_streams: 2^MaxStreams, 0 without);
  - how many streams a driver gets for its endpoints
    (xhci_calculate_streams_and_bitmask, xhci_calculate_streams_entries:
    the request plus stream 0, cut to each endpoint's and to the
    array's size, the array a power of two);
  - the endpoint context's MaxPStreams (fls(entries) - 2) and LSA, a
    stream context's ring pointer with SCT_PRI_TR, the doorbell value
    (DB_VALUE) and Set TR Dequeue Pointer's fields for a stream.
}
unit Drivers.XhciStreams;

{$mode objfpc}

interface

const
  { SCT_PRI_TR: a primary transfer ring. }
  StreamContextPrimaryRing = 1;
  { Linux's MAX_CMNDS for uas: the most stream IDs a driver asks. }
  MaximumStreamsPerEndpoint = 256;

type
  { What xhci_alloc_streams worked out. }
  TStreamAllocation = record
    { Streams including stream 0 (num_streams). }
    Streams: LongWord;
    { The stream context array's entries (num_stream_ctxs). }
    Contexts: LongWord;
  end;

{ GET_MAX_PSA_SIZE of HCCPARAMS1. }
function XhciPrimaryStreamArraySize(CapabilityParameters1: LongWord): LongWord;
{ XHCI_BROKEN_STREAMS by xhci-pci.c's quirks. }
function XhciStreamsBroken(Vendor, Device: Word): Boolean;
{ can_do_streams. }
function XhciCanDoStreams(CapabilityParameters1: LongWord; Broken: Boolean): Boolean;
{ usb_ss_max_streams: the companion's bmAttributes bits 0-4 (bulk). }
function UsbSuperSpeedMaximumStreams(CompanionAttributes: Byte): LongWord;
{ Wanted stream IDs for endpoints whose companions allow EndpointStreams
  each (Count of them), on a controller of CapabilityParameters1.
  False when Linux's xhci_alloc_streams fails (no streams on the
  controller, an endpoint without streams, no more than one stream);
  otherwise Usable is num_streams - 1, what the driver gets. }
function XhciCalculateStreams(CapabilityParameters1: LongWord; Broken: Boolean; Wanted: LongWord;
  const EndpointStreams: array of LongWord; Count: Integer; out Allocation: TStreamAllocation;
  out Usable: LongWord): Boolean;
{ MaxPStreams for a stream context array of Contexts entries. }
function XhciMaximumPrimaryStreamsField(Contexts: LongWord): LongWord;
{ An endpoint context's dword 0 with MaxPStreams and LSA set (or
  cleared when Contexts is 0). }
function XhciStreamEndpointInfo(Info: LongWord; Contexts: LongWord): LongWord;
{ A stream context entry: the ring's dequeue pointer, SCT_PRI_TR and
  its cycle state. }
function XhciStreamContextEntry(RingAddress: QWord; Cycle: LongWord): QWord;
{ DB_VALUE: the endpoint's context index and the stream. }
function XhciDoorbellValue(ContextIndex, StreamId: LongWord): LongWord;
{ Set TR Dequeue Pointer's parameter (the pointer with its cycle bit,
  and SCT_PRI_TR for a stream) and status (the stream ID). }
function XhciSetDequeueParameter(PointerWithCycle: QWord; StreamId: LongWord): QWord;
function XhciSetDequeueStatus(StreamId: LongWord): LongWord;

implementation

const
  HccMaximumPsaShift = 12;
  EndpointMaximumPStreamsMask = LongWord($1F) shl 10;
  EndpointHasLinearArray = LongWord(1) shl 15;

  VendorFrescoLogic = $1B73;
  DeviceFrescoLogicPdk = $1000;
  DeviceFrescoLogicFl1009 = $1009;
  VendorEtron = $1B6F;
  DeviceEtronEj168 = $7023;
  DeviceEtronEj188 = $7052;
  VendorVia = $1106;
  DeviceVia3432 = $3432;
  VendorAsmedia = $1B21;
  DeviceAsmedia1042 = $1042;

function XhciPrimaryStreamArraySize(CapabilityParameters1: LongWord): LongWord;
begin
  Result := LongWord(1) shl (((CapabilityParameters1 shr HccMaximumPsaShift) and $F) + 1);
end;

function XhciStreamsBroken(Vendor, Device: Word): Boolean;
begin
  Result := ((Vendor = VendorFrescoLogic) and ((Device = DeviceFrescoLogicPdk) or
      (Device = DeviceFrescoLogicFl1009))) or
    ((Vendor = VendorEtron) and ((Device = DeviceEtronEj168) or (Device = DeviceEtronEj188))) or
    ((Vendor = VendorVia) and (Device = DeviceVia3432)) or
    ((Vendor = VendorAsmedia) and (Device = DeviceAsmedia1042));
end;

function XhciCanDoStreams(CapabilityParameters1: LongWord; Broken: Boolean): Boolean;
begin
  Result := not Broken and (XhciPrimaryStreamArraySize(CapabilityParameters1) >= 4);
end;

function UsbSuperSpeedMaximumStreams(CompanionAttributes: Byte): LongWord;
var
  Exponent: LongWord;
begin
  Exponent := CompanionAttributes and $1F;
  if Exponent = 0 then
    Exit(0);
  { A bulk companion's bmAttributes above 16 is set to 16 as it is
    parsed (config.c's usb_parse_ss_endpoint_companion). }
  if Exponent > 16 then
    Exponent := 16;
  Result := LongWord(1) shl Exponent;
end;

{ roundup_pow_of_two. }
function RoundUpPowerOfTwo(Value: LongWord): LongWord;
begin
  Result := 1;
  while Result < Value do
    Result := Result shl 1;
end;

function XhciCalculateStreams(CapabilityParameters1: LongWord; Broken: Boolean; Wanted: LongWord;
  const EndpointStreams: array of LongWord; Count: Integer; out Allocation: TStreamAllocation;
  out Usable: LongWord): Boolean;
var
  Index: Integer;
  Largest: LongWord;
begin
  Allocation.Streams := 0;
  Allocation.Contexts := 0;
  Usable := 0;
  Result := False;
  { Stream 0 is the controller's. }
  Allocation.Streams := Wanted + 1;
  if Broken or (XhciPrimaryStreamArraySize(CapabilityParameters1) < 4) or (Count <= 0) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    { xhci_check_streams_endpoint: a companion without streams. }
    if EndpointStreams[Index] = 0 then
      Exit;
    if EndpointStreams[Index] < Allocation.Streams - 1 then
      Allocation.Streams := EndpointStreams[Index] + 1;
  end;
  if Allocation.Streams <= 1 then
    Exit;
  Allocation.Contexts := RoundUpPowerOfTwo(Allocation.Streams);
  Largest := XhciPrimaryStreamArraySize(CapabilityParameters1);
  if Allocation.Contexts > Largest then
  begin
    Allocation.Contexts := Largest;
    Allocation.Streams := Largest;
  end;
  Usable := Allocation.Streams - 1;
  Result := True;
end;

{ fls: the position of the highest set bit, from 1. }
function HighestBit(Value: LongWord): LongWord;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result);
    Value := Value shr 1;
  end;
end;

function XhciMaximumPrimaryStreamsField(Contexts: LongWord): LongWord;
begin
  if Contexts < 2 then
    Exit(0);
  Result := HighestBit(Contexts) - 2;
end;

function XhciStreamEndpointInfo(Info: LongWord; Contexts: LongWord): LongWord;
begin
  Result := Info and not (EndpointMaximumPStreamsMask or EndpointHasLinearArray);
  if Contexts = 0 then
    Exit;
  Result := Result or ((XhciMaximumPrimaryStreamsField(Contexts) shl 10) and EndpointMaximumPStreamsMask) or
    EndpointHasLinearArray;
end;

function XhciStreamContextEntry(RingAddress: QWord; Cycle: LongWord): QWord;
begin
  Result := (RingAddress and not QWord($F)) or (QWord(StreamContextPrimaryRing and 7) shl 1) or (Cycle and 1);
end;

function XhciDoorbellValue(ContextIndex, StreamId: LongWord): LongWord;
begin
  Result := (ContextIndex and $FF) or ((StreamId and $FFFF) shl 16);
end;

function XhciSetDequeueParameter(PointerWithCycle: QWord; StreamId: LongWord): QWord;
begin
  Result := PointerWithCycle;
  if StreamId <> 0 then
    Result := Result or (QWord(StreamContextPrimaryRing and 7) shl 1);
end;

function XhciSetDequeueStatus(StreamId: LongWord): LongWord;
begin
  Result := (StreamId and $FFFF) shl 16;
end;

end.
