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
  libwebmedia's media backend for libweb: canPlayType and
  isTypeSupported from WebMedia.MimeTypes, players over libmedia
  (WebMedia.Player), Media Source Extensions' sources
  (WebMedia.MediaSources) and their players (WebMedia.SourceReader).
  Registered when the unit is used.
}
unit WebMedia.Backend;

{$mode objfpc}
{$H+}

interface

implementation

uses
  SysUtils,
  Web.Media.Backend,
  WebMedia.MimeTypes,
  WebMedia.PacketSources,
  WebMedia.MediaSources,
  WebMedia.SourceReader,
  WebMedia.Player;

type
  TNativeMediaBackend = class(TWebMediaBackend)
  public
    function CanPlayType(const MimeType: string): TMediaSupport; override;
    function IsSourceTypeSupported(const MimeType: string): Boolean; override;
    function CreatePlayer(Input: TMediaInputStream; Notify: TMediaPlayerNotify): TWebMediaPlayer; override;
    function CreateMediaSource: TMediaSourceHandle; override;
    function CreateSourcePlayer(Source: TMediaSourceHandle; Notify: TMediaPlayerNotify): TWebMediaPlayer; override;
  end;

function TNativeMediaBackend.CanPlayType(const MimeType: string): TMediaSupport;
begin
  Result := MediaCanPlayType(MimeType);
end;

function TNativeMediaBackend.IsSourceTypeSupported(const MimeType: string): Boolean;
begin
  Result := MediaSourceTypeSupported(MimeType);
end;

function TNativeMediaBackend.CreatePlayer(Input: TMediaInputStream; Notify: TMediaPlayerNotify): TWebMediaPlayer;
begin
  Result := TNativeMediaPlayer.Create(TDemuxerPacketSource.Create(Input), True, Notify);
end;

function TNativeMediaBackend.CreateMediaSource: TMediaSourceHandle;
begin
  Result := TNativeMediaSource.Create;
end;

function TNativeMediaBackend.CreateSourcePlayer(Source: TMediaSourceHandle; Notify: TMediaPlayerNotify): TWebMediaPlayer;
begin
  Result := nil;
  if Source is TNativeMediaSource then
    Result := TNativeMediaPlayer.Create(TSourcePacketSource.Create(TNativeMediaSource(Source)), True, Notify);
end;

var
  Backend: TNativeMediaBackend;

initialization
  Backend := TNativeMediaBackend.Create;
  RegisterMediaBackend(Backend);
finalization
  if MediaBackend = Backend then
    RegisterMediaBackend(nil);
  FreeAndNil(Backend);
end.
