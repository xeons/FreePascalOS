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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3 (contentscript-extra.js: ProceduralFilterer;
  contentscript.js: domWatcher).
}

{
  The content blocker in a page, from the moment its script context is
  ready (before the parser makes anything, so before any page script):

  - Scriptlets: the page's "##+js()" calls run in its realm first. A
    frame without a URL of its own (about:blank) takes its parent's.
  - Procedural filters: run once the page has nodes, and again after
    the DOM changes (nodes added or removed; attributes too when a
    filter has ":watch-attr()"), at most once a frame: the changes are
    gathered and the filters run in a task 16 ms on (uBO batches the
    same way), so a change costs no layout, and nothing asks for a
    frame (an animation frame callback would have every frame painted
    on a page that keeps changing). Picked elements
    are hidden through attributes (WebView.ProceduralHiding); ones no
    longer picked are shown again. A filter that has cost more than its
    budget (uBO: 200 ms, regained at 50 ms per 2 s; disabled under
    -500 ms) stops.
  - The logger: while events have a sink, each scriptlet run, each
    procedural filter the first time it picks something, and each of
    the site's own hiding filters the first time it matches (checked at
    most once a second, in the same task) are reported as applied.
}
unit WebView.ContentBlocking.Pages;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom,
  Web.Atoms,
  Web.Namespaces,
  Web.Bindings.Context,
  Web.EventLoop.Tasks,
  Web.Navigation.Windows,
  WebView.ProceduralCompiler,
  WebView.ProceduralSelectors;

type
  TPageFilterer = class;

  TPageEnvironment = class(TProceduralEnvironment)
  private
    FContext: TBindingContext;
  public
    constructor Create(Context: TBindingContext);
    function ComputedValue(Element: TElement; const Prop, Pseudo: string): string; override;
    function MediaMatches(const Query: string): Boolean; override;
    function PathAndQuery: string; override;
    function PropertyValue(Element: TElement; const Path: string; out Value: string): Boolean; override;
  end;

  TFilterRunTask = class(TWebTask)
  private
    FFilterer: TPageFilterer;
  public
    procedure Run; override;
  end;

  TFilterBudget = record
    Budget: Int64;
    LastAllowance: QWord;
  end;

  { The procedural filters of one document. }
  TPageFilterer = class(TDocumentObserver)
  private
    FContext: TBindingContext;
    FDocument: TDocument;
    FWindow: TWebWindow;
    FEnvironment: TPageEnvironment;
    FSelectors: array of TProceduralSelector;
    FBudgets: array of TFilterBudget;
    FStyled: TNodeArray;
    FWatchAttributes: Boolean;
    FTaskHandle: QWord;
    FApplying: Boolean;
    { For the logger: the page's address, the filters as written, what
      was reported, and the site's hiding selectors still unseen. }
    FPageUrl: string;
    FRawFilters: array of string;
    FReported: array of Boolean;
    FUnseenHiding: array of TProceduralSelector;
    FUnseenHidingText: array of string;
    FLastHidingCheck: QWord;
    procedure ReportHidingSeen;
    procedure Schedule;
    procedure Unstyle(const Previous: TNodeArray);
    procedure Style(const Nodes: TNodeArray; const Token: string; var Styled: TNodeArray; var Count: Integer);
  public
    constructor Create(Context: TBindingContext; Window: TWebWindow; const PageUrl: string;
      const Procedural, Hide: array of string);
    destructor Destroy; override;
    { Runs every filter now. }
    procedure Run;
    procedure TreeMutated(Target: TNode; const Added, Removed: TNodeArray; PreviousSibling, NextSibling: TNode);
      override;
    procedure AttributeChanged(Element: TElement; LocalName: TAtom; NamespaceId: TNamespaceId;
      const OldValue: string; HadValue: Boolean); override;
    property Context: TBindingContext read FContext;
  end;

{ Chains the page hook (Web.Script.PageScripting.PageContextStartedHook);
  done when the unit starts (it does nothing while ContentBlocker is
  nil). }
procedure InstallPageFilters;

var
  { Totals for the costs report: runs of a page's procedural filters,
    and the milliseconds they took; scriptlet code put in pages. }
  ProceduralRunCount: Int64;
  ProceduralRunMilliseconds: Int64;
  ScriptletInjectionCount: Int64;

implementation

uses
  Classes,
  Math,
  Js.Values,
  Css.MediaQueries,
  Web.ScriptEnvironment,
  Web.Script.PageScripting,
  Web.Script.IsolatedWorlds,
  ContentBlocking.Scriptlets,
  ContentBlocking.CosmeticMatcher,
  ContentBlocking.Hostnames,
  ContentBlocking.Events,
  WebView.ProceduralHiding,
  WebView.ContentBlocking;

const
  BudgetMilliseconds = 200;
  BatchMilliseconds = 16;
  { The logger's look at the site's hiding filters. }
  HidingCheckMilliseconds = 1000;
  MaximumWatchedHiding = 256;

var
  PreviousContextStarted: TPageContextStartedHook;
  Installed: Boolean;
  Filterers: TList;

constructor TPageEnvironment.Create(Context: TBindingContext);
begin
  inherited Create;
  FContext := Context;
end;

function TPageEnvironment.PropertyValue(Element: TElement; const Path: string; out Value: string): Boolean;
var
  Names: TStringArray;
  Current: TJsValue;
  Index: Integer;
begin
  Value := '';
  if (FContext = nil) or (FContext.Engine = nil) or (Path = '') then
    Exit(False);
  Names := Path.Split(['.']);
  try
    { The page's own getters run, as they do for uBO. }
    Current := FContext.WrapNode(Element);
    for Index := 0 to High(Names) do
    begin
      if (Current = JsUndefined) or (Current = JsNull) then
        Exit(False);
      Current := FContext.Engine.GetProperty(Current, Names[Index]);
    end;
    if Current = JsUndefined then
      Exit(False);
    Value := FContext.Engine.ToText(Current);
    Result := True;
  except
    on Exception do
      Result := False;
  end;
end;

function TPageEnvironment.ComputedValue(Element: TElement; const Prop, Pseudo: string): string;
begin
  Result := '';
  if (FContext.Environment <> nil) and (FContext.Environment.Layout <> nil) then
    Result := FContext.Environment.Layout.ComputedValue(Element, Prop, Pseudo);
end;

function TPageEnvironment.MediaMatches(const Query: string): Boolean;
var
  List: TCssMediaQueryList;
begin
  Result := False;
  if FContext.Environment = nil then
    Exit;
  List := ParseMediaQueryText(Query);
  if List = nil then
    Exit;
  try
    Result := List.Matches(FContext.Environment.MediaEnvironment);
  finally
    List.Free;
  end;
end;

function TPageEnvironment.PathAndQuery: string;
begin
  Result := PathAndQueryOfUrl(FContext.Document.Url);
end;

procedure TFilterRunTask.Run;
begin
  if (Filterers <> nil) and (Filterers.IndexOf(FFilterer) >= 0) then
  begin
    FFilterer.FTaskHandle := 0;
    FFilterer.Run;
  end;
end;

constructor TPageFilterer.Create(Context: TBindingContext; Window: TWebWindow; const PageUrl: string;
  const Procedural, Hide: array of string);
var
  Index, Count: Integer;
  Selector: TProceduralSelector;
begin
  inherited Create;
  FContext := Context;
  FDocument := Context.Document;
  FWindow := Window;
  FPageUrl := PageUrl;
  FEnvironment := TPageEnvironment.Create(Context);
  Count := 0;
  SetLength(FSelectors, Length(Procedural));
  SetLength(FRawFilters, Length(Procedural));
  for Index := 0 to High(Procedural) do
  begin
    Selector := CompileProceduralSelector(Procedural[Index]);
    if Selector = nil then
      Continue;
    FSelectors[Count] := Selector;
    FRawFilters[Count] := Procedural[Index];
    if Selector.WatchesAttributes then
      FWatchAttributes := True;
    Inc(Count);
  end;
  SetLength(FSelectors, Count);
  SetLength(FRawFilters, Count);
  SetLength(FReported, Count);
  { The site's hiding selectors, for the logger (a bounded number). }
  if (ContentBlocker <> nil) and (ContentBlocker.EventSink <> nil) then
    for Index := 0 to Min(High(Hide), MaximumWatchedHiding - 1) do
    begin
      Selector := CompileProceduralSelector(Hide[Index]);
      if Selector = nil then
        Continue;
      Insert(Selector, FUnseenHiding, Length(FUnseenHiding));
      Insert(Hide[Index], FUnseenHidingText, Length(FUnseenHidingText));
    end;
  SetLength(FBudgets, Count);
  for Index := 0 to Count - 1 do
  begin
    FBudgets[Index].Budget := BudgetMilliseconds;
    FBudgets[Index].LastAllowance := GetTickCount64;
  end;
  FDocument.AddObserver(Self);
  Filterers.Add(Self);
  Schedule;
end;

destructor TPageFilterer.Destroy;
var
  Index: Integer;
begin
  Filterers.Remove(Self);
  if (FTaskHandle <> 0) and (FWindow <> nil) and (FWindow.Loop <> nil) then
    FWindow.Loop.CancelScheduledTask(FTaskHandle);
  if FDocument <> nil then
    FDocument.RemoveObserver(Self);
  for Index := 0 to High(FSelectors) do
    FSelectors[Index].Free;
  for Index := 0 to High(FUnseenHiding) do
    FUnseenHiding[Index].Free;
  FEnvironment.Free;
  inherited Destroy;
end;

procedure TPageFilterer.Schedule;
var
  Task: TFilterRunTask;
begin
  if (FTaskHandle <> 0) or (FWindow = nil) or (FWindow.Loop = nil) or
     ((Length(FSelectors) = 0) and (Length(FUnseenHiding) = 0)) then
    Exit;
  Task := TFilterRunTask.Create;
  Task.FFilterer := Self;
  Task.Source := TaskSourceDomManipulation;
  Task.Group := FDocument;
  FTaskHandle := FWindow.Loop.ScheduleTask(Task, BatchMilliseconds);
end;

procedure TPageFilterer.TreeMutated(Target: TNode; const Added, Removed: TNodeArray; PreviousSibling,
  NextSibling: TNode);
begin
  if not FApplying and ((Length(Added) > 0) or (Length(Removed) > 0)) then
    Schedule;
end;

procedure TPageFilterer.AttributeChanged(Element: TElement; LocalName: TAtom; NamespaceId: TNamespaceId;
  const OldValue: string; HadValue: Boolean);
begin
  if FWatchAttributes and not FApplying then
    Schedule;
end;

function Contains(const Nodes: TNodeArray; Count: Integer; Node: TNode): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if Nodes[Index] = Node then
      Exit(True);
  Result := False;
end;

procedure TPageFilterer.Style(const Nodes: TNodeArray; const Token: string; var Styled: TNodeArray;
  var Count: Integer);
var
  Index: Integer;
  Element: TElement;
begin
  for Index := 0 to High(Nodes) do
  begin
    if not (Nodes[Index] is TElement) then
      Continue;
    Element := TElement(Nodes[Index]);
    if not Element.HasAttribute(MasterToken) then
      Element.SetAttribute(MasterToken, '');
    if not Element.HasAttribute(Token) then
      Element.SetAttribute(Token, '');
    if not Contains(Styled, Count, Element) then
    begin
      if Count = Length(Styled) then
        SetLength(Styled, Count * 2 + 8);
      Styled[Count] := Element;
      Inc(Count);
    end;
  end;
end;

procedure TPageFilterer.Unstyle(const Previous: TNodeArray);
var
  Index: Integer;
begin
  for Index := 0 to High(Previous) do
    if not Contains(FStyled, Length(FStyled), Previous[Index]) and (Previous[Index] is TElement) then
      TElement(Previous[Index]).RemoveAttribute(MasterToken);
end;

procedure TPageFilterer.Run;
var
  Index, Count: Integer;
  Previous, Nodes, Styled: TNodeArray;
  Started, Now, Spent: QWord;
  Allowance: Int64;
  Selector: TProceduralSelector;
begin
  if FDocument = nil then
    Exit;
  Started := GetTickCount64;
  FApplying := True;
  try
    Previous := FStyled;
    Styled := nil;
    Count := 0;
    for Index := 0 to High(FSelectors) do
    begin
      Now := GetTickCount64;
      Allowance := Int64(Now - FBudgets[Index].LastAllowance) div 2000;
      if Allowance >= 1 then
      begin
        Inc(FBudgets[Index].Budget, Allowance * 50);
        if FBudgets[Index].Budget > BudgetMilliseconds then
          FBudgets[Index].Budget := BudgetMilliseconds;
        FBudgets[Index].LastAllowance := Now;
      end;
      if FBudgets[Index].Budget <= 0 then
        Continue;
      Selector := FSelectors[Index];
      try
        Nodes := ExecProceduralSelector(Selector, FDocument, FEnvironment);
      except
        Nodes := nil;
      end;
      Spent := GetTickCount64 - Now;
      Dec(FBudgets[Index].Budget, Int64(Spent));
      if FBudgets[Index].Budget < -500 then
        FBudgets[Index].Budget := -$7FFFFFFF;
      if Length(Nodes) = 0 then
        Continue;
      if not FReported[Index] and (ContentBlocker <> nil) then
      begin
        FReported[Index] := True;
        ContentBlocker.ReportApplied(EventProcedural, FPageUrl, '##' + FRawFilters[Index]);
      end;
      case Selector.Action of
        ActionHide:
          Style(Nodes, StyleToken(HideStyle), Styled, Count);
        ActionStyle:
          Style(Nodes, StyleToken(Selector.ActionText), Styled, Count);
      else
        ApplyRemovalAction(Selector, Nodes);
      end;
    end;
    FStyled := Copy(Styled, 0, Count);
    Unstyle(Previous);
    if (Length(FUnseenHiding) > 0) and (GetTickCount64 - FLastHidingCheck >= HidingCheckMilliseconds) then
      ReportHidingSeen;
  finally
    FApplying := False;
  end;
  Inc(ProceduralRunCount);
  Inc(ProceduralRunMilliseconds, Int64(GetTickCount64 - Started));
end;

procedure TPageFilterer.ReportHidingSeen;
var
  Index, Kept: Integer;
  Nodes: TNodeArray;
begin
  FLastHidingCheck := GetTickCount64;
  Kept := 0;
  for Index := 0 to High(FUnseenHiding) do
  begin
    try
      Nodes := ExecProceduralSelector(FUnseenHiding[Index], FDocument, FEnvironment);
    except
      Nodes := nil;
    end;
    if Length(Nodes) > 0 then
    begin
      if ContentBlocker <> nil then
        ContentBlocker.ReportApplied(EventCosmetic, FPageUrl, '##' + FUnseenHidingText[Index]);
      FUnseenHiding[Index].Free;
      Continue;
    end;
    FUnseenHiding[Kept] := FUnseenHiding[Index];
    FUnseenHidingText[Kept] := FUnseenHidingText[Index];
    Inc(Kept);
  end;
  SetLength(FUnseenHiding, Kept);
  SetLength(FUnseenHidingText, Kept);
end;

{ The URL whose filters a document takes: its own, or (about:blank,
  srcdoc) its parent's. }
function IsWebUrl(const Url: string): Boolean;
begin
  Result := (Copy(Url, 1, 7) = 'http://') or (Copy(Url, 1, 8) = 'https://');
end;

{ The address filters go by: the document's, or its nearest http(s)
  ancestor's (about:blank and srcdoc frames); Source is the context
  that gave it. }
function FilterUrlOf(Context: TBindingContext; out Source: TBindingContext): string;
begin
  Result := '';
  Source := nil;
  while Context <> nil do
  begin
    if Context.Document <> nil then
    begin
      Result := Context.Document.Url;
      Source := Context;
      if IsWebUrl(Result) then
        Exit;
    end;
    Context := Context.ParentContext;
  end;
end;

function FilterUrlOf(Context: TBindingContext): string;
var
  Source: TBindingContext;
begin
  Result := FilterUrlOf(Context, Source);
end;

{ The hostnames of the http(s) pages above Source, nearest first (those
  in this content process). }
function AncestorHostnamesOf(Source: TBindingContext): TStringArray;
var
  Context: TBindingContext;
begin
  Result := nil;
  if Source = nil then
    Exit;
  Context := Source.ParentContext;
  while Context <> nil do
  begin
    if (Context.Document <> nil) and IsWebUrl(Context.Document.Url) then
      Insert(HostnameFromUrl(Context.Document.Url), Result, Length(Result));
    Context := Context.ParentContext;
  end;
end;

{ The topmost http(s) page above and including Source in this content
  process: the tab's page, whose trust (uBO's pageStore.isTrusted, by
  the tab's URL) covers its frames too. }
function TopPageUrlOf(Source: TBindingContext): string;
var
  Context: TBindingContext;
begin
  Result := '';
  Context := Source;
  while Context <> nil do
  begin
    if (Context.Document <> nil) and IsWebUrl(Context.Document.Url) then
      Result := Context.Document.Url;
    Context := Context.ParentContext;
  end;
end;

procedure RunScriptlets(Context: TBindingContext; const Code: string);
var
  Value: TJsValue;
  ErrorText: string;
begin
  Context.EnterScript;
  try
    { The page's scriptlets are one script: one that does not compile
      stops all of them, which nothing else would show. }
    if not Context.Engine.TryEvaluate(Code, '<content blocker>', Value, ErrorText) then
      WriteLn(StdErr, '[content blocker] the scriptlets of ', Context.Document.Url, ' failed: ', ErrorText);
  finally
    Context.LeaveScript;
  end;
  Inc(ScriptletInjectionCount);
end;

{ uBO's isolated-world scriptlets: in the page's isolated world
  (Web.Script.IsolatedWorlds), before the page's scripts. }
procedure RunIsolatedScriptlets(Context: TBindingContext; const Code: string);
var
  ErrorText: string;
begin
  if not RunInIsolatedWorld(Context, Code, '<content blocker>', ErrorText) then
    WriteLn(StdErr, '[content blocker] the isolated scriptlets of ', Context.Document.Url, ' failed: ', ErrorText);
  Inc(ScriptletInjectionCount);
end;

procedure PageContextStarted(Context: TBindingContext);
var
  Blocker: TContentBlocker;
  Filters: TPageFilters;
  NoSpecific: Boolean;
  Code, IsolatedCode, PageUrl: string;
  Index: Integer;
  Watched: Boolean;
  Source: TBindingContext;
begin
  if Assigned(PreviousContextStarted) then
    PreviousContextStarted(Context);
  Blocker := ContentBlocker;
  if (Blocker = nil) or (Context.Document = nil) then
    Exit;
  PageUrl := FilterUrlOf(Context, Source);
  if (Source <> nil) and Blocker.PageTrusted(TopPageUrlOf(Source)) then
    Exit;
  if not Blocker.PageFiltersFor(PageUrl, AncestorHostnamesOf(Source), Filters, NoSpecific) then
    Exit;
  Code := Blocker.ScriptletCodeFor(Filters);
  IsolatedCode := Blocker.ScriptletCodeFor(Filters, ScriptletWorldIsolated);
  if (Code <> '') or (IsolatedCode <> '') then
  begin
    if Code <> '' then
      RunScriptlets(Context, Code);
    if IsolatedCode <> '' then
      RunIsolatedScriptlets(Context, IsolatedCode);
    for Index := 0 to High(Filters.Scriptlets) do
      Blocker.ReportApplied(EventScriptlet, PageUrl, '##+js(' + Filters.Scriptlets[Index] + ')');
  end;
  { The site's hiding filters are watched only for the logger. }
  Watched := (Length(Filters.Hide) > 0) and (Blocker.EventSink <> nil);
  if not NoSpecific and ((Length(Filters.Procedural) > 0) or Watched) and (Context.Window is TWebWindow) then
    TPageFilterer.Create(Context, TWebWindow(Context.Window), PageUrl, Filters.Procedural, Filters.Hide);
end;

procedure ContextGoing(Context: TBindingContext);
var
  Index: Integer;
begin
  if Filterers = nil then
    Exit;
  for Index := Filterers.Count - 1 downto 0 do
    if TPageFilterer(Filterers[Index]).Context = Context then
      TPageFilterer(Filterers[Index]).Free;
end;

procedure InstallPageFilters;
begin
  if Installed then
    Exit;
  Installed := True;
  PreviousContextStarted := PageContextStartedHook;
  PageContextStartedHook := @PageContextStarted;
  AddContextGoingHook(@ContextGoing);
end;

initialization
  Filterers := TList.Create;
  InstallPageFilters;
finalization
  while Filterers.Count > 0 do
    TPageFilterer(Filterers[Filterers.Count - 1]).Free;
  FreeAndNil(Filterers);
end.
