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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  What a user-mode driver reaches its device through: its resources
  (registers by index, offset and width; interrupt lines by index), as
  its device grant describes them. The host gives a driver a TGrantBus
  (Driver.GrantBus, the kernel's grant calls); a test gives it a
  TReplayBus (Driver.Replay), which plays a recorded device back, or
  wraps either in a TRecordingBus (Driver.Recording). The driver cannot
  tell which: the same code runs against hardware and against a file.

  Nothing here calls the kernel, so drivers and their tests also build
  on the development host.
}
unit Driver.Bus;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

type
  EDeviceBus = class(Exception)
  public
    Status: LongInt;
    constructor CreateStatus(const What: string; AStatus: LongInt);
  end;

  TDeviceInterrupt = class
  public
    Index: LongWord;
    { The handle to wait on (signaled while interrupts wait to be
      taken), or -1 when there is none (a replayed interrupt). }
    function WaitHandle: Int64; virtual;
    { Waits up to TimeoutMilliseconds for an interrupt to take (a driver
      that waits for its device inside a request); by default (no
      handle) it only yields. }
    procedure WaitFor(TimeoutMilliseconds: LongInt); virtual;
    { How many interrupts came since the last take. }
    function Take(out Count: QWord): LongInt; virtual; abstract;
    { The driver has dealt with the device: the line may fire again. }
    function Acknowledge: LongInt; virtual; abstract;
  end;

  TDeviceBus = class
  public
    function Describe(out Description: TAbiGrantDescription): LongInt; virtual; abstract;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
      virtual; abstract;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
      virtual; abstract;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; virtual; abstract;
    { A bus with transfers of its own (a USB interface's ring): the
      handle the host waits on for their completions (-1: none), and
      the sleep handshake around the wait. }
    function EventHandle: Int64; virtual;
    function PrepareToSleep: Boolean; virtual;
    procedure Woken; virtual;
    { The same, raising EDeviceBus on an error. }
    function Read32(Index: LongWord; Offset: QWord): LongWord;
    procedure Write32(Index: LongWord; Offset: QWord; Value: LongWord);
  end;

function GrantResourceKindName(Kind: LongWord): string;

implementation

constructor EDeviceBus.CreateStatus(const What: string; AStatus: LongInt);
begin
  inherited CreateFmt('%s failed (error %d)', [What, AStatus]);
  Status := AStatus;
end;

function TDeviceInterrupt.WaitHandle: Int64;
begin
  Result := -1;
end;

procedure TDeviceInterrupt.WaitFor(TimeoutMilliseconds: LongInt);
begin
  Sleep(0);
end;

function TDeviceBus.EventHandle: Int64;
begin
  Result := -1;
end;

function TDeviceBus.PrepareToSleep: Boolean;
begin
  Result := True;
end;

procedure TDeviceBus.Woken;
begin
end;

function TDeviceBus.Read32(Index: LongWord; Offset: QWord): LongWord;
var
  Value: QWord;
  Status: LongInt;
begin
  Status := ReadRegister(Index, Offset, 4, Value);
  if Status <> ErrorNone then
    raise EDeviceBus.CreateStatus(Format('reading resource %d at %d', [Index, Offset]), Status);
  Result := LongWord(Value);
end;

procedure TDeviceBus.Write32(Index: LongWord; Offset: QWord; Value: LongWord);
var
  Status: LongInt;
begin
  Status := WriteRegister(Index, Offset, 4, Value);
  if Status <> ErrorNone then
    raise EDeviceBus.CreateStatus(Format('writing resource %d at %d', [Index, Offset]), Status);
end;

function GrantResourceKindName(Kind: LongWord): string;
begin
  case Kind of
    GrantResourceMemory: Result := 'memory';
    GrantResourcePorts: Result := 'ports';
    GrantResourceInterrupt: Result := 'interrupt';
  else
    Result := 'unknown';
  end;
end;

end.
