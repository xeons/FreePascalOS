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
  CDC NCM (Linux's drivers/net/usb/cdc_ncm.c): the Network Control
  Model's devices (class 02h subclass 0Dh: USB Ethernet adapters like
  the RTL8156's NCM mode, docks, phones, LTE modules), as a usbnet
  minidriver. Frames travel in transfer blocks (NTB16, or NTB32 when a
  driver prefers it): a header, a datagram pointer table and the
  frames, many to a transfer.

  The bind (cdc_ncm_bind_common): the union, Ethernet and NCM
  descriptors on the control interface, the data interface claimed and
  reset (setting 1, then 0), GET_NTB_PARAMETERS, CRC mode off, the NTB
  format, setting 1 again for the bulk endpoints, the address from the
  iMACAddress string, then the sizes (cdc_ncm_setup: SET_NTB_INPUT_SIZE
  for the 16 KiB receive default, the transmit size, alignment and
  remainder, GET and SET_MAX_DATAGRAM_SIZE). An NCM/MBIM function is
  taken in its NCM setting (prefer_mbim off: there is no MBIM driver).

  Sending (cdc_ncm_fill_tx_frame): the frames waiting go into one block
  (up to wNtbOutMaxDatagrams, 40 at most), padded to the full size when
  past min_tx_pkt; Linux's 400 microsecond coalescing timer has no
  counterpart: the queue is what waits. Receiving (cdc_ncm_rx_fixup):
  every datagram of every NDP of a block.
}
unit Drivers.UsbCdcNcm;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterCdcNcmDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Scheduler,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.UsbDescriptors,
  Drivers.UsbCore,
  Drivers.UsbInterfaces,
  Drivers.UsbNetFraming,
  Drivers.UsbNet;

const
  DriverName = 'cdc_ncm';
  ClassToInterface = $21;
  StandardToInterface = $01;
  RequestSetInterface = 11;

type
  PNcmContext = ^TNcmContext;
  TNcmContext = record
    State: TNcmState;
    FilteringSupported: Boolean;
  end;

function ContextOf(Net: PUsbNet): PNcmContext;
begin
  Result := PNcmContext(Net^.Data[0]);
end;

function SetInterface(Net: PUsbNet; Number, Alternate: Byte): Boolean;
begin
  Result := UsbControlTransfer(Net^.Usb, StandardToInterface, RequestSetInterface, Alternate, Number, nil, 0);
end;

{ cdc_ncm_find_endpoints over a setting: the first bulk IN and OUT and
  interrupt IN with a packet size, those not found yet. }
procedure FindEndpoints(Net: PUsbNet; const Setting: TUsbNetSetting);
var
  Index: Integer;
  Endpoint: TUsbNetEndpoint;
  IsIn: Boolean;
begin
  for Index := 0 to Setting.EndpointCount - 1 do
  begin
    Endpoint := Setting.Endpoints[Index];
    if (Endpoint.MaximumPacket and $7FF) = 0 then
      Continue;
    IsIn := (Endpoint.Address and $80) <> 0;
    case Endpoint.Attributes and 3 of
      UsbTransferInterrupt:
        if IsIn and not Net^.Status.Present then
          Net^.Status := Endpoint;
      UsbTransferBulk:
        if IsIn then
        begin
          if not Net^.Endpoints.BulkIn.Present then
            Net^.Endpoints.BulkIn := Endpoint;
        end
        else if not Net^.Endpoints.BulkOut.Present then
          Net^.Endpoints.BulkOut := Endpoint;
    end;
  end;
end;

function SettingOf(Net: PUsbNet; Number, Alternate: Byte; out Setting: TUsbNetSetting): Boolean;
var
  Settings: array[0..MaximumScannedSettings - 1] of TUsbNetSetting;
  Count, Index: Integer;
begin
  Count := UsbNetSettings(Net, Number, Settings);
  for Index := 0 to Count - 1 do
    if Settings[Index].Alternate = Alternate then
    begin
      Setting := Settings[Index];
      Exit(True);
    end;
  Result := False;
end;

{ cdc_ncm_max_dgram_size. }
function MaximumDatagram(Net: PUsbNet): LongWord;
begin
  if Net^.Cdc.Header.HasEthernet then
    Result := Net^.Cdc.Header.MaximumSegment
  else
    Result := NcmMaximumDatagram;
end;

{ cdc_ncm_set_dgram_size's requests. }
procedure SetDatagramSize(Net: PUsbNet; Context: PNcmContext);
var
  Value: array[0..1] of Byte;
begin
  if (Net^.Cdc.Header.NcmCapabilities and NcmCapabilityMaximumDatagramSize) <> 0 then
    if UsbNetReadCommand(Net, CdcGetMaximumDatagramSize, ClassToInterface, 0, Net^.Cdc.ControlNumber, @Value[0],
      2) = 2 then
      if ReadLe16(@Value[0]) <> Context^.State.MaximumDatagramSize then
      begin
        WriteLe16(@Value[0], Context^.State.MaximumDatagramSize);
        if not UsbNetWriteCommand(Net, CdcSetMaximumDatagramSize, ClassToInterface, 0, Net^.Cdc.ControlNumber,
          @Value[0], 2) then
          UsbNetWrite(Net, 'SET_MAX_DATAGRAM_SIZE failed');
      end;
  if Net^.Mtu > Context^.State.MaximumDatagramSize - EthernetHeaderBytes then
    Net^.Mtu := Context^.State.MaximumDatagramSize - EthernetHeaderBytes;
end;

function BindCommon(Net: PUsbNet; DataSetting: Byte; DriverFlags: LongWord): Boolean;
var
  Context: PNcmContext;
  Control: TUsbNetSetting;
  DataEndpoints: TUsbNetSetting;
  Parameters: array[0..NcmParametersBytes - 1] of Byte;
  Format: Integer;
  RxAsked: LongWord;
  Size: array[0..3] of Byte;
  Data: PByte;
begin
  Result := False;
  if not SettingOf(Net, UsbNetInterfaceNumber(Net), 0, Control) then
    Exit;
  Data := Net^.Usb^.Configuration;
  ZeroMemory(@Net^.Cdc, SizeOf(Net^.Cdc));
  if Control.ExtraLength <> 0 then
    ParseCdcHeader(@Data[Control.ExtraOffset], Control.ExtraLength, Net^.Cdc.Header);
  Net^.Cdc.ControlNumber := UsbNetInterfaceNumber(Net);
  if not Net^.Cdc.Header.HasUnion or (FindUsbInterface(Net^.Usb^.Interfaces, Net^.Cdc.Header.Slave) = nil) then
  begin
    { The IAD fallback (an association of two without a union) is not
      read: the configuration's associations are not kept. }
    UsbNetWrite(Net, 'CDC Union missing and no IAD found');
    Exit;
  end;
  Net^.Cdc.DataNumber := Net^.Cdc.Header.Slave;
  if not Net^.Cdc.Header.HasEthernet or not Net^.Cdc.Header.HasNcm then
  begin
    UsbNetWrite(Net, 'NCM or ECM functional descriptors missing');
    Exit;
  end;
  if Net^.Cdc.DataNumber <> Net^.Cdc.ControlNumber then
  begin
    if not UsbClaimInterface(Net^.Usb, Net^.Cdc.DataNumber) then
    begin
      UsbNetWrite(Net, 'failed to claim data intf');
      Exit;
    end;
    Net^.Cdc.HasData := True;
  end;
  Context := PNcmContext(AllocateZeroedKernelMemory(SizeOf(TNcmContext)));
  if Context = nil then
    Exit;
  Net^.Data[0] := PtrUInt(Context);
  Context^.FilteringSupported := (Net^.Cdc.Header.NcmCapabilities and NcmCapabilityEthernetFilter) <> 0;
  { Reset the data interface: some devices reset only when configured
    first. }
  if (DriverFlags and MbimFlagAvoidAltsettingToggle) = 0 then
    SetInterface(Net, Net^.Cdc.DataNumber, DataSetting);
  if not SetInterface(Net, Net^.Cdc.DataNumber, 0) then
  begin
    UsbNetWrite(Net, 'set interface failed');
    Exit;
  end;
  { cdc_ncm_init. }
  if UsbNetReadCommand(Net, CdcGetNtbParameters, ClassToInterface, 0, Net^.Cdc.ControlNumber, @Parameters[0],
    NcmParametersBytes) < 0 then
  begin
    UsbNetWrite(Net, 'failed GET_NTB_PARAMETERS');
    Exit;
  end;
  if (Net^.Cdc.Header.NcmCapabilities and NcmCapabilityCrcMode) <> 0 then
    if not UsbNetWriteCommand(Net, CdcSetCrcMode, ClassToInterface, NcmCrcNotAppended, Net^.Cdc.ControlNumber, nil,
      0) then
      UsbNetWrite(Net, 'SET_CRC_MODE failed');
  Format := StartNcmState(Context^.State, @Parameters[0], DriverFlags, False);
  if Format >= 0 then
    if not UsbNetWriteCommand(Net, CdcSetNtbFormat, ClassToInterface, Format, Net^.Cdc.ControlNumber, nil, 0) then
    begin
      Context^.State.IsNdp16 := True;
      UsbNetWrite(Net, 'SET_NTB_FORMAT failed');
    end;
  { Some firmwares need a pause here (a Sierra Wireless MC7455). }
  SleepMilliseconds(10);
  if not SetInterface(Net, Net^.Cdc.DataNumber, DataSetting) then
  begin
    UsbNetWrite(Net, 'set interface failed');
    Exit;
  end;
  ZeroMemory(@Net^.Endpoints, SizeOf(Net^.Endpoints));
  ZeroMemory(@Net^.Status, SizeOf(Net^.Status));
  if SettingOf(Net, Net^.Cdc.DataNumber, DataSetting, DataEndpoints) then
    FindEndpoints(Net, DataEndpoints);
  FindEndpoints(Net, Control);
  Net^.Endpoints.Alternate := DataSetting;
  if not Net^.Endpoints.BulkIn.Present or not Net^.Endpoints.BulkOut.Present or
     (not Net^.Status.Present and ((Net^.Info^.Flags and UsbNetFlagLinkInterrupt) <> 0)) then
  begin
    UsbNetWrite(Net, 'failed to collect endpoints');
    Exit;
  end;
  if not UsbNetGetEthernetAddress(Net, Net^.Cdc.Header.MacStringIndex) then
  begin
    UsbNetWrite(Net, 'failed to get mac address');
    Exit;
  end;
  { cdc_ncm_setup. }
  SetUpNcmSizes(Context^.State, Net^.Endpoints.BulkOut.MaximumPacket and $7FF, MaximumDatagram(Net));
  if Context^.State.TxMaximum > UsbMaximumTransfer then
    Context^.State.TxMaximum := UsbMaximumTransfer;
  RxAsked := Context^.State.RxMaximum;
  Context^.State.RxMaximum := Context^.State.NtbInMaximum;
  if RxAsked <> Context^.State.RxMaximum then
  begin
    WriteLe32(@Size[0], RxAsked);
    if UsbNetWriteCommand(Net, CdcSetNtbInputSize, ClassToInterface, 0, Net^.Cdc.ControlNumber, @Size[0], 4) then
      Context^.State.RxMaximum := RxAsked
    else
      UsbNetWrite(Net, 'Setting NTB Input Size failed');
  end;
  Net^.RxUrbSize := Context^.State.RxMaximum;
  Net^.HardMtu := Context^.State.TxMaximum;
  SetDatagramSize(Net, Context);
  Result := True;
end;

procedure NcmUnbind(Net: PUsbNet);
begin
  if Net^.Data[0] <> 0 then
    FreeKernelMemory(Pointer(Net^.Data[0]));
  Net^.Data[0] := 0;
end;

function NcmBind(Net: PUsbNet): Boolean;
begin
  Result := BindCommon(Net, NcmDataSettingNcm, 0);
  if not Result then
  begin
    UsbNetWrite(Net, 'bind() failure');
    NcmUnbind(Net);
  end;
end;

procedure NcmStatus(Net: PUsbNet; Data: PByte; Length: LongWord);
begin
  if Length < CdcNotificationBytes then
    Exit;
  if UsbNetTakeEvent(Net, UsbNetEventStatusSplit) then
  begin
    UsbNetSetSpeeds(Net, ReadLe32(@Data[0]), ReadLe32(@Data[4]));
    Exit;
  end;
  case Data[1] of
    CdcNotifyNetworkConnection:
      { The RTL8156 shipped before 2021 says it every 32 ms. }
      if UsbNetCarrierOk(Net) <> (ReadLe16(@Data[2]) <> 0) then
        UsbNetLinkChange(Net, ReadLe16(@Data[2]) <> 0, False);
    CdcNotifySpeedChange:
      if Length < CdcNotificationBytes + CdcSpeedChangeBytes then
        UsbNetDeferEvent(Net, UsbNetEventStatusSplit)
      else
        UsbNetSetSpeeds(Net, ReadLe32(@Data[8]), ReadLe32(@Data[12]));
  end;
end;

procedure DeliverDatagram(Context: Pointer; Frame: PByte; Length: LongWord);
begin
  UsbNetReceive(PUsbNet(Context), Frame, Length);
end;

function NcmRxFixup(Net: PUsbNet; Data: PByte; Length: LongWord): Boolean;
begin
  Result := (ContextOf(Net) <> nil) and TakeNcmBlock(ContextOf(Net)^.State, Data, Length, @DeliverDatagram, Net);
end;

function NcmTxFixup(Net: PUsbNet; const Frames: array of TUsbNetFrame; Count: Integer; Buffer: PByte;
  Capacity: LongWord; out Taken: Integer): LongWord;
begin
  Taken := Count;
  Result := 0;
  if (ContextOf(Net) = nil) or (ContextOf(Net)^.State.TxMaximum > Capacity) then
    Exit;
  Result := BuildNcmBlock(ContextOf(Net)^.State, Buffer, Frames, Count, Net^.MaximumPacket, Net^.Info^.Flags, Taken);
end;

procedure NcmUpdateFilter(Net: PUsbNet);
begin
  if (ContextOf(Net) <> nil) and ContextOf(Net)^.FilteringSupported then
    UsbNetCdcUpdateFilter(Net);
end;

const
  NcmFlags = UsbNetFlagPointToPoint or UsbNetFlagNoSetInterface or UsbNetFlagMultiPacket;
  CdcNcmInfo: TUsbNetInfo = (
    Description: 'CDC NCM (NO ZLP)';
    Flags: NcmFlags or UsbNetFlagLinkInterrupt or UsbNetFlagEther;
    Data: 0;
    Bind: @NcmBind; Unbind: @NcmUnbind; Reset: nil; CheckConnect: nil;
    Status: @NcmStatus; LinkReset: nil; RxFixup: @NcmRxFixup; TxFixup: @NcmTxFixup;
    SetRxMode: @NcmUpdateFilter);
  CdcNcmZlpInfo: TUsbNetInfo = (
    Description: 'CDC NCM (SEND ZLP)';
    Flags: NcmFlags or UsbNetFlagLinkInterrupt or UsbNetFlagEther or UsbNetFlagSendZlp;
    Data: 0;
    Bind: @NcmBind; Unbind: @NcmUnbind; Reset: nil; CheckConnect: nil;
    Status: @NcmStatus; LinkReset: nil; RxFixup: @NcmRxFixup; TxFixup: @NcmTxFixup;
    SetRxMode: @NcmUpdateFilter);
  AppleTetheringInfo: TUsbNetInfo = (
    Description: 'CDC NCM (Apple Tethering)';
    Flags: NcmFlags or UsbNetFlagLinkInterrupt or UsbNetFlagEther or UsbNetFlagSendZlp;
    Data: 0;
    Bind: @NcmBind; Unbind: @NcmUnbind; Reset: nil; CheckConnect: nil;
    Status: @NcmStatus; LinkReset: nil; RxFixup: @NcmRxFixup; TxFixup: @NcmTxFixup;
    SetRxMode: @UsbNetCdcUpdateFilter);
  ApplePrivateInfo: TUsbNetInfo = (
    Description: 'CDC NCM (Apple Private)';
    Flags: NcmFlags or UsbNetFlagEther or UsbNetFlagSendZlp;
    Data: 0;
    Bind: @NcmBind; Unbind: @NcmUnbind; Reset: nil; CheckConnect: nil;
    Status: @NcmStatus; LinkReset: nil; RxFixup: @NcmRxFixup; TxFixup: @NcmTxFixup;
    SetRxMode: @UsbNetCdcUpdateFilter);
  NcmWwanInfo: TUsbNetInfo = (
    Description: 'Mobile Broadband Network Device';
    Flags: NcmFlags or UsbNetFlagLinkInterrupt or UsbNetFlagWwan;
    Data: 0;
    Bind: @NcmBind; Unbind: @NcmUnbind; Reset: nil; CheckConnect: nil;
    Status: @NcmStatus; LinkReset: nil; RxFixup: @NcmRxFixup; TxFixup: @NcmTxFixup;
    SetRxMode: @NcmUpdateFilter);
  NcmWwanNoArpInfo: TUsbNetInfo = (
    Description: 'Mobile Broadband Network Device (NO ARP)';
    Flags: NcmFlags or UsbNetFlagLinkInterrupt or UsbNetFlagWwan or UsbNetFlagNoArp;
    Data: 0;
    Bind: @NcmBind; Unbind: @NcmUnbind; Reset: nil; CheckConnect: nil;
    Status: @NcmStatus; LinkReset: nil; RxFixup: @NcmRxFixup; TxFixup: @NcmTxFixup;
    SetRxMode: @NcmUpdateFilter);

var
  Matches: array[0..20] of TDeviceMatch;
  Driver: TDriverDescription;

function ProbeCdcNcm(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Match: PDeviceMatch;
begin
  Match := UsbNetMatch(Usb, UsbInterface, @Matches[0]);
  Result := (Match <> nil) and UsbNetProbe(Usb, UsbInterface, PUsbNetInfo(Match^.Data), DriverName);
end;

procedure RegisterCdcNcmDriver;
begin
  Matches[0] := UsbDeviceInterfaceNumberMatch($05AC, $12A8, $02, @AppleTetheringInfo);
  Matches[1] := UsbDeviceInterfaceNumberMatch($05AC, $12A8, $04, @ApplePrivateInfo);
  Matches[2] := UsbDeviceInterfaceNumberMatch($05AC, $12AB, $02, @AppleTetheringInfo);
  Matches[3] := UsbDeviceInterfaceNumberMatch($05AC, $12AB, $04, @ApplePrivateInfo);
  Matches[4] := UsbDeviceInterfaceNumberMatch($05AC, $1902, $00, @ApplePrivateInfo);
  Matches[5] := UsbDeviceInterfaceNumberMatch($05AC, $1902, $02, @ApplePrivateInfo);
  Matches[6] := UsbDeviceInterfaceNumberMatch($05AC, $1905, $00, @ApplePrivateInfo);
  Matches[7] := UsbDeviceInterfaceNumberMatch($05AC, $1905, $02, @ApplePrivateInfo);
  Matches[8] := UsbVendorInterfaceMatch($0BDB, $02, $0D, $00, @NcmWwanInfo);
  Matches[9] := UsbDeviceInterfaceMatch($1BC7, $0036, $02, $0D, $00, @NcmWwanNoArpInfo);
  Matches[10] := UsbDeviceInterfaceMatch($413C, $81BB, $02, $0D, $00, @NcmWwanNoArpInfo);
  Matches[11] := UsbDeviceInterfaceMatch($413C, $81BC, $02, $0D, $00, @NcmWwanNoArpInfo);
  Matches[12] := UsbVendorInterfaceMatch($413C, $02, $0D, $00, @NcmWwanInfo);
  Matches[13] := UsbVendorInterfaceMatch($0930, $02, $0D, $00, @NcmWwanInfo);
  Matches[14] := UsbVendorInterfaceMatch($12D1, $02, $0D, $00, @NcmWwanInfo);
  Matches[15] := UsbDeviceInterfaceMatch($1519, $0443, $02, $0D, $00, @NcmWwanNoArpInfo);
  Matches[16] := UsbDeviceInterfaceMatch($1546, $1010, $02, $0D, $00, @NcmWwanInfo);
  Matches[17] := UsbDeviceInterfaceMatch($8087, $095A, $02, $0D, $00, @NcmWwanInfo);
  Matches[18] := UsbVendorInterfaceMatch($17E9, $02, $0D, $00, @CdcNcmZlpInfo);
  Matches[19] := UsbInterfaceClassMatch($02, $0D, $00, @CdcNcmInfo);
  Matches[20] := EndOfMatches;
  RegisterUsbInterfaceDriver(Driver, DriverName, @Matches[0], @ProbeCdcNcm);
  SetUsbInterfaceDriverStop(Driver, @UsbNetStop, @UsbNetFree);
end;

end.
