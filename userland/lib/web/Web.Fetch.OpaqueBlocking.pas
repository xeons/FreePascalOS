{
  Opaque response blocking (the Fetch Standard's ORB, its header-only
  part): a cross-origin no-cors response (opaque, which script never
  reads) that no image, media, script or style sheet element could use
  is not let into the page at all. Blocked are the MIME types ORB
  never sniffs (PDF, archives, office documents, ...), and with
  "X-Content-Type-Options: nosniff" HTML, JSON and XML; a 206 of a type
  that is not media. The body sniffing ORB adds for the rest (parsing
  JavaScript to tell it from JSON) is not done: such responses pass, as
  before.
}
unit Web.Fetch.OpaqueBlocking;

{$mode objfpc}
{$H+}

interface

uses
  Web.Fetch.Requests;

{ Whether an opaque response of Essence (the MIME type's essence, lower
  case) to a request for Destination is blocked. }
function OpaqueResponseBlocked(const Essence: string; NoSniff: Boolean; Status: Integer;
  Destination: TFetchDestination): Boolean;

implementation

uses
  SysUtils;

const
  NeverSniffedTypes: array[0..21] of string = (
    'application/dash+xml', 'application/gzip', 'application/msexcel', 'application/mspowerpoint',
    'application/msword', 'application/msword-template', 'application/pdf', 'application/vnd.apple.mpegurl',
    'application/vnd.ces-quickpoint', 'application/vnd.ces-quicksheet', 'application/vnd.ces-quickword',
    'application/vnd.ms-excel', 'application/vnd.ms-excel.sheet.macroenabled.12', 'application/vnd.ms-powerpoint',
    'application/vnd.ms-powerpoint.presentation.macroenabled.12', 'application/vnd.ms-word',
    'application/vnd.ms-word.document.12', 'application/vnd.ms-word.document.macroenabled.12',
    'application/vnd.msword', 'application/x-gzip', 'application/zip', 'text/event-stream');

function IsNeverSniffed(const Essence: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(NeverSniffedTypes) do
    if NeverSniffedTypes[Index] = Essence then
      Exit(True);
  Result := (Copy(Essence, 1, 17) = 'application/vnd.') and
    ((Pos('openxmlformats', Essence) > 0) or (Pos('.mpegurl', Essence) > 0));
end;

function IsHtmlJsonOrXml(const Essence: string): Boolean;
begin
  Result := (Essence = 'text/html') or (Essence = 'application/json') or (Essence = 'text/json') or
    (Essence = 'text/xml') or (Essence = 'application/xml') or
    ((Length(Essence) > 5) and (Copy(Essence, Length(Essence) - 4, 5) = '+json')) or
    ((Length(Essence) > 4) and (Copy(Essence, Length(Essence) - 3, 4) = '+xml') and (Essence <> 'image/svg+xml'));
end;

function IsMediaType(const Essence: string): Boolean;
begin
  Result := (Copy(Essence, 1, 6) = 'audio/') or (Copy(Essence, 1, 6) = 'video/') or
    (Essence = 'application/ogg');
end;

function OpaqueResponseBlocked(const Essence: string; NoSniff: Boolean; Status: Integer;
  Destination: TFetchDestination): Boolean;
begin
  if Destination in [DestinationDocument, DestinationIframe, DestinationFrame] then
    Exit(False);
  if IsNeverSniffed(Essence) then
    Exit(True);
  if NoSniff and IsHtmlJsonOrXml(Essence) then
    Exit(True);
  Result := (Status = 206) and (Essence <> '') and not IsMediaType(Essence) and
    (Copy(Essence, 1, 6) <> 'image/');
end;

end.
