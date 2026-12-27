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
  ATAPI on AHCI through the SCSI midlayer's rules (Linux's libata-scsi.c
  and libata-eh.c's atapi_eh_request_sense, then scsi_error.c): a packet
  command that fails ends with the port recovered and a REQUEST SENSE
  for the reason, which Io.ScsiSense turns into a retry (a unit
  attention after the drive started, "becoming ready"), a later retry
  (a medium being loaded), or a failure (no medium, a read error); the
  drive is a SCSI class device with its INQUIRY's names (host per port,
  as ataN is hostN-1).

  Polled (slot 0): the setup and the synchronous reads use it; the
  driver's queued reads count their commands only.
}
unit Drivers.AhciAtapi;

{$mode objfpc}

interface

uses
  Drivers.AhciPort;

{ Packet with ByteCount bytes read into the bounce buffer; tried again
  as the sense says. }
function RunAtapiCommand(Port: PAhciPort; const Packet: TPacket; ByteCount: QWord): Boolean;
{ INQUIRY, then the drive's SCSI class device (Port^.Scsi). }
procedure RegisterAtapiDevice(Port: PAhciPort);
procedure UnregisterAtapiDevice(Port: PAhciPort);

implementation

uses
  Runtime.Memory,
  Kernel.Scheduler,
  Io.DeviceNodes,
  Io.ScsiSense,
  Io.ScsiDevices;

const
  ScsiInquiry = $12;
  ScsiRequestSense = $03;
  SenseBytes = 18;
  InquiryBytes = 36;
  Attempts = 4;
  DelayedRetryMilliseconds = 100;

function RequestSense(Port: PAhciPort; out Sense: TScsiSense): Boolean;
var
  Packet: TPacket;
begin
  FillMemory(@Packet[0], PacketSize, 0);
  Packet[0] := ScsiRequestSense;
  Packet[4] := SenseBytes;
  Result := ExecutePacketCommand(Port, Packet, SenseBytes) and
    DecodeScsiSense(BounceBufferStart(Port), SenseBytes, Sense);
  if not Result then
    DecodeScsiSense(nil, 0, Sense);
end;

function RunAtapiCommand(Port: PAhciPort; const Packet: TPacket; ByteCount: QWord): Boolean;
var
  Attempt: LongInt;
  Sense: TScsiSense;
  Action: TScsiAction;
begin
  Result := False;
  for Attempt := 1 to Attempts do
  begin
    if ExecutePacketCommand(Port, Packet, ByteCount) then
    begin
      NoteScsiCommand(PScsiDevice(Port^.Scsi), False);
      Exit(True);
    end;
    { The error's state cleared, then why (CHECK CONDITION). }
    if not RecoverPort(Port) then
      Break;
    if not RequestSense(Port, Sense) then
      Continue;
    Action := NoteScsiSense(PScsiDevice(Port^.Scsi), Sense);
    case Action of
      ScsiActionSucceed:
        begin
          NoteScsiCommand(PScsiDevice(Port^.Scsi), False);
          Exit(True);
        end;
      ScsiActionRetry:
        ;
      ScsiActionDelayedRetry:
        SleepMilliseconds(DelayedRetryMilliseconds);
    else
      Break;
    end;
  end;
  NoteScsiCommand(PScsiDevice(Port^.Scsi), True);
end;

procedure RegisterAtapiDevice(Port: PAhciPort);
var
  Packet: TPacket;
  Inquiry: array[0..InquiryBytes - 1] of Byte;
begin
  if Port^.Scsi <> nil then
    Exit;
  FillMemory(@Packet[0], PacketSize, 0);
  Packet[0] := ScsiInquiry;
  Packet[4] := InquiryBytes;
  if not RunAtapiCommand(Port, Packet, InquiryBytes) then
    Exit;
  CopyMemory(@Inquiry[0], BounceBufferStart(Port), InquiryBytes);
  Port^.Scsi := RegisterScsiDevice(PDeviceNode(Port^.Node),
    AllocateScsiHostFor(PDeviceNode(Port^.Node), Port^.PortNumber), 0, 0, 0, @Inquiry[0], InquiryBytes,
    'ahci');
end;

procedure UnregisterAtapiDevice(Port: PAhciPort);
begin
  if Port^.Scsi = nil then
    Exit;
  UnregisterScsiDevice(PScsiDevice(Port^.Scsi));
  Port^.Scsi := nil;
end;

end.
