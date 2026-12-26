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
  ASIX AX88179 and AX88178A USB Gigabit Ethernet (Linux 7.3.7's
  drivers/net/usb/ax88179_178a.c) as a usbnet minidriver: its 13
  devices' driver_info entries, with the sequences and framing of
  Drivers.Ax88179Rules over usbnet's vendor requests.
}
unit Drivers.UsbAx88179;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterAx88179Driver;

implementation

uses
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Io.NetworkAdapters,
  Drivers.UsbDescriptors,
  Drivers.UsbCore,
  Drivers.UsbInterfaces,
  Drivers.UsbNetFraming,
  Drivers.UsbNet,
  Drivers.Ax88179Rules;

const
  DriverName = 'ax88179_178a';
  VendorIn = $C0;
  VendorOut = $40;
  { The largest of the link's bulk IN sizes (1024 * (18h + 2)): the
    repeating read is not resized at a link change. }
  ReceiveBytes = 1024 * ($18 + 2);

type
  PAxContext = ^TAxContext;
  TAxContext = record
    Net: PUsbNet;
    State: TAx88179State;
    Access: TAx88179Access;
  end;

function Context(Net: PUsbNet): PAxContext;
begin
  Result := PAxContext(Net^.Data[0]);
end;

function ReadRequest(Context: Pointer; Command: Byte; Value, Index, Size: Word; Data: PByte): LongInt;
begin
  Result := UsbNetReadCommand(PUsbNet(Context), Command, VendorIn, Value, Index, Data, Size);
end;

function WriteRequest(Context: Pointer; Command: Byte; Value, Index, Size: Word; Data: PByte): LongInt;
begin
  if UsbNetWriteCommand(PUsbNet(Context), Command, VendorOut, Value, Index, Data, Size) then
    Result := Size
  else
    Result := -1;
end;

procedure SleepRequest(Context: Pointer; Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

function NowRequest(Context: Pointer): QWord;
begin
  Result := UptimeMilliseconds;
end;

procedure CopyAddress(Net: PUsbNet; Ax: PAxContext; ToChip: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if ToChip then
      Ax^.State.Address[Index] := Net^.Address[Index]
    else
      Net^.Address[Index] := Ax^.State.Address[Index];
end;

procedure Reset(Net: PUsbNet; Ax: PAxContext);
begin
  CopyAddress(Net, Ax, True);
  Ax^.State.Mtu := Net^.Mtu;
  Ax88179Reset(Ax^.Access, Ax^.State);
  CopyAddress(Net, Ax, False);
  UsbNetLinkChange(Net, False, False);
end;

{ ax88179_bind. }
function Bind(Net: PUsbNet): Boolean;
var
  Ax: PAxContext;
begin
  Result := UsbNetGetEndpoints(Net, UsbNetInterfaceNumber(Net));
  if not Result then
    Exit;
  Ax := PAxContext(AllocateZeroedKernelMemory(SizeOf(TAxContext)));
  if Ax = nil then
    Exit(False);
  Ax^.Net := Net;
  Ax^.Access.Context := Net;
  Ax^.Access.Read := @ReadRequest;
  Ax^.Access.Write := @WriteRequest;
  Ax^.Access.Sleep := @SleepRequest;
  Ax^.Access.Milliseconds := @NowRequest;
  Net^.Data[0] := PtrUInt(Ax);
  Reset(Net, Ax);
  Net^.RxUrbSize := ReceiveBytes;
end;

procedure Unbind(Net: PUsbNet);
var
  Ax: PAxContext;
begin
  Ax := Context(Net);
  if Ax = nil then
    Exit;
  Ax88179Unbind(Ax^.Access);
  Net^.Data[0] := 0;
  FreeKernelMemory(Ax);
end;

{ ax88179_net_reset. }
function NetReset(Net: PUsbNet): Boolean;
var
  Ax: PAxContext;
begin
  Ax := Context(Net);
  CopyAddress(Net, Ax, True);
  Ax^.State.Mtu := Net^.Mtu;
  Ax88179NetReset(Ax^.Access, Ax^.State);
  CopyAddress(Net, Ax, False);
  Result := True;
end;

procedure Stop(Net: PUsbNet);
begin
  Ax88179Stop(Context(Net)^.Access);
end;

{ ax88179_status, at dispatch level. }
procedure Status(Net: PUsbNet; Data: PByte; Length: LongWord);
var
  Link: Boolean;
begin
  if not Ax88179StatusLink(Data, Length, Link) then
    Exit;
  if UsbNetCarrierOk(Net) <> Link then
    UsbNetLinkChange(Net, Link, True);
end;

{ ax88179_link_reset (the device's thread). }
function LinkReset(Net: PUsbNet): Boolean;
var
  Ax: PAxContext;
begin
  Ax := Context(Net);
  Ax^.State.Mtu := Net^.Mtu;
  Ax88179LinkReset(Ax^.Access, Ax^.State);
  if Ax^.State.LinkUp then
  begin
    UsbNetSetSpeeds(Net, Ax^.State.SpeedMegabits * 1000000, Ax^.State.SpeedMegabits * 1000000);
    Net^.Card.Link.FullDuplex := Ax^.State.FullDuplex;
    UsbNetLinkChange(Net, True, False);
    UsbNetWrite(Net, 'ax88179 - Link status is: 1');
  end
  else
    UsbNetWrite(Net, 'ax88179 - Link status is: 0');
  Result := True;
end;

procedure Deliver(Context: Pointer; Frame: PByte; Length: LongWord);
begin
  UsbNetReceive(PUsbNet(Context), Frame, Length);
end;

function RxFixup(Net: PUsbNet; Data: PByte; Length: LongWord): Boolean;
var
  Errors: LongWord;
begin
  Errors := 0;
  Result := TakeAx88179Transfer(Data, Length, @Deliver, Net, Errors);
  Net^.Card.Statistics.ReceiveErrors := Net^.Card.Statistics.ReceiveErrors + Errors;
end;

{ ax88179_tx_fixup: one frame a transfer. }
function TxFixup(Net: PUsbNet; const Frames: array of TUsbNetFrame; Count: Integer; Buffer: PByte;
  Capacity: LongWord; out Taken: Integer): LongWord;
begin
  Taken := 0;
  Result := 0;
  if (Count = 0) or (Frames[0].Length + AxTxHeaderBytes > Capacity) then
    Exit;
  Result := BuildAx88179Frame(Frames[0].Data, Frames[0].Length, Net^.MaximumPacket, Buffer);
  Taken := 1;
end;

{ ax88179_set_multicast (the device's thread). }
procedure SetRxMode(Net: PUsbNet);
var
  Ax: PAxContext;
  Addresses: array[0..UsbNetMaximumMulticast - 1] of TEthernetAddress;
  Count: LongWord;
  Index: LongWord;
begin
  Ax := Context(Net);
  Count := Net^.MulticastCount;
  Index := 0;
  while (Index < Count) and (Index < UsbNetMaximumMulticast) do
  begin
    Addresses[Index] := Net^.MulticastAddresses[Index];
    Inc(Index);
  end;
  Ax88179SetMulticast(Ax^.Access, Ax^.State, Net^.Promiscuous, Net^.AllMulticast, @Addresses[0], Count);
end;

const
  Flags = UsbNetFlagEther or UsbNetFlagFramingAx;

  Ax88179Info: TUsbNetInfo = (
    Description: 'ASIX AX88179 USB 3.0 Gigabit Ethernet'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  Ax88178aInfo: TUsbNetInfo = (
    Description: 'ASIX AX88178A USB 2.0 Gigabit Ethernet'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  CypressGx3Info: TUsbNetInfo = (
    Description: 'Cypress GX3 SuperSpeed to Gigabit Ethernet Controller'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  DlinkDub1312Info: TUsbNetInfo = (
    Description: 'D-Link DUB-1312 USB 3.0 to Gigabit Ethernet Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  SitecomInfo: TUsbNetInfo = (
    Description: 'Sitecom USB 3.0 to Gigabit Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  SamsungInfo: TUsbNetInfo = (
    Description: 'Samsung USB Ethernet Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  LenovoInfo: TUsbNetInfo = (
    Description: 'Lenovo OneLinkDock Gigabit LAN'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  BelkinInfo: TUsbNetInfo = (
    Description: 'Belkin USB Ethernet Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  ToshibaInfo: TUsbNetInfo = (
    Description: 'Toshiba USB Ethernet Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  MctInfo: TUsbNetInfo = (
    Description: 'MCT USB 3.0 Gigabit Ethernet Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  AtUmc2000Info: TUsbNetInfo = (
    Description: 'AT-UMC2000 USB 3.0/USB 3.1 Gen 1 to Gigabit Ethernet Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  AtUmc200Info: TUsbNetInfo = (
    Description: 'AT-UMC200 USB 3.0/USB 3.1 Gen 1 to Fast Ethernet Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);
  AtUmc2000SpInfo: TUsbNetInfo = (
    Description: 'AT-UMC2000/SP USB 3.0/USB 3.1 Gen 1 to Gigabit Ethernet Adapter'; Flags: Flags; Data: 0;
    Bind: @Bind; Unbind: @Unbind; Reset: @NetReset; CheckConnect: nil; Status: @Status; LinkReset: @LinkReset;
    RxFixup: @RxFixup; TxFixup: @TxFixup; SetRxMode: @SetRxMode; Stop: @Stop);

var
  Driver: TDriverDescription;
  Matches: array[0..13] of TDeviceMatch;

function Probe(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Match: PDeviceMatch;
begin
  Match := UsbNetMatch(Device, UsbInterface, @Matches[0]);
  Result := (Match <> nil) and UsbNetProbe(Device, UsbInterface, PUsbNetInfo(Match^.Data), DriverName);
end;

procedure RegisterAx88179Driver;
begin
  Matches[0] := UsbDeviceInterfaceMatch($0B95, $1790, $FF, $FF, $00, @Ax88179Info);
  Matches[1] := UsbDeviceInterfaceMatch($0B95, $178A, $FF, $FF, $00, @Ax88178aInfo);
  Matches[2] := UsbDeviceInterfaceMatch($04B4, $3610, $FF, $FF, $00, @CypressGx3Info);
  Matches[3] := UsbDeviceInterfaceMatch($2001, $4A00, $FF, $FF, $00, @DlinkDub1312Info);
  Matches[4] := UsbDeviceInterfaceMatch($0DF6, $0072, $FF, $FF, $00, @SitecomInfo);
  Matches[5] := UsbDeviceInterfaceMatch($04E8, $A100, $FF, $FF, $00, @SamsungInfo);
  Matches[6] := UsbDeviceInterfaceMatch($17EF, $304B, $FF, $FF, $00, @LenovoInfo);
  Matches[7] := UsbDeviceInterfaceMatch($050D, $0128, $FF, $FF, $00, @BelkinInfo);
  Matches[8] := UsbDeviceInterfaceMatch($0930, $0A13, $FF, $FF, $00, @ToshibaInfo);
  Matches[9] := UsbDeviceInterfaceMatch($0711, $0179, $FF, $FF, $00, @MctInfo);
  Matches[10] := UsbDeviceInterfaceMatch($07C9, $000E, $FF, $FF, $00, @AtUmc2000Info);
  Matches[11] := UsbDeviceInterfaceMatch($07C9, $000F, $FF, $FF, $00, @AtUmc200Info);
  Matches[12] := UsbDeviceInterfaceMatch($07C9, $0010, $FF, $FF, $00, @AtUmc2000SpInfo);
  Matches[13] := EndOfMatches;
  RegisterUsbInterfaceDriver(Driver, DriverName, @Matches[0], @Probe);
  SetUsbInterfaceDriverStop(Driver, @UsbNetStop, @UsbNetFree);
end;

end.
