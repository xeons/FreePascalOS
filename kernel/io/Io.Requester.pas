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
  What a dispatch routine may reach of the process that sent its
  request: its memory and its handles.

  Drivers never touch user memory themselves (Processes.UserAccess). But
  some control requests carry addresses inside their records - the
  graphics devices' ioctls name arrays of ids, property lists, strings
  and command buffers (docs/Graphics.md) - and some give or take handles
  (a buffer shared as a handle, a sync file). A dispatch routine runs in
  the thread that sent the request (CallDriver calls it directly), so it
  can ask for these through the routines here, which Processes provides
  (the checked copies of Processes.UserAccess, the process's handle
  table). Only from a dispatch routine of a request a program sent, at
  passive level, in its thread.
}
unit Io.Requester;

{$mode objfpc}

interface

uses
  Io.Manager;

type
  TRequesterCopyFrom = function(Destination: Pointer; UserAddress, Length: QWord): LongInt;
  TRequesterCopyTo = function(UserAddress: QWord; Source: Pointer; Length: QWord): LongInt;
  TRequesterInsertDeviceFile = function(OpenFile: PDeviceFile): Int64;
  TRequesterReferenceDeviceFile = function(Handle: Int64): PDeviceFile;
  TRequesterIsAdministrator = function: Boolean;

  TRequesterServices = record
    CopyFrom: TRequesterCopyFrom;
    CopyTo: TRequesterCopyTo;
    InsertDeviceFile: TRequesterInsertDeviceFile;
    ReferenceDeviceFile: TRequesterReferenceDeviceFile;
    IsAdministrator: TRequesterIsAdministrator;
  end;

{ Processes gives its routines at start. }
procedure SetRequesterServices(const Services: TRequesterServices);

{ Copies Length bytes from (to) the requesting process's memory; ErrorNone
  or ErrorBadAddress. }
function CopyFromRequester(Destination: Pointer; UserAddress, Length: QWord): LongInt;
function CopyToRequester(UserAddress: QWord; Source: Pointer; Length: QWord): LongInt;
{ A new handle of the requesting process for OpenFile (the table takes a
  reference of its own); the handle, or minus an Abi error. }
function OpenRequesterHandle(OpenFile: PDeviceFile): Int64;
{ The device file the requesting process's Handle names, referenced (the
  caller dereferences it); nil if it names none. }
function ReferenceRequesterDeviceFile(Handle: Int64): PDeviceFile;
{ True if the requesting process acts as root (for requests only an
  administrator may send through a device anyone may open). }
function RequesterIsAdministrator: Boolean;

implementation

uses
  Abi.SystemCalls;

var
  Requester: TRequesterServices;

procedure SetRequesterServices(const Services: TRequesterServices);
begin
  Requester := Services;
end;

function CopyFromRequester(Destination: Pointer; UserAddress, Length: QWord): LongInt;
begin
  if Length = 0 then
    Exit(ErrorNone);
  if not Assigned(Requester.CopyFrom) then
    Exit(ErrorBadAddress);
  Result := Requester.CopyFrom(Destination, UserAddress, Length);
end;

function CopyToRequester(UserAddress: QWord; Source: Pointer; Length: QWord): LongInt;
begin
  if Length = 0 then
    Exit(ErrorNone);
  if not Assigned(Requester.CopyTo) then
    Exit(ErrorBadAddress);
  Result := Requester.CopyTo(UserAddress, Source, Length);
end;

function OpenRequesterHandle(OpenFile: PDeviceFile): Int64;
begin
  if not Assigned(Requester.InsertDeviceFile) then
    Exit(-Int64(ErrorUnsupported));
  Result := Requester.InsertDeviceFile(OpenFile);
end;

function ReferenceRequesterDeviceFile(Handle: Int64): PDeviceFile;
begin
  if not Assigned(Requester.ReferenceDeviceFile) then
    Exit(nil);
  Result := Requester.ReferenceDeviceFile(Handle);
end;

function RequesterIsAdministrator: Boolean;
begin
  Result := Assigned(Requester.IsAdministrator) and Requester.IsAdministrator();
end;

end.
