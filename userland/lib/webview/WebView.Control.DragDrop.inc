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

{ TWebView: drag and drop and composed text, given to the engine in
  this process (WebView.Engine.DragDrop.inc) or to the content process
  (IpcDragEvent, IpcComposition; the page's own drags come back as
  IpcStartDrag). A drag over the view is always accepted as a copy: the
  page decides what the drop does, in the other process too. }

{ What a drag carries, as the page sees it: text (an address in it as
  text/uri-list too) or files (read from disk when ReadFiles). }
function TWebView.DragPayloadOf(Data: TDragData; ReadFiles: Boolean; out Payload: TDragPayload): Boolean;
var
  Paths: TStringList;
  Action: TFileListAction;
  Names: array of string;
  Index: Integer;
begin
  Payload := Default(TDragPayload);
  Result := False;
  if Data = nil then
    Exit;
  if Data.Format = DragFormatText then
  begin
    Payload.Text := Data.Text;
    if LooksLikeUrl(Data.Text) then
      Payload.Url := Trim(Data.Text);
    Exit(True);
  end;
  if Data.Format <> DragFormatFileList then
    Exit;
  Paths := TStringList.Create;
  try
    if not DecodeFileList(Data.Text, Action, Paths) or (Paths.Count = 0) then
      Exit;
    Names := nil;
    SetLength(Names, Paths.Count);
    for Index := 0 to Paths.Count - 1 do
      Names[Index] := Paths[Index];
  finally
    Paths.Free;
  end;
  Result := not ReadFiles or ReadPickedFiles(Names, Payload.Files);
end;

procedure TWebView.SendDragEvent(Kind: TIpcDragKind; X, Y: LongInt; constref Payload: TDragPayload);
var
  Event: TIpcDragEvent;
  Files: TFormPickerAnswer;
begin
  Event := Default(TIpcDragEvent);
  Event.Kind := Kind;
  Event.X := X;
  Event.Y := Y;
  Event.Text := Payload.Text;
  Event.Url := Payload.Url;
  if Length(Payload.Files) > 0 then
  begin
    Files := Default(TFormPickerAnswer);
    Files.Chosen := True;
    Files.Files := Payload.Files;
    Event.Files := EncodeFormPickerAnswer(Files);
  end;
  SendToProcess(IpcDragEvent, EncodeDragEvent(Event));
end;

function TWebView.DragOver(Data: TDragData; X, Y: LongInt; Modifiers: LongWord): TDropEffect;
var
  Payload: TDragPayload;
begin
  if (Data = nil) or ((Data.Format <> DragFormatText) and (Data.Format <> DragFormatFileList)) then
    Exit(inherited DragOver(Data, X, Y, Modifiers));
  Result := DropCopy;
  { Files are read at the drop alone. }
  DragPayloadOf(Data, False, Payload);
  if FEngine <> nil then
    FEngine.DragOverAt(X, Y, Payload)
  else
    SendDragEvent(IpcDragOver, X, Y, Payload);
end;

procedure TWebView.DragLeave;
var
  Nothing: TDragPayload;
begin
  inherited DragLeave;
  if FEngine <> nil then
    FEngine.DragLeftView
  else
  begin
    Nothing := Default(TDragPayload);
    SendDragEvent(IpcDragLeave, 0, 0, Nothing);
  end;
end;

procedure TWebView.DragDrop(Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
var
  Payload: TDragPayload;
begin
  if (Data = nil) or ((Data.Format <> DragFormatText) and (Data.Format <> DragFormatFileList)) then
  begin
    inherited DragDrop(Data, X, Y, Effect);
    Exit;
  end;
  if not DragPayloadOf(Data, True, Payload) then
    Exit;
  if FEngine <> nil then
    FEngine.DropAt(X, Y, Payload)
  else
    SendDragEvent(IpcDragDrop, X, Y, Payload);
end;

{ The page in the content process started a drag: the system's drag
  starts here (while the button is still held). }
procedure TWebView.TakeStartDrag(Message: TIpcMessage);
var
  Dragged, Address: string;
begin
  DecodeTexts(Message.Payload, Dragged, Address);
  if Address <> '' then
    Dragged := Address;
  if Dragged <> '' then
    BeginDrag(TDragData.Create(DragFormatText, Dragged, Self));
end;

procedure TWebView.SendComposition(Kind: TIpcCompositionKind; const Composed: string);
var
  Composition: TIpcComposition;
begin
  Composition.Kind := Kind;
  Composition.Text := Composed;
  SendToProcess(IpcComposition, EncodeComposition(Composition));
end;

procedure TWebView.SetComposition(const Composed: string);
begin
  if FEngine <> nil then
    FEngine.SetCompositionText(Composed)
  else
    SendComposition(IpcCompositionUpdate, Composed);
end;

procedure TWebView.CommitComposition(const Composed: string);
begin
  if FEngine <> nil then
    FEngine.CommitCompositionText(Composed)
  else
    SendComposition(IpcCompositionCommit, Composed);
end;

procedure TWebView.CancelComposition;
begin
  if FEngine <> nil then
    FEngine.CancelCompositionText
  else
    SendComposition(IpcCompositionCancel, '');
end;
