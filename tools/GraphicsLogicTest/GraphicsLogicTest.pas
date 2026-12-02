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
  Host test of the graphics framework's pure logic (make
  graphics-logic-test, docs/Graphics.md "Tests"): the range allocator
  (alignment, windows, top-down, reserving, fragmentation against a
  model), the memory manager (placement order, eviction in LRU order,
  pinned and busy buffers, fallback domains, a failed move), fence order
  across wrap-around, timeline points, the scheduler's choice (priority,
  round robin, dependencies, queue depth, stopped entities), the handle
  tables, and the KMS checks of atomic states.

  Prints every failed check and exits with 1 if there was one.
}
program GraphicsLogicTest;

{$mode objfpc}

uses
  SysUtils,
  Abi.Graphics,
  GraphicsTestSupport,
  RangeAllocatorTests,
  MemoryManagerTests,
  SchedulingTests,
  KmsCheckTests;

begin
  RunRangeAllocatorTests;
  RunMemoryManagerTests;
  RunFenceAndTimelineTests;
  RunSchedulerTests;
  RunHandleTableTests;
  RunKmsCheckTests;
  if Failures > 0 then
  begin
    WriteLn('GRAPHICS LOGIC TEST: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
  WriteLn('graphics-logic-test: all ', Checks, ' checks passed');
end.
