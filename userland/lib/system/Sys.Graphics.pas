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
  Graphics devices for Pascal programs (docs/Graphics.md): opening a
  card (/dev/dri/cardN) or a render node (/dev/dri/renderD128...), its
  ioctls with Linux's numbers and records (Abi.Graphics), and what is
  not modesetting: the version, capabilities, the node, dumb buffers
  mapped into the program, buffers shared as handles (PRIME) and sync
  objects. Modesetting is Sys.Kms. C programs use libdrm instead.

  Every routine returns ErrorNone or an Abi error code.
}
unit Sys.Graphics;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Abi.Graphics;

type
  TGraphicsCard = record
    Handle: Int64;
    Minor: LongInt;
    IsRenderNode: Boolean;
  end;

  TGraphicsVersion = record
    Major: LongInt;
    Minor: LongInt;
    Patchlevel: LongInt;
    Name: string;
    Date: string;
    Description: string;
  end;

  { A dumb buffer and where it is mapped (Pixels nil: not mapped). }
  TDumbBuffer = record
    Handle: LongWord;
    Width: LongWord;
    Height: LongWord;
    Pitch: LongWord;
    Size: QWord;
    Pixels: Pointer;
  end;

{ Opens /dev/dri/cardN (or renderD(128+N)). }
function OpenGraphicsCard(out Card: TGraphicsCard; Number: LongInt = 0; RenderNode: Boolean = False): LongInt;
procedure CloseGraphicsCard(var Card: TGraphicsCard);
{ An ioctl with a record (its size and direction are in Code), or none. }
function GraphicsIoctl(const Card: TGraphicsCard; Code: QWord; var Data): LongInt;
function GraphicsIoctlWithoutData(const Card: TGraphicsCard; Code: QWord): LongInt;

function GetGraphicsVersion(const Card: TGraphicsCard; out Version: TGraphicsVersion): LongInt;
function GetGraphicsCapability(const Card: TGraphicsCard; Capability: QWord; out Value: QWord): LongInt;
function SetGraphicsClientCapability(const Card: TGraphicsCard; Capability, Value: QWord): LongInt;
function GetGraphicsNode(const Card: TGraphicsCard; out Node: TDrmFposNode): LongInt;
function SetGraphicsMaster(const Card: TGraphicsCard): LongInt;
function DropGraphicsMaster(const Card: TGraphicsCard): LongInt;

{ A dumb buffer (32 bits a pixel), mapped into the program. }
function CreateDumbBuffer(const Card: TGraphicsCard; Width, Height: LongWord; out Buffer: TDumbBuffer): LongInt;
procedure DestroyDumbBuffer(const Card: TGraphicsCard; var Buffer: TDumbBuffer);
function CloseBufferHandle(const Card: TGraphicsCard; Handle: LongWord): LongInt;
{ Maps the buffer named by Handle (Size bytes) into the program. }
function MapBufferHandle(const Card: TGraphicsCard; Handle: LongWord; Size: QWord; out Address: Pointer): LongInt;

{ PRIME: a buffer as a handle of the program (SharedHandle), and back. }
function ExportBuffer(const Card: TGraphicsCard; Handle: LongWord; out SharedHandle: Int64): LongInt;
function ImportBuffer(const Card: TGraphicsCard; SharedHandle: Int64; out Handle: LongWord): LongInt;

{ Sync objects. }
function CreateSyncObject(const Card: TGraphicsCard; Signaled: Boolean; out Handle: LongWord): LongInt;
function DestroySyncObject(const Card: TGraphicsCard; Handle: LongWord): LongInt;
function SignalSyncObjects(const Card: TGraphicsCard; const Handles: array of LongWord): LongInt;
function ResetSyncObjects(const Card: TGraphicsCard; const Handles: array of LongWord): LongInt;
{ Waits until TimeoutNanoseconds (absolute CLOCK_MONOTONIC; 0: just
  look) for all or any of them; ErrorTimerExpired when the time comes. }
function WaitSyncObjects(const Card: TGraphicsCard; const Handles: array of LongWord; Flags: LongWord;
  TimeoutNanoseconds: Int64; out FirstSignaled: LongWord): LongInt;
function WaitTimelinePoints(const Card: TGraphicsCard; const Handles: array of LongWord;
  const Points: array of QWord; Flags: LongWord; TimeoutNanoseconds: Int64; out FirstSignaled: LongWord): LongInt;
function SignalTimelinePoints(const Card: TGraphicsCard; const Handles: array of LongWord;
  const Points: array of QWord): LongInt;
{ The last signalled point of each (or the last submitted, with
  DrmSyncobjQueryFlagsLastSubmitted). }
function QueryTimelinePoints(const Card: TGraphicsCard; const Handles: array of LongWord; Flags: LongWord;
  out Points: array of QWord): LongInt;
function TransferSyncObject(const Card: TGraphicsCard; Source: LongWord; SourcePoint: QWord; Target: LongWord;
  TargetPoint: QWord): LongInt;
{ A sync object as a handle of the program, or its fence as a sync file
  (Flags DrmSyncobjHandleToFdFlagsExportSyncFile); and back. }
function ExportSyncObject(const Card: TGraphicsCard; Handle: LongWord; Flags: LongWord;
  out SharedHandle: Int64): LongInt;
function ImportSyncObject(const Card: TGraphicsCard; SharedHandle: Int64; out Handle: LongWord): LongInt;
{ Puts a sync file's fence into a sync object. }
function ImportSyncFile(const Card: TGraphicsCard; SyncFile: Int64; Handle: LongWord): LongInt;
{ Now on CLOCK_MONOTONIC, in nanoseconds (for the waits). }
function MonotonicNanoseconds: Int64;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Errors;

function OpenGraphicsCard(out Card: TGraphicsCard; Number: LongInt; RenderNode: Boolean): LongInt;
var
  Path: string;
begin
  Card.Handle := -1;
  Card.Minor := Number;
  Card.IsRenderNode := RenderNode;
  if RenderNode then
  begin
    Card.Minor := DrmRenderMinorBase + Number;
    Path := '/dev/dri/renderD' + IntToStr(Card.Minor);
  end
  else
    Path := '/dev/dri/card' + IntToStr(Number);
  Card.Handle := KernelOpen(PChar(Path), OpenRead or OpenWrite);
  if Card.Handle < 0 then
    Exit(ErrorCodeOf(Card.Handle));
  Result := ErrorNone;
end;

procedure CloseGraphicsCard(var Card: TGraphicsCard);
begin
  if Card.Handle >= 0 then
    KernelClose(Card.Handle);
  Card.Handle := -1;
end;

function GraphicsIoctl(const Card: TGraphicsCard; Code: QWord; var Data): LongInt;
var
  Bytes: QWord;
  Direction: LongWord;
begin
  Bytes := (Code shr DrmIoctlSizeShift) and DrmIoctlSizeMask;
  Direction := 0;
  if (Code and DrmIoctlDirectionWrite) <> 0 then
    Direction := Direction or ControlDataIn;
  if (Code and DrmIoctlDirectionRead) <> 0 then
    Direction := Direction or ControlDataOut;
  if Bytes = 0 then
    Exit(GraphicsIoctlWithoutData(Card, Code));
  Result := ErrorCodeOf(KernelControlHandleWithData(Card.Handle, Code, @Data, Bytes, Direction));
end;

function GraphicsIoctlWithoutData(const Card: TGraphicsCard; Code: QWord): LongInt;
begin
  Result := ErrorCodeOf(KernelControlHandle(Card.Handle, LongWord(Code), 0));
end;

function GetGraphicsVersion(const Card: TGraphicsCard; out Version: TGraphicsVersion): LongInt;
var
  Request: TDrmVersion;
  Name: array[0..63] of Char;
  Date: array[0..63] of Char;
  Description: array[0..127] of Char;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Name := QWord(@Name[0]);
  Request.NameLen := SizeOf(Name);
  Request.Date := QWord(@Date[0]);
  Request.DateLen := SizeOf(Date);
  Request.Desc := QWord(@Description[0]);
  Request.DescLen := SizeOf(Description);
  Result := GraphicsIoctl(Card, DrmIoctlVersion, Request);
  if Result <> ErrorNone then
    Exit;
  Version.Major := Request.VersionMajor;
  Version.Minor := Request.VersionMinor;
  Version.Patchlevel := Request.VersionPatchlevel;
  SetString(Version.Name, PChar(@Name[0]), Request.NameLen);
  SetString(Version.Date, PChar(@Date[0]), Request.DateLen);
  SetString(Version.Description, PChar(@Description[0]), Request.DescLen);
end;

function GetGraphicsCapability(const Card: TGraphicsCard; Capability: QWord; out Value: QWord): LongInt;
var
  Request: TDrmGetCap;
begin
  Request.Capability := Capability;
  Request.Value := 0;
  Result := GraphicsIoctl(Card, DrmIoctlGetCap, Request);
  Value := Request.Value;
end;

function SetGraphicsClientCapability(const Card: TGraphicsCard; Capability, Value: QWord): LongInt;
var
  Request: TDrmSetClientCap;
begin
  Request.Capability := Capability;
  Request.Value := Value;
  Result := GraphicsIoctl(Card, DrmIoctlSetClientCap, Request);
end;

function GetGraphicsNode(const Card: TGraphicsCard; out Node: TDrmFposNode): LongInt;
begin
  FillChar(Node, SizeOf(Node), 0);
  Result := GraphicsIoctl(Card, DrmIoctlFposGetNode, Node);
end;

function SetGraphicsMaster(const Card: TGraphicsCard): LongInt;
begin
  Result := GraphicsIoctlWithoutData(Card, DrmIoctlSetMaster);
end;

function DropGraphicsMaster(const Card: TGraphicsCard): LongInt;
begin
  Result := GraphicsIoctlWithoutData(Card, DrmIoctlDropMaster);
end;

{ --- Buffers ------------------------------------------------------------------ }

function MapBufferHandle(const Card: TGraphicsCard; Handle: LongWord; Size: QWord; out Address: Pointer): LongInt;
var
  Request: TDrmModeMapDumb;
  Mapped: Int64;
begin
  Address := nil;
  FillChar(Request, SizeOf(Request), 0);
  Request.Handle := Handle;
  Result := GraphicsIoctl(Card, DrmIoctlModeMapDumb, Request);
  if Result <> ErrorNone then
    Exit;
  Mapped := KernelMapHandle(Card.Handle, Request.Offset, Size);
  if Mapped < 0 then
    Exit(ErrorCodeOf(Mapped));
  Address := Pointer(PtrUInt(Mapped));
end;

function CreateDumbBuffer(const Card: TGraphicsCard; Width, Height: LongWord; out Buffer: TDumbBuffer): LongInt;
var
  Request: TDrmModeCreateDumb;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  FillChar(Request, SizeOf(Request), 0);
  Request.Width := Width;
  Request.Height := Height;
  Request.Bpp := 32;
  Result := GraphicsIoctl(Card, DrmIoctlModeCreateDumb, Request);
  if Result <> ErrorNone then
    Exit;
  Buffer.Handle := Request.Handle;
  Buffer.Width := Width;
  Buffer.Height := Height;
  Buffer.Pitch := Request.Pitch;
  Buffer.Size := Request.Size;
  Result := MapBufferHandle(Card, Buffer.Handle, Buffer.Size, Buffer.Pixels);
  if Result <> ErrorNone then
    CloseBufferHandle(Card, Buffer.Handle);
end;

procedure DestroyDumbBuffer(const Card: TGraphicsCard; var Buffer: TDumbBuffer);
var
  Request: TDrmModeDestroyDumb;
begin
  if Buffer.Pixels <> nil then
    KernelFreeMemory(Buffer.Pixels);
  Buffer.Pixels := nil;
  Request.Handle := Buffer.Handle;
  if Buffer.Handle <> 0 then
    GraphicsIoctl(Card, DrmIoctlModeDestroyDumb, Request);
  Buffer.Handle := 0;
end;

function CloseBufferHandle(const Card: TGraphicsCard; Handle: LongWord): LongInt;
var
  Request: TDrmGemClose;
begin
  Request.Handle := Handle;
  Request.Pad := 0;
  Result := GraphicsIoctl(Card, DrmIoctlGemClose, Request);
end;

function ExportBuffer(const Card: TGraphicsCard; Handle: LongWord; out SharedHandle: Int64): LongInt;
var
  Request: TDrmPrimeHandle;
begin
  Request.Handle := Handle;
  Request.Flags := DrmCloexec or DrmRdwr;
  Request.Fd := -1;
  Result := GraphicsIoctl(Card, DrmIoctlPrimeHandleToFd, Request);
  SharedHandle := Request.Fd;
end;

function ImportBuffer(const Card: TGraphicsCard; SharedHandle: Int64; out Handle: LongWord): LongInt;
var
  Request: TDrmPrimeHandle;
begin
  Request.Handle := 0;
  Request.Flags := 0;
  Request.Fd := LongInt(SharedHandle);
  Result := GraphicsIoctl(Card, DrmIoctlPrimeFdToHandle, Request);
  Handle := Request.Handle;
end;

{ --- Sync objects ------------------------------------------------------------- }

function CreateSyncObject(const Card: TGraphicsCard; Signaled: Boolean; out Handle: LongWord): LongInt;
var
  Request: TDrmSyncobjCreate;
begin
  Request.Handle := 0;
  Request.Flags := 0;
  if Signaled then
    Request.Flags := DrmSyncobjCreateSignaled;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjCreate, Request);
  Handle := Request.Handle;
end;

function DestroySyncObject(const Card: TGraphicsCard; Handle: LongWord): LongInt;
var
  Request: TDrmSyncobjDestroy;
begin
  Request.Handle := Handle;
  Request.Pad := 0;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjDestroy, Request);
end;

function ArrayIoctl(const Card: TGraphicsCard; Code: QWord; const Handles: array of LongWord): LongInt;
var
  Request: TDrmSyncobjArray;
begin
  Request.Handles := QWord(@Handles[0]);
  Request.CountHandles := Length(Handles);
  Request.Pad := 0;
  Result := GraphicsIoctl(Card, Code, Request);
end;

function SignalSyncObjects(const Card: TGraphicsCard; const Handles: array of LongWord): LongInt;
begin
  Result := ArrayIoctl(Card, DrmIoctlSyncobjSignal, Handles);
end;

function ResetSyncObjects(const Card: TGraphicsCard; const Handles: array of LongWord): LongInt;
begin
  Result := ArrayIoctl(Card, DrmIoctlSyncobjReset, Handles);
end;

function WaitSyncObjects(const Card: TGraphicsCard; const Handles: array of LongWord; Flags: LongWord;
  TimeoutNanoseconds: Int64; out FirstSignaled: LongWord): LongInt;
var
  Request: TDrmSyncobjWait;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Handles := QWord(@Handles[0]);
  Request.CountHandles := Length(Handles);
  Request.TimeoutNsec := TimeoutNanoseconds;
  Request.Flags := Flags;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjWait, Request);
  FirstSignaled := Request.FirstSignaled;
end;

function WaitTimelinePoints(const Card: TGraphicsCard; const Handles: array of LongWord;
  const Points: array of QWord; Flags: LongWord; TimeoutNanoseconds: Int64; out FirstSignaled: LongWord): LongInt;
var
  Request: TDrmSyncobjTimelineWait;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Handles := QWord(@Handles[0]);
  Request.Points := QWord(@Points[0]);
  Request.CountHandles := Length(Handles);
  Request.TimeoutNsec := TimeoutNanoseconds;
  Request.Flags := Flags;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjTimelineWait, Request);
  FirstSignaled := Request.FirstSignaled;
end;

function SignalTimelinePoints(const Card: TGraphicsCard; const Handles: array of LongWord;
  const Points: array of QWord): LongInt;
var
  Request: TDrmSyncobjTimelineArray;
begin
  Request.Handles := QWord(@Handles[0]);
  Request.Points := QWord(@Points[0]);
  Request.CountHandles := Length(Handles);
  Request.Flags := 0;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjTimelineSignal, Request);
end;

function QueryTimelinePoints(const Card: TGraphicsCard; const Handles: array of LongWord; Flags: LongWord;
  out Points: array of QWord): LongInt;
var
  Request: TDrmSyncobjTimelineArray;
begin
  Request.Handles := QWord(@Handles[0]);
  Request.Points := QWord(@Points[0]);
  Request.CountHandles := Length(Handles);
  Request.Flags := Flags;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjQuery, Request);
end;

function TransferSyncObject(const Card: TGraphicsCard; Source: LongWord; SourcePoint: QWord; Target: LongWord;
  TargetPoint: QWord): LongInt;
var
  Request: TDrmSyncobjTransfer;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.SrcHandle := Source;
  Request.SrcPoint := SourcePoint;
  Request.DstHandle := Target;
  Request.DstPoint := TargetPoint;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjTransfer, Request);
end;

function ExportSyncObject(const Card: TGraphicsCard; Handle: LongWord; Flags: LongWord;
  out SharedHandle: Int64): LongInt;
var
  Request: TDrmSyncobjHandle;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Handle := Handle;
  Request.Flags := Flags;
  Request.Fd := -1;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjHandleToFd, Request);
  SharedHandle := Request.Fd;
end;

function ImportSyncObject(const Card: TGraphicsCard; SharedHandle: Int64; out Handle: LongWord): LongInt;
var
  Request: TDrmSyncobjHandle;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Fd := LongInt(SharedHandle);
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjFdToHandle, Request);
  Handle := Request.Handle;
end;

function ImportSyncFile(const Card: TGraphicsCard; SyncFile: Int64; Handle: LongWord): LongInt;
var
  Request: TDrmSyncobjHandle;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Fd := LongInt(SyncFile);
  Request.Handle := Handle;
  Request.Flags := DrmSyncobjFdToHandleFlagsImportSyncFile;
  Result := GraphicsIoctl(Card, DrmIoctlSyncobjFdToHandle, Request);
end;

function MonotonicNanoseconds: Int64;
begin
  Result := KernelGetTime(TimeUptimeNanoseconds);
end;

end.
