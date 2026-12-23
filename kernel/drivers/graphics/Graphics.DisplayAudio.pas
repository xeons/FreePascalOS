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
  drm_audio_component: i915's and amdgpu's get_eld, pin_eld_notify,
  sync_audio_rate, get_power).

  A display driver registers its GPU (its PCI function and graphics
  device) with its routines once its outputs are known; the HDMI
  codec's composite node (display-audio, Drivers.HdAudio.HdmiCodec)
  takes that GPU as its display part and asks it:

  - the ports: each output that can carry audio, its port number as the
    codec's pins name them (Intel: the DDI port, AMD: the audio
    endpoint), whether a monitor is there with its pipe running, and
    the monitor's ELD (Graphics.Eld, from its EDID);
  - PowerUp before streaming: the display's audio power (Intel's
    AUDIO_PLAYBACK well, the audio clock settings; AMD's endpoints'
    defaults);
  - EnablePort when a pin starts playing: the port's audio on at that
    sample rate (Intel's AUD_* sequence, AMD's azalia endpoint, DTO
    and stream encoder), and DisablePort when it stops;
  - Poll, every second from the codec's jack thread: the ports checked
    for monitors coming and going (their live hotplug state, the EDID
    read again), True when one changed; Linux's pin_eld_notify, asked
    for instead of sent.

  The routines run at passive level on the caller's thread; they may
  take the display driver's locks, and are called with the codec's own
  lock held (which no display routine takes).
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
  TDisplayAudioPort = record
    { The port number the codec's pins are mapped to (-1: none). }
    CodecPort: LongInt;
    { The KMS connector, -1 if it has none. }
    Connector: LongInt;
    IsDisplayPort: Boolean;
    { A monitor is there and its pipe runs. }
    Present: Boolean;
    { Its ELD (Length 0: a monitor that takes no audio). }
    Eld: TEld;
  end;

  TDisplayAudioPortCount = function(Context: Pointer): LongInt;
  TDisplayAudioReadPort = function(Context: Pointer; Index: LongInt; out Port: TDisplayAudioPort): Boolean;
  { A reason (a constant text) when it cannot, nil when it did. }
  TDisplayAudioPowerUp = function(Context: Pointer): PChar;
  TDisplayAudioEnablePort = function(Context: Pointer; Index: LongInt; Rate, Channels: LongWord): Boolean;
  TDisplayAudioDisablePort = procedure(Context: Pointer; Index: LongInt);
  TDisplayAudioPoll = function(Context: Pointer): Boolean;

  TDisplayAudioRoutines = record
    PortCount: TDisplayAudioPortCount;
    ReadPort: TDisplayAudioReadPort;
    PowerUp: TDisplayAudioPowerUp;
    EnablePort: TDisplayAudioEnablePort;
    DisablePort: TDisplayAudioDisablePort;
    Poll: TDisplayAudioPoll;
  end;

  PDisplayAudioProvider = ^TDisplayAudioProvider;
  TDisplayAudioProvider = record
    Pci: PPciDevice;
    Device: PGraphicsDevice;
    Kind: LongWord;
    Routines: TDisplayAudioRoutines;
    Context: Pointer;
  end;

procedure RegisterDisplayAudioProvider(Pci: PPciDevice; Device: PGraphicsDevice; Kind: LongWord;
  constref Routines: TDisplayAudioRoutines; Context: Pointer);
procedure UnregisterDisplayAudioProvider(Pci: PPciDevice);
{ The provider of the GPU at Pci, nil if its display driver has none
  (or has not started). }
function FindDisplayAudioProvider(Pci: PPciDevice): PDisplayAudioProvider;

{ The routines through the provider (nothing, or False, without them). }
function DisplayAudioPortCount(Provider: PDisplayAudioProvider): LongInt;
function ReadDisplayAudioPort(Provider: PDisplayAudioProvider; Index: LongInt; out Port: TDisplayAudioPort): Boolean;
function PowerUpDisplayAudio(Provider: PDisplayAudioProvider): PChar;
function EnableDisplayAudioPort(Provider: PDisplayAudioProvider; Index: LongInt; Rate, Channels: LongWord): Boolean;
procedure DisableDisplayAudioPort(Provider: PDisplayAudioProvider; Index: LongInt);
function PollDisplayAudio(Provider: PDisplayAudioProvider): Boolean;

{ The ELD of a KMS connector's monitor (its EDID, as the display driver
  read it). }
function ConnectorEld(Device: PGraphicsDevice; Connector: LongInt; DisplayPort: Boolean; out Eld: TEld): Boolean;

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
  constref Routines: TDisplayAudioRoutines; Context: Pointer);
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
      Providers[Index].Routines := Routines;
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

function DisplayAudioPortCount(Provider: PDisplayAudioProvider): LongInt;
begin
  Result := 0;
  if (Provider <> nil) and Assigned(Provider^.Routines.PortCount) then
    Result := Provider^.Routines.PortCount(Provider^.Context);
end;

function ReadDisplayAudioPort(Provider: PDisplayAudioProvider; Index: LongInt; out Port: TDisplayAudioPort): Boolean;
begin
  ZeroMemory(@Port, SizeOf(Port));
  Port.CodecPort := -1;
  Port.Connector := -1;
  Result := (Provider <> nil) and Assigned(Provider^.Routines.ReadPort) and
    Provider^.Routines.ReadPort(Provider^.Context, Index, Port);
end;

function PowerUpDisplayAudio(Provider: PDisplayAudioProvider): PChar;
begin
  Result := nil;
  if (Provider <> nil) and Assigned(Provider^.Routines.PowerUp) then
    Result := Provider^.Routines.PowerUp(Provider^.Context);
end;

function EnableDisplayAudioPort(Provider: PDisplayAudioProvider; Index: LongInt; Rate, Channels: LongWord): Boolean;
begin
  Result := (Provider <> nil) and Assigned(Provider^.Routines.EnablePort) and
    Provider^.Routines.EnablePort(Provider^.Context, Index, Rate, Channels);
end;

procedure DisableDisplayAudioPort(Provider: PDisplayAudioProvider; Index: LongInt);
begin
  if (Provider <> nil) and Assigned(Provider^.Routines.DisablePort) then
    Provider^.Routines.DisablePort(Provider^.Context, Index);
end;

function PollDisplayAudio(Provider: PDisplayAudioProvider): Boolean;
begin
  Result := (Provider <> nil) and Assigned(Provider^.Routines.Poll) and Provider^.Routines.Poll(Provider^.Context);
end;

function ConnectorEld(Device: PGraphicsDevice; Connector: LongInt; DisplayPort: Boolean; out Eld: TEld): Boolean;
var
  Entry: PKmsConnector;
begin
  ZeroMemory(@Eld, SizeOf(Eld));
  Result := False;
  if (Device = nil) or (Connector < 0) then
    Exit;
  AcquireMutex(Device^.Lock);
  if Connector < LongInt(Device^.Kms.Description.ConnectorCount) then
  begin
    Entry := @Device^.Kms.Connectors[Connector];
    if (Entry^.Status = DrmConnectionConnected) and (Entry^.EdidBytes > 0) then
      Result := BuildEld(@Entry^.Edid[0], Entry^.EdidBytes, DisplayPort, Eld);
  end;
  ReleaseMutex(Device^.Lock);
end;

end.
