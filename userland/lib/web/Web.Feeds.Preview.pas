{
  The page a feed is shown as (as Firefox 3.6 previews a feed): a box
  saying what a feed is and how to keep it (a bookmark), the feed's
  title, link and description, then each item: its title as a link, its
  date and author, and its summary. Everything from the feed is escaped
  text; the page has no scripts.
}
unit Web.Feeds.Preview;

{$mode objfpc}
{$H+}

interface

uses
  Url.Records,
  Web.Feeds.Model;

{ The page shown for a feed's bytes: decoded (a byte order mark, else
  the transport's charset, else the XML declaration's encoding, else
  UTF-8), parsed as XML and read; the preview, or the page saying it
  cannot be read. }
function FeedPageHtml(const Bytes, TransportCharset: string; constref FeedUrl: TUrlRecord): string;
{ The preview page of Feed, read from FeedUrl. }
function FeedPreviewHtml(constref Feed: TFeed; const FeedUrl: string): string;
{ The page for a feed that is not well-formed XML. }
function BrokenFeedHtml(const FeedUrl, Error: string): string;

implementation

uses
  SysUtils,
  Web.Dom,
  Web.TextBuffers,
  Web.Xml.Parser,
  Web.Encoding.Labels,
  Web.Encoding.Decoders,
  Web.Encoding.Sniffing,
  Web.Encoding.DecoderFactory,
  Web.Navigation.ErrorPages;

const
  PreviewStyle =
    'body{font-family:sans-serif;margin:0;background:#f2f4f7;color:#222}' +
    '.subscribe{display:flex;align-items:center;gap:16px;background:#fff8e6;border-bottom:1px solid #e3c46b;' +
    'padding:14px 24px}' +
    '.icon{flex:none;width:40px;height:40px;border-radius:8px;background:linear-gradient(#f9a43c,#e2620e);' +
    'color:#fff;font:bold 13px sans-serif;display:flex;align-items:center;justify-content:center}' +
    '.subscribe p{margin:2px 0}.hint{color:#6b5a2a;font-size:.9em}' +
    'main{max-width:46em;margin:24px auto;background:#fff;border:1px solid #d5dae1;border-radius:8px;' +
    'padding:8px 28px 20px}' +
    'header{border-bottom:1px solid #e4e7eb;padding-bottom:8px}h1{font-size:1.6em;margin:16px 0 4px}' +
    '.description{color:#555;margin:4px 0}' +
    'article{border-bottom:1px solid #eef0f3;padding:10px 0}article:last-child{border-bottom:none}' +
    'h2{font-size:1.15em;margin:6px 0 2px}a{color:#1a5fb4;text-decoration:none}a:hover{text-decoration:underline}' +
    '.meta{color:#777;font-size:.85em;margin:0 0 6px}.summary{margin:0;line-height:1.45}' +
    'footer{color:#777;font-size:.85em;text-align:center;margin:0 0 24px}';

function Escaped(const Text: string): string;
begin
  Result := EscapeHtmlText(Text);
end;

function Linked(const Text, Link: string): string;
begin
  if Link = '' then
    Result := Escaped(Text)
  else
    Result := '<a href="' + Escaped(Link) + '">' + Escaped(Text) + '</a>';
end;

function PageStart(const Title: string): string;
begin
  Result := '<!DOCTYPE html><html><head><meta charset="utf-8"><title>' + Escaped(Title) + '</title><style>' +
    PreviewStyle + '</style></head><body><div class="subscribe"><div class="icon">RSS</div><div>' +
    '<p><strong>This is a feed</strong> of frequently changing content on this site.</p>' +
    '<p class="hint">Bookmark this page (Ctrl+D) to come back to the newest items.</p></div></div>';
end;

function ItemHtml(constref Item: TFeedItem): string;
var
  Meta, Title: string;
begin
  Title := Item.Title;
  if Title = '' then
    Title := '(untitled)';
  Meta := Item.Date;
  if Item.Author <> '' then
  begin
    if Meta <> '' then
      Meta := Meta + ' · ';
    Meta := Meta + Item.Author;
  end;
  Result := '<article><h2>' + Linked(Title, Item.Link) + '</h2>';
  if Meta <> '' then
    Result := Result + '<p class="meta">' + Escaped(Meta) + '</p>';
  if Item.Summary <> '' then
    Result := Result + '<p class="summary">' + Escaped(Item.Summary) + '</p>';
  Result := Result + '</article>';
end;

function FeedPreviewHtml(constref Feed: TFeed; const FeedUrl: string): string;
var
  Title: string;
  Index: Integer;
begin
  Title := Feed.Title;
  if Title = '' then
    Title := FeedUrl;
  Result := PageStart(Title) + '<main><header><h1>' + Linked(Title, Feed.Link) + '</h1>';
  if Feed.Description <> '' then
    Result := Result + '<p class="description">' + Escaped(Feed.Description) + '</p>';
  Result := Result + '</header>';
  if Length(Feed.Items) = 0 then
    Result := Result + '<p class="description">This feed has no items yet.</p>';
  for Index := 0 to High(Feed.Items) do
    Result := Result + ItemHtml(Feed.Items[Index]);
  Result := Result + '</main><footer>' + FeedFormatName(Feed.Format) + ' feed, ' + IntToStr(Length(Feed.Items)) +
    ' items &middot; ' + Escaped(FeedUrl) + '</footer></body></html>';
end;

function BrokenFeedHtml(const FeedUrl, Error: string): string;
begin
  Result := PageStart(FeedUrl) + '<main><header><h1>This feed cannot be read</h1></header>' +
    '<p class="description">' + Escaped(Error) + '</p></main><footer>' + Escaped(FeedUrl) +
    '</footer></body></html>';
end;

{ encoding="..." of an XML declaration at the start ('' for none). }
function DeclaredEncoding(const Bytes: string): string;
var
  Declaration: string;
  At: Integer;
  Quote: Char;
begin
  Result := '';
  if Copy(Bytes, 1, 5) <> '<?xml' then
    Exit;
  Declaration := Copy(Bytes, 1, Pos('?>', Bytes));
  At := Pos('encoding', Declaration);
  if At = 0 then
    Exit;
  Inc(At, Length('encoding'));
  while (At <= Length(Declaration)) and (Declaration[At] in [' ', '=', #9, #10, #13]) do
    Inc(At);
  if (At > Length(Declaration)) or not (Declaration[At] in ['"', '''']) then
    Exit;
  Quote := Declaration[At];
  Result := Copy(Declaration, At + 1, Pos(Quote, Copy(Declaration, At + 1, MaxInt)) - 1);
end;

function DecodedText(const Bytes, TransportCharset: string): string;
var
  Encoding: TTextEncoding;
  MarkLength: Integer;
  Decoder: TTextDecoder;
  Buffer: TTextBuffer;
begin
  MarkLength := 0;
  if not SniffByteOrderMark(PByte(PChar(Bytes)), Length(Bytes), Encoding, MarkLength) then
    if ((TransportCharset = '') or not EncodingForLabel(TransportCharset, Encoding)) and
      not EncodingForLabel(DeclaredEncoding(Bytes), Encoding) then
      Encoding := TextEncodingUtf8;
  if not IsDecodableEncoding(Encoding) then
    Encoding := TextEncodingUtf8;
  Decoder := CreateDecoder(Encoding);
  Buffer := TTextBuffer.Create;
  try
    Decoder.Decode(PByte(PChar(Bytes)) + MarkLength, Length(Bytes) - MarkLength, Buffer, True);
    Result := Buffer.Text;
  finally
    Buffer.Free;
    Decoder.Free;
  end;
end;

function FeedPageHtml(const Bytes, TransportCharset: string; constref FeedUrl: TUrlRecord): string;
var
  Document: TDocument;
  Error: string;
  Feed: TFeed;
begin
  Document := TDocument.CreateDocument(False);
  try
    if not ParseXmlInto(Document, DecodedText(Bytes, TransportCharset), Error) then
      Result := BrokenFeedHtml(SerializeUrl(FeedUrl), Error)
    else if not ReadFeed(Document, FeedUrl, Feed) then
      Result := BrokenFeedHtml(SerializeUrl(FeedUrl), 'The document is no RSS or Atom feed.')
    else
      Result := FeedPreviewHtml(Feed, SerializeUrl(FeedUrl));
  finally
    Document.Release;
  end;
end;

end.
