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
  The natives of the media element script (platform/79-media-elements.js):

    natives.mediaAvailable()             a media backend is registered
    natives.mediaCanPlayType(type)       '', 'maybe' or 'probably'
    natives.mediaOpen(element, url)      a session fetching url (its id),
                                         -1 when it cannot start
    natives.mediaOpenBytes(element, u8)  a session over bytes (a Blob)
    natives.mediaClose(id)
    natives.mediaPlay(id) / mediaPause(id)
    natives.mediaSeek(id, seconds, fast)
    natives.mediaSetVolume(id, volume, muted)
    natives.mediaSetRate(id, rate)
    natives.mediaSetVisible(id, visible)
    natives.mediaShowPoster(id, show)
    natives.mediaState(id)               the player's snapshot as an object
    natives.mediaControls(id, state)     what the native controls show
    natives.mediaControlsHit(element, x, y, width, height)
                                         [part, fraction, track] under a point

  and onMediaChanged(id) when a session's snapshot changed
  (Web.Media.Elements), onMediaMutation(element, kind) for the DOM
  changes the algorithms follow (Web.Media.Mutations).
}
unit Web.Script.NativeMedia;

{$mode objfpc}
{$H+}

interface

uses
  Js.Values,
  Js.Objects,
  Web.Bindings.Context;

procedure DefineMediaNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Classes,
  Math,
  Js.Functions,
  Js.Engine,
  Web.Atoms,
  Web.Dom,
  Web.Fetch.Requests,
  Web.Loading.Contexts,
  Web.Media.Backend,
  Web.Media.Resources,
  Web.Media.Controls,
  Web.Media.Elements,
  Web.Media.Mutations,
  Web.Script.NativeMediaSource;

function Arg(Args: PJsValueArray; Count, Index: Integer): TJsValue; inline;
begin
  if Index < Count then
    Result := Args^[Index]
  else
    Result := JsUndefined;
end;

function ArgNumber(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): Double;
begin
  Result := Context.Engine.ToNumber(Arg(Args, Count, Index));
end;

function ArgText(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): string;
begin
  Result := ValueToText(Context.Engine.Realm, Arg(Args, Count, Index));
end;

function SessionArg(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TMediaSession;
var
  Id: Double;
begin
  Result := nil;
  Id := ArgNumber(Context, Args, Count, 0);
  if IsNan(Id) then
    Exit;
  Result := FindMediaSession(Trunc(Id));
  if (Result <> nil) and (Result.Context <> Context) then
    Result := nil;
end;

function ElementArg(Context: TBindingContext; Args: PJsValueArray; Count, Index: Integer): TElement;
var
  Wrapper: TBindingWrapper;
  Native: TObject;
begin
  Result := nil;
  Wrapper := Context.WrapperOf(Arg(Args, Count, Index));
  if Wrapper = nil then
    Exit;
  Native := TObject(Wrapper.NativeData);
  if Native is TElement then
    Result := TElement(Native);
end;

function LoaderOf(Context: TBindingContext): TLoadingContext;
var
  Found: TObject;
begin
  Result := nil;
  if Context.Environment = nil then
    Exit;
  Found := Context.Environment.LoadingContextOf(Context);
  if Found is TLoadingContext then
    Result := TLoadingContext(Found);
end;

function NativeMediaAvailable(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsBoolean(MediaBackend <> nil);
end;

function NativeMediaCanPlayType(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
const
  Answers: array[TMediaSupport] of string = ('', 'maybe', 'probably');
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  if MediaBackend = nil then
    Exit(Context.TextValue(''));
  Result := Context.TextValue(Answers[MediaBackend.CanPlayType(ArgText(Context, Args, ArgCount, 0))]);
end;

function StartSession(Context: TBindingContext; Element: TElement; Input: TMediaInputStream): TJsValue;
var
  Session: TMediaSession;
  Player: TWebMediaPlayer;
begin
  Result := JsInteger(-1);
  Session := CreateMediaSession(Context, Element);
  if Session = nil then
  begin
    Input.Free;
    Exit;
  end;
  try
    Player := MediaBackend.CreatePlayer(Input, nil);
  except
    Session.Free;
    raise;
  end;
  Session.Attach(Player, Input);
  Result := JsInteger(Session.Id);
end;

function NativeMediaOpen(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Element: TElement;
  Loader: TLoadingContext;
  Stream: TMediaResourceStream;
  Destination: TFetchDestination;
begin
  Context := ContextOfRealm(R);
  Result := JsInteger(-1);
  try
    Element := ElementArg(Context, Args, ArgCount, 0);
    Loader := LoaderOf(Context);
    if (MediaBackend = nil) or (Element = nil) or (Loader = nil) then
      Exit;
    if Element.IsHtmlElement(Atomize('audio')) then
      Destination := DestinationAudio
    else
      Destination := DestinationVideo;
    Stream := TMediaResourceStream.Create(Loader, ArgText(Context, Args, ArgCount, 1), Element, Destination);
    if not Stream.Start then
    begin
      Stream.Free;
      Exit;
    end;
    Result := StartSession(Context, Element, Stream);
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

function NativeMediaOpenBytes(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Element: TElement;
  Data: PByte;
  Length_: SizeInt;
  Bytes: TBytes;
begin
  Context := ContextOfRealm(R);
  Result := JsInteger(-1);
  try
    Element := ElementArg(Context, Args, ArgCount, 0);
    if (MediaBackend = nil) or (Element = nil) or
       not Context.Engine.BufferSourceData(Arg(Args, ArgCount, 1), Data, Length_) then
      Exit;
    Bytes := nil;
    SetLength(Bytes, Length_);
    if Length_ > 0 then
      Move(Data^, Bytes[0], Length_);
    Result := StartSession(Context, Element, TMediaBytesStream.Create(Bytes));
  except
    on Error: Exception do
      Result := Context.ThrowFromException(Error);
  end;
end;

function NativeMediaClose(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
begin
  Result := JsUndefined;
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if Session <> nil then
    FreeMediaSession(Session);
end;

function NativeMediaPlay(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
begin
  Result := JsUndefined;
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if (Session = nil) or (Session.Player = nil) then
    Exit;
  Session.SetPlaying(True);
  Session.Player.Play;
end;

function NativeMediaPause(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
begin
  Result := JsUndefined;
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if (Session = nil) or (Session.Player = nil) then
    Exit;
  Session.Player.Pause;
  Session.SetPlaying(False);
end;

function NativeMediaSeek(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Seconds: Double;
begin
  Result := JsUndefined;
  Context := ContextOfRealm(R);
  Session := SessionArg(Context, Args, ArgCount);
  if (Session = nil) or (Session.Player = nil) then
    Exit;
  Seconds := ArgNumber(Context, Args, ArgCount, 1);
  if IsNan(Seconds) or IsInfinite(Seconds) then
    Exit;
  Session.Player.Seek(Max(0, Seconds), Arg(Args, ArgCount, 2) = JsTrue);
end;

function NativeMediaSetVolume(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Volume: Double;
begin
  Result := JsUndefined;
  Context := ContextOfRealm(R);
  Session := SessionArg(Context, Args, ArgCount);
  if (Session = nil) or (Session.Player = nil) then
    Exit;
  Volume := ArgNumber(Context, Args, ArgCount, 1);
  if IsNan(Volume) then
    Volume := 1;
  Session.Player.SetVolume(EnsureRange(Volume, 0, 1), Arg(Args, ArgCount, 2) = JsTrue);
end;

function NativeMediaSetRate(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Rate: Double;
begin
  Result := JsUndefined;
  Context := ContextOfRealm(R);
  Session := SessionArg(Context, Args, ArgCount);
  if (Session = nil) or (Session.Player = nil) then
    Exit;
  Rate := ArgNumber(Context, Args, ArgCount, 1);
  if IsNan(Rate) or IsInfinite(Rate) then
    Exit;
  Session.Player.SetRate(Rate);
end;

function NativeMediaSetVisible(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
begin
  Result := JsUndefined;
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if (Session <> nil) and (Session.Player <> nil) then
    Session.Player.SetVisible(Arg(Args, ArgCount, 1) = JsTrue);
end;

function NativeMediaShowPoster(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
begin
  Result := JsUndefined;
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if Session <> nil then
    Session.ShowPoster := Arg(Args, ArgCount, 1) = JsTrue;
end;

function RangesValue(Context: TBindingContext; const Ranges: TMediaTimeRanges): TJsValue;
var
  Values: array of TJsValue;
  Index: Integer;
begin
  Values := nil;
  SetLength(Values, Length(Ranges) * 2);
  for Index := 0 to High(Ranges) do
  begin
    Values[Index * 2] := JsNumber(Ranges[Index].StartTime);
    Values[Index * 2 + 1] := JsNumber(Ranges[Index].EndTime);
  end;
  Result := Context.NewArray(Values);
end;

function NativeMediaState(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Snapshot: TMediaPlayerSnapshot;
  Engine: TJsEngine;
begin
  Context := ContextOfRealm(R);
  Result := JsNull;
  Session := SessionArg(Context, Args, ArgCount);
  if (Session = nil) or (Session.Player = nil) then
    Exit;
  Snapshot := Session.Player.Snapshot;
  Engine := Context.Engine;
  Result := JsObjectValue(Engine.NewObject);
  Engine.SetProperty(Result, 'readyState', JsInteger(Ord(Snapshot.Readiness)));
  Engine.SetProperty(Result, 'duration', JsNumber(Snapshot.Duration));
  Engine.SetProperty(Result, 'position', JsNumber(Snapshot.Position));
  Engine.SetProperty(Result, 'videoWidth', JsInteger(Snapshot.VideoWidth));
  Engine.SetProperty(Result, 'videoHeight', JsInteger(Snapshot.VideoHeight));
  Engine.SetProperty(Result, 'hasAudio', JsBoolean(Snapshot.HasAudio));
  Engine.SetProperty(Result, 'hasVideo', JsBoolean(Snapshot.HasVideo));
  Engine.SetProperty(Result, 'seeking', JsBoolean(Snapshot.Seeking));
  Engine.SetProperty(Result, 'seeksDone', JsInteger(Snapshot.SeeksDone));
  Engine.SetProperty(Result, 'ended', JsBoolean(Snapshot.Ended));
  Engine.SetProperty(Result, 'complete', JsBoolean(Snapshot.Complete));
  Engine.SetProperty(Result, 'stalled', JsBoolean(Snapshot.Stalled));
  Engine.SetProperty(Result, 'error', JsInteger(Ord(Snapshot.Error)));
  Engine.SetProperty(Result, 'errorMessage', Context.TextValue(Snapshot.ErrorMessage));
  Engine.SetProperty(Result, 'frameVersion', JsNumber(Snapshot.FrameVersion));
  Engine.SetProperty(Result, 'buffered', RangesValue(Context, Snapshot.Buffered));
  Engine.SetProperty(Result, 'seekable', RangesValue(Context, Snapshot.Seekable));
  Engine.SetProperty(Result, 'presented', JsNumber(Snapshot.FramesPresented));
  Engine.SetProperty(Result, 'dropped', JsNumber(Snapshot.FramesDropped));
end;

function NumberProperty(Context: TBindingContext; Target: TJsValue; const Name: string): Double;
begin
  Result := Context.Engine.ToNumber(Context.Engine.GetProperty(Target, Name));
end;

function FlagProperty(Context: TBindingContext; Target: TJsValue; const Name: string): Boolean;
begin
  Result := Context.Engine.GetProperty(Target, Name) = JsTrue;
end;

function NativeMediaControls(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  State: TJsValue;
  Controls: TMediaControlsState;
begin
  Result := JsUndefined;
  Context := ContextOfRealm(R);
  Session := SessionArg(Context, Args, ArgCount);
  State := Arg(Args, ArgCount, 1);
  if (Session = nil) or not JsIsObject(State) then
    Exit;
  Controls := Default(TMediaControlsState);
  Controls.Shown := FlagProperty(Context, State, 'shown');
  Controls.Playing := FlagProperty(Context, State, 'playing');
  Controls.Position := NumberProperty(Context, State, 'position');
  Controls.Duration := NumberProperty(Context, State, 'duration');
  Controls.BufferedEnd := NumberProperty(Context, State, 'bufferedEnd');
  Controls.Volume := NumberProperty(Context, State, 'volume');
  Controls.Muted := FlagProperty(Context, State, 'muted');
  Controls.HasAudio := FlagProperty(Context, State, 'hasAudio');
  Controls.Fullscreen := FlagProperty(Context, State, 'fullscreen');
  Controls.HoverPart := EnsureRange(Trunc(NumberProperty(Context, State, 'hover')), 0, Ord(High(TMediaControlPart)));
  Controls.BarVisible := FlagProperty(Context, State, 'barVisible');
  Controls.DragPart := Trunc(NumberProperty(Context, State, 'drag'));
  Controls.Focused := FlagProperty(Context, State, 'focused');
  if IsNan(Controls.BufferedEnd) then
    Controls.BufferedEnd := 0;
  if CompareByte(Controls, Session.Controls, SizeOf(Controls)) = 0 then
    Exit;
  Session.Controls := Controls;
  Session.ControlsChanged;
end;

{ mediaControlsHit(element, x, y, width, height): [part, fraction,
  trackLeft, trackWidth], the part of the element's controls at (x, y)
  of its content box (Web.Media.Controls' geometry, as the painter draws
  it), with the track of a seek or volume bar. }
function NativeMediaControlsHit(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Element: TElement;
  Geometry: TMediaControlsGeometry;
  Part: TMediaControlPart;
  Fraction: Double;
  Rectangle: TMediaControlRectangle;
begin
  Context := ContextOfRealm(R);
  Result := JsNull;
  Element := ElementArg(Context, Args, ArgCount, 0);
  if Element = nil then
    Exit;
  Geometry := MediaControlsGeometry(ArgNumber(Context, Args, ArgCount, 3), ArgNumber(Context, Args, ArgCount, 4),
    Element.IsHtmlElement(Atomize('video')), MediaControlsStateOf(Element));
  Part := MediaControlPartAt(Geometry, ArgNumber(Context, Args, ArgCount, 1), ArgNumber(Context, Args, ArgCount, 2),
    Fraction);
  Rectangle := Geometry.Parts[Part];
  Result := Context.NewArray([JsInteger(Ord(Part)), JsNumber(Fraction),
    JsNumber(Rectangle.Left + MediaTrackInset), JsNumber(Rectangle.Width - 2 * MediaTrackInset)]);
end;

procedure DefineMediaNatives(Context: TBindingContext; Natives: TJsObject);
var
  Engine: TJsEngine;
begin
  Engine := Context.Engine;
  Engine.DefineFunction(Natives, 'mediaAvailable', @NativeMediaAvailable, 0);
  Engine.DefineFunction(Natives, 'mediaCanPlayType', @NativeMediaCanPlayType, 1);
  Engine.DefineFunction(Natives, 'mediaOpen', @NativeMediaOpen, 2);
  Engine.DefineFunction(Natives, 'mediaOpenBytes', @NativeMediaOpenBytes, 2);
  Engine.DefineFunction(Natives, 'mediaClose', @NativeMediaClose, 1);
  Engine.DefineFunction(Natives, 'mediaPlay', @NativeMediaPlay, 1);
  Engine.DefineFunction(Natives, 'mediaPause', @NativeMediaPause, 1);
  Engine.DefineFunction(Natives, 'mediaSeek', @NativeMediaSeek, 3);
  Engine.DefineFunction(Natives, 'mediaSetVolume', @NativeMediaSetVolume, 3);
  Engine.DefineFunction(Natives, 'mediaSetRate', @NativeMediaSetRate, 2);
  Engine.DefineFunction(Natives, 'mediaSetVisible', @NativeMediaSetVisible, 2);
  Engine.DefineFunction(Natives, 'mediaShowPoster', @NativeMediaShowPoster, 2);
  Engine.DefineFunction(Natives, 'mediaState', @NativeMediaState, 1);
  Engine.DefineFunction(Natives, 'mediaControls', @NativeMediaControls, 2);
  Engine.DefineFunction(Natives, 'mediaControlsHit', @NativeMediaControlsHit, 5);
  DefineMediaSourceNatives(Context, Natives);
  if (MediaBackend <> nil) and (Context.Document <> nil) then
    WatchMediaMutations(Context);
end;

end.
