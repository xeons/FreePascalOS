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
  The rendered pages the viewer keeps: rasters by page, scale, turn and
  kind (page or thumbnail), within a memory budget. Whatever was used
  longest ago goes first when the budget is passed, never what was used
  in the last paint (Touch). A page that could not be rendered is kept
  as failed (no raster), so it is not asked for again and again.

  Lookups are exact (Find) or, while the page is rendered again at a
  new zoom, any raster of the page at the same turn (FindNearest), to
  show stretched meanwhile.
}
unit PdfViewer.PageCache;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Pdf.Raster,
  PdfViewer.RenderQueue;

type
  TCachedPage = class
  public
    Request: TRenderRequest;
    Raster: TPdfRaster;
    Failed: Boolean;
    LastUse: QWord;
    destructor Destroy; override;
    function Bytes: Int64;
  end;

  TPageCache = class
  private
    FEntries: TList;
    FClock: QWord;
    FBudget: Int64;
    function GetCount: LongInt;
  public
    constructor Create(BudgetBytes: Int64);
    destructor Destroy; override;
    procedure Clear;
    { Takes the job's raster (or its failure). }
    procedure Store(Job: TRenderJob);
    function Find(const Request: TRenderRequest): TCachedPage;
    { A page (not thumbnail) raster of PageIndex at Rotation, the one
      nearest in scale; nil if none. }
    function FindNearest(PageIndex, Rotation: LongInt; Scale: Double): TCachedPage;
    { Marks an entry as used now. }
    procedure Touch(Entry: TCachedPage);
    { Starts a new paint: what is touched from now on is in use. }
    procedure BeginPaint;
    { Lets go of what was used longest ago until within the budget. }
    procedure Trim;
    function UsedBytes: Int64;
    property Count: LongInt read GetCount;
  end;

implementation

const
  { What a failed entry is counted as. }
  FailedBytes = 64;

destructor TCachedPage.Destroy;
begin
  Raster.Free;
  inherited Destroy;
end;

function TCachedPage.Bytes: Int64;
begin
  if Raster = nil then
    Exit(FailedBytes);
  Result := Int64(Raster.Width) * Raster.Height * 4;
end;

constructor TPageCache.Create(BudgetBytes: Int64);
begin
  inherited Create;
  FEntries := TList.Create;
  FBudget := BudgetBytes;
end;

destructor TPageCache.Destroy;
begin
  Clear;
  FEntries.Free;
  inherited Destroy;
end;

function TPageCache.GetCount: LongInt;
begin
  Result := FEntries.Count;
end;

procedure TPageCache.Clear;
var
  Index: LongInt;
begin
  for Index := 0 to FEntries.Count - 1 do
    TCachedPage(FEntries[Index]).Free;
  FEntries.Clear;
end;

procedure TPageCache.Store(Job: TRenderJob);
var
  Entry: TCachedPage;
begin
  Entry := Find(Job.Request);
  if Entry = nil then
  begin
    Entry := TCachedPage.Create;
    Entry.Request := Job.Request;
    FEntries.Add(Entry);
  end;
  Entry.Raster.Free;
  Entry.Raster := Job.Raster;
  Job.Raster := nil;
  Entry.Failed := Entry.Raster = nil;
  Entry.LastUse := FClock;
  Trim;
end;

function TPageCache.Find(const Request: TRenderRequest): TCachedPage;
var
  Index: LongInt;
begin
  for Index := 0 to FEntries.Count - 1 do
    if SameRequest(TCachedPage(FEntries[Index]).Request, Request) then
      Exit(TCachedPage(FEntries[Index]));
  Result := nil;
end;

function TPageCache.FindNearest(PageIndex, Rotation: LongInt; Scale: Double): TCachedPage;
var
  Index: LongInt;
  Entry: TCachedPage;
begin
  Result := nil;
  for Index := 0 to FEntries.Count - 1 do
  begin
    Entry := TCachedPage(FEntries[Index]);
    if (Entry.Request.PageIndex <> PageIndex) or (Entry.Request.Rotation <> Rotation) or
       (Entry.Raster = nil) then
      Continue;
    if (Result = nil) or (Abs(Entry.Request.Scale - Scale) < Abs(Result.Request.Scale - Scale)) then
      Result := Entry;
  end;
end;

procedure TPageCache.BeginPaint;
begin
  Inc(FClock);
end;

procedure TPageCache.Touch(Entry: TCachedPage);
begin
  if Entry <> nil then
    Entry.LastUse := FClock;
end;

function TPageCache.UsedBytes: Int64;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to FEntries.Count - 1 do
    Result := Result + TCachedPage(FEntries[Index]).Bytes;
end;

procedure TPageCache.Trim;
var
  Used: Int64;
  Index, Oldest: LongInt;
begin
  Used := UsedBytes;
  while Used > FBudget do
  begin
    Oldest := -1;
    for Index := 0 to FEntries.Count - 1 do
      if (TCachedPage(FEntries[Index]).LastUse < FClock) and
         ((Oldest < 0) or (TCachedPage(FEntries[Index]).LastUse < TCachedPage(FEntries[Oldest]).LastUse)) then
        Oldest := Index;
    if Oldest < 0 then
      Exit;
    Used := Used - TCachedPage(FEntries[Oldest]).Bytes;
    TCachedPage(FEntries[Oldest]).Free;
    FEntries.Delete(Oldest);
  end;
end;

end.
