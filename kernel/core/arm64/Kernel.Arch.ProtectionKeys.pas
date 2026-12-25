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
  Supervisor protection keys on AArch64: none here. Intel's PKS
  (Kernel.Arch.ProtectionKeys on x86-64) has an AArch64 relative in
  the permission overlays of FEAT_S1POE (POR_EL1), not used yet; every
  routine says "off" and the switches do nothing.
}
unit Kernel.Arch.ProtectionKeys;

{$mode objfpc}

interface

uses
  Kernel.Arch.TrapFrame;

const
  ProtectionKeyKernelData = 1;
  ModuleProtectionKeyRights = QWord(0);

type
  TModuleCodeQuery = function(Address: QWord): Boolean;

function ProtectionKeysSupported: Boolean;
procedure TurnOnProtectionKeys(KernelCallsOffset: QWord);
function ProtectionKeysAreOn: Boolean;
procedure SetProtectionKeyRights(Rights: QWord);
function CurrentProtectionKeyRights: QWord;
function KernelCallThunkEntry: QWord;
function AddressIsKernelCallReturn(Address: QWord): Boolean;
procedure SetProtectionKeyModuleCodeQuery(Query: TModuleCodeQuery);
function HandleProtectionKeyFault(Frame: PTrapFrame): Boolean;
function ProtectionKeyFaultsOpened: QWord;

implementation

function ProtectionKeysSupported: Boolean;
begin
  Result := False;
end;

procedure TurnOnProtectionKeys(KernelCallsOffset: QWord);
begin
end;

function ProtectionKeysAreOn: Boolean;
begin
  Result := False;
end;

procedure SetProtectionKeyRights(Rights: QWord);
begin
end;

function CurrentProtectionKeyRights: QWord;
begin
  Result := 0;
end;

function KernelCallThunkEntry: QWord;
begin
  Result := 0;
end;

function AddressIsKernelCallReturn(Address: QWord): Boolean;
begin
  Result := False;
end;

procedure SetProtectionKeyModuleCodeQuery(Query: TModuleCodeQuery);
begin
end;

function HandleProtectionKeyFault(Frame: PTrapFrame): Boolean;
begin
  Result := False;
end;

function ProtectionKeyFaultsOpened: QWord;
begin
  Result := 0;
end;

end.
