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
  A virtio GPU scanout's cursor plane: drawn by the host over the
  picture, from a 64 x 64 resource made of the plane's framebuffer.

  A new framebuffer on the plane is copied to the host (on the control
  queue) and given to the cursor with its hotspot (update cursor, on the
  cursor queue); a move sends only the place (move cursor); turning the
  plane off is an update naming no resource. The place the host is told
  is the hotspot's: the plane's CRTC_X and CRTC_Y plus its hotspot
  (HOTSPOT_X, HOTSPOT_Y).

  The log says when the cursor is shown, hidden or given a new image,
  and where it came to rest after moving: a timer looks a quarter of a
  second after a move and writes the place if it changed since the last
  line, so a moving pointer writes a few lines, not one a move.
}
unit Drivers.VirtioGpuCursor;

{$mode objfpc}

interface

uses
  Graphics.KmsState,
  Drivers.VirtioGpuState;

const
  GpuCursorSize = 64;

{ Sets the scanout's cursor timer up. }
procedure InitializeGpuCursor(Scanout: PGpuScanoutState);
{ Tells the host what the scanout's cursor plane is now (Plane, its new
  state; Active: the CRTC is on). The device's lock is held. }
function UpdateGpuCursorPlane(Gpu: PVirtioGpu; Scanout: PGpuScanoutState; const Plane: TKmsPlaneState;
  Active: Boolean): Boolean;
{ After waking: the cursor shown again as it was. }
procedure RestoreGpuCursor(Gpu: PVirtioGpu; Scanout: PGpuScanoutState);

implementation

uses
  Abi.Graphics,
  Runtime.Memory,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Debug.Output,
  Graphics.Types,
  Drivers.VirtioGpuProtocol,
  Drivers.VirtioGpuQueues,
  Drivers.VirtioGpuResources;

const
  RestLogMilliseconds = 250;

procedure WriteCursorLine(Scanout: PGpuScanoutState; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('virtio-gpu');
  DebugWrite('scanout ');
  DebugWriteDecimal(Scanout^.Index);
  DebugWrite(' cursor ');
  DebugWrite(What);
  DebugWrite(' at ');
  DebugWriteSignedDecimal(Scanout^.CursorX);
  DebugWrite(',');
  DebugWriteSignedDecimal(Scanout^.CursorY);
  DebugWriteLine('');
  DebugEndMessage;
  Scanout^.LoggedX := Scanout^.CursorX;
  Scanout^.LoggedY := Scanout^.CursorY;
end;

procedure LogRestingPlace(Context: Pointer);
var
  Scanout: PGpuScanoutState;
begin
  Scanout := PGpuScanoutState(Context);
  if Scanout^.CursorShown and ((Scanout^.CursorX <> Scanout^.LoggedX) or (Scanout^.CursorY <> Scanout^.LoggedY)) then
    WriteCursorLine(Scanout, 'moved');
end;

procedure InitializeGpuCursor(Scanout: PGpuScanoutState);
begin
  InitializeTimer(Scanout^.RestTimer);
  InitializeDeferredCall(Scanout^.RestCall, @LogRestingPlace, Scanout);
end;

function SendCursor(Gpu: PVirtioGpu; Scanout: PGpuScanoutState; CommandType, ResourceId: LongWord): Boolean;
var
  Command: TGpuUpdateCursor;
begin
  ZeroMemory(@Command, SizeOf(Command));
  Command.Header.CommandType := CommandType;
  Command.Position.ScanoutId := Scanout^.Index;
  Command.Position.X := LongWord(Scanout^.CursorX);
  Command.Position.Y := LongWord(Scanout^.CursorY);
  Command.ResourceId := ResourceId;
  Command.HotspotX := LongWord(Scanout^.HotspotX);
  Command.HotspotY := LongWord(Scanout^.HotspotY);
  Result := SendGpuCursorCommand(@Gpu^.Gpu, Command);
end;

{ The framebuffer's picture copied to the host, then given to the
  cursor. }
function ShowImage(Gpu: PVirtioGpu; Scanout: PGpuScanoutState; Framebuffer: PKmsFramebuffer): Boolean;
var
  Resource: PGpuResource;
  Buffer: PGraphicsBufferObject;
begin
  Buffer := Framebuffer^.Buffers[0];
  Resource := EnsureBufferResource(Gpu, Buffer, GpuCursorSize, GpuCursorSize, GpuFormatBlueGreenRedAlpha);
  if Resource = nil then
    Exit(False);
  CleanBufferRows(Gpu, Buffer, Framebuffer^.Pitches[0], 0, GpuCursorSize);
  Scanout^.CursorResource := Resource^.Id;
  Result := BeginTransferToHost(@Gpu^.Gpu, Resource^.Id, GpuCursorSize, 0, 0, GpuCursorSize, GpuCursorSize) and
    RunGpuCommands(@Gpu^.Gpu) and SendCursor(Gpu, Scanout, GpuCommandUpdateCursor, Resource^.Id);
end;

function UpdateGpuCursorPlane(Gpu: PVirtioGpu; Scanout: PGpuScanoutState; const Plane: TKmsPlaneState;
  Active: Boolean): Boolean;
var
  Framebuffer: PKmsFramebuffer;
  Visible: Boolean;
  X: LongInt;
  Y: LongInt;
begin
  Framebuffer := PKmsFramebuffer(Plane.Framebuffer.Framebuffer);
  Visible := Active and (Framebuffer <> nil) and (Plane.Crtc = Scanout^.Crtc);
  if not Visible then
  begin
    Result := True;
    if Scanout^.CursorShown then
    begin
      Result := SendCursor(Gpu, Scanout, GpuCommandUpdateCursor, 0);
      WriteCursorLine(Scanout, 'hidden');
    end;
    Scanout^.CursorShown := False;
    Scanout^.CursorFramebuffer := nil;
    Exit;
  end;
  X := Plane.CrtcX + Plane.HotspotX;
  Y := Plane.CrtcY + Plane.HotspotY;
  if (Framebuffer <> Scanout^.CursorFramebuffer) or not Scanout^.CursorShown or
     (Plane.HotspotX <> Scanout^.HotspotX) or (Plane.HotspotY <> Scanout^.HotspotY) then
  begin
    Scanout^.CursorX := X;
    Scanout^.CursorY := Y;
    Scanout^.HotspotX := Plane.HotspotX;
    Scanout^.HotspotY := Plane.HotspotY;
    Result := ShowImage(Gpu, Scanout, Framebuffer);
    if not Scanout^.CursorShown then
      WriteCursorLine(Scanout, 'shown')
    else
      WriteCursorLine(Scanout, 'given an image');
    Scanout^.CursorShown := True;
    Scanout^.CursorFramebuffer := Framebuffer;
    Exit;
  end;
  Result := True;
  if (X = Scanout^.CursorX) and (Y = Scanout^.CursorY) then
    Exit;
  Scanout^.CursorX := X;
  Scanout^.CursorY := Y;
  Result := SendCursor(Gpu, Scanout, GpuCommandMoveCursor, Scanout^.CursorResource);
  SetTimer(Scanout^.RestTimer, RestLogMilliseconds, Scanout^.RestCall);
end;

procedure RestoreGpuCursor(Gpu: PVirtioGpu; Scanout: PGpuScanoutState);
begin
  if Scanout^.CursorShown and (Scanout^.CursorResource <> 0) then
    SendCursor(Gpu, Scanout, GpuCommandUpdateCursor, Scanout^.CursorResource);
end;

end.
