{
  A feed read from its XML tree: RSS 2.0 (and the 0.9x it grew from),
  RSS 1.0 (RDF) and Atom 1.0. The feed's title, link and description,
  and each item's title, link, date, author and summary. Summaries are
  plain text: the HTML a description carries has its tags dropped and
  its character references decoded (the preview shows no markup from
  the feed). Links are resolved against the feed's URL (Atom's xml:base
  is not followed) and only http and https links are kept.
}
unit Web.Feeds.Model;

{$mode objfpc}
{$H+}

interface

uses
  Url.Records,
  Web.Dom;

type
  TFeedFormat = (FeedFormatRss, FeedFormatRdf, FeedFormatAtom);

  TFeedItem = record
    Title: string;
    Link: string;
    Date: string;
    Author: string;
    Summary: string;
  end;
  TFeedItems = array of TFeedItem;

  TFeed = record
    Format: TFeedFormat;
    Title: string;
    Link: string;
    Description: string;
    Items: TFeedItems;
  end;

{ Reads the feed in Document (an XML tree); False when its root is no
  feed. }
function ReadFeed(Document: TDocument; constref FeedUrl: TUrlRecord; out Feed: TFeed): Boolean;
{ HTML (or text) as plain text: tags dropped, references decoded, white
  space collapsed. }
function PlainTextOfHtml(const Html: string): string;
function FeedFormatName(Format: TFeedFormat): string;

implementation

uses
  SysUtils,
  Url.Parser;

const
  AtomNamespace = 'http://www.w3.org/2005/Atom';
  Rss1Namespace = 'http://purl.org/rss/1.0/';
  RdfNamespace = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
  DublinCoreNamespace = 'http://purl.org/dc/elements/1.1/';
  ContentNamespace = 'http://purl.org/rss/1.0/modules/content/';
  { Summaries longer than this are cut at a word. }
  SummaryLimit = 1200;

function FeedFormatName(Format: TFeedFormat): string;
begin
  case Format of
    FeedFormatRss: Result := 'RSS';
    FeedFormatRdf: Result := 'RSS 1.0';
    FeedFormatAtom: Result := 'Atom';
  end;
end;

function ChildElement(Parent: TNode; const Name, Namespace: string): TElement;
var
  Node: TNode;
begin
  Result := nil;
  if Parent = nil then
    Exit;
  Node := Parent.FirstChild;
  while Node <> nil do
  begin
    if Node.IsElement and (TElement(Node).LocalName = Name) and (TElement(Node).NamespaceUri = Namespace) then
      Exit(TElement(Node));
    Node := Node.NextSibling;
  end;
end;

function ChildText(Parent: TNode; const Name, Namespace: string): string;
var
  Element: TElement;
begin
  Element := ChildElement(Parent, Name, Namespace);
  if Element = nil then
    Result := ''
  else
    Result := Trim(Element.TextContent);
end;

function CollapseSpaces(const Text: string): string;
var
  Index: Integer;
  PendingSpace: Boolean;
begin
  Result := '';
  PendingSpace := False;
  for Index := 1 to Length(Text) do
    if Text[Index] in [' ', #9, #10, #13] then
      PendingSpace := Result <> ''
    else
    begin
      if PendingSpace then
        Result := Result + ' ';
      PendingSpace := False;
      Result := Result + Text[Index];
    end;
end;

function Utf8OfCodePoint(CodePoint: LongWord): string;
begin
  if (CodePoint = 0) or (CodePoint > $10FFFF) or ((CodePoint >= $D800) and (CodePoint <= $DFFF)) then
    CodePoint := $FFFD;
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

{ A character reference's text at Text[Start] ('&'), or '&' itself. }
function DecodeReference(const Text: string; Start: Integer; out Used: Integer): string;
var
  Ending: Integer;
  Name: string;
  CodePoint: LongWord;
begin
  Result := '&';
  Used := 1;
  Ending := Start + 1;
  while (Ending <= Length(Text)) and (Ending - Start < 12) and (Text[Ending] <> ';') do
    Inc(Ending);
  if (Ending > Length(Text)) or (Text[Ending] <> ';') then
    Exit;
  Name := Copy(Text, Start + 1, Ending - Start - 1);
  if (Length(Name) > 1) and (Name[1] = '#') then
  begin
    if (Name[2] in ['x', 'X']) then
      CodePoint := StrToIntDef('$' + Copy(Name, 3, MaxInt), 0)
    else
      CodePoint := StrToIntDef(Copy(Name, 2, MaxInt), 0);
    Result := Utf8OfCodePoint(CodePoint);
  end
  else if Name = 'amp' then
    Result := '&'
  else if Name = 'lt' then
    Result := '<'
  else if Name = 'gt' then
    Result := '>'
  else if Name = 'quot' then
    Result := '"'
  else if Name = 'apos' then
    Result := ''''
  else if Name = 'nbsp' then
    Result := ' '
  else if Name = 'hellip' then
    Result := #$E2#$80#$A6
  else if Name = 'mdash' then
    Result := #$E2#$80#$94
  else if Name = 'ndash' then
    Result := #$E2#$80#$93
  else if Name = 'rsquo' then
    Result := #$E2#$80#$99
  else if Name = 'lsquo' then
    Result := #$E2#$80#$98
  else if Name = 'rdquo' then
    Result := #$E2#$80#$9D
  else if Name = 'ldquo' then
    Result := #$E2#$80#$9C
  else
    Exit;
  Used := Ending - Start + 1;
end;

function PlainTextOfHtml(const Html: string): string;
var
  Index, Used, Ending: Integer;
  Text, TagName: string;
begin
  Text := '';
  Index := 1;
  while Index <= Length(Html) do
    case Html[Index] of
      '<':
        begin
          Ending := Pos('>', Copy(Html, Index, MaxInt));
          { "a < b": a tag starts with a letter, / or !. }
          if (Ending = 0) or (Index = Length(Html)) or
            not (Html[Index + 1] in ['a'..'z', 'A'..'Z', '/', '!']) then
          begin
            Text := Text + '<';
            Inc(Index);
            Continue;
          end;
          TagName := LowerCase(Copy(Html, Index + 1, Ending - 2));
          { The text of scripts and styles is not text to show. }
          if (Copy(TagName, 1, 6) = 'script') or (Copy(TagName, 1, 5) = 'style') then
          begin
            Used := Pos('</' + Copy(TagName, 1, 5), LowerCase(Copy(Html, Index, MaxInt)));
            if Used = 0 then
              Break;
            Inc(Index, Used - 1);
            Ending := Pos('>', Copy(Html, Index, MaxInt));
            if Ending = 0 then
              Break;
            Inc(Index, Ending);
            Continue;
          end;
          Text := Text + ' ';
          Inc(Index, Ending);
        end;
      '&':
        begin
          Text := Text + DecodeReference(Html, Index, Used);
          Inc(Index, Used);
        end;
    else
      Text := Text + Html[Index];
      Inc(Index);
    end;
  Result := CollapseSpaces(Text);
end;

{ Cut at the last space before Limit bytes, with an ellipsis. }
function Shortened(const Text: string; Limit: Integer): string;
var
  Cut: Integer;
begin
  if Length(Text) <= Limit then
    Exit(Text);
  Cut := Limit;
  while (Cut > Limit div 2) and (Text[Cut] <> ' ') do
    Dec(Cut);
  { Not inside a UTF-8 sequence. }
  while (Cut > 1) and ((Ord(Text[Cut]) and $C0) = $80) do
    Dec(Cut);
  Result := TrimRight(Copy(Text, 1, Cut - 1)) + #$E2#$80#$A6;
end;

function ResolvedLink(const Link: string; constref FeedUrl: TUrlRecord): string;
var
  Url: TUrlRecord;
begin
  Result := '';
  if Trim(Link) = '' then
    Exit;
  if not ParseUrl(Trim(Link), FeedUrl, Url) then
    Exit;
  if (Url.Scheme = 'http') or (Url.Scheme = 'https') then
    Result := SerializeUrl(Url);
end;

function Summary(const Html: string): string;
begin
  Result := Shortened(PlainTextOfHtml(Html), SummaryLimit);
end;

{ Atom: the alternate link (rel absent or "alternate"), else the first. }
function AtomLink(Parent: TElement): string;
var
  Node: TNode;
  Rel: string;
begin
  Result := '';
  Node := Parent.FirstChild;
  while Node <> nil do
  begin
    if Node.IsElement and (TElement(Node).LocalName = 'link') and (TElement(Node).NamespaceUri = AtomNamespace) then
    begin
      Rel := TElement(Node).GetAttribute('rel');
      if (Rel = '') or (Rel = 'alternate') then
        Exit(TElement(Node).GetAttribute('href'));
      if Result = '' then
        Result := TElement(Node).GetAttribute('href');
    end;
    Node := Node.NextSibling;
  end;
end;

function AtomText(Parent: TElement; const Name: string): string;
var
  Element: TElement;
begin
  Element := ChildElement(Parent, Name, AtomNamespace);
  if Element = nil then
    Exit('');
  { type="html" escapes its markup, xhtml nests it: text either way. }
  if Element.GetAttribute('type') = 'html' then
    Result := PlainTextOfHtml(Element.TextContent)
  else
    Result := CollapseSpaces(Element.TextContent);
end;

procedure AddItem(var Feed: TFeed; constref Item: TFeedItem);
begin
  SetLength(Feed.Items, Length(Feed.Items) + 1);
  Feed.Items[High(Feed.Items)] := Item;
end;

procedure ReadRssItem(Element: TElement; const Namespace: string; constref FeedUrl: TUrlRecord; var Feed: TFeed);
var
  Item: TFeedItem;
  Content: string;
begin
  Item := Default(TFeedItem);
  Item.Title := PlainTextOfHtml(ChildText(Element, 'title', Namespace));
  Item.Link := ResolvedLink(ChildText(Element, 'link', Namespace), FeedUrl);
  if (Item.Link = '') and (ChildElement(Element, 'guid', Namespace) <> nil) and
    (ChildElement(Element, 'guid', Namespace).GetAttribute('isPermaLink') <> 'false') then
    Item.Link := ResolvedLink(ChildText(Element, 'guid', Namespace), FeedUrl);
  Item.Date := ChildText(Element, 'pubDate', Namespace);
  if Item.Date = '' then
    Item.Date := ChildText(Element, 'date', DublinCoreNamespace);
  Item.Author := ChildText(Element, 'creator', DublinCoreNamespace);
  if Item.Author = '' then
    Item.Author := ChildText(Element, 'author', Namespace);
  Content := ChildText(Element, 'description', Namespace);
  if Content = '' then
    Content := ChildText(Element, 'encoded', ContentNamespace);
  Item.Summary := Summary(Content);
  if (Item.Title = '') and (Item.Summary = '') then
    Exit;
  AddItem(Feed, Item);
end;

procedure ReadItemsOf(Parent: TNode; const Namespace: string; constref FeedUrl: TUrlRecord; var Feed: TFeed);
var
  Node: TNode;
begin
  Node := Parent.FirstChild;
  while Node <> nil do
  begin
    if Node.IsElement and (TElement(Node).LocalName = 'item') and (TElement(Node).NamespaceUri = Namespace) then
      ReadRssItem(TElement(Node), Namespace, FeedUrl, Feed);
    Node := Node.NextSibling;
  end;
end;

procedure ReadRss(Root: TElement; constref FeedUrl: TUrlRecord; var Feed: TFeed);
var
  Channel: TElement;
begin
  Feed.Format := FeedFormatRss;
  Channel := ChildElement(Root, 'channel', '');
  if Channel = nil then
    Exit;
  Feed.Title := PlainTextOfHtml(ChildText(Channel, 'title', ''));
  Feed.Link := ResolvedLink(ChildText(Channel, 'link', ''), FeedUrl);
  Feed.Description := Summary(ChildText(Channel, 'description', ''));
  ReadItemsOf(Channel, '', FeedUrl, Feed);
  { RSS 0.91 put items beside the channel too. }
  ReadItemsOf(Root, '', FeedUrl, Feed);
end;

procedure ReadRdf(Root: TElement; constref FeedUrl: TUrlRecord; var Feed: TFeed);
var
  Channel: TElement;
begin
  Feed.Format := FeedFormatRdf;
  Channel := ChildElement(Root, 'channel', Rss1Namespace);
  if Channel <> nil then
  begin
    Feed.Title := PlainTextOfHtml(ChildText(Channel, 'title', Rss1Namespace));
    Feed.Link := ResolvedLink(ChildText(Channel, 'link', Rss1Namespace), FeedUrl);
    Feed.Description := Summary(ChildText(Channel, 'description', Rss1Namespace));
  end;
  ReadItemsOf(Root, Rss1Namespace, FeedUrl, Feed);
end;

procedure ReadAtom(Root: TElement; constref FeedUrl: TUrlRecord; var Feed: TFeed);
var
  Node: TNode;
  Entry, Author: TElement;
  Item: TFeedItem;
begin
  Feed.Format := FeedFormatAtom;
  Feed.Title := AtomText(Root, 'title');
  Feed.Link := ResolvedLink(AtomLink(Root), FeedUrl);
  Feed.Description := Shortened(AtomText(Root, 'subtitle'), SummaryLimit);
  Node := Root.FirstChild;
  while Node <> nil do
  begin
    if Node.IsElement and (TElement(Node).LocalName = 'entry') and (TElement(Node).NamespaceUri = AtomNamespace) then
    begin
      Entry := TElement(Node);
      Item := Default(TFeedItem);
      Item.Title := AtomText(Entry, 'title');
      Item.Link := ResolvedLink(AtomLink(Entry), FeedUrl);
      Item.Date := ChildText(Entry, 'updated', AtomNamespace);
      if Item.Date = '' then
        Item.Date := ChildText(Entry, 'published', AtomNamespace);
      Author := ChildElement(Entry, 'author', AtomNamespace);
      if Author <> nil then
        Item.Author := ChildText(Author, 'name', AtomNamespace);
      Item.Summary := Shortened(AtomText(Entry, 'summary'), SummaryLimit);
      if Item.Summary = '' then
        Item.Summary := Shortened(AtomText(Entry, 'content'), SummaryLimit);
      if (Item.Title <> '') or (Item.Summary <> '') then
        AddItem(Feed, Item);
    end;
    Node := Node.NextSibling;
  end;
end;

function ReadFeed(Document: TDocument; constref FeedUrl: TUrlRecord; out Feed: TFeed): Boolean;
var
  Root: TElement;
begin
  Feed := Default(TFeed);
  Root := Document.DocumentElement;
  Result := Root <> nil;
  if not Result then
    Exit;
  if (Root.LocalName = 'rss') and (Root.NamespaceUri = '') then
    ReadRss(Root, FeedUrl, Feed)
  else if (Root.LocalName = 'RDF') and (Root.NamespaceUri = RdfNamespace) then
    ReadRdf(Root, FeedUrl, Feed)
  else if (Root.LocalName = 'feed') and (Root.NamespaceUri = AtomNamespace) then
    ReadAtom(Root, FeedUrl, Feed)
  else
    Result := False;
end;

end.
