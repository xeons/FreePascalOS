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

  Recording the default state follows Linux's
  drivers/gpu/drm/i915/gt/intel_gt.c (__engines_record_defaults: a first
  request with restore inhibited carrying the context workarounds, the
  engine idle so the image is saved, the image kept as the engine's
  default_state) and intel_lrc.c (lrc_init_state, which starts every new
  context from it):

  Copyright 2019 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The engines' recorded default context images (docs/architecture/intel-graphics.md,
  "Hardware contexts"). The kernel context's first request (the store-
  dword self test) ran with restore inhibited and carried the context
  workarounds; once the engine is idle it has saved that context's whole
  image - every register the context holds, as the engine's power-on
  state plus the workarounds left them. That image, kept, is where every
  new context of the engine starts (Drivers.IntelHardwareContexts copies
  it and writes the context's own ring and address space in), as i915
  does, instead of each new context starting with restore inhibited and
  replaying the workarounds.

  The image counts only if the engine really saved it: the saved
  RING_HEAD must be where the kernel context's ring ends, and its first
  dword an MI_LOAD_REGISTER_IMM. Otherwise (or with
  intel.defaultimage=off) new contexts keep the restore-inhibit path.
}
unit Drivers.IntelDefaultImage;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

{ Records Engine's default image from its kernel context (which has run
  its first request); True if it was recorded (logged either way). }
function RecordIntelDefaultImage(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Debug.Output,
  Drivers.IntelEngineRegisters,
  Drivers.IntelContextImage,
  Drivers.IntelGttEntries,
  Drivers.IntelGgttObjects,
  Drivers.IntelExeclists,
  Drivers.IntelHardwareContexts;

const
  IdleWaitMilliseconds = 100;

procedure LogResult(Engine: PIntelEngine; What: PChar; State: PLongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Engine^.Name);
  DebugWrite(': ');
  DebugWrite(What);
  if State <> nil then
  begin
    DebugWrite(' (LRI 0x');
    DebugWriteHex(State[1], 8);
    DebugWrite(', RING_HEAD 0x');
    DebugWriteHex(State[ContextRingHead], 8);
    DebugWrite(', CONTEXT_CONTROL 0x');
    DebugWriteHex(State[ContextControl], 8);
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

function RecordIntelDefaultImage(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
var
  Context: PIntelHardwareContext;
  State: PLongWord;
  Bytes: QWord;
begin
  Result := False;
  Context := Engine^.KernelContext;
  if Context = nil then
    Exit;
  if not WaitForIntelEngineIdle(Engine, IdleWaitMilliseconds) then
  begin
    LogResult(Engine, 'did not go idle after its first request: no default context image, '
      + 'new contexts start with restore inhibited', nil);
    Exit;
  end;
  State := ContextRegisterState(Context);
  if not SavedImageIsValid(State, Engine^.Base, Context^.Tail) then
  begin
    LogResult(Engine, 'its saved image does not look saved: no default context image, '
      + 'new contexts start with restore inhibited', State);
    Exit;
  end;
  Bytes := QWord(Engine^.ContextPages) * GttPageSize;
  Engine^.DefaultImage := AllocateKernelMemory(Bytes);
  if Engine^.DefaultImage = nil then
    Exit;
  CopyMemory(Engine^.DefaultImage, GgttObjectAddress(Context^.State), Bytes);
  LogResult(Engine, 'default context image recorded', State);
  Result := True;
end;

end.
