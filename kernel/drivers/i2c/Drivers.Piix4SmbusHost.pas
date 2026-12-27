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
  The PIIX4-compatible SMBus host's transactions and the SB800's
  choices, as Linux 7.3.7's i2c-piix4.c makes them (piix4_transaction,
  piix4_access, piix4_access_sb800, piix4_sb800_port_sel, the IMC
  mailbox, the SMB_EN location and decoding of piix4_setup_sb800 and
  _smba, the port selection register): pure, its register access
  through TPiix4Access, so tools/I2cDriverReplayTest runs it on a
  modelled host and FCH. Drivers.Piix4Smbus binds the functions.
}
unit Drivers.Piix4SmbusHost;

{$mode objfpc}
{$pointermath on}

interface

const
  Piix4VendorIntel = $8086;
  Piix4VendorAti = $1002;
  Piix4VendorAmd = $1022;
  Piix4VendorHygon = $1D94;
  Piix4VendorEfar = $1055;
  Piix4VendorServerWorks = $1166;
  Piix4DeviceAtiSbx00 = $4385;
  Piix4DeviceAmdHudson2 = $780B;
  Piix4DeviceAmdKernCz = $790B;
  Piix4DeviceServerWorksCsb5 = $0201;

  Piix4SmbusIoSize = 9;
  { PCI configuration. }
  Piix4SmbusBase = $90;
  Piix4HostConfiguration = $D2;
  Piix4SmbusRevision = $D6;
  Piix4AuxiliaryBaseSp5100 = $58;
  { The host's registers. }
  Piix4HostStatus = $00;
  Piix4HostControl = $02;
  Piix4HostCommand = $03;
  Piix4HostAddress = $04;
  Piix4HostData0 = $05;
  Piix4HostData1 = $06;
  Piix4BlockData = $07;
  Piix4SlaveControl = $08;
  Piix4I2cConfiguration = $10;
  { The host control's protocols, and the start bit. }
  Piix4ProtocolQuick = $00;
  Piix4ProtocolByte = $04;
  Piix4ProtocolByteData = $08;
  Piix4ProtocolWordData = $0C;
  Piix4ProtocolBlockData = $14;
  Piix4Start = $40;
  Piix4MaximumTimeout = 500;
  Piix4MaximumAdapters = 4;
  Piix4Hudson2MainPorts = 2;
  { The SB800's port selection. }
  Piix4PortIndex = $2C;
  Piix4PortIndexAlternative = $2E;
  Piix4PortIndexSelect = $2F;
  Piix4PortIndexMask = $06;
  Piix4PortIndexShift = 1;
  Piix4PortIndexKernCz = $02;
  Piix4PortIndexMaskKernCz = $18;
  Piix4PortIndexShiftKernCz = 3;
  Piix4SemaphoreTaken = $10;
  Piix4SemaphoreGiven = $20;
  { The IMC mailbox's registers and values. }
  Piix4ImcResponse = $82;
  Piix4ImcOwnership = $83;
  Piix4ImcCommand = $80;
  Piix4ImcSleep = $B4;
  Piix4ImcWake = $B5;
  Piix4ImcMailboxCommand = $96;
  Piix4ImcDone = $FA;

type
  TPiix4Access = record
    Context: Pointer;
    { The host's ports, by offset from its base. }
    ReadHost: function(Context: Pointer; Offset: Word): Byte;
    WriteHost: procedure(Context: Pointer; Offset: Word; Value: Byte);
    { The FCH's PM registers (index or MMIO, the caller's turn held). }
    ReadPm: function(Context: Pointer; Index: Byte): Byte;
    WritePm: procedure(Context: Pointer; Index, Value: Byte);
    { The IMC's index and data ports (3Eh, 3Fh). }
    ReadImc: function(Context: Pointer; Index: Byte): Byte;
    WriteImc: procedure(Context: Pointer; Index, Value: Byte);
    { usleep_range's lower bound. }
    Pause: procedure(Context: Pointer; Microseconds: LongWord);
    { An error the log is told (Value with HasValue: a byte in hex). }
    Say: procedure(Context: Pointer; Text: PChar; Value: LongWord; HasValue: Boolean);
  end;

  TPiix4Host = record
    Access: TPiix4Access;
    Csb5Delay: Boolean;
    NotifyImc: Boolean;
    { The SB800's: the port (shifted) and the selection register. }
    Port: Byte;
    PortSelect: Byte;
    PortMask: Byte;
  end;

{ 0 or a negative error (-ErrorBusy, -ErrorTimedOut, -ErrorIo,
  -ErrorNoSuchAddress). }
function Piix4Transaction(var Host: TPiix4Host): LongInt;
{ piix4_access: Protocol DriverSmbus*, Data as Abi.Drivers.inc lays it
  out. }
function Piix4Access(var Host: TPiix4Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;
{ piix4_access_sb800 (the PM registers' turn held by the caller). }
function Piix4AccessSb800(var Host: TPiix4Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;
{ piix4_sb800_port_sel: the previous selection. }
function Piix4SelectPort(var Host: TPiix4Host; Port: Byte): Byte;

{ The probe's choices. }
function Piix4IsSb800(VendorId, DeviceId: Word; Revision: Byte): Boolean;
function Piix4UsesMmio(VendorId, DeviceId: Word; Revision: Byte): Boolean;
{ Where SMB_EN is (0: DECODEEN's bytes 0 and 1). }
function Piix4Sb800EnableRegister(VendorId, DeviceId: Word; Revision: Byte; Auxiliary: Boolean): Byte;
{ The base from SMB_EN's two bytes; False if the host is not enabled. }
function Piix4DecodeSb800Base(Enable, Low, High: Byte; Auxiliary: Boolean; out Base: Word): Boolean;
{ The port selection register; AtiSelect is PM 2Fh (ATI's only). }
procedure Piix4ChoosePortSelection(VendorId, DeviceId: Word; Revision, AtiSelect: Byte;
  out Select, Mask, Shift: Byte);
function Piix4MainPortCount(DeviceId: Word; Revision: Byte): Integer;
{ The ACPI companion's _ADR for main port Port. }
function Piix4HardwarePort(Port: Integer): Byte;
function Piix4HasSp5100Tco(VendorId, DeviceId: Word): Boolean;

implementation

uses
  Abi.SystemCalls;

const
  BlockMaximum = 32;

function ReadHost(var Host: TPiix4Host; Offset: Word): Byte;
begin
  Result := Host.Access.ReadHost(Host.Access.Context, Offset);
end;

procedure WriteHost(var Host: TPiix4Host; Offset: Word; Value: Byte);
begin
  Host.Access.WriteHost(Host.Access.Context, Offset, Value);
end;

function Piix4Transaction(var Host: TPiix4Host): LongInt;
var
  Status: Byte;
  Timeout: Integer;
begin
  Result := 0;
  Status := ReadHost(Host, Piix4HostStatus);
  if Status <> 0 then
  begin
    WriteHost(Host, Piix4HostStatus, Status);
    Status := ReadHost(Host, Piix4HostStatus);
    if Status <> 0 then
    begin
      Host.Access.Say(Host.Access.Context, 'Failed!', Status, True);
      Exit(-ErrorBusy);
    end;
  end;
  WriteHost(Host, Piix4HostControl, ReadHost(Host, Piix4HostControl) or Piix4Start);
  { The PIIX4 errata's fraction of a second. }
  if Host.Csb5Delay then
    Host.Access.Pause(Host.Access.Context, 2000)
  else
    Host.Access.Pause(Host.Access.Context, 250);
  Timeout := 0;
  repeat
    Inc(Timeout);
    if Timeout >= Piix4MaximumTimeout then
      Break;
    Status := ReadHost(Host, Piix4HostStatus);
    if (Status and $01) = 0 then
      Break;
    Host.Access.Pause(Host.Access.Context, 250);
  until False;
  if Timeout = Piix4MaximumTimeout then
  begin
    Host.Access.Say(Host.Access.Context, 'SMBus Timeout!', 0, False);
    Result := -ErrorTimedOut;
  end;
  if (Status and $10) <> 0 then
  begin
    Result := -ErrorIo;
    Host.Access.Say(Host.Access.Context, 'Error: Failed bus transaction', 0, False);
  end;
  { A collision: the clock stops, the target stuck mid-transmission. }
  if (Status and $08) <> 0 then
    Result := -ErrorIo;
  if (Status and $04) <> 0 then
    Result := -ErrorNoSuchAddress;
  if ReadHost(Host, Piix4HostStatus) <> 0 then
    WriteHost(Host, Piix4HostStatus, ReadHost(Host, Piix4HostStatus));
  Status := ReadHost(Host, Piix4HostStatus);
  if Status <> 0 then
    Host.Access.Say(Host.Access.Context, 'Failed reset at end of transaction', Status, True);
end;

function Piix4Access(var Host: TPiix4Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;
var
  Size: Byte;
  ReadWrite: Byte;
  Count, Index: Integer;
begin
  DataLength := 0;
  ReadWrite := 0;
  if IsRead then
    ReadWrite := 1;
  case Protocol of
    DriverSmbusQuick:
      begin
        WriteHost(Host, Piix4HostAddress, (Address shl 1) or ReadWrite);
        Size := Piix4ProtocolQuick;
      end;
    DriverSmbusByte:
      begin
        WriteHost(Host, Piix4HostAddress, (Address shl 1) or ReadWrite);
        if not IsRead then
          WriteHost(Host, Piix4HostCommand, Command);
        Size := Piix4ProtocolByte;
      end;
    DriverSmbusByteData:
      begin
        WriteHost(Host, Piix4HostAddress, (Address shl 1) or ReadWrite);
        WriteHost(Host, Piix4HostCommand, Command);
        if not IsRead then
          WriteHost(Host, Piix4HostData0, Data[0]);
        Size := Piix4ProtocolByteData;
      end;
    DriverSmbusWordData:
      begin
        WriteHost(Host, Piix4HostAddress, (Address shl 1) or ReadWrite);
        WriteHost(Host, Piix4HostCommand, Command);
        if not IsRead then
        begin
          WriteHost(Host, Piix4HostData0, Data[0]);
          WriteHost(Host, Piix4HostData1, Data[1]);
        end;
        Size := Piix4ProtocolWordData;
      end;
    DriverSmbusBlockData:
      begin
        WriteHost(Host, Piix4HostAddress, (Address shl 1) or ReadWrite);
        WriteHost(Host, Piix4HostCommand, Command);
        if not IsRead then
        begin
          Count := Data[0];
          if (Count = 0) or (Count > BlockMaximum) then
            Exit(-ErrorInvalidArgument);
          WriteHost(Host, Piix4HostData0, Byte(Count));
          { Resets SMBBLKDAT. }
          ReadHost(Host, Piix4HostControl);
          for Index := 1 to Count do
            WriteHost(Host, Piix4BlockData, Data[Index]);
        end;
        Size := Piix4ProtocolBlockData;
      end;
  else
    begin
      Host.Access.Say(Host.Access.Context, 'Unsupported transaction', Protocol, True);
      Exit(-ErrorUnsupported);
    end;
  end;
  { ENABLE_INT9 is 0: polled. }
  WriteHost(Host, Piix4HostControl, Size and $1C);
  Result := Piix4Transaction(Host);
  if Result <> 0 then
    Exit;
  if not IsRead or (Size = Piix4ProtocolQuick) then
    Exit(0);
  case Size of
    Piix4ProtocolByte, Piix4ProtocolByteData:
      begin
        Data[0] := ReadHost(Host, Piix4HostData0);
        DataLength := 1;
      end;
    Piix4ProtocolWordData:
      begin
        Data[0] := ReadHost(Host, Piix4HostData0);
        Data[1] := ReadHost(Host, Piix4HostData1);
        DataLength := 2;
      end;
    Piix4ProtocolBlockData:
      begin
        Count := ReadHost(Host, Piix4HostData0);
        Data[0] := Byte(Count);
        if (Count = 0) or (Count > BlockMaximum) then
          Exit(-ErrorProtocol);
        ReadHost(Host, Piix4HostControl);
        for Index := 1 to Count do
          Data[Index] := ReadHost(Host, Piix4BlockData);
        DataLength := LongWord(Count) + 1;
      end;
  end;
end;

function Piix4SelectPort(var Host: TPiix4Host; Port: Byte): Byte;
var
  Current, Value: Byte;
begin
  Current := Host.Access.ReadPm(Host.Access.Context, Host.PortSelect);
  Value := (Current and not Host.PortMask) or Port;
  if Current <> Value then
    Host.Access.WritePm(Host.Access.Context, Host.PortSelect, Value);
  Result := Current and Host.PortMask;
end;

{ piix4_imc_sleep and piix4_imc_wakeup. }
function TellImc(var Host: TPiix4Host; Ownership: Byte): Boolean;
var
  Timeout: Integer;
begin
  Host.Access.WriteImc(Host.Access.Context, Piix4ImcResponse, $00);
  Host.Access.WriteImc(Host.Access.Context, Piix4ImcOwnership, Ownership);
  Host.Access.WriteImc(Host.Access.Context, Piix4ImcCommand, Piix4ImcMailboxCommand);
  for Timeout := Piix4MaximumTimeout downto 1 do
  begin
    if Host.Access.ReadImc(Host.Access.Context, Piix4ImcResponse) = Piix4ImcDone then
      Exit(True);
    Host.Access.Pause(Host.Access.Context, 1000);
  end;
  Result := False;
end;

function Piix4AccessSb800(var Host: TPiix4Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;
var
  Retries: Integer;
  SlaveCount: Byte;
  Previous: Byte;
begin
  DataLength := 0;
  Retries := Piix4MaximumTimeout;
  SlaveCount := ReadHost(Host, Piix4SlaveControl);
  repeat
    WriteHost(Host, Piix4SlaveControl, SlaveCount or Piix4SemaphoreTaken);
    SlaveCount := ReadHost(Host, Piix4SlaveControl);
    if (SlaveCount and Piix4SemaphoreTaken) <> 0 then
      Break;
    Host.Access.Pause(Host.Access.Context, 1000);
    Dec(Retries);
  until Retries = 0;
  { Still the IMC's. }
  if Retries = 0 then
    Exit(-ErrorBusy);
  if (Protocol = DriverSmbusBlockData) and Host.NotifyImc then
    if not TellImc(Host, Piix4ImcSleep) then
    begin
      Host.Access.Say(Host.Access.Context, 'Failed to communicate with the IMC.', 0, False);
      Host.Access.Say(Host.Access.Context, 'Continuing without IMC notification.', 0, False);
      Host.NotifyImc := False;
    end;
  Previous := Piix4SelectPort(Host, Host.Port);
  Result := Piix4Access(Host, Address, Protocol, IsRead, Command, Data, DataLength);
  Piix4SelectPort(Host, Previous);
  WriteHost(Host, Piix4SlaveControl, SlaveCount or Piix4SemaphoreGiven);
  if (Protocol = DriverSmbusBlockData) and Host.NotifyImc then
    TellImc(Host, Piix4ImcWake);
end;

function Piix4IsSb800(VendorId, DeviceId: Word; Revision: Byte): Boolean;
begin
  Result := ((VendorId = Piix4VendorAti) and (DeviceId = Piix4DeviceAtiSbx00) and (Revision >= $40)) or
    (VendorId = Piix4VendorAmd) or (VendorId = Piix4VendorHygon);
end;

function Piix4UsesMmio(VendorId, DeviceId: Word; Revision: Byte): Boolean;
begin
  { cd6h/cd7h may be disabled from revision 51h on; MMIO is the way. }
  Result := (VendorId = Piix4VendorAmd) and (DeviceId = Piix4DeviceAmdKernCz) and (Revision >= $51);
end;

function Piix4Sb800EnableRegister(VendorId, DeviceId: Word; Revision: Byte; Auxiliary: Boolean): Byte;
begin
  if ((VendorId = Piix4VendorAmd) and (DeviceId = Piix4DeviceAmdHudson2) and (Revision >= $41)) or
     ((VendorId = Piix4VendorAmd) and (DeviceId = Piix4DeviceAmdKernCz) and (Revision >= $49)) or
     ((VendorId = Piix4VendorHygon) and (DeviceId = Piix4DeviceAmdKernCz)) then
    Result := 0
  else if Auxiliary then
    Result := $28
  else
    Result := $2C;
end;

function Piix4DecodeSb800Base(Enable, Low, High: Byte; Auxiliary: Boolean; out Base: Word): Boolean;
var
  Status: Byte;
begin
  if Enable = 0 then
  begin
    Status := Low and $10;
    Base := Word(High) shl 8;
    if Auxiliary then
      Base := Base or $20;
  end
  else
  begin
    Status := Low and $01;
    Base := ((Word(High) shl 8) or Low) and $FFE0;
  end;
  Result := Status <> 0;
end;

procedure Piix4ChoosePortSelection(VendorId, DeviceId: Word; Revision, AtiSelect: Byte;
  out Select, Mask, Shift: Byte);
begin
  if (VendorId = Piix4VendorAmd) or (VendorId = Piix4VendorHygon) then
  begin
    if (DeviceId = Piix4DeviceAmdKernCz) or ((DeviceId = Piix4DeviceAmdHudson2) and (Revision >= $1F)) then
    begin
      Select := Piix4PortIndexKernCz;
      Mask := Piix4PortIndexMaskKernCz;
      Shift := Piix4PortIndexShiftKernCz;
    end
    else
    begin
      Select := Piix4PortIndexAlternative;
      Mask := Piix4PortIndexMask;
      Shift := Piix4PortIndexShift;
    end;
  end
  else
  begin
    if (AtiSelect and $01) <> 0 then
      Select := Piix4PortIndexAlternative
    else
      Select := Piix4PortIndex;
    Mask := Piix4PortIndexMask;
    Shift := Piix4PortIndexShift;
  end;
end;

function Piix4MainPortCount(DeviceId: Word; Revision: Byte): Integer;
begin
  if (DeviceId = Piix4DeviceAmdKernCz) or ((DeviceId = Piix4DeviceAmdHudson2) and (Revision >= $1F)) then
    Result := Piix4Hudson2MainPorts
  else
    Result := Piix4MaximumAdapters;
end;

function Piix4HardwarePort(Port: Integer): Byte;
begin
  if Port = 0 then
    Result := 0
  else
    Result := Byte(Port + 1);
end;

function Piix4HasSp5100Tco(VendorId, DeviceId: Word): Boolean;
begin
  { sp5100_tco_pci_tbl. }
  Result := ((VendorId = Piix4VendorAti) and (DeviceId = Piix4DeviceAtiSbx00)) or
    ((VendorId = Piix4VendorAmd) and ((DeviceId = Piix4DeviceAmdHudson2) or (DeviceId = Piix4DeviceAmdKernCz))) or
    ((VendorId = Piix4VendorHygon) and (DeviceId = Piix4DeviceAmdKernCz));
end;

end.
