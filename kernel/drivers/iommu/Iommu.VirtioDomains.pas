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
  The virtio IOMMU (Linux 7.3.7's drivers/iommu/virtio-iommu.c and
  uapi/linux/virtio_iommu.h, read for behaviour; the files are
  GPL-2.0-only, the code here written from them and the virtio
  specification): Io.DmaRemapping's domains as the device's domains,
  beside AMD-Vi and VT-d. The firmware says where it is and which
  endpoints it translates (Firmware.ViotTable: the ACPI VIOT, or the
  device tree's iommu-map); it is started by Iommu.Startup through
  RegisterVirtualIommuStarter, before any driver, when there is no
  IVRS and no DMAR.

  - Features: VERSION_1 and MAP_UNMAP needed; INPUT_RANGE,
    DOMAIN_RANGE, PROBE, MMIO and BYPASS_CONFIG taken (Linux's list).
    page_size_mask may not be 0 and its granule not above 4 KiB.
  - The request queue (0) is polled under a spin lock, one request at
    a time (viommu_send_req_sync); each status is mapped as
    viommu_get_req_errno does and a used length of 0 is S_IOERR.
  - Endpoints are probed once (PROBE, when offered): RESV_MEM
    properties, reserved and MSI, are device addresses never given out
    (viommu_add_resv_mem's checks); an endpoint the probe does not
    know is left out (its DMA is not translated by this IOMMU).
  - Domains: ids from domain_range (the first kept for the bypass
    domain with BYPASS_CONFIG); a translated domain keeps its mappings
    in a page table of its own (Iommu.PageTables, read by nobody but
    this unit: Linux's interval tree), MAP sent after each mapping
    with the table's access, UNMAP at each unmap. The identity domain
    is ATTACH with VIRTIO_IOMMU_ATTACH_F_BYPASS to the bypass domain,
    or without BYPASS_CONFIG a domain mapping the input range one to
    one around the endpoint's reserved regions
    (viommu_domain_map_identity). The blocking domain is one with no
    mappings.
  - The device frees a domain's mappings when its last endpoint
    leaves; the first endpoint attached again gets them sent again,
    one MAP a page (viommu_replay_mappings; a page each so a later
    UNMAP never splits one).
  - Faults: the event queue, filled with buffers at the start and
    read by Io.DmaRemapping's fault thread (the device's interrupts
    are not used, as for the other IOMMUs); a fault's endpoint goes
    back to its requester id for ReportDmaFault, the reason as Linux
    names it (domain, page, unknown).

  Not done: a virtio-mmio IOMMU and platform endpoints (Io.DmaRemapping
  remaps PCI functions only), more than one virtio IOMMU (the first
  PCI one is used), and interrupt remapping (the device has none).
}
unit Iommu.VirtioDomains;

{$mode objfpc}
{$pointermath on}

interface

{ Io.BuiltinDrivers: registers the start with Io.DmaRemapping. }
procedure RegisterVirtioIommuDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Kernel.Arch.Cpu,
  Firmware.Acpi,
  Firmware.DeviceTree,
  DeviceTree.Blob,
  Firmware.ViotTable,
  Io.Pci,
  Io.Dma,
  Io.DmaRemapping,
  Iommu.PageTables,
  Drivers.VirtioPci,
  Debug.Output;

const
  Tag = 'virtio-iommu';
  VirtioIommuDeviceId = $1057;

  FeatureInputRange = 0;
  FeatureDomainRange = 1;
  FeatureMapUnmap = 2;
  FeatureProbe = 4;
  FeatureMmio = 5;
  FeatureBypassConfig = 6;

  RequestAttach = 1;
  RequestMap = 3;
  RequestUnmap = 4;
  RequestProbe = 5;

  StatusOk = 0;
  StatusIoError = 1;
  StatusUnsupported = 2;
  StatusDeviceError = 3;
  StatusInvalid = 4;
  StatusRange = 5;
  StatusNoEntry = 6;
  StatusFault = 7;
  StatusNoMemory = 8;

  AttachBypass = 1;
  MapRead = 1;
  MapWrite = 2;
  MapMmio = 4;

  ProbeTypeNone = 0;
  ProbeTypeReservedMemory = 1;
  ProbeTypeMask = $FFF;
  ProbePropertyHeader = 4;
  ProbeReservedMemoryBytes = 24;
  ReservedMemoryReserved = 0;
  ReservedMemoryMsi = 1;

  FaultReasonDomain = 1;
  FaultReasonMapping = 2;
  FaultRead = 1;
  FaultWrite = 2;
  FaultExecute = 4;
  FaultHasAddress = $100;
  { VIOMMU_FAULT_RESV_MASK: an event whose first word has these bits
    is not a fault. }
  FaultReservedMask = LongWord($FFFFFF00);
  EventBytes = 24;

  { virtio_iommu_config. }
  ConfigPageSizeMask = 0;
  ConfigInputStart = 8;
  ConfigInputEnd = 16;
  ConfigDomainStart = 24;
  ConfigDomainEnd = 28;
  ConfigProbeSize = 32;

  RequestQueueIndex = 0;
  EventQueueIndex = 1;

  AttachRequestBytes = 24;
  MapRequestBytes = 40;
  UnmapRequestBytes = 32;
  ProbeHeadBytes = 72;
  TailBytes = 4;
  MaximumProbeSize = 65536;

  MaximumEndpoints = 256;
  MaximumRegions = 8;
  RequestTimeoutNanoseconds = 1000000000;
  TranslatedLevels = 4;
  TableAddressBits = 48;

type
  TRegion = record
    Start: QWord;
    Last: QWord;
    Subtype: Byte;
  end;

  TEndpointRecord = record
    Segment: Word;
    RequesterId: Word;
    Endpoint: LongWord;
    Probed: Boolean;
    { The probe said the device has no such endpoint. }
    Absent: Boolean;
    Domain: PDmaDomain;
    RegionCount: Integer;
    Regions: array[0..MaximumRegions - 1] of TRegion;
  end;
  PEndpointRecord = ^TEndpointRecord;

  TDomainData = record
    Id: LongWord;
    Endpoints: Integer;
    { The identity domain as a domain mapping all (no BYPASS_CONFIG). }
    MapsIdentity: Boolean;
  end;
  PDomainData = ^TDomainData;

var
  Topology: TViotInformation;
  IommuIndex: Integer = -1;
  Virtio: TVirtioDevice;
  RequestQueue: TVirtqueue;
  EventQueue: TVirtqueue;
  RequestBuffer: TDmaBuffer;
  EventBuffer: TDmaBuffer;
  RequestLock: TSpinLock;
  EventLock: TSpinLock;
  StateLock: TSpinLock;
  Accepted: QWord;
  PageSizeMask: QWord;
  InputStart: QWord;
  InputEnd: QWord;
  FirstDomain: LongWord;
  LastDomain: LongWord;
  NextDomain: QWord;
  IdentityDomainId: LongWord;
  ProbeSize: LongWord;
  MapFlags: LongWord;
  EndpointCount: Integer;
  Endpoints: array[0..MaximumEndpoints - 1] of TEndpointRecord;
  RequestCount: QWord;
  FailedRequests: QWord;

function HasFeature(Bit: Integer): Boolean;
begin
  Result := (Accepted and (QWord(1) shl Bit)) <> 0;
end;

procedure Put32(Buffer: PByte; Offset: LongWord; Value: LongWord);
begin
  PLongWord(Buffer + Offset)^ := Value;
end;

procedure Put64(Buffer: PByte; Offset: LongWord; Value: QWord);
begin
  PQWord(Buffer + Offset)^ := Value;
end;

function StatusText(Status: Byte): PChar;
begin
  case Status of
    StatusIoError: Result := 'IOERR';
    StatusUnsupported: Result := 'UNSUPP';
    StatusDeviceError: Result := 'DEVERR';
    StatusInvalid: Result := 'INVAL';
    StatusRange: Result := 'RANGE';
    StatusNoEntry: Result := 'NOENT';
    StatusFault: Result := 'FAULT';
    StatusNoMemory: Result := 'NOMEM';
  else
    Result := 'unknown status';
  end;
end;

procedure WriteRequestProblem(Kind: PChar; Value: QWord; Status: Byte);
begin
  DebugBeginMessage;
  DebugWriteTag(Tag);
  DebugWrite(Kind);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 1);
  DebugWrite(' failed: ');
  DebugWriteLine(StatusText(Status));
  DebugEndMessage;
end;

{ --- Requests --------------------------------------------------------------- }

{ viommu_send_req_sync: Request (Length bytes, the device writes from
  WriteOffset on) sent and waited for; the device's part copied back
  when it wrote all of it. The tail's status. Any priority level. }
function SendRequest(Request: PByte; Length, WriteOffset: LongWord): Byte;
var
  PreviousLevel: TPriorityLevel;
  Head: Word;
  Used: LongWord;
  Taken: Boolean;
  Deadline: QWord;
begin
  if (Length > RequestBuffer.SizeInBytes) or (WriteOffset = 0) or (WriteOffset >= Length) then
    Exit(StatusInvalid);
  PreviousLevel := AcquireSpinLock(RequestLock);
  CopyMemory(RequestBuffer.Address, Request, WriteOffset);
  ZeroMemory(RequestBuffer.Address + WriteOffset, Length - WriteOffset);
  RequestQueue.Descriptors[0].Address := RequestBuffer.DeviceAddress;
  RequestQueue.Descriptors[0].Length := WriteOffset;
  RequestQueue.Descriptors[0].Flags := VirtqueueDescriptorNext;
  RequestQueue.Descriptors[0].Next := 1;
  RequestQueue.Descriptors[1].Address := RequestBuffer.DeviceAddress + WriteOffset;
  RequestQueue.Descriptors[1].Length := Length - WriteOffset;
  RequestQueue.Descriptors[1].Flags := VirtqueueDescriptorWrite;
  RequestQueue.Descriptors[1].Next := 0;
  PrepareDmaToDevice(Virtio.Dma, RequestBuffer.Address, Length);
  Inc(RequestCount);
  SubmitVirtqueueChain(RequestQueue);
  Deadline := ClockNanoseconds + RequestTimeoutNanoseconds;
  repeat
    Taken := TakeVirtqueueUsedChain(RequestQueue, Head, Used);
    if Taken or (ClockNanoseconds > Deadline) then
      Break;
    CpuRelax;
  until False;
  if not Taken then
    Used := 0;
  FinishDmaFromDevice(Virtio.Dma, RequestBuffer.Address + WriteOffset, Length - WriteOffset);
  { __viommu_sync_req: a used length of 0 is S_IOERR; the device's part
    is copied back only when it wrote all of it. }
  if Used = 0 then
    RequestBuffer.Address[Length - TailBytes] := StatusIoError;
  if Used = Length - WriteOffset then
    CopyMemory(Request + WriteOffset, RequestBuffer.Address + WriteOffset, Length - WriteOffset)
  else
    Request[Length - TailBytes] := RequestBuffer.Address[Length - TailBytes];
  Result := Request[Length - TailBytes];
  if Result <> StatusOk then
    Inc(FailedRequests);
  ReleaseSpinLock(RequestLock, PreviousLevel);
end;

function SendAttach(DomainId, Endpoint, Flags: LongWord): Byte;
var
  Request: array[0..AttachRequestBytes - 1] of Byte;
begin
  ZeroMemory(@Request[0], SizeOf(Request));
  Request[0] := RequestAttach;
  Put32(@Request[0], 4, DomainId);
  Put32(@Request[0], 8, Endpoint);
  Put32(@Request[0], 12, Flags);
  Result := SendRequest(@Request[0], AttachRequestBytes, AttachRequestBytes - TailBytes);
end;

function SendMap(DomainId: LongWord; Start, Last, Physical: QWord; Flags: LongWord): Byte;
var
  Request: array[0..MapRequestBytes - 1] of Byte;
begin
  ZeroMemory(@Request[0], SizeOf(Request));
  Request[0] := RequestMap;
  Put32(@Request[0], 4, DomainId);
  Put64(@Request[0], 8, Start);
  Put64(@Request[0], 16, Last);
  Put64(@Request[0], 24, Physical);
  Put32(@Request[0], 32, Flags);
  Result := SendRequest(@Request[0], MapRequestBytes, MapRequestBytes - TailBytes);
  if Result <> StatusOk then
    WriteRequestProblem('MAP at', Start, Result);
end;

function SendUnmap(DomainId: LongWord; Start, Last: QWord): Byte;
var
  Request: array[0..UnmapRequestBytes - 1] of Byte;
begin
  ZeroMemory(@Request[0], SizeOf(Request));
  Request[0] := RequestUnmap;
  Put32(@Request[0], 4, DomainId);
  Put64(@Request[0], 8, Start);
  Put64(@Request[0], 16, Last);
  Result := SendRequest(@Request[0], UnmapRequestBytes, UnmapRequestBytes - TailBytes);
  if Result <> StatusOk then
    WriteRequestProblem('UNMAP at', Start, Result);
end;

{ --- Endpoints ------------------------------------------------------------- }

procedure WriteEndpointLine(constref Entry: TEndpointRecord; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag(Tag);
  DebugWrite('endpoint ');
  DebugWriteDecimal(Entry.Endpoint);
  DebugWrite(' (');
  DebugWriteHex(Entry.RequesterId shr 8, 2);
  DebugWrite(':');
  DebugWriteHex((Entry.RequesterId shr 3) and $1F, 2);
  DebugWrite('.');
  DebugWriteDecimal(Entry.RequesterId and 7);
  DebugWrite('): ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ viommu_add_resv_mem: one RESV_MEM property; False if it is bad. }
function AddReservedMemory(var Entry: TEndpointRecord; Item: PByte; Length: LongWord): Boolean;
var
  Start: QWord;
  Last: QWord;
  Subtype: Byte;
  Index: Integer;
  Slot: Integer;
begin
  Result := False;
  if Length < ProbeReservedMemoryBytes then
    Exit;
  Subtype := Item[4];
  Start := PQWord(Item + 8)^;
  Last := PQWord(Item + 16)^;
  { end - start + 1 overflowing (a region of all of the space) or end
    below start. }
  if (Last < Start) or (Last - Start = High(QWord)) then
    Exit;
  if (Subtype <> ReservedMemoryReserved) and (Subtype <> ReservedMemoryMsi) then
  begin
    WriteEndpointLine(Entry, 'unknown resv mem subtype (taken as reserved)');
    Subtype := ReservedMemoryReserved;
  end;
  if Entry.RegionCount >= MaximumRegions then
    Exit(True);
  { Kept sorted by start, as Linux keeps its list. }
  Slot := Entry.RegionCount;
  for Index := 0 to Entry.RegionCount - 1 do
    if Entry.Regions[Index].Start > Start then
    begin
      Slot := Index;
      Break;
    end;
  Index := Entry.RegionCount;
  while Index > Slot do
  begin
    Entry.Regions[Index] := Entry.Regions[Index - 1];
    Dec(Index);
  end;
  Entry.Regions[Slot].Start := Start;
  Entry.Regions[Slot].Last := Last;
  Entry.Regions[Slot].Subtype := Subtype;
  Inc(Entry.RegionCount);
  Result := True;
end;

{ viommu_probe_endpoint. }
procedure ProbeEndpoint(var Entry: TEndpointRecord);
var
  Length: LongWord;
  Request: PByte;
  Status: Byte;
  Current: LongWord;
  PropertyType: Word;
  PropertyLength: LongWord;
  Properties: PByte;
begin
  Entry.Probed := True;
  if not HasFeature(FeatureProbe) or (ProbeSize = 0) then
    Exit;
  Length := ProbeHeadBytes + ProbeSize + TailBytes;
  Request := AllocateZeroedKernelMemory(Length);
  if Request = nil then
    Exit;
  Request[0] := RequestProbe;
  Put32(Request, 4, Entry.Endpoint);
  Status := SendRequest(Request, Length, Length - ProbeSize - TailBytes);
  if Status <> StatusOk then
  begin
    if Status = StatusNoEntry then
    begin
      Entry.Absent := True;
      WriteEndpointLine(Entry, 'the IOMMU has no such endpoint (PROBE: NOENT): not translated');
    end
    else
      WriteRequestProblem('PROBE of endpoint', Entry.Endpoint, Status);
    FreeKernelMemory(Request);
    Exit;
  end;
  Properties := Request + ProbeHeadBytes;
  Current := 0;
  while Current + ProbePropertyHeader <= ProbeSize do
  begin
    PropertyType := PWord(Properties + Current)^ and ProbeTypeMask;
    if PropertyType = ProbeTypeNone then
      Break;
    PropertyLength := LongWord(PWord(Properties + Current + 2)^) + ProbePropertyHeader;
    case PropertyType of
      ProbeTypeReservedMemory:
        if (Current + PropertyLength > ProbeSize) or
           not AddReservedMemory(Entry, Properties + Current, PropertyLength) then
          WriteEndpointLine(Entry, 'failed to parse viommu prop 0x1');
    else
      WriteEndpointLine(Entry, 'unknown viommu prop');
    end;
    Inc(Current, PropertyLength);
  end;
  FreeKernelMemory(Request);
end;

{ The record of requester Id (made and probed the first time); nil if
  this IOMMU does not translate it. Passive level. }
function EndpointOf(Segment, RequesterId: Word): PEndpointRecord;
var
  Index: Integer;
  Found: Integer;
  Endpoint: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  Result := nil;
  if not ViotPciEndpoint(Topology, Segment, RequesterId, Found, Endpoint) or (Found <> IommuIndex) then
    Exit;
  PreviousLevel := AcquireSpinLock(StateLock);
  for Index := 0 to EndpointCount - 1 do
    if (Endpoints[Index].Segment = Segment) and (Endpoints[Index].RequesterId = RequesterId) then
    begin
      Result := @Endpoints[Index];
      Break;
    end;
  if (Result = nil) and (EndpointCount < MaximumEndpoints) then
  begin
    Result := @Endpoints[EndpointCount];
    ZeroMemory(Result, SizeOf(TEndpointRecord));
    Result^.Segment := Segment;
    Result^.RequesterId := RequesterId;
    Result^.Endpoint := Endpoint;
    Inc(EndpointCount);
  end;
  ReleaseSpinLock(StateLock, PreviousLevel);
  if (Result <> nil) and not Result^.Probed then
    ProbeEndpoint(Result^);
  if (Result <> nil) and Result^.Absent then
    Result := nil;
end;

{ --- Operations ----------------------------------------------------------- }

function UnitOf(Segment, RequesterId: Word; out UnitIndex: Integer): Boolean;
begin
  UnitIndex := 0;
  Result := EndpointOf(Segment, RequesterId) <> nil;
end;

function AccessFlags(Access: Byte): LongWord;
begin
  Result := 0;
  if (Access and IommuAccessRead) <> 0 then
    Result := Result or MapRead;
  if (Access and IommuAccessWrite) <> 0 then
    Result := Result or MapWrite;
  Result := Result and MapFlags;
end;

function CreateDomain(Domain: PDmaDomain): Boolean;
var
  Data: PDomainData;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  Data := AllocateZeroedKernelMemory(SizeOf(TDomainData));
  if Data = nil then
    Exit;
  if (Domain^.Kind = DmaDomainIdentity) and HasFeature(FeatureBypassConfig) then
    Data^.Id := IdentityDomainId
  else
  begin
    { ida_alloc_range(first_domain, last_domain). }
    PreviousLevel := AcquireSpinLock(StateLock);
    if NextDomain <= LastDomain then
    begin
      Data^.Id := LongWord(NextDomain);
      Inc(NextDomain);
      Result := True;
    end;
    ReleaseSpinLock(StateLock, PreviousLevel);
    if not Result then
    begin
      FreeKernelMemory(Data);
      Exit;
    end;
    Data^.MapsIdentity := Domain^.Kind = DmaDomainIdentity;
  end;
  Domain^.Id := Data^.Id;
  Domain^.VendorData := Data;
  Result := True;
  if Domain^.Kind <> DmaDomainTranslated then
    Exit;
  Result := CreateDomainPageTable(Domain, IommuTableIntelSecondLevel, TranslatedLevels, nil);
  if not Result then
  begin
    Domain^.VendorData := nil;
    FreeKernelMemory(Data);
  end;
end;

procedure DestroyDomain(Domain: PDmaDomain);
begin
  if Domain^.Kind = DmaDomainTranslated then
    DestroyIommuPageTable(Domain^.Table);
  if Domain^.VendorData <> nil then
    FreeKernelMemory(Domain^.VendorData);
  Domain^.VendorData := nil;
end;

{ MAP for what the table has in [From, Limit): one request a run, or a
  page (OnePagePerRequest: a replay). Under the domain's lock. }
procedure SendMappings(Domain: PDmaDomain; From, Limit: QWord; OnePagePerRequest: Boolean);
var
  Start: QWord;
  Physical: QWord;
  Bytes: QWord;
  Access: Byte;
  Most: QWord;
begin
  while From < Limit do
  begin
    if OnePagePerRequest then
      Most := IommuPageSize
    else
      Most := Limit - From;
    if not NextIommuMapping(Domain^.Table, From, Most, Start, Physical, Bytes, Access) or (Start >= Limit) then
      Exit;
    if Start + Bytes > Limit then
      Bytes := Limit - Start;
    SendMap(PDomainData(Domain^.VendorData)^.Id, Start, Start + Bytes - 1, Physical, AccessFlags(Access));
    From := Start + Bytes;
  end;
end;

{ viommu_domain_map_identity: the input range one to one, around
  Entry's reserved regions, granule aligned. }
procedure MapIdentity(Data: PDomainData; constref Entry: TEndpointRecord);
var
  Granule: QWord;
  Iova: QWord;
  Limit: QWord;
  Index: Integer;
  RegionStart: QWord;
  RegionEnd: QWord;
begin
  Granule := PageSizeMask and (not PageSizeMask + 1);
  Iova := (InputStart + Granule - 1) and not (Granule - 1);
  Limit := ((InputEnd + 1) and not (Granule - 1)) - 1;
  for Index := 0 to Entry.RegionCount - 1 do
  begin
    RegionStart := Entry.Regions[Index].Start and not (Granule - 1);
    RegionEnd := ((Entry.Regions[Index].Last + Granule) and not (Granule - 1)) - 1;
    if (RegionEnd < Iova) or (RegionStart > Limit) then
      Continue;
    if RegionStart > Iova then
      SendMap(Data^.Id, Iova, RegionStart - 1, Iova, MapRead or MapWrite);
    if RegionEnd >= Limit then
      Exit;
    Iova := RegionEnd + 1;
  end;
  SendMap(Data^.Id, Iova, Limit, Iova, MapRead or MapWrite);
end;

{ viommu_attach_dev and viommu_attach_identity_domain; the blocking
  domain is one with no mappings. Passive level. }
function Attach(Domain: PDmaDomain; Segment, RequesterId: Word; UnitIndex: Integer): Boolean;
var
  Entry: PEndpointRecord;
  Data: PDomainData;
  Old: PDmaDomain;
  Flags: LongWord;
  Status: Byte;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  Entry := EndpointOf(Segment, RequesterId);
  Data := PDomainData(Domain^.VendorData);
  if (Entry = nil) or (Data = nil) then
    Exit;
  if Entry^.Domain = Domain then
    Exit(True);
  Flags := 0;
  if (Domain^.Kind = DmaDomainIdentity) and not Data^.MapsIdentity then
    Flags := AttachBypass;
  PreviousLevel := AcquireSpinLock(Domain^.Lock);
  Status := SendAttach(Data^.Id, Entry^.Endpoint, Flags);
  if Status = StatusOk then
  begin
    { The first endpoint: the device has none of the domain's mappings
      (it dropped them when the last one left). }
    if Data^.Endpoints = 0 then
    begin
      if Domain^.Kind = DmaDomainTranslated then
        SendMappings(Domain, 0, IommuTableSpan(Domain^.Table), True)
      else if Data^.MapsIdentity then
        MapIdentity(Data, Entry^);
    end;
    Inc(Data^.Endpoints);
  end;
  ReleaseSpinLock(Domain^.Lock, PreviousLevel);
  if Status <> StatusOk then
  begin
    WriteEndpointLine(Entry^, 'ATTACH failed');
    WriteRequestProblem('ATTACH to domain', Data^.Id, Status);
    Exit;
  end;
  Old := Entry^.Domain;
  if (Old <> nil) and (Old^.VendorData <> nil) then
  begin
    PreviousLevel := AcquireSpinLock(Old^.Lock);
    Dec(PDomainData(Old^.VendorData)^.Endpoints);
    ReleaseSpinLock(Old^.Lock, PreviousLevel);
  end;
  Entry^.Domain := Domain;
  Result := True;
end;

{ The device's requests complete before they are answered: nothing is
  left to invalidate (viommu_iotlb_sync only waits for the queue). }
procedure FlushRange(Domain: PDmaDomain; Iova, Bytes: QWord);
begin
end;

{ viommu_map_pages: sent only while an endpoint is attached (the
  replay sends the rest). Under the domain's lock. }
procedure FlushAfterMap(Domain: PDmaDomain; Iova, Bytes: QWord);
begin
  if (Domain^.VendorData = nil) or (PDomainData(Domain^.VendorData)^.Endpoints = 0) then
    Exit;
  SendMappings(Domain, Iova, Iova + Bytes, False);
end;

{ viommu_unmap_pages. Under the domain's lock. }
procedure UnmapRange(Domain: PDmaDomain; Iova, Bytes: QWord);
begin
  if (Domain^.VendorData = nil) or (PDomainData(Domain^.VendorData)^.Endpoints = 0) or (Bytes = 0) then
    Exit;
  SendUnmap(PDomainData(Domain^.VendorData)^.Id, Iova, Iova + Bytes - 1);
end;

{ viommu_get_resv_regions: the probe's regions (reserved and MSI) are
  never device addresses; neither is what lies outside the input
  range. }
procedure AddReservedRegions(Domain: PDmaDomain; Segment, RequesterId: Word);
var
  Entry: PEndpointRecord;
  Index: Integer;
begin
  if InputStart > 0 then
    ReserveDmaRange(Domain, 0, InputStart);
  if InputEnd < High(QWord) then
    ReserveDmaRange(Domain, InputEnd + 1, High(QWord) - InputEnd);
  Entry := EndpointOf(Segment, RequesterId);
  if Entry = nil then
    Exit;
  for Index := 0 to Entry^.RegionCount - 1 do
    ReserveDmaRange(Domain, Entry^.Regions[Index].Start,
      Entry^.Regions[Index].Last - Entry^.Regions[Index].Start + 1);
end;

{ viommu_fault_handler: for the fault thread. }
procedure HandleFault(Event: PByte);
var
  Reason: Byte;
  Flags: LongWord;
  Endpoint: LongWord;
  Address: QWord;
  ReasonText: PChar;
  Segment: Word;
  RequesterId: Word;
begin
  Reason := Event[0];
  Flags := PLongWord(Event + 4)^;
  Endpoint := PLongWord(Event + 8)^;
  Address := PQWord(Event + 16)^;
  case Reason of
    FaultReasonDomain: ReasonText := 'domain fault';
    FaultReasonMapping: ReasonText := 'page fault';
  else
    ReasonText := 'unknown fault';
  end;
  if (Flags and FaultHasAddress) = 0 then
    Address := 0;
  if ViotPciRequester(Topology, IommuIndex, Endpoint, Segment, RequesterId) then
  begin
    ReportDmaFault(Segment, RequesterId, Address, (Flags and FaultWrite) <> 0, Reason, ReasonText);
    Exit;
  end;
  { An endpoint no PCI function has: Linux's line. }
  DebugBeginMessage;
  DebugWriteTag(Tag);
  DebugWrite(ReasonText);
  DebugWrite(' from EP ');
  DebugWriteDecimal(Endpoint);
  if (Flags and FaultHasAddress) <> 0 then
  begin
    DebugWrite(' at 0x');
    DebugWriteHex(Address, 1);
    DebugWrite(' [');
    if (Flags and FaultRead) <> 0 then
      DebugWrite('R');
    if (Flags and FaultWrite) <> 0 then
      DebugWrite('W');
    if (Flags and FaultExecute) <> 0 then
      DebugWrite('X');
    DebugWrite(']');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ viommu_event_handler, polled: each used buffer read and offered
  again. }
procedure PollFaults;
var
  PreviousLevel: TPriorityLevel;
  Head: Word;
  Length: LongWord;
  Event: array[0..EventBytes - 1] of Byte;
  Any: Boolean;
  Bad: Boolean;
begin
  Any := False;
  repeat
    PreviousLevel := AcquireSpinLock(EventLock);
    if not TakeVirtqueueUsedChain(EventQueue, Head, Length) then
    begin
      if Any then
        NotifyVirtqueue(EventQueue);
      ReleaseSpinLock(EventLock, PreviousLevel);
      Break;
    end;
    FinishDmaFromDevice(Virtio.Dma, EventBuffer.Address + QWord(Head) * EventBytes, EventBytes);
    CopyMemory(@Event[0], EventBuffer.Address + QWord(Head) * EventBytes, EventBytes);
    PrepareDmaFromDevice(Virtio.Dma, EventBuffer.Address + QWord(Head) * EventBytes, EventBytes);
    OfferVirtqueueChain(EventQueue, Head);
    Any := True;
    ReleaseSpinLock(EventLock, PreviousLevel);
    Bad := Length > EventBytes;
    if Bad then
    begin
      DebugBeginMessage;
      DebugWriteTag(Tag);
      DebugWrite('invalid event buffer (len ');
      DebugWriteDecimal(Length);
      DebugWrite(' != ');
      DebugWriteDecimal(EventBytes);
      DebugWriteLine(')');
      DebugEndMessage;
    end
    else if (PLongWord(@Event[0])^ and FaultReservedMask) = 0 then
      HandleFault(@Event[0]);
  until False;
end;

{ --- Start --------------------------------------------------------------- }

procedure WriteStartProblem(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag(Tag);
  DebugWrite(Text);
  DebugWriteLine(': DMA is not remapped');
  DebugEndMessage;
end;

function ReadTopology: Boolean;
var
  Table: PAcpiTableHeader;
  Index: Integer;
  Source: PChar;
begin
  Result := False;
  Table := FindAcpiTable('VIOT', 0);
  if Table <> nil then
  begin
    Source := 'VIOT';
    Result := ParseViot(PByte(Table), Table^.Length, Topology);
  end
  else if DeviceTreeIsAvailable then
  begin
    Source := 'device tree';
    Result := ReadDeviceTreeViot(SystemDeviceTree^, Topology);
  end;
  if not Result then
    Exit;
  for Index := 0 to Topology.ProblemCount - 1 do
  begin
    DebugBeginMessage;
    DebugWriteTag(Tag);
    DebugWrite(Source);
    DebugWrite(': ');
    DebugWriteLine(Topology.Problems[Index]);
    DebugEndMessage;
  end;
end;

function FindIommuFunction: PPciDevice;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to Topology.IommuCount - 1 do
  begin
    if Topology.Iommus[Index].Kind <> ViotIommuPci then
    begin
      WriteStartProblem('a virtio-mmio IOMMU is not driven');
      Continue;
    end;
    if Result <> nil then
    begin
      WriteStartProblem('a second virtio IOMMU is not used');
      Continue;
    end;
    Result := FindPciFunction(Topology.Iommus[Index].Segment, Topology.Iommus[Index].Bdf shr 8,
      (Topology.Iommus[Index].Bdf shr 3) and $1F, Topology.Iommus[Index].Bdf and 7);
    if Result = nil then
      WriteStartProblem('could not find PCI IOMMU')
    else
      IommuIndex := Index;
  end;
end;

function Log2Ceiling(Value: QWord): Integer;
begin
  Result := 0;
  while (Result < 64) and ((QWord(1) shl Result) < Value) and (Result < 63) do
    Inc(Result);
  if (Result = 63) and ((QWord(1) shl 63) < Value) then
    Result := 64;
end;

function StartDevice: Boolean;
var
  Pci: PPciDevice;
  Wanted: QWord;
  Index: Integer;
  Config: PByte;
  Granule: QWord;
begin
  Result := False;
  Pci := FindIommuFunction;
  if Pci = nil then
    Exit;
  if (Pci^.VendorId <> $1AF4) or (Pci^.DeviceId <> VirtioIommuDeviceId) then
  begin
    WriteStartProblem('the VIOT''s IOMMU is not a virtio-iommu device');
    Exit;
  end;
  if not OpenVirtioDevice(Pci, Virtio) then
  begin
    WriteStartProblem('the device did not open');
    Exit;
  end;
  Wanted := (QWord(1) shl FeatureMapUnmap) or (QWord(1) shl FeatureInputRange) or
    (QWord(1) shl FeatureDomainRange) or (QWord(1) shl FeatureProbe) or (QWord(1) shl FeatureMmio) or
    (QWord(1) shl FeatureBypassConfig);
  if not NegotiateVirtioFeatures(Virtio, Wanted, Accepted) or not HasFeature(FeatureMapUnmap) then
  begin
    WriteStartProblem('no VERSION_1 or MAP_UNMAP');
    FailVirtioDevice(Virtio);
    CloseVirtioDevice(Virtio);
    Exit;
  end;
  if not SetUpVirtqueue(Virtio, RequestQueueIndex, RequestQueue) or
     not SetUpVirtqueue(Virtio, EventQueueIndex, EventQueue) then
  begin
    WriteStartProblem('its queues could not be set up');
    FailVirtioDevice(Virtio);
    CloseVirtioDevice(Virtio);
    Exit;
  end;
  Config := Virtio.DeviceConfiguration;
  PageSizeMask := PQWord(Config + ConfigPageSizeMask)^;
  InputStart := 0;
  InputEnd := High(QWord);
  FirstDomain := 0;
  LastDomain := High(LongWord);
  ProbeSize := 0;
  if HasFeature(FeatureInputRange) then
  begin
    InputStart := PQWord(Config + ConfigInputStart)^;
    InputEnd := PQWord(Config + ConfigInputEnd)^;
  end;
  if HasFeature(FeatureDomainRange) then
  begin
    FirstDomain := PLongWord(Config + ConfigDomainStart)^;
    LastDomain := PLongWord(Config + ConfigDomainEnd)^;
  end;
  if HasFeature(FeatureProbe) then
    ProbeSize := PLongWord(Config + ConfigProbeSize)^;
  Granule := PageSizeMask and (not PageSizeMask + 1);
  if (PageSizeMask = 0) or (Granule > IommuPageSize) or (InputEnd <= InputStart) then
  begin
    if PageSizeMask = 0 then
      WriteStartProblem('page_size_mask is 0')
    else if Granule > IommuPageSize then
      WriteStartProblem('granule larger than system page size 0x1000')
    else
      WriteStartProblem('an empty input range');
    FailVirtioDevice(Virtio);
    FreeVirtqueue(RequestQueue);
    FreeVirtqueue(EventQueue);
    CloseVirtioDevice(Virtio);
    Exit;
  end;
  if ProbeSize > MaximumProbeSize then
  begin
    WriteStartProblem('probe_size above 64 KiB is not taken: endpoints are not probed');
    ProbeSize := 0;
  end;
  MapFlags := MapRead or MapWrite;
  if HasFeature(FeatureMmio) then
    MapFlags := MapFlags or MapMmio;
  if HasFeature(FeatureBypassConfig) then
  begin
    IdentityDomainId := FirstDomain;
    Inc(FirstDomain);
  end;
  NextDomain := FirstDomain;
  if not AllocateDmaBuffer(Virtio.Dma, ProbeHeadBytes + ProbeSize + TailBytes + MapRequestBytes, DmaShared,
       RequestBuffer) or
     not AllocateDmaBuffer(Virtio.Dma, QWord(EventQueue.Size) * EventBytes, DmaShared, EventBuffer) then
  begin
    WriteStartProblem('no memory for its buffers');
    FailVirtioDevice(Virtio);
    CloseVirtioDevice(Virtio);
    Exit;
  end;
  { virtio_device_ready, then the event queue filled
    (viommu_fill_evtq): every descriptor a buffer of one event. }
  StartVirtioDevice(Virtio);
  for Index := 0 to EventQueue.Size - 1 do
  begin
    EventQueue.Descriptors[Index].Address := EventBuffer.DeviceAddress + QWord(Index) * EventBytes;
    EventQueue.Descriptors[Index].Length := EventBytes;
    EventQueue.Descriptors[Index].Flags := VirtqueueDescriptorWrite;
    EventQueue.Descriptors[Index].Next := 0;
    OfferVirtqueueChain(EventQueue, Word(Index));
  end;
  PrepareDmaFromDevice(Virtio.Dma, EventBuffer.Address, QWord(EventQueue.Size) * EventBytes);
  NotifyVirtqueue(EventQueue);
  DebugBeginMessage;
  DebugWriteTag(Tag);
  DebugWrite('input address: ');
  DebugWriteDecimal(Log2Ceiling(InputEnd));
  DebugWrite(' bits, page mask: 0x');
  DebugWriteHex(PageSizeMask, 1);
  DebugWrite(', domains ');
  DebugWriteDecimal(FirstDomain);
  DebugWrite('-');
  DebugWriteDecimal(LastDomain);
  if HasFeature(FeatureBypassConfig) then
    DebugWrite(', bypass domain ');
  if HasFeature(FeatureBypassConfig) then
    DebugWriteDecimal(IdentityDomainId);
  DebugWrite(', probe size ');
  DebugWriteDecimal(ProbeSize);
  DebugWriteLine('');
  DebugEndMessage;
  Result := True;
end;

function StartVirtioIommu(Mode: TDmaRemappingMode): Boolean;
var
  Operations: TDmaRemapOperations;
  Bits: Integer;
begin
  Result := False;
  InitializeSpinLock(RequestLock);
  InitializeSpinLock(EventLock);
  InitializeSpinLock(StateLock);
  if not ReadTopology or not StartDevice then
    Exit;
  Bits := Log2Ceiling(InputEnd);
  if Bits > TableAddressBits then
    Bits := TableAddressBits;
  ZeroMemory(@Operations, SizeOf(Operations));
  Operations.Name := 'virtio-iommu';
  Operations.AddressBits := Bits;
  Operations.UnitOf := @UnitOf;
  Operations.CreateDomain := @CreateDomain;
  Operations.DestroyDomain := @DestroyDomain;
  Operations.Attach := @Attach;
  Operations.FlushRange := @FlushRange;
  Operations.FlushAfterMap := @FlushAfterMap;
  Operations.UnmapRange := @UnmapRange;
  Operations.AddReservedRegions := @AddReservedRegions;
  Operations.PollFaults := @PollFaults;
  Operations.RemapsInterrupts := False;
  Result := StartDmaRemapping(Operations, Mode);
end;

procedure RegisterVirtioIommuDriver;
begin
  RegisterVirtualIommuStarter(@StartVirtioIommu);
end;

end.
