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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  A network filter as parsed from a list line, before it is compiled
  into the filter image: its pattern, anchors and options.
}
unit ContentBlocking.NetworkFilters;

{$mode objfpc}
{$H+}

interface

uses
  ContentBlocking.RequestTypes;

const
  { Anchor bits. }
  AnchorRight = 1;
  AnchorLeft = 2;
  AnchorHostname = 4;

  { Option units: options tested after the pattern matched (uBO's
    optionUnitBits); a pure hostname filter without any goes to the
    hostname dictionary. }
  UnitFrom = 1;
  UnitTo = 2;
  UnitDenyAllow = 8;
  UnitHeader = 16;
  UnitStrictParty = 32;
  UnitModify = 64;
  UnitNotType = 128;
  UnitImportant = 256;
  UnitMethod = 512;
  UnitIpAddress = 1024;
  UnitMessage = 2048;
  UnitTop = 4096;

  { Method bits. }
  MethodConnect = 1;
  MethodDelete = 2;
  MethodGet = 4;
  MethodHead = 8;
  MethodOptions = 16;
  MethodPatch = 32;
  MethodPost = 64;
  MethodPut = 128;

type
  TPatternFlavor = (PatternAny, PatternHostname, PatternPlain, PatternGeneric, PatternRegex);

  TFilterParseResult = (ParsedFilter, ParsedNothing, ParsedInvalid, ParsedUnsupported);

  TNetworkFilter = record
    Raw: string;
    IsException: Boolean;
    Important: Boolean;
    BadFilter: Boolean;
    MatchCase: Boolean;
    HasOptions: Boolean;
    Anchor: Byte;
    Pattern: string;
    Flavor: TPatternFlavor;
    { FirstPartyRealm, ThirdPartyRealm or 0 (any). }
    Party: LongWord;
    TypeBits: LongWord;
    NotTypeBits: LongWord;
    MethodBits: LongWord;
    NotMethodBits: LongWord;
    { 1: same hostname only, -1: another hostname only. }
    StrictParty: Integer;
    { Entries: "example.com", "~example.com", "example.*", "/regex/". }
    FromDomains: array of string;
    ToDomains: array of string;
    DenyAllow: array of string;
    Modifier: TModifierKind;
    ModifierValue: string;
    { From a trusted list (its trusted-only options apply). }
    TrustedSource: Boolean;
    { $header=: the header's name and what its value must be. }
    HeaderSpec: string;
    OptionUnits: LongWord;
  end;

function MethodBitFromName(const Name: string): LongWord;
function MethodBitOfRequest(const Method: string): LongWord;

implementation

function MethodBitFromName(const Name: string): LongWord;
begin
  case Name of
    'connect': Result := MethodConnect;
    'delete': Result := MethodDelete;
    'get': Result := MethodGet;
    'head': Result := MethodHead;
    'options': Result := MethodOptions;
    'patch': Result := MethodPatch;
    'post': Result := MethodPost;
    'put': Result := MethodPut;
  else
    Result := 0;
  end;
end;

function MethodBitOfRequest(const Method: string): LongWord;
begin
  case Method of
    'CONNECT', 'connect': Result := MethodConnect;
    'DELETE', 'delete': Result := MethodDelete;
    'GET', 'get', '': Result := MethodGet;
    'HEAD', 'head': Result := MethodHead;
    'OPTIONS', 'options': Result := MethodOptions;
    'PATCH', 'patch': Result := MethodPatch;
    'POST', 'post': Result := MethodPost;
    'PUT', 'put': Result := MethodPut;
  else
    Result := 0;
  end;
end;

end.
