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

{ Host stand-in for kernel mutexes (FileSystemImageTest): one thread. }
unit Kernel.Mutex;

{$mode objfpc}

interface

type
  TMutex = record
    RecursionCount: LongWord;
  end;
  PMutex = ^TMutex;

procedure InitializeMutex(out Mutex: TMutex);
procedure AcquireMutex(var Mutex: TMutex);
procedure ReleaseMutex(var Mutex: TMutex);
{ One thread here: a mutex is always free to take. }
function TryAcquireMutex(var Mutex: TMutex): Boolean;

implementation

procedure InitializeMutex(out Mutex: TMutex);
begin
  Mutex.RecursionCount := 0;
end;

procedure AcquireMutex(var Mutex: TMutex);
begin
  Inc(Mutex.RecursionCount);
end;

procedure ReleaseMutex(var Mutex: TMutex);
begin
  Dec(Mutex.RecursionCount);
end;

function TryAcquireMutex(var Mutex: TMutex): Boolean;
begin
  Inc(Mutex.RecursionCount);
  Result := True;
end;

end.
