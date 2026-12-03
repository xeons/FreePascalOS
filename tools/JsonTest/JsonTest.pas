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
  libjson on the host: the parser, its options and limits, the document
  model, the writer, numbers, the pull reader and the push parser,
  damaged documents, JSON Pointer, Patch and Merge Patch, RTTI mapping;
  then, when they are there, JSONTestSuite's parsing files and the
  json-patch test suite.

  JsonTest [TEST_PARSING_FOLDER [JSON_PATCH_TESTS_FOLDER]]
}
program JsonTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  TestChecks,
  JsonTest.Parsing,
  JsonTest.Values,
  JsonTest.Streaming,
  JsonTest.Extras,
  JsonTest.Suites;

begin
  RunParsingTests;
  RunValueTests;
  RunStreamingTests;
  RunExtraTests;
  if ParamCount >= 1 then
    RunParsingSuite(ParamStr(1));
  if ParamCount >= 2 then
    RunPatchSuite(ParamStr(2));
  FinishChecks('JSON TEST');
end.
