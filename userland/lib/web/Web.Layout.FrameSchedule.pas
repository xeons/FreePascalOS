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
  Whether a renderer's frame lays the document out (and paints it), as
  a browser decides while a page loads:

  - Render-blocking (HTML "render-blocked"): while style sheets the
    parser met before the body are loading, or the body has not begun,
    nothing is laid out or painted: the page appears styled rather than
    flashing unstyled text first (Firefox starts layout once such sheets
    are in, and keeps showing the previous page meanwhile). Past
    RenderBlockingLimit after the document began, it is shown anyway: a
    slow sheet does not keep the page blank.
  - Parser batches: while the parser runs, what it inserted is laid out
    at most every ParserBatchInterval (Firefox's content sink notifies
    layout about every 120 ms), not at every frame; anything else (a
    script's change, a style sheet, an image, an animation, a scroll)
    lays out at the next frame. Scripts see the DOM at once either way,
    and a script asking for geometry lays out then.

  The times are milliseconds of any steady clock the owner keeps.
}
unit Web.Layout.FrameSchedule;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom, Web.Layout.Document;

const
  RenderBlockingLimit = 3000;
  ParserBatchInterval = 120;

type
  TFrameSchedule = class
  private
    FStarted: Double;
    FLastLayout: Double;
    FLaidOut: Boolean;
  public
    { A new document began at Now. }
    procedure Start(Now: Double);
    { Nothing of the document may be laid out or painted yet. }
    function RenderBlocked(Document: TDocument; Now: Double): Boolean;
    { Whether this frame lays out what is due. }
    function MayLayOut(Layout: TDocumentLayout; Now: Double): Boolean;
    { The frame laid out. }
    procedure LaidOut(Now: Double);
    { When to look again after MayLayOut said no (milliseconds). }
    function WaitMilliseconds(Layout: TDocumentLayout; Now: Double): Double;
    { Whether a layout ever ran for this document. }
    property HasLaidOut: Boolean read FLaidOut;
  end;

implementation

uses
  Math;

procedure TFrameSchedule.Start(Now: Double);
begin
  FStarted := Now;
  FLastLayout := Now;
  FLaidOut := False;
end;

function TFrameSchedule.RenderBlocked(Document: TDocument; Now: Double): Boolean;
begin
  if (Document = nil) or (Now - FStarted >= RenderBlockingLimit) then
    Exit(False);
  Result := (Document.RenderBlockingCount > 0) or
    (Document.IsHtmlDocument and (Document.ReadyState = ReadyStateLoading) and (Document.Body = nil));
end;

function TFrameSchedule.MayLayOut(Layout: TDocumentLayout; Now: Double): Boolean;
begin
  if Layout = nil then
    Exit(False);
  if RenderBlocked(Layout.Document, Now) then
    Exit(False);
  Result := not (FLaidOut and Layout.DueOnlyToParser and (Layout.Document.ReadyState = ReadyStateLoading) and
    (Now - FLastLayout < ParserBatchInterval));
end;

procedure TFrameSchedule.LaidOut(Now: Double);
begin
  FLastLayout := Now;
  FLaidOut := True;
end;

function TFrameSchedule.WaitMilliseconds(Layout: TDocumentLayout; Now: Double): Double;
begin
  if (Layout <> nil) and RenderBlocked(Layout.Document, Now) then
    { The sheet's arrival asks for a frame itself; this is the limit. }
    Result := Max(1, Min(100, RenderBlockingLimit - (Now - FStarted)))
  else
    Result := Max(1, ParserBatchInterval - (Now - FLastLayout));
end;

end.
