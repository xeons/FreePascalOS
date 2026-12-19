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
  The AMD driver's log lines: every line is tagged with the GPU
  ("[amdgpu 0000:03:00.0]"), so the boot log of a machine with two cards
  says which one spoke. The driver is tried on hardware the developer
  never sees, so it says what it does before each step and every value
  that decides something (docs/architecture/amd-graphics.md, "Trying the AMD driver on
  the real cards").
}
unit AmdGpu.Log;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

{ Starts a line (tag and all); end it with AmdLogEnd. Between them,
  Debug.Output's DebugWrite* write the rest. }
procedure AmdLogBegin(Gpu: PAmdGpu);
procedure AmdLogEnd;

{ A whole line. }
procedure AmdLog(Gpu: PAmdGpu; Text: PChar);
{ Text, then a value in hex. }
procedure AmdLogHex(Gpu: PAmdGpu; Text: PChar; Value: QWord);
{ "major.minor.revision" of an IP version. }
procedure AmdWriteIpVersion(Version: LongWord);
{ The text of a NUL-terminated array of characters, at most Capacity. }
procedure AmdWriteText(Text: PChar; Capacity: LongWord);

{ Says the bring-up is about to do Step, and gets the boot log onto the
  disk first, so a hang leaves the log ending here. }
procedure AmdAnnounceStep(Gpu: PAmdGpu; Step: PChar);

implementation

uses
  Debug.Output,
  Io.BootLogFile,
  AmdGpu.Discovery;

const
  { How long a step waits for the boot log to reach the disk. }
  BootLogFlushMilliseconds = 2000;

procedure AmdLogBegin(Gpu: PAmdGpu);
begin
  DebugBeginMessage;
  if Gpu = nil then
    DebugWriteTag('amdgpu')
  else
    DebugWriteTag(@Gpu^.Name[0]);
end;

procedure AmdLogEnd;
begin
  DebugEndMessage;
end;

procedure AmdLog(Gpu: PAmdGpu; Text: PChar);
begin
  AmdLogBegin(Gpu);
  DebugWriteLine(Text);
  AmdLogEnd;
end;

procedure AmdLogHex(Gpu: PAmdGpu; Text: PChar; Value: QWord);
begin
  AmdLogBegin(Gpu);
  DebugWrite(Text);
  DebugWrite('0x');
  DebugWriteHex(Value, 1);
  DebugWriteLine('');
  AmdLogEnd;
end;

procedure AmdWriteIpVersion(Version: LongWord);
begin
  DebugWriteDecimal(AmdIpMajor(Version));
  DebugWrite('.');
  DebugWriteDecimal(AmdIpMinor(Version));
  DebugWrite('.');
  DebugWriteDecimal(AmdIpRevision(Version));
end;

procedure AmdWriteText(Text: PChar; Capacity: LongWord);
var
  Index: LongWord;
begin
  Index := 0;
  while (Index < Capacity) and (Text[Index] <> #0) do
  begin
    DebugWriteCharacter(Text[Index]);
    Inc(Index);
  end;
end;

procedure AmdAnnounceStep(Gpu: PAmdGpu; Step: PChar);
begin
  AmdLog(Gpu, Step);
  FlushBootLogFile(BootLogFlushMilliseconds);
end;

end.
