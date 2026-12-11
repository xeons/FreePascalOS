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
  The natives of Media Source Extensions (platform/79-media-source.js).
  A MediaSource attached to a media element is a media session whose
  player reads the source's track buffers; the script knows it by the
  session's id and its SourceBuffers by number:

    natives.mediaSourceTypeSupported(type)
    natives.mediaSourceOpen(element)          session id, -1 if it cannot
    natives.mediaSourceAddBuffer(id, type)    buffer number, -1: type not
                                              supported
    natives.mediaSourceRemoveBuffer(id, buffer)
    natives.mediaSourceAppend(id, buffer, bytes, position)
                                              0, 1 (no room: quota), or
                                              the parse error's message
    natives.mediaSourceRemove(id, buffer, start, end)
    natives.mediaSourceAbort(id, buffer)
    natives.mediaSourceSetOffset(id, buffer, seconds)
    natives.mediaSourceOffset(id, buffer)
    natives.mediaSourceSetWindow(id, buffer, start, end)
    natives.mediaSourceSetSequence(id, buffer, sequence)
    natives.mediaSourceBuffered(id, buffer)   [start, end, ...]; buffer -1:
                                              the source's
    natives.mediaSourceBufferInfo(id, buffer) [init, audio, video]
    natives.mediaSourceSetDuration(id, seconds)
    natives.mediaSourceDuration(id)
    natives.mediaSourceHighestStart(id)       the latest frame's time
    natives.mediaSourceEnd(id) / mediaSourceReopen(id)

  The session (and with it the source's data) goes with natives.
  mediaClose when the element loads something else.
}
unit Web.Script.NativeMediaSource;

{$mode objfpc}
{$H+}

interface

uses
  Js.Values,
  Js.Objects,
  Web.Bindings.Context;

procedure DefineMediaSourceNatives(Context: TBindingContext; Natives: TJsObject);

implementation

uses
  SysUtils,
  Math,
  Js.Functions,
  Js.Engine,
  Web.Dom,
  Web.Media.Backend,
  Web.Media.Elements;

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

function SessionArg(Context: TBindingContext; Args: PJsValueArray; Count: Integer): TMediaSession;
var
  Id: Double;
begin
  Result := nil;
  Id := ArgNumber(Context, Args, Count, 0);
  if IsNan(Id) then
    Exit;
  Result := FindMediaSession(Trunc(Id));
  if (Result <> nil) and ((Result.Context <> Context) or (Result.SourceHandle = nil)) then
    Result := nil;
end;

function BufferArg(Context: TBindingContext; Args: PJsValueArray; Count: Integer;
  out Session: TMediaSession): TMediaSourceBufferHandle;
var
  Number: Double;
begin
  Result := nil;
  Session := SessionArg(Context, Args, Count);
  if Session = nil then
    Exit;
  Number := ArgNumber(Context, Args, Count, 1);
  if IsNan(Number) or (Number < 0) or (Number > High(Session.SourceBuffers)) then
    Exit;
  Result := Session.SourceBuffers[Trunc(Number)];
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

function NativeTypeSupported(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
begin
  Context := ContextOfRealm(R);
  Result := JsBoolean((MediaBackend <> nil) and
    MediaBackend.IsSourceTypeSupported(ValueToText(Context.Engine.Realm, Arg(Args, ArgCount, 0))));
end;

function NativeOpen(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Wrapper: TBindingWrapper;
  Element: TElement;
  Session: TMediaSession;
  Handle: TMediaSourceHandle;
  Player: TWebMediaPlayer;
begin
  Context := ContextOfRealm(R);
  Result := JsInteger(-1);
  if MediaBackend = nil then
    Exit;
  Wrapper := Context.WrapperOf(Arg(Args, ArgCount, 0));
  if (Wrapper = nil) or not (TObject(Wrapper.NativeData) is TElement) then
    Exit;
  Element := TElement(Wrapper.NativeData);
  Session := CreateMediaSession(Context, Element);
  if Session = nil then
    Exit;
  try
    Handle := MediaBackend.CreateMediaSource;
    if Handle = nil then
    begin
      Session.Free;
      Exit;
    end;
    Session.SourceHandle := Handle;
    Player := MediaBackend.CreateSourcePlayer(Handle, nil);
    if Player = nil then
    begin
      Session.Free;
      Exit;
    end;
    Session.Attach(Player, nil);
  except
    on Error: Exception do
    begin
      Session.Free;
      Exit(Context.ThrowFromException(Error));
    end;
  end;
  Result := JsInteger(Session.Id);
end;

function NativeAddBuffer(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Context := ContextOfRealm(R);
  Result := JsInteger(-1);
  Session := SessionArg(Context, Args, ArgCount);
  if Session = nil then
    Exit;
  Buffer := Session.SourceHandle.AddSourceBuffer(ValueToText(Context.Engine.Realm, Arg(Args, ArgCount, 1)));
  if Buffer = nil then
    Exit;
  SetLength(Session.SourceBuffers, Length(Session.SourceBuffers) + 1);
  Session.SourceBuffers[High(Session.SourceBuffers)] := Buffer;
  Result := JsInteger(High(Session.SourceBuffers));
end;

function NativeRemoveBuffer(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Result := JsUndefined;
  Buffer := BufferArg(ContextOfRealm(R), Args, ArgCount, Session);
  if Buffer = nil then
    Exit;
  Session.SourceHandle.RemoveSourceBuffer(Buffer);
  Session.SourceBuffers[Trunc(ArgNumber(ContextOfRealm(R), Args, ArgCount, 1))] := nil;
end;

function NativeAppend(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
  Data: PByte;
  Count: SizeInt;
  Position: Double;
  Error: string;
begin
  Context := ContextOfRealm(R);
  Result := JsInteger(0);
  Buffer := BufferArg(Context, Args, ArgCount, Session);
  if (Buffer = nil) or not Context.Engine.BufferSourceData(Arg(Args, ArgCount, 2), Data, Count) then
    Exit(Context.TextValue('The SourceBuffer is gone.'));
  Position := ArgNumber(Context, Args, ArgCount, 3);
  if IsNan(Position) then
    Position := 0;
  if not Buffer.EvictCodedFrames(Position, Count) then
    Exit(JsInteger(1));
  if not Buffer.Append(Data, Count, Error) then
    Result := Context.TextValue(Error);
end;

function NativeRemove(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Context := ContextOfRealm(R);
  Result := JsUndefined;
  Buffer := BufferArg(Context, Args, ArgCount, Session);
  if Buffer <> nil then
    Buffer.Remove(ArgNumber(Context, Args, ArgCount, 2), ArgNumber(Context, Args, ArgCount, 3));
end;

function NativeAbort(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Result := JsUndefined;
  Buffer := BufferArg(ContextOfRealm(R), Args, ArgCount, Session);
  if Buffer <> nil then
    Buffer.ResetParser;
end;

function NativeSetOffset(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Context := ContextOfRealm(R);
  Result := JsUndefined;
  Buffer := BufferArg(Context, Args, ArgCount, Session);
  if Buffer <> nil then
    Buffer.SetTimestampOffset(ArgNumber(Context, Args, ArgCount, 2));
end;

function NativeOffset(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Result := JsNumber(0);
  Buffer := BufferArg(ContextOfRealm(R), Args, ArgCount, Session);
  if Buffer <> nil then
    Result := JsNumber(Buffer.TimestampOffset);
end;

function NativeSetWindow(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Context := ContextOfRealm(R);
  Result := JsUndefined;
  Buffer := BufferArg(Context, Args, ArgCount, Session);
  if Buffer <> nil then
    Buffer.SetAppendWindow(ArgNumber(Context, Args, ArgCount, 2), ArgNumber(Context, Args, ArgCount, 3));
end;

function NativeSetSequence(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Result := JsUndefined;
  Buffer := BufferArg(ContextOfRealm(R), Args, ArgCount, Session);
  if Buffer <> nil then
    Buffer.SetSequenceMode(Arg(Args, ArgCount, 2) = JsTrue);
end;

function NativeBuffered(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Context := ContextOfRealm(R);
  Result := Context.NewArray([]);
  if ArgNumber(Context, Args, ArgCount, 1) < 0 then
  begin
    Session := SessionArg(Context, Args, ArgCount);
    if Session <> nil then
      Result := RangesValue(Context, Session.SourceHandle.Buffered);
    Exit;
  end;
  Buffer := BufferArg(Context, Args, ArgCount, Session);
  if Buffer <> nil then
    Result := RangesValue(Context, Buffer.Buffered);
end;

function NativeBufferInfo(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
  Buffer: TMediaSourceBufferHandle;
begin
  Context := ContextOfRealm(R);
  Buffer := BufferArg(Context, Args, ArgCount, Session);
  if Buffer = nil then
    Exit(Context.NewArray([JsFalse, JsFalse, JsFalse]));
  Result := Context.NewArray([JsBoolean(Buffer.HasInitSegment), JsBoolean(Buffer.HasAudio),
    JsBoolean(Buffer.HasVideo)]);
end;

function NativeSetDuration(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Context: TBindingContext;
  Session: TMediaSession;
begin
  Context := ContextOfRealm(R);
  Result := JsUndefined;
  Session := SessionArg(Context, Args, ArgCount);
  if Session <> nil then
    Session.SourceHandle.SetDuration(ArgNumber(Context, Args, ArgCount, 1));
end;

function NativeDuration(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
begin
  Result := JsNumber(NaN);
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if Session <> nil then
    Result := JsNumber(Session.SourceHandle.Duration);
end;

function NativeHighestStart(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
  Index: Integer;
  Highest: Double;
begin
  Highest := 0;
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if Session <> nil then
    for Index := 0 to High(Session.SourceBuffers) do
      if Session.SourceBuffers[Index] <> nil then
        Highest := Max(Highest, Session.SourceBuffers[Index].HighestPresentationStart);
  Result := JsNumber(Highest);
end;

function NativeEnd(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
begin
  Result := JsUndefined;
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if Session <> nil then
    Session.SourceHandle.EndOfStream;
end;

function NativeReopen(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Session: TMediaSession;
begin
  Result := JsUndefined;
  Session := SessionArg(ContextOfRealm(R), Args, ArgCount);
  if Session <> nil then
    Session.SourceHandle.Reopen;
end;

procedure DefineMediaSourceNatives(Context: TBindingContext; Natives: TJsObject);
var
  Engine: TJsEngine;
begin
  Engine := Context.Engine;
  Engine.DefineFunction(Natives, 'mediaSourceTypeSupported', @NativeTypeSupported, 1);
  Engine.DefineFunction(Natives, 'mediaSourceOpen', @NativeOpen, 1);
  Engine.DefineFunction(Natives, 'mediaSourceAddBuffer', @NativeAddBuffer, 2);
  Engine.DefineFunction(Natives, 'mediaSourceRemoveBuffer', @NativeRemoveBuffer, 2);
  Engine.DefineFunction(Natives, 'mediaSourceAppend', @NativeAppend, 4);
  Engine.DefineFunction(Natives, 'mediaSourceRemove', @NativeRemove, 4);
  Engine.DefineFunction(Natives, 'mediaSourceAbort', @NativeAbort, 2);
  Engine.DefineFunction(Natives, 'mediaSourceSetOffset', @NativeSetOffset, 3);
  Engine.DefineFunction(Natives, 'mediaSourceOffset', @NativeOffset, 2);
  Engine.DefineFunction(Natives, 'mediaSourceSetWindow', @NativeSetWindow, 4);
  Engine.DefineFunction(Natives, 'mediaSourceSetSequence', @NativeSetSequence, 3);
  Engine.DefineFunction(Natives, 'mediaSourceBuffered', @NativeBuffered, 2);
  Engine.DefineFunction(Natives, 'mediaSourceBufferInfo', @NativeBufferInfo, 2);
  Engine.DefineFunction(Natives, 'mediaSourceSetDuration', @NativeSetDuration, 2);
  Engine.DefineFunction(Natives, 'mediaSourceDuration', @NativeDuration, 1);
  Engine.DefineFunction(Natives, 'mediaSourceHighestStart', @NativeHighestStart, 1);
  Engine.DefineFunction(Natives, 'mediaSourceEnd', @NativeEnd, 1);
  Engine.DefineFunction(Natives, 'mediaSourceReopen', @NativeReopen, 1);
end;

end.
