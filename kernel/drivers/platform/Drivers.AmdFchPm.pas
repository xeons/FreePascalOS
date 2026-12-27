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
  The power management registers of AMD's fusion controller hubs that
  i2c-piix4 and sp5100_tco share (Linux 7.3.7: request_muxed_region on
  the CD6h/CD7h index pair and request_mem_region_muxed on FCH_PM_BASE,
  FED80300h, 8 bytes): one turn for both, taken around every use, so the
  SMBus port selection and the watchdog's setup never interleave. The
  MMIO window is mapped at the first use and kept.
}
unit Drivers.AmdFchPm;

{$mode objfpc}
{$pointermath on}

interface

const
  FchPmBase = $FED80300;
  FchPmIndexPort = $CD6;
  FchPmDataPort = $CD7;
  { FCH_PM_DECODEEN and its SMBUS0SEL field (bits 20:19). }
  FchPmDecodeEnable = $00;

{ From each user's registration (they run one after another). }
procedure PrepareFchPm;
{ Takes the turn (threads only; it may wait). }
procedure AcquireFchPm;
procedure ReleaseFchPm;
{ With the turn: the index pair. }
function ReadFchPmIndexed(Index: Byte): Byte;
procedure WriteFchPmIndexed(Index, Value: Byte);
{ With the turn: the 8 bytes at FCH_PM_BASE, nil if they could not be
  mapped. }
function FchPmWindow: PByte;

implementation

uses
  Kernel.Mutex,
  Hal.PortIo,
  Memory.DeviceMapping;

const
  PageBytes = 4096;

var
  Turn: TMutex;
  TurnReady: Boolean = False;
  Window: PByte = nil;
  WindowPage: PByte = nil;

procedure PrepareFchPm;
begin
  if TurnReady then
    Exit;
  InitializeMutex(Turn);
  TurnReady := True;
end;

procedure AcquireFchPm;
begin
  AcquireMutex(Turn);
end;

procedure ReleaseFchPm;
begin
  ReleaseMutex(Turn);
end;

function ReadFchPmIndexed(Index: Byte): Byte;
begin
  WritePortByte(FchPmIndexPort, Index);
  Result := ReadPortByte(FchPmDataPort);
end;

procedure WriteFchPmIndexed(Index, Value: Byte);
begin
  WritePortByte(FchPmIndexPort, Index);
  WritePortByte(FchPmDataPort, Value);
end;

function FchPmWindow: PByte;
begin
  if WindowPage = nil then
  begin
    WindowPage := PByte(MapDeviceMemory(FchPmBase and not QWord(PageBytes - 1), PageBytes));
    if WindowPage <> nil then
      Window := WindowPage + (FchPmBase and (PageBytes - 1));
  end;
  Result := Window;
end;

end.
