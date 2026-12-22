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

{ WebView.Control: a navigation to another site, until it has a document.

  The page shown stays in its process - on the screen, in the history,
  in the location bar - while a view of the new site's process (the
  provisional view) fetches the navigation's response, as in Firefox
  and the HTML Standard, where a document is replaced only by another
  document. What the provisional view says waits (its surface, frames,
  loading states) until it commits: its first location change, or a
  network error (whose error page is a document too). Then the page
  moves to it - the old site's entries become back entries, the old
  view is closed - and what waited is handled in order.

  A response that is no document ends it with IpcNavigationAborted: a
  download (the view hands it over first), 204 or 205. The provisional
  view is closed and the page shown never left; its loading state is
  told again. Another navigation, Stop, a step in the history, Reload
  and the new process's end drop it the same way. }

function TWebView.StartProvisional(const Site: string; constref Open: TIpcOpenUrl): Boolean;
var
  Process: TContentProcess;
  Link: TViewContentLink;
begin
  Process := ContentProcesses.ProcessForSite(Site);
  if Process = nil then
    Exit(False);
  Link := TViewContentLink.Create;
  Link.View := Self;
  Link.Provisional := True;
  FProvisionalSetup := NewViewSetup;
  OpenRemoteView(Process, Link, FProvisionalSetup);
  FProvisionalProcess := Process;
  FProvisionalLink := Link;
  FProvisionalOpen := Open;
  FProvisionalMessages := TList.Create;
  { What the page shown was still navigating to is given up. }
  if FShownPageState = LoadingRequesting then
    SendToProcess(IpcStop, nil);
  ContentProcesses.Send(Process, IpcNavigate, Link.ViewId, 0, EncodeOpenUrl(Open));
  TellLoadingState(LoadingRequesting);
  Result := True;
end;

procedure TWebView.ProvisionalReceived(Message: TIpcMessage);
begin
  case Message.Kind of
    IpcDownloadRequested: TakeDownload(Message);
    IpcNavigationAborted: DropProvisional(True);
    { Redirected to a third site: that navigation replaces this one. }
    IpcOpenUrl: TakeOpenUrl(Message);
    IpcLocationChanged, IpcNavigationFailed:
      begin
        CommitProvisional;
        RemoteReceived(Message);
      end;
  else
    KeepProvisionalMessage(Message);
  end;
end;

procedure TWebView.ProvisionalEnded;
begin
  DropProvisional(True);
end;

{ A copy that waits for the commit (the handles that came with it are
  the copy's now). }
procedure TWebView.KeepProvisionalMessage(Message: TIpcMessage);
var
  Kept: TIpcMessage;
  Index: Integer;
begin
  Kept := TIpcMessage.Create;
  Kept.Kind := Message.Kind;
  Kept.ViewId := Message.ViewId;
  Kept.RequestId := Message.RequestId;
  Kept.Payload := Message.Payload;
  Kept.Handles := Copy(Message.Handles);
  for Index := 0 to High(Message.Handles) do
    Message.Handles[Index] := -1;
  FProvisionalMessages.Add(Kept);
end;

procedure FreeKeptMessage(Message: TIpcMessage);
var
  Index: Integer;
begin
  for Index := 0 to High(Message.Handles) do
    if Message.Handles[Index] >= 0 then
      CloseHandle(Message.Handles[Index]);
  Message.Free;
end;

procedure TWebView.CommitProvisional;
var
  Kept: TList;
  Process: TContentProcess;
  Setup: TIpcViewSetup;
  Index: Integer;
begin
  Kept := FProvisionalMessages;
  Process := FProvisionalProcess;
  Setup := FProvisionalSetup;
  FProvisionalMessages := nil;
  FProvisionalProcess := nil;
  { The entries of the site left stay as back (and, for a page that
    replaces the current one, forward) entries. }
  LeaveSiteHistory(not FProvisionalOpen.Replace);
  LeaveProcess;
  FLink.Free;
  FLink := FProvisionalLink;
  FProvisionalLink := nil;
  TViewContentLink(FLink).Provisional := False;
  AdoptRemoteView(Process, Setup);
  { The entry on its way, until the process tells its history. }
  SetLength(FRemoteEntries, 1);
  FRemoteEntries[0].Url := FProvisionalOpen.Url;
  FRemoteEntries[0].Title := '';
  FRemoteIndex := 0;
  { What changed meanwhile. }
  SendGeometryIfChanged;
  if Focused <> FSentFocused then
  begin
    FSentFocused := Focused;
    SendToProcess(IpcSetFocus, EncodeFlag(Focused));
  end;
  if FScriptingEnabled <> Setup.ScriptingEnabled then
    SendToProcess(IpcSetScripting, EncodeFlag(FScriptingEnabled));
  SendDisplayOptions;
  try
    for Index := 0 to Kept.Count - 1 do
      RemoteReceived(TIpcMessage(Kept[Index]));
  finally
    for Index := 0 to Kept.Count - 1 do
      FreeKeptMessage(TIpcMessage(Kept[Index]));
    Kept.Free;
  end;
end;

{ Closes the provisional view (none: nothing); RestoreState tells the
  host the loading state of the page shown again (no other navigation
  follows). }
procedure TWebView.DropProvisional(RestoreState: Boolean);
var
  Index: Integer;
begin
  if FProvisionalProcess = nil then
    Exit;
  ContentProcesses.Detach(FProvisionalProcess, FProvisionalLink);
  FProvisionalProcess := nil;
  FreeAndNil(FProvisionalLink);
  for Index := 0 to FProvisionalMessages.Count - 1 do
    FreeKeptMessage(TIpcMessage(FProvisionalMessages[Index]));
  FreeAndNil(FProvisionalMessages);
  if RestoreState and (FState <> FShownPageState) then
    TellLoadingState(FShownPageState);
end;
