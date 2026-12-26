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
  Host test of the Intel GPU driver's pure logic (make intel-gpu-test,
  docs/architecture/intel-graphics.md "The Intel driver", "Tests"): platforms and south
  bridges by device ID, the stolen memory and GGTT size, GGTT and PPGTT
  entries, transcoder timings as modes and EDID timings, the GT topology
  and timestamp frequency from the fuses, and the VBT
  parser.

  Prints every failed check and exits with 1 if there was one.
}
program IntelGpuTest;

{$mode objfpc}

uses
  SysUtils,
  IntelTestSupport,
  EncodingTests,
  VbtTests,
  EngineTests,
  ExeclistTests,
  BindingTests,
  PowerTests,
  ModesetTests,
  DmcTests,
  Gen9Tests,
  Gen9DisplayTests,
  Gen9PanelTests,
  Gen9PipeTests,
  Gen9GtTests,
  Gen9PowerTests,
  CacheTests,
  HdmiTests,
  HotplugTests,
  TypecPortTests,
  MstStreamTests,
  TypecLinkTests,
  MstConfigTests,
  UapiTests;

begin
  RunPlatformTests;
  RunStolenMemoryTests;
  RunGttEntryTests;
  RunModeTimingTests;
  RunTopologyTests;
  RunEngineTests;
  RunExeclistTests;
  RunBindingTests;
  RunPowerTests;
  RunModesetTests;
  RunDmcTests;
  RunVbtTests;
  RunGen9Tests(ParamStr(2));
  RunGen9DisplayTests;
  RunGen9PanelTests;
  RunGen9PipeTests;
  RunGen9GtTests;
  RunGen9PowerTests;
  RunCacheTests;
  if ParamStr(2) <> '' then
    RunHdmiTests(ExtractFilePath(ParamStr(2)))
  else
    RunHdmiTests('');
  RunHotplugTests;
  RunTypecPortTests;
  RunMstStreamTests;
  RunTypecLinkTests;
  RunMstConfigTests;
  RunUapiTests;
  if Failures > 0 then
  begin
    WriteLn('INTEL GPU TEST: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
  WriteLn('intel-gpu-test: all ', Checks, ' checks passed');
end.
