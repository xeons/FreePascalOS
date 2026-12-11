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
  The web view's drag and drop events (HTML Standard 6.11): a drag
  coming into the page from another program, another view or the
  browser's own bars (TDropSession: dragenter and dragleave as the
  element under the pointer changes, dragover while it moves, drop when
  the button is let go), and one the page starts from a link, an image,
  a selection or a draggable element (TDragSourceSession: dragstart,
  drag, dragend). Each event carries a DataTransfer with text/plain and
  text/uri-list (and a drop's files): writable during dragstart,
  readable during drop, its types alone during the others. What a drop
  does when the page does not cancel it (text into a field, a link
  followed, files to a file input) is the view's.
}
unit WebView.DragEvents;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom,
  Web.Dom.FormControls;

type
  { What is dragged. }
  TDragPayload = record
    Text: string;
    { An address ('' for none): text/uri-list. }
    Url: string;
    Files: TSelectedFiles;
  end;

  TDropSession = class
  private
    FTarget: TElement;
    FDropEffect: string;
    procedure SetTarget(Value: TElement);
  public
    destructor Destroy; override;
    { The pointer moved over Target (CSS px in the viewport): dragenter
      at the new element and dragleave at the one it left, then
      dragover; True when the page cancelled dragover. }
    function Over(Target: TElement; constref Payload: TDragPayload; X, Y: Double): Boolean;
    { The drag left the view (or was given up). }
    procedure Leave;
    { The button was let go over Target: drop; True when the page
      cancelled it (the view then does nothing more). }
    function Drop(Target: TElement; constref Payload: TDragPayload; X, Y: Double): Boolean;
    { The element the drag is over, nil when none. }
    property Target: TElement read FTarget;
    { The dropEffect the page set at the last dragover. }
    property DropEffect: string read FDropEffect;
  end;

  TDragSourceSession = class
  private
    FSource: TElement;
    FPayload: TDragPayload;
  public
    destructor Destroy; override;
    { dragstart at Element with Payload in its DataTransfer; False when the
      page cancelled it or left nothing to drag. Outgoing is what the
      page left there. }
    function Start(Element: TElement; constref Payload: TDragPayload; X, Y: Double;
      out Outgoing: TDragPayload): Boolean;
    { drag at the source while the drag goes on. }
    procedure Moved(X, Y: Double);
    { The drag is over: dragend with what the drop did ('none', 'copy',
      'move', 'link'). }
    procedure Finish(const DropEffect: string);
    function Active: Boolean;
    property Source: TElement read FSource;
  end;

{ A dragged link or image: its address and the text that goes with it
  (the address when there is none). }
function LinkDragPayload(const Url, Text: string): TDragPayload;
{ Whether Text, dragged in as text, is an address to follow (one line,
  http, https, file or ftp). }
function LooksLikeUrl(const Text: string): Boolean;

implementation

uses
  SysUtils,
  Web.Dom.Events,
  Web.Dom.UiEvents,
  Web.Dom.DataTransfer;

function LinkDragPayload(const Url, Text: string): TDragPayload;
begin
  Result := Default(TDragPayload);
  Result.Url := Url;
  Result.Text := Text;
  if Result.Text = '' then
    Result.Text := Url;
end;

function LooksLikeUrl(const Text: string): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(Trim(Text));
  Result := (Lower <> '') and (Pos(#10, Lower) = 0) and (Pos(' ', Lower) = 0) and
    ((Pos('http://', Lower) = 1) or (Pos('https://', Lower) = 1) or (Pos('file:', Lower) = 1) or
    (Pos('ftp://', Lower) = 1));
end;

function NewTransfer(constref Payload: TDragPayload; Mode: TDataTransferMode; WithFiles: Boolean): TDataTransfer;
begin
  Result := TDataTransfer.Create;
  if Payload.Text <> '' then
    Result.SetData('text/plain', Payload.Text);
  if Payload.Url <> '' then
    Result.SetData('text/uri-list', Payload.Url);
  if WithFiles then
    Result.Files := Payload.Files;
  Result.Mode := Mode;
end;

{ A trusted drag event at Target; True when no listener cancelled it.
  Data stays the caller's. }
function FireAt(Target: TElement; const EventType: string; Data: TDataTransfer; X, Y: Double;
  Related: TEventTarget): Boolean;
var
  Event: TDragEvent;
begin
  Result := True;
  if (Target = nil) or not Target.IsConnected then
    Exit;
  Event := TDragEvent.Create(EventType, True, (EventType <> 'dragleave') and (EventType <> 'dragend'));
  Target.Retain;
  try
    Event.IsTrusted := True;
    Event.Composed := True;
    Event.HasView := True;
    Event.ClientX := Round(X);
    Event.ClientY := Round(Y);
    Event.ScreenX := Round(X);
    Event.ScreenY := Round(Y);
    Event.RelatedTarget := Related;
    Event.DataTransfer := Data;
    Event.OwnsData := False;
    Result := Target.DispatchEvent(Event);
  finally
    { A kept event's DataTransfer is gone with the event (null). }
    Event.DataTransfer := nil;
    Target.Release;
    Event.Release;
  end;
end;

{ Fires with data of its own, which the page sees for the event alone. }
function FireOnce(Target: TElement; const EventType: string; constref Payload: TDragPayload;
  Mode: TDataTransferMode; WithFiles: Boolean; X, Y: Double; Related: TEventTarget;
  out DropEffect: string): Boolean;
var
  Data: TDataTransfer;
begin
  Data := NewTransfer(Payload, Mode, WithFiles);
  try
    Result := FireAt(Target, EventType, Data, X, Y, Related);
    DropEffect := Data.DropEffect;
  finally
    Data.Free;
  end;
end;

{ --- TDropSession ---------------------------------------------------------------- }

destructor TDropSession.Destroy;
begin
  SetTarget(nil);
  inherited Destroy;
end;

procedure TDropSession.SetTarget(Value: TElement);
begin
  if Value = FTarget then
    Exit;
  if Value <> nil then
    Value.Retain;
  if FTarget <> nil then
    FTarget.Release;
  FTarget := Value;
end;

function TDropSession.Over(Target: TElement; constref Payload: TDragPayload; X, Y: Double): Boolean;
var
  Old: TElement;
  Effect: string;
begin
  if Target <> FTarget then
  begin
    Old := FTarget;
    if Old <> nil then
      Old.Retain;
    try
      SetTarget(Target);
      FireOnce(Target, 'dragenter', Payload, DataTransferProtected, False, X, Y, Old, Effect);
      FireOnce(Old, 'dragleave', Payload, DataTransferProtected, False, X, Y, Target, Effect);
    finally
      if Old <> nil then
        Old.Release;
    end;
  end;
  FDropEffect := 'none';
  Result := not FireOnce(FTarget, 'dragover', Payload, DataTransferProtected, False, X, Y, nil, FDropEffect);
end;

procedure TDropSession.Leave;
var
  Old: TElement;
  Effect: string;
  Nothing: TDragPayload;
begin
  Old := FTarget;
  if Old = nil then
    Exit;
  Old.Retain;
  try
    SetTarget(nil);
    Nothing := Default(TDragPayload);
    FireOnce(Old, 'dragleave', Nothing, DataTransferProtected, False, 0, 0, nil, Effect);
  finally
    Old.Release;
  end;
end;

function TDropSession.Drop(Target: TElement; constref Payload: TDragPayload; X, Y: Double): Boolean;
var
  Effect: string;
begin
  if Target = nil then
    Exit(False);
  Target.Retain;
  try
    if Target <> FTarget then
      Over(Target, Payload, X, Y);
    SetTarget(nil);
    Result := not FireOnce(Target, 'drop', Payload, DataTransferReadOnly, True, X, Y, nil, Effect);
  finally
    Target.Release;
  end;
end;

{ --- TDragSourceSession ---------------------------------------------------------- }

destructor TDragSourceSession.Destroy;
begin
  if FSource <> nil then
    FSource.Release;
  inherited Destroy;
end;

function TDragSourceSession.Active: Boolean;
begin
  Result := FSource <> nil;
end;

function TDragSourceSession.Start(Element: TElement; constref Payload: TDragPayload; X, Y: Double;
  out Outgoing: TDragPayload): Boolean;
var
  Data: TDataTransfer;
begin
  Outgoing := Default(TDragPayload);
  Result := False;
  if (Element = nil) or (FSource <> nil) then
    Exit;
  Element.Retain;
  try
    Data := NewTransfer(Payload, DataTransferReadWrite, False);
    try
      Data.EffectAllowed := 'all';
      Result := FireAt(Element, 'dragstart', Data, X, Y, nil);
      Data.Mode := DataTransferReadWrite;
      Outgoing.Text := Data.GetData('text/plain');
      Outgoing.Url := Data.GetData('text/uri-list');
    finally
      Data.Free;
    end;
    if Result and (Outgoing.Text = '') and (Outgoing.Url = '') then
      Result := False;
    if Result then
    begin
      Element.Retain;
      FSource := Element;
      FPayload := Outgoing;
    end;
  finally
    Element.Release;
  end;
end;

procedure TDragSourceSession.Moved(X, Y: Double);
var
  Effect: string;
begin
  if FSource <> nil then
    FireOnce(FSource, 'drag', FPayload, DataTransferProtected, False, X, Y, nil, Effect);
end;

procedure TDragSourceSession.Finish(const DropEffect: string);
var
  Ended: TElement;
  Data: TDataTransfer;
begin
  Ended := FSource;
  if Ended = nil then
    Exit;
  FSource := nil;
  try
    Data := NewTransfer(FPayload, DataTransferProtected, False);
    try
      Data.DropEffect := DropEffect;
      FireAt(Ended, 'dragend', Data, 0, 0, nil);
    finally
      Data.Free;
    end;
  finally
    Ended.Release;
  end;
end;

end.
