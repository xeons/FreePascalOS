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
  fcl-passrc and fcl-js: Pascal and JavaScript scanned.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclPassrcSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, PScanner, JSScanner, JSToken, SampleChecks;

var
  Resolver: TStreamResolver;
  Scanner: TPascalScanner;
  Source: TStringStream;
  JsSource: TStringStream;
  Lexer: TJSScanner;
  Tokens: Integer;
begin
  Resolver := TStreamResolver.Create;
  Source := TStringStream.Create('unit sample; interface implementation end.');
  Resolver.AddStream('sample.pas', Source);
  Scanner := TPascalScanner.Create(Resolver);
  try
    Scanner.OpenFile('sample.pas');
    CheckSample(Scanner.FetchToken = tkunit, 'TPascalScanner');
  finally
    Scanner.Free;
    Resolver.Free;
  end;
  JsSource := TStringStream.Create('var x = 6 * 7;');
  Lexer := TJSScanner.Create(JsSource);
  try
    Tokens := 0;
    while Lexer.FetchToken <> tjsEOF do
      Inc(Tokens);
    CheckSample(Tokens = 7, 'TJSScanner');
  finally
    Lexer.Free;
    JsSource.Free;
  end;
  FinishSample('fcl-passrc');
end.
