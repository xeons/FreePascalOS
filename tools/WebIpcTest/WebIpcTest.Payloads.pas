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
}

{ WebIpcTest: the typed payloads (WebIpc.ViewMessages, WebIpc.NetworkMessages). }
unit WebIpcTest.Payloads;

{$mode objfpc}
{$H+}

interface

procedure RunPayloadChecks;

implementation

uses
  SysUtils,
  TestChecks,
  WebIpc.Wire,
  WebIpc.ViewMessages,
  WebIpc.NetworkMessages,
  WebIpc.Messages;

procedure CheckViewPayloads;
var
  Setup, SetupBack: TIpcViewSetup;
  Input, InputBack: TIpcInputEvent;
  Frame, FrameBack: TIpcFrameInfo;
  Surface, SurfaceBack: TIpcSurfaceInfo;
  Context, ContextBack: TIpcContextInfo;
  Menu, MenuBack: TIpcPopupMenu;
  Open, OpenBack: TIpcOpenUrl;
  Dialog, DialogBack: TIpcDialogRequest;
  Answer, AnswerBack: TIpcDialogAnswer;
  First, Second: string;
  Left, Right: LongInt;
begin
  Setup := Default(TIpcViewSetup);
  Setup.Geometry.Width := 800;
  Setup.Geometry.Height := 600;
  Setup.Geometry.ScalePercent := 150;
  Setup.Geometry.Dpi := 144;
  Setup.Zoom := 1.25;
  Setup.Visible := True;
  Setup.ScriptingEnabled := True;
  SetupBack := DecodeViewSetup(EncodeViewSetup(Setup));
  Check((SetupBack.Geometry.Width = 800) and (SetupBack.Geometry.Height = 600) and
    (SetupBack.Geometry.ScalePercent = 150) and (SetupBack.Geometry.Dpi = 144) and (SetupBack.Zoom = 1.25) and
    SetupBack.Visible and not SetupBack.Focused and SetupBack.ScriptingEnabled, 'payloads: a view''s setup');

  Input := Default(TIpcInputEvent);
  Input.Kind := InputKeyDown;
  Input.Sequence := 99;
  Input.X := -5;
  Input.Y := 17;
  Input.Code := 30;
  Input.Character := $E9;
  Input.Modifiers := 3;
  Input.Text := 'x';
  InputBack := DecodeInputEvent(EncodeInputEvent(Input));
  Check((InputBack.Kind = InputKeyDown) and (InputBack.Sequence = 99) and (InputBack.X = -5) and (InputBack.Y = 17) and
    (InputBack.Code = 30) and (InputBack.Character = $E9) and (InputBack.Modifiers = 3) and (InputBack.Text = 'x'),
    'payloads: an input event');

  Surface.SurfaceId := 4;
  Surface.Width := 640;
  Surface.Height := 480;
  Surface.StrideBytes := 2560;
  SurfaceBack := DecodeSurfaceInfo(EncodeSurfaceInfo(Surface));
  Check((SurfaceBack.SurfaceId = 4) and (SurfaceBack.Width = 640) and (SurfaceBack.StrideBytes = 2560),
    'payloads: a surface');
  Surface.StrideBytes := 100;
  try
    DecodeSurfaceInfo(EncodeSurfaceInfo(Surface));
    Check(False, 'payloads: a surface narrower than its width is refused');
  except
    on EIpcMalformed do
      Check(True, 'payloads: a surface narrower than its width is refused');
  end;

  Frame := Default(TIpcFrameInfo);
  Frame.FrameNumber := 12;
  Frame.SurfaceId := 4;
  Frame.Width := 640;
  Frame.Height := 480;
  Frame.DamageLeft := 10;
  Frame.DamageBottom := 480;
  Frame.ScrollY := 1234.5;
  Frame.DocumentHeight := 9000;
  Frame.ViewportWidth := 624;
  Frame.HasFixedBoxes := True;
  Frame.InputHandled := 77;
  Frame.BackgroundColor := $FF102030;
  FrameBack := DecodeFrameInfo(EncodeFrameInfo(Frame));
  Check((FrameBack.FrameNumber = 12) and (FrameBack.DamageLeft = 10) and (FrameBack.DamageBottom = 480) and
    (FrameBack.ScrollY = 1234.5) and (FrameBack.DocumentHeight = 9000) and (FrameBack.ViewportWidth = 624) and
    FrameBack.HasFixedBoxes and (FrameBack.InputHandled = 77) and (FrameBack.BackgroundColor = $FF102030),
    'payloads: a frame');

  Context := Default(TIpcContextInfo);
  Context.X := 3;
  Context.Y := 4;
  Context.LinkUrl := 'https://example.com/a';
  Context.SelectedText := 'some text';
  Context.InTextField := True;
  ContextBack := DecodeContextInfo(EncodeContextInfo(Context));
  Check((ContextBack.X = 3) and (ContextBack.LinkUrl = 'https://example.com/a') and
    (ContextBack.SelectedText = 'some text') and ContextBack.InTextField, 'payloads: a context menu''s place');

  Menu.MenuId := 2;
  Menu.X := 10;
  Menu.Y := 20;
  Menu.Items := nil;
  SetLength(Menu.Items, 3);
  Menu.Items[0] := Default(TIpcMenuItem);
  Menu.Items[0].Caption := 'One';
  Menu.Items[0].Tag := 0;
  Menu.Items[0].Enabled := True;
  Menu.Items[1] := Default(TIpcMenuItem);
  Menu.Items[1].Separator := True;
  Menu.Items[2] := Default(TIpcMenuItem);
  Menu.Items[2].Caption := 'Two';
  Menu.Items[2].Tag := 5;
  Menu.Items[2].Checked := True;
  MenuBack := DecodePopupMenu(EncodePopupMenu(Menu));
  Check((MenuBack.MenuId = 2) and (Length(MenuBack.Items) = 3) and (MenuBack.Items[0].Caption = 'One') and
    MenuBack.Items[0].Enabled and MenuBack.Items[1].Separator and (MenuBack.Items[2].Tag = 5) and
    MenuBack.Items[2].Checked and not MenuBack.Items[2].Enabled, 'payloads: a pop-up menu');

  Open := Default(TIpcOpenUrl);
  Open.Url := 'https://other.example/form';
  Open.Disposition := 1;
  Open.Method := 'POST';
  Open.Body := BytesOf('a=1&b=2');
  Open.ContentType := 'application/x-www-form-urlencoded';
  Open.Replace := True;
  OpenBack := DecodeOpenUrl(EncodeOpenUrl(Open));
  Check((OpenBack.Url = Open.Url) and (OpenBack.Disposition = 1) and (OpenBack.Method = 'POST') and
    (StringOf(OpenBack.Body) = 'a=1&b=2') and (OpenBack.ContentType = Open.ContentType) and OpenBack.Replace and
    not OpenBack.UserInitiated, 'payloads: a navigation to another site');

  Dialog.Kind := DialogPrompt;
  Dialog.Message := 'Your name?';
  Dialog.DefaultText := 'Ann';
  DialogBack := DecodeDialogRequest(EncodeDialogRequest(Dialog));
  Check((DialogBack.Kind = DialogPrompt) and (DialogBack.Message = 'Your name?') and (DialogBack.DefaultText = 'Ann'),
    'payloads: a dialog');
  Answer.Accepted := True;
  Answer.Text := 'Bob';
  AnswerBack := DecodeDialogAnswer(EncodeDialogAnswer(Answer));
  Check(AnswerBack.Accepted and (AnswerBack.Text = 'Bob'), 'payloads: a dialog''s answer');

  DecodeTexts(EncodeTexts('level', 'text'), First, Second);
  Check((First = 'level') and (Second = 'text'), 'payloads: two texts');
  DecodeNumbers(EncodeNumbers(-1, 7), Left, Right);
  Check((Left = -1) and (Right = 7) and (DecodeNumber(EncodeNumber(123)) = 123), 'payloads: numbers');
  Check(DecodeFlag(EncodeFlag(True)) and not DecodeFlag(EncodeFlag(False)), 'payloads: a flag');
  Check(DecodeReal(EncodeReal(0.5)) = 0.5, 'payloads: a real');
end;

procedure CheckFavicon;
var
  Icon, Back: TIpcFavicon;
  Payload: TBytes;
begin
  Icon.Width := 2;
  Icon.Height := 2;
  Icon.Pixels := nil;
  SetLength(Icon.Pixels, 4);
  Icon.Pixels[0] := $FF112233;
  Icon.Pixels[3] := $80FFFFFF;
  Back := DecodeFavicon(EncodeFavicon(Icon));
  Check((Back.Width = 2) and (Back.Height = 2) and (Back.Pixels[0] = $FF112233) and (Back.Pixels[3] = $80FFFFFF),
    'payloads: an icon');
  Payload := EncodeFavicon(Icon);
  SetLength(Payload, Length(Payload) - 1);
  try
    DecodeFavicon(Payload);
    Check(False, 'payloads: an icon of the wrong length is refused');
  except
    on EIpcMalformed do
      Check(True, 'payloads: an icon of the wrong length is refused');
  end;
end;

procedure CheckScriptCodePayloads;
var
  Number: QWord;
  Url, Digest: string;
  Data, Bytes, Cut: TBytes;
  Length_: Integer;
  Refused: Boolean;
begin
  DecodeScriptCodeRequest(EncodeScriptCodeRequest(42, 'https://a.example/app.js'), Number, Url);
  Check((Number = 42) and (Url = 'https://a.example/app.js'), 'payloads: a script code request');
  DecodeScriptCodeEntry(EncodeScriptCodeEntry(42, BytesOf('entry')), Number, Data);
  Check((Number = 42) and (StringOf(Data) = 'entry'), 'payloads: a script code entry');
  DecodeScriptCodeEntry(EncodeScriptCodeEntry(43, nil), Number, Data);
  Check((Number = 43) and (Length(Data) = 0), 'payloads: no script code entry');
  Bytes := EncodeScriptCodeSave('https://a.example/app.js', StringOfChar('d', 64), BytesOf('code'));
  DecodeScriptCodeSave(Bytes, Url, Digest, Data);
  Check((Url = 'https://a.example/app.js') and (Digest = StringOfChar('d', 64)) and (StringOf(Data) = 'code'),
    'payloads: script code to keep');
  Refused := True;
  for Length_ := 0 to Length(Bytes) - 1 do
  begin
    Cut := Copy(Bytes, 0, Length_);
    try
      DecodeScriptCodeSave(Cut, Url, Digest, Data);
      Refused := False;
    except
      on EIpcMalformed do
        ;
    end;
  end;
  Check(Refused, 'payloads: cut script code to keep is refused');
end;

procedure CheckNetworkPayloads;
var
  Request, RequestBack: TIpcHopRequest;
  Head, HeadBack: TIpcHopHead;
  Outcome, OutcomeBack: TIpcHopOutcome;
  LocalFile, LocalFileBack: TIpcLocalFile;
  Pairs, PairsBack: TIpcStoragePairs;
  HopId: QWord;
  Data: TBytes;
  Url, Cookie, Origin, Key, Value: string;
  Secure, SameSite: Boolean;
  ClientId: LongWord;
  Length_: Integer;
  Bytes, Cut, Truncated: TBytes;
  Refused: Boolean;
begin
  Request := Default(TIpcHopRequest);
  Request.HopId := QWord($100000002);
  Request.Method := 'POST';
  Request.Url := 'https://example.com/submit?q=1';
  Request.Fields := nil;
  SetLength(Request.Fields, 2);
  Request.Fields[0].Name := 'accept';
  Request.Fields[0].Value := 'text/html';
  Request.Fields[1].Name := 'referer';
  Request.Fields[1].Value := 'https://example.com/';
  Request.HasBody := True;
  Request.Body := BytesOf('x=y');
  Request.BodyType := 'text/plain';
  Request.PriorityUrgency := 2;
  Request.MaximumRedirects := -1;
  Request.CacheMode := 3;
  Request.CredentialsMode := 1;
  Request.DecodeContent := True;
  Request.CookieSecure := True;
  Request.CookieTopLevelNavigation := True;
  Request.Urgent := True;
  RequestBack := DecodeHopRequest(EncodeHopRequest(Request));
  Check((RequestBack.HopId = QWord($100000002)) and (RequestBack.Method = 'POST') and (RequestBack.Url = Request.Url) and
    (Length(RequestBack.Fields) = 2) and (RequestBack.Fields[1].Value = 'https://example.com/') and
    RequestBack.HasBody and (StringOf(RequestBack.Body) = 'x=y') and (RequestBack.BodyType = 'text/plain') and
    (RequestBack.PriorityUrgency = 2) and (RequestBack.MaximumRedirects = -1) and (RequestBack.CacheMode = 3) and
    (RequestBack.CredentialsMode = 1) and RequestBack.DecodeContent and RequestBack.CookieSecure and
    not RequestBack.CookieSameSite and RequestBack.CookieTopLevelNavigation and RequestBack.Urgent,
    'payloads: an HTTP request');

  Head := Default(TIpcHopHead);
  Head.HopId := 9;
  Head.Status := 301;
  Head.Reason := 'Moved Permanently';
  SetLength(Head.Fields, 1);
  Head.Fields[0].Name := 'location';
  Head.Fields[0].Value := '/next';
  Head.Url := 'https://example.com/old';
  Head.FromCache := True;
  Head.Protocol := 'h2';
  HeadBack := DecodeHopHead(EncodeHopHead(Head));
  Check((HeadBack.HopId = 9) and (HeadBack.Status = 301) and (HeadBack.Reason = 'Moved Permanently') and
    (Length(HeadBack.Fields) = 1) and (HeadBack.Fields[0].Value = '/next') and HeadBack.FromCache and
    (HeadBack.Protocol = 'h2'), 'payloads: a response''s head');

  DecodeHopData(EncodeHopData(77, PChar('body bytes'), 10), HopId, Data);
  Check((HopId = 77) and (StringOf(Data) = 'body bytes'), 'payloads: a piece of a body');
  Check(DecodeHopId(EncodeHopId(QWord(High(Int64)))) = QWord(High(Int64)), 'payloads: a hop id');

  Outcome.HopId := 9;
  Outcome.Code := 4;
  Outcome.Text := 'connection reset';
  Outcome.ErrorCode := -104;
  Outcome.Retryable := True;
  OutcomeBack := DecodeHopOutcome(EncodeHopOutcome(Outcome));
  Check((OutcomeBack.HopId = 9) and (OutcomeBack.Code = 4) and (OutcomeBack.Text = 'connection reset') and
    (OutcomeBack.ErrorCode = -104) and OutcomeBack.Retryable, 'payloads: an outcome');

  LocalFile.Found := True;
  LocalFile.IsFolder := False;
  LocalFile.Contents := BytesOf('<p>hi</p>');
  LocalFile.Error := '';
  LocalFileBack := DecodeLocalFile(EncodeLocalFile(LocalFile));
  Check(LocalFileBack.Found and not LocalFileBack.IsFolder and (StringOf(LocalFileBack.Contents) = '<p>hi</p>'),
    'payloads: a local file');

  Pairs.Keys := nil;
  Pairs.Values := nil;
  SetLength(Pairs.Keys, 2);
  SetLength(Pairs.Values, 2);
  Pairs.Keys[0] := 'a';
  Pairs.Values[0] := '1';
  Pairs.Keys[1] := 'b';
  Pairs.Values[1] := '';
  PairsBack := DecodeStoragePairs(EncodeStoragePairs(Pairs));
  Check((Length(PairsBack.Keys) = 2) and (PairsBack.Keys[1] = 'b') and (PairsBack.Values[0] = '1') and
    (PairsBack.Values[1] = ''), 'payloads: storage pairs');

  DecodeCookieAccess(EncodeCookieAccess('https://a.example/', 'k=v', True, False), Url, Cookie, Secure, SameSite);
  Check((Url = 'https://a.example/') and (Cookie = 'k=v') and Secure and not SameSite, 'payloads: a cookie access');
  DecodeCookieAccess(EncodeCookieAccess('https://a.example/', '', False, True), Url, Cookie, Secure, SameSite);
  Check(not Secure and SameSite, 'payloads: a same-site cookie access');
  DecodeStorageChange(EncodeStorageChange('https://a.example', 'key', 'value'), Origin, Key, Value);
  Check((Origin = 'https://a.example') and (Key = 'key') and (Value = 'value'), 'payloads: a storage change');
  DecodeOriginData(EncodeOriginData('service-workers', 'https://a.example', BytesOf('rec')), Key, Origin, Data);
  Check((Key = 'service-workers') and (Origin = 'https://a.example') and (StringOf(Data) = 'rec'),
    'payloads: an origin data record');
  Check(StringOf(DecodeOriginDataRecord(EncodeOriginDataRecord(BytesOf('abc')))) = 'abc',
    'payloads: an origin data reply');
  Truncated := EncodeOriginData('service-workers', 'https://a.example', BytesOf('record'));
  SetLength(Truncated, Length(Truncated) - 3);
  Refused := False;
  try
    DecodeOriginData(Truncated, Key, Origin, Data);
  except
    on EIpcMalformed do
      Refused := True;
  end;
  Check(Refused, 'payloads: a cut origin data record is refused');

  Bytes := nil;
  SetLength(Bytes, 3);
  Bytes[0] := 16;
  Bytes[1] := 0;
  Bytes[2] := 255;
  DecodeIndexedDbRequest(EncodeIndexedDbRequest(7, 'https://a.example', Bytes), ClientId, Origin, Data);
  Check((ClientId = 7) and (Origin = 'https://a.example') and (Length(Data) = 3) and (Data[2] = 255),
    'payloads: an IndexedDB request');
  DecodeIndexedDbNotice(EncodeIndexedDbNotice(9, Bytes), ClientId, Data);
  Check((ClientId = 9) and (Length(Data) = 3) and (Data[0] = 16), 'payloads: an IndexedDB notice');
  DecodeIndexedDbNotice(EncodeIndexedDbNotice(9, nil), ClientId, Data);
  Check((ClientId = 9) and (Length(Data) = 0), 'payloads: an IndexedDB client closed');
  { Cut short at every length: refused, never read past. }
  Bytes := EncodeIndexedDbRequest(7, 'https://a.example', Bytes);
  Refused := True;
  for Length_ := 0 to Length(Bytes) - 1 do
  begin
    Cut := Copy(Bytes, 0, Length_);
    try
      DecodeIndexedDbRequest(Cut, ClientId, Origin, Data);
      Refused := False;
    except
      on EIpcMalformed do
        ;
    end;
  end;
  Check(Refused, 'payloads: a cut IndexedDB request is refused');

  CheckScriptCodePayloads;
end;

procedure CheckWebSocketPayloads;
var
  Open, OpenBack: TIpcWebSocketOpen;
  Data, DataBack: TIpcWebSocketData;
  Close, CloseBack: TIpcWebSocketClose;
  Opened, OpenedBack: TIpcWebSocketOpened;
  Closed, ClosedBack: TIpcWebSocketClosed;
  SocketId, Count: QWord;
  Payload: TBytes;
begin
  Open := Default(TIpcWebSocketOpen);
  Open.SocketId := QWord($200000003);
  Open.Url := 'wss://example.com/chat?room=1';
  SetLength(Open.Protocols, 2);
  Open.Protocols[0] := 'chat';
  Open.Protocols[1] := 'superchat';
  Open.Origin := 'https://example.com';
  OpenBack := DecodeWebSocketOpen(EncodeWebSocketOpen(Open));
  Check((OpenBack.SocketId = Open.SocketId) and (OpenBack.Url = Open.Url) and (Length(OpenBack.Protocols) = 2) and
    (OpenBack.Protocols[1] = 'superchat') and (OpenBack.Origin = 'https://example.com'), 'payloads: a WebSocket open');

  Data.SocketId := 5;
  Data.IsText := False;
  Data.Data := TBytes.Create(0, 1, 255);
  DataBack := DecodeWebSocketData(EncodeWebSocketData(Data));
  Check((DataBack.SocketId = 5) and not DataBack.IsText and (Length(DataBack.Data) = 3) and (DataBack.Data[2] = 255),
    'payloads: a WebSocket message');
  Data.IsText := True;
  Data.Data := nil;
  DataBack := DecodeWebSocketData(EncodeWebSocketData(Data));
  Check(DataBack.IsText and (Length(DataBack.Data) = 0), 'payloads: an empty WebSocket text message');

  Close.SocketId := 6;
  Close.Code := 4999;
  Close.Reason := 'bye';
  CloseBack := DecodeWebSocketClose(EncodeWebSocketClose(Close));
  Check((CloseBack.SocketId = 6) and (CloseBack.Code = 4999) and (CloseBack.Reason = 'bye'), 'payloads: a WebSocket close');

  Opened.SocketId := 7;
  Opened.Protocol := 'chat';
  Opened.Extensions := 'permessage-deflate';
  OpenedBack := DecodeWebSocketOpened(EncodeWebSocketOpened(Opened));
  Check((OpenedBack.SocketId = 7) and (OpenedBack.Protocol = 'chat') and (OpenedBack.Extensions = 'permessage-deflate'),
    'payloads: a WebSocket opened');

  Closed.SocketId := 8;
  Closed.WasClean := True;
  Closed.Code := 1000;
  Closed.Reason := 'done';
  Closed.Failed := False;
  ClosedBack := DecodeWebSocketClosed(EncodeWebSocketClosed(Closed));
  Check((ClosedBack.SocketId = 8) and ClosedBack.WasClean and (ClosedBack.Code = 1000) and (ClosedBack.Reason = 'done') and
    not ClosedBack.Failed, 'payloads: a WebSocket closed');

  DecodeWebSocketSent(EncodeWebSocketSent(9, QWord($123456789)), SocketId, Count);
  Check((SocketId = 9) and (Count = QWord($123456789)), 'payloads: WebSocket bytes sent');

  Payload := EncodeWebSocketClosed(Closed);
  SetLength(Payload, Length(Payload) - 3);
  try
    DecodeWebSocketClosed(Payload);
    Check(False, 'payloads: a cut WebSocket closed is refused');
  except
    on EIpcMalformed do
      Check(True, 'payloads: a cut WebSocket closed is refused');
  end;
  Check(IpcKindName(IpcWebSocketClosed) = 'websocket-closed', 'payloads: the WebSocket kinds are named');
end;

procedure RunPayloadChecks;
begin
  CheckViewPayloads;
  CheckFavicon;
  CheckNetworkPayloads;
  CheckWebSocketPayloads;
end;

end.
