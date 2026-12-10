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
  The kinds of request a filter can name, and the category bits a
  compiled filter is filed under (uBO's realms):

    bits 0-1   action: block 0, allow 1, block important 2
    bits 3-4   party: any 0, first 8, third 16
    bits 5-9   the request type (0: any type)
    bit 10     decided on the response's headers
    bits 11-13 a modifier ($redirect-rule, $removeparam, $csp...)

  Types after Other (popups, the document itself, the hiding switches,
  inline scripts and fonts) are behaviour: only filters that name them
  apply, a filter without types never does.
}
unit ContentBlocking.RequestTypes;

{$mode objfpc}
{$H+}

interface

type
  TRequestType = (
    RequestNone,
    RequestStylesheet,
    RequestImage,
    RequestObject,
    RequestScript,
    RequestXhr,
    RequestSubFrame,
    RequestFont,
    RequestMedia,
    RequestWebSocket,
    RequestPing,
    RequestOther,
    RequestPopup,
    RequestPopunder,
    RequestMainFrame,
    RequestGenericHide,
    RequestSpecificHide,
    RequestInlineFont,
    RequestInlineScript,
    RequestCname,
    RequestWebRtc,
    RequestUnsupported);

const
  BlockRealm = 0;
  AllowRealm = 1;
  ImportantRealm = 2;
  BlockImportantRealm = BlockRealm or ImportantRealm;
  ActionRealmMask = 3;
  FirstPartyRealm = 8;
  ThirdPartyRealm = 16;
  PartyRealmMask = FirstPartyRealm or ThirdPartyRealm;
  TypeRealmOffset = 5;
  TypeRealmMask = 31 shl TypeRealmOffset;
  HeadersRealm = 1 shl 10;
  RedirectRealm = 1 shl 11;
  RemoveParamRealm = 2 shl 11;
  CspRealm = 3 shl 11;
  PermissionsRealm = 4 shl 11;
  UrlTransformRealm = 5 shl 11;
  ReplaceRealm = 6 shl 11;
  UrlSkipRealm = 7 shl 11;
  ModifyRealmMask = 7 shl 11;

type
  TModifierKind = (ModifierNone, ModifierRedirect, ModifierRedirectRule, ModifierRemoveParam, ModifierCsp,
    ModifierPermissions, ModifierUrlTransform, ModifierReplace, ModifierUrlSkip);

{ The bit a filter's type mask has for Kind (0 for RequestNone). }
function TypeBit(Kind: TRequestType): LongWord; inline;
{ The category bits of Kind (Ord shifted into place). }
function TypeRealm(Kind: TRequestType): LongWord; inline;
{ Every network type (Stylesheet .. Other). }
function AllNetworkTypeBits: LongWord;
{ What $all means: the network types, popups, documents, inline fonts
  and scripts. }
function AllTypeBits: LongWord;
{ Types matched only by filters that name them (popups and later). }
function IsBehaviourType(Kind: TRequestType): Boolean; inline;
{ The realm a modifier's filters are filed under (0: none). }
function ModifierRealm(Kind: TModifierKind): LongWord;
{ The name the logger shows ("script", "xhr", "frame", "doc"...). }
function RequestTypeName(Kind: TRequestType): string;
{ A type by uBO's or the browser's name ("xmlhttprequest", "sub_frame",
  "main_frame"...); False when unknown. }
function RequestTypeFromName(const Name: string; out Kind: TRequestType): Boolean;

implementation

function TypeBit(Kind: TRequestType): LongWord;
begin
  if Kind = RequestNone then
    Result := 0
  else
    Result := LongWord(1) shl (Ord(Kind) - 1);
end;

function TypeRealm(Kind: TRequestType): LongWord;
begin
  Result := LongWord(Ord(Kind)) shl TypeRealmOffset;
end;

function AllNetworkTypeBits: LongWord;
begin
  Result := (LongWord(1) shl Ord(RequestOther)) - 1;
end;

function AllTypeBits: LongWord;
begin
  Result := AllNetworkTypeBits or TypeBit(RequestPopup) or TypeBit(RequestMainFrame) or
    TypeBit(RequestInlineFont) or TypeBit(RequestInlineScript);
end;

function IsBehaviourType(Kind: TRequestType): Boolean;
begin
  Result := (Kind = RequestNone) or (Ord(Kind) > Ord(RequestOther));
end;

function ModifierRealm(Kind: TModifierKind): LongWord;
begin
  case Kind of
    ModifierRedirect, ModifierRedirectRule: Result := RedirectRealm;
    ModifierRemoveParam: Result := RemoveParamRealm;
    ModifierCsp: Result := CspRealm;
    ModifierPermissions: Result := PermissionsRealm;
    ModifierUrlTransform: Result := UrlTransformRealm;
    ModifierReplace: Result := ReplaceRealm;
    ModifierUrlSkip: Result := UrlSkipRealm;
  else
    Result := 0;
  end;
end;

const
  TypeNames: array[TRequestType] of string = ('', 'stylesheet', 'image', 'object', 'script', 'xhr', 'frame',
    'font', 'media', 'websocket', 'ping', 'other', 'popup', 'popunder', 'doc', 'generichide', 'specifichide',
    'inline-font', 'inline-script', 'cname', 'webrtc', 'unsupported');

function RequestTypeName(Kind: TRequestType): string;
begin
  Result := TypeNames[Kind];
end;

function RequestTypeFromName(const Name: string; out Kind: TRequestType): Boolean;
var
  Candidate: TRequestType;
begin
  Result := True;
  case Name of
    'xmlhttprequest', 'fetch': Kind := RequestXhr;
    'sub_frame', 'subdocument': Kind := RequestSubFrame;
    'main_frame', 'document': Kind := RequestMainFrame;
    'beacon': Kind := RequestPing;
    'object_subrequest': Kind := RequestObject;
    'no_type': Kind := RequestNone;
    'css': Kind := RequestStylesheet;
  else
    for Candidate := Succ(RequestNone) to High(TRequestType) do
      if TypeNames[Candidate] = Name then
      begin
        Kind := Candidate;
        Exit;
      end;
    Kind := RequestOther;
    Result := False;
  end;
end;

end.
