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
  Stopping a connection while it is being made: a fetch canceled while
  its host is looked up, its TCP connects race or its TLS handshake runs
  must end at once, not at its timeout (a closed tab waits for its
  fetch threads). The client hands the connector one of these through
  THttpClientSettings.ConnectAbort; the fetch's cancel token aborts it
  from any thread.

  What each step does with it: the lookup's waits look at Canceled
  (CanceledFlag, for libsystem's resolver) between short slices, the
  connect race likewise, and the transport the handshake runs over is
  watched: Abort shuts it down, so a blocked read returns.

  Plain Pascal (the RTL only), checked on the host by tools/HttpTest.
}
unit Http.ConnectAborts;

{$mode objfpc}
{$H+}

interface

uses
  Http.Transports;

const
  { How often a step that waits looks at Canceled. }
  ConnectAbortPollMilliseconds = 50;

type
  THttpConnectAbort = class
  private
    FLock: TRTLCriticalSection;
    FCanceled: Boolean;
    FWatched: THttpTransport;
    function GetCanceledFlag: PBoolean;
  public
    constructor Create;
    destructor Destroy; override;
    { From any thread: Canceled turns true and a watched transport is
      shut down. }
    procedure Abort;
    function Canceled: Boolean;
    { The transport a handshake is running over (until Unwatch; it must
      not be freed while watched). Watching after Abort shuts it down at
      once. }
    procedure Watch(Transport: THttpTransport);
    procedure Unwatch;
    { For waits below libhttp (the resolver): true once aborted. }
    property CanceledFlag: PBoolean read GetCanceledFlag;
  end;

{ Whether Abort (nil: none) was aborted. }
function ConnectAborted(Abort: THttpConnectAbort): Boolean;

implementation

constructor THttpConnectAbort.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
end;

destructor THttpConnectAbort.Destroy;
begin
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure THttpConnectAbort.Abort;
begin
  EnterCriticalSection(FLock);
  try
    FCanceled := True;
    if FWatched <> nil then
      FWatched.Shutdown;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function THttpConnectAbort.Canceled: Boolean;
begin
  Result := PBoolean(@FCanceled)^;
  ReadBarrier;
end;

function THttpConnectAbort.GetCanceledFlag: PBoolean;
begin
  Result := @FCanceled;
end;

procedure THttpConnectAbort.Watch(Transport: THttpTransport);
begin
  EnterCriticalSection(FLock);
  try
    FWatched := Transport;
    if FCanceled and (Transport <> nil) then
      Transport.Shutdown;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure THttpConnectAbort.Unwatch;
begin
  EnterCriticalSection(FLock);
  FWatched := nil;
  LeaveCriticalSection(FLock);
end;

function ConnectAborted(Abort: THttpConnectAbort): Boolean;
begin
  Result := (Abort <> nil) and Abort.Canceled;
end;

end.
