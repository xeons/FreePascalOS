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
  The Web Locks API's lock manager (Web Locks API 3): for each origin,
  the held locks and the lock request queue of each name. It lives in
  the storage service (Web.IndexedDb.Service), which every process of
  the browser reaches, so an origin's locks are the same in all its
  windows and workers. A request is granted when it is the first of its
  name's queue and, exclusive, no lock of the name is held or, shared,
  no exclusive one is; steal releases the name's held locks first.
  Grants and steals are told through the events (the service turns them
  into notices for the client). A client that goes loses its locks and
  requests, and what waited behind them is granted.
}
unit Web.Locks;

{$mode objfpc}
{$H+}

interface

uses
  Classes;

type
  TLockMode = (lmExclusive, lmShared);

  { A held lock or a waiting request. Name and ClientId are the page's
    UTF-16 bytes, as it sent them. }
  TLockEntry = class
  public
    Client: TObject;
    Token: LongWord;
    Origin: string;
    Name: RawByteString;
    Mode: TLockMode;
    ClientId: RawByteString;
  end;

  TLockEvent = procedure(Entry: TLockEntry) of object;

  TLockRequestOutcome = (lroQueued, lroNotAvailable);

  TLockManager = class
  private
    FHeld: TFPList;
    FQueue: TFPList;
    FOnGranted: TLockEvent;
    FOnStolen: TLockEvent;
    function FirstQueued(const Origin: string; const Name: RawByteString): TLockEntry;
    function Grantable(Entry: TLockEntry; AlreadyQueued: Boolean): Boolean;
    procedure ProcessQueue(const Origin: string; const Name: RawByteString);
  public
    constructor Create;
    destructor Destroy; override;
    { Takes Entry. Grants (OnGranted, perhaps at once) come later for a
      queued request; a request with IfAvailable that cannot be granted
      now is dropped (lroNotAvailable). }
    function Request(Entry: TLockEntry; IfAvailable, Steal: Boolean): TLockRequestOutcome;
    { The client's held lock of Token is released. }
    procedure Release(Client: TObject; Token: LongWord);
    { The client's queued request of Token is taken out (False: it is
      not queued: granted already, or unknown). }
    function Abort(Client: TObject; Token: LongWord): Boolean;
    { Everything of the client goes. }
    procedure ClientClosed(Client: TObject);
    { The origin's held locks and requests, in grant and queue order. }
    procedure Snapshot(const Origin: string; Held, Pending: TFPList);
    property OnGranted: TLockEvent read FOnGranted write FOnGranted;
    property OnStolen: TLockEvent read FOnStolen write FOnStolen;
  end;

implementation

constructor TLockManager.Create;
begin
  inherited Create;
  FHeld := TFPList.Create;
  FQueue := TFPList.Create;
end;

destructor TLockManager.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FHeld.Count - 1 do
    TLockEntry(FHeld[Index]).Free;
  for Index := 0 to FQueue.Count - 1 do
    TLockEntry(FQueue[Index]).Free;
  FHeld.Free;
  FQueue.Free;
  inherited Destroy;
end;

function TLockManager.FirstQueued(const Origin: string; const Name: RawByteString): TLockEntry;
var
  Index: Integer;
  Entry: TLockEntry;
begin
  for Index := 0 to FQueue.Count - 1 do
  begin
    Entry := TLockEntry(FQueue[Index]);
    if (Entry.Origin = Origin) and (Entry.Name = Name) then
      Exit(Entry);
  end;
  Result := nil;
end;

function TLockManager.Grantable(Entry: TLockEntry; AlreadyQueued: Boolean): Boolean;
var
  Index: Integer;
  Held: TLockEntry;
  First: TLockEntry;
begin
  First := FirstQueued(Entry.Origin, Entry.Name);
  if AlreadyQueued then
  begin
    if First <> Entry then
      Exit(False);
  end
  else if First <> nil then
    Exit(False);
  for Index := 0 to FHeld.Count - 1 do
  begin
    Held := TLockEntry(FHeld[Index]);
    if (Held.Origin <> Entry.Origin) or (Held.Name <> Entry.Name) then
      Continue;
    if (Entry.Mode = lmExclusive) or (Held.Mode = lmExclusive) then
      Exit(False);
  end;
  Result := True;
end;

procedure TLockManager.ProcessQueue(const Origin: string; const Name: RawByteString);
var
  Entry: TLockEntry;
begin
  repeat
    Entry := FirstQueued(Origin, Name);
    if (Entry = nil) or not Grantable(Entry, True) then
      Exit;
    FQueue.Remove(Entry);
    FHeld.Add(Entry);
    if Assigned(FOnGranted) then
      FOnGranted(Entry);
  until False;
end;

function TLockManager.Request(Entry: TLockEntry; IfAvailable, Steal: Boolean): TLockRequestOutcome;
var
  Index: Integer;
  Held: TLockEntry;
begin
  Result := lroQueued;
  if Steal then
  begin
    for Index := FHeld.Count - 1 downto 0 do
    begin
      Held := TLockEntry(FHeld[Index]);
      if (Held.Origin <> Entry.Origin) or (Held.Name <> Entry.Name) then
        Continue;
      FHeld.Delete(Index);
      if Assigned(FOnStolen) then
        FOnStolen(Held);
      Held.Free;
    end;
    FQueue.Insert(0, Entry);
  end
  else if IfAvailable and not Grantable(Entry, False) then
  begin
    Entry.Free;
    Exit(lroNotAvailable);
  end
  else
    FQueue.Add(Entry);
  ProcessQueue(Entry.Origin, Entry.Name);
end;

procedure TLockManager.Release(Client: TObject; Token: LongWord);
var
  Index: Integer;
  Entry: TLockEntry;
  Origin: string;
  Name: RawByteString;
begin
  for Index := 0 to FHeld.Count - 1 do
  begin
    Entry := TLockEntry(FHeld[Index]);
    if (Entry.Client <> Client) or (Entry.Token <> Token) then
      Continue;
    Origin := Entry.Origin;
    Name := Entry.Name;
    FHeld.Delete(Index);
    Entry.Free;
    ProcessQueue(Origin, Name);
    Exit;
  end;
end;

function TLockManager.Abort(Client: TObject; Token: LongWord): Boolean;
var
  Index: Integer;
  Entry: TLockEntry;
  Origin: string;
  Name: RawByteString;
begin
  for Index := 0 to FQueue.Count - 1 do
  begin
    Entry := TLockEntry(FQueue[Index]);
    if (Entry.Client <> Client) or (Entry.Token <> Token) then
      Continue;
    Origin := Entry.Origin;
    Name := Entry.Name;
    FQueue.Delete(Index);
    Entry.Free;
    ProcessQueue(Origin, Name);
    Exit(True);
  end;
  Result := False;
end;

procedure TLockManager.ClientClosed(Client: TObject);
var
  Index: Integer;
  Entry: TLockEntry;
  Affected: TFPList;
begin
  { The names to look at again (an entry of each, kept until the end). }
  Affected := TFPList.Create;
  try
    for Index := FQueue.Count - 1 downto 0 do
      if TLockEntry(FQueue[Index]).Client = Client then
      begin
        Affected.Add(FQueue[Index]);
        FQueue.Delete(Index);
      end;
    for Index := FHeld.Count - 1 downto 0 do
      if TLockEntry(FHeld[Index]).Client = Client then
      begin
        Affected.Add(FHeld[Index]);
        FHeld.Delete(Index);
      end;
    for Index := 0 to Affected.Count - 1 do
    begin
      Entry := TLockEntry(Affected[Index]);
      ProcessQueue(Entry.Origin, Entry.Name);
    end;
  finally
    for Index := 0 to Affected.Count - 1 do
      TLockEntry(Affected[Index]).Free;
    Affected.Free;
  end;
end;

procedure TLockManager.Snapshot(const Origin: string; Held, Pending: TFPList);
var
  Index: Integer;
begin
  for Index := 0 to FHeld.Count - 1 do
    if TLockEntry(FHeld[Index]).Origin = Origin then
      Held.Add(FHeld[Index]);
  for Index := 0 to FQueue.Count - 1 do
    if TLockEntry(FQueue[Index]).Origin = Origin then
      Pending.Add(FQueue[Index]);
end;

end.
