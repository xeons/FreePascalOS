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
  Finding the displays, the console's first.

  The first display is the one the firmware showed the boot on. In the
  console step the device manager starts the display driver that can
  take it over: a driver with DriverFlagFirmwareConsole on the PCI node
  whose memory holds the firmware's framebuffer (Drivers.BochsDisplay),
  else, on x86-64, one with DriverFlagConsoleOnly (Drivers.IntelGpu,
  which takes the firmware's pipes over). If none took it, the
  firmware's framebuffer is used as it is, in the one mode the firmware
  set. Then the display service is marked running and the device
  manager starts every other display driver's nodes in their order:
  the other Bochs devices, each scanout of a virtio GPU
  (Drivers.VirtioGpu, the first display when the firmware left no
  framebuffer: its own graphics output on a virtio GPU only blits), the
  AMD GPUs (each brought up on a thread of its own; the firmware's
  framebuffer stays the console until one registers a KMS device).
}
unit Drivers.Displays;

{$mode objfpc}

interface

uses
  Boot.Information;

procedure InitializeDisplays(const Framebuffer: TFramebufferInformation);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Drivers.DisplayDevice,
  Drivers.DisplayHolds,
  Drivers.GraphicsOptions,
  Drivers.NarrowFramebuffer,
  Drivers.FirmwareConsole,
  Io.DeviceNodes,
  Io.DeviceManager;

const
  BytesPerPixel = 4;

{ The firmware's framebuffer, without a driver: one mode, no changing it. }
procedure RegisterFirmwareDisplay(const Framebuffer: TFramebufferInformation);
var
  Adapter: TDisplayAdapter;
begin
  if (Framebuffer.PhysicalBase = 0) or (Framebuffer.Width = 0) then
    Exit;
  { 16 bits a pixel: through a 32-bit copy. }
  if Framebuffer.PixelFormat = PixelFormatRedGreenBlue565 then
  begin
    RegisterNarrowFramebufferDisplay(Framebuffer);
    Exit;
  end;
  ZeroMemory(@Adapter, SizeOf(Adapter));
  Adapter.FramebufferPhysical := Framebuffer.PhysicalBase;
  Adapter.Width := Framebuffer.Width;
  Adapter.Height := Framebuffer.Height;
  Adapter.Pitch := QWord(Framebuffer.PixelsPerScanLine) * BytesPerPixel;
  Adapter.FramebufferBytes := Adapter.Pitch * Framebuffer.Height;
  Adapter.MaximumWidth := Framebuffer.Width;
  Adapter.MaximumHeight := Framebuffer.Height;
  Adapter.DriverName := 'firmware';
  if Framebuffer.PixelFormat = PixelFormatRedGreenBlue then
    Adapter.PixelFormat := DisplayFormatRedGreenBlue
  else
    Adapter.PixelFormat := DisplayFormatBlueGreenRed;
  if Framebuffer.HasEdid <> 0 then
  begin
    CopyMemory(@Adapter.Edid[0], @Framebuffer.Edid[0], EdidBlockSize);
    Adapter.HasEdid := True;
  end;
  RegisterDisplay(Adapter);
end;

{ The first PCI node whose chosen driver has Flag and
  (WithFramebuffer) whose memory holds the framebuffer; nil if none.
  Without WithFramebuffer a device tree node too (a display such as the
  Raspberry Pi's, whose firmware framebuffer is in system memory). }
function FindConsoleNode(Flag: LongWord; WithFramebuffer: Boolean; Physical: QWord): PDeviceNode;
var
  Index: LongInt;
  Node: PDeviceNode;
  Driver: PDriverDescription;
begin
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    if ((Node^.Bus <> DeviceBusPci) and (WithFramebuffer or (Node^.Bus <> DeviceBusDeviceTree))) or
       ((Node^.State <> DeviceStateFound) and (Node^.State <> DeviceStateWaiting)) then
      Continue;
    Driver := ChosenDriverOf(Node);
    if (Driver = nil) or ((Driver^.Flags and Flag) = 0) then
      Continue;
    if WithFramebuffer and not NodeHoldsAddress(Node, Physical) then
      Continue;
    Exit(Node);
  end;
  Result := nil;
end;

{ A native driver that takes the firmware's display over (its console). }
procedure TakeConsoleOver(const Framebuffer: TFramebufferInformation);
var
  Node: PDeviceNode;
begin
  OpenConsoleTakeover;
  if (Framebuffer.PhysicalBase <> 0) and (Framebuffer.Width <> 0) then
  begin
    Node := FindConsoleNode(DriverFlagFirmwareConsole, True, Framebuffer.PhysicalBase);
    if Node <> nil then
      StartDeviceNodeNow(Node);
  end;
  if not ConsoleIsTaken then
  begin
    Node := FindConsoleNode(DriverFlagConsoleOnly, False, 0);
    if Node <> nil then
      StartDeviceNodeNow(Node);
  end;
  CloseConsoleTakeover;
end;

procedure InitializeDisplays(const Framebuffer: TFramebufferInformation);
begin
  WriteGraphicsOptionsSummary;
  RegisterDisplayHolds;
  SetFirmwareFramebuffer(Framebuffer);
  TakeConsoleOver(Framebuffer);
  if not ConsoleIsTaken then
    RegisterFirmwareDisplay(Framebuffer);
  MarkDeviceServiceReady(DeviceServiceDisplays);
end;

end.
