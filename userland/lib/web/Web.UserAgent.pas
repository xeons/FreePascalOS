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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  What the engine says it is (HTTP's User-Agent and navigator.userAgent):
  the platform (FreePascalOS on its processor), the usual compatibility
  tokens every engine sends so sites serve their standard pages, and the
  engine itself. The web view and webbrowse both send it.
}
unit Web.UserAgent;

{$mode objfpc}
{$H+}

interface

const
{$ifdef CPUAARCH64}
  EngineUserAgent = 'Mozilla/5.0 (X11; FreePascalOS aarch64) AppleWebKit/537.36 (KHTML, like Gecko) libweb/1.0 ' +
    'Safari/537.36';
{$else}
  EngineUserAgent = 'Mozilla/5.0 (X11; FreePascalOS x86_64) AppleWebKit/537.36 (KHTML, like Gecko) libweb/1.0 ' +
    'Safari/537.36';
{$endif}

{ Other spellings of the same engine, for comparing how sites answer
  them (webbrowse --user-agent NAME). Each names FreePascalOS and libweb
  and no other browser's product: "standard" (EngineUserAgent), "no-safari"
  (without the trailing Safari token), "engine" (no compatibility tokens
  after the platform), "gecko-compatible" (rv: and Gecko/20100101 in place
  of the WebKit ones). An unknown name gives ''. }
function EngineUserAgentVariant(const Name: string): string;
function EngineUserAgentVariantNames: string;

implementation

const
{$ifdef CPUAARCH64}
  PlatformPart = 'Mozilla/5.0 (X11; FreePascalOS aarch64';
{$else}
  PlatformPart = 'Mozilla/5.0 (X11; FreePascalOS x86_64';
{$endif}
  EnginePart = 'libweb/1.0';

function EngineUserAgentVariant(const Name: string): string;
begin
  if Name = 'standard' then
    Result := EngineUserAgent
  else if Name = 'no-safari' then
    Result := PlatformPart + ') AppleWebKit/537.36 (KHTML, like Gecko) ' + EnginePart
  else if Name = 'engine' then
    Result := PlatformPart + ') ' + EnginePart
  else if Name = 'gecko-compatible' then
    Result := PlatformPart + '; rv:1.0) Gecko/20100101 ' + EnginePart
  else
    Result := '';
end;

function EngineUserAgentVariantNames: string;
begin
  Result := 'standard, no-safari, engine, gecko-compatible';
end;

end.
