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
  USB Attached SCSI's transport (Linux 7.3.7's uas.c): a mass storage
  interface's UAS setting chosen (SET_INTERFACE), its four pipes opened
  (command, status, data in, data out: Drivers.UasProtocol finds them by
  their Pipe Usage descriptors), and on SuperSpeed the status and data
  pipes given streams (usb_alloc_streams for MAX_CMNDS 256 of them; the
  queue depth is what the controller and the device allow).

  A command goes as uas_submit_urbs sends it: the status pipe's read
  queued first (the SENSE IU's 112 bytes; with streams on the command's
  stream, its tag), then on SuperSpeed the data transfer on the same
  stream, then the COMMAND IU (its tag, the simple task attribute, the
  LUN, the CDB). Without streams (high speed) the data waits for the
  device's READ READY or WRITE READY IU on the status pipe, after which
  the status read is queued again for the SENSE IU. The SENSE IU gives
  the SAM status and the sense data itself (no REQUEST SENSE); a
  RESPONSE IU's code is the host byte uas_evaluate_response_iu gives. A
  status that says the command failed takes the data transfer off.

  The disk (Drivers.UsbStorage) sends one command at a time: its tag is
  always 1, the first free one, as Linux's would be. What stops a
  command - a transfer that failed, a status that does not come within
  30 s (sd's SD_TIMEOUT), a bogus IU - takes its transfers off, and the
  recovery is uas's only error handler, the host reset: the device reset
  on its port (usb_reset_device), its UAS setting chosen and its streams
  set up again (uas_post_reset, uas_configure_endpoints). Linux's abort
  handler never sends a task management function either (its
  uas_eh_abort_handler always fails), so none is sent here.

  At a restart the device is put back in its Bulk-Only setting 0 and
  reset (uas_shutdown: some firmware hangs on a UAS device at boot).
}
unit Drivers.UasTransport;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Dma,
  Drivers.UsbCore,
  Drivers.UasProtocol;

type
  TUasOutcome = (
    { The SENSE IU came: Status is the device's answer. }
    UasAnswered,
    { A transfer failed, a bogus IU or a failed RESPONSE IU came. }
    UasTransportFailed,
    { Nothing within the command's time: its transfers taken off. }
    UasTimedOut);

  TUasResult = record
    Outcome: TUasOutcome;
    { The SAM status (0 good, 2 check condition...). }
    Status: Byte;
    Residue: LongWord;
    { A RESPONSE IU's host byte, or HostByteError for a data transfer
      that failed. }
    HostByte: Byte;
    { What went wrong, for the log. }
    What: PChar;
  end;

  PUasLink = ^TUasLink;
  TUasLink = record
    Usb: PUsbDevice;
    Setting: TUasSetting;
    Flags: QWord;
    UseStreams: Boolean;
    { uas_configure_endpoints' qdepth: 32 below SuperSpeed, the streams
      given otherwise. }
    QueueDepth: LongInt;
    { The IUs (the COMMAND IU at 0, the SENSE IU at SenseOffset) and the
      data, the controller's memory. }
    IuBuffer: TDmaBuffer;
    DataBuffer: TDmaBuffer;
    CommandTransfer: TUsbQueuedTransfer;
    StatusTransfer: TUsbQueuedTransfer;
    DataTransfer: TUsbQueuedTransfer;
    { The sense data of the last command whose status was not good. }
    Sense: array[0..UasSenseBufferSize - 1] of Byte;
    SenseLength: LongWord;
  end;

const
  { sd's SD_TIMEOUT. }
  UasCommandMilliseconds = 30000;
  { UasShouldDrive's reason for an interface without a UAS setting. }
  UasNoSettingReason: PChar = 'it has no UAS setting with its four pipes';

{ uas_use_uas_driver for the interface (setting 0's number Number) of
  Usb: True if uas drives it; Flags its quirks then (also when not, for
  the log). Reason says why not. Reads the product and manufacturer
  strings when the decision needs them. }
function UasShouldDrive(Usb: PUsbDevice; Number: Byte; out Setting: TUasSetting; out Flags: QWord;
  out Reason: PChar): Boolean;
{ Sets the link up: its buffers, the UAS setting chosen, its pipes
  opened and (SuperSpeed) given streams. False if any of it failed (the
  setting is back to 0 then). }
function StartUasLink(Link: PUasLink): Boolean;
{ uas_configure_endpoints again after a reset (the device's setting is
  0 again, the controller's streams were dropped with its endpoints). }
function ConfigureUasLinkAgain(Link: PUasLink): Boolean;
{ One command: Cdb (CdbLength bytes), DataLength bytes in (IsIn) or out
  of Data (at most UsbMaximumTransfer). }
procedure RunUasCommand(Link: PUasLink; Cdb: PByte; CdbLength: LongWord; Data: Pointer; DataLength: LongWord;
  IsIn: Boolean; out Outcome: TUasResult);
{ uas_eh_host_reset_handler: the device reset and set up again. }
function ResetUasLink(Link: PUasLink): Boolean;
{ The driver lets go (not unplugged): streams freed, setting 0. }
procedure StopUasLink(Link: PUasLink);
{ uas_shutdown at a restart: streams freed, setting 0, the device
  reset. }
procedure ShutDownUasLink(Link: PUasLink);
{ The link's memory back (its endpoints are the interface's: dropped by
  the USB core when the driver lets go). }
procedure FreeUasLink(Link: PUasLink);

implementation

uses
  Runtime.Memory,
  Kernel.Options;

const
  SenseOffset = 2048;
  StandardFromDevice = $80;
  StandardToInterface = $01;
  RequestGetDescriptor = 6;
  RequestSetInterface = 11;
  DescriptorString = 3;
  { The status pipe after READ READY or WRITE READY: up to two IUs of a
    command (the ready one, then its SENSE IU). }
  StatusReadsPerCommand = 2;

{ --- Strings ------------------------------------------------------------- }

{ String descriptor Index (in the device's first language, as
  usb_cache_string reads it) as ASCII in Text; '' if there is none. }
procedure ReadUsbString(Usb: PUsbDevice; Index: Byte; Text: PChar; Capacity: Integer);
var
  Buffer: array[0..255] of Byte;
  Language: Word;
  Length: Integer;
  Position: Integer;
  Count: Integer;
begin
  Text[0] := #0;
  if Index = 0 then
    Exit;
  FillMemory(@Buffer[0], SizeOf(Buffer), 0);
  if not UsbControlTransfer(Usb, StandardFromDevice, RequestGetDescriptor, DescriptorString shl 8, 0,
       @Buffer[0], 255) or (Buffer[0] < 4) or (Buffer[1] <> DescriptorString) then
    Exit;
  Language := Buffer[2] or (Word(Buffer[3]) shl 8);
  FillMemory(@Buffer[0], SizeOf(Buffer), 0);
  if not UsbControlTransfer(Usb, StandardFromDevice, RequestGetDescriptor, (DescriptorString shl 8) or Index,
       Language, @Buffer[0], 255) or (Buffer[1] <> DescriptorString) then
    Exit;
  Length := Buffer[0];
  Count := 0;
  Position := 2;
  while (Position + 1 < Length) and (Count < Capacity - 1) do
  begin
    { usb_string: UTF-16LE, anything past ASCII made '?'. }
    if (Buffer[Position + 1] = 0) and (Buffer[Position] < $80) then
      Text[Count] := Char(Buffer[Position])
    else
      Text[Count] := '?';
    Inc(Count);
    Inc(Position, 2);
  end;
  Text[Count] := #0;
end;

function UasShouldDrive(Usb: PUsbDevice; Number: Byte; out Setting: TUasSetting; out Flags: QWord;
  out Reason: PChar): Boolean;
var
  Facts: TUasDeviceFacts;
  Decision: TUasDecision;
  Manufacturer: array[0..63] of Char;
  ProductName: array[0..63] of Char;
  Option: array[0..127] of Char;
begin
  Flags := 0;
  Reason := UasNoSettingReason;
  Result := FindUasSetting(Usb^.Configuration, Usb^.ConfigurationLength, Number, Usb^.Speed, Setting);
  if not Result then
    Exit;
  FillMemory(@Facts, SizeOf(Facts), 0);
  Facts.Vendor := Usb^.DeviceDescriptor[8] or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  Facts.Product := Usb^.DeviceDescriptor[10] or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  Facts.Release := Usb^.DeviceDescriptor[12] or (Word(Usb^.DeviceDescriptor[13]) shl 8);
  if Usb^.ConfigurationLength >= 9 then
    Facts.MaximumPower := Usb^.Configuration[8];
  Facts.Speed := Usb^.Speed;
  Facts.ControllerCanDoStreams := UsbDeviceCanDoStreams(Usb);
  Manufacturer[0] := #0;
  ProductName[0] := #0;
  { Only the decisions that look at them read the strings. }
  if ((Facts.Vendor = $174C) and ((Facts.Product = $5106) or (Facts.Product = $55AA)) and
      (Facts.MaximumPower = 0)) or ((Facts.Vendor = $0BDA) and (Facts.Product = $9210)) then
  begin
    ReadUsbString(Usb, Usb^.DeviceDescriptor[14], @Manufacturer[0], SizeOf(Manufacturer));
    ReadUsbString(Usb, Usb^.DeviceDescriptor[15], @ProductName[0], SizeOf(ProductName));
  end;
  Facts.Manufacturer := @Manufacturer[0];
  Facts.ProductName := @ProductName[0];
  Option[0] := #0;
  if not GetKernelOptionValue('usb-storage.quirks', @Option[0], SizeOf(Option)) then
    Option[0] := #0;
  Facts.QuirksOption := @Option[0];
  DecideUasUse(Facts, Setting, UasUnusualDeviceFlags(Facts.Vendor, Facts.Product, Facts.Release), Decision);
  Flags := Decision.Flags;
  Reason := Decision.Reason;
  Result := Decision.Use;
end;

{ --- Setting up ------------------------------------------------------------ }

function SetAlternateSetting(Link: PUasLink; Alternate: Byte): Boolean;
begin
  Result := UsbControlTransfer(Link^.Usb, StandardToInterface, RequestSetInterface, Alternate,
    Link^.Setting.InterfaceNumber, nil, 0);
end;

{ uas_configure_endpoints' streams on the status and both data pipes. }
function AllocateUasStreams(Link: PUasLink): Boolean;
var
  Addresses: array[0..2] of Byte;
  Streams: array[0..2] of LongWord;
  Index: Integer;
  Given: LongInt;
begin
  Link^.UseStreams := False;
  if Link^.Usb^.Speed < UasSpeedSuper then
  begin
    Link^.QueueDepth := UasQueueDepth(Link^.Usb^.Speed, 0);
    Exit(True);
  end;
  for Index := 0 to 2 do
  begin
    Addresses[Index] := Link^.Setting.Endpoints[Index + 1].Address;
    Streams[Index] := Link^.Setting.Endpoints[Index + 1].Streams;
  end;
  Given := UsbAllocateStreams(Link^.Usb, Addresses, Streams, 3, UasMaximumCommands);
  if Given < 1 then
    Exit(False);
  Link^.UseStreams := True;
  Link^.QueueDepth := UasQueueDepth(Link^.Usb^.Speed, Given);
  Result := True;
end;

procedure FreeUasStreams(Link: PUasLink);
var
  Addresses: array[0..2] of Byte;
  Index: Integer;
begin
  if not Link^.UseStreams then
    Exit;
  for Index := 0 to 2 do
    Addresses[Index] := Link^.Setting.Endpoints[Index + 1].Address;
  UsbFreeStreams(Link^.Usb, Addresses, 3);
  Link^.UseStreams := False;
end;

{ Opens the setting's endpoints not open yet (after a reset they still
  are: the core keeps them). }
function OpenUasPipes(Link: PUasLink): Boolean;
begin
  Result := UsbOpenBulkOut(Link^.Usb, Link^.Setting.Endpoints[0].Address,
      Link^.Setting.Endpoints[0].MaximumPacket) and
    UsbOpenBulkIn(Link^.Usb, Link^.Setting.Endpoints[1].Address, Link^.Setting.Endpoints[1].MaximumPacket) and
    UsbOpenBulkIn(Link^.Usb, Link^.Setting.Endpoints[2].Address, Link^.Setting.Endpoints[2].MaximumPacket) and
    UsbOpenBulkOut(Link^.Usb, Link^.Setting.Endpoints[3].Address, Link^.Setting.Endpoints[3].MaximumPacket);
end;

function StartUasLink(Link: PUasLink): Boolean;
begin
  Result := False;
  if not AllocateDmaBuffer(UsbDeviceDma(Link^.Usb)^, 4096, DmaShared, Link^.IuBuffer) then
    Exit;
  if not AllocateDmaBuffer(UsbDeviceDma(Link^.Usb)^, UsbMaximumTransfer, DmaShared, Link^.DataBuffer) then
    Exit;
  { uas_switch_interface, then uas_configure_endpoints. }
  if not SetAlternateSetting(Link, Link^.Setting.AlternateSetting) then
    Exit;
  Result := OpenUasPipes(Link) and AllocateUasStreams(Link);
  if not Result then
    { uas_probe's set_alt0. }
    SetAlternateSetting(Link, 0);
end;

function ConfigureUasLinkAgain(Link: PUasLink): Boolean;
begin
  { The reset dropped the controller's streams (its endpoints were set
    up anew) and put the device in setting 0. }
  Link^.UseStreams := False;
  Result := SetAlternateSetting(Link, Link^.Setting.AlternateSetting) and AllocateUasStreams(Link);
end;

function ResetUasLink(Link: PUasLink): Boolean;
begin
  if Link^.Usb^.IsGone then
    Exit(False);
  { uas_pre_reset frees the streams; the reset drops them anyway. }
  FreeUasStreams(Link);
  Result := UsbResetDevice(Link^.Usb) and ConfigureUasLinkAgain(Link);
end;

procedure StopUasLink(Link: PUasLink);
begin
  FreeUasStreams(Link);
  SetAlternateSetting(Link, 0);
end;

procedure ShutDownUasLink(Link: PUasLink);
begin
  if Link^.Usb^.IsGone then
    Exit;
  FreeUasStreams(Link);
  SetAlternateSetting(Link, 0);
  UsbResetDevice(Link^.Usb);
end;

procedure FreeUasLink(Link: PUasLink);
begin
  FreeDmaBuffer(Link^.IuBuffer);
  FreeDmaBuffer(Link^.DataBuffer);
end;

{ --- A command ------------------------------------------------------------- }

procedure PrepareTransfer(var Transfer: TUsbQueuedTransfer; Address: Byte; StreamId: LongWord; BusAddress: QWord;
  Length: LongWord);
begin
  FillMemory(@Transfer, SizeOf(Transfer), 0);
  Transfer.Address := Address;
  Transfer.StreamId := StreamId;
  Transfer.BusAddress := BusAddress;
  Transfer.Length := Length;
end;

procedure CancelAll(Link: PUasLink);
begin
  UsbCancelQueuedTransfer(Link^.Usb, @Link^.StatusTransfer);
  UsbCancelQueuedTransfer(Link^.Usb, @Link^.DataTransfer);
  UsbCancelQueuedTransfer(Link^.Usb, @Link^.CommandTransfer);
end;

procedure Fail(Link: PUasLink; var Outcome: TUasResult; Kind: TUasOutcome; What: PChar);
begin
  CancelAll(Link);
  Outcome.Outcome := Kind;
  Outcome.What := What;
end;

{ Queues the status pipe's read of the next IU. }
function QueueStatusRead(Link: PUasLink; StreamId: LongWord): Boolean;
begin
  FillMemory(PByte(Link^.IuBuffer.Address) + SenseOffset, UasSenseIuSize, 0);
  PrepareTransfer(Link^.StatusTransfer, Link^.Setting.Endpoints[1].Address, StreamId,
    Link^.IuBuffer.DeviceAddress + SenseOffset, UasSenseIuSize);
  Result := UsbQueueBulkTransfer(Link^.Usb, @Link^.StatusTransfer);
end;

procedure RunUasCommand(Link: PUasLink; Cdb: PByte; CdbLength: LongWord; Data: Pointer; DataLength: LongWord;
  IsIn: Boolean; out Outcome: TUasResult);
const
  Tag = 1;
var
  StreamId: LongWord;
  IuLength: LongWord;
  DataAddress: Byte;
  DataQueued: Boolean;
  Reads: Integer;
  Iu: PByte;
  IuReceived: LongWord;
  Sense: TUasSense;
  HostByte: Byte;
begin
  FillMemory(@Outcome, SizeOf(Outcome), 0);
  Outcome.Outcome := UasTransportFailed;
  Outcome.Residue := DataLength;
  if (DataLength > UsbMaximumTransfer) or (CdbLength > 16) or Link^.Usb^.IsGone then
  begin
    Outcome.What := 'the command cannot be sent';
    Exit;
  end;
  StreamId := 0;
  if Link^.UseStreams then
    StreamId := Tag;
  if (DataLength > 0) and not IsIn then
    CopyMemory(Link^.DataBuffer.Address, Data, DataLength);
  IuLength := BuildUasCommandIu(PByte(Link^.IuBuffer.Address), Tag, 0, Cdb, CdbLength);
  if IsIn then
    DataAddress := Link^.Setting.Endpoints[2].Address
  else
    DataAddress := Link^.Setting.Endpoints[3].Address;
  PrepareTransfer(Link^.DataTransfer, DataAddress, StreamId, Link^.DataBuffer.DeviceAddress, DataLength);
  PrepareTransfer(Link^.CommandTransfer, Link^.Setting.Endpoints[0].Address, 0, Link^.IuBuffer.DeviceAddress,
    IuLength);
  { uas_submit_urbs' order: status, data (with streams), command. }
  if not QueueStatusRead(Link, StreamId) then
  begin
    Fail(Link, Outcome, UasTransportFailed, 'the status read could not be queued');
    Exit;
  end;
  DataQueued := False;
  if (DataLength > 0) and Link^.UseStreams then
  begin
    if not UsbQueueBulkTransfer(Link^.Usb, @Link^.DataTransfer) then
    begin
      Fail(Link, Outcome, UasTransportFailed, 'the data transfer could not be queued');
      Exit;
    end;
    DataQueued := True;
  end;
  if not UsbQueueBulkTransfer(Link^.Usb, @Link^.CommandTransfer) then
  begin
    Fail(Link, Outcome, UasTransportFailed, 'the COMMAND IU could not be queued');
    Exit;
  end;
  Iu := PByte(Link^.IuBuffer.Address) + SenseOffset;
  Reads := 0;
  while True do
  begin
    Inc(Reads);
    if not UsbWaitQueuedTransfer(Link^.Usb, @Link^.StatusTransfer, UasCommandMilliseconds) then
    begin
      Fail(Link, Outcome, UasTimedOut, 'no status came');
      Exit;
    end;
    if UsbQueuedTransferStatus(Link^.StatusTransfer) <> UsbTransferDone then
    begin
      Fail(Link, Outcome, UasTransportFailed, 'the status read failed');
      Exit;
    end;
    IuReceived := Link^.StatusTransfer.Transferred;
    if UasIuTag(Iu, IuReceived) <> Tag then
    begin
      { uas_stat_cmplt: "no pending cmd for uas-tag". }
      Fail(Link, Outcome, UasTransportFailed, 'an IU came for another tag');
      Exit;
    end;
    case UasIuId(Iu, IuReceived) of
      UasIuReadReady, UasIuWriteReady:
        begin
          { uas_xfer_data: only without streams, once, the way the
            command goes. }
          if Link^.UseStreams or DataQueued or (DataLength = 0) or (Reads >= StatusReadsPerCommand + 1) or
             ((UasIuId(Iu, IuReceived) = UasIuReadReady) <> IsIn) then
          begin
            Fail(Link, Outcome, UasTransportFailed, 'an unexpected READ READY or WRITE READY came');
            Exit;
          end;
          if not UsbQueueBulkTransfer(Link^.Usb, @Link^.DataTransfer) then
          begin
            Fail(Link, Outcome, UasTransportFailed, 'the data transfer could not be queued');
            Exit;
          end;
          DataQueued := True;
          if not QueueStatusRead(Link, StreamId) then
          begin
            Fail(Link, Outcome, UasTransportFailed, 'the status read could not be queued');
            Exit;
          end;
        end;
      UasIuStatus:
        begin
          ReadUasSense(Iu, IuReceived, Sense);
          Outcome.Status := Sense.Status;
          Link^.SenseLength := 0;
          if Sense.Status <> 0 then
          begin
            CopyMemory(@Link^.Sense[0], Iu + 16, Sense.Length);
            Link^.SenseLength := Sense.Length;
            { Cancel data transfers on error. }
            UsbCancelQueuedTransfer(Link^.Usb, @Link^.DataTransfer);
          end;
          Break;
        end;
      UasIuResponse:
        begin
          if not EvaluateUasResponse(Iu, IuReceived, HostByte) then
          begin
            Outcome.HostByte := HostByte;
            Fail(Link, Outcome, UasTransportFailed, 'a RESPONSE IU said the command failed');
            Exit;
          end;
          Break;
        end;
    else
      begin
        Fail(Link, Outcome, UasTransportFailed, 'a bogus IU came');
        Exit;
      end;
    end;
  end;
  { The command and data transfers finish before the command does
    (uas_try_complete). }
  if DataQueued and Link^.DataTransfer.InFlight and
     not UsbWaitQueuedTransfer(Link^.Usb, @Link^.DataTransfer, UasCommandMilliseconds) then
  begin
    Fail(Link, Outcome, UasTimedOut, 'the data did not finish');
    Exit;
  end;
  if Link^.CommandTransfer.InFlight and
     not UsbWaitQueuedTransfer(Link^.Usb, @Link^.CommandTransfer, UasCommandMilliseconds) then
  begin
    Fail(Link, Outcome, UasTimedOut, 'the COMMAND IU did not go');
    Exit;
  end;
  if UsbQueuedTransferStatus(Link^.CommandTransfer) <> UsbTransferDone then
  begin
    Fail(Link, Outcome, UasTransportFailed, 'the COMMAND IU failed');
    Exit;
  end;
  Outcome.Outcome := UasAnswered;
  if DataQueued and (Outcome.Status = 0) then
  begin
    if UsbQueuedTransferStatus(Link^.DataTransfer) <> UsbTransferDone then
    begin
      { uas_data_cmplt: no data moved, DID_ERROR. }
      Outcome.HostByte := HostByteError;
      Fail(Link, Outcome, UasTransportFailed, 'the data transfer failed');
      Exit;
    end;
    Outcome.Residue := DataLength - Link^.DataTransfer.Transferred;
    if IsIn then
      CopyMemory(Data, Link^.DataBuffer.Address, Link^.DataTransfer.Transferred);
  end
  else if DataLength = 0 then
    Outcome.Residue := 0;
end;

end.
