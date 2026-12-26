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
  Transport channels of the shared-folder file systems: 9P (Linux's
  v9fs_register_trans with net/9p/trans_virtio.c's channel list) and
  FUSE over virtio (fs/fuse/virtio_fs.c's virtio_fs_instances).

  A transport driver (Drivers.Virtio9p, Drivers.VirtioFs) registers one
  channel for each device it drives, named by the device's mount tag,
  and takes it away when the device goes. Mounting (FileSystem.NineP,
  FileSystem.Fuse) claims the channel of a tag: at most one mount uses
  a channel at a time ("no channels available for device", -ENOENT;
  one in use, -EBUSY, as p9_virtio_create). A claimed channel is opened
  for a message size, which gives it a request and a reply buffer of at
  least that many bytes; Exchange sends the request's first bytes and
  waits for the reply. A driver whose channel is claimed cannot stop
  (Linux's p9_virtio_remove waits for the mount to go): unregistering
  then fails and the driver refuses the stop with the reason.
}
unit FileSystem.TransportChannels;

{$mode objfpc}

interface

uses
  Runtime.LinkedList;

const
  ChannelKindNineP = 0;
  ChannelKindFuse = 1;
  { NAME_MAX, the longest mount tag p9_virtio_probe takes. }
  MaximumChannelTagBytes = 255;
  MaximumChannelTransportBytes = 16;

  { What ClaimTransportChannel says (Linux's errno values). }
  ChannelErrorNone = 0;
  ChannelErrorNotFound = 2;   { ENOENT }
  ChannelErrorBusy = 16;      { EBUSY }

type
  PTransportChannel = ^TTransportChannel;

  { Gives the channel buffers for messages of MessageSize bytes (the
    transport may round up; the channel's BufferBytes says how much). }
  TTransportChannelOpen = function(Channel: PTransportChannel; MessageSize: LongWord): Boolean;
  { Sends RequestBytes of Request and waits for the reply in Reply;
    ReplyBytes is what the device wrote. RequestQueue picks one of the
    channel's request queues (FUSE's high-priority queue is
    ChannelQueueHighPriority). False if the device failed or went. }
  TTransportChannelExchange = function(Channel: PTransportChannel; RequestQueue: LongWord;
    RequestBytes: LongWord; ReplyCapacity: LongWord; out ReplyBytes: LongWord): Boolean;
  TTransportChannelClose = procedure(Channel: PTransportChannel);

  TTransportChannel = record
    Kind: LongWord;
    Tag: array[0..MaximumChannelTagBytes] of Char;
    { "virtio": the trans= mount option's value. }
    Transport: array[0..MaximumChannelTransportBytes - 1] of Char;
    { The largest message the transport carries (9P's maxsize). }
    MaximumMessageSize: LongWord;
    { FUSE: request queues besides the high-priority one. }
    RequestQueueCount: LongWord;
    Context: Pointer;
    Open: TTransportChannelOpen;
    Exchange: TTransportChannelExchange;
    Close: TTransportChannelClose;
    { Set by Open. }
    Request: PByte;
    Reply: PByte;
    BufferBytes: LongWord;
    { Kept by this unit. }
    InUse: Boolean;
    Listed: Boolean;
    Link: TListEntry;
  end;

const
  ChannelQueueHighPriority = $FFFFFFFF;

procedure InitializeTransportChannels;
{ A transport driver's new channel (Kind, Tag, Transport, the routines
  and MaximumMessageSize filled in). False if one of the same kind and
  tag is listed already. }
function RegisterTransportChannel(Channel: PTransportChannel): Boolean;
{ Takes the channel off the list; False (and it stays) while a mount
  uses it. }
function UnregisterTransportChannel(Channel: PTransportChannel): Boolean;
function TransportChannelInUse(Channel: PTransportChannel): Boolean;
{ The channel of Kind named Tag on Transport ("" or nil: any), marked
  in use; nil with Error ChannelErrorNotFound or ChannelErrorBusy. }
function ClaimTransportChannel(Kind: LongWord; Tag, Transport: PChar; out Error: LongInt): PTransportChannel;
{ A mount lets its channel go (closing it if it was opened). }
procedure ReleaseTransportChannel(Channel: PTransportChannel);
{ The transport of Kind named Transport is there (trans=). }
function TransportIsKnown(Kind: LongWord; Transport: PChar): Boolean;

implementation

uses
  Runtime.Text,
  Kernel.Mutex;

var
  ChannelList: TListEntry;
  ChannelLock: TMutex;
  Initialized: Boolean;

procedure InitializeTransportChannels;
begin
  if Initialized then
    Exit;
  InitializeListHead(ChannelList);
  InitializeMutex(ChannelLock);
  Initialized := True;
end;

function ChannelOfLink(Entry: PListEntry): PTransportChannel;
begin
  Result := PTransportChannel(ContainingRecord(Entry, FieldOffset(PTransportChannel(nil)^.Link)));
end;

function FindChannelLocked(Kind: LongWord; Tag: PChar): PTransportChannel;
var
  Entry: PListEntry;
  Channel: PTransportChannel;
begin
  Entry := ChannelList.Next;
  while Entry <> @ChannelList do
  begin
    Channel := ChannelOfLink(Entry);
    if (Channel^.Kind = Kind) and TextIsEqual(@Channel^.Tag[0], Tag) then
      Exit(Channel);
    Entry := Entry^.Next;
  end;
  Result := nil;
end;

function RegisterTransportChannel(Channel: PTransportChannel): Boolean;
begin
  InitializeTransportChannels;
  AcquireMutex(ChannelLock);
  Result := FindChannelLocked(Channel^.Kind, @Channel^.Tag[0]) = nil;
  if Result then
  begin
    Channel^.InUse := False;
    Channel^.Listed := True;
    InsertAtTail(ChannelList, @Channel^.Link);
  end;
  ReleaseMutex(ChannelLock);
end;

function UnregisterTransportChannel(Channel: PTransportChannel): Boolean;
begin
  InitializeTransportChannels;
  AcquireMutex(ChannelLock);
  Result := not Channel^.InUse;
  if Result and Channel^.Listed then
  begin
    RemoveListEntry(@Channel^.Link);
    Channel^.Listed := False;
  end;
  ReleaseMutex(ChannelLock);
end;

function TransportChannelInUse(Channel: PTransportChannel): Boolean;
begin
  AcquireMutex(ChannelLock);
  Result := Channel^.InUse;
  ReleaseMutex(ChannelLock);
end;

function ClaimTransportChannel(Kind: LongWord; Tag, Transport: PChar; out Error: LongInt): PTransportChannel;
var
  Entry: PListEntry;
  Channel: PTransportChannel;
begin
  InitializeTransportChannels;
  Result := nil;
  Error := ChannelErrorNotFound;
  AcquireMutex(ChannelLock);
  Entry := ChannelList.Next;
  while Entry <> @ChannelList do
  begin
    Channel := ChannelOfLink(Entry);
    if (Channel^.Kind = Kind) and TextIsEqual(@Channel^.Tag[0], Tag) and
       ((Transport = nil) or (Transport^ = #0) or TextIsEqual(@Channel^.Transport[0], Transport)) then
    begin
      if not Channel^.InUse then
      begin
        Channel^.InUse := True;
        Result := Channel;
        Error := ChannelErrorNone;
        Break;
      end;
      Error := ChannelErrorBusy;
    end;
    Entry := Entry^.Next;
  end;
  ReleaseMutex(ChannelLock);
end;

procedure ReleaseTransportChannel(Channel: PTransportChannel);
begin
  if Channel = nil then
    Exit;
  if (Channel^.Request <> nil) and Assigned(Channel^.Close) then
    Channel^.Close(Channel);
  Channel^.Request := nil;
  Channel^.Reply := nil;
  Channel^.BufferBytes := 0;
  AcquireMutex(ChannelLock);
  Channel^.InUse := False;
  ReleaseMutex(ChannelLock);
end;

function TransportIsKnown(Kind: LongWord; Transport: PChar): Boolean;
begin
  { Only virtio carries either protocol here (Linux also has fd, tcp,
    unix, rdma and xen for 9P). }
  Result := TextIsEqual(Transport, 'virtio');
end;

end.
