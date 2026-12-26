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
  CDC Ethernet (Linux's drivers/net/usb/cdc_ether.c): the Ethernet
  Control Model's devices (class 02h subclass 06h, a control interface
  with a union to a data interface whose setting 1 has the bulk
  endpoints), and CDC MDLM wireless modems, as usbnet minidrivers.

  The table is cdc_ether's products[] in its order: the products whose
  "CDC Ethernet" is not (driver_info 0: Zaurus, Novatel, Dell, HP,
  Huawei, Realtek's RTL8153, Lenovo, Aquantia, ASIX and others, which
  have their own drivers) come first and are declined; then the WWAN
  modules (wwan_info), ZTE's (zte_cdc_info: a locally administered
  address replaced, the destination address fixed), the AMI BMC
  (ami_bmc_info: link from its notifications) and the class rules.

  Binding (usbnet_cdc_bind): the union and Ethernet descriptors
  (usbnet_generic_cdc_bind), the data interface claimed, its setting
  with the bulk endpoints chosen (SET_INTERFACE), the packet filter set
  (directed and broadcast), the address from the iMACAddress string.
  The notifications (usbnet_cdc_status): NETWORK_CONNECTION is the link,
  SPEED_CHANGE the speeds.
}
unit Drivers.UsbCdcEther;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterCdcEtherDriver;

implementation

uses
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.UsbDescriptors,
  Drivers.UsbCore,
  Drivers.UsbInterfaces,
  Drivers.UsbNetFraming,
  Drivers.UsbNet;

const
  DriverName = 'cdc_ether';

function ZteBind(Net: PUsbNet): Boolean;
begin
  Result := UsbNetCdcBind(Net);
  if Result and ((Net^.Address[0] and $02) <> 0) then
    UsbNetRandomAddress(Net);
end;

{ usbnet_cdc_zte_rx_fixup: a frame to a locally administered address
  gets the device's address as its destination. }
function ZteRxFixup(Net: PUsbNet; Data: PByte; Length: LongWord): Boolean;
var
  Index: Integer;
begin
  Result := True;
  if (Length >= EthernetHeaderBytes) and ((Data[0] and $02) <> 0) then
    for Index := 0 to 5 do
      Data[Index] := Net^.Address[Index];
  UsbNetReceive(Net, Data, Length);
end;

{ usbnet_cdc_zte_status: the link from every NETWORK_CONNECTION. }
procedure ZteStatus(Net: PUsbNet; Data: PByte; Length: LongWord);
begin
  if Length < CdcNotificationBytes then
    Exit;
  if Data[1] <> CdcNotifyNetworkConnection then
  begin
    UsbNetCdcStatus(Net, Data, Length);
    Exit;
  end;
  UsbNetLinkChange(Net, ReadLe16(@Data[2]) <> 0, False);
end;

const
  CdcInfo: TUsbNetInfo = (
    Description: 'CDC Ethernet Device';
    Flags: UsbNetFlagEther or UsbNetFlagPointToPoint;
    Data: 0;
    Bind: @UsbNetCdcBind; Unbind: nil; Reset: nil; CheckConnect: nil;
    Status: @UsbNetCdcStatus; LinkReset: nil; RxFixup: nil; TxFixup: nil;
    SetRxMode: @UsbNetCdcUpdateFilter);
  AmiBmcInfo: TUsbNetInfo = (
    Description: 'AMI BMC USB Ethernet';
    Flags: UsbNetFlagEther or UsbNetFlagPointToPoint or UsbNetFlagLinkInterrupt;
    Data: 0;
    Bind: @UsbNetCdcBind; Unbind: nil; Reset: nil; CheckConnect: nil;
    Status: @UsbNetCdcStatus; LinkReset: nil; RxFixup: nil; TxFixup: nil;
    SetRxMode: @UsbNetCdcUpdateFilter);
  ZteCdcInfo: TUsbNetInfo = (
    Description: 'ZTE CDC Ethernet Device';
    Flags: UsbNetFlagEther or UsbNetFlagPointToPoint;
    Data: 0;
    Bind: @ZteBind; Unbind: nil; Reset: nil; CheckConnect: nil;
    Status: @ZteStatus; LinkReset: nil; RxFixup: @ZteRxFixup; TxFixup: nil;
    SetRxMode: @UsbNetCdcUpdateFilter);
  WwanInfo: TUsbNetInfo = (
    Description: 'Mobile Broadband Network Device';
    Flags: UsbNetFlagWwan;
    Data: 0;
    Bind: @UsbNetCdcBind; Unbind: nil; Reset: nil; CheckConnect: nil;
    Status: @UsbNetCdcStatus; LinkReset: nil; RxFixup: nil; TxFixup: nil;
    SetRxMode: @UsbNetCdcUpdateFilter);

var
  Matches: array[0..52] of TDeviceMatch;
  Driver: TDriverDescription;

function ProbeCdcEther(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Match: PDeviceMatch;
begin
  Match := UsbNetMatch(Usb, UsbInterface, @Matches[0]);
  Result := (Match <> nil) and UsbNetProbe(Usb, UsbInterface, PUsbNetInfo(Match^.Data), DriverName);
end;

procedure RegisterCdcEtherDriver;
begin
  Matches[0] := UsbDeviceInterfaceMatch($04DD, $8004, $02, $06, $00, nil);
  Matches[1] := UsbDeviceInterfaceMatch($04DD, $8005, $02, $06, $00, nil);
  Matches[2] := UsbDeviceInterfaceMatch($04DD, $8005, $02, $0A, $00, nil);
  Matches[3] := UsbDeviceInterfaceMatch($04DD, $8006, $02, $06, $00, nil);
  Matches[4] := UsbDeviceInterfaceMatch($04DD, $8006, $02, $0A, $00, nil);
  Matches[5] := UsbDeviceInterfaceMatch($04DD, $8007, $02, $06, $00, nil);
  Matches[6] := UsbDeviceInterfaceMatch($04DD, $8007, $02, $0A, $00, nil);
  Matches[7] := UsbDeviceInterfaceMatch($04DD, $9031, $02, $06, $00, nil);
  Matches[8] := UsbDeviceInterfaceMatch($04DD, $9032, $02, $06, $00, nil);
  Matches[9] := UsbDeviceInterfaceMatch($04DD, $9032, $02, $0A, $00, nil);
  Matches[10] := UsbDeviceInterfaceMatch($04DD, $9050, $02, $06, $00, nil);
  Matches[11] := UsbDeviceInterfaceMatch($07B4, $0F02, $02, $06, $00, nil);
  Matches[12] := UsbDeviceInterfaceMatch($1004, $61AA, $02, $06, $00, nil);
  Matches[13] := UsbDeviceInterfaceMatch($046D, $C11F, $02, $0A, $00, nil);
  Matches[14] := UsbDeviceInterfaceMatch($1410, $B001, $02, $06, $00, nil);
  Matches[15] := UsbDeviceInterfaceMatch($1410, $9010, $02, $06, $00, nil);
  Matches[16] := UsbDeviceInterfaceMatch($413C, $8195, $02, $06, $00, nil);
  Matches[17] := UsbDeviceInterfaceMatch($413C, $8196, $02, $06, $00, nil);
  Matches[18] := UsbDeviceInterfaceMatch($413C, $819B, $02, $06, $00, nil);
  Matches[19] := UsbDeviceInterfaceMatch($1410, $9011, $02, $06, $00, nil);
  Matches[20] := UsbDeviceInterfaceMatch($03F0, $421D, $02, $06, $00, nil);
  Matches[21] := UsbDeviceInterfaceMatch($16D5, $650A, $02, $06, $00, nil);
  Matches[22] := UsbDeviceInterfaceNumberMatch($12D1, $14AC, $01, nil);
  Matches[23] := UsbDeviceInterfaceMatch($0BDA, $8153, $02, $06, $00, nil);
  Matches[24] := UsbDeviceInterfaceMatch($17EF, $721E, $02, $06, $00, nil);
  Matches[25] := UsbDeviceInterfaceMatch($17EF, $A359, $02, $06, $00, nil);
  Matches[26] := UsbDeviceInterfaceMatch($2ECA, $C101, $02, $06, $00, nil);
  Matches[27] := UsbDeviceInterfaceMatch($0B95, $2790, $02, $06, $00, nil);
  Matches[28] := UsbDeviceInterfaceMatch($0B95, $2791, $02, $06, $00, nil);
  Matches[29] := UsbDeviceInterfaceMatch($20F4, $E05A, $02, $06, $00, nil);
  Matches[30] := UsbDeviceInterfaceMatch($1C04, $0015, $02, $06, $00, nil);
  Matches[31] := UsbDeviceInterfaceMatch($19D2, $1003, $02, $06, $00, @WwanInfo);
  Matches[32] := UsbDeviceInterfaceMatch($19D2, $1015, $02, $06, $00, @WwanInfo);
  Matches[33] := UsbDeviceInterfaceMatch($19D2, $1173, $02, $06, $00, @WwanInfo);
  Matches[34] := UsbDeviceInterfaceMatch($19D2, $1177, $02, $06, $00, @WwanInfo);
  Matches[35] := UsbDeviceInterfaceMatch($19D2, $1181, $02, $06, $00, @WwanInfo);
  Matches[36] := UsbVendorInterfaceMatch($1BC7, $02, $06, $00, @WwanInfo);
  Matches[37] := UsbDeviceInterfaceMatch($413C, $81BA, $02, $06, $00, @WwanInfo);
  Matches[38] := UsbDeviceInterfaceMatch($12D1, $15C1, $02, $06, $00, @WwanInfo);
  Matches[39] := UsbVendorInterfaceMatch($19D2, $02, $06, $00, @ZteCdcInfo);
  Matches[40] := UsbDeviceInterfaceMatch($1546, $1143, $02, $06, $00, @WwanInfo);
  Matches[41] := UsbDeviceInterfaceMatch($1546, $1104, $02, $06, $00, @WwanInfo);
  Matches[42] := UsbDeviceInterfaceMatch($1546, $1313, $02, $06, $00, @WwanInfo);
  Matches[43] := UsbDeviceInterfaceMatch($1546, $1343, $02, $06, $00, @WwanInfo);
  Matches[44] := UsbDeviceInterfaceMatch($1E2D, $0061, $02, $06, $00, @WwanInfo);
  Matches[45] := UsbDeviceInterfaceMatch($1E2D, $0055, $02, $06, $00, @WwanInfo);
  Matches[46] := UsbDeviceInterfaceMatch($1E2D, $005B, $02, $06, $00, @WwanInfo);
  Matches[47] := UsbDeviceInterfaceMatch($1E2D, $0069, $02, $06, $00, @WwanInfo);
  Matches[48] := UsbDeviceInterfaceMatch($046B, $FFB0, $02, $06, $00, @AmiBmcInfo);
  Matches[49] := UsbInterfaceClassMatch($02, $06, $00, @CdcInfo);
  Matches[50] := UsbInterfaceClassMatch($02, $0A, $00, @WwanInfo);
  Matches[51] := UsbVendorInterfaceMatch($12D1, $02, $06, $FF, @WwanInfo);
  Matches[52] := EndOfMatches;
  RegisterUsbInterfaceDriver(Driver, DriverName, @Matches[0], @ProbeCdcEther);
  SetUsbInterfaceDriverStop(Driver, @UsbNetStop, @UsbNetFree);
end;

end.
