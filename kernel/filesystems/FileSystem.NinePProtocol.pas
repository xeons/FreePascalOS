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
  The 9P2000.L wire format (Linux 7.3.7's net/9p/protocol.c and
  include/net/9p/9p.h): messages are size[4] type[1] tag[2] followed by
  the fields of their type, every number little-endian, a string a
  length[2] and its bytes (no terminator), a qid type[1] version[4]
  path[8].

  TNinePMessage is a buffer being written (Put*, between
  BeginNinePMessage and FinishNinePMessage, which fills in the size, as
  p9pdu_prepare and p9pdu_finalize) or read (OpenNinePReply, then
  Take*, as p9pdu_readf). A field that does not fit sets Failed and
  every later Put or Take does nothing (Linux's -EFAULT), so a caller
  checks once at the end.

  Plain Pascal (no kernel units), so the host tests build it too.
}
unit FileSystem.NinePProtocol;

{$mode objfpc}
{$pointermath on}

interface

const
  { enum p9_msg_t (9P2000.L's messages and the base protocol's). }
  NineTlerror = 6;
  NineRlerror = 7;
  NineTstatfs = 8;
  NineRstatfs = 9;
  NineTlopen = 12;
  NineRlopen = 13;
  NineTlcreate = 14;
  NineRlcreate = 15;
  NineTsymlink = 16;
  NineRsymlink = 17;
  NineTmknod = 18;
  NineRmknod = 19;
  NineTrename = 20;
  NineRrename = 21;
  NineTreadlink = 22;
  NineRreadlink = 23;
  NineTgetattr = 24;
  NineRgetattr = 25;
  NineTsetattr = 26;
  NineRsetattr = 27;
  NineTxattrwalk = 30;
  NineRxattrwalk = 31;
  NineTxattrcreate = 32;
  NineRxattrcreate = 33;
  NineTreaddir = 40;
  NineRreaddir = 41;
  NineTfsync = 50;
  NineRfsync = 51;
  NineTlock = 52;
  NineRlock = 53;
  NineTgetlock = 54;
  NineRgetlock = 55;
  NineTlink = 70;
  NineRlink = 71;
  NineTmkdir = 72;
  NineRmkdir = 73;
  NineTrenameat = 74;
  NineRrenameat = 75;
  NineTunlinkat = 76;
  NineRunlinkat = 77;
  NineTversion = 100;
  NineRversion = 101;
  NineTauth = 102;
  NineRauth = 103;
  NineTattach = 104;
  NineRattach = 105;
  NineTerror = 106;
  NineRerror = 107;
  NineTflush = 108;
  NineRflush = 109;
  NineTwalk = 110;
  NineRwalk = 111;
  NineTread = 116;
  NineRread = 117;
  NineTwrite = 118;
  NineRwrite = 119;
  NineTclunk = 120;
  NineRclunk = 121;
  NineTremove = 122;
  NineRremove = 123;

  { P9_NOTAG, P9_NOFID, P9_MAXWELEM. }
  NineNoTag = $FFFF;
  NineNoFid = $FFFFFFFF;
  NineMaximumWalkNames = 16;
  { P9_HDRSZ, P9_IOHDRSZ, P9_READDIRHDRSZ, P9_ERRMAX. }
  NineHeaderBytes = 7;
  NineIoHeaderBytes = 24;
  NineReadDirectoryHeaderBytes = 24;
  NineErrorMaximum = 128;
  { INVALID_UID and INVALID_GID as 'u' and 'g' write them. }
  NineInvalidId = $FFFFFFFF;

  { The 9P2000.L open flags (P9_DOTL_*): Linux's O_* values. }
  NineOpenReadOnly = $0;
  NineOpenWriteOnly = $1;
  NineOpenReadWrite = $2;
  NineOpenCreate = $40;       { 00000100 }
  NineOpenExclusive = $80;    { 00000200 }
  NineOpenTruncate = $200;    { 00001000 }
  NineOpenAppend = $400;      { 00002000 }
  NineOpenDirectory = $10000; { 00200000 }
  NineOpenNoFollow = $20000;  { 00400000 }
  NineOpenLargeFile = $8000;  { 00100000 }

  { P9_DOTL_AT_REMOVEDIR. }
  NineAtRemoveDirectory = $200;

  { enum p9_qid_t. }
  NineQidDirectory = $80;
  NineQidAppend = $40;
  NineQidExclusive = $20;
  NineQidMount = $10;
  NineQidAuthentication = $08;
  NineQidTemporary = $04;
  NineQidSymbolicLink = $02;
  NineQidLink = $01;
  NineQidFile = $00;

  { P9_STATS_*: what Tgetattr asks for and Rgetattr says it has. }
  NineStatsMode = $00000001;
  NineStatsLinkCount = $00000002;
  NineStatsUid = $00000004;
  NineStatsGid = $00000008;
  NineStatsRdev = $00000010;
  NineStatsAtime = $00000020;
  NineStatsMtime = $00000040;
  NineStatsCtime = $00000080;
  NineStatsInode = $00000100;
  NineStatsSize = $00000200;
  NineStatsBlocks = $00000400;
  NineStatsBtime = $00000800;
  NineStatsGeneration = $00001000;
  NineStatsDataVersion = $00002000;
  NineStatsBasic = $000007FF;
  NineStatsAll = $00003FFF;

  { P9_ATTR_* (vfs_inode_dotl.c): which fields of Tsetattr apply. }
  NineAttributeMode = 1 shl 0;
  NineAttributeUid = 1 shl 1;
  NineAttributeGid = 1 shl 2;
  NineAttributeSize = 1 shl 3;
  NineAttributeAtime = 1 shl 4;
  NineAttributeMtime = 1 shl 5;
  NineAttributeCtime = 1 shl 6;
  NineAttributeAtimeSet = 1 shl 7;
  NineAttributeMtimeSet = 1 shl 8;

  { Linux's S_IFMT and its kinds, in the st_mode Rgetattr carries. }
  NineModeTypeMask = $F000;
  NineModeFifo = $1000;
  NineModeCharacter = $2000;
  NineModeDirectory = $4000;
  NineModeBlock = $6000;
  NineModeRegular = $8000;
  NineModeSymbolicLink = $A000;
  NineModeSocket = $C000;
  NineModeSetGroupId = $400;

  { The d_type of Rreaddir's entries (DT_*). }
  NineDirectoryTypeFifo = 1;
  NineDirectoryTypeCharacter = 2;
  NineDirectoryTypeDirectory = 4;
  NineDirectoryTypeBlock = 6;
  NineDirectoryTypeRegular = 8;
  NineDirectoryTypeSymbolicLink = 10;
  NineDirectoryTypeSocket = 12;

  { The setxattr flags Txattrcreate carries (XATTR_CREATE, XATTR_REPLACE). }
  NineXattrCreate = 1;
  NineXattrReplace = 2;

type
  TNinePQid = record
    Kind: Byte;
    Version: LongWord;
    Path: QWord;
  end;
  PNinePQid = ^TNinePQid;

  TNinePMessage = record
    Data: PByte;
    Capacity: LongWord;
    { Bytes written, or (reading) the size the header gave. }
    Size: LongWord;
    { Where the next Take reads. }
    Offset: LongWord;
    Kind: Byte;
    Tag: Word;
    Failed: Boolean;
  end;

  { struct p9_stat_dotl ('A'). }
  TNinePAttributes = record
    Valid: QWord;
    Qid: TNinePQid;
    Mode: LongWord;
    Uid: LongWord;
    Gid: LongWord;
    LinkCount: QWord;
    Rdev: QWord;
    Size: QWord;
    BlockSize: QWord;
    Blocks: QWord;
    AccessSeconds: QWord;
    AccessNanoseconds: QWord;
    ModificationSeconds: QWord;
    ModificationNanoseconds: QWord;
    ChangeSeconds: QWord;
    ChangeNanoseconds: QWord;
    BirthSeconds: QWord;
    BirthNanoseconds: QWord;
    Generation: QWord;
    DataVersion: QWord;
  end;

  { struct p9_iattr_dotl ('I'). }
  TNinePSetAttributes = record
    Valid: LongWord;
    Mode: LongWord;
    Uid: LongWord;
    Gid: LongWord;
    Size: QWord;
    AccessSeconds: QWord;
    AccessNanoseconds: QWord;
    ModificationSeconds: QWord;
    ModificationNanoseconds: QWord;
  end;

  { struct p9_rstatfs. }
  TNinePFileSystemStatus = record
    Kind: LongWord;
    BlockSize: LongWord;
    Blocks: QWord;
    FreeBlocks: QWord;
    AvailableBlocks: QWord;
    Files: QWord;
    FreeFiles: QWord;
    FileSystemId: QWord;
    NameLength: LongWord;
  end;

  { struct p9_dirent: one entry of Rreaddir's data ("Qqbs"). The name
    points into the data (not terminated). }
  TNinePDirectoryEntry = record
    Qid: TNinePQid;
    NextOffset: QWord;
    Kind: Byte;
    Name: PChar;
    NameLength: Word;
  end;

procedure BeginNinePMessage(var Message: TNinePMessage; Buffer: Pointer; Capacity: LongWord;
  Kind: Byte; Tag: Word);
procedure PutNineByte(var Message: TNinePMessage; Value: Byte);
procedure PutNineWord(var Message: TNinePMessage; Value: Word);
procedure PutNineLong(var Message: TNinePMessage; Value: LongWord);
procedure PutNineQuad(var Message: TNinePMessage; Value: QWord);
{ A string ('s'): Length bytes of Text. }
procedure PutNineText(var Message: TNinePMessage; Text: PChar; Length: LongWord);
{ The same for a terminated string (nil: the empty string). }
procedure PutNineString(var Message: TNinePMessage; Text: PChar);
procedure PutNineBytes(var Message: TNinePMessage; Data: Pointer; Count: LongWord);
procedure PutNineSetAttributes(var Message: TNinePMessage; const Attributes: TNinePSetAttributes);
{ Writes the size into the header. }
procedure FinishNinePMessage(var Message: TNinePMessage);

{ Starts reading a reply of Received bytes: its header (p9_parse_header:
  the size must be at least the header's and no more than what came).
  False if it is malformed. }
function OpenNinePReply(var Message: TNinePMessage; Buffer: Pointer; Received: LongWord): Boolean;
function TakeNineByte(var Message: TNinePMessage): Byte;
function TakeNineWord(var Message: TNinePMessage): Word;
function TakeNineLong(var Message: TNinePMessage): LongWord;
function TakeNineQuad(var Message: TNinePMessage): QWord;
procedure TakeNineQid(var Message: TNinePMessage; out Qid: TNinePQid);
{ A string into Text (terminated); one longer than Capacity - 1 bytes
  fails the message. }
procedure TakeNineString(var Message: TNinePMessage; Text: PChar; Capacity: LongWord);
{ A string left where it is: Text points into the message. }
procedure TakeNineTextInPlace(var Message: TNinePMessage; out Text: PChar; out Length: Word);
{ count[4] data[count] ('D'): Data points into the message. }
procedure TakeNineData(var Message: TNinePMessage; out Data: PByte; out Count: LongWord);
procedure TakeNineAttributes(var Message: TNinePMessage; out Attributes: TNinePAttributes);

{ Reads the directory entry at Position of Rreaddir's Data (Count
  bytes), as p9dirent_read; Position moves past it. False when it does
  not fit. }
function TakeNineDirectoryEntry(Data: PByte; Count: LongWord; var Position: LongWord;
  out Entry: TNinePDirectoryEntry): Boolean;

{ The tag field of a message already written (p9_parse_header's tag). }
function NineMessageTag(Data: PByte): Word;

implementation

procedure BeginNinePMessage(var Message: TNinePMessage; Buffer: Pointer; Capacity: LongWord;
  Kind: Byte; Tag: Word);
begin
  Message.Data := PByte(Buffer);
  Message.Capacity := Capacity;
  Message.Size := 0;
  Message.Offset := 0;
  Message.Kind := Kind;
  Message.Tag := Tag;
  Message.Failed := Capacity < NineHeaderBytes;
  { p9pdu_prepare: "dbw" with a size of 0 for now. }
  PutNineLong(Message, 0);
  PutNineByte(Message, Kind);
  PutNineWord(Message, Tag);
end;

function Room(var Message: TNinePMessage; Count: LongWord): Boolean;
begin
  if Message.Failed or (Count > Message.Capacity) or (Message.Size > Message.Capacity - Count) then
  begin
    Message.Failed := True;
    Exit(False);
  end;
  Result := True;
end;

procedure PutNineByte(var Message: TNinePMessage; Value: Byte);
begin
  if not Room(Message, 1) then
    Exit;
  Message.Data[Message.Size] := Value;
  Inc(Message.Size);
end;

procedure PutNineWord(var Message: TNinePMessage; Value: Word);
begin
  if not Room(Message, 2) then
    Exit;
  Message.Data[Message.Size] := Byte(Value);
  Message.Data[Message.Size + 1] := Byte(Value shr 8);
  Inc(Message.Size, 2);
end;

procedure PutNineLong(var Message: TNinePMessage; Value: LongWord);
var
  Index: Integer;
begin
  if not Room(Message, 4) then
    Exit;
  for Index := 0 to 3 do
    Message.Data[Message.Size + LongWord(Index)] := Byte(Value shr (8 * Index));
  Inc(Message.Size, 4);
end;

procedure PutNineQuad(var Message: TNinePMessage; Value: QWord);
var
  Index: Integer;
begin
  if not Room(Message, 8) then
    Exit;
  for Index := 0 to 7 do
    Message.Data[Message.Size + LongWord(Index)] := Byte(Value shr (8 * Index));
  Inc(Message.Size, 8);
end;

procedure PutNineBytes(var Message: TNinePMessage; Data: Pointer; Count: LongWord);
begin
  if (Count = 0) or not Room(Message, Count) then
    Exit;
  Move(Data^, Message.Data[Message.Size], Count);
  Inc(Message.Size, Count);
end;

procedure PutNineText(var Message: TNinePMessage; Text: PChar; Length: LongWord);
begin
  { 's': the length is a u16 (p9pdu_vwritef's "w" of strlen). }
  if Length > $FFFF then
  begin
    Message.Failed := True;
    Exit;
  end;
  PutNineWord(Message, Word(Length));
  PutNineBytes(Message, Text, Length);
end;

procedure PutNineString(var Message: TNinePMessage; Text: PChar);
var
  Length: LongWord;
begin
  Length := 0;
  if Text <> nil then
    while Text[Length] <> #0 do
      Inc(Length);
  PutNineText(Message, Text, Length);
end;

procedure PutNineSetAttributes(var Message: TNinePMessage; const Attributes: TNinePSetAttributes);
begin
  { 'I': "ddugqqqqq". }
  PutNineLong(Message, Attributes.Valid);
  PutNineLong(Message, Attributes.Mode);
  PutNineLong(Message, Attributes.Uid);
  PutNineLong(Message, Attributes.Gid);
  PutNineQuad(Message, Attributes.Size);
  PutNineQuad(Message, Attributes.AccessSeconds);
  PutNineQuad(Message, Attributes.AccessNanoseconds);
  PutNineQuad(Message, Attributes.ModificationSeconds);
  PutNineQuad(Message, Attributes.ModificationNanoseconds);
end;

procedure FinishNinePMessage(var Message: TNinePMessage);
var
  Index: Integer;
begin
  if Message.Failed then
    Exit;
  for Index := 0 to 3 do
    Message.Data[Index] := Byte(Message.Size shr (8 * Index));
end;

function OpenNinePReply(var Message: TNinePMessage; Buffer: Pointer; Received: LongWord): Boolean;
var
  Size: LongWord;
begin
  Message.Data := PByte(Buffer);
  Message.Capacity := Received;
  Message.Size := Received;
  Message.Offset := 0;
  Message.Failed := False;
  if Received < NineHeaderBytes then
  begin
    Message.Failed := True;
    Exit(False);
  end;
  Size := TakeNineLong(Message);
  Message.Kind := TakeNineByte(Message);
  Message.Tag := TakeNineWord(Message);
  { p9_parse_header: a size below the header's is -EINVAL; the
    transport's length bounds what may be read. }
  if (Size < NineHeaderBytes) or (Size > Received) then
  begin
    Message.Failed := True;
    Exit(False);
  end;
  Message.Size := Size;
  Result := True;
end;

function Available(var Message: TNinePMessage; Count: LongWord): Boolean;
begin
  if Message.Failed or (Message.Offset > Message.Size) or (Count > Message.Size - Message.Offset) then
  begin
    Message.Failed := True;
    Exit(False);
  end;
  Result := True;
end;

function TakeNineByte(var Message: TNinePMessage): Byte;
begin
  Result := 0;
  if not Available(Message, 1) then
    Exit;
  Result := Message.Data[Message.Offset];
  Inc(Message.Offset);
end;

function TakeNineWord(var Message: TNinePMessage): Word;
begin
  Result := 0;
  if not Available(Message, 2) then
    Exit;
  Result := Word(Message.Data[Message.Offset]) or (Word(Message.Data[Message.Offset + 1]) shl 8);
  Inc(Message.Offset, 2);
end;

function TakeNineLong(var Message: TNinePMessage): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  if not Available(Message, 4) then
    Exit;
  for Index := 3 downto 0 do
    Result := (Result shl 8) or Message.Data[Message.Offset + LongWord(Index)];
  Inc(Message.Offset, 4);
end;

function TakeNineQuad(var Message: TNinePMessage): QWord;
var
  Index: Integer;
begin
  Result := 0;
  if not Available(Message, 8) then
    Exit;
  for Index := 7 downto 0 do
    Result := (Result shl 8) or Message.Data[Message.Offset + LongWord(Index)];
  Inc(Message.Offset, 8);
end;

procedure TakeNineQid(var Message: TNinePMessage; out Qid: TNinePQid);
begin
  { 'Q': "bdq". }
  Qid.Kind := TakeNineByte(Message);
  Qid.Version := TakeNineLong(Message);
  Qid.Path := TakeNineQuad(Message);
end;

procedure TakeNineTextInPlace(var Message: TNinePMessage; out Text: PChar; out Length: Word);
begin
  Text := nil;
  Length := TakeNineWord(Message);
  if not Available(Message, Length) then
  begin
    Length := 0;
    Exit;
  end;
  Text := PChar(@Message.Data[Message.Offset]);
  Inc(Message.Offset, Length);
end;

procedure TakeNineString(var Message: TNinePMessage; Text: PChar; Capacity: LongWord);
var
  Source: PChar;
  Length: Word;
begin
  if Capacity > 0 then
    Text[0] := #0;
  TakeNineTextInPlace(Message, Source, Length);
  if Message.Failed then
    Exit;
  if LongWord(Length) + 1 > Capacity then
  begin
    Message.Failed := True;
    Exit;
  end;
  if Length > 0 then
    Move(Source^, Text^, Length);
  Text[Length] := #0;
end;

procedure TakeNineData(var Message: TNinePMessage; out Data: PByte; out Count: LongWord);
begin
  Data := nil;
  Count := TakeNineLong(Message);
  if not Available(Message, Count) then
  begin
    Count := 0;
    Exit;
  end;
  Data := @Message.Data[Message.Offset];
  Inc(Message.Offset, Count);
end;

procedure TakeNineAttributes(var Message: TNinePMessage; out Attributes: TNinePAttributes);
begin
  { 'A': "qQdugqqqqqqqqqqqqqqq". }
  Attributes.Valid := TakeNineQuad(Message);
  TakeNineQid(Message, Attributes.Qid);
  Attributes.Mode := TakeNineLong(Message);
  Attributes.Uid := TakeNineLong(Message);
  Attributes.Gid := TakeNineLong(Message);
  Attributes.LinkCount := TakeNineQuad(Message);
  Attributes.Rdev := TakeNineQuad(Message);
  Attributes.Size := TakeNineQuad(Message);
  Attributes.BlockSize := TakeNineQuad(Message);
  Attributes.Blocks := TakeNineQuad(Message);
  Attributes.AccessSeconds := TakeNineQuad(Message);
  Attributes.AccessNanoseconds := TakeNineQuad(Message);
  Attributes.ModificationSeconds := TakeNineQuad(Message);
  Attributes.ModificationNanoseconds := TakeNineQuad(Message);
  Attributes.ChangeSeconds := TakeNineQuad(Message);
  Attributes.ChangeNanoseconds := TakeNineQuad(Message);
  Attributes.BirthSeconds := TakeNineQuad(Message);
  Attributes.BirthNanoseconds := TakeNineQuad(Message);
  Attributes.Generation := TakeNineQuad(Message);
  Attributes.DataVersion := TakeNineQuad(Message);
end;

function TakeNineDirectoryEntry(Data: PByte; Count: LongWord; var Position: LongWord;
  out Entry: TNinePDirectoryEntry): Boolean;
var
  Message: TNinePMessage;
begin
  { p9dirent_read on a "fake pdu" over the rest of the data. }
  Message.Data := Data;
  Message.Capacity := Count;
  Message.Size := Count;
  Message.Offset := Position;
  Message.Failed := Position > Count;
  TakeNineQid(Message, Entry.Qid);
  Entry.NextOffset := TakeNineQuad(Message);
  Entry.Kind := TakeNineByte(Message);
  TakeNineTextInPlace(Message, Entry.Name, Entry.NameLength);
  Result := not Message.Failed;
  if Result then
    Position := Message.Offset;
end;

function NineMessageTag(Data: PByte): Word;
begin
  Result := Word(Data[5]) or (Word(Data[6]) shl 8);
end;

end.
