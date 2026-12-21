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

{ Host stand-in for kernel spin locks (BluetoothTest): one thread. }
unit Kernel.SpinLock;

{$mode objfpc}

interface

uses
  Kernel.PriorityLevel;

type
  TSpinLock = record
    Held: Boolean;
  end;

procedure InitializeSpinLock(out Lock: TSpinLock);
function AcquireSpinLock(var Lock: TSpinLock): TPriorityLevel;
procedure ReleaseSpinLock(var Lock: TSpinLock; PreviousLevel: TPriorityLevel);

implementation

procedure InitializeSpinLock(out Lock: TSpinLock);
begin
  Lock.Held := False;
end;

function AcquireSpinLock(var Lock: TSpinLock): TPriorityLevel;
begin
  Lock.Held := True;
  Result := 0;
end;

procedure ReleaseSpinLock(var Lock: TSpinLock; PreviousLevel: TPriorityLevel);
begin
  Lock.Held := False;
end;

end.
