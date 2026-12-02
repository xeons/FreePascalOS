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
  The i915 node's own ioctls (docs/Graphics.md, "The i915 interface
  served"): the table the framework dispatches DrmCommandBase + n through
  (Graphics.Ioctls), all of them allowed on the render node. Execbuffer
  answers ENODEV until the engines run (logged once).
}
unit Drivers.IntelIoctls;

{$mode objfpc}

interface

uses
  Graphics.Types;

var
  IntelIoctlTable: array[0..21] of TGraphicsIoctl;

{ Fills the table (before the device is registered). }
procedure PrepareIntelIoctls;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Debug.Output,
  Drivers.IntelGemIoctls,
  Drivers.IntelContextIoctls,
  Drivers.IntelQueryIoctls;

var
  ExecbufferRefusalLogged: Boolean;

function HandleExecbuffer2(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
begin
  if not ExecbufferRefusalLogged then
  begin
    ExecbufferRefusalLogged := True;
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWriteLine('execbuffer refused: the engines are not started yet');
    DebugEndMessage;
  end;
  Result := ErrorNoDevice;
end;

procedure Put(Index: LongInt; Code: QWord; Handler: TGraphicsIoctlHandler);
begin
  IntelIoctlTable[Index].Code := Code;
  IntelIoctlTable[Index].Handler := Handler;
  IntelIoctlTable[Index].Flags := IoctlRender;
end;

procedure PrepareIntelIoctls;
begin
  Put(0, DrmIoctlI915Getparam, @HandleGetparam);
  Put(1, DrmIoctlI915GemBusy, @HandleGemBusy);
  Put(2, DrmIoctlI915GemCreate, @HandleGemCreate);
  Put(3, DrmIoctlI915GemSetDomain, @HandleGemSetDomain);
  Put(4, DrmIoctlI915GemSetTiling, @HandleGemSetTiling);
  Put(5, DrmIoctlI915GemGetTiling, @HandleGemGetTiling);
  Put(6, DrmIoctlI915GemMmapOffset, @HandleGemMmapOffset);
  Put(7, DrmIoctlI915GemMadvise, @HandleGemMadvise);
  Put(8, DrmIoctlI915GemExecbuffer2Wr, @HandleExecbuffer2);
  Put(9, DrmIoctlI915GemWait, @HandleGemWait);
  Put(10, DrmIoctlI915GemContextCreateExt, @HandleContextCreateExt);
  Put(11, DrmIoctlI915GemContextDestroy, @HandleContextDestroy);
  Put(12, DrmIoctlI915GemSetCaching, @HandleGemSetCaching);
  Put(13, DrmIoctlI915GemGetCaching, @HandleGemGetCaching);
  Put(14, DrmIoctlI915RegRead, @HandleRegRead);
  Put(15, DrmIoctlI915GetResetStats, @HandleGetResetStats);
  Put(16, DrmIoctlI915GemContextGetparam, @HandleContextGetparam);
  Put(17, DrmIoctlI915GemContextSetparam, @HandleContextSetparam);
  Put(18, DrmIoctlI915Query, @HandleQuery);
  Put(19, DrmIoctlI915GemCreateExt, @HandleGemCreateExt);
  Put(20, DrmIoctlI915GemVmCreate, @HandleVmCreate);
  Put(21, DrmIoctlI915GemVmDestroy, @HandleVmDestroy);
end;

end.
