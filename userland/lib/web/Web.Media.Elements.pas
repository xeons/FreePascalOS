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
  The page thread's side of media playback: each media element playing
  a resource has a TMediaSession (an id the platform script knows it
  by, its player, its context and element).

  - A player's notices (any thread) become a task of the context's
    event loop that calls the platform's onMediaChanged(id); several
    notices before the task runs make one task.
  - A video's pictures reach the layout through the element's image
    provider (Web.Layout.Resources): a new picture marks the element's
    image as changed, the next frame copies it in and damages only the
    element's box (rcImagePixels). The poster stays until the first
    picture is to be shown (ShowPoster cleared by the script).
  - The controls' state (Web.Media.Controls) lives here too; a change
    has the element's box painted again (Web.Paint.MediaControls draws
    it from the state when the list is rasterized).
  - VideoFrameOf gives canvas drawImage and createImageBitmap the
    current picture.
  - A context going ends its sessions.
}
unit Web.Media.Elements;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Image.Model,
  Web.Dom,
  Web.EventLoop,
  Web.Layout.Resources,
  Web.Bindings.Context,
  Web.Media.Backend,
  Web.Media.Controls;

type
  TMediaSession = class;

  TMediaFrameProvider = class(TElementImageProvider)
  public
    Session: TMediaSession;
    function ImageChanged: Boolean; override;
    function HasImage: Boolean; override;
    function ProvideImage(Current: TImage; out NewImage: TImage): Boolean; override;
  end;

  TMediaSession = class
  private
    FId: Integer;
    FContext: TBindingContext;
    FElement: TElement;
    FPlayer: TWebMediaPlayer;
    FInput: TMediaInputStream;
    FLoop: TEventLoop;
    FProvider: TMediaFrameProvider;
    FResources: TDocumentResources;
    FNoticePending: LongInt;
    FShownVersion: LongWord;
    FLastProvided: TImage;
    FShowPoster: Boolean;
    FHoldsActivity: Boolean;
    procedure PlayerChanged(Player: TWebMediaPlayer);
    procedure SetShowPoster(Value: Boolean);
  public
    Controls: TMediaControlsState;
    { A MediaSource's native side when the element plays one (owned, goes
      after the player), and its SourceBuffers by number (nil: removed). }
    SourceHandle: TMediaSourceHandle;
    SourceBuffers: array of TMediaSourceBufferHandle;
    { The media came from another origin without CORS: it taints a
      canvas it is drawn on. }
    OriginClean: Boolean;
    constructor Create(AContext: TBindingContext; AElement: TElement; ALoop: TEventLoop);
    destructor Destroy; override;
    { Takes the player (and the input it read, not owned: for its
      response type). }
    procedure Attach(Player: TWebMediaPlayer; Input: TMediaInputStream);
    { The controls changed: the box is drawn again. }
    procedure ControlsChanged;
    function OriginIsClean: Boolean;
    { While playing the element (and its wrapper's listeners) stays alive
      outside the document and without references. }
    procedure SetPlaying(Value: Boolean);
    property Id: Integer read FId;
    property Context: TBindingContext read FContext;
    property Element: TElement read FElement;
    property Player: TWebMediaPlayer read FPlayer;
    property ShowPoster: Boolean read FShowPoster write SetShowPoster;
    { The poster is what the element shows: the flag is set and there is
      a poster (without one, the first frame shows instead). }
    function PosterShown: Boolean;
  end;

{ A session for Element in Context (page thread); nil when the context
  has no event loop. }
function CreateMediaSession(Context: TBindingContext; Element: TElement): TMediaSession;
procedure FreeMediaSession(Session: TMediaSession);
function FindMediaSession(Id: Integer): TMediaSession;
function MediaSessionOfElement(Element: TElement): TMediaSession;
{ The current picture of a video element (owned by its player), nil if
  it has none. }
function VideoFrameOf(Element: TElement; out OriginClean: Boolean): TImage;
{ Sessions alive (tests, memory). }
function MediaSessionCount: Integer;
{ Every session's player lets go of what it can (memory pressure). }
procedure ReleaseMediaMemory;

implementation

uses
  Js.Values,
  Web.Atoms,
  Web.EventLoop.Tasks,
  Web.Script.ContextTasks,
  Web.MemoryPressure,
  Web.Media.Resources;

type
  TMediaNotice = class
  public
    Id: Integer;
  end;

  TMediaDispatcher = class
  public
    procedure Deliver(Data: TObject);
  end;

var
  Sessions: TList;
  NextSessionId: Integer;
  Dispatcher: TMediaDispatcher;

{ TMediaFrameProvider }

function TMediaFrameProvider.ImageChanged: Boolean;
begin
  Result := (Session <> nil) and (Session.FPlayer <> nil) and not Session.PosterShown and
    (Session.FPlayer.FrameVersion <> Session.FShownVersion);
end;

function TMediaFrameProvider.HasImage: Boolean;
begin
  Result := (Session <> nil) and (Session.FPlayer <> nil) and not Session.PosterShown and
    (Session.FPlayer.FrameVersion <> 0);
end;

function TMediaFrameProvider.ProvideImage(Current: TImage; out NewImage: TImage): Boolean;
var
  Frame: TImage;
begin
  NewImage := nil;
  Result := True;
  if (Session = nil) or (Session.FPlayer = nil) then
    Exit;
  Session.FShownVersion := Session.FPlayer.FrameVersion;
  Frame := Session.FPlayer.CurrentFrame;
  if Frame = nil then
  begin
    Result := False;
    Exit;
  end;
  { Only an image this session gave is written over (the poster is not). }
  if (Current <> nil) and (Current = Session.FLastProvided) and (Current.Width = Frame.Width) and
     (Current.Height = Frame.Height) then
  begin
    Move(Frame.Pixels^, Current.Pixels^, PtrUInt(Frame.Width) * PtrUInt(Frame.Height) * SizeOf(LongWord));
    Exit(False);
  end;
  NewImage := Frame.Clone;
  Session.FLastProvided := NewImage;
end;

{ TMediaSession }

constructor TMediaSession.Create(AContext: TBindingContext; AElement: TElement; ALoop: TEventLoop);
begin
  inherited Create;
  Inc(NextSessionId);
  FId := NextSessionId;
  FContext := AContext;
  FElement := AElement;
  FLoop := ALoop;
  FShowPoster := True;
  OriginClean := True;
  Controls := DefaultMediaControlsState;
  Sessions.Add(Self);
end;

destructor TMediaSession.Destroy;
begin
  Sessions.Remove(Self);
  SetPlaying(False);
  if FProvider <> nil then
  begin
    ForgetElementImageProvider(FProvider);
    FProvider.Session := nil;
    FreeAndNil(FProvider);
  end;
  { Its threads stop before anything they use goes. }
  FreeAndNil(FPlayer);
  FreeAndNil(SourceHandle);
  SourceBuffers := nil;
  inherited Destroy;
end;

procedure TMediaSession.Attach(Player: TWebMediaPlayer; Input: TMediaInputStream);
begin
  FPlayer := Player;
  FInput := Input;
  FPlayer.Notify := @PlayerChanged;
  if FElement.NodeDocument <> nil then
    FResources := DocumentResourcesOf(FElement.NodeDocument);
  if FElement.IsHtmlElement(Atomize('video')) and (FResources <> nil) then
  begin
    FProvider := TMediaFrameProvider.Create;
    FProvider.Session := Self;
    FResources.SetElementImageProvider(FElement, FProvider);
  end;
end;

function TMediaSession.PosterShown: Boolean;
begin
  Result := FShowPoster and (Trim(FElement.GetAttribute('poster')) <> '');
end;

procedure TMediaSession.SetShowPoster(Value: Boolean);
begin
  if FShowPoster = Value then
    Exit;
  FShowPoster := Value;
  if FLoop <> nil then
    FLoop.RequestRendering;
end;

procedure TMediaSession.ControlsChanged;
begin
  if (FResources <> nil) and (FElement.NodeDocument <> nil) and
     (DocumentResourcesOf(FElement.NodeDocument) = FResources) then
    FResources.ElementPaintChanged(FElement);
  if FLoop <> nil then
    FLoop.RequestRendering;
end;

procedure TMediaSession.SetPlaying(Value: Boolean);
begin
  if FHoldsActivity = Value then
    Exit;
  FHoldsActivity := Value;
  if Value then
    FElement.BeginPendingActivity
  else
    FElement.EndPendingActivity;
end;

function TMediaSession.OriginIsClean: Boolean;
begin
  Result := OriginClean;
  if FInput is TMediaResourceStream then
    Result := Result and (TMediaResourceStream(FInput).ResponseTypeName <> 'opaque');
end;

{ Any thread. }
procedure TMediaSession.PlayerChanged(Player: TWebMediaPlayer);
var
  Notice: TMediaNotice;
begin
  if InterlockedExchange(FNoticePending, 1) <> 0 then
    Exit;
  Notice := TMediaNotice.Create;
  Notice.Id := FId;
  FLoop.PostMethod(@Dispatcher.Deliver, Notice, TaskSourceDomManipulation, FContext);
end;

{ TMediaDispatcher }

procedure TMediaDispatcher.Deliver(Data: TObject);
var
  Session: TMediaSession;
begin
  Session := FindMediaSession(TMediaNotice(Data).Id);
  if Session = nil then
    Exit;
  InterlockedExchange(Session.FNoticePending, 0);
  if Session.FContext.Closed or Session.FContext.Destroying then
    Exit;
  ReleaseMemoryWhenLow;
  Session.FContext.CallPlatform('onMediaChanged', [JsInteger(Session.FId)]);
end;

function CreateMediaSession(Context: TBindingContext; Element: TElement): TMediaSession;
var
  Loop: TEventLoop;
begin
  Result := nil;
  Loop := ContextLoop(Context);
  if (Loop = nil) or RefuseMediaPlayer then
    Exit;
  Result := TMediaSession.Create(Context, Element, Loop);
end;

procedure FreeMediaSession(Session: TMediaSession);
begin
  Session.Free;
end;

function FindMediaSession(Id: Integer): TMediaSession;
var
  Index: Integer;
begin
  for Index := 0 to Sessions.Count - 1 do
    if TMediaSession(Sessions[Index]).FId = Id then
      Exit(TMediaSession(Sessions[Index]));
  Result := nil;
end;

function MediaSessionOfElement(Element: TElement): TMediaSession;
var
  Index: Integer;
begin
  for Index := Sessions.Count - 1 downto 0 do
    if TMediaSession(Sessions[Index]).FElement = Element then
      Exit(TMediaSession(Sessions[Index]));
  Result := nil;
end;

function VideoFrameOf(Element: TElement; out OriginClean: Boolean): TImage;
var
  Session: TMediaSession;
begin
  Result := nil;
  OriginClean := True;
  Session := MediaSessionOfElement(Element);
  if (Session = nil) or (Session.FPlayer = nil) then
    Exit;
  Result := Session.FPlayer.CurrentFrame;
  OriginClean := Session.OriginIsClean;
end;

function MediaSessionCount: Integer;
begin
  Result := Sessions.Count;
end;

procedure ReleaseMediaMemory;
var
  Index: Integer;
begin
  for Index := 0 to Sessions.Count - 1 do
    if TMediaSession(Sessions[Index]).FPlayer <> nil then
      TMediaSession(Sessions[Index]).FPlayer.ReleaseMemory;
end;

{ The controls' state the painter draws (Web.Media.Controls). }
function LookUpControls(Element: TElement; out State: TMediaControlsState): Boolean;
var
  Session: TMediaSession;
begin
  Session := MediaSessionOfElement(Element);
  Result := Session <> nil;
  if Result then
    State := Session.Controls;
end;

{ A context going ends the sessions it made. }
procedure ContextGoing(Context: TBindingContext);
var
  Index: Integer;
begin
  for Index := Sessions.Count - 1 downto 0 do
    if Index < Sessions.Count then
      if TMediaSession(Sessions[Index]).FContext = Context then
        TMediaSession(Sessions[Index]).Free;
end;

initialization
  Sessions := TList.Create;
  Dispatcher := TMediaDispatcher.Create;
  AddContextGoingHook(@ContextGoing);
  MediaControlsLookup := @LookUpControls;
  AddMemoryReleaser(@ReleaseMediaMemory);
finalization
  MediaControlsLookup := nil;
  FreeAndNil(Dispatcher);
  FreeAndNil(Sessions);
end.
