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
  The display side of HDMI and DisplayPort audio: what a GPU's display
  driver offers the audio function of the same GPU (Linux's
  drm_audio_component: i915's and amdgpu's get_eld, the port's
  connection, enabling audio on the port).

  A display driver registers its GPU (its PCI function and graphics
  device) once its connectors are known; the HDMI codec's composite
  node (display-audio, Drivers.HdAudio.HdmiCodec) takes that GPU as its
  display part, and reads the ports here: each KMS connector that can
  carry audio, whether a monitor is connected, and its ELD built from
  the monitor's EDID (Graphics.Eld). EnableAudio, when the driver has
  it, turns the port's audio on with the ELD (Intel's AUD_* registers,
  AMD's azalia endpoints); without it the codec's ELD stays whatever the
  hardware says.
}
unit Graphics.DisplayAudio;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Pci,
  Graphics.Types,
  Graphics.Eld;

const
  MaximumDisplayAudioProviders = 4;
  DisplayAudioIntel = 1;
  DisplayAudioAmd = 2;

type
  { Turns audio on (Eld given) or off (nil) on the display's Port. }
  TDisplayAudioEnable = function(Context: Pointer; Port: LongInt; Eld: PEld): Boolean;

  PDisplayAudioProvider = ^TDisplayAudioProvider;
  TDisplayAudioProvider = record
    Pci: PPciDevice;
    Device: PGraphicsDevice;
    Kind: LongWord;
    EnableAudio: TDisplayAudioEnable;
    Context: Pointer;
  end;

  TDisplayAudioPort = record
    Connector: LongInt;
    ConnectorType: LongWord;
    Connected: Boolean;
    Eld: TEld;
  end;

procedure RegisterDisplayAudioProvider(Pci: PPciDevice; Device: PGraphicsDevice; Kind: LongWord;
  EnableAudio: TDisplayAudioEnable; Context: Pointer);
procedure UnregisterDisplayAudioProvider(Pci: PPciDevice);
{ The provider of the GPU at Pci, nil if its display driver has none
  (or has not started). }
function FindDisplayAudioProvider(Pci: PPciDevice): PDisplayAudioProvider;
{ How many of its connectors can carry audio (HDMI, DisplayPort,
  embedded DisplayPort), and the Index-th of them. }
function DisplayAudioPortCount(Provider: PDisplayAudioProvider): LongInt;
function ReadDisplayAudioPort(Provider: PDisplayAudioProvider; Index: LongInt; out Port: TDisplayAudioPort): Boolean;

implementation

uses
  Abi.Graphics,
  Runtime.Memory,
  Kernel.Mutex;

var
  Providers: array[0..MaximumDisplayAudioProviders - 1] of TDisplayAudioProvider;
  ProviderLock: TMutex;
  LockReady: Boolean;

procedure EnsureLock;
begin
  if not LockReady then
  begin
    InitializeMutex(ProviderLock);
    LockReady := True;
  end;
end;

procedure RegisterDisplayAudioProvider(Pci: PPciDevice; Device: PGraphicsDevice; Kind: LongWord;
  EnableAudio: TDisplayAudioEnable; Context: Pointer);
var
  Index: LongInt;
begin
  EnsureLock;
  AcquireMutex(ProviderLock);
  for Index := 0 to MaximumDisplayAudioProviders - 1 do
    if (Providers[Index].Pci = nil) or (Providers[Index].Pci = Pci) then
    begin
      Providers[Index].Device := Device;
      Providers[Index].Kind := Kind;
      Providers[Index].EnableAudio := EnableAudio;
      Providers[Index].Context := Context;
      Providers[Index].Pci := Pci;
      Break;
    end;
  ReleaseMutex(ProviderLock);
end;

procedure UnregisterDisplayAudioProvider(Pci: PPciDevice);
var
  Index: LongInt;
begin
  EnsureLock;
  AcquireMutex(ProviderLock);
  for Index := 0 to MaximumDisplayAudioProviders - 1 do
    if Providers[Index].Pci = Pci then
      ZeroMemory(@Providers[Index], SizeOf(Providers[Index]));
  ReleaseMutex(ProviderLock);
end;

function FindDisplayAudioProvider(Pci: PPciDevice): PDisplayAudioProvider;
var
  Index: LongInt;
begin
  Result := nil;
  if Pci = nil then
    Exit;
  EnsureLock;
  AcquireMutex(ProviderLock);
  for Index := 0 to MaximumDisplayAudioProviders - 1 do
    if Providers[Index].Pci = Pci then
    begin
      Result := @Providers[Index];
      Break;
    end;
  ReleaseMutex(ProviderLock);
end;

function CarriesAudio(ConnectorType: LongWord): Boolean;
begin
  Result := ConnectorType in [DrmModeConnectorDisplayPort, DrmModeConnectorHdmia, DrmModeConnectorHdmib,
    DrmModeConnectorEdp];
end;

function NthAudioConnector(Device: PGraphicsDevice; Index: LongInt): LongInt;
var
  Connector: LongInt;
begin
  for Connector := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    if CarriesAudio(Device^.Kms.Connectors[Connector].ConnectorType) then
    begin
      if Index = 0 then
        Exit(Connector);
      Dec(Index);
    end;
  Result := -1;
end;

function DisplayAudioPortCount(Provider: PDisplayAudioProvider): LongInt;
var
  Connector: LongInt;
begin
  Result := 0;
  if (Provider = nil) or (Provider^.Device = nil) then
    Exit;
  for Connector := 0 to Provider^.Device^.Kms.Description.ConnectorCount - 1 do
    if CarriesAudio(Provider^.Device^.Kms.Connectors[Connector].ConnectorType) then
      Inc(Result);
end;

function ReadDisplayAudioPort(Provider: PDisplayAudioProvider; Index: LongInt; out Port: TDisplayAudioPort): Boolean;
var
  Device: PGraphicsDevice;
  Connector: PKmsConnector;
begin
  ZeroMemory(@Port, SizeOf(Port));
  Result := False;
  if (Provider = nil) or (Provider^.Device = nil) then
    Exit;
  Device := Provider^.Device;
  AcquireMutex(Device^.Lock);
  Port.Connector := NthAudioConnector(Device, Index);
  if Port.Connector >= 0 then
  begin
    Connector := @Device^.Kms.Connectors[Port.Connector];
    Port.ConnectorType := Connector^.ConnectorType;
    Port.Connected := Connector^.Status = DrmConnectionConnected;
    if Port.Connected then
      BuildEld(@Connector^.Edid[0], Connector^.EdidBytes,
        Connector^.ConnectorType in [DrmModeConnectorDisplayPort, DrmModeConnectorEdp], Port.Eld);
    Result := True;
  end;
  ReleaseMutex(Device^.Lock);
end;

end.
