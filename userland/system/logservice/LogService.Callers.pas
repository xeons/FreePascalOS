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
  Who is on the other end of a connection, as the kernel says
  (CallGetChannelPeer: the process, its effective user and group, its
  session and program, as they were when it connected), and what that
  lets it do:

    - a privileged writer (root) may write to any channel, as any
      source, and for another process (a forwarded record);
    - a log reader (root, a member of "wheel" - the administrators - or
      of "logreaders") reads every channel; anyone else reads the
      Application channel and the channels sources registered, and in
      System and Setup only the records written as themselves; Security
      only log readers;
    - only administrators (root and "wheel") clear channels and change
      their limits and the sources' debug switches.
}
unit LogService.Callers;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

type
  TLogCaller = record
    ProcessId: QWord;
    UserId: LongWord;
    GroupId: LongWord;
    SessionId: QWord;
    Executable: string;
    UserName: string;
    Privileged: Boolean;
    Administrator: Boolean;
    LogReader: Boolean;
  end;

{ The caller on Channel; False if the kernel does not know it. }
function DescribeCaller(Channel: Int64; out Caller: TLogCaller): Boolean;
{ The name of user UserId, remembered. }
function UserNameOf(UserId: LongWord): string;

const
  AdministratorsGroup = 'wheel';
  LogReadersGroup = 'logreaders';

implementation

uses
  SysUtils,
  Sys.Objects,
  Util.Accounts;

type
  TNameCacheEntry = record
    UserId: LongWord;
    Name: string;
  end;

var
  NameCache: array of TNameCacheEntry;

function UserNameOf(UserId: LongWord): string;
var
  Index: LongInt;
begin
  for Index := 0 to High(NameCache) do
    if NameCache[Index].UserId = UserId then
      Exit(NameCache[Index].Name);
  Result := UserNameOrNumber(UserId);
  if Length(NameCache) < 256 then
  begin
    SetLength(NameCache, Length(NameCache) + 1);
    NameCache[High(NameCache)].UserId := UserId;
    NameCache[High(NameCache)].Name := Result;
  end;
end;

function InGroup(UserId: LongWord; const GroupName: string): Boolean;
var
  GroupId: LongWord;
  Groups: TIdArray;
  Index: LongInt;
begin
  if not FindGroupId(GroupName, GroupId) then
    Exit(False);
  Groups := GroupsOfUser(UserId);
  for Index := 0 to High(Groups) do
    if Groups[Index] = GroupId then
      Exit(True);
  Result := False;
end;

function DescribeCaller(Channel: Int64; out Caller: TLogCaller): Boolean;
var
  Peer: TAbiChannelPeer;
begin
  Caller := Default(TLogCaller);
  if GetChannelPeer(Channel, Peer) <> ErrorNone then
    Exit(False);
  Caller.ProcessId := Peer.ProcessId;
  Caller.UserId := Peer.UserId;
  Caller.GroupId := Peer.GroupId;
  Caller.SessionId := Peer.SessionId;
  Peer.ProcessName[High(Peer.ProcessName)] := #0;
  Caller.Executable := StrPas(PChar(@Peer.ProcessName[0]));
  Caller.UserName := UserNameOf(Peer.UserId);
  Caller.Privileged := Peer.UserId = 0;
  Caller.Administrator := Caller.Privileged or InGroup(Peer.UserId, AdministratorsGroup);
  Caller.LogReader := Caller.Administrator or InGroup(Peer.UserId, LogReadersGroup);
  Result := True;
end;

end.
