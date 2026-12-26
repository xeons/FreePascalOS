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
  The kernel's channels behind BluetoothService.Links' classes, for
  the profiles the service runs:

  - TKernelL2capChannel: an open of /dev/l2cap (Bluetooth.L2capDevice,
    as bluetoothd's L2CAP sockets): connect, listen, attach, the info,
    keep with a tag, and for AVDTP's media channel the hand-off to the
    kernel's A2DP source;
  - TKernelRfcommChannel: an open of /dev/rfcomm;
  - TUserHidDevice: an open of /dev/uhid (HOGP's and AVRCP's input
    devices).
}
unit BluetoothService.Channels;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  PendingBluetoothAbi,
  BluetoothService.Links;

type
  TKernelL2capChannel = class(TBluetoothChannel)
  public
    Handle: Int64;
    Info: TAbiL2capInfo;
    constructor Create;
    destructor Destroy; override;
    function Connect(const Target: TAbiBluetoothAddress; TargetType: Byte; Psm, Cid: Word; Mode: Byte;
      Security: LongWord): LongInt;
    function Listen(Psm, Cid: Word; Mode: Byte; Security: LongWord): LongInt;
    { The next channel a listener queued (False: none). }
    function NextIncoming(out Entry: TAbiL2capEntry): Boolean;
    function Attach(Id: LongWord): LongInt;
    { Reads the state (and clears the change that made it ready). }
    function Refresh: LongInt;
    function IsOpen: Boolean;
    function IsClosed: Boolean;
    function Keep(Tag: LongWord): LongInt;
    function HandToA2dp(const Configuration: TAbiA2dpConfiguration): LongInt;
    function SetStreaming(Streaming: Boolean): LongInt;
    function GetA2dp(out Configuration: TAbiA2dpConfiguration): LongInt;
    procedure Disconnect;
    { One SDU into Data: its length, 0 at the end, -1 when none waits. }
    function Receive(var Data: TBytes): LongInt;
    function Send(Data: PByte; Length: LongWord): Boolean; override;
  end;

  TKernelRfcommChannel = class(TBluetoothChannel)
  public
    Handle: Int64;
    Info: TAbiRfcommInfo;
    constructor Create;
    destructor Destroy; override;
    function Connect(const Target: TAbiBluetoothAddress; TargetType, ServerChannel: Byte): LongInt;
    function Listen(ServerChannel: Byte): LongInt;
    function NextIncoming(out Entry: TAbiRfcommEntry): Boolean;
    function Attach(Id: LongWord): LongInt;
    function Refresh: LongInt;
    function IsOpen: Boolean;
    function IsClosed: Boolean;
    function Keep(Tag: LongWord): LongInt;
    procedure Disconnect;
    function Receive(var Data: TBytes): LongInt;
    function Send(Data: PByte; Length: LongWord): Boolean; override;
  end;

  TUserHidDevice = class(THidSink)
  public
    Handle: Int64;
    destructor Destroy; override;
    function Make(const Name: string; Bus: Word; Vendor, Product, Version: LongWord;
      const Descriptor: TBytes): LongInt; override;
    function Input(Data: PByte; Length: LongWord): Boolean; override;
    { An output or feature report the kernel sent (False: none). }
    function NextOutput(out ReportType: Byte; out Report: TBytes): Boolean;
  end;

  { Lists the kept L2CAP and RFCOMM channels (after a restart). }
function ListKeptL2cap(out List: TAbiL2capList): Boolean;
function ListKeptRfcomm(out List: TAbiRfcommList): Boolean;

implementation

uses
  Sys.Kernel,
  Sys.Errors;

const
  L2capPath = '/dev/l2cap';
  RfcommPath = '/dev/rfcomm';
  UserHidPath = '/dev/uhid';

function Control(Handle: Int64; Code: LongWord; Data: Pointer; Size: QWord; Direction: LongWord): LongInt;
begin
  if Handle < 0 then
    Exit(ErrorBadHandle);
  Result := ErrorCodeOf(KernelControlHandleWithData(Handle, Code, Data, Size, Direction));
end;

function Number(Handle: Int64; Code: LongWord; Value: QWord): LongInt;
begin
  if Handle < 0 then
    Exit(ErrorBadHandle);
  Result := ErrorCodeOf(KernelControlHandle(Handle, Code, Value));
end;

{ --- L2CAP ---------------------------------------------------------------- }

constructor TKernelL2capChannel.Create;
begin
  inherited Create;
  Handle := KernelOpen(L2capPath, OpenRead or OpenWrite);
  SendMtu := 672;
end;

destructor TKernelL2capChannel.Destroy;
begin
  if Handle >= 0 then
    KernelClose(Handle);
  inherited Destroy;
end;

function TKernelL2capChannel.Connect(const Target: TAbiBluetoothAddress; TargetType: Byte; Psm, Cid: Word;
  Mode: Byte; Security: LongWord): LongInt;
var
  Request: TAbiL2capConnect;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Address := Target;
  Request.AddressType := TargetType;
  Request.Psm := Psm;
  Request.Cid := Cid;
  Request.Mode := Mode;
  Request.Security := Security;
  Address := Target;
  AddressType := TargetType;
  Result := Control(Handle, ControlL2capConnect, @Request, SizeOf(Request), ControlDataIn);
end;

function TKernelL2capChannel.Listen(Psm, Cid: Word; Mode: Byte; Security: LongWord): LongInt;
var
  Request: TAbiL2capListen;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Psm := Psm;
  Request.Cid := Cid;
  Request.Mode := Mode;
  Request.Security := Security;
  Result := Control(Handle, ControlL2capListen, @Request, SizeOf(Request), ControlDataIn);
end;

function TKernelL2capChannel.NextIncoming(out Entry: TAbiL2capEntry): Boolean;
begin
  FillChar(Entry, SizeOf(Entry), 0);
  Result := Control(Handle, ControlL2capNextIncoming, @Entry, SizeOf(Entry), ControlDataOut) = ErrorNone;
end;

function TKernelL2capChannel.Attach(Id: LongWord): LongInt;
begin
  Result := Number(Handle, ControlL2capAttach, Id);
  if Result = ErrorNone then
    Refresh;
end;

function TKernelL2capChannel.Refresh: LongInt;
begin
  FillChar(Info, SizeOf(Info), 0);
  Result := Control(Handle, ControlL2capGetInfo, @Info, SizeOf(Info), ControlDataOut);
  if Result <> ErrorNone then
    Exit;
  Address := Info.Address;
  AddressType := Info.AddressType;
  if Info.SendMtu > 0 then
    SendMtu := Info.SendMtu;
end;

function TKernelL2capChannel.IsOpen: Boolean;
begin
  Result := Info.State = L2capStateOpen;
end;

function TKernelL2capChannel.IsClosed: Boolean;
begin
  Result := (Info.State = L2capStateClosed) or (Handle < 0);
end;

function TKernelL2capChannel.Keep(Tag: LongWord): LongInt;
begin
  Result := Number(Handle, ControlL2capKeep, Tag);
end;

function TKernelL2capChannel.HandToA2dp(const Configuration: TAbiA2dpConfiguration): LongInt;
var
  Copy: TAbiA2dpConfiguration;
begin
  Copy := Configuration;
  Result := Control(Handle, ControlL2capHandToA2dp, @Copy, SizeOf(Copy), ControlDataIn);
end;

function TKernelL2capChannel.SetStreaming(Streaming: Boolean): LongInt;
begin
  Result := Number(Handle, ControlL2capSetStreaming, Ord(Streaming));
end;

function TKernelL2capChannel.GetA2dp(out Configuration: TAbiA2dpConfiguration): LongInt;
begin
  FillChar(Configuration, SizeOf(Configuration), 0);
  Result := Control(Handle, ControlL2capGetA2dp, @Configuration, SizeOf(Configuration), ControlDataOut);
end;

procedure TKernelL2capChannel.Disconnect;
begin
  Number(Handle, ControlL2capDisconnect, 0);
end;

function TKernelL2capChannel.Receive(var Data: TBytes): LongInt;
var
  Count: Int64;
begin
  SetLength(Data, L2capMaximumSdu);
  Count := KernelRead(Handle, @Data[0], L2capMaximumSdu);
  if Count < 0 then
  begin
    SetLength(Data, 0);
    Exit(-1);
  end;
  SetLength(Data, Count);
  Result := Count;
end;

function TKernelL2capChannel.Send(Data: PByte; Length: LongWord): Boolean;
begin
  Result := KernelWrite(Handle, Data, Length) = Length;
end;

{ --- RFCOMM --------------------------------------------------------------- }

constructor TKernelRfcommChannel.Create;
begin
  inherited Create;
  Handle := KernelOpen(RfcommPath, OpenRead or OpenWrite);
  SendMtu := 127;
end;

destructor TKernelRfcommChannel.Destroy;
begin
  if Handle >= 0 then
    KernelClose(Handle);
  inherited Destroy;
end;

function TKernelRfcommChannel.Connect(const Target: TAbiBluetoothAddress; TargetType, ServerChannel: Byte): LongInt;
var
  Request: TAbiRfcommConnect;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Address := Target;
  Request.AddressType := TargetType;
  Request.Channel := ServerChannel;
  Request.Security := L2capSecurityMedium;
  Address := Target;
  AddressType := TargetType;
  Result := Control(Handle, ControlRfcommConnect, @Request, SizeOf(Request), ControlDataIn);
end;

function TKernelRfcommChannel.Listen(ServerChannel: Byte): LongInt;
var
  Request: TAbiRfcommConnect;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Channel := ServerChannel;
  Request.Security := L2capSecurityMedium;
  Result := Control(Handle, ControlRfcommListen, @Request, SizeOf(Request), ControlDataIn);
end;

function TKernelRfcommChannel.NextIncoming(out Entry: TAbiRfcommEntry): Boolean;
begin
  FillChar(Entry, SizeOf(Entry), 0);
  Result := Control(Handle, ControlRfcommNextIncoming, @Entry, SizeOf(Entry), ControlDataOut) = ErrorNone;
end;

function TKernelRfcommChannel.Attach(Id: LongWord): LongInt;
begin
  Result := Number(Handle, ControlRfcommAttach, Id);
  if Result = ErrorNone then
    Refresh;
end;

function TKernelRfcommChannel.Refresh: LongInt;
begin
  FillChar(Info, SizeOf(Info), 0);
  Result := Control(Handle, ControlRfcommGetInfo, @Info, SizeOf(Info), ControlDataOut);
  if Result <> ErrorNone then
    Exit;
  Address := Info.Address;
  AddressType := Info.AddressType;
  if Info.Mtu > 0 then
    SendMtu := Info.Mtu;
end;

function TKernelRfcommChannel.IsOpen: Boolean;
begin
  Result := Info.State = L2capStateOpen;
end;

function TKernelRfcommChannel.IsClosed: Boolean;
begin
  Result := (Info.State = L2capStateClosed) or (Handle < 0);
end;

function TKernelRfcommChannel.Keep(Tag: LongWord): LongInt;
begin
  Result := Number(Handle, ControlRfcommKeep, Tag);
end;

procedure TKernelRfcommChannel.Disconnect;
begin
  Number(Handle, ControlRfcommDisconnect, 0);
end;

function TKernelRfcommChannel.Receive(var Data: TBytes): LongInt;
var
  Count: Int64;
begin
  SetLength(Data, 1024);
  Count := KernelRead(Handle, @Data[0], 1024);
  if Count < 0 then
  begin
    SetLength(Data, 0);
    Exit(-1);
  end;
  SetLength(Data, Count);
  Result := Count;
end;

function TKernelRfcommChannel.Send(Data: PByte; Length: LongWord): Boolean;
begin
  Result := KernelWrite(Handle, Data, Length) = Length;
end;

{ --- uhid ----------------------------------------------------------------- }

destructor TUserHidDevice.Destroy;
begin
  if Handle > 0 then
    KernelClose(Handle);
  inherited Destroy;
end;

function TUserHidDevice.Make(const Name: string; Bus: Word; Vendor, Product, Version: LongWord;
  const Descriptor: TBytes): LongInt;
var
  Request: ^TAbiUserHidCreate;
begin
  if (Length(Descriptor) = 0) or (Length(Descriptor) > BluetoothHidDescriptorMaximum) then
    Exit(ErrorInvalidArgument);
  if Handle <= 0 then
    Handle := KernelOpen(UserHidPath, OpenRead or OpenWrite);
  if Handle < 0 then
    Exit(ErrorCodeOf(Handle));
  New(Request);
  try
    FillChar(Request^, SizeOf(Request^), 0);
    StrPLCopy(@Request^.Name[0], Name, High(Request^.Name));
    Request^.Bus := Bus;
    Request^.Vendor := Vendor;
    Request^.Product := Product;
    Request^.Version := Version;
    Request^.DescriptorLength := Length(Descriptor);
    Move(Descriptor[0], Request^.Descriptor[0], Length(Descriptor));
    Result := Control(Handle, ControlUserHidCreate, Request, SizeOf(Request^), ControlDataIn);
  finally
    Dispose(Request);
  end;
end;

function TUserHidDevice.Input(Data: PByte; Length: LongWord): Boolean;
begin
  Result := (Handle > 0) and (KernelWrite(Handle, Data, Length) = Length);
end;

function TUserHidDevice.NextOutput(out ReportType: Byte; out Report: TBytes): Boolean;
var
  Event: ^TAbiUserHidEvent;
begin
  Result := False;
  ReportType := 0;
  SetLength(Report, 0);
  if Handle <= 0 then
    Exit;
  New(Event);
  try
    while KernelRead(Handle, Event, SizeOf(Event^)) = SizeOf(Event^) do
      if Event^.Kind = UserHidEventOutput then
      begin
        ReportType := Event^.ReportType;
        SetLength(Report, Event^.Size);
        if Event^.Size > 0 then
          Move(Event^.Data[0], Report[0], Event^.Size);
        Exit(True);
      end;
  finally
    Dispose(Event);
  end;
end;

function ListKeptL2cap(out List: TAbiL2capList): Boolean;
var
  Handle: Int64;
begin
  FillChar(List, SizeOf(List), 0);
  Handle := KernelOpen(L2capPath, OpenRead or OpenWrite);
  if Handle < 0 then
    Exit(False);
  Result := Control(Handle, ControlL2capListKept, @List, SizeOf(List), ControlDataOut) = ErrorNone;
  KernelClose(Handle);
end;

function ListKeptRfcomm(out List: TAbiRfcommList): Boolean;
var
  Handle: Int64;
begin
  FillChar(List, SizeOf(List), 0);
  Handle := KernelOpen(RfcommPath, OpenRead or OpenWrite);
  if Handle < 0 then
    Exit(False);
  Result := Control(Handle, ControlRfcommListKept, @List, SizeOf(List), ControlDataOut) = ErrorNone;
  KernelClose(Handle);
end;

end.
