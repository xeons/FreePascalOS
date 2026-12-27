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
  FuseClientTest: the FUSE client (FileSystem.FuseClient) and the
  virtiofs file system (FileSystem.Fuse) driven against a scripted FUSE
  server on the host, built from Linux 7.3.7's include/uapi/linux/fuse.h
  (no virtiofsd: the server answers through a stand-in transport
  channel the way a virtio-fs device carries requests, FORGET on the
  high-priority queue without a reply).

  The server keeps a tree of nodes with lookup counts, open handles and
  extended attributes, and checks every request's header and argument
  sizes. Scripts make it answer ENOSYS, old minor versions, small
  max_write and max_pages, and broken replies (each of
  virtio_fs_verify_response's cases).
}
program FuseClientTest;

{$mode objfpc}{$H+}
{$pointermath on}

uses
  SysUtils,
  Runtime.Time,
  Memory.KernelHeap,
  FileSystem.Types,
  FileSystem.MountOptions,
  FileSystem.TransportChannels,
  FileSystem.FuseProtocol,
  FileSystem.FuseClient,
  FileSystem.Fuse,
  FileSystem.Volumes;

const
  ErrorNoSys = 38;
  ErrorRange = 34;
  ErrorNoData = 61;
  ErrorNotEmpty = 39;
  ErrorExists = 17;
  ErrorNotFound = 2;
  ServerRootId = FuseRootId;

type
  TCorruption = (CorruptNone, CorruptShort, CorruptLength, CorruptUnique, CorruptPositiveError,
    CorruptErrorTooLong, CorruptTooLong, CorruptTooShortFixed, CorruptBadDirent, CorruptSlashDirent,
    CorruptBadXattrList, CorruptWriteCount);

  TServerNode = record
    Id: QWord;
    Mode: LongWord;
    Uid, Gid: LongWord;
    Data: RawByteString;
    Target: RawByteString;
    Lookups: Int64;
    LinkCount: LongWord;
    XattrNames: array of RawByteString;
    XattrValues: array of RawByteString;
    Mtime: QWord;
    Atime: QWord;
  end;

  TServerEntry = record
    Parent: QWord;
    Name: RawByteString;
    Node: QWord;
  end;

  TLogged = record
    Opcode: LongWord;
    Queue: LongWord;
    NodeId: QWord;
    Unique: QWord;
    Length: LongWord;
    ReplyCapacity: LongWord;
    Body: RawByteString;
  end;

var
  Passed: Integer = 0;
  Failed: Integer = 0;
  Nodes: array of TServerNode;
  Entries: array of TServerEntry;
  Log: array of TLogged;
  NoSys: array[0..63] of Boolean;
  ServerMinor: LongWord = FuseKernelMinorVersion;
  ServerMajor: LongWord = FuseKernelVersion;
  ServerMaximumWrite: LongWord = 128 * 1024;
  ServerMaximumPages: Word = 64;
  ServerInitFlags: QWord = High(QWord);
  ServerInitError: LongInt = 0;
  Corruption: TCorruption = CorruptNone;
  CorruptOpcode: LongWord = 0;
  NextNodeId: QWord = 100;
  NextHandle: QWord = 5000;
  OpenHandles: array of QWord;
  ServerDestroyed: Boolean = False;
  Channel: TTransportChannel;
  ChannelBuffers: array[0..1] of Pointer;
  ChannelClosed: Boolean = False;

procedure Check(Condition: Boolean; const What: string);
begin
  if Condition then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', What);
  end;
end;

{ --- The server's tree ------------------------------------------------------------ }

function FindNode(Id: QWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Nodes) do
    if Nodes[Index].Id = Id then
      Exit(Index);
  Result := -1;
end;

function FindEntry(Parent: QWord; const Name: RawByteString): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Entries) do
    if (Entries[Index].Parent = Parent) and (Entries[Index].Name = Name) then
      Exit(Index);
  Result := -1;
end;

function AddNode(Mode: LongWord; const Data: RawByteString): QWord;
var
  Index: Integer;
begin
  Index := Length(Nodes);
  SetLength(Nodes, Index + 1);
  FillChar(Nodes[Index], SizeOf(TServerNode), 0);
  Nodes[Index].Id := NextNodeId;
  Inc(NextNodeId);
  Nodes[Index].Mode := Mode;
  Nodes[Index].Data := Data;
  Nodes[Index].LinkCount := 1;
  Nodes[Index].Mtime := 1700000000;
  Result := Nodes[Index].Id;
end;

procedure AddEntry(Parent: QWord; const Name: RawByteString; Node: QWord);
var
  Index: Integer;
begin
  Index := Length(Entries);
  SetLength(Entries, Index + 1);
  Entries[Index].Parent := Parent;
  Entries[Index].Name := Name;
  Entries[Index].Node := Node;
end;

procedure RemoveEntry(Index: Integer);
var
  Node: Integer;
begin
  Node := FindNode(Entries[Index].Node);
  if Node >= 0 then
    Dec(Nodes[Node].LinkCount);
  Entries[Index] := Entries[High(Entries)];
  SetLength(Entries, Length(Entries) - 1);
end;

function Make(Parent: QWord; const Name: RawByteString; Mode: LongWord; const Data: RawByteString): QWord;
begin
  Result := AddNode(Mode, Data);
  AddEntry(Parent, Name, Result);
end;

procedure ResetServer;
var
  Index: Integer;
begin
  SetLength(Nodes, 1);
  FillChar(Nodes[0], SizeOf(TServerNode), 0);
  Nodes[0].Id := ServerRootId;
  Nodes[0].Mode := FuseModeDirectory or $1ED;
  Nodes[0].LinkCount := 2;
  SetLength(Entries, 0);
  SetLength(Log, 0);
  SetLength(OpenHandles, 0);
  for Index := 0 to High(NoSys) do
    NoSys[Index] := False;
  ServerMinor := FuseKernelMinorVersion;
  ServerMajor := FuseKernelVersion;
  ServerMaximumWrite := 128 * 1024;
  ServerMaximumPages := 64;
  ServerInitFlags := High(QWord);
  ServerInitError := 0;
  Corruption := CorruptNone;
  ServerDestroyed := False;
  NextNodeId := 100;
end;

procedure FillAttr(Node: Integer; out Attr: TFuseAttr);
begin
  FillChar(Attr, SizeOf(Attr), 0);
  Attr.Ino := Nodes[Node].Id + 1000000;
  Attr.Mode := Nodes[Node].Mode;
  Attr.Uid := Nodes[Node].Uid;
  Attr.Gid := Nodes[Node].Gid;
  if (Nodes[Node].Mode and FuseModeTypeMask) = FuseModeSymbolicLink then
    Attr.Size := Length(Nodes[Node].Target)
  else
    Attr.Size := Length(Nodes[Node].Data);
  Attr.Blocks := (Attr.Size + 511) div 512;
  Attr.LinkCount := Nodes[Node].LinkCount;
  Attr.Mtime := Nodes[Node].Mtime;
  Attr.Atime := Nodes[Node].Atime;
  Attr.BlockSize := 4096;
end;

procedure FillEntry(Node: Integer; out Entry: TFuseEntryOut);
begin
  FillChar(Entry, SizeOf(Entry), 0);
  Entry.NodeId := Nodes[Node].Id;
  Entry.Generation := 1;
  Entry.EntryValid := 1;
  Entry.AttrValid := 1;
  FillAttr(Node, Entry.Attr);
  Inc(Nodes[Node].Lookups);
end;

function HandleIsOpen(Handle: QWord): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(OpenHandles) do
    if OpenHandles[Index] = Handle then
      Exit(True);
  Result := False;
end;

function NewHandle: QWord;
begin
  Inc(NextHandle);
  SetLength(OpenHandles, Length(OpenHandles) + 1);
  OpenHandles[High(OpenHandles)] := NextHandle;
  Result := NextHandle;
end;

procedure CloseHandle(Handle: QWord);
var
  Index: Integer;
begin
  for Index := 0 to High(OpenHandles) do
    if OpenHandles[Index] = Handle then
    begin
      OpenHandles[Index] := OpenHandles[High(OpenHandles)];
      SetLength(OpenHandles, Length(OpenHandles) - 1);
      Exit;
    end;
end;

function TotalLookups: Int64;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 1 to High(Nodes) do
    Inc(Result, Nodes[Index].Lookups);
end;

function CountOpcode(Opcode: LongWord): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Log) do
    if Log[Index].Opcode = Opcode then
      Inc(Result);
end;

function LastOf(Opcode: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := High(Log) downto 0 do
    if Log[Index].Opcode = Opcode then
      Exit(Index);
  Result := -1;
end;

{ --- The server's answers --------------------------------------------------------- }

var
  ReplyBody: RawByteString;
  ReplyError: LongInt;

procedure Answer(Data: Pointer; Size: LongWord);
begin
  SetLength(ReplyBody, Size);
  if Size > 0 then
    Move(Data^, ReplyBody[1], Size);
end;

procedure Fail(Error: LongInt);
begin
  ReplyError := -Error;
  ReplyBody := '';
end;

function NameAt(Body: PChar; Offset: Integer): RawByteString;
begin
  Result := RawByteString(PChar(Body + Offset));
end;

procedure ServeLookup(NodeId: QWord; Body: PChar);
var
  Index: Integer;
  Entry: TFuseEntryOut;
  Name: RawByteString;
begin
  Name := NameAt(Body, 0);
  if Name = 'negative' then
  begin
    { A zero node id: ENOENT with a timeout. }
    FillChar(Entry, SizeOf(Entry), 0);
    Entry.EntryValid := 5;
    Answer(@Entry, SizeOf(Entry));
    Exit;
  end;
  Index := FindEntry(NodeId, Name);
  if Index < 0 then
  begin
    Fail(ErrorNotFound);
    Exit;
  end;
  FillEntry(FindNode(Entries[Index].Node), Entry);
  if ServerMinor < 9 then
    Answer(@Entry, FuseCompatibleEntryOutSize)
  else
    Answer(@Entry, SizeOf(Entry));
end;

procedure ServeNewEntry(Parent: QWord; const Name: RawByteString; Mode: LongWord; const Target: RawByteString);
var
  Node: QWord;
  Entry: TFuseEntryOut;
begin
  if FindEntry(Parent, Name) >= 0 then
  begin
    Fail(ErrorExists);
    Exit;
  end;
  Node := Make(Parent, Name, Mode, '');
  Nodes[FindNode(Node)].Target := Target;
  FillEntry(FindNode(Node), Entry);
  if ServerMinor < 9 then
    Answer(@Entry, FuseCompatibleEntryOutSize)
  else
    Answer(@Entry, SizeOf(Entry));
end;

procedure ServeReaddir(NodeId: QWord; Body: PChar);
var
  Request: TFuseReadIn;
  Output: RawByteString;
  Index: Integer;
  Position: QWord;
  Dirent: TFuseDirent;
  Size: LongWord;
  Name: RawByteString;
  Padded: RawByteString;
  Kind: LongWord;
  Node: Integer;
begin
  Move(Body^, Request, SizeOf(Request));
  Output := '';
  Position := 0;
  { "." and ".." first, then the entries, d_off the next one's index. }
  for Index := -2 to High(Entries) do
  begin
    if Index >= 0 then
    begin
      if Entries[Index].Parent <> NodeId then
        Continue;
      Name := Entries[Index].Name;
      Node := FindNode(Entries[Index].Node);
      case Nodes[Node].Mode and FuseModeTypeMask of
        FuseModeDirectory: Kind := FuseDirectoryTypeDirectory;
        FuseModeSymbolicLink: Kind := FuseDirectoryTypeSymbolicLink;
      else
        Kind := FuseDirectoryTypeRegular;
      end;
    end
    else
    begin
      if Index = -2 then
        Name := '.'
      else
        Name := '..';
      Node := 0;
      Kind := FuseDirectoryTypeDirectory;
    end;
    Inc(Position);
    if Position <= Request.Offset then
      Continue;
    if (Corruption = CorruptBadDirent) and (Index >= 0) then
      Name := '';
    if (Corruption = CorruptSlashDirent) and (Index >= 0) then
      Name := 'a/b';
    Size := FuseDirentSize(Length(Name));
    if LongWord(Length(Output)) + Size > Request.Size then
      Break;
    FillChar(Dirent, SizeOf(Dirent), 0);
    Dirent.Ino := Nodes[Node].Id + 1000000;
    Dirent.Offset := Position;
    Dirent.NameLength := Length(Name);
    Dirent.Kind := Kind;
    SetLength(Padded, Size);
    FillChar(Padded[1], Size, 0);
    Move(Dirent, Padded[1], SizeOf(Dirent));
    if Length(Name) > 0 then
      Move(Name[1], Padded[1 + SizeOf(Dirent)], Length(Name));
    Output := Output + Padded;
  end;
  if Length(Output) > 0 then
    Answer(@Output[1], Length(Output))
  else
    Answer(nil, 0);
end;

procedure ServeXattr(Opcode: LongWord; NodeId: QWord; Body: PChar; BodyLength: LongWord);
var
  Node: Integer;
  SetIn: TFuseSetxattrIn;
  GetIn: TFuseGetxattrIn;
  GetOut: TFuseGetxattrOut;
  Name: RawByteString;
  Value: RawByteString;
  Index: Integer;
  Found: Integer;
  Offset: Integer;
  List: RawByteString;
begin
  Node := FindNode(NodeId);
  case Opcode of
    FuseOpcodeSetxattr:
    begin
      FillChar(SetIn, SizeOf(SetIn), 0);
      if BodyLength < SizeOf(TFuseSetxattrIn) then
        Exit;
      Move(Body^, SetIn, SizeOf(SetIn));
      { SETXATTR_EXT: the 16-byte fuse_setxattr_in. }
      Offset := SizeOf(TFuseSetxattrIn);
      Name := NameAt(Body, Offset);
      Inc(Offset, Length(Name) + 1);
      SetLength(Value, SetIn.Size);
      if SetIn.Size > 0 then
        Move(Body[Offset], Value[1], SetIn.Size);
      Found := -1;
      for Index := 0 to High(Nodes[Node].XattrNames) do
        if Nodes[Node].XattrNames[Index] = Name then
          Found := Index;
      if (Found >= 0) and ((SetIn.Flags and FuseXattrCreate) <> 0) then
      begin
        Fail(ErrorExists);
        Exit;
      end;
      if (Found < 0) and ((SetIn.Flags and FuseXattrReplace) <> 0) then
      begin
        Fail(ErrorNoData);
        Exit;
      end;
      if Found < 0 then
      begin
        Found := Length(Nodes[Node].XattrNames);
        SetLength(Nodes[Node].XattrNames, Found + 1);
        SetLength(Nodes[Node].XattrValues, Found + 1);
      end;
      Nodes[Node].XattrNames[Found] := Name;
      Nodes[Node].XattrValues[Found] := Value;
      Answer(nil, 0);
    end;
    FuseOpcodeGetxattr:
    begin
      Move(Body^, GetIn, SizeOf(GetIn));
      Name := NameAt(Body, SizeOf(GetIn));
      Found := -1;
      for Index := 0 to High(Nodes[Node].XattrNames) do
        if Nodes[Node].XattrNames[Index] = Name then
          Found := Index;
      if Found < 0 then
      begin
        Fail(ErrorNoData);
        Exit;
      end;
      Value := Nodes[Node].XattrValues[Found];
      if GetIn.Size = 0 then
      begin
        FillChar(GetOut, SizeOf(GetOut), 0);
        GetOut.Size := Length(Value);
        Answer(@GetOut, SizeOf(GetOut));
      end
      else if LongWord(Length(Value)) > GetIn.Size then
        Fail(ErrorRange)
      else if Length(Value) > 0 then
        Answer(@Value[1], Length(Value))
      else
        Answer(nil, 0);
    end;
    FuseOpcodeListxattr:
    begin
      Move(Body^, GetIn, SizeOf(GetIn));
      List := '';
      for Index := 0 to High(Nodes[Node].XattrNames) do
        List := List + Nodes[Node].XattrNames[Index] + #0;
      if Corruption = CorruptBadXattrList then
        List := List + 'unended';
      if GetIn.Size = 0 then
      begin
        FillChar(GetOut, SizeOf(GetOut), 0);
        GetOut.Size := Length(List);
        Answer(@GetOut, SizeOf(GetOut));
      end
      else if LongWord(Length(List)) > GetIn.Size then
        Fail(ErrorRange)
      else if Length(List) > 0 then
        Answer(@List[1], Length(List))
      else
        Answer(nil, 0);
    end;
    FuseOpcodeRemovexattr:
    begin
      Name := NameAt(Body, 0);
      for Index := 0 to High(Nodes[Node].XattrNames) do
        if Nodes[Node].XattrNames[Index] = Name then
        begin
          Nodes[Node].XattrNames[Index] := Nodes[Node].XattrNames[High(Nodes[Node].XattrNames)];
          Nodes[Node].XattrValues[Index] := Nodes[Node].XattrValues[High(Nodes[Node].XattrValues)];
          SetLength(Nodes[Node].XattrNames, Length(Nodes[Node].XattrNames) - 1);
          SetLength(Nodes[Node].XattrValues, Length(Nodes[Node].XattrValues) - 1);
          Answer(nil, 0);
          Exit;
        end;
      Fail(ErrorNoData);
    end;
  end;
end;

procedure Serve(Header: PFuseInHeader; Body: PChar; BodyLength: LongWord);
var
  Node: Integer;
  Index: Integer;
  InitIn: TFuseInitIn;
  InitOut: TFuseInitOut;
  AttrOut: TFuseAttrOut;
  SetIn: TFuseSetattrIn;
  OpenOut: TFuseOpenOut;
  ReadIn: TFuseReadIn;
  WriteIn: TFuseWriteIn;
  WriteOut: TFuseWriteOut;
  CreateIn: TFuseCreateIn;
  MkdirIn: TFuseMkdirIn;
  MknodIn: TFuseMknodIn;
  RenameIn: TFuseRenameIn;
  LinkIn: TFuseLinkIn;
  ReleaseIn: TFuseReleaseIn;
  Statfs: TFuseKstatfs;
  Name: RawByteString;
  NewName: RawByteString;
  Chunk: RawByteString;
  Offset: Integer;
  Entry: TFuseEntryOut;
  CreateOut: packed record
    Entry: TFuseEntryOut;
    Open: TFuseOpenOut;
  end;
  WriteInSize: LongWord;
  Child: QWord;
begin
  ReplyError := 0;
  ReplyBody := '';
  if (Header^.Opcode < 64) and NoSys[Header^.Opcode] then
  begin
    Fail(ErrorNoSys);
    Exit;
  end;
  Node := FindNode(Header^.NodeId);
  case Header^.Opcode of
    FuseOpcodeInit:
    begin
      Move(Body^, InitIn, SizeOf(InitIn));
      if ServerInitError <> 0 then
      begin
        Fail(ServerInitError);
        Exit;
      end;
      FillChar(InitOut, SizeOf(InitOut), 0);
      InitOut.Major := ServerMajor;
      InitOut.Minor := ServerMinor;
      InitOut.MaximumReadahead := InitIn.MaximumReadahead;
      InitOut.Flags := InitIn.Flags and LongWord(ServerInitFlags);
      InitOut.Flags2 := InitIn.Flags2 and LongWord(ServerInitFlags shr 32);
      InitOut.MaximumWrite := ServerMaximumWrite;
      InitOut.TimeGranularity := 1000;
      InitOut.MaximumPages := ServerMaximumPages;
      Answer(@InitOut, SizeOf(InitOut));
    end;
    FuseOpcodeDestroy:
    begin
      ServerDestroyed := True;
      Answer(nil, 0);
    end;
    FuseOpcodeLookup:
      ServeLookup(Header^.NodeId, Body);
    FuseOpcodeGetattr:
    begin
      if Node < 0 then
      begin
        Fail(ErrorNotFound);
        Exit;
      end;
      FillChar(AttrOut, SizeOf(AttrOut), 0);
      AttrOut.AttrValid := 1;
      FillAttr(Node, AttrOut.Attr);
      if ServerMinor < 9 then
        Answer(@AttrOut, FuseCompatibleAttrOutSize)
      else
        Answer(@AttrOut, SizeOf(AttrOut));
    end;
    FuseOpcodeSetattr:
    begin
      Move(Body^, SetIn, SizeOf(SetIn));
      if (SetIn.Valid and FuseAttributeMode) <> 0 then
        Nodes[Node].Mode := SetIn.Mode;
      if (SetIn.Valid and FuseAttributeUid) <> 0 then
        Nodes[Node].Uid := SetIn.Uid;
      if (SetIn.Valid and FuseAttributeGid) <> 0 then
        Nodes[Node].Gid := SetIn.Gid;
      if (SetIn.Valid and FuseAttributeSize) <> 0 then
      begin
        Chunk := Nodes[Node].Data;
        SetLength(Chunk, SetIn.Size);
        if SetIn.Size > QWord(Length(Nodes[Node].Data)) then
          FillChar(Chunk[Length(Nodes[Node].Data) + 1], SetIn.Size - QWord(Length(Nodes[Node].Data)), 0);
        Nodes[Node].Data := Chunk;
      end;
      if (SetIn.Valid and FuseAttributeMtime) <> 0 then
      begin
        if (SetIn.Valid and FuseAttributeMtimeNow) <> 0 then
          Nodes[Node].Mtime := 1800000000
        else
          Nodes[Node].Mtime := SetIn.Mtime;
      end;
      if (SetIn.Valid and FuseAttributeAtime) <> 0 then
        Nodes[Node].Atime := SetIn.Atime;
      FillChar(AttrOut, SizeOf(AttrOut), 0);
      FillAttr(Node, AttrOut.Attr);
      Answer(@AttrOut, SizeOf(AttrOut));
    end;
    FuseOpcodeReadlink:
      Answer(@Nodes[Node].Target[1], Length(Nodes[Node].Target));
    FuseOpcodeSymlink:
    begin
      Name := NameAt(Body, 0);
      NewName := NameAt(Body, Length(Name) + 1);
      ServeNewEntry(Header^.NodeId, Name, FuseModeSymbolicLink or $1FF, NewName);
    end;
    FuseOpcodeMknod:
    begin
      FillChar(MknodIn, SizeOf(MknodIn), 0);
      if ServerMinor < 12 then
      begin
        Move(Body^, MknodIn, FuseCompatibleMknodInSize);
        Offset := FuseCompatibleMknodInSize;
      end
      else
      begin
        Move(Body^, MknodIn, SizeOf(MknodIn));
        Offset := SizeOf(MknodIn);
      end;
      ServeNewEntry(Header^.NodeId, NameAt(Body, Offset), MknodIn.Mode, '');
    end;
    FuseOpcodeMkdir:
    begin
      Move(Body^, MkdirIn, SizeOf(MkdirIn));
      ServeNewEntry(Header^.NodeId, NameAt(Body, SizeOf(MkdirIn)), MkdirIn.Mode or FuseModeDirectory, '');
    end;
    FuseOpcodeUnlink, FuseOpcodeRmdir:
    begin
      Index := FindEntry(Header^.NodeId, NameAt(Body, 0));
      if Index < 0 then
      begin
        Fail(ErrorNotFound);
        Exit;
      end;
      if Header^.Opcode = FuseOpcodeRmdir then
      begin
        Child := Entries[Index].Node;
        for Offset := 0 to High(Entries) do
          if Entries[Offset].Parent = Child then
          begin
            Fail(ErrorNotEmpty);
            Exit;
          end;
      end;
      RemoveEntry(Index);
      Answer(nil, 0);
    end;
    FuseOpcodeRename:
    begin
      Move(Body^, RenameIn, SizeOf(RenameIn));
      Name := NameAt(Body, SizeOf(RenameIn));
      NewName := NameAt(Body, SizeOf(RenameIn) + Length(Name) + 1);
      Index := FindEntry(Header^.NodeId, Name);
      if Index < 0 then
      begin
        Fail(ErrorNotFound);
        Exit;
      end;
      Offset := FindEntry(RenameIn.NewDirectory, NewName);
      if Offset >= 0 then
      begin
        RemoveEntry(Offset);
        Index := FindEntry(Header^.NodeId, Name);
      end;
      Entries[Index].Parent := RenameIn.NewDirectory;
      Entries[Index].Name := NewName;
      Answer(nil, 0);
    end;
    FuseOpcodeLink:
    begin
      Move(Body^, LinkIn, SizeOf(LinkIn));
      Name := NameAt(Body, SizeOf(LinkIn));
      Index := FindNode(LinkIn.OldNodeId);
      AddEntry(Header^.NodeId, Name, LinkIn.OldNodeId);
      Inc(Nodes[Index].LinkCount);
      FillEntry(Index, Entry);
      Answer(@Entry, SizeOf(Entry));
    end;
    FuseOpcodeOpen, FuseOpcodeOpendir:
    begin
      FillChar(OpenOut, SizeOf(OpenOut), 0);
      OpenOut.FileHandle := NewHandle;
      Answer(@OpenOut, SizeOf(OpenOut));
    end;
    FuseOpcodeRelease, FuseOpcodeReleasedir:
    begin
      Move(Body^, ReleaseIn, SizeOf(ReleaseIn));
      CloseHandle(ReleaseIn.FileHandle);
      Answer(nil, 0);
    end;
    FuseOpcodeRead:
    begin
      Move(Body^, ReadIn, SizeOf(ReadIn));
      Chunk := Copy(Nodes[Node].Data, ReadIn.Offset + 1, ReadIn.Size);
      if Length(Chunk) > 0 then
        Answer(@Chunk[1], Length(Chunk))
      else
        Answer(nil, 0);
    end;
    FuseOpcodeWrite:
    begin
      if ServerMinor < 9 then
        WriteInSize := FuseCompatibleWriteInSize
      else
        WriteInSize := SizeOf(TFuseWriteIn);
      FillChar(WriteIn, SizeOf(WriteIn), 0);
      Move(Body^, WriteIn, WriteInSize);
      Chunk := Nodes[Node].Data;
      if WriteIn.Offset + WriteIn.Size > QWord(Length(Chunk)) then
        SetLength(Chunk, WriteIn.Offset + WriteIn.Size);
      Move(Body[WriteInSize], Chunk[WriteIn.Offset + 1], WriteIn.Size);
      Nodes[Node].Data := Chunk;
      FillChar(WriteOut, SizeOf(WriteOut), 0);
      WriteOut.Size := WriteIn.Size;
      if Corruption = CorruptWriteCount then
        WriteOut.Size := WriteIn.Size + 1;
      Answer(@WriteOut, SizeOf(WriteOut));
    end;
    FuseOpcodeStatfs:
    begin
      FillChar(Statfs, SizeOf(Statfs), 0);
      Statfs.Blocks := 1000;
      Statfs.FreeBlocks := 600;
      Statfs.AvailableBlocks := 500;
      Statfs.BlockSize := 4096;
      Statfs.FragmentSize := 4096;
      Statfs.NameLength := 255;
      if ServerMinor < 4 then
        Answer(@Statfs, FuseCompatibleStatfsSize)
      else
        Answer(@Statfs, SizeOf(Statfs));
    end;
    FuseOpcodeCreate:
    begin
      FillChar(CreateIn, SizeOf(CreateIn), 0);
      if ServerMinor < 12 then
      begin
        Move(Body^, CreateIn, SizeOf(TFuseOpenIn));
        Offset := SizeOf(TFuseOpenIn);
      end
      else
      begin
        Move(Body^, CreateIn, SizeOf(CreateIn));
        Offset := SizeOf(CreateIn);
      end;
      Name := NameAt(Body, Offset);
      if FindEntry(Header^.NodeId, Name) >= 0 then
      begin
        Fail(ErrorExists);
        Exit;
      end;
      Child := Make(Header^.NodeId, Name, CreateIn.Mode, '');
      FillChar(CreateOut, SizeOf(CreateOut), 0);
      FillEntry(FindNode(Child), CreateOut.Entry);
      CreateOut.Open.FileHandle := NewHandle;
      Answer(@CreateOut, SizeOf(CreateOut));
    end;
    FuseOpcodeReaddir:
      ServeReaddir(Header^.NodeId, Body);
    FuseOpcodeFlush, FuseOpcodeFsync, FuseOpcodeFsyncdir, FuseOpcodeSyncfs:
      Answer(nil, 0);
    FuseOpcodeSetxattr, FuseOpcodeGetxattr, FuseOpcodeListxattr, FuseOpcodeRemovexattr:
      ServeXattr(Header^.Opcode, Header^.NodeId, Body, BodyLength);
  else
    Fail(ErrorNoSys);
  end;
end;

{ --- The stand-in channel --------------------------------------------------------- }

function OpenStandIn(Channel: PTransportChannel; MessageSize: LongWord): Boolean;
begin
  ChannelBuffers[0] := AllocMem(MessageSize);
  ChannelBuffers[1] := AllocMem(MessageSize);
  Channel^.Request := ChannelBuffers[0];
  Channel^.Reply := ChannelBuffers[1];
  Channel^.BufferBytes := MessageSize;
  ChannelClosed := False;
  Result := True;
end;

procedure CloseStandIn(Channel: PTransportChannel);
begin
  FreeMem(ChannelBuffers[0]);
  FreeMem(ChannelBuffers[1]);
  ChannelBuffers[0] := nil;
  ChannelBuffers[1] := nil;
  Channel^.Request := nil;
  Channel^.Reply := nil;
  ChannelClosed := True;
end;

function ExchangeStandIn(Channel: PTransportChannel; Queue, RequestBytes, ReplyCapacity: LongWord;
  out ReplyBytes: LongWord): Boolean;
var
  Header: PFuseInHeader;
  Logged: TLogged;
  Out: PFuseOutHeader;
  Forget: TFuseForgetIn;
  Node: Integer;
  Total: LongWord;
begin
  ReplyBytes := 0;
  Header := PFuseInHeader(Channel^.Request);
  Logged.Opcode := Header^.Opcode;
  Logged.Queue := Queue;
  Logged.NodeId := Header^.NodeId;
  Logged.Unique := Header^.Unique;
  Logged.Length := Header^.Length;
  Logged.ReplyCapacity := ReplyCapacity;
  SetLength(Logged.Body, RequestBytes - SizeOf(TFuseInHeader));
  if RequestBytes > SizeOf(TFuseInHeader) then
    Move(PByte(Channel^.Request)[SizeOf(TFuseInHeader)], Logged.Body[1], RequestBytes - SizeOf(TFuseInHeader));
  SetLength(Log, Length(Log) + 1);
  Log[High(Log)] := Logged;
  Check(Header^.Length = RequestBytes, 'every request''s len is its size');
  if Queue = FuseQueueHighPriority then
  begin
    Check((Header^.Opcode = FuseOpcodeForget) and (ReplyCapacity = 0), 'the high-priority queue carries FORGET only, without a reply');
    Move(PByte(Channel^.Request)[SizeOf(TFuseInHeader)], Forget, SizeOf(Forget));
    Node := FindNode(Header^.NodeId);
    if Node >= 0 then
      Dec(Nodes[Node].Lookups, Forget.LookupCount);
    Exit(True);
  end;
  Serve(Header, PChar(Channel^.Request) + SizeOf(TFuseInHeader), RequestBytes - SizeOf(TFuseInHeader));
  Out := PFuseOutHeader(Channel^.Reply);
  Total := SizeOf(TFuseOutHeader) + Length(ReplyBody);
  if Total > ReplyCapacity then
    Total := ReplyCapacity;
  Out^.Length := Total;
  Out^.Error := ReplyError;
  Out^.Unique := Header^.Unique;
  if Total > SizeOf(TFuseOutHeader) then
    Move(ReplyBody[1], PByte(Channel^.Reply)[SizeOf(TFuseOutHeader)], Total - SizeOf(TFuseOutHeader));
  if (Corruption <> CorruptNone) and ((CorruptOpcode = 0) or (CorruptOpcode = Header^.Opcode)) then
    case Corruption of
      CorruptShort: Total := 8;
      CorruptLength: Out^.Length := Total + 8;
      CorruptUnique: Out^.Unique := Header^.Unique + 2;
      CorruptPositiveError: Out^.Error := 5;
      CorruptErrorTooLong:
      begin
        Out^.Error := -5;
        Total := SizeOf(TFuseOutHeader) + 8;
        Out^.Length := Total;
      end;
      CorruptTooLong:
      begin
        Total := Total + 8;
        Out^.Length := Total;
      end;
      CorruptTooShortFixed:
      begin
        Total := Total - 8;
        Out^.Length := Total;
      end;
    end;
  ReplyBytes := Total;
  Result := True;
end;

procedure SetUpChannel(const Tag: string);
begin
  FillChar(Channel, SizeOf(Channel), 0);
  Channel.Kind := ChannelKindFuse;
  StrPLCopy(@Channel.Tag[0], Tag, High(Channel.Tag));
  StrPLCopy(@Channel.Transport[0], 'virtio', High(Channel.Transport));
  { A queue of 128: (128 - 4) pages and a header page. }
  Channel.MaximumMessageSize := (128 - FuseHeaderOverhead + 1) * 4096;
  Channel.RequestQueueCount := 1;
  Channel.Open := @OpenStandIn;
  Channel.Exchange := @ExchangeStandIn;
  Channel.Close := @CloseStandIn;
  Check(RegisterTransportChannel(@Channel), 'the stand-in channel registers');
end;

{ --- Helpers on the mounted volume ------------------------------------------------ }

function Mount(const Options: string; out Error: LongInt): PVolume;
var
  MountOptions: TMountOptions;
  Text: array[0..255] of Char;
begin
  SetDefaultMountOptions(MountOptions);
  StrPLCopy(@Text[0], Options, High(Text));
  Result := MountVirtioFsVolume('testtag', @Text[0], MountOptions, Error);
end;

function LookupPath(Volume: PVolume; const Name: string; out Node: PNode): TFileSystemStatus;
begin
  Result := Volume^.Driver^.Lookup(Volume^.RootNode, PChar(Name), Node);
end;

procedure Release(Volume: PVolume; Node: PNode);
begin
  if Node <> nil then
    Volume^.Driver^.ReleaseNode(Node);
end;

function Pattern(Size: Integer; Seed: Integer): RawByteString;
var
  Index: Integer;
begin
  SetLength(Result, Size);
  for Index := 1 to Size do
    Result[Index] := Char((Index * 31 + Seed) and $FF);
end;

{ --- The scenarios ---------------------------------------------------------------- }

procedure TestLayouts;
begin
  Check(SizeOf(TFuseInHeader) = 40, 'fuse_in_header is 40 bytes');
  Check(SizeOf(TFuseOutHeader) = 16, 'fuse_out_header is 16 bytes');
  Check(SizeOf(TFuseAttr) = 88, 'fuse_attr is 88 bytes');
  Check(SizeOf(TFuseEntryOut) = 128, 'fuse_entry_out is 128 bytes');
  Check(SizeOf(TFuseAttrOut) = 104, 'fuse_attr_out is 104 bytes');
  Check(SizeOf(TFuseGetattrIn) = 16, 'fuse_getattr_in is 16 bytes');
  Check(SizeOf(TFuseSetattrIn) = 88, 'fuse_setattr_in is 88 bytes');
  Check(SizeOf(TFuseInitIn) = 64, 'fuse_init_in is 64 bytes');
  Check(SizeOf(TFuseInitOut) = 64, 'fuse_init_out is 64 bytes');
  Check(SizeOf(TFuseKstatfs) = 80, 'fuse_kstatfs is 80 bytes');
  Check(SizeOf(TFuseReadIn) = 40, 'fuse_read_in is 40 bytes');
  Check(SizeOf(TFuseWriteIn) = 40, 'fuse_write_in is 40 bytes');
  Check(SizeOf(TFuseWriteOut) = 8, 'fuse_write_out is 8 bytes');
  Check(SizeOf(TFuseOpenIn) = 8, 'fuse_open_in is 8 bytes');
  Check(SizeOf(TFuseOpenOut) = 16, 'fuse_open_out is 16 bytes');
  Check(SizeOf(TFuseCreateIn) = 16, 'fuse_create_in is 16 bytes');
  Check(SizeOf(TFuseReleaseIn) = 24, 'fuse_release_in is 24 bytes');
  Check(SizeOf(TFuseFlushIn) = 24, 'fuse_flush_in is 24 bytes');
  Check(SizeOf(TFuseFsyncIn) = 16, 'fuse_fsync_in is 16 bytes');
  Check(SizeOf(TFuseMknodIn) = 16, 'fuse_mknod_in is 16 bytes');
  Check(SizeOf(TFuseMkdirIn) = 8, 'fuse_mkdir_in is 8 bytes');
  Check(SizeOf(TFuseRename2In) = 16, 'fuse_rename2_in is 16 bytes');
  Check(SizeOf(TFuseSetxattrIn) = 16, 'fuse_setxattr_in is 16 bytes');
  Check(SizeOf(TFuseGetxattrIn) = 8, 'fuse_getxattr_in is 8 bytes');
  Check(SizeOf(TFuseDirent) = 24, 'fuse_dirent''s name is at 24');
  Check(FuseDirentSize(1) = 32, 'FUSE_DIRENT_SIZE rounds to 8 bytes');
  Check(FuseDirentSize(8) = 32, 'FUSE_DIRENT_SIZE of an 8-byte name');
end;

procedure TestMountAndInit;
var
  Volume: PVolume;
  Error: LongInt;
  InitIn: TFuseInitIn;
  Index: Integer;
  Session: PFuseSession;
  Free: QWord;
begin
  ResetServer;
  Volume := Mount('', Error);
  Check((Volume <> nil) and (Error = 0), 'mount -t virtiofs testtag');
  if Volume = nil then
    Exit;
  Check(Log[0].Opcode = FuseOpcodeInit, 'FUSE_INIT comes first');
  Check(Log[0].Unique = 2, 'the first unique is 2 (FUSE_REQ_ID_STEP)');
  Check(Log[0].NodeId = 0, 'FUSE_INIT has node id 0');
  Move(Log[0].Body[1], InitIn, SizeOf(InitIn));
  Check((InitIn.Major = 7) and (InitIn.Minor = 46), 'FUSE_INIT says 7.46');
  Check(InitIn.MaximumReadahead = 131072, 'max_readahead is 32 pages');
  Check(QWord(InitIn.Flags) or (QWord(InitIn.Flags2) shl 32) = FuseRequestedFlags, 'FUSE_INIT''s flags and flags2');
  Check((InitIn.Flags and FuseInitExtended) <> 0, 'FUSE_INIT_EXT is asked for');
  Check((InitIn.Flags and FuseWritebackCache) = 0, 'no writeback cache is asked for');
  for Index := 1 to High(Log) do
    Check(Log[Index].Unique = Log[Index - 1].Unique + 2, 'uniques count up by 2');
  Check(Log[1].Opcode = FuseOpcodeGetattr, 'the root''s attributes next');
  Check(Log[1].NodeId = FuseRootId, 'the root is FUSE_ROOT_ID');
  Session := nil;
  if Volume^.DriverData <> nil then
    Session := PPointer(Volume^.DriverData)^;
  Check((Session <> nil) and (Session^.MaximumWrite = 128 * 1024), 'max_write from the reply');
  Check((Session <> nil) and (Session^.MaximumPages = 64), 'max_pages from the reply (FUSE_MAX_PAGES)');
  Check((Session <> nil) and (Session^.MaximumPagesLimit = 124), 'max_pages_limit: queue size less FUSE_HEADER_OVERHEAD');
  Check((Session <> nil) and (Session^.NameMaximum = FuseNameMaximum), 'name_max is FUSE_NAME_MAX past one page');
  Check((Session <> nil) and (Session^.TimeGranularity = 1000), 'time_gran from the reply');
  Check(StrComp(@Volume^.TypeName[0], 'virtiofs') = 0, 'the volume''s type is virtiofs');
  Check(StrComp(@Volume^.Source[0], 'testtag') = 0, 'the volume''s source is the tag');
  Check(Volume^.TotalBytes = 1000 * 4096, 'statfs: blocks of frsize');
  Check((Volume^.Driver^.GetFreeSpace(Volume, Free) = StatusSuccess) and (Free = 500 * 4096),
    'free space is bavail of frsize');
  Check(TransportChannelInUse(@Channel), 'the channel is claimed while mounted');
  Check(Mount('', Error) = nil, 'a second mount of the tag');
  Check(Error = FuseErrorBusy, 'a second mount is EBUSY');
  UnmountStandInVolume(Volume);
  Check(ServerDestroyed, 'FUSE_DESTROY at unmount');
  Check(Log[High(Log)].Opcode = FuseOpcodeDestroy, 'FUSE_DESTROY is the last request');
  Check(ChannelClosed, 'the channel''s buffers go at unmount');
  Check(not TransportChannelInUse(@Channel), 'the channel is free again');
end;

procedure TestOptions;
var
  Volume: PVolume;
  Error: LongInt;
  MountOptions: TMountOptions;
begin
  ResetServer;
  Check((Mount('dax', Error) = nil) and (Error = FuseErrorInvalid), 'dax is refused without a DAX window');
  Check((Mount('dax=always', Error) = nil) and (Error = FuseErrorInvalid), 'dax=always is refused');
  Check((Mount('cache=loose', Error) = nil) and (Error = FuseErrorInvalid), 'an unknown option is EINVAL');
  Check(Length(Log) = 0, 'refused options send nothing');
  Volume := Mount('dax=never', Error);
  Check(Volume <> nil, 'dax=never mounts');
  if Volume <> nil then
    UnmountStandInVolume(Volume);
  Volume := Mount('dax=inode', Error);
  Check(Volume <> nil, 'dax=inode mounts');
  if Volume <> nil then
    UnmountStandInVolume(Volume);
  SetDefaultMountOptions(MountOptions);
  Check((MountVirtioFsVolume('nosuchtag', nil, MountOptions, Error) = nil) and (Error = FuseErrorInvalid),
    'a tag no device has is EINVAL ("tag <...> not found")');
  Check((MountVirtioFsVolume('', nil, MountOptions, Error) = nil) and (Error = FuseErrorInvalid),
    'no source is EINVAL');
end;

procedure TestInitFailures;
var
  Volume: PVolume;
  Error: LongInt;
begin
  ResetServer;
  ServerMajor := 8;
  Volume := Mount('', Error);
  Check(Volume = nil, 'a server of major 8 fails the mount');
  Check(not TransportChannelInUse(@Channel), 'a failed mount gives the channel back');
  Check(ChannelClosed, 'and closes it');
  Check(CountOpcode(FuseOpcodeGetattr) = 0, 'nothing is sent after a failed FUSE_INIT');
  ResetServer;
  ServerInitError := 71;
  Volume := Mount('', Error);
  Check((Volume = nil) and (Error = 71), 'an error to FUSE_INIT fails the mount with it');
end;

procedure TestFiles;
var
  Volume: PVolume;
  Error: LongInt;
  Node: PNode;
  Second: PNode;
  Created: PNode;
  Buffer: RawByteString;
  Done: QWord;
  Large: RawByteString;
  Index: Integer;
  ReadIn: TFuseReadIn;
  Biggest: LongWord;
  Requests: Integer;
  Changes: TAttributeChanges;
  Target: array[0..255] of Char;
  CreateIn: TFuseCreateIn;
  HardLinked: PNode;
  Server: Integer;
  Count: Integer;
  Synced: Boolean;
begin
  ResetServer;
  Make(ServerRootId, 'hello.txt', FuseModeRegular or $1A4, 'hello from the server'#10);
  Large := Pattern(1000000, 7);
  Make(ServerRootId, 'large.bin', FuseModeRegular or $1A4, Large);
  Make(ServerRootId, 'folder', FuseModeDirectory or $1ED, '');
  ServerMaximumPages := 16;
  ServerMaximumWrite := 48 * 1024;
  Volume := Mount('', Error);
  Check(Volume <> nil, 'mounted for the file scenarios');
  if Volume = nil then
    Exit;
  { Lookups. }
  Check(LookupPath(Volume, 'hello.txt', Node) = StatusSuccess, 'LOOKUP of a file');
  Check((Node <> nil) and (Node^.Information.SizeInBytes = 22) and (Node^.Information.Kind = NodeKindFile),
    'its attributes');
  Check((Node <> nil) and (Node^.Information.NodeNumber = 100 + 1000000), 'its node number is attr.ino');
  Check(LookupPath(Volume, 'missing', Second) = StatusNotFound, 'LOOKUP of a missing name: ENOENT');
  Check(LookupPath(Volume, 'negative', Second) = StatusNotFound, 'a zero node id is ENOENT');
  Count := Length(Log);
  Check(LookupPath(Volume, StringOfChar('n', 4096), Second) = StatusNameTooLong, 'a name past name_max');
  Check(Length(Log) = Count, 'no request for a name past name_max');
  { Reads, in max_pages pieces. }
  SetLength(Buffer, 22);
  Check((Volume^.Driver^.ReadFile(Node, 0, @Buffer[1], 22, Done) = StatusSuccess) and (Done = 22) and
    (Buffer = 'hello from the server'#10), 'READ of a small file');
  Check(CountOpcode(FuseOpcodeOpen) = 1, 'the file was opened (FUSE_OPEN)');
  Index := LastOf(FuseOpcodeOpen);
  Check((Index >= 0) and (PLongWord(@Log[Index].Body[1])^ = (FuseOpenReadWrite or FuseOpenLargeFile)),
    'FUSE_OPEN with O_RDWR | O_LARGEFILE');
  Release(Volume, Node);
  Check(CountOpcode(FuseOpcodeFlush) = 1, 'FLUSH when the node goes');
  Check(CountOpcode(FuseOpcodeRelease) = 1, 'RELEASE when the node goes');
  Check(Length(OpenHandles) = 0, 'no handle is left open');
  Check(Nodes[FindNode(100)].Lookups = 0, 'FORGET gave the lookup back');
  Check(LookupPath(Volume, 'large.bin', Node) = StatusSuccess, 'LOOKUP of the large file');
  SetLength(Buffer, Length(Large));
  Requests := CountOpcode(FuseOpcodeRead);
  Check((Volume^.Driver^.ReadFile(Node, 0, @Buffer[1], Length(Large), Done) = StatusSuccess) and
    (Done = QWord(Length(Large))) and (Buffer = Large), 'a 1 MB file reads whole');
  Biggest := 0;
  for Index := 0 to High(Log) do
    if Log[Index].Opcode = FuseOpcodeRead then
    begin
      Move(Log[Index].Body[1], ReadIn, SizeOf(ReadIn));
      if ReadIn.Size > Biggest then
        Biggest := ReadIn.Size;
    end;
  Check(Biggest = 16 * 4096, 'READ is max_pages pages at most');
  Check(CountOpcode(FuseOpcodeRead) - Requests = (Length(Large) + 65535) div 65536, 'READs in max_pages pieces');
  { Writes, in max_write pieces. }
  Large := Pattern(300000, 3);
  Requests := CountOpcode(FuseOpcodeWrite);
  Check((Volume^.Driver^.WriteFile(Node, 0, @Large[1], Length(Large), Done) = StatusSuccess) and
    (Done = QWord(Length(Large))), 'WRITE of 300000 bytes');
  Check(CountOpcode(FuseOpcodeWrite) - Requests = (300000 + 49151) div 49152, 'WRITEs in max_write pieces');
  Check(Copy(Nodes[FindNode(101)].Data, 1, 300000) = Large, 'the server has what was written');
  Check(Node^.Information.SizeInBytes = 1000000, 'the size is the server''s after the write');
  { Truncation and attributes. }
  Check(Volume^.Driver^.SetFileSize(Node, 1234) = StatusSuccess, 'SETATTR of the size');
  Check((Length(Nodes[FindNode(101)].Data) = 1234) and (Node^.Information.SizeInBytes = 1234), 'the file is 1234 bytes');
  Index := LastOf(FuseOpcodeSetattr);
  Check((Index >= 0) and ((PLongWord(@Log[Index].Body[1])^ and (FuseAttributeSize or FuseAttributeFileHandle)) =
    (FuseAttributeSize or FuseAttributeFileHandle)), 'FATTR_SIZE with FATTR_FH on an open file');
  FillChar(Changes, SizeOf(Changes), 0);
  Changes.Fields := AttributeChangeMode or AttributeChangeOwner or AttributeChangeGroup or
    AttributeChangeModificationTime;
  Changes.Mode := $180;
  Changes.OwnerId := 1000;
  Changes.GroupId := 100;
  Changes.ModificationTime := TUnixTime(1650000000);
  Check(Volume^.Driver^.SetAttributes(Node, Changes) = StatusSuccess, 'SETATTR of mode, owner, group and mtime');
  Server := FindNode(101);
  Check((Nodes[Server].Mode = FuseModeRegular or $180) and (Nodes[Server].Uid = 1000) and (Nodes[Server].Gid = 100) and
    (Nodes[Server].Mtime = 1650000000), 'the server took them');
  Check((Node^.Information.Mode = $180) and (Node^.Information.OwnerId = 1000), 'the node shows them');
  Changes.Fields := AttributeChangeModificationTime;
  Changes.TimesAreNow := True;
  Volume^.Driver^.SetAttributes(Node, Changes);
  Index := LastOf(FuseOpcodeSetattr);
  Check((PLongWord(@Log[Index].Body[1])^ and FuseAttributeMtimeNow) <> 0, 'touch: FATTR_MTIME_NOW');
  Check(Volume^.Driver^.SyncNode(Node, False, Synced) = StatusSuccess, 'FSYNC of the open file');
  Check(CountOpcode(FuseOpcodeFsync) = 1, 'FUSE_FSYNC was sent');
  Check(Volume^.Driver^.Sync(Volume) = StatusSuccess, 'SYNCFS');
  Check(CountOpcode(FuseOpcodeSyncfs) = 1, 'FUSE_SYNCFS was sent');
  { The cache: a second lookup of a held node adds its count. }
  Check(LookupPath(Volume, 'large.bin', Second) = StatusSuccess, 'a second LOOKUP of the held node');
  Volume^.Driver^.UpdateCachedNode(Node, Second);
  Requests := CountOpcode(FuseOpcodeForget);
  Release(Volume, Second);
  Check(CountOpcode(FuseOpcodeForget) = Requests, 'the duplicate goes without a FORGET');
  Check(Nodes[FindNode(101)].Lookups = 2, 'the server counts two lookups');
  Release(Volume, Node);
  Check(Nodes[FindNode(101)].Lookups = 0, 'one FORGET gives both back');
  Index := LastOf(FuseOpcodeForget);
  Check((Index >= 0) and (PQWord(@Log[Index].Body[1])^ = 2) and (Log[Index].Queue = FuseQueueHighPriority),
    'FORGET with nlookup 2 on hiprio');
  { Creation. }
  Check(Volume^.Driver^.CreateNode(Volume^.RootNode, 'made.txt', NodeKindFile, nil, Created) = StatusSuccess,
    'CREATE of a file');
  Index := LastOf(FuseOpcodeCreate);
  Move(Log[Index].Body[1], CreateIn, SizeOf(CreateIn));
  Check(CreateIn.Flags = (FuseOpenCreate or FuseOpenExclusive or FuseOpenReadWrite or FuseOpenLargeFile),
    'CREATE with O_CREAT | O_EXCL | O_RDWR | O_LARGEFILE');
  Check(CreateIn.Mode = (FuseModeRegular or $1A4), 'CREATE''s mode');
  Requests := CountOpcode(FuseOpcodeOpen);
  Volume^.Driver^.WriteFile(Created, 0, PChar('created'), 7, Done);
  Check(CountOpcode(FuseOpcodeOpen) = Requests, 'CREATE''s handle is used for the write');
  Check(Nodes[FindNode(Entries[FindEntry(ServerRootId, 'made.txt')].Node)].Data = 'created', 'the new file has its data');
  Check(Volume^.Driver^.CreateNode(Volume^.RootNode, 'made.txt', NodeKindFile, nil, Second) = StatusAlreadyExists,
    'CREATE of a name there: EEXIST');
  { Hard links. }
  Check(Volume^.Driver^.CreateHardLink(Volume^.RootNode, 'hard.txt', Created) = StatusSuccess, 'LINK');
  Check(Created^.Information.LinkCount = 2, 'the link count is 2');
  Release(Volume, Created);
  Server := FindNode(Entries[FindEntry(ServerRootId, 'made.txt')].Node);
  Check(Nodes[Server].Lookups = 0, 'CREATE''s and LINK''s lookups both given back');
  { Directories and links. }
  Check(Volume^.Driver^.CreateNode(Volume^.RootNode, 'dir', NodeKindDirectory, nil, Created) = StatusSuccess, 'MKDIR');
  Check(Created^.Information.Kind = NodeKindDirectory, 'a directory came');
  Check(Volume^.Driver^.CreateNode(Created, 'inner', NodeKindFile, nil, Second) = StatusSuccess, 'a file in it');
  Release(Volume, Second);
  Check(Volume^.Driver^.RemoveNode(Volume^.RootNode, 'dir', Created) = StatusDirectoryNotEmpty, 'RMDIR of a full one: ENOTEMPTY');
  Check(LookupPath(Volume, 'folder', Second) = StatusSuccess, 'LOOKUP of a folder');
  Check(LookupPath(Volume, 'hard.txt', HardLinked) = StatusSuccess, 'LOOKUP of the hard link');
  Check(Volume^.Driver^.RenameNode(Volume^.RootNode, 'hard.txt', HardLinked, Second, 'moved.txt') = StatusSuccess,
    'RENAME across folders');
  Index := LastOf(FuseOpcodeRename);
  Check((Index >= 0) and (PQWord(@Log[Index].Body[1])^ = Second^.Information.NodeNumber - 1000000),
    'fuse_rename_in''s newdir');
  Release(Volume, HardLinked);
  Check((FindEntry(Second^.Information.NodeNumber - 1000000, 'moved.txt') >= 0) and (FindEntry(ServerRootId, 'hard.txt') < 0),
    'the server moved it');
  Release(Volume, Second);
  Check(Volume^.Driver^.CreateNode(Volume^.RootNode, 'link', NodeKindSymbolicLink, 'hello.txt', Second) = StatusSuccess,
    'SYMLINK');
  FillChar(Target, SizeOf(Target), 0);
  Check((Volume^.Driver^.ReadSymbolicLink(Second, @Target[0], SizeOf(Target)) = StatusSuccess) and
    (StrComp(@Target[0], 'hello.txt') = 0), 'READLINK');
  Release(Volume, Second);
  Check(Volume^.Driver^.CreateNode(Volume^.RootNode, 'pipe', NodeKindFifo, nil, Second) = StatusSuccess, 'MKNOD of a fifo');
  Index := LastOf(FuseOpcodeMknod);
  Check(PLongWord(@Log[Index].Body[1])^ = (FuseModeFifo or $1A4), 'MKNOD''s mode');
  Check(Volume^.Driver^.RemoveNode(Volume^.RootNode, 'pipe', Second) = StatusSuccess, 'UNLINK');
  Release(Volume, Second);
  Check(LookupPath(Volume, 'made.txt', HardLinked) = StatusSuccess, 'the created file again');
  Check(Volume^.Driver^.RemoveOpenNode(Volume^.RootNode, 'made.txt', HardLinked) = StatusSuccess, 'UNLINK of an open one');
  Check(HardLinked^.Information.LinkCount = 1, 'one link left');
  Release(Volume, HardLinked);
  Release(Volume, Created);
  UnmountStandInVolume(Volume);
  Check(TotalLookups = 0, 'every lookup was given back by unmount');
  Check(Length(OpenHandles) = 0, 'every handle was released');
end;

procedure TestDirectories;
var
  Volume: PVolume;
  Error: LongInt;
  Folder: QWord;
  Node: PNode;
  Cursor: TDirectoryCursor;
  Entry: TDirectoryEntry;
  Seen: Integer;
  Index: Integer;
  Names: array of Boolean;
  Status: TFileSystemStatus;
  Dots: Boolean;
begin
  ResetServer;
  Folder := Make(ServerRootId, 'many', FuseModeDirectory or $1ED, '');
  for Index := 0 to 999 do
    Make(Folder, Format('entry-with-a-longer-name-%.4d', [Index]), FuseModeRegular or $1A4, 'x');
  Volume := Mount('', Error);
  if Volume = nil then
    Exit;
  Check(LookupPath(Volume, 'many', Node) = StatusSuccess, 'LOOKUP of the folder of 1000');
  SetLength(Names, 1000);
  FillChar(Cursor, SizeOf(Cursor), 0);
  Seen := 0;
  Dots := False;
  repeat
    Status := Volume^.Driver^.ReadDirectory(Node, Cursor, Entry);
    if Status <> StatusSuccess then
      Break;
    if (StrComp(@Entry.Name[0], '.') = 0) or (StrComp(@Entry.Name[0], '..') = 0) then
      Dots := True;
    Index := StrToIntDef(Copy(StrPas(@Entry.Name[0]), 26, 4), -1);
    if (Index >= 0) and (Index < 1000) then
    begin
      if Names[Index] then
        Check(False, 'an entry seen twice');
      Names[Index] := True;
    end;
    Inc(Seen);
  until False;
  Check(Status = StatusEndOfDirectory, 'the listing ends');
  Check(Seen = 1000, 'all 1000 entries, once each');
  Check(not Dots, '"." and ".." are left out');
  Check(CountOpcode(FuseOpcodeReaddir) > 2, 'the listing took several READDIRs');
  Check(CountOpcode(FuseOpcodeOpendir) = 1, 'OPENDIR once');
  Release(Volume, Node);
  Check(CountOpcode(FuseOpcodeReleasedir) = 1, 'RELEASEDIR when the node goes');
  Check(CountOpcode(FuseOpcodeFlush) = 0, 'no FLUSH for a directory');
  Corruption := CorruptBadDirent;
  Check(LookupPath(Volume, 'many', Node) = StatusSuccess, 'the folder again');
  FillChar(Cursor, SizeOf(Cursor), 0);
  Status := Volume^.Driver^.ReadDirectory(Node, Cursor, Entry);
  while Status = StatusSuccess do
    Status := Volume^.Driver^.ReadDirectory(Node, Cursor, Entry);
  Check(Status = StatusIoError, 'a dirent with no name is EIO');
  Release(Volume, Node);
  Corruption := CorruptSlashDirent;
  Check(LookupPath(Volume, 'many', Node) = StatusSuccess, 'the folder once more');
  FillChar(Cursor, SizeOf(Cursor), 0);
  Status := Volume^.Driver^.ReadDirectory(Node, Cursor, Entry);
  while Status = StatusSuccess do
    Status := Volume^.Driver^.ReadDirectory(Node, Cursor, Entry);
  Check(Status = StatusIoError, 'a dirent with a ''/'' is EIO');
  Release(Volume, Node);
  Corruption := CorruptNone;
  UnmountStandInVolume(Volume);
  Check(TotalLookups = 0, 'the listings left no lookups');
end;

procedure TestExtendedAttributes;
var
  Volume: PVolume;
  Error: LongInt;
  Node: PNode;
  Value: array[0..63] of Char;
  Size: LongWord;
  Index: Integer;
  Requests: Integer;
begin
  ResetServer;
  Make(ServerRootId, 'x', FuseModeRegular or $1A4, 'x');
  Volume := Mount('', Error);
  if Volume = nil then
    Exit;
  LookupPath(Volume, 'x', Node);
  Check(Volume^.Driver^.SetExtendedAttribute(Node, 'user.one', PChar('first'), 5, ExtendedAttributeCreate) =
    StatusSuccess, 'SETXATTR with XATTR_CREATE');
  Index := LastOf(FuseOpcodeSetxattr);
  Check((PLongWord(@Log[Index].Body[1])^ = 5) and (PLongWord(@Log[Index].Body[5])^ = FuseXattrCreate),
    'fuse_setxattr_in: size and XATTR_CREATE');
  Check(Length(Log[Index].Body) = 16 + 9 + 5, 'the 16-byte fuse_setxattr_in (FUSE_SETXATTR_EXT), name, value');
  Check(Volume^.Driver^.SetExtendedAttribute(Node, 'user.one', PChar('again'), 5, ExtendedAttributeCreate) =
    StatusAlreadyExists, 'a second XATTR_CREATE: EEXIST');
  Check(Volume^.Driver^.SetExtendedAttribute(Node, 'user.none', PChar('v'), 1, ExtendedAttributeReplace) =
    StatusNotFound, 'XATTR_REPLACE of a missing one: ENODATA');
  Check((Volume^.Driver^.GetExtendedAttribute(Node, 'user.one', nil, 0, Size) = StatusSuccess) and (Size = 5),
    'GETXATTR of size 0 gives the size');
  FillChar(Value, SizeOf(Value), 0);
  Check((Volume^.Driver^.GetExtendedAttribute(Node, 'user.one', @Value[0], SizeOf(Value), Size) = StatusSuccess) and
    (Size = 5) and (StrComp(@Value[0], 'first') = 0), 'GETXATTR of the value');
  Check(Volume^.Driver^.GetExtendedAttribute(Node, 'user.one', @Value[0], 2, Size) = StatusNoSpace,
    'a buffer too small: ERANGE');
  Volume^.Driver^.SetExtendedAttribute(Node, 'user.two', PChar('2'), 1, 0);
  FillChar(Value, SizeOf(Value), 0);
  Check((Volume^.Driver^.ListExtendedAttributes(Node, @Value[0], SizeOf(Value), Size) = StatusSuccess) and
    (Size = 18) and (StrComp(@Value[0], 'user.one') = 0) and (StrComp(@Value[9], 'user.two') = 0), 'LISTXATTR');
  Check((Volume^.Driver^.ListExtendedAttributes(Node, nil, 0, Size) = StatusSuccess) and (Size = 18),
    'LISTXATTR of size 0 gives the size');
  Corruption := CorruptBadXattrList;
  Check(Volume^.Driver^.ListExtendedAttributes(Node, @Value[0], SizeOf(Value), Size) = StatusIoError,
    'a list with an unended name is EIO (fuse_verify_xattr_list)');
  Corruption := CorruptNone;
  Check(Volume^.Driver^.SetExtendedAttribute(Node, 'user.two', nil, 0, 0) = StatusSuccess, 'REMOVEXATTR');
  Check(Volume^.Driver^.GetExtendedAttribute(Node, 'user.two', @Value[0], SizeOf(Value), Size) = StatusNotFound,
    'the removed one is ENODATA');
  NoSys[FuseOpcodeGetxattr] := True;
  Check(Volume^.Driver^.GetExtendedAttribute(Node, 'user.one', @Value[0], SizeOf(Value), Size) = StatusUnsupported,
    'GETXATTR''s ENOSYS is EOPNOTSUPP');
  Requests := CountOpcode(FuseOpcodeGetxattr);
  Volume^.Driver^.GetExtendedAttribute(Node, 'user.one', @Value[0], SizeOf(Value), Size);
  Check(CountOpcode(FuseOpcodeGetxattr) = Requests, 'no_getxattr: not asked again');
  Release(Volume, Node);
  UnmountStandInVolume(Volume);
end;

procedure TestFallbacks;
var
  Volume: PVolume;
  Error: LongInt;
  Node: PNode;
  Created: PNode;
  Done: QWord;
  Buffer: array[0..15] of Char;
begin
  { No CREATE: MKNOD, then OPEN for the write; no OPEN: handle 0. }
  ResetServer;
  NoSys[FuseOpcodeCreate] := True;
  NoSys[FuseOpcodeOpen] := True;
  NoSys[FuseOpcodeFlush] := True;
  Make(ServerRootId, 'plain', FuseModeRegular or $1A4, 'plain data');
  Volume := Mount('', Error);
  if Volume = nil then
    Exit;
  Check(Volume^.Driver^.CreateNode(Volume^.RootNode, 'one', NodeKindFile, nil, Created) = StatusSuccess,
    'without CREATE a file is made');
  Check((CountOpcode(FuseOpcodeCreate) = 1) and (CountOpcode(FuseOpcodeMknod) = 1), 'CREATE''s ENOSYS, then MKNOD');
  Release(Volume, Created);
  Volume^.Driver^.CreateNode(Volume^.RootNode, 'two', NodeKindFile, nil, Created);
  Check((CountOpcode(FuseOpcodeCreate) = 1) and (CountOpcode(FuseOpcodeMknod) = 2), 'no_create: MKNOD straight away');
  Release(Volume, Created);
  LookupPath(Volume, 'plain', Node);
  FillChar(Buffer, SizeOf(Buffer), 0);
  Check((Volume^.Driver^.ReadFile(Node, 0, @Buffer[0], 10, Done) = StatusSuccess) and (StrComp(@Buffer[0], 'plain data') = 0),
    'no_open: the read goes with handle 0');
  Check(PQWord(@Log[LastOf(FuseOpcodeRead)].Body[1])^ = 0, 'READ''s fh is 0');
  Release(Volume, Node);
  Check(CountOpcode(FuseOpcodeRelease) = 0, 'no_open: no RELEASE');
  Check(CountOpcode(FuseOpcodeFlush) = 1, 'FLUSH''s ENOSYS once');
  LookupPath(Volume, 'plain', Node);
  Volume^.Driver^.ReadFile(Node, 0, @Buffer[0], 10, Done);
  Release(Volume, Node);
  Check(CountOpcode(FuseOpcodeFlush) = 1, 'no_flush: not sent again');
  UnmountStandInVolume(Volume);
end;

procedure TestCompatibility;
var
  Volume: PVolume;
  Error: LongInt;
  Node: PNode;
  Created: PNode;
  Done: QWord;
begin
  { A 7.8 server: the compat sizes. }
  ResetServer;
  ServerMinor := 8;
  Make(ServerRootId, 'old', FuseModeRegular or $1A4, 'old');
  Volume := Mount('', Error);
  Check(Volume <> nil, 'a 7.8 server mounts');
  if Volume = nil then
    Exit;
  Check(LookupPath(Volume, 'old', Node) = StatusSuccess, 'LOOKUP with a 120-byte fuse_entry_out');
  Check(Volume^.Driver^.WriteFile(Node, 0, PChar('new'), 3, Done) = StatusSuccess, 'WRITE with a 24-byte fuse_write_in');
  Check(Length(Log[LastOf(FuseOpcodeWrite)].Body) = 24 + 3, 'fuse_write_in is FUSE_COMPAT_WRITE_IN_SIZE');
  Check(Nodes[FindNode(100)].Data = 'new', 'the old server took the write');
  Check(Volume^.Driver^.CreateNode(Volume^.RootNode, 'fifo', NodeKindFifo, nil, Created) = StatusSuccess, 'MKNOD before 7.12');
  Check(Length(Log[LastOf(FuseOpcodeMknod)].Body) = 8 + 5, 'fuse_mknod_in is FUSE_COMPAT_MKNOD_IN_SIZE');
  Release(Volume, Created);
  Check(Volume^.Driver^.CreateNode(Volume^.RootNode, 'file', NodeKindFile, nil, Created) = StatusSuccess, 'CREATE before 7.12');
  Check(Length(Log[LastOf(FuseOpcodeCreate)].Body) = 8 + 5, 'CREATE carries fuse_open_in');
  Release(Volume, Created);
  Release(Volume, Node);
  UnmountStandInVolume(Volume);
  { One page a request: name_max stays FUSE_NAME_LOW_MAX. }
  ResetServer;
  ServerMaximumPages := 1;
  Volume := Mount('', Error);
  if Volume <> nil then
  begin
    Check(PFuseSession(PPointer(Volume^.DriverData)^)^.NameMaximum = FuseNameLowMaximum, 'max_pages 1: name_max 1024');
    UnmountStandInVolume(Volume);
  end;
  { No FUSE_MAX_PAGES: the default 32 pages. }
  ResetServer;
  ServerInitFlags := High(QWord) xor QWord(FuseMaximumPages);
  Volume := Mount('', Error);
  if Volume <> nil then
  begin
    Check(PFuseSession(PPointer(Volume^.DriverData)^)^.MaximumPages = FuseDefaultMaximumPages,
      'without FUSE_MAX_PAGES max_pages is 32');
    UnmountStandInVolume(Volume);
  end;
end;

procedure TestBrokenReplies;
const
  Kinds: array[0..6] of TCorruption = (CorruptShort, CorruptLength, CorruptUnique, CorruptPositiveError,
    CorruptErrorTooLong, CorruptTooLong, CorruptTooShortFixed);
  Problems: array[0..6] of string = ('response too short', 'oh.len mismatch', 'oh.unique mismatch',
    'invalid error value', 'error response too long', 'invalid response length', 'invalid response length');
var
  Volume: PVolume;
  Error: LongInt;
  Node: PNode;
  Index: Integer;
  Session: PFuseSession;
  Done: QWord;
  Status: TFileSystemStatus;
begin
  ResetServer;
  Make(ServerRootId, 'target', FuseModeRegular or $1A4, 'data');
  Volume := Mount('', Error);
  if Volume = nil then
    Exit;
  Session := PPointer(Volume^.DriverData)^;
  for Index := 0 to High(Kinds) do
  begin
    Corruption := Kinds[Index];
    CorruptOpcode := FuseOpcodeLookup;
    Session^.LastProblem := nil;
    Status := LookupPath(Volume, 'target', Node);
    Check(Status = StatusIoError, 'a broken reply is EIO: ' + Problems[Index]);
    Check((Session^.LastProblem <> nil) and (StrPas(Session^.LastProblem) = Problems[Index]),
      'virtio_fs_verify_response says ' + Problems[Index]);
    if Status = StatusSuccess then
      Release(Volume, Node);
  end;
  Corruption := CorruptWriteCount;
  CorruptOpcode := 0;
  Check(LookupPath(Volume, 'target', Node) = StatusSuccess, 'replies are good again');
  Check(Volume^.Driver^.WriteFile(Node, 0, PChar('more'), 4, Done) = StatusIoError, 'a WRITE count past the request is EIO');
  Corruption := CorruptNone;
  Release(Volume, Node);
  UnmountStandInVolume(Volume);
end;

var
  Baseline: Integer;
begin
  InitializeTransportChannels;
  SetUpChannel('testtag');
  Baseline := LiveKernelBlocks;
  TestLayouts;
  TestMountAndInit;
  TestOptions;
  TestInitFailures;
  TestFiles;
  TestDirectories;
  TestExtendedAttributes;
  TestFallbacks;
  TestCompatibility;
  TestBrokenReplies;
  Check(LiveKernelBlocks = Baseline, 'nothing is left on the kernel heap');
  Check(CheckKernelHeap('FuseClientTest') = 0, 'no block was written past its end');
  if Failed > 0 then
  begin
    WriteLn('FUSE CLIENT TEST FAILED: ', Failed, ' of ', Passed + Failed, ' checks');
    Halt(1);
  end;
  WriteLn('FUSE CLIENT TEST PASSED: ', Passed, ' checks');
end.
