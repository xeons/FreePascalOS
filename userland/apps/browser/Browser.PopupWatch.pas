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

{
  uBO's popup candidates (its tab.js): a tab or window a page opened is
  watched with its opener for ten seconds. Each time either goes to
  another address the pair is judged again and the ten seconds start
  over: the opener against "$popunder" filters (a pop-under: the page
  that opened the window turns into the advertisement, the content it
  promised in the new window), the new page against "$popup" filters.
  A blocked opener or pop-up is closed; the watch ends then, or when the
  time runs out, or when either view goes.

  Judgments wait for a short timer: a view is not closed from inside its
  own event.
}
unit Browser.PopupWatch;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Timers,
  WebView.Control;

type
  TCloseViewEvent = procedure(View: TWebView) of object;

  TPopupCandidate = record
    Opener: TWebView;
    Popup: TWebView;
    { The pop-up's address when last judged. }
    PopupUrl: string;
    { GetTickCount64 when the watch ends. }
    Expires: QWord;
    OpenerMoved: Boolean;
    PopupMoved: Boolean;
  end;

  TPopupWatch = class
  private
    FCandidates: array of TPopupCandidate;
    FTimer: TTimer;
    FOnCloseView: TCloseViewEvent;
    procedure TimerFired(Sender: TTimer);
    procedure Remove(Index: Integer);
    procedure Judge;
  public
    constructor Create;
    destructor Destroy; override;
    { A page in Opener opened Popup (a new tab or window) for Url. }
    procedure PopupOpened(Opener, Popup: TWebView; const Url: string);
    { View went to another address. }
    procedure LocationChanged(View: TWebView);
    procedure ViewGone(View: TWebView);
    function Watching(View: TWebView): Boolean;
    property OnCloseView: TCloseViewEvent read FOnCloseView write FOnCloseView;
  end;

const
  PopupWatchMilliseconds = 10000;

{ The browser's watch (made on first use). }
function PopupWatch: TPopupWatch;

implementation

uses
  WebView.ContentBlocking;

const
  JudgeDelayMilliseconds = 50;

var
  TheWatch: TPopupWatch;

function PopupWatch: TPopupWatch;
begin
  if TheWatch = nil then
    TheWatch := TPopupWatch.Create;
  Result := TheWatch;
end;

constructor TPopupWatch.Create;
begin
  inherited Create;
  FTimer := TTimer.Create;
  FTimer.Interval := JudgeDelayMilliseconds;
  FTimer.OnTimer := @TimerFired;
  FTimer.Enabled := False;
end;

destructor TPopupWatch.Destroy;
begin
  FTimer.Free;
  inherited Destroy;
end;

procedure TPopupWatch.PopupOpened(Opener, Popup: TWebView; const Url: string);
begin
  if (Opener = nil) or (Popup = nil) or (Opener = Popup) then
    Exit;
  SetLength(FCandidates, Length(FCandidates) + 1);
  FCandidates[High(FCandidates)] := Default(TPopupCandidate);
  FCandidates[High(FCandidates)].Opener := Opener;
  FCandidates[High(FCandidates)].Popup := Popup;
  FCandidates[High(FCandidates)].PopupUrl := Url;
  FCandidates[High(FCandidates)].Expires := GetTickCount64 + PopupWatchMilliseconds;
end;

procedure TPopupWatch.LocationChanged(View: TWebView);
var
  Index: Integer;
  Any: Boolean;
begin
  Any := False;
  for Index := 0 to High(FCandidates) do
  begin
    if FCandidates[Index].Opener = View then
      FCandidates[Index].OpenerMoved := True
    else if FCandidates[Index].Popup = View then
    begin
      { Its first address is the one the opener asked for (judged then). }
      if View.Url = FCandidates[Index].PopupUrl then
        Continue;
      FCandidates[Index].PopupUrl := View.Url;
      FCandidates[Index].PopupMoved := True;
    end
    else
      Continue;
    Any := True;
  end;
  if Any then
    FTimer.Enabled := True;
end;

procedure TPopupWatch.Remove(Index: Integer);
begin
  if Index < High(FCandidates) then
    FCandidates[Index] := FCandidates[High(FCandidates)];
  SetLength(FCandidates, Length(FCandidates) - 1);
end;

procedure TPopupWatch.ViewGone(View: TWebView);
var
  Index: Integer;
begin
  for Index := High(FCandidates) downto 0 do
    if (FCandidates[Index].Opener = View) or (FCandidates[Index].Popup = View) then
      Remove(Index);
end;

function TPopupWatch.Watching(View: TWebView): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to High(FCandidates) do
    if (FCandidates[Index].Opener = View) or (FCandidates[Index].Popup = View) then
      Exit(True);
end;

procedure TPopupWatch.Judge;
var
  Index: Integer;
  Now: QWord;
  Candidate: TPopupCandidate;
  Doomed: TWebView;
begin
  Now := GetTickCount64;
  Index := High(FCandidates);
  while Index >= 0 do
  begin
    if Index > High(FCandidates) then
    begin
      Index := High(FCandidates);
      Continue;
    end;
    Candidate := FCandidates[Index];
    if Now >= Candidate.Expires then
    begin
      Remove(Index);
      Dec(Index);
      Continue;
    end;
    Doomed := nil;
    if (Candidate.OpenerMoved or Candidate.PopupMoved) and (ContentBlocker <> nil) then
    begin
      if Candidate.PopupMoved and ContentBlocker.JudgePopup(Candidate.Popup.Url, Candidate.Opener.Url) then
        Doomed := Candidate.Popup
      else if Candidate.OpenerMoved and ContentBlocker.JudgePopunder(Candidate.Opener.Url, Candidate.Popup.Url) then
        Doomed := Candidate.Opener;
      FCandidates[Index].OpenerMoved := False;
      FCandidates[Index].PopupMoved := False;
      FCandidates[Index].Expires := Now + PopupWatchMilliseconds;
    end;
    if Doomed <> nil then
    begin
      { Closing tells ViewGone, which takes this and any other pair of
        the view out. }
      Remove(Index);
      ViewGone(Doomed);
      if Assigned(FOnCloseView) then
        FOnCloseView(Doomed);
    end;
    Dec(Index);
  end;
end;

procedure TPopupWatch.TimerFired(Sender: TTimer);
var
  Index: Integer;
  Pending: Boolean;
begin
  FTimer.Enabled := False;
  Judge;
  Pending := False;
  for Index := 0 to High(FCandidates) do
    if FCandidates[Index].OpenerMoved or FCandidates[Index].PopupMoved then
      Pending := True;
  if Pending then
    FTimer.Enabled := True;
end;

finalization
  FreeAndNil(TheWatch);

end.
