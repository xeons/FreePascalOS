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
  Feeds shown as their preview page: an RSS feed served as
  application/rss+xml, an Atom feed served as text/xml (found by its
  first bytes), and an XML document that is no feed (left an XML
  document). The previews' titles, links (resolved, script links
  dropped), summaries (markup and scripts gone) and that no script
  from the feed runs.
}
unit WebLoadTest.Feeds;

{$mode objfpc}
{$H+}

interface

procedure RunFeedTests;

implementation

uses
  SysUtils,
  TestChecks,
  Web.Dom,
  Web.Loading.Contexts,
  Web.Loading.ResourceSink,
  Web.Navigation.Navigables,
  Web.Script.PageScripting,
  WebLoadTest.Server;

const
  RssFeed = '<?xml version="1.0"?><rss version="2.0"><channel><title>News &amp; Views</title><link>/</link>' +
    '<description>Daily</description>' +
    '<item><title>First</title><link>/a</link><pubDate>Fri, 11 Dec 2026</pubDate>' +
    '<description>&lt;p&gt;Hello&lt;/p&gt;&lt;script&gt;parent.ran = 1&lt;/script&gt;</description></item>' +
    '<item><title>Second</title><link>javascript:alert(1)</link><description>2 &lt; 3</description></item>' +
    '</channel></rss>';
  AtomFeed = '<?xml version="1.0" encoding="utf-8"?><!-- c --><feed xmlns="http://www.w3.org/2005/Atom">' +
    '<title>Blog</title><link href="https://f.test/"/><entry><title>Post</title><link href="p/1"/>' +
    '<updated>2026-12-10</updated><summary>Short</summary></entry></feed>';
  PlainXml = '<?xml version="1.0"?><note><to>you</to></note>';

type
  TFeedConditions = class
  public
    Navigable: TNavigable;
    Wanted: string;
    function Loaded: Boolean;
  end;

function TFeedConditions.Loaded: Boolean;
begin
  Result := (Navigable.ActiveDocument <> nil) and (Navigable.State = LoadingComplete) and
    (Navigable.ActiveDocument.Url = Wanted);
end;

function LinkHrefs(Document: TDocument): string;
var
  Node: TNode;
begin
  Result := '';
  Node := Document;
  while Node <> nil do
  begin
    if Node.IsElement and (TElement(Node).LocalName = 'a') then
      Result := Result + TElement(Node).GetAttribute('href') + ' ';
    Node := Node.NextInTree(Document);
  end;
end;

procedure CheckFeeds;
var
  Environment: TTestEnvironment;
  Conditions: TFeedConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Document: TDocument;
  Scripts: THtmlCollection;
  Text: string;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TFeedConditions.Create;
  Sink := TNullResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    Environment.Site.AddRoute('f.test/rss.xml', 200, 'Content-Type: application/rss+xml', RssFeed);
    Environment.Site.AddRoute('f.test/atom.xml', 200, 'Content-Type: text/xml', AtomFeed);
    Environment.Site.AddRoute('f.test/note.xml', 200, 'Content-Type: text/xml', PlainXml);

    Conditions.Wanted := 'https://f.test/rss.xml';
    Navigable.NavigateTo(Conditions.Wanted);
    Check(Environment.RunUntil(@Conditions.Loaded), 'feeds: the RSS feed loaded');
    Document := Navigable.ActiveDocument;
    if Document <> nil then
    begin
      Text := Document.Body.TextContent;
      Check(Document.IsHtmlDocument and (Document.Title = 'News & Views'), 'feeds: an RSS feed is an HTML preview (' +
        Document.Title + ')');
      Check((Pos('First', Text) > 0) and (Pos('Hello', Text) > 0) and (Pos('2 < 3', Text) > 0) and
        (Pos('parent.ran', Text) = 0), 'feeds: the items with their summaries as text (' + Text + ')');
      Check(LinkHrefs(Document) = 'https://f.test/ https://f.test/a ', 'feeds: links resolved, a script link dropped (' +
        LinkHrefs(Document) + ')');
      Scripts := Document.GetElementsByTagName('script');
      Check(Scripts.Length = 0, 'feeds: the preview has no scripts');
      { The collection holds its root alive. }
      Scripts.Free;
    end;

    Conditions.Wanted := 'https://f.test/atom.xml';
    Navigable.NavigateTo(Conditions.Wanted);
    Check(Environment.RunUntil(@Conditions.Loaded), 'feeds: the Atom feed loaded');
    Document := Navigable.ActiveDocument;
    if Document <> nil then
      Check(Document.IsHtmlDocument and (Document.Title = 'Blog') and
        (LinkHrefs(Document) = 'https://f.test/ https://f.test/p/1 '),
        'feeds: text/xml sniffed as an Atom feed (' + Document.Title + ' ' + LinkHrefs(Document) + ')');

    Conditions.Wanted := 'https://f.test/note.xml';
    Navigable.NavigateTo(Conditions.Wanted);
    Check(Environment.RunUntil(@Conditions.Loaded), 'feeds: the XML note loaded');
    Document := Navigable.ActiveDocument;
    if Document <> nil then
      Check(not Document.IsHtmlDocument and (Document.DocumentElement <> nil) and
        (Document.DocumentElement.LocalName = 'note'), 'feeds: other XML stays an XML document');
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

procedure RunFeedTests;
begin
  CheckFeeds;
end;

end.
