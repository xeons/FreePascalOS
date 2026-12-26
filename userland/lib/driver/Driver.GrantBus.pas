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
  The device bus over a device grant: the kernel's grant calls
  (ControlGrant*: describe, read and write a register, connect an
  interrupt line) and interrupt objects (ControlInterrupt*: take the
  count, acknowledge). The grant and its interrupt objects work only
  in the process they were made for; after the relay revoked them (the
  driver is being restarted) every call fails with ErrorNoDevice.
}
unit Driver.GrantBus;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Driver.Bus;

type
  TGrantBus = class(TDeviceBus)
  private
    FGrant: Int64;
  public
    constructor Create(Grant: Int64);
    destructor Destroy; override;
    function Describe(out Description: TAbiGrantDescription): LongInt; override;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt; override;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt; override;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; override;
    property Grant: Int64 read FGrant;
  end;

  TGrantInterrupt = class(TDeviceInterrupt)
  private
    FHandle: Int64;
  public
    constructor Create(Handle: Int64; AIndex: LongWord);
    destructor Destroy; override;
    function WaitHandle: Int64; override;
    procedure WaitFor(TimeoutMilliseconds: LongInt); override;
    function Take(out Count: QWord): LongInt; override;
    function Acknowledge: LongInt; override;
  end;

{ A kernel call's result as an Abi error (ErrorNone for 0 and up). }
function StatusOf(CallResult: Int64): LongInt;

implementation

uses
  Sys.Kernel,
  Sys.Objects;

function StatusOf(CallResult: Int64): LongInt;
begin
  if CallResult >= 0 then
    Result := ErrorNone
  else
    Result := LongInt(-CallResult);
end;

constructor TGrantBus.Create(Grant: Int64);
begin
  inherited Create;
  FGrant := Grant;
end;

destructor TGrantBus.Destroy;
begin
  if FGrant >= 0 then
    CloseHandle(FGrant);
  inherited Destroy;
end;

function TGrantBus.Describe(out Description: TAbiGrantDescription): LongInt;
begin
  Description := Default(TAbiGrantDescription);
  Description.Size := SizeOf(Description);
  Result := StatusOf(KernelControlHandleWithData(FGrant, ControlGrantDescribe, @Description, SizeOf(Description),
    ControlDataIn or ControlDataOut));
end;

function TGrantBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
var
  Access: TAbiGrantMemoryAccess;
begin
  Access := Default(TAbiGrantMemoryAccess);
  Access.Size := SizeOf(Access);
  Access.Index := Index;
  Access.Offset := Offset;
  Access.Width := Width;
  Result := StatusOf(KernelControlHandleWithData(FGrant, ControlGrantReadMemory, @Access, SizeOf(Access),
    ControlDataIn or ControlDataOut));
  Value := Access.Value;
end;

function TGrantBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
var
  Access: TAbiGrantMemoryAccess;
begin
  Access := Default(TAbiGrantMemoryAccess);
  Access.Size := SizeOf(Access);
  Access.Index := Index;
  Access.Offset := Offset;
  Access.Width := Width;
  Access.Value := Value;
  Result := StatusOf(KernelControlHandleWithData(FGrant, ControlGrantWriteMemory, @Access, SizeOf(Access),
    ControlDataIn));
end;

function TGrantBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
var
  Connection: TAbiGrantInterrupt;
  Handle: Int64;
begin
  Interrupt := nil;
  Connection := Default(TAbiGrantInterrupt);
  Connection.Size := SizeOf(Connection);
  Connection.Index := Index;
  Handle := KernelControlHandleWithData(FGrant, ControlGrantConnectInterrupt, @Connection, SizeOf(Connection),
    ControlDataIn);
  Result := StatusOf(Handle);
  if Result = ErrorNone then
    Interrupt := TGrantInterrupt.Create(Handle, Index);
end;

constructor TGrantInterrupt.Create(Handle: Int64; AIndex: LongWord);
begin
  inherited Create;
  FHandle := Handle;
  Index := AIndex;
end;

destructor TGrantInterrupt.Destroy;
begin
  if FHandle >= 0 then
    CloseHandle(FHandle);
  inherited Destroy;
end;

function TGrantInterrupt.WaitHandle: Int64;
begin
  Result := FHandle;
end;

procedure TGrantInterrupt.WaitFor(TimeoutMilliseconds: LongInt);
begin
  WaitForHandles([FHandle], TimeoutMilliseconds);
end;

function TGrantInterrupt.Take(out Count: QWord): LongInt;
var
  State: TAbiInterruptState;
begin
  State := Default(TAbiInterruptState);
  State.Size := SizeOf(State);
  Result := StatusOf(KernelControlHandleWithData(FHandle, ControlInterruptTake, @State, SizeOf(State),
    ControlDataIn or ControlDataOut));
  Count := State.Count;
end;

function TGrantInterrupt.Acknowledge: LongInt;
var
  State: TAbiInterruptState;
begin
  State := Default(TAbiInterruptState);
  State.Size := SizeOf(State);
  Result := StatusOf(KernelControlHandleWithData(FHandle, ControlInterruptAcknowledge, @State, SizeOf(State),
    ControlDataIn));
end;

end.
