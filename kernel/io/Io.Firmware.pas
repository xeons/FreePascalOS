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
  Firmware files for drivers: patches and microcode a device needs from
  the operating system, kept in /lib/firmware on the system volume
  (laid out like linux-firmware: rtl_nic/rtl8125b-2.fw and so on), the
  firmware service of docs/architecture/driver-framework.md.

  Drivers start before any volume is mounted, so a driver asks for a
  file (RequestDeviceFirmware, or RequestFirmware for one name) and is
  called back with it once the volumes are (Io.Startup calls
  DeliverRequestedFirmware after mounting them); a request made after
  that is answered at once. The callback runs at passive level, as the
  device that asked (Kernel.LedgerOwners), and gets the file's
  contents in kernel memory, which become the driver's: it frees them
  (FreeKernelMemory, or ReleaseFirmware) when done, or nil if there is
  no system volume or no such file - the driver then carries on without
  it.

    - Candidates: a request names up to MaximumFirmwareNames files, best
      first (a newer API version, then older ones); the first that
      exists wins and the callback is told which. Each is looked for in
      /lib/firmware/updates first, then /lib/firmware (Linux's order).
    - FirmwareOptional: a file the driver can do without (a calibration
      override): its absence is not reported as a failure.
    - FirmwareKeepForResume: the service keeps a copy of the bytes, and a
      later request for the same file (on resume, when the volume may
      sit on a device that resumes later) is answered from it.
    - The node: the file chosen, its size, its CRC-32 and how many names
      were tried are the node's properties (firmware.file, .size,
      .crc32, .tried), and the request and its answer are its events.
    - The ledger: the delivered buffer is the asking node's firmware
      entry (Io.ResourceLedger, DeviceLedgerFirmware, with the file's
      name) until it is freed.
}
unit Io.Firmware;

{$mode objfpc}
{$pointermath on}

interface

type
  { Data is nil if the file could not be read. }
  TFirmwareArrived = procedure(Context: Pointer; Data: PByte; Size: QWord);
  { The same for a list of candidates: NameIndex says which one Data
    is (-1 when none was found). }
  TFirmwareChosen = procedure(Context: Pointer; Data: PByte; Size: QWord; NameIndex: LongInt);

const
  { Larger files are refused (firmware files are a few KiB to a few
    hundred). }
  MaximumFirmwareBytes = 4 * 1024 * 1024;
  MaximumFirmwareNames = 8;

  FirmwareOptional = $1;
  FirmwareKeepForResume = $2;

{ Asks for /lib/firmware/Name (Name relative to it, e.g.
  "rtl_nic/rtl8125b-2.fw"). Passive level. Name must stay valid until
  the callback. For the device the caller works for. }
procedure RequestFirmware(Name: PChar; Arrived: TFirmwareArrived; Context: Pointer);
{ Asks for the first of Names[0..NameCount - 1] that exists, for Node
  (a PDeviceNode; nil: the device the caller works for), with
  Firmware* flags. The names must stay valid until the callback. }
procedure RequestDeviceFirmware(Node: Pointer; Names: PPChar; NameCount: LongInt; Flags: LongWord;
  Chosen: TFirmwareChosen; Context: Pointer);
{ The driver is done with a delivered file. }
procedure ReleaseFirmware(Data: PByte);
{ A driver's stop: its requests with Context that are still held (no
  system volume yet) are dropped, never to be answered; how many. A
  request being answered meanwhile is not (the caller waits for its
  callback). Passive level. }
function WithdrawFirmwareRequests(Context: Pointer): LongInt;

{ Once the volumes are mounted, and again whenever the system volume
  is found: if there is a system volume, reads the requests made so far
  and calls back each driver, and from then on requests are answered at
  once; if not (a USB stick that comes late), the requests are held
  until there is one, as Linux's firmware loader waits for its root
  file system instead of failing the driver. }
procedure DeliverRequestedFirmware;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Runtime.Checksums,
  Memory.KernelHeap,
  FileSystem.Types,
  FileSystem.Files,
  Processes.Process,
  Processes.Paths,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.LedgerOwners,
  Io.DeviceNodes,
  Io.DeviceEvents,
  Io.ResourceLedger,
  Io.TextBuffers,
  Io.DriverRecords,
  Debug.Output;

const
  FirmwareDirectory = '/lib/firmware/';
  UpdatesDirectory = '/lib/firmware/updates/';
  MaximumRequests = 32;
  MaximumCachedFiles = 16;
  PathCapacity = 256;

type
  TFirmwareRequest = record
    Names: array[0..MaximumFirmwareNames - 1] of PChar;
    NameCount: LongInt;
    Flags: LongWord;
    Owner: LongWord;
    Arrived: TFirmwareArrived;
    Chosen: TFirmwareChosen;
    Context: Pointer;
  end;

  TCachedFirmware = record
    Name: array[0..PathCapacity - 1] of Char;
    Data: PByte;
    Size: QWord;
  end;

var
  Requests: array[0..MaximumRequests - 1] of TFirmwareRequest;
  RequestCount: Integer;
  { The system volume was there: requests are answered at once. }
  VolumesAreMounted: Boolean;
  SaidHeld: Boolean;
  { Guards the three above (requests come from drivers' threads). }
  Lock: TSpinLock;
  { Kept for resume (FirmwareKeepForResume): the kernel's copies. Its
    own lock: the copies are made outside Lock. }
  Cache: array[0..MaximumCachedFiles - 1] of TCachedFirmware;
  CacheCount: Integer;
  CacheLock: TSpinLock;

procedure Report(Name: PChar; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('firmware');
  DebugWrite(FirmwareDirectory);
  DebugWrite(Name);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ The file at Directory + Name in kernel memory, or nil (Missing: it is
  not there, rather than unreadable). }
function ReadFromDirectory(Directory, Name: PChar; out Size: QWord; out Missing: Boolean): PByte;
var
  RelativePath: array[0..PathCapacity - 1] of Char;
  KernelPath: array[0..ProcessPathCapacity - 1] of Char;
  OpenedFile: POpenFile;
  Information: TNodeInformation;
  BytesRead: QWord;
begin
  Result := nil;
  Size := 0;
  Missing := True;
  CopyText(@RelativePath[0], Directory, PathCapacity);
  CopyText(@RelativePath[TextLength(@RelativePath[0])], Name, PathCapacity - TextLength(@RelativePath[0]));
  SystemVolumePath(@RelativePath[0], @KernelPath[0], ProcessPathCapacity);
  if OpenPath(@KernelPath[0], OpenedFile) <> StatusSuccess then
    Exit;
  Missing := False;
  if (GetFileInformation(OpenedFile, Information) <> StatusSuccess) or (Information.SizeInBytes = 0) or
     (Information.SizeInBytes > MaximumFirmwareBytes) then
  begin
    Report(Name, 'empty or too large, not loaded');
    CloseFile(OpenedFile);
    Exit;
  end;
  Result := PByte(AllocateKernelMemory(Information.SizeInBytes));
  if Result <> nil then
    if (ReadFromFile(OpenedFile, Result, Information.SizeInBytes, BytesRead) <> StatusSuccess) or
       (BytesRead <> Information.SizeInBytes) then
    begin
      FreeKernelMemory(Result);
      Result := nil;
    end;
  CloseFile(OpenedFile);
  if Result = nil then
  begin
    Report(Name, 'could not be read');
    Exit;
  end;
  Size := Information.SizeInBytes;
  DebugBeginMessage;
  DebugWriteTag('firmware');
  DebugWrite('loaded ');
  DebugWrite(Directory);
  DebugWrite(Name);
  DebugWrite(', ');
  DebugWriteDecimal(Size);
  DebugWriteLine(' bytes');
  DebugEndMessage;
end;

{ A copy of the cached file Name, or nil. }
function CopyFromCache(Name: PChar; out Size: QWord): PByte;
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Found: Integer;
begin
  Result := nil;
  Size := 0;
  Found := -1;
  PreviousLevel := AcquireSpinLock(CacheLock);
  for Index := 0 to CacheCount - 1 do
    if TextIsEqual(@Cache[Index].Name[0], Name) then
    begin
      Found := Index;
      Size := Cache[Index].Size;
      Break;
    end;
  ReleaseSpinLock(CacheLock, PreviousLevel);
  if Found < 0 then
    Exit;
  { Cached files are never dropped: the entry stays where it is. }
  Result := PByte(AllocateKernelMemory(Size));
  if Result <> nil then
    CopyMemory(Result, Cache[Found].Data, Size);
end;

procedure KeepInCache(Name: PChar; Data: PByte; Size: QWord);
var
  Copy: PByte;
  PreviousLevel: TPriorityLevel;
  PreviousOwner: LongWord;
  Index: Integer;
  Kept: Boolean;
begin
  PreviousLevel := AcquireSpinLock(CacheLock);
  for Index := 0 to CacheCount - 1 do
    if TextIsEqual(@Cache[Index].Name[0], Name) then
    begin
      ReleaseSpinLock(CacheLock, PreviousLevel);
      Exit;
    end;
  Kept := CacheCount < MaximumCachedFiles;
  ReleaseSpinLock(CacheLock, PreviousLevel);
  if not Kept then
    Exit;
  { The cache is the kernel's, not the device's. }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Copy := PByte(AllocateKernelMemory(Size));
  LeaveLedgerOwner(PreviousOwner);
  if Copy = nil then
    Exit;
  CopyMemory(Copy, Data, Size);
  PreviousLevel := AcquireSpinLock(CacheLock);
  if CacheCount < MaximumCachedFiles then
  begin
    CopyText(@Cache[CacheCount].Name[0], Name, PathCapacity);
    Cache[CacheCount].Data := Copy;
    Cache[CacheCount].Size := Size;
    Inc(CacheCount);
    Copy := nil;
  end;
  ReleaseSpinLock(CacheLock, PreviousLevel);
  if Copy <> nil then
    FreeKernelMemory(Copy);
end;

{ The first candidate there is: the cache's copy, then updates, then
  the directory itself. }
function ReadCandidates(constref Request: TFirmwareRequest; out Size: QWord; out NameIndex: LongInt): PByte;
var
  Missing: Boolean;
  Index: LongInt;
begin
  Result := nil;
  Size := 0;
  for Index := 0 to Request.NameCount - 1 do
  begin
    NameIndex := Index;
    if (Request.Flags and FirmwareKeepForResume) <> 0 then
    begin
      Result := CopyFromCache(Request.Names[NameIndex], Size);
      if Result <> nil then
        Exit;
    end;
    Result := ReadFromDirectory(UpdatesDirectory, Request.Names[NameIndex], Size, Missing);
    if (Result = nil) and Missing then
      Result := ReadFromDirectory(FirmwareDirectory, Request.Names[NameIndex], Size, Missing);
    if Result <> nil then
    begin
      if (Request.Flags and FirmwareKeepForResume) <> 0 then
        KeepInCache(Request.Names[NameIndex], Result, Size);
      Exit;
    end;
    if not Missing then
      Break;
  end;
  NameIndex := -1;
end;

procedure RecordOnNode(Node: PDeviceNode; constref Request: TFirmwareRequest; Data: PByte; Size: QWord;
  NameIndex: LongInt);
var
  Tried: LongInt;
begin
  if Node = nil then
    Exit;
  if NameIndex >= 0 then
    Tried := NameIndex + 1
  else
    Tried := Request.NameCount;
  LockDeviceTree;
  SetNodeIntegerProperty(Node, 'firmware.tried', Tried);
  if Data <> nil then
  begin
    SetNodeTextProperty(Node, 'firmware.file', Request.Names[NameIndex]);
    SetNodeIntegerProperty(Node, 'firmware.size', Int64(Size));
    SetNodeIntegerProperty(Node, 'firmware.crc32', Crc32(Data, PtrUInt(Size)));
  end;
  NoteDeviceTreeChange;
  UnlockDeviceTree;
  if Data <> nil then
    PostDeviceEvent(Node, DeviceEventFirmwareAnswered, nil, Request.Names[NameIndex])
  else
    PostDeviceEvent(Node, DeviceEventFirmwareAnswered, nil, 'no firmware file found');
end;

{ The request and its answer for the hardware report (Io.DriverRecords):
  the names asked for, a line each, then what came of it. }
procedure KeepRequestRecord(Node: PDeviceNode; constref Request: TFirmwareRequest; Data: PByte; Size: QWord;
  NameIndex: LongInt; HadVolume: Boolean);
const
  NewLine: array[0..1] of Char = (#10, #0);
var
  Text: array[0..1023] of Char;
  Index: LongInt;
begin
  Text[0] := #0;
  for Index := 0 to Request.NameCount - 1 do
  begin
    AppendText(@Text[0], SizeOf(Text), Request.Names[Index]);
    AppendText(@Text[0], SizeOf(Text), @NewLine[0]);
  end;
  if Data <> nil then
  begin
    AppendText(@Text[0], SizeOf(Text), 'found: ');
    AppendText(@Text[0], SizeOf(Text), Request.Names[NameIndex]);
    AppendText(@Text[0], SizeOf(Text), ' (');
    AppendDecimalText(@Text[0], SizeOf(Text), Size);
    AppendText(@Text[0], SizeOf(Text), ' bytes)');
  end
  else if not HadVolume then
    AppendText(@Text[0], SizeOf(Text), 'missing: there was no system volume')
  else if (Request.Flags and FirmwareOptional) <> 0 then
    AppendText(@Text[0], SizeOf(Text), 'missing (optional)')
  else
    AppendText(@Text[0], SizeOf(Text), 'missing');
  AppendText(@Text[0], SizeOf(Text), @NewLine[0]);
  AddNodeRecord(DriverRecordFirmwareRequest, Node, nil, -1, @Text[0], LongWord(TextLength(@Text[0])));
end;

procedure Deliver(constref Request: TFirmwareRequest);
var
  Data: PByte;
  Size: QWord;
  NameIndex: LongInt;
  PreviousOwner: LongWord;
  Node: PDeviceNode;
  HadVolume: Boolean;
begin
  PreviousOwner := EnterLedgerOwner(Request.Owner);
  Node := FindDeviceNode(Request.Owner);
  HadVolume := SelectSystemVolume;
  if not HadVolume then
  begin
    Report(Request.Names[0], 'not loaded, there is no system volume');
    Data := nil;
    Size := 0;
    NameIndex := -1;
  end
  else
  begin
    Data := ReadCandidates(Request, Size, NameIndex);
    if Data = nil then
      if (Request.Flags and FirmwareOptional) <> 0 then
        Report(Request.Names[0], 'not there (optional)')
      else
        Report(Request.Names[0], 'not found, going on without it');
  end;
  if Data <> nil then
  begin
    { The buffer counts as the device's firmware, not as its memory. }
    SetKernelMemoryOwner(Data, LedgerOwnerKernel);
    LedgerTakeFor(Request.Owner, DeviceLedgerFirmware, PtrUInt(Data), Size, Request.Names[NameIndex]);
    SetKernelMemoryLedgerKind(Data, DeviceLedgerFirmware);
  end;
  RecordOnNode(Node, Request, Data, Size, NameIndex);
  KeepRequestRecord(Node, Request, Data, Size, NameIndex, HadVolume);
  if Assigned(Request.Chosen) then
    Request.Chosen(Request.Context, Data, Size, NameIndex)
  else
    Request.Arrived(Request.Context, Data, Size);
  LeaveLedgerOwner(PreviousOwner);
end;

procedure Submit(var Request: TFirmwareRequest);
var
  PreviousLevel: TPriorityLevel;
  Answer: (AnswerNow, AnswerHeld, AnswerFull);
  Node: PDeviceNode;
begin
  Node := FindDeviceNode(Request.Owner);
  if Node <> nil then
    PostDeviceEvent(Node, DeviceEventFirmwareRequested, nil, Request.Names[0]);
  PreviousLevel := AcquireSpinLock(Lock);
  if VolumesAreMounted then
    Answer := AnswerNow
  else if RequestCount = MaximumRequests then
    Answer := AnswerFull
  else
  begin
    Requests[RequestCount] := Request;
    Inc(RequestCount);
    Answer := AnswerHeld;
  end;
  ReleaseSpinLock(Lock, PreviousLevel);
  case Answer of
    AnswerNow:
      Deliver(Request);
    AnswerFull:
      begin
        Report(Request.Names[0], 'too many firmware requests, not loaded');
        if Assigned(Request.Chosen) then
          Request.Chosen(Request.Context, nil, 0, -1)
        else
          Request.Arrived(Request.Context, nil, 0);
      end;
  end;
end;

procedure RequestFirmware(Name: PChar; Arrived: TFirmwareArrived; Context: Pointer);
var
  Request: TFirmwareRequest;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request.Names[0] := Name;
  Request.NameCount := 1;
  Request.Owner := CurrentLedgerOwner;
  Request.Arrived := Arrived;
  Request.Context := Context;
  Submit(Request);
end;

procedure RequestDeviceFirmware(Node: Pointer; Names: PPChar; NameCount: LongInt; Flags: LongWord;
  Chosen: TFirmwareChosen; Context: Pointer);
var
  Request: TFirmwareRequest;
  Index: LongInt;
begin
  ZeroMemory(@Request, SizeOf(Request));
  if NameCount > MaximumFirmwareNames then
    NameCount := MaximumFirmwareNames;
  for Index := 0 to NameCount - 1 do
    Request.Names[Index] := Names[Index];
  Request.NameCount := NameCount;
  Request.Flags := Flags;
  if Node <> nil then
    Request.Owner := LongWord(PDeviceNode(Node)^.Id)
  else
    Request.Owner := CurrentLedgerOwner;
  Request.Chosen := Chosen;
  Request.Context := Context;
  if NameCount <= 0 then
  begin
    Chosen(Context, nil, 0, -1);
    Exit;
  end;
  Submit(Request);
end;

procedure ReleaseFirmware(Data: PByte);
begin
  FreeKernelMemory(Data);
end;

function WithdrawFirmwareRequests(Context: Pointer): LongInt;
var
  Index, Kept: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Result := 0;
  PreviousLevel := AcquireSpinLock(Lock);
  Kept := 0;
  for Index := 0 to RequestCount - 1 do
    if Requests[Index].Context = Context then
      Inc(Result)
    else
    begin
      Requests[Kept] := Requests[Index];
      Inc(Kept);
    end;
  RequestCount := Kept;
  ReleaseSpinLock(Lock, PreviousLevel);
end;

procedure DeliverRequestedFirmware;
var
  Held: array[0..MaximumRequests - 1] of TFirmwareRequest;
  HeldCount: Integer;
  Index: Integer;
  PreviousLevel: TPriorityLevel;
  SayHeld: Boolean;
begin
  if not SelectSystemVolume then
  begin
    PreviousLevel := AcquireSpinLock(Lock);
    HeldCount := RequestCount;
    SayHeld := (HeldCount > 0) and not SaidHeld;
    if SayHeld then
      SaidHeld := True;
    ReleaseSpinLock(Lock, PreviousLevel);
    if SayHeld then
    begin
      DebugBeginMessage;
      DebugWriteTag('firmware');
      DebugWriteDecimal(HeldCount);
      DebugWriteLine(' request(s) held until the system volume is there');
      DebugEndMessage;
    end;
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(Lock);
  VolumesAreMounted := True;
  HeldCount := RequestCount;
  for Index := 0 to HeldCount - 1 do
    Held[Index] := Requests[Index];
  RequestCount := 0;
  ReleaseSpinLock(Lock, PreviousLevel);
  for Index := 0 to HeldCount - 1 do
    Deliver(Held[Index]);
end;

end.
