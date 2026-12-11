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
  What the media elements can play, answered truthfully from what
  libmedia, libvideo and libav1 decode: canPlayType and
  MediaSource.isTypeSupported.

  Containers: WebM and Matroska, MP4 (ISO BMFF), Ogg, MP3, FLAC, WAV.
  Codecs: VP8, VP9 (every profile), AV1 (Main, High, Professional),
  Opus, Vorbis, FLAC, MP3 and PCM. H.264, HEVC, AAC and Theora are not
  decoded, so a type naming them gets "" (a page then offers another
  source). A type without codecs gets "maybe", with only known codecs
  "probably". Media Source Extensions take the WebM and MP4 byte stream
  formats; the extra parameters YouTube asks with (width, height,
  framerate, eotf) refuse pictures past 2560 x 1440 or 60 frames a
  second and HDR transfer functions, which are not tone mapped.
}
unit WebMedia.MimeTypes;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Media.Backend;

type
  TMediaContainerKind = (ContainerUnknown, ContainerWebm, ContainerMp4, ContainerOgg, ContainerMp3, ContainerFlac,
    ContainerWav);

  TParsedMediaType = record
    Essence: string;
    Codecs: array of string;
    HasCodecs: Boolean;
    Container: TMediaContainerKind;
    IsAudioOnly: Boolean;
    { Parameters of isTypeSupported (0 / '' when not given). }
    Width, Height: Integer;
    FrameRate: Double;
    Eotf: string;
  end;

function ParseMediaType(const Text: string): TParsedMediaType;
{ Whether Codec (an RFC 6381 string or a short name) is decoded inside
  Container. }
function CodecSupported(const Codec: string; Container: TMediaContainerKind): Boolean;
function MediaCanPlayType(const Text: string): TMediaSupport;
function MediaSourceTypeSupported(const Text: string): Boolean;

implementation

function Unquote(const Text: string): string;
begin
  Result := Trim(Text);
  if (Length(Result) >= 2) and (Result[1] = '"') and (Result[Length(Result)] = '"') then
    Result := Copy(Result, 2, Length(Result) - 2);
end;

function SplitCodecs(const Text: string): TStringArray;
var
  Parts: TStringArray;
  Index, Count: Integer;
begin
  Parts := Text.Split([',']);
  Result := nil;
  SetLength(Result, Length(Parts));
  Count := 0;
  for Index := 0 to High(Parts) do
    if Trim(Parts[Index]) <> '' then
    begin
      Result[Count] := Trim(Parts[Index]);
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

function ContainerOf(const Essence: string; out AudioOnly: Boolean): TMediaContainerKind;
begin
  AudioOnly := Copy(Essence, 1, 6) = 'audio/';
  if (Essence = 'video/webm') or (Essence = 'audio/webm') or (Essence = 'video/x-matroska') or
     (Essence = 'audio/x-matroska') then
    Result := ContainerWebm
  else if (Essence = 'video/mp4') or (Essence = 'audio/mp4') or (Essence = 'audio/x-m4a') or
     (Essence = 'video/quicktime') then
    Result := ContainerMp4
  else if (Essence = 'audio/ogg') or (Essence = 'video/ogg') or (Essence = 'application/ogg') or
     (Essence = 'audio/opus') then
    Result := ContainerOgg
  else if (Essence = 'audio/mpeg') or (Essence = 'audio/mp3') or (Essence = 'audio/mpeg3') or
     (Essence = 'audio/x-mpeg') or (Essence = 'audio/x-mp3') then
    Result := ContainerMp3
  else if (Essence = 'audio/flac') or (Essence = 'audio/x-flac') then
    Result := ContainerFlac
  else if (Essence = 'audio/wav') or (Essence = 'audio/wave') or (Essence = 'audio/x-wav') or
     (Essence = 'audio/vnd.wave') or (Essence = 'audio/x-pn-wav') then
    Result := ContainerWav
  else
    Result := ContainerUnknown;
end;

function ParseMediaType(const Text: string): TParsedMediaType;
var
  Parts: TStringArray;
  Index, Equals: Integer;
  Name, Value: string;
begin
  Result := Default(TParsedMediaType);
  Parts := Text.Split([';']);
  if Length(Parts) = 0 then
    Exit;
  Result.Essence := LowerCase(Trim(Parts[0]));
  Result.Container := ContainerOf(Result.Essence, Result.IsAudioOnly);
  for Index := 1 to High(Parts) do
  begin
    Equals := Pos('=', Parts[Index]);
    if Equals = 0 then
      Continue;
    Name := LowerCase(Trim(Copy(Parts[Index], 1, Equals - 1)));
    Value := Unquote(Copy(Parts[Index], Equals + 1, MaxInt));
    if Name = 'codecs' then
    begin
      Result.HasCodecs := True;
      Result.Codecs := SplitCodecs(Value);
    end
    else if Name = 'width' then
      Result.Width := StrToIntDef(Value, 0)
    else if Name = 'height' then
      Result.Height := StrToIntDef(Value, 0)
    else if Name = 'framerate' then
      Result.FrameRate := StrToFloatDef(Value, 0, DefaultFormatSettings)
    else if Name = 'eotf' then
      Result.Eotf := LowerCase(Value);
  end;
end;

{ The dot-separated fields of an RFC 6381 codec string. }
function CodecField(const Codec: string; Index: Integer): string;
var
  Parts: TStringArray;
begin
  Parts := Codec.Split(['.']);
  if Index < Length(Parts) then
    Result := Parts[Index]
  else
    Result := '';
end;

function CodecSupported(const Codec: string; Container: TMediaContainerKind): Boolean;
var
  Name, Profile: string;
begin
  Name := LowerCase(Trim(Codec));
  Result := False;
  case Container of
    ContainerWebm:
      Result := (Name = 'vp8') or (Name = 'vp8.0') or (Name = 'vp9') or (Name = 'vp9.0') or (Name = 'vp9.1') or
        (Name = 'vp9.2') or (Name = 'vp9.3') or (Copy(Name, 1, 5) = 'vp09.') or (Copy(Name, 1, 5) = 'av01.') or
        (Name = 'av1') or (Name = 'opus') or (Name = 'vorbis') or (Name = 'flac') or (Name = 'mp3') or
        (Name = 'pcm');
    ContainerMp4:
      Result := (Copy(Name, 1, 5) = 'vp09.') or (Name = 'vp9') or (Name = 'vp08') or (Name = 'vp8') or
        (Copy(Name, 1, 5) = 'av01.') or (Name = 'opus') or (Name = 'flac') or (Name = 'mp3') or
        (Name = 'mp4a.6b') or (Name = 'mp4a.69') or (Name = 'mp4a.40.34') or (Name = 'ipcm') or (Name = 'fpcm');
    ContainerOgg:
      Result := (Name = 'opus') or (Name = 'vorbis') or (Name = 'flac');
    ContainerMp3:
      Result := (Name = 'mp3') or (Name = 'mp4a.6b') or (Name = 'mp4a.69') or (Name = 'mp4a.40.34');
    ContainerFlac:
      Result := Name = 'flac';
    ContainerWav:
      { WAVE format tags: 1 PCM, 3 float, 85 MP3. }
      Result := (Name = '1') or (Name = '3') or (Name = '85');
  end;
  if not Result then
    Exit;
  { Profiles: VP9 0-3 and AV1 0-2 are all decoded. }
  if Copy(Name, 1, 5) = 'vp09.' then
  begin
    Profile := CodecField(Name, 1);
    Result := (Profile = '') or (StrToIntDef(Profile, -1) in [0..3]);
  end
  else if Copy(Name, 1, 5) = 'av01.' then
  begin
    Profile := CodecField(Name, 1);
    Result := (Profile = '') or (StrToIntDef(Profile, -1) in [0..2]);
  end;
end;

function AllCodecsSupported(const Parsed: TParsedMediaType): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Parsed.Codecs) do
    if not CodecSupported(Parsed.Codecs[Index], Parsed.Container) then
      Exit(False);
  Result := True;
end;

function MediaCanPlayType(const Text: string): TMediaSupport;
var
  Parsed: TParsedMediaType;
begin
  Parsed := ParseMediaType(Text);
  if Parsed.Container = ContainerUnknown then
    Exit(MediaSupportNone);
  if not Parsed.HasCodecs or (Length(Parsed.Codecs) = 0) then
  begin
    { Ogg video is Theora, which is not decoded. }
    if Parsed.Essence = 'video/ogg' then
      Exit(MediaSupportNone);
    Exit(MediaSupportMaybe);
  end;
  if AllCodecsSupported(Parsed) then
    Result := MediaSupportProbably
  else
    Result := MediaSupportNone;
end;

function IsVideoCodec(const Codec: string): Boolean;
var
  Name: string;
begin
  Name := LowerCase(Trim(Codec));
  Result := (Copy(Name, 1, 3) = 'vp8') or (Copy(Name, 1, 3) = 'vp9') or (Copy(Name, 1, 4) = 'vp08') or
    (Copy(Name, 1, 4) = 'vp09') or (Copy(Name, 1, 4) = 'av01') or (Name = 'av1');
end;

function MediaSourceTypeSupported(const Text: string): Boolean;
var
  Parsed: TParsedMediaType;
  Index: Integer;
  Name: string;
begin
  Parsed := ParseMediaType(Text);
  if not (Parsed.Container in [ContainerWebm, ContainerMp4]) then
    Exit(False);
  { A codecs parameter that names nothing, and WebM without one (its
    codecs are what a SourceBuffer is made for), are not supported. }
  if Parsed.HasCodecs and (Length(Parsed.Codecs) = 0) then
    Exit(False);
  if (Parsed.Container = ContainerWebm) and not Parsed.HasCodecs then
    Exit(False);
  for Index := 0 to High(Parsed.Codecs) do
  begin
    Name := LowerCase(Parsed.Codecs[Index]);
    { Video in an audio type; VP8 has no MP4 byte stream format. }
    if Parsed.IsAudioOnly and IsVideoCodec(Name) then
      Exit(False);
    if (Parsed.Container = ContainerMp4) and ((Copy(Name, 1, 3) = 'vp8') or (Copy(Name, 1, 4) = 'vp08')) then
      Exit(False);
  end;
  if Parsed.Essence = 'audio/x-m4a' then
    Exit(False);
  if (Parsed.Width > 2560) or (Parsed.Height > 1440) or (Parsed.FrameRate > 60) then
    Exit(False);
  if (Parsed.Eotf <> '') and (Parsed.Eotf <> 'bt709') then
    Exit(False);
  Result := AllCodecsSupported(Parsed);
end;

end.
