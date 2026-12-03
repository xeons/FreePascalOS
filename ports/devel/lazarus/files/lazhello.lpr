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
  A console program built with lazbuild (lazhello.lpi), using the
  LazUtils package: the Lazarus port builds it on the host, and its
  tests build it again on the system with lazbuild and the native
  compiler, then run it.

    lazhello [WORD]   prints "lazhello: WORD in capitals, on <system>"
    lazhello --raise  ends with an exception, whose back trace names
                      the source lines (the project's default build
                      mode has debug information and -gl)
}
program lazhello;

{$mode objfpc}{$H+}

uses
  SysUtils, LazUTF8, LazFileUtils;

procedure RaiseWithBackTrace;
begin
  raise Exception.Create('lazhello was asked to raise');
end;

var
  Word: string;
begin
  if ParamStr(1) = '--raise' then
    RaiseWithBackTrace;
  if ParamCount > 0 then
    Word := ParamStr(1)
  else
    Word := 'grün';
  WriteLn(ExtractFileNameOnly(ParamStr(0)), ': ', UTF8UpperCase(Word), ' on ',
    LowerCase({$I %FPCTARGETOS%}));
end.
