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
  The 9P2000.L client (Linux 7.3.7's net/9p/client.c): a session over a
  transport channel (FileSystem.TransportChannels), its fids and one
  routine for each message the file system uses, with client.c's
  format strings.

  - p9_client_create and p9_client_version: msize is the mount's
    (DEFAULT_MSIZE, 128 KiB + P9_IOHDRSZ, if none), limited to the
    transport's maxsize ("Limiting 'msize' to N as this is the maximum
    supported by transport virtio"), at least 4096 ("Please specify a
    msize of at least 4k"); Tversion goes with P9_NOTAG and
    "9P2000.L"; a reply below 4096 or of another version fails the
    mount (-EREMOTEIO), a smaller one lowers msize. 9P2000.u and the
    legacy protocol are not spoken (version=9p2000.u is refused).
  - Requests are one at a time (the session's lock: the volume's lock
    serializes the file system's calls anyway), so every one has tag 0,
    the lowest free one as Linux's idr gives it. The reply's tag and
    type are checked; Rlerror's ecode is the errno returned
    (p9_check_errors). A transport failure disconnects the session:
    every later request fails with -EIO.
  - Fids are the lowest free numbers from 0 (idr_alloc_u32), a bitmap
    of 65536 of them; Tclunk frees the fid whatever the server says.
  - Reads, writes and Treaddir move at most msize - P9_IOHDRSZ (or
    msize - P9_READDIRHDRSZ) bytes at a time, or the fid's iounit if
    smaller, as p9_client_read_once and p9_client_readdir; the data is
    copied through the channel's buffers (Linux's zero-copy path pins
    the caller's pages instead; the bytes on the wire are the same).
  - A reply that claims more data than it carries fails (-EIO), as
    "bogus RREAD count", "bogus RWRITE count" and "bogus RREADDIR count" (-EIO).

  Every routine returns 0 or a positive errno.
}
unit FileSystem.NinePClient;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Mutex,
  FileSystem.NinePProtocol,
  FileSystem.TransportChannels;

const
  { DEFAULT_MSIZE. }
  NineDefaultMessageSize = (128 * 1024) + NineIoHeaderBytes;
  NineMinimumMessageSize = 4096;
  MaximumNineFids = 65536;

  { Linux's errno values, as Rlerror carries them. }
  NineErrorPermission = 1;      { EPERM }
  NineErrorNotFound = 2;        { ENOENT }
  NineErrorIo = 5;              { EIO }
  NineErrorNoMemory = 12;       { ENOMEM }
  NineErrorAccess = 13;         { EACCES }
  NineErrorBusy = 16;           { EBUSY }
  NineErrorExists = 17;         { EEXIST }
  NineErrorCrossDevice = 18;    { EXDEV }
  NineErrorNotDirectory = 20;   { ENOTDIR }
  NineErrorIsDirectory = 21;    { EISDIR }
  NineErrorInvalid = 22;        { EINVAL }
  NineErrorFileTooBig = 27;     { EFBIG }
  NineErrorNoSpace = 28;        { ENOSPC }
  NineErrorReadOnly = 30;       { EROFS }
  NineErrorTooManyLinks = 31;   { EMLINK }
  NineErrorRange = 34;          { ERANGE }
  NineErrorNameTooLong = 36;    { ENAMETOOLONG }
  NineErrorNotImplemented = 38; { ENOSYS }
  NineErrorNotEmpty = 39;       { ENOTEMPTY }
  NineErrorLoop = 40;           { ELOOP }
  NineErrorNoData = 61;         { ENODATA }
  NineErrorNotSupported = 95;   { EOPNOTSUPP }
  NineErrorQuota = 122;         { EDQUOT }
  NineErrorRemoteIo = 121;      { EREMOTEIO }

type
  PNinePClient = ^TNinePClient;
  TNinePClient = record
    Channel: PTransportChannel;
    { msize, as negotiated. }
    MessageSize: LongWord;
    Lock: TMutex;
    Connected: Boolean;
    Fids: PByte;
    FidCount: LongWord;
    { Messages sent, for the session's diagnostics. }
    RequestCount: QWord;
  end;

{ p9_client_create with p9_client_version. RequestedSize is msize=
  (0: DEFAULT_MSIZE). }
function CreateNinePClient(Channel: PTransportChannel; RequestedSize: LongWord;
  out Client: PNinePClient): LongInt;
procedure DestroyNinePClient(Client: PNinePClient);

function AllocateNineFid(Client: PNinePClient; out Fid: LongWord): Boolean;
procedure FreeNineFid(Client: PNinePClient; Fid: LongWord);

{ Tattach (fid, afid P9_NOFID, uname, aname, n_uname): Fid is made. }
function NineAttach(Client: PNinePClient; UserName, AttachName: PChar; NumericUser: LongWord;
  out Fid: LongWord; out Qid: TNinePQid): LongInt;
{ Twalk of Count names (at most P9_MAXWELEM) from Fid to a new fid
  (NewFid is made; fails with -ENOENT unless every name was walked);
  Count 0 clones Fid. }
function NineWalk(Client: PNinePClient; Fid: LongWord; Count: Integer; Names: PPChar;
  out NewFid: LongWord; out Qid: TNinePQid): LongInt;
function NineWalkName(Client: PNinePClient; Fid: LongWord; Name: PChar; out NewFid: LongWord;
  out Qid: TNinePQid): LongInt;
function NineClone(Client: PNinePClient; Fid: LongWord; out NewFid: LongWord): LongInt;
{ Tclunk; the fid is free afterwards in any case. }
function NineClunk(Client: PNinePClient; Fid: LongWord): LongInt;
function NineOpen(Client: PNinePClient; Fid: LongWord; Flags: LongWord; out Qid: TNinePQid;
  out IoUnit: LongWord): LongInt;
{ Tlcreate: Fid (a directory's) becomes the new file's, open. }
function NineCreate(Client: PNinePClient; Fid: LongWord; Name: PChar; Flags, Mode, Gid: LongWord;
  out Qid: TNinePQid; out IoUnit: LongWord): LongInt;
{ One Tread of at most the session's rsize; Done may be less. }
function NineReadOnce(Client: PNinePClient; Fid, IoUnit: LongWord; Offset: QWord; Buffer: Pointer;
  Count: LongWord; out Done: LongWord): LongInt;
function NineWriteOnce(Client: PNinePClient; Fid, IoUnit: LongWord; Offset: QWord; Buffer: Pointer;
  Count: LongWord; out Done: LongWord): LongInt;
function NineGetAttributes(Client: PNinePClient; Fid: LongWord; Mask: QWord;
  out Attributes: TNinePAttributes): LongInt;
function NineSetAttributes(Client: PNinePClient; Fid: LongWord; const Attributes: TNinePSetAttributes): LongInt;
{ Treaddir into Buffer (at most Count bytes of entries). }
function NineReadDirectory(Client: PNinePClient; Fid, IoUnit: LongWord; Offset: QWord; Buffer: Pointer;
  Count: LongWord; out Done: LongWord): LongInt;
function NineMakeDirectory(Client: PNinePClient; Fid: LongWord; Name: PChar; Mode, Gid: LongWord;
  out Qid: TNinePQid): LongInt;
function NineMakeNode(Client: PNinePClient; Fid: LongWord; Name: PChar; Mode, Major, Minor, Gid: LongWord;
  out Qid: TNinePQid): LongInt;
function NineSymbolicLink(Client: PNinePClient; Fid: LongWord; Name, Target: PChar; Gid: LongWord;
  out Qid: TNinePQid): LongInt;
function NineLink(Client: PNinePClient; DirectoryFid, Fid: LongWord; Name: PChar): LongInt;
function NineUnlinkAt(Client: PNinePClient; DirectoryFid: LongWord; Name: PChar; Flags: LongWord): LongInt;
function NineRenameAt(Client: PNinePClient; OldDirectoryFid: LongWord; OldName: PChar;
  NewDirectoryFid: LongWord; NewName: PChar): LongInt;
function NineRename(Client: PNinePClient; Fid, DirectoryFid: LongWord; Name: PChar): LongInt;
function NineReadLink(Client: PNinePClient; Fid: LongWord; Target: PChar; Capacity: LongWord): LongInt;
function NineFsync(Client: PNinePClient; Fid: LongWord; DataOnly: Boolean): LongInt;
function NineStatfs(Client: PNinePClient; Fid: LongWord; out Status: TNinePFileSystemStatus): LongInt;
{ Txattrwalk: NewFid (made) reads the attribute Name ("" lists the
  names); Size is its length. }
function NineXattrWalk(Client: PNinePClient; Fid: LongWord; Name: PChar; out NewFid: LongWord;
  out Size: QWord): LongInt;
{ Txattrcreate: Fid becomes the attribute's, to be written and
  clunked. }
function NineXattrCreate(Client: PNinePClient; Fid: LongWord; Name: PChar; Size: QWord;
  Flags: LongWord): LongInt;

{ The most a single read or write carries. }
function NineIoSize(Client: PNinePClient; IoUnit: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Debug.Output;

const
  RequestTag = 0;

{ "bogus RREAD count (%u > %u)" and its kin. }
procedure ReportBogusCount(Kind: PChar; Received, Asked: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag('9p');
  DebugWrite('bogus ');
  DebugWrite(Kind);
  DebugWrite(' count (');
  DebugWriteDecimal(Received);
  DebugWrite(' > ');
  DebugWriteDecimal(Asked);
  DebugWriteLine(')');
  DebugEndMessage;
end;

procedure Report(Text: PChar; Value: QWord; After: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('9p');
  DebugWrite(Text);
  DebugWriteDecimal(Value);
  DebugWriteLine(After);
  DebugEndMessage;
end;

function AllocateNineFid(Client: PNinePClient; out Fid: LongWord): Boolean;
var
  Index: LongWord;
begin
  Fid := NineNoFid;
  Index := 0;
  while Index < MaximumNineFids do
  begin
    if Client^.Fids[Index shr 3] = $FF then
    begin
      Inc(Index, 8);
      Continue;
    end;
    if (Client^.Fids[Index shr 3] and (1 shl (Index and 7))) = 0 then
    begin
      Client^.Fids[Index shr 3] := Client^.Fids[Index shr 3] or (1 shl (Index and 7));
      Inc(Client^.FidCount);
      Fid := Index;
      Exit(True);
    end;
    Inc(Index);
  end;
  Result := False;
end;

procedure FreeNineFid(Client: PNinePClient; Fid: LongWord);
begin
  if Fid >= MaximumNineFids then
    Exit;
  if (Client^.Fids[Fid shr 3] and (1 shl (Fid and 7))) <> 0 then
  begin
    Client^.Fids[Fid shr 3] := Client^.Fids[Fid shr 3] and not (1 shl (Fid and 7));
    Dec(Client^.FidCount);
  end;
end;

{ --- One exchange ---------------------------------------------------------------- }

procedure Start(Client: PNinePClient; out Message: TNinePMessage; Kind: Byte; Tag: Word);
begin
  BeginNinePMessage(Message, Client^.Channel^.Request, Client^.MessageSize, Kind, Tag);
end;

{ p9_client_rpc: sends the message and opens the reply; 0 when it is
  the answer expected, the errno of an Rlerror, -EIO otherwise. }
function Exchange(Client: PNinePClient; var Message: TNinePMessage; out Reply: TNinePMessage): LongInt;
var
  Received: LongWord;
  Sent: Byte;
begin
  FillMemory(@Reply, SizeOf(Reply), 0);
  Reply.Failed := True;
  if not Client^.Connected then
    Exit(NineErrorIo);
  FinishNinePMessage(Message);
  if Message.Failed then
    Exit(NineErrorInvalid);
  Sent := Message.Kind;
  Inc(Client^.RequestCount);
  if not Client^.Channel^.Exchange(Client^.Channel, 0, Message.Size, Client^.MessageSize, Received) then
  begin
    Client^.Connected := False;
    Exit(NineErrorIo);
  end;
  { "requested packet size too big": what came must fit what was given. }
  if (Received > Client^.MessageSize) or not OpenNinePReply(Reply, Client^.Channel^.Reply, Received) then
    Exit(NineErrorIo);
  if Reply.Tag <> Message.Tag then
    Exit(NineErrorIo);
  if Reply.Kind = NineRlerror then
  begin
    Result := LongInt(TakeNineLong(Reply));
    if Reply.Failed or (Result <= 0) then
      Result := NineErrorIo;
    Exit;
  end;
  if Reply.Kind <> Sent + 1 then
    Exit(NineErrorIo);
  Result := 0;
end;

function Finish(var Reply: TNinePMessage): LongInt;
begin
  if Reply.Failed then
    Result := NineErrorIo
  else
    Result := 0;
end;

{ --- The session ----------------------------------------------------------------- }

function NegotiateVersion(Client: PNinePClient): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
  Size: LongWord;
  Version: array[0..31] of Char;
begin
  Start(Client, Message, NineTversion, NineNoTag);
  PutNineLong(Message, Client^.MessageSize);
  PutNineString(Message, '9P2000.L');
  Result := Exchange(Client, Message, Reply);
  if Result <> 0 then
    Exit;
  Size := TakeNineLong(Reply);
  TakeNineString(Reply, @Version[0], SizeOf(Version));
  if Reply.Failed then
    Exit(NineErrorIo);
  { Only 9P2000.L is spoken: "9P2000.u" and "9P2000" would need the
    other protocols' messages. }
  if not MemoryIsEqual(@Version[0], PChar('9P2000.L'), 8) then
  begin
    DebugBeginMessage;
    DebugWriteTag('9p');
    DebugWrite('server returned an unknown version: ');
    DebugWriteLine(@Version[0]);
    DebugEndMessage;
    Exit(NineErrorRemoteIo);
  end;
  if Size < NineMinimumMessageSize then
  begin
    Report('server returned a msize < 4096: ', Size, '');
    Exit(NineErrorRemoteIo);
  end;
  if Size < Client^.MessageSize then
    Client^.MessageSize := Size;
  Result := 0;
end;

function CreateNinePClient(Channel: PTransportChannel; RequestedSize: LongWord;
  out Client: PNinePClient): LongInt;
begin
  Client := AllocateZeroedKernelMemory(SizeOf(TNinePClient));
  if Client = nil then
    Exit(NineErrorNoMemory);
  Client^.Fids := AllocateZeroedKernelMemory(MaximumNineFids div 8);
  if Client^.Fids = nil then
  begin
    FreeKernelMemory(Client);
    Client := nil;
    Exit(NineErrorNoMemory);
  end;
  InitializeMutex(Client^.Lock);
  Client^.Channel := Channel;
  if RequestedSize = 0 then
    RequestedSize := NineDefaultMessageSize;
  Client^.MessageSize := RequestedSize;
  if Client^.MessageSize > Channel^.MaximumMessageSize then
  begin
    Client^.MessageSize := Channel^.MaximumMessageSize;
    DebugBeginMessage;
    DebugWriteTag('9p');
    DebugWrite('Limiting ''msize'' to ');
    DebugWriteDecimal(Client^.MessageSize);
    DebugWrite(' as this is the maximum supported by transport ');
    DebugWriteLine(@Channel^.Transport[0]);
    DebugEndMessage;
  end;
  if Client^.MessageSize < NineMinimumMessageSize then
  begin
    Report('Please specify a msize of at least 4k (', Client^.MessageSize, ')');
    Result := NineErrorInvalid;
  end
  else if not Channel^.Open(Channel, Client^.MessageSize) or (Channel^.BufferBytes < Client^.MessageSize) then
    Result := NineErrorNoMemory
  else
  begin
    Client^.Connected := True;
    Result := NegotiateVersion(Client);
  end;
  if Result <> 0 then
  begin
    FreeKernelMemory(Client^.Fids);
    FreeKernelMemory(Client);
    Client := nil;
  end;
end;

procedure DestroyNinePClient(Client: PNinePClient);
begin
  if Client = nil then
    Exit;
  FreeKernelMemory(Client^.Fids);
  FreeKernelMemory(Client);
end;

function NineIoSize(Client: PNinePClient; IoUnit: LongWord): LongWord;
begin
  Result := IoUnit;
  if (Result = 0) or (Result > Client^.MessageSize - NineIoHeaderBytes) then
    Result := Client^.MessageSize - NineIoHeaderBytes;
end;

{ --- The messages ---------------------------------------------------------------- }

function NineAttach(Client: PNinePClient; UserName, AttachName: PChar; NumericUser: LongWord;
  out Fid: LongWord; out Qid: TNinePQid): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
begin
  FillMemory(@Qid, SizeOf(Qid), 0);
  AcquireMutex(Client^.Lock);
  if not AllocateNineFid(Client, Fid) then
  begin
    ReleaseMutex(Client^.Lock);
    Exit(NineErrorNoMemory);
  end;
  { "ddss?u": fid, afid, uname, aname, n_uname. }
  Start(Client, Message, NineTattach, RequestTag);
  PutNineLong(Message, Fid);
  PutNineLong(Message, NineNoFid);
  PutNineString(Message, UserName);
  PutNineString(Message, AttachName);
  PutNineLong(Message, NumericUser);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    TakeNineQid(Reply, Qid);
    Result := Finish(Reply);
  end;
  if Result <> 0 then
  begin
    FreeNineFid(Client, Fid);
    Fid := NineNoFid;
  end;
  ReleaseMutex(Client^.Lock);
end;

function NineWalk(Client: PNinePClient; Fid: LongWord; Count: Integer; Names: PPChar;
  out NewFid: LongWord; out Qid: TNinePQid): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
  Index: Integer;
  Walked: Word;
  Last: TNinePQid;
begin
  FillMemory(@Qid, SizeOf(Qid), 0);
  NewFid := NineNoFid;
  if (Count < 0) or (Count > NineMaximumWalkNames) then
    Exit(NineErrorInvalid);
  AcquireMutex(Client^.Lock);
  if not AllocateNineFid(Client, NewFid) then
  begin
    ReleaseMutex(Client^.Lock);
    Exit(NineErrorNoMemory);
  end;
  { "ddT": fid, newfid, nwname, the names. }
  Start(Client, Message, NineTwalk, RequestTag);
  PutNineLong(Message, Fid);
  PutNineLong(Message, NewFid);
  PutNineWord(Message, Word(Count));
  for Index := 0 to Count - 1 do
    PutNineString(Message, Names[Index]);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    { "R": nwqid and the qids. }
    Walked := TakeNineWord(Reply);
    FillMemory(@Last, SizeOf(Last), 0);
    Index := 0;
    while (Index < Walked) and not Reply.Failed do
    begin
      TakeNineQid(Reply, Last);
      Inc(Index);
    end;
    Result := Finish(Reply);
    if (Result = 0) and (Walked <> Count) then
    begin
      { A partial walk made no fid on the server: nothing to clunk. }
      Result := NineErrorNotFound;
    end;
    if (Result = 0) and (Count > 0) then
      Qid := Last;
  end;
  if Result <> 0 then
  begin
    FreeNineFid(Client, NewFid);
    NewFid := NineNoFid;
  end;
  ReleaseMutex(Client^.Lock);
end;

function NineWalkName(Client: PNinePClient; Fid: LongWord; Name: PChar; out NewFid: LongWord;
  out Qid: TNinePQid): LongInt;
var
  Names: array[0..0] of PChar;
begin
  Names[0] := Name;
  Result := NineWalk(Client, Fid, 1, @Names[0], NewFid, Qid);
end;

function NineClone(Client: PNinePClient; Fid: LongWord; out NewFid: LongWord): LongInt;
var
  Qid: TNinePQid;
begin
  Result := NineWalk(Client, Fid, 0, nil, NewFid, Qid);
end;

{ A request whose reply carries nothing: Rclunk, Rlink, Rsetattr, ... }
function SimpleRequest(Client: PNinePClient; var Message: TNinePMessage): LongInt;
var
  Reply: TNinePMessage;
begin
  Result := Exchange(Client, Message, Reply);
end;

function NineClunk(Client: PNinePClient; Fid: LongWord): LongInt;
var
  Message: TNinePMessage;
begin
  if Fid = NineNoFid then
    Exit(0);
  AcquireMutex(Client^.Lock);
  Start(Client, Message, NineTclunk, RequestTag);
  PutNineLong(Message, Fid);
  Result := SimpleRequest(Client, Message);
  { p9_client_clunk: the fid is destroyed whatever came back. }
  FreeNineFid(Client, Fid);
  ReleaseMutex(Client^.Lock);
end;

function OpenReply(Client: PNinePClient; var Message: TNinePMessage; out Qid: TNinePQid;
  out IoUnit: LongWord): LongInt;
var
  Reply: TNinePMessage;
begin
  FillMemory(@Qid, SizeOf(Qid), 0);
  IoUnit := 0;
  Result := Exchange(Client, Message, Reply);
  if Result <> 0 then
    Exit;
  { "Qd": qid, iounit. }
  TakeNineQid(Reply, Qid);
  IoUnit := TakeNineLong(Reply);
  Result := Finish(Reply);
end;

function NineOpen(Client: PNinePClient; Fid: LongWord; Flags: LongWord; out Qid: TNinePQid;
  out IoUnit: LongWord): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dd": fid, mode & P9L_MODE_MASK. }
  Start(Client, Message, NineTlopen, RequestTag);
  PutNineLong(Message, Fid);
  PutNineLong(Message, Flags);
  Result := OpenReply(Client, Message, Qid, IoUnit);
  ReleaseMutex(Client^.Lock);
end;

function NineCreate(Client: PNinePClient; Fid: LongWord; Name: PChar; Flags, Mode, Gid: LongWord;
  out Qid: TNinePQid; out IoUnit: LongWord): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dsddg": fid, name, flags, mode, gid. }
  Start(Client, Message, NineTlcreate, RequestTag);
  PutNineLong(Message, Fid);
  PutNineString(Message, Name);
  PutNineLong(Message, Flags);
  PutNineLong(Message, Mode);
  PutNineLong(Message, Gid);
  Result := OpenReply(Client, Message, Qid, IoUnit);
  ReleaseMutex(Client^.Lock);
end;

function NineReadOnce(Client: PNinePClient; Fid, IoUnit: LongWord; Offset: QWord; Buffer: Pointer;
  Count: LongWord; out Done: LongWord): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
  Size: LongWord;
  Data: PByte;
  Received: LongWord;
begin
  Done := 0;
  Size := NineIoSize(Client, IoUnit);
  if Count < Size then
    Size := Count;
  AcquireMutex(Client^.Lock);
  { "dqd": fid, offset, count. }
  Start(Client, Message, NineTread, RequestTag);
  PutNineLong(Message, Fid);
  PutNineQuad(Message, Offset);
  PutNineLong(Message, Size);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    TakeNineData(Reply, Data, Received);
    Result := Finish(Reply);
    { "bogus RREAD count". }
    if (Result = 0) and (Received > Size) then
    begin
      ReportBogusCount('RREAD', Received, Size);
      Result := NineErrorIo;
    end;
    if Result = 0 then
    begin
      if Received > 0 then
        CopyMemory(Buffer, Data, Received);
      Done := Received;
    end;
  end;
  ReleaseMutex(Client^.Lock);
end;

function NineWriteOnce(Client: PNinePClient; Fid, IoUnit: LongWord; Offset: QWord; Buffer: Pointer;
  Count: LongWord; out Done: LongWord): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
  Size: LongWord;
  Written: LongWord;
begin
  Done := 0;
  Size := NineIoSize(Client, IoUnit);
  if Count < Size then
    Size := Count;
  AcquireMutex(Client^.Lock);
  { "dqV": fid, offset, count and the data. }
  Start(Client, Message, NineTwrite, RequestTag);
  PutNineLong(Message, Fid);
  PutNineQuad(Message, Offset);
  PutNineLong(Message, Size);
  PutNineBytes(Message, Buffer, Size);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    Written := TakeNineLong(Reply);
    Result := Finish(Reply);
    { p9_client_write: "bogus RWRITE count", -EIO. }
    if (Result = 0) and (Written > Size) then
    begin
      ReportBogusCount('RWRITE', Written, Size);
      Written := 0;
      Result := NineErrorIo;
    end;
    if Result = 0 then
      Done := Written;
  end;
  ReleaseMutex(Client^.Lock);
end;

function NineGetAttributes(Client: PNinePClient; Fid: LongWord; Mask: QWord;
  out Attributes: TNinePAttributes): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
begin
  FillMemory(@Attributes, SizeOf(Attributes), 0);
  AcquireMutex(Client^.Lock);
  { "dq": fid, request_mask. }
  Start(Client, Message, NineTgetattr, RequestTag);
  PutNineLong(Message, Fid);
  PutNineQuad(Message, Mask);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    TakeNineAttributes(Reply, Attributes);
    Result := Finish(Reply);
  end;
  ReleaseMutex(Client^.Lock);
end;

function NineSetAttributes(Client: PNinePClient; Fid: LongWord; const Attributes: TNinePSetAttributes): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dI". }
  Start(Client, Message, NineTsetattr, RequestTag);
  PutNineLong(Message, Fid);
  PutNineSetAttributes(Message, Attributes);
  Result := SimpleRequest(Client, Message);
  ReleaseMutex(Client^.Lock);
end;

function NineReadDirectory(Client: PNinePClient; Fid, IoUnit: LongWord; Offset: QWord; Buffer: Pointer;
  Count: LongWord; out Done: LongWord): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
  Size: LongWord;
  Data: PByte;
  Received: LongWord;
begin
  Done := 0;
  Size := IoUnit;
  if (Size = 0) or (Size > Client^.MessageSize - NineReadDirectoryHeaderBytes) then
    Size := Client^.MessageSize - NineReadDirectoryHeaderBytes;
  if Count < Size then
    Size := Count;
  AcquireMutex(Client^.Lock);
  { "dqd": fid, offset, count. }
  Start(Client, Message, NineTreaddir, RequestTag);
  PutNineLong(Message, Fid);
  PutNineQuad(Message, Offset);
  PutNineLong(Message, Size);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    TakeNineData(Reply, Data, Received);
    Result := Finish(Reply);
    if (Result = 0) and (Received > Size) then
    begin
      ReportBogusCount('RREADDIR', Received, Size);
      Result := NineErrorIo;
    end;
    if Result = 0 then
    begin
      if Received > 0 then
        CopyMemory(Buffer, Data, Received);
      Done := Received;
    end;
  end;
  ReleaseMutex(Client^.Lock);
end;

function QidReply(Client: PNinePClient; var Message: TNinePMessage; out Qid: TNinePQid): LongInt;
var
  Reply: TNinePMessage;
begin
  FillMemory(@Qid, SizeOf(Qid), 0);
  Result := Exchange(Client, Message, Reply);
  if Result <> 0 then
    Exit;
  TakeNineQid(Reply, Qid);
  Result := Finish(Reply);
end;

function NineMakeDirectory(Client: PNinePClient; Fid: LongWord; Name: PChar; Mode, Gid: LongWord;
  out Qid: TNinePQid): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dsdg": fid, name, mode, gid. }
  Start(Client, Message, NineTmkdir, RequestTag);
  PutNineLong(Message, Fid);
  PutNineString(Message, Name);
  PutNineLong(Message, Mode);
  PutNineLong(Message, Gid);
  Result := QidReply(Client, Message, Qid);
  ReleaseMutex(Client^.Lock);
end;

function NineMakeNode(Client: PNinePClient; Fid: LongWord; Name: PChar; Mode, Major, Minor, Gid: LongWord;
  out Qid: TNinePQid): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dsdddg": fid, name, mode, major, minor, gid. }
  Start(Client, Message, NineTmknod, RequestTag);
  PutNineLong(Message, Fid);
  PutNineString(Message, Name);
  PutNineLong(Message, Mode);
  PutNineLong(Message, Major);
  PutNineLong(Message, Minor);
  PutNineLong(Message, Gid);
  Result := QidReply(Client, Message, Qid);
  ReleaseMutex(Client^.Lock);
end;

function NineSymbolicLink(Client: PNinePClient; Fid: LongWord; Name, Target: PChar; Gid: LongWord;
  out Qid: TNinePQid): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dssg": fid, name, symtgt, gid. }
  Start(Client, Message, NineTsymlink, RequestTag);
  PutNineLong(Message, Fid);
  PutNineString(Message, Name);
  PutNineString(Message, Target);
  PutNineLong(Message, Gid);
  Result := QidReply(Client, Message, Qid);
  ReleaseMutex(Client^.Lock);
end;

function NineLink(Client: PNinePClient; DirectoryFid, Fid: LongWord; Name: PChar): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dds": dfid, oldfid, newname. }
  Start(Client, Message, NineTlink, RequestTag);
  PutNineLong(Message, DirectoryFid);
  PutNineLong(Message, Fid);
  PutNineString(Message, Name);
  Result := SimpleRequest(Client, Message);
  ReleaseMutex(Client^.Lock);
end;

function NineUnlinkAt(Client: PNinePClient; DirectoryFid: LongWord; Name: PChar; Flags: LongWord): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dsd": dfid, name, flags. }
  Start(Client, Message, NineTunlinkat, RequestTag);
  PutNineLong(Message, DirectoryFid);
  PutNineString(Message, Name);
  PutNineLong(Message, Flags);
  Result := SimpleRequest(Client, Message);
  ReleaseMutex(Client^.Lock);
end;

function NineRenameAt(Client: PNinePClient; OldDirectoryFid: LongWord; OldName: PChar;
  NewDirectoryFid: LongWord; NewName: PChar): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dsds": olddirfid, old_name, newdirfid, new_name. }
  Start(Client, Message, NineTrenameat, RequestTag);
  PutNineLong(Message, OldDirectoryFid);
  PutNineString(Message, OldName);
  PutNineLong(Message, NewDirectoryFid);
  PutNineString(Message, NewName);
  Result := SimpleRequest(Client, Message);
  ReleaseMutex(Client^.Lock);
end;

function NineRename(Client: PNinePClient; Fid, DirectoryFid: LongWord; Name: PChar): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dds": fid, newdirfid, name. }
  Start(Client, Message, NineTrename, RequestTag);
  PutNineLong(Message, Fid);
  PutNineLong(Message, DirectoryFid);
  PutNineString(Message, Name);
  Result := SimpleRequest(Client, Message);
  ReleaseMutex(Client^.Lock);
end;

function NineReadLink(Client: PNinePClient; Fid: LongWord; Target: PChar; Capacity: LongWord): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
begin
  if Capacity > 0 then
    Target[0] := #0;
  AcquireMutex(Client^.Lock);
  { "d"; the reply "s". }
  Start(Client, Message, NineTreadlink, RequestTag);
  PutNineLong(Message, Fid);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    TakeNineString(Reply, Target, Capacity);
    if Reply.Failed then
      Result := NineErrorNameTooLong;
  end;
  ReleaseMutex(Client^.Lock);
end;

function NineFsync(Client: PNinePClient; Fid: LongWord; DataOnly: Boolean): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dd": fid, datasync. }
  Start(Client, Message, NineTfsync, RequestTag);
  PutNineLong(Message, Fid);
  PutNineLong(Message, Ord(DataOnly));
  Result := SimpleRequest(Client, Message);
  ReleaseMutex(Client^.Lock);
end;

function NineStatfs(Client: PNinePClient; Fid: LongWord; out Status: TNinePFileSystemStatus): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
begin
  FillMemory(@Status, SizeOf(Status), 0);
  AcquireMutex(Client^.Lock);
  Start(Client, Message, NineTstatfs, RequestTag);
  PutNineLong(Message, Fid);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    { "ddqqqqqqd". }
    Status.Kind := TakeNineLong(Reply);
    Status.BlockSize := TakeNineLong(Reply);
    Status.Blocks := TakeNineQuad(Reply);
    Status.FreeBlocks := TakeNineQuad(Reply);
    Status.AvailableBlocks := TakeNineQuad(Reply);
    Status.Files := TakeNineQuad(Reply);
    Status.FreeFiles := TakeNineQuad(Reply);
    Status.FileSystemId := TakeNineQuad(Reply);
    Status.NameLength := TakeNineLong(Reply);
    Result := Finish(Reply);
  end;
  ReleaseMutex(Client^.Lock);
end;

function NineXattrWalk(Client: PNinePClient; Fid: LongWord; Name: PChar; out NewFid: LongWord;
  out Size: QWord): LongInt;
var
  Message: TNinePMessage;
  Reply: TNinePMessage;
begin
  Size := 0;
  AcquireMutex(Client^.Lock);
  if not AllocateNineFid(Client, NewFid) then
  begin
    ReleaseMutex(Client^.Lock);
    NewFid := NineNoFid;
    Exit(NineErrorNoMemory);
  end;
  { "dds": fid, attr_fid, attribute_name. }
  Start(Client, Message, NineTxattrwalk, RequestTag);
  PutNineLong(Message, Fid);
  PutNineLong(Message, NewFid);
  PutNineString(Message, Name);
  Result := Exchange(Client, Message, Reply);
  if Result = 0 then
  begin
    Size := TakeNineQuad(Reply);
    Result := Finish(Reply);
  end;
  if Result <> 0 then
  begin
    FreeNineFid(Client, NewFid);
    NewFid := NineNoFid;
  end;
  ReleaseMutex(Client^.Lock);
end;

function NineXattrCreate(Client: PNinePClient; Fid: LongWord; Name: PChar; Size: QWord;
  Flags: LongWord): LongInt;
var
  Message: TNinePMessage;
begin
  AcquireMutex(Client^.Lock);
  { "dsqd": fid, name, attr_size, flags. }
  Start(Client, Message, NineTxattrcreate, RequestTag);
  PutNineLong(Message, Fid);
  PutNineString(Message, Name);
  PutNineQuad(Message, Size);
  PutNineLong(Message, Flags);
  Result := SimpleRequest(Client, Message);
  ReleaseMutex(Client^.Lock);
end;

end.
