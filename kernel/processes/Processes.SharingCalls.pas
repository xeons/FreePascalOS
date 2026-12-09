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
  CallConnectionSharingRequest: the forwarding switches and the
  connection shares (Network.ConnectionSharing), and listing the shares
  and the translations. Listing and reading are for anyone; changing is
  root's (ErrorNotPermitted). A change signals the network's watchers,
  so the network service (which serves DHCP and DNS on shared
  interfaces) hears of shares whoever made them.
}
unit Processes.SharingCalls;

{$mode objfpc}
{$pointermath on}

interface

function PerformConnectionSharingRequest(Operation, Address, Length: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Processes.Process,
  Processes.Thread,
  Processes.UserAccess,
  Network.Core,
  Network.ChangeWatchers,
  Network.ConnectionSharing;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function CallerIsRoot: Boolean;
begin
  Result := CurrentProcess^.Credentials.EffectiveUserId = RootUserId;
end;

{ A change made with Request (a TAbiConnectionShare). }
function ChangeShare(Operation, Address: QWord): Int64;
var
  Request: TAbiConnectionShare;
  Error: LongInt;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  Error := CopyFromUser(@Request, Address, SizeOf(Request));
  if Error <> ErrorNone then
    Exit(Failure(Error));
  LockNetwork;
  if Operation = SharingOperationShare then
    Error := ShareConnection(Request)
  else
    Error := StopSharing(Request);
  UnlockNetwork;
  if Error = ErrorNone then
    NoteNetworkChange;
  Result := Failure(Error);
end;

function ChangeForwarding(Address: QWord): Int64;
var
  Settings: TAbiForwardingSettings;
  Error: LongInt;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  Error := CopyFromUser(@Settings, Address, SizeOf(Settings));
  if Error <> ErrorNone then
    Exit(Failure(Error));
  LockNetwork;
  Error := SetForwarding(Settings);
  UnlockNetwork;
  if Error = ErrorNone then
    NoteNetworkChange;
  Result := Failure(Error);
end;

function ReadForwarding(Address: QWord): Int64;
var
  Settings: TAbiForwardingSettings;
  Error: LongInt;
begin
  Error := CopyFromUser(@Settings, Address, SizeOf(Settings));
  if Error <> ErrorNone then
    Exit(Failure(Error));
  LockNetwork;
  Error := GetForwarding(Settings);
  UnlockNetwork;
  if Error = ErrorNone then
    Error := CopyToUser(Address, @Settings, SizeOf(Settings));
  Result := Failure(Error);
end;

{ A listing of shares or translations into the caller's buffer. }
function List(Operation, Address, Capacity: QWord): Int64;
var
  RecordSize: QWord;
  Records: Pointer;
  Count: LongWord;
  Copied: QWord;
  Error: LongInt;
begin
  if Operation = SharingOperationListShares then
    RecordSize := SizeOf(TAbiConnectionShare)
  else
    RecordSize := SizeOf(TAbiTranslationEntry);
  if Capacity > MaximumListedNetworkRecords then
    Capacity := MaximumListedNetworkRecords;
  Records := nil;
  if Capacity > 0 then
  begin
    if not UserRangeIsValid(Address, Capacity * RecordSize, True) then
      Exit(Failure(ErrorBadAddress));
    Records := AllocateZeroedKernelMemory(Capacity * RecordSize);
    if Records = nil then
      Exit(Failure(ErrorOutOfMemory));
  end;
  LockNetwork;
  if Operation = SharingOperationListShares then
    Count := ListShares(PAbiConnectionShare(Records), LongWord(Capacity))
  else
    Count := ListTranslations(PAbiTranslationEntry(Records), LongWord(Capacity));
  UnlockNetwork;
  if Count > MaximumListedNetworkRecords then
    Count := MaximumListedNetworkRecords;
  Copied := Count;
  if Copied > Capacity then
    Copied := Capacity;
  Error := ErrorNone;
  if Copied > 0 then
    Error := CopyToUser(Address, Records, Copied * RecordSize);
  if Records <> nil then
    FreeKernelMemory(Records);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := Count;
end;

function PerformConnectionSharingRequest(Operation, Address, Length: QWord): Int64;
begin
  case Operation of
    SharingOperationShare, SharingOperationStopSharing: Result := ChangeShare(Operation, Address);
    SharingOperationListShares, SharingOperationListTranslations: Result := List(Operation, Address, Length);
    SharingOperationSetForwarding: Result := ChangeForwarding(Address);
    SharingOperationGetForwarding: Result := ReadForwarding(Address);
  else
    Result := Failure(ErrorInvalidArgument);
  end;
end;

end.
