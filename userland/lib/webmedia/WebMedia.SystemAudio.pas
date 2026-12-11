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
  The players' audio streams on the system's default output (libaudio's
  Audio.Device): each open of the device is a stream the kernel mixes.

  A sandboxed content process may open no device once it runs pages, so
  it opens a few streams before (PrepareMediaAudio): a stream holding
  nothing costs the mixer nothing, and the handles it holds keep working
  under the restrictions. Players take a stream from that pool and give
  it back (emptied, unpaused, at full volume) when they go; outside a
  sandbox more are opened as needed.
}
unit WebMedia.SystemAudio;

{$mode objfpc}
{$H+}

interface

{ Opens Count streams now (before the process restricts itself). }
procedure PrepareMediaAudio(Count: Integer);

implementation

uses
  Classes,
  SysUtils,
  Audio.Device,
  Audio.Formats,
  WebMedia.AudioDevices;

type
  TSystemAudioStream = class(TMediaAudioStream)
  public
    Handle: Int64;
    function SetFormat(Rate, Channels: LongInt): Boolean; override;
    function Write(Data: Pointer; ByteCount: PtrUInt): Boolean; override;
    function QueuedBytes: Int64; override;
    function LatencyMicroseconds: Int64; override;
    procedure Pause(Paused: Boolean); override;
    procedure Discard; override;
    procedure SetVolume(Percent: LongInt); override;
  end;

  TSystemAudioProvider = class(TMediaAudioProvider)
  private
    FLock: TRTLCriticalSection;
    FIdle: TList;
    FOpenFailed: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Prepare(Count: Integer);
    function Acquire: TMediaAudioStream; override;
    procedure Release(Stream: TMediaAudioStream); override;
  end;

function TSystemAudioStream.SetFormat(Rate, Channels: LongInt): Boolean;
var
  Format: TAudioFormat;
begin
  Format.Rate := Rate;
  Format.Channels := Channels;
  Format.Kind := SampleFloat32;
  Result := SetAudioFormat(Handle, Format) = 0;
end;

function TSystemAudioStream.Write(Data: Pointer; ByteCount: PtrUInt): Boolean;
begin
  Result := WriteAudio(Handle, Data, ByteCount) = 0;
end;

function TSystemAudioStream.QueuedBytes: Int64;
begin
  Result := QueuedAudioBytes(Handle);
  if Result < 0 then
    Result := 0;
end;

function TSystemAudioStream.LatencyMicroseconds: Int64;
begin
  Result := AudioLatencyMicroseconds(Handle);
  if Result < 0 then
    Result := 0;
end;

procedure TSystemAudioStream.Pause(Paused: Boolean);
begin
  PauseAudio(Handle, Paused);
end;

procedure TSystemAudioStream.Discard;
begin
  DiscardAudio(Handle);
end;

procedure TSystemAudioStream.SetVolume(Percent: LongInt);
begin
  SetAudioVolume(Handle, Percent);
end;

constructor TSystemAudioProvider.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
  FIdle := TList.Create;
end;

destructor TSystemAudioProvider.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FIdle.Count - 1 do
  begin
    CloseAudioOutput(TSystemAudioStream(FIdle[Index]).Handle);
    TSystemAudioStream(FIdle[Index]).Free;
  end;
  FIdle.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

function OpenStream: TSystemAudioStream;
var
  Handle: Int64;
begin
  Result := nil;
  Handle := OpenAudioOutput('');
  if Handle < 0 then
    Exit;
  Result := TSystemAudioStream.Create;
  Result.Handle := Handle;
end;

procedure TSystemAudioProvider.Prepare(Count: Integer);
var
  Stream: TSystemAudioStream;
begin
  EnterCriticalSection(FLock);
  try
    while FIdle.Count < Count do
    begin
      Stream := OpenStream;
      if Stream = nil then
        Break;
      FIdle.Add(Stream);
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TSystemAudioProvider.Acquire: TMediaAudioStream;
begin
  Result := nil;
  EnterCriticalSection(FLock);
  try
    if FIdle.Count > 0 then
    begin
      Result := TSystemAudioStream(FIdle[FIdle.Count - 1]);
      FIdle.Delete(FIdle.Count - 1);
      Exit;
    end;
    if FOpenFailed then
      Exit;
    Result := OpenStream;
    { Refused (no sound device, or a sandbox): not asked again. }
    if Result = nil then
      FOpenFailed := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TSystemAudioProvider.Release(Stream: TMediaAudioStream);
begin
  if not (Stream is TSystemAudioStream) then
    Exit;
  Stream.Discard;
  Stream.Pause(False);
  Stream.SetVolume(100);
  EnterCriticalSection(FLock);
  FIdle.Add(Stream);
  LeaveCriticalSection(FLock);
end;

var
  Provider: TSystemAudioProvider;

procedure PrepareMediaAudio(Count: Integer);
begin
  Provider.Prepare(Count);
end;

initialization
  Provider := TSystemAudioProvider.Create;
  MediaAudioProvider := Provider;
finalization
  MediaAudioProvider := nil;
  FreeAndNil(Provider);
end.
