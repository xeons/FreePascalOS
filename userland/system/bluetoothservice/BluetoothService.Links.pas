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
  What a profile sends on and hears from. A profile (SDP, AVDTP,
  AVRCP, the hands-free gateway, GATT, HOGP) is written against
  TBluetoothChannel and THidSink, so the tests drive it with a
  modelled remote; the service gives it the kernel's channels
  (BluetoothService.Channels: /dev/l2cap, /dev/rfcomm, /dev/uhid).
  Pure.
}
unit BluetoothService.Links;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

type
  TBluetoothChannel = class
  public
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    { The largest SDU the peer takes (L2CAP's outgoing MTU). }
    SendMtu: LongWord;
    { False if it could not be sent (the queue is full, or closed). }
    function Send(Data: PByte; Length: LongWord): Boolean; virtual; abstract;
    function SendBytes(const Data: TBytes): Boolean;
  end;

  { Where a profile's HID reports go (an open of /dev/uhid in the
    service, a list in the tests). }
  THidSink = class
  public
    function Make(const Name: string; Bus: Word; Vendor, Product, Version: LongWord;
      const Descriptor: TBytes): LongInt; virtual; abstract;
    function Input(Data: PByte; Length: LongWord): Boolean; virtual; abstract;
  end;


implementation

function TBluetoothChannel.SendBytes(const Data: TBytes): Boolean;
begin
  if Length(Data) = 0 then
    Exit(Send(nil, 0));
  Result := Send(@Data[0], Length(Data));
end;

end.
