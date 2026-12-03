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
  fpmkunit, fppkg, fcl-fpcunit and chm: the build and test frameworks and help files.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FpmkunitSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, fpmkunit, fprepos, fpcunit, testregistry, chmreader, chmwriter, SampleChecks;

begin
  CheckSample(OSToString(freepascalos) = 'freepascalos', 'fpmkunit knows the system');
  CheckSample(StringToOS('freepascalos') = freepascalos, 'StringToOS');
  CheckSample(OSCPUSupported[freepascalos, x86_64] and OSCPUSupported[freepascalos, aarch64], 'OSCPUSupported');
  CheckSample(TFPRepository.ClassName = 'TFPRepository', 'TFPRepository');
  CheckSample(TTestCase.ClassName = 'TTestCase', 'TTestCase');
  CheckSample(TChmReader.ClassName = 'TChmReader', 'TChmReader');
  FinishSample('fpmkunit');
end.
