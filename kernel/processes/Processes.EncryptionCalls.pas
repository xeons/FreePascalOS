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
  CallEncryptionRequest (Abi.Encryption.inc): master keys of encrypted
  folders (FileSystem.EncryptionKeys), added and removed by root, and
  folders' policies (FileSystem.EncryptionPolicies), set by the folder's
  owner or root.
}
unit Processes.EncryptionCalls;

{$mode objfpc}

interface

function PerformEncryptionRequest(Operation, PathAddress, Address: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Cryptography.Aes,
  FileSystem.Types,
  FileSystem.Files,
  FileSystem.EncryptionKeys,
  FileSystem.EncryptionPolicies,
  Processes.Process,
  Processes.Thread,
  Processes.FileCalls,
  Processes.UserAccess;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function CallerIsRoot: Boolean;
begin
  Result := CurrentProcess^.Credentials.EffectiveUserId = RootUserId;
end;

function AddKey(Address: QWord): Int64;
var
  Request: TAbiEncryptionKey;
  Identifier: TEncryptionKeyIdentifier;
  Error: LongInt;
  Status: TFileSystemStatus;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  Error := CopyFromUser(@Request, Address, SizeOf(Request));
  if Error <> ErrorNone then
    Exit(Failure(Error));
  if (Request.KeySize < EncryptionMinimumKeySize) or (Request.KeySize > EncryptionMaximumKeySize) then
  begin
    WipeBytes(@Request, SizeOf(Request));
    Exit(Failure(ErrorInvalidArgument));
  end;
  Status := AddEncryptionKey(@Request.Key[0], Request.KeySize, Identifier);
  WipeBytes(@Request, SizeOf(Request));
  if Status <> StatusSuccess then
    Exit(Failure(ErrorFromStatus(Status)));
  Result := Failure(CopyToUser(Address + QWord(PtrUInt(@Request.Identifier) - PtrUInt(@Request)), @Identifier,
    SizeOf(Identifier)));
end;

function FetchIdentifier(Address: QWord; out Identifier: TEncryptionKeyIdentifier): LongInt;
begin
  Result := CopyFromUser(@Identifier, Address, SizeOf(Identifier));
end;

function RemoveKey(Address: QWord): Int64;
var
  Identifier: TEncryptionKeyIdentifier;
  Error: LongInt;
begin
  if not CallerIsRoot then
    Exit(Failure(ErrorNotPermitted));
  Error := FetchIdentifier(Address, Identifier);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := Failure(ErrorFromStatus(RemoveEncryptionKey(Identifier)));
end;

function KeyStatus(Address: QWord): Int64;
var
  Identifier: TEncryptionKeyIdentifier;
  Error: LongInt;
begin
  Error := FetchIdentifier(Address, Identifier);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  if EncryptionKeyIsPresent(Identifier) then
    Result := EncryptionKeyPresent
  else
    Result := EncryptionKeyAbsent;
end;

{ Opens the folder or file at PathAddress. }
function OpenTarget(PathAddress: QWord; out OpenedFile: POpenFile): LongInt;
var
  KernelPath: PPathBuffer;
begin
  OpenedFile := nil;
  Result := FetchKernelPath(PathAddress, KernelPath);
  if Result <> ErrorNone then
    Exit;
  Result := ErrorFromStatus(OpenPath(@KernelPath^[0], OpenedFile));
  FreeKernelMemory(KernelPath);
end;

function SetPolicy(PathAddress, Address: QWord): Int64;
var
  Policy: TEncryptionPolicy;
  OpenedFile: POpenFile;
  Information: TNodeInformation;
  Error: LongInt;
  Status: TFileSystemStatus;
begin
  Error := CopyFromUser(@Policy, Address, SizeOf(Policy));
  if Error = ErrorNone then
    Error := OpenTarget(PathAddress, OpenedFile);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Status := GetFileInformation(OpenedFile, Information);
  if (Status = StatusSuccess) and not CallerIsRoot and
     (Information.OwnerId <> CurrentProcess^.Credentials.EffectiveUserId) then
    Status := StatusNotPermitted;
  if Status = StatusSuccess then
    Status := SetFileEncryptionPolicy(OpenedFile, Policy);
  CloseFile(OpenedFile);
  Result := Failure(ErrorFromStatus(Status));
end;

function GetPolicy(PathAddress, Address: QWord): Int64;
var
  Policy: TEncryptionPolicy;
  OpenedFile: POpenFile;
  Error: LongInt;
  Status: TFileSystemStatus;
begin
  Error := OpenTarget(PathAddress, OpenedFile);
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Status := GetFileEncryptionPolicy(OpenedFile, Policy);
  CloseFile(OpenedFile);
  if Status <> StatusSuccess then
    Exit(Failure(ErrorFromStatus(Status)));
  Result := Failure(CopyToUser(Address, @Policy, SizeOf(Policy)));
end;

function PerformEncryptionRequest(Operation, PathAddress, Address: QWord): Int64;
begin
  case Operation of
    EncryptionAddKey: Result := AddKey(Address);
    EncryptionRemoveKey: Result := RemoveKey(Address);
    EncryptionGetKeyStatus: Result := KeyStatus(Address);
    EncryptionSetPolicy: Result := SetPolicy(PathAddress, Address);
    EncryptionGetPolicy: Result := GetPolicy(PathAddress, Address);
  else
    Result := Failure(ErrorInvalidArgument);
  end;
end;

end.
