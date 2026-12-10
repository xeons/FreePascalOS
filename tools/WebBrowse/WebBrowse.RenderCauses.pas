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
  Why frames lay out and paint while a page loads (webbrowse -p): what
  happened to the document since the frame before - nodes the parser
  or a script inserted, attributes and text a script changed, style
  sheets, images, fonts and frames that arrived, running animations -
  and what each frame then did: a layout, and how much of the viewport
  it painted. Script layouts (a script reading a size) are counted
  apart. The report splits the frames at the load event.
}
unit WebBrowse.RenderCauses;

{$mode objfpc}
{$H+}

interface

uses
  Web.Atoms, Web.Namespaces, Web.Dom, Web.Layout.Resources;

type
  TRenderCause = (causeParserNodes, causeScriptNodes, causeScriptAttributes, causeScriptText,
    causeStyleSheets, causeImages, causeImagePixels, causeFonts, causeFrames, causeAnimations, causeInput);
  TRenderCauses = set of TRenderCause;

  TRenderTotals = record
    Frames: Integer;
    Layouts: Integer;
    LayoutMilliseconds: Double;
    Paints: Integer;
    WholePaints: Integer;
    PaintedViewports: Double;
    PaintMilliseconds: Double;
    { Frames that had each cause, and of those how many laid out and
      painted. }
    WithCause, LaidOutWithCause, PaintedWithCause: array[TRenderCause] of Integer;
    { Layouts outside frames (a script asked for a size). }
    ScriptLayouts: Int64;
  end;

  TRenderCauseLog = class(TDocumentObserver)
  private
    FDocument: TDocument;
    FResources: TDocumentResources;
    FCauses: TRenderCauses;
    FBeforeLoad, FAfterLoad: TRenderTotals;
    FLayoutsAtFrameEnd: Int64;
    procedure ResourcesChanged(Change: TResourceChange);
    procedure Note(Cause: TRenderCause);
    procedure NoteNodes;
  public
    procedure Attach(Document: TDocument; Resources: TDocumentResources);
    procedure Detach;
    procedure NoteInput;
    { A frame ended: what it did since the causes were taken (FrameLayouts:
      the layout phases it ran). }
    procedure FrameDone(Loaded, Animating: Boolean; FrameLayouts: Int64; LayoutMilliseconds: Double;
      PaintedViewports, PaintMilliseconds: Double; WholePaint: Boolean);
    procedure Report;
    procedure TreeMutated(Target: TNode; const Added, Removed: TNodeArray; PreviousSibling, NextSibling: TNode);
      override;
    procedure AttributeChanged(Element: TElement; LocalName: TAtom; NamespaceId: TNamespaceId;
      const OldValue: string; HadValue: Boolean); override;
    procedure CharacterDataChanged(Node: TCharacterData; const OldValue: string); override;
  end;

implementation

uses
  SysUtils, Math, Web.Profiling;

const
  CauseNames: array[TRenderCause] of string = ('parser nodes', 'script nodes', 'script attributes', 'script text',
    'style sheets', 'images', 'image pixels', 'fonts', 'frames', 'animations', 'input');

procedure TRenderCauseLog.Attach(Document: TDocument; Resources: TDocumentResources);
begin
  Detach;
  FDocument := Document;
  FResources := Resources;
  if FDocument <> nil then
    FDocument.AddObserver(Self);
  if FResources <> nil then
    FResources.AddListener(@ResourcesChanged);
  FLayoutsAtFrameEnd := PhaseCount(PhaseLayout);
end;

procedure TRenderCauseLog.Detach;
begin
  if FDocument <> nil then
    FDocument.RemoveObserver(Self);
  if FResources <> nil then
    FResources.RemoveListener(@ResourcesChanged);
  FDocument := nil;
  FResources := nil;
end;

procedure TRenderCauseLog.Note(Cause: TRenderCause);
begin
  Include(FCauses, Cause);
end;

procedure TRenderCauseLog.NoteNodes;
begin
  if CurrentPhase = PhaseHtmlParse then
    Note(causeParserNodes)
  else
    Note(causeScriptNodes);
end;

procedure TRenderCauseLog.NoteInput;
begin
  Note(causeInput);
end;

procedure TRenderCauseLog.ResourcesChanged(Change: TResourceChange);
begin
  case Change of
    rcStyleSheets: Note(causeStyleSheets);
    rcImages: Note(causeImages);
    rcImagePixels: Note(causeImagePixels);
    rcFonts: Note(causeFonts);
    rcFrames: Note(causeFrames);
  end;
end;

procedure TRenderCauseLog.TreeMutated(Target: TNode; const Added, Removed: TNodeArray; PreviousSibling,
  NextSibling: TNode);
begin
  NoteNodes;
end;

procedure TRenderCauseLog.AttributeChanged(Element: TElement; LocalName: TAtom; NamespaceId: TNamespaceId;
  const OldValue: string; HadValue: Boolean);
begin
  if CurrentPhase = PhaseHtmlParse then
    Note(causeParserNodes)
  else
    Note(causeScriptAttributes);
end;

procedure TRenderCauseLog.CharacterDataChanged(Node: TCharacterData; const OldValue: string);
begin
  if CurrentPhase = PhaseHtmlParse then
    Note(causeParserNodes)
  else
    Note(causeScriptText);
end;

procedure AddFrame(var Totals: TRenderTotals; Causes: TRenderCauses; LaidOut: Boolean; LayoutMilliseconds: Double;
  PaintedViewports, PaintMilliseconds: Double; WholePaint: Boolean);
var
  Cause: TRenderCause;
  Painted: Boolean;
begin
  Painted := PaintedViewports > 0;
  Inc(Totals.Frames);
  if LaidOut then
  begin
    Inc(Totals.Layouts);
    Totals.LayoutMilliseconds := Totals.LayoutMilliseconds + LayoutMilliseconds;
  end;
  if Painted then
  begin
    Inc(Totals.Paints);
    if WholePaint then
      Inc(Totals.WholePaints);
    Totals.PaintedViewports := Totals.PaintedViewports + PaintedViewports;
    Totals.PaintMilliseconds := Totals.PaintMilliseconds + PaintMilliseconds;
  end;
  for Cause := Low(TRenderCause) to High(TRenderCause) do
    if Cause in Causes then
    begin
      Inc(Totals.WithCause[Cause]);
      if LaidOut then
        Inc(Totals.LaidOutWithCause[Cause]);
      if Painted then
        Inc(Totals.PaintedWithCause[Cause]);
    end;
end;

procedure TRenderCauseLog.FrameDone(Loaded, Animating: Boolean; FrameLayouts: Int64; LayoutMilliseconds: Double;
  PaintedViewports, PaintMilliseconds: Double; WholePaint: Boolean);
var
  LaidOut: Boolean;
  Layouts: Int64;
  Totals: ^TRenderTotals;
begin
  if Loaded then
    Totals := @FAfterLoad
  else
    Totals := @FBeforeLoad;
  if Animating then
    Note(causeAnimations);
  { Layouts since the frame before ended that this frame did not do. }
  Layouts := PhaseCount(PhaseLayout);
  Inc(Totals^.ScriptLayouts, Layouts - FLayoutsAtFrameEnd - FrameLayouts);
  LaidOut := FrameLayouts > 0;
  FLayoutsAtFrameEnd := Layouts;
  if (FCauses <> []) or LaidOut or (PaintedViewports > 0) then
    AddFrame(Totals^, FCauses, LaidOut, LayoutMilliseconds, PaintedViewports, PaintMilliseconds, WholePaint);
  FCauses := [];
end;

procedure ReportTotals(const Title: string; const Totals: TRenderTotals);
var
  Cause: TRenderCause;
begin
  WriteLn(Format('%s: %d frames with work, %d layouts (%.1f ms), %d layouts for scripts, %d paints ' +
    '(%d whole, %.1f viewports of pixels, %.1f ms)', [Title, Totals.Frames, Totals.Layouts,
    Totals.LayoutMilliseconds, Totals.ScriptLayouts, Totals.Paints, Totals.WholePaints, Totals.PaintedViewports,
    Totals.PaintMilliseconds]));
  for Cause := Low(TRenderCause) to High(TRenderCause) do
    if Totals.WithCause[Cause] > 0 then
      WriteLn(Format('  %-18s %5d frames, %5d laid out, %5d painted', [CauseNames[Cause], Totals.WithCause[Cause],
        Totals.LaidOutWithCause[Cause], Totals.PaintedWithCause[Cause]]));
end;

procedure TRenderCauseLog.Report;
begin
  ReportTotals('frames before the load event', FBeforeLoad);
  ReportTotals('frames after the load event', FAfterLoad);
end;

end.
