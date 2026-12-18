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
  Mount namespaces: which set of mounts a program sees.

  Every mount record (FileSystem.MountTable) belongs to one namespace.
  The kernel and the first programs use the initial namespace; a program
  started with ProcessNewMountNamespace, or one that asks for it
  (MountNewNamespace), gets a copy of its namespace (FileSystem.Mounts.
  CopyMountNamespace): the same mounts, from then on its own, except as
  propagation (shared and slave mounts) passes them on. The list of
  volumes (/volumes) is the same in every namespace.

  A namespace is counted: each process holds a reference, and so does
  each watch made in it. When the last goes its mounts are taken down
  (FileSystem.Mounts.TakeDownNamespace). The process layer tells the VFS
  whose namespace a path is resolved in with a hook (Processes.Mounts
  installs it); without one, and for kernel threads, it is the initial
  namespace.
}
unit FileSystem.MountNamespaces;

{$mode objfpc}

interface

type
  PMountNamespace = ^TMountNamespace;
  TMountNamespace = record
    ReferenceCount: Int64;
    { 1 for the initial namespace, then 2, 3, ... }
    Number: LongWord;
  end;

  TCurrentNamespaceHook = function: PMountNamespace;
  { Called when a namespace's last reference goes, before it is freed. }
  TNamespaceEndHook = procedure(Namespace: PMountNamespace);

procedure InitializeMountNamespaces;
function InitialMountNamespace: PMountNamespace;
{ The namespace of the caller (the hook's answer, else the initial one). }
function CurrentMountNamespace: PMountNamespace;
procedure SetCurrentNamespaceHook(Hook: TCurrentNamespaceHook);
{ The hook installed (the kernel's mount tests stand in for a process
  with one of their own for a while). }
function CurrentNamespaceHook: TCurrentNamespaceHook;
procedure SetNamespaceEndHook(Hook: TNamespaceEndHook);

{ A new namespace with one reference, or nil. }
function NewMountNamespace: PMountNamespace;
procedure ReferenceMountNamespace(Namespace: PMountNamespace);
procedure ReleaseMountNamespace(Namespace: PMountNamespace);

implementation

uses
  Runtime.Atomic,
  Memory.KernelHeap;

var
  TheInitialNamespace: TMountNamespace;
  CurrentHook: TCurrentNamespaceHook;
  EndHook: TNamespaceEndHook;
  LastNamespaceNumber: Int64;

procedure InitializeMountNamespaces;
begin
  TheInitialNamespace.ReferenceCount := 1;
  TheInitialNamespace.Number := 1;
  LastNamespaceNumber := 1;
end;

function InitialMountNamespace: PMountNamespace;
begin
  Result := @TheInitialNamespace;
end;

function CurrentMountNamespace: PMountNamespace;
begin
  Result := nil;
  if Assigned(CurrentHook) then
    Result := CurrentHook();
  if Result = nil then
    Result := @TheInitialNamespace;
end;

procedure SetCurrentNamespaceHook(Hook: TCurrentNamespaceHook);
begin
  CurrentHook := Hook;
end;

function CurrentNamespaceHook: TCurrentNamespaceHook;
begin
  Result := CurrentHook;
end;

procedure SetNamespaceEndHook(Hook: TNamespaceEndHook);
begin
  EndHook := Hook;
end;

function NewMountNamespace: PMountNamespace;
begin
  Result := PMountNamespace(AllocateZeroedKernelMemory(SizeOf(TMountNamespace)));
  if Result = nil then
    Exit;
  Result^.ReferenceCount := 1;
  Result^.Number := LongWord(AtomicIncrement(LastNamespaceNumber));
end;

procedure ReferenceMountNamespace(Namespace: PMountNamespace);
begin
  if (Namespace <> nil) and (Namespace <> @TheInitialNamespace) then
    AtomicIncrement(Namespace^.ReferenceCount);
end;

procedure ReleaseMountNamespace(Namespace: PMountNamespace);
begin
  { The initial namespace lasts for ever. }
  if (Namespace = nil) or (Namespace = @TheInitialNamespace) then
    Exit;
  if AtomicDecrement(Namespace^.ReferenceCount) > 0 then
    Exit;
  if Assigned(EndHook) then
    EndHook(Namespace);
  FreeKernelMemory(Namespace);
end;

end.
