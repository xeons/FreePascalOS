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
  Which program a window belongs to: the name its process runs as (the
  executable's, notepad), which is how the desktop's programs are known
  (Desktop.Programs: their Command), how windows are grouped on the
  taskbar and pinned, and how programs name their menus
  (Configuration.ProgramMenus).

  The display server tells each window's process; its name is asked of
  the kernel once (the list of processes) and kept until the process is
  forgotten.
}
unit Desktop.ProgramIdentity;

{$mode objfpc}
{$H+}

interface

{ The name process ProcessId runs as ('' if the kernel does not know it). }
function ProgramNameOfProcess(ProcessId: QWord): string;
procedure ForgetProcessName(ProcessId: QWord);

implementation

uses
  Abi.SystemCalls,
  Sys.Kernel;

type
  TKnownProcess = record
    ProcessId: QWord;
    Name: string;
  end;

var
  Known: array of TKnownProcess;

function AskKernel(ProcessId: QWord): string;
var
  Information: TAbiProcessInformation;
  Index: QWord;
begin
  Result := '';
  Index := 0;
  while KernelListProcesses(Index, Information) >= 0 do
  begin
    if Information.ProcessId = ProcessId then
    begin
      Information.Name[High(Information.Name)] := #0;
      Exit(string(PChar(@Information.Name[0])));
    end;
    Inc(Index);
  end;
end;

function ProgramNameOfProcess(ProcessId: QWord): string;
var
  Index: LongInt;
begin
  for Index := 0 to High(Known) do
    if Known[Index].ProcessId = ProcessId then
      Exit(Known[Index].Name);
  Result := AskKernel(ProcessId);
  if Result = '' then
    Exit;
  SetLength(Known, Length(Known) + 1);
  Known[High(Known)].ProcessId := ProcessId;
  Known[High(Known)].Name := Result;
end;

procedure ForgetProcessName(ProcessId: QWord);
var
  Index: LongInt;
begin
  for Index := High(Known) downto 0 do
    if Known[Index].ProcessId = ProcessId then
      Delete(Known, Index, 1);
end;

end.
