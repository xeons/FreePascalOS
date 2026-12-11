{
  Telling a feed from other XML by its first bytes, as browsers do
  before they show a feed preview: a navigation's response of an XML
  type (or a feed type) whose first element is <rss>, Atom's <feed> or
  RSS 1.0's <rdf:RDF> with the RSS namespace. The prolog (an XML
  declaration, comments, processing instructions, a doctype) is
  skipped. A type that names a feed is one whatever its bytes.
}
unit Web.Feeds.Sniffing;

{$mode objfpc}
{$H+}

interface

const
  RssMimeType = 'application/rss+xml';
  AtomMimeType = 'application/atom+xml';

{ application/rss+xml, application/atom+xml or application/rdf+xml. }
function IsFeedMimeType(const Essence: string): Boolean;
{ Types a feed may come as and be found by its bytes. }
function MayBeFeedMimeType(const Essence: string): Boolean;
{ The feed type the header's first element shows ('' for none). }
function SniffFeedMimeType(const Header: string): string;

implementation

uses
  SysUtils;

function IsFeedMimeType(const Essence: string): Boolean;
begin
  Result := (Essence = RssMimeType) or (Essence = AtomMimeType) or (Essence = 'application/rdf+xml');
end;

function MayBeFeedMimeType(const Essence: string): Boolean;
begin
  Result := (Essence = 'text/xml') or (Essence = 'application/xml') or IsFeedMimeType(Essence);
end;

function SkipPast(const Header, Marker: string; var Position: Integer): Boolean;
var
  Found: Integer;
begin
  Found := Pos(Marker, Copy(Header, Position, MaxInt));
  Result := Found > 0;
  if Result then
    Inc(Position, Found - 1 + Length(Marker));
end;

function IsSpace(Character: Char): Boolean; inline;
begin
  Result := Character in [' ', #9, #10, #13];
end;

{ The first start tag after the prolog (to its closing >, or what the
  header holds of it). }
function FirstStartTag(const Header: string): string;
var
  Position, Ending: Integer;
begin
  Result := '';
  Position := 1;
  { A UTF-8 byte order mark. }
  if Copy(Header, 1, 3) = #$EF#$BB#$BF then
    Position := 4;
  while Position <= Length(Header) do
  begin
    if IsSpace(Header[Position]) then
    begin
      Inc(Position);
      Continue;
    end;
    if Header[Position] <> '<' then
      Exit;
    if Copy(Header, Position, 4) = '<!--' then
    begin
      if not SkipPast(Header, '-->', Position) then
        Exit;
    end
    else if Copy(Header, Position, 2) = '<?' then
    begin
      if not SkipPast(Header, '?>', Position) then
        Exit;
    end
    else if Copy(Header, Position, 2) = '<!' then
    begin
      { A doctype (an internal subset ends with ]>). }
      if Pos('[', Copy(Header, Position, Pos('>', Copy(Header, Position, MaxInt)))) > 0 then
      begin
        if not SkipPast(Header, ']>', Position) then
          Exit;
      end
      else if not SkipPast(Header, '>', Position) then
        Exit;
    end
    else
    begin
      Ending := Pos('>', Copy(Header, Position, MaxInt));
      if Ending = 0 then
        Result := Copy(Header, Position, MaxInt)
      else
        Result := Copy(Header, Position, Ending);
      Exit;
    end;
  end;
end;

function TagName(const Tag: string): string;
var
  Index: Integer;
begin
  Index := 2;
  while (Index <= Length(Tag)) and not IsSpace(Tag[Index]) and not (Tag[Index] in ['>', '/']) do
    Inc(Index);
  Result := Copy(Tag, 2, Index - 2);
end;

function SniffFeedMimeType(const Header: string): string;
var
  Tag, Name: string;
begin
  Result := '';
  Tag := FirstStartTag(Header);
  if Tag = '' then
    Exit;
  Name := TagName(Tag);
  if Name = 'rss' then
    Result := RssMimeType
  else if ((Name = 'feed') or (Copy(Name, Length(Name) - 4, 5) = ':feed')) and
    (Pos('http://www.w3.org/2005/Atom', Tag) > 0) then
    Result := AtomMimeType
  else if (Name = 'rdf:RDF') and (Pos('http://purl.org/rss/1.0/', Tag) > 0) then
    Result := RssMimeType;
end;

end.
