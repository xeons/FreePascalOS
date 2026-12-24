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
  The core ioctls that are not modesetting nor sync objects
  (docs/Graphics.md, "The user-mode interface"): VERSION, GET_UNIQUE,
  GET_CAP, SET_CLIENT_CAP, the master (SET_MASTER, DROP_MASTER), the
  authentication that is not needed (GET_MAGIC, AUTH_MAGIC succeed),
  GEM_CLOSE, flink names (refused: buffers are shared as handles only),
  PRIME_HANDLE_TO_FD and PRIME_FD_TO_HANDLE, and this system's
  DRM_IOCTL_FPOS_GET_NODE.
}
unit Graphics.CoreIoctls;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Graphics.Types;

{ The table Graphics.Ioctls dispatches from. }
function CoreIoctlTable: PGraphicsIoctl;
function CoreIoctlCount: LongInt;
{ Whether File may become the master now, and makes it so (the first
  file opened on the primary node, or SET_MASTER with no master). The
  device's Lock is held. }
function TakeMaster(Device: PGraphicsDevice; File_: PGraphicsFile): Boolean;
{ File lets go of the master (DROP_MASTER, closing). The device's Lock
  is held. }
procedure DropMaster(Device: PGraphicsDevice; File_: PGraphicsFile);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Io.Requester,
  Graphics.BufferObjects,
  Graphics.Sharing,
  Graphics.DisplayEmulation;

{ Copies a string to a program's buffer of Capacity bytes (as far as it
  goes, not terminated) and sets Capacity to the string's length. }
function GiveString(Text: PChar; Address: QWord; var Capacity: QWord): LongInt;
var
  Length: QWord;
begin
  Length := TextLength(Text);
  Result := ErrorNone;
  if (Address <> 0) and (Capacity > 0) then
  begin
    if Capacity > Length then
      Capacity := Length;
    Result := CopyToRequester(Address, Text, Capacity);
  end;
  Capacity := Length;
end;

function HandleVersion(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Version: ^TDrmVersion;
begin
  Version := Data;
  Version^.VersionMajor := Device^.VersionMajor;
  Version^.VersionMinor := Device^.VersionMinor;
  Version^.VersionPatchlevel := Device^.VersionPatchlevel;
  Result := GiveString(@Device^.Name[0], Version^.Name, Version^.NameLen);
  if Result = ErrorNone then
    Result := GiveString(@Device^.Date[0], Version^.Date, Version^.DateLen);
  if Result = ErrorNone then
    Result := GiveString(@Device^.Description[0], Version^.Desc, Version^.DescLen);
end;

{ "pci:0000:00:02.0", as Linux names a PCI device's bus id. }
procedure BusName(Device: PGraphicsDevice; Name: PChar);
var
  Digits: TNumberText;
  Used: PtrUInt;

  procedure Add(Text: PChar);
  begin
    CopyText(@Name[Used], Text, 32 - Used);
    Used := TextLength(Name);
  end;

begin
  Used := 0;
  Name[0] := #0;
  Add('pci:');
  Add(FormatHexadecimal(Device^.BusIdentity.PciDomain, 4, Digits));
  Add(':');
  Add(FormatHexadecimal(Device^.BusIdentity.PciBus, 2, Digits));
  Add(':');
  Add(FormatHexadecimal(Device^.BusIdentity.PciDevice, 2, Digits));
  Add('.');
  Add(FormatHexadecimal(Device^.BusIdentity.PciFunction, 1, Digits));
end;

function HandleGetUnique(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Unique: ^TDrmUnique;
  Name: array[0..31] of Char;
begin
  Unique := Data;
  BusName(Device, @Name[0]);
  Result := GiveString(@Name[0], Unique^.Unique, Unique^.UniqueLen);
end;

function HandleGetMagic(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  { Authentication is not needed: any magic number will do. }
  PLongWord(Data)^ := 1;
  Result := ErrorNone;
end;

function HandleNothing(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  Result := ErrorNone;
end;

function HandleSetVersion(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Version: ^TDrmSetVersion;
begin
  { The interface version is 1.4, as Linux reports; asking for another
    is refused. }
  Version := Data;
  if ((Version^.DrmDiMajor <> -1) and ((Version^.DrmDiMajor <> 1) or (Version^.DrmDiMinor > 4))) then
    Result := ErrorInvalidArgument
  else
    Result := ErrorNone;
  Version^.DrmDiMajor := 1;
  Version^.DrmDiMinor := 4;
  Version^.DrmDdMajor := Device^.VersionMajor;
  Version^.DrmDdMinor := Device^.VersionMinor;
end;

function TakeMaster(Device: PGraphicsDevice; File_: PGraphicsFile): Boolean;
begin
  Result := (File_^.Node = GraphicsNodePrimary) and ((Device^.Master = nil) or (Device^.Master = File_));
  if Result then
  begin
    Device^.Master := File_;
    File_^.IsMaster := True;
  end;
end;

procedure DropMaster(Device: PGraphicsDevice; File_: PGraphicsFile);
begin
  if Device^.Master <> File_ then
    Exit;
  Device^.Master := nil;
  File_^.IsMaster := False;
  { The kernel's display gets the screen back (Linux's drm_client
    restore on the last close). }
  RestoreDisplayEmulation(Device);
end;

function HandleSetMaster(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  if TakeMaster(Device, File_) then
    Result := ErrorNone
  else
    Result := ErrorBusy;
end;

function HandleDropMaster(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  if not File_^.IsMaster then
    Exit(ErrorInvalidArgument);
  DropMaster(Device, File_);
  Result := ErrorNone;
end;

function HandleGemClose(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Close: ^TDrmGemClose;
begin
  Close := Data;
  if CloseBufferHandle(File_, Close^.Handle) then
    Result := ErrorNone
  else
    Result := ErrorInvalidArgument;
end;

function HandleNoFlink(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  Result := ErrorNoDevice;
end;

function HandleGetCap(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Cap: ^TDrmGetCap;
  Modeset: Boolean;
begin
  Cap := Data;
  Result := ErrorNone;
  Modeset := (Device^.Features and GraphicsFeatureModeset) <> 0;
  if Assigned(Device^.Operations^.GetCapability) and
     Device^.Operations^.GetCapability(Device, Cap^.Capability, Cap^.Value) then
    Exit;
  case Cap^.Capability of
    DrmCapDumbBuffer: Cap^.Value := Ord(Modeset);
    DrmCapVblankHighCrtc: Cap^.Value := 1;
    DrmCapDumbPreferredDepth: Cap^.Value := Device^.Kms.PreferredDepth;
    DrmCapDumbPreferShadow: Cap^.Value := Ord(Device^.Kms.PreferShadow);
    DrmCapPrime:
      if (Device^.Features and GraphicsFeaturePrime) <> 0 then
        Cap^.Value := DrmPrimeCapImport or DrmPrimeCapExport
      else
        Cap^.Value := 0;
    DrmCapTimestampMonotonic: Cap^.Value := 1;
    DrmCapAsyncPageFlip: Cap^.Value := Ord(Device^.Kms.AsyncPageFlip);
    DrmCapCursorWidth: Cap^.Value := Device^.Kms.CursorWidth;
    DrmCapCursorHeight: Cap^.Value := Device^.Kms.CursorHeight;
    DrmCapAddfb2Modifiers: Cap^.Value := Ord(Modeset);
    DrmCapPageFlipTarget: Cap^.Value := 0;
    DrmCapCrtcInVblankEvent: Cap^.Value := 1;
    DrmCapSyncobj: Cap^.Value := Ord((Device^.Features and GraphicsFeatureSyncObjects) <> 0);
    DrmCapSyncobjTimeline: Cap^.Value := Ord((Device^.Features and GraphicsFeatureTimelineSyncObjects) <> 0);
    DrmCapAtomicAsyncPageFlip: Cap^.Value := 0;
  else
    Result := ErrorInvalidArgument;
  end;
end;

function HandleSetClientCap(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Cap: ^TDrmSetClientCap;
  Bit: LongWord;
begin
  Cap := Data;
  if Cap^.Value > 1 then
    Exit(ErrorInvalidArgument);
  case Cap^.Capability of
    DrmClientCapStereo3d: Bit := ClientCapStereo3d;
    DrmClientCapUniversalPlanes: Bit := ClientCapUniversalPlanes;
    DrmClientCapAtomic:
      begin
        if (Device^.Features and GraphicsFeatureAtomic) = 0 then
          Exit(ErrorUnsupported);
        { Atomic implies universal planes and aspect ratios. }
        Bit := ClientCapAtomic or ClientCapUniversalPlanes or ClientCapAspectRatio;
      end;
    DrmClientCapAspectRatio: Bit := ClientCapAspectRatio;
    DrmClientCapWritebackConnectors: Exit(ErrorInvalidArgument);
    DrmClientCapCursorPlaneHotspot: Bit := ClientCapCursorPlaneHotspot;
  else
    Exit(ErrorInvalidArgument);
  end;
  if (File_^.Node = GraphicsNodeRender) then
    Exit(ErrorAccessDenied);
  if Cap^.Value <> 0 then
    File_^.ClientCaps := File_^.ClientCaps or Bit
  else
    File_^.ClientCaps := File_^.ClientCaps and not Bit;
  Result := ErrorNone;
end;

function HandlePrimeHandleToFd(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Prime: ^TDrmPrimeHandle;
  Buffer: PGraphicsBufferObject;
  Handle: Int64;
begin
  Prime := Data;
  if (Device^.Features and GraphicsFeaturePrime) = 0 then
    Exit(ErrorUnsupported);
  if (Prime^.Flags and not LongWord(DrmCloexec or DrmRdwr)) <> 0 then
    Exit(ErrorInvalidArgument);
  Buffer := LookupBufferHandle(File_, Prime^.Handle);
  if Buffer = nil then
    Exit(ErrorNotFound);
  Handle := ShareBufferObject(Buffer);
  DereferenceBufferObject(Buffer);
  if Handle < 0 then
    Exit(LongInt(-Handle));
  Prime^.Fd := LongInt(Handle);
  Result := ErrorNone;
end;

function HandlePrimeFdToHandle(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Prime: ^TDrmPrimeHandle;
  Buffer: PGraphicsBufferObject;
begin
  Prime := Data;
  if (Device^.Features and GraphicsFeaturePrime) = 0 then
    Exit(ErrorUnsupported);
  Buffer := ImportSharedBuffer(Prime^.Fd);
  if Buffer = nil then
    Exit(ErrorBadHandle);
  { A buffer of another device would need importing into this one (a
    later step: the display on one GPU, rendering on another). }
  if Buffer^.Device <> Device then
  begin
    DereferenceBufferObject(Buffer);
    Exit(ErrorInvalidArgument);
  end;
  Prime^.Handle := CreateBufferHandle(File_, Buffer);
  DereferenceBufferObject(Buffer);
  if Prime^.Handle = 0 then
    Exit(ErrorOutOfMemory);
  Result := ErrorNone;
end;

function HandleFposGetNode(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Node: ^TDrmFposNode;
begin
  Node := Data;
  ZeroMemory(Node, SizeOf(TDrmFposNode));
  if File_^.Node = GraphicsNodeRender then
  begin
    Node^.NodeKind := DrmNodeKindRender;
    Node^.Minor := DrmRenderMinorBase + Device^.Minor;
    Node^.OtherMinor := Device^.Minor;
  end
  else
  begin
    Node^.NodeKind := DrmNodeKindPrimary;
    Node^.Minor := Device^.Minor;
    if Device^.RenderNode <> nil then
      Node^.OtherMinor := DrmRenderMinorBase + Device^.Minor
    else
      Node^.OtherMinor := -1;
  end;
  Node^.Bus := Device^.BusIdentity.Bus;
  Node^.PciDomain := Device^.BusIdentity.PciDomain;
  Node^.PciBus := Device^.BusIdentity.PciBus;
  Node^.PciDevice := Device^.BusIdentity.PciDevice;
  Node^.PciFunction := Device^.BusIdentity.PciFunction;
  Node^.PciRevision := Device^.BusIdentity.PciRevision;
  Node^.VendorId := Device^.BusIdentity.VendorId;
  Node^.DeviceId := Device^.BusIdentity.DeviceId;
  Node^.SubvendorId := Device^.BusIdentity.SubvendorId;
  Node^.SubdeviceId := Device^.BusIdentity.SubdeviceId;
  Result := ErrorNone;
end;

const
  Table: array[0..14] of TGraphicsIoctl = (
    (Code: DrmIoctlVersion; Handler: @HandleVersion; Flags: IoctlRender),
    (Code: DrmIoctlGetUnique; Handler: @HandleGetUnique; Flags: 0),
    (Code: DrmIoctlGetMagic; Handler: @HandleGetMagic; Flags: 0),
    (Code: DrmIoctlAuthMagic; Handler: @HandleNothing; Flags: 0),
    (Code: DrmIoctlSetVersion; Handler: @HandleSetVersion; Flags: 0),
    (Code: DrmIoctlSetMaster; Handler: @HandleSetMaster; Flags: IoctlLocked),
    (Code: DrmIoctlDropMaster; Handler: @HandleDropMaster; Flags: IoctlLocked),
    (Code: DrmIoctlGemClose; Handler: @HandleGemClose; Flags: IoctlRender),
    (Code: DrmIoctlGemFlink; Handler: @HandleNoFlink; Flags: 0),
    (Code: DrmIoctlGemOpen; Handler: @HandleNoFlink; Flags: 0),
    (Code: DrmIoctlGetCap; Handler: @HandleGetCap; Flags: IoctlRender),
    (Code: DrmIoctlSetClientCap; Handler: @HandleSetClientCap; Flags: 0),
    (Code: DrmIoctlPrimeHandleToFd; Handler: @HandlePrimeHandleToFd; Flags: IoctlRender),
    (Code: DrmIoctlPrimeFdToHandle; Handler: @HandlePrimeFdToHandle; Flags: IoctlRender),
    (Code: DrmIoctlFposGetNode; Handler: @HandleFposGetNode; Flags: IoctlRender));

function CoreIoctlTable: PGraphicsIoctl;
begin
  Result := @Table[0];
end;

function CoreIoctlCount: LongInt;
begin
  Result := Length(Table);
end;

end.
