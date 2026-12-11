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
  A document's resources: what the loader hands to styling and layout.

  The loader (Web.Loading) fetches and decodes; this object only keeps
  the results and tells styling and layout that they changed:

  - style sheets: a <link rel=stylesheet>'s sheet (SetElementStyleSheet,
    parsed with libcss's ParseStyleSheet, given to this object, which
    frees it), and user sheets (AddUserStyleSheet). Imported sheets hang
    on their @import rules (TCssImportRule.StyleSheet); after filling
    them the loader calls StyleSheetsChanged. OnImportsNeeded asks for
    the imports and fonts of sheets made here (from <style> elements);
    OnSheetObjectRetiring says when one of their sheets or rules goes.
  - images: an element's own image (<img>, <input type=image>, <video
    poster>, <object>: SetElementImage, with the natural size the
    loader computed when the pixels were scaled down or have a density)
    and images named by url() in
    style (background-image, list-style-image, content: SetUrlImage, by
    the URL text as written and the base it is relative to: the style
    sheet's address, or empty for the document's). Images are owned here.
  - element image providers: an element that draws its own image (a
    canvas) registers a provider; when the layout updates it takes the
    newest pixels from the providers whose pixels changed, into the
    element's image in place when the size is the same (rcImagePixels:
    only painting is out of date), else as a new image.
  - frames: what an iframe (or frame) shows, a TEmbeddedContent its
    owner (Web.Frames.Views) sets and takes away (SetElementFrame; not
    owned here).

  DocumentResourcesOf(Document) finds (or makes) a document's object,
  so the loader and the layout need not know about each other.
}
unit Web.Layout.Resources;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils, Web.Dom, Css.Stylesheets, Image.Model, Web.Layout.EmbeddedContent;

type
  { rcFonts: the font library gained faces (@font-face): text is
    measured again. }
  TResourceChange = (rcStyleSheets, rcImages, rcFonts, rcFrames, rcImagePixels);

  { An element that draws its image itself (Web.Canvas.Elements). }
  TElementImageProvider = class
  public
    { The pixels changed since they were last provided. }
    function ImageChanged: Boolean; virtual; abstract;
    { Whether there are pixels at all. }
    function HasImage: Boolean; virtual; abstract;
    { The pixels now: copied into Current (not nil, the same size) and
      False, else True with a new image (nil: none) in NewImage. The
      changed flag is cleared. }
    function ProvideImage(Current: TImage; out NewImage: TImage): Boolean; virtual; abstract;
  end;

  TElementImageProviderEntry = record
    Element: TElement;
    Provider: TElementImageProvider;
  end;

  TResourceListener = procedure(Change: TResourceChange) of object;
  { A url() image is wanted (once per URL text): Url as written, BaseUrl
    the URL it is relative to (the sheet's, else the document's). }
  TImageNeededEvent = procedure(const Url, BaseUrl: string) of object;
  { A sheet made from a <style> element has @import or @font-face rules
    to load. }
  TImportsNeededEvent = procedure(Sheet: TCssStyleSheet; Owner: TElement) of object;
  { A sheet or rule of a <style> element goes out of use (CSSOM, a new
    text, the element removed). }
  TSheetObjectRetiringEvent = procedure(Item: TObject) of object;

  TElementSheet = record
    Owner: TElement;
    Sheet: TCssStyleSheet;
  end;

  TElementImage = record
    Element: TElement;
    Image: TImage;
    { CSS pixels; 0 when the image's own size is its natural size. }
    NaturalWidth, NaturalHeight: Single;
    { The encoded file and the largest size it was decoded at, kept so
      the pixels can be dropped and decoded again (nil: they stay). }
    Encoded: TBytes;
    DecodeWidth, DecodeHeight: Integer;
    { The pixels were dropped: Image is 0 x 0 until decoded again. }
    Discarded: Boolean;
    { When the image was first seen far from the viewport (GetTickCount64
      milliseconds; 0: it is near or shown). }
    UnwantedSince: QWord;
  end;
  PElementImage = ^TElementImage;

  { Decodes an element's image again from its file (Web.Loading.Images):
    nil when it cannot. }
  TElementImageDecoder = function(const Encoded: TBytes; MaximumWidth, MaximumHeight: Integer): TImage;

  TElementFrame = record
    Element: TElement;
    Content: TEmbeddedContent;
  end;

  TUrlImage = record
    Url, BaseUrl: string;
    Image: TImage;
    Requested: Boolean;
  end;

  TDocumentResources = class
  private
    FDocument: TDocument;
    FElementSheets: array of TElementSheet;
    FUserSheets: array of TCssStyleSheet;
    { FUserSheets[i] belongs to someone else (a sheet shared by documents). }
    FUserSheetShared: array of Boolean;
    FElementImages: array of TElementImage;
    FUrlImages: array of TUrlImage;
    FFrames: array of TElementFrame;
    FProviders: array of TElementImageProviderEntry;
    FListeners: array of TResourceListener;
    FChangedImageElement: TElement;
    FChangedImagePixelsOnly: Boolean;
    FOnImageNeeded: TImageNeededEvent;
    FOnImportsNeeded: TImportsNeededEvent;
    FOnSheetObjectRetiring: TSheetObjectRetiringEvent;
    procedure Notify(Change: TResourceChange);
    procedure NotifyElementImage(Element: TElement; PixelsOnly: Boolean);
    function FindElementImage(Element: TElement): Integer;
    function FindUrlImage(const Url, BaseUrl: string): Integer;
  public
    constructor Create(Document: TDocument);
    destructor Destroy; override;
    { The sheet of a <link> (or other owner); nil removes it. Takes Sheet. }
    procedure SetElementStyleSheet(Owner: TElement; Sheet: TCssStyleSheet);
    function ElementStyleSheet(Owner: TElement): TCssStyleSheet;
    { A user origin sheet (taken, unless Shared: then its owner keeps it
      for as long as any document uses it). }
    procedure AddUserStyleSheet(Sheet: TCssStyleSheet; Shared: Boolean = False);
    { Takes Sheet out of the user sheets again (it stays the caller's to
      free: one added as shared). }
    procedure RemoveUserStyleSheet(Sheet: TCssStyleSheet);
    function UserStyleSheetCount: Integer;
    function UserStyleSheet(Index: Integer): TCssStyleSheet;
    { Imported sheets were filled in. }
    procedure StyleSheetsChanged;
    { An element's image; nil removes it. Takes Image. }
    procedure SetElementImage(Element: TElement; Image: TImage); overload;
    { The same with the natural size in CSS pixels (a downscaled image,
      a srcset density). }
    procedure SetElementImage(Element: TElement; Image: TImage; NaturalWidth, NaturalHeight: Single); overload;
    function ElementImage(Element: TElement): TImage;
    { The same, decoded again first when its pixels were dropped (for
      script: a canvas drawing the image). }
    function ElementImageWithPixels(Element: TElement): TImage;
    { An image's pixels may be dropped and decoded again from its file
      (Encoded, at most DecodeWidth x DecodeHeight device pixels). The
      natural size must have been given explicitly, so the layout does
      not depend on the pixels. Small images are not worth it. }
    procedure KeepElementImageSource(Element: TElement; const Encoded: TBytes; DecodeWidth, DecodeHeight: Integer);
    { The element images whose pixels can be dropped (for
      Web.Layout.ImageMemory). }
    function ElementImageCount: Integer;
    function ElementImageAt(Index: Integer): PElementImage;
    { Drops the pixels of the image at Index (the TImage stays, 0 x 0);
      False when they cannot be. }
    function DiscardElementImageAt(Index: Integer): Boolean;
    { Decodes the image at Index again into the same TImage; False when
      that failed (it stays empty). }
    function RestoreElementImageAt(Index: Integer): Boolean;
    { The natural size given with the element's image; False when none
      was given (the image's pixel size is its natural size). }
    function ElementImageNaturalSize(Element: TElement; out Width, Height: Single): Boolean;
    { What a frame element shows (nil: nothing); not taken. }
    procedure SetElementFrame(Element: TElement; Content: TEmbeddedContent);
    function ElementFrame(Element: TElement): TEmbeddedContent;
    function FrameCount: Integer;
    function FrameElementAt(Index: Integer): TElement;
    function FrameContentAt(Index: Integer): TEmbeddedContent;
    { The font library changed (web fonts): layouts measure text again. }
    procedure FontsChanged;
    { A url() image by its URL text; takes Image. }
    procedure SetUrlImage(const Url, BaseUrl: string; Image: TImage);
    { The image for Url, nil (and asked for once) while it is missing. }
    function UrlImage(const Url, BaseUrl: string): TImage;
    { Styling and layout listen. }
    procedure AddListener(Listener: TResourceListener);
    procedure RemoveListener(Listener: TResourceListener);
    { For sheets made here (from <style>). }
    procedure RequestImports(Sheet: TCssStyleSheet; Owner: TElement);
    procedure SheetObjectRetiring(Item: TObject);
    { An element's image comes from Provider (not owned; nil: no longer). }
    procedure SetElementImageProvider(Element: TElement; Provider: TElementImageProvider);
    { A provider has new pixels for the layout to take. }
    function ImageProvidersPending: Boolean;
    { The providers' new pixels become the elements' images. }
    procedure TakeProvidedImages;
    { What an element draws itself changed (its media controls): its
      box is painted again, nothing laid out. }
    procedure ElementPaintChanged(Element: TElement);
    { Animated images (elements' and url() ones) show the frame due at
      Now (Web.Paint.AnimatedImages); listeners hear rcImagePixels when
      any changed. NextDue is lowered to the milliseconds until the
      next frame of one still playing. }
    procedure AdvanceImageAnimations(Now: QWord; ReducedMotion: Boolean; var NextDue: Int64);
    { Forget what belongs to an element that left the document. }
    procedure ElementRemoved(Element: TElement);
    property Document: TDocument read FDocument;
    { While listeners hear rcImages: the element whose image changed (nil
      when it was a url() image). }
    property ChangedImageElement: TElement read FChangedImageElement;
    { While listeners hear rcImages: only the pixels of the element's
      image were dropped or decoded again (the same TImage, the same
      natural size: painting is out of date, not layout). }
    property ChangedImagePixelsOnly: Boolean read FChangedImagePixelsOnly;
    property OnImageNeeded: TImageNeededEvent read FOnImageNeeded write FOnImageNeeded;
    property OnImportsNeeded: TImportsNeededEvent read FOnImportsNeeded write FOnImportsNeeded;
    property OnSheetObjectRetiring: TSheetObjectRetiringEvent read FOnSheetObjectRetiring
      write FOnSheetObjectRetiring;
  end;

{ The document's resources, made when first asked for. }
type
  { Gives a document its content blocker's sheets (element hiding) when
    its resources are made: WebView.ContentBlocking. }
  TCosmeticSheetProvider = class
  public
    procedure AddSheetsFor(Resources: TDocumentResources; const DocumentUrl: string); virtual; abstract;
  end;

var
  { nil: no sheets. }
  CosmeticSheetProvider: TCosmeticSheetProvider;
  { nil: dropped pixels cannot come back, so none are dropped. }
  ElementImageDecoder: TElementImageDecoder;

{ What every document's resources hold: documents, nodes, decoded image
  pixels (a debugging aid: webbrowse -m -v). }
function ResourceMemoryReport: string;
function DocumentResourcesOf(Document: TDocument): TDocumentResources;
{ Frees the document's resources (when the document goes). }
procedure FreeDocumentResources(Document: TDocument);
{ Tells every document's listeners that the font library changed (the
  library is the process's, so every document measures again). }
procedure NotifyFontsChanged;
{ Provider goes: every document forgets it (and the image it gave). }
procedure ForgetElementImageProvider(Provider: TElementImageProvider);

implementation

uses
  Web.Style.DocumentSheets,
  Web.Paint.AnimatedImages;

var
  AllResources: array of TDocumentResources;

function ResourceMemoryReport: string;
var
  Index, Item, Images, Discarded: Integer;
  Nodes, Pixels, Largest, Encoded: Int64;
  Node: TNode;
  Image: TImage;
begin
  Nodes := 0;
  Pixels := 0;
  Largest := 0;
  Images := 0;
  Discarded := 0;
  Encoded := 0;
  for Index := 0 to High(AllResources) do
    with AllResources[Index] do
    begin
      Node := FDocument;
      while Node <> nil do
      begin
        Inc(Nodes);
        Node := Node.NextInShadowIncludingTree(FDocument);
      end;
      for Item := 0 to High(FElementImages) do
      begin
        Inc(Encoded, Length(FElementImages[Item].Encoded));
        if FElementImages[Item].Discarded then
          Inc(Discarded);
      end;
      for Item := 0 to High(FElementImages) + Length(FUrlImages) do
      begin
        if Item <= High(FElementImages) then
          Image := FElementImages[Item].Image
        else
          Image := FUrlImages[Item - Length(FElementImages)].Image;
        if (Image = nil) or (Image.Width = 0) then
          Continue;
        Inc(Images);
        Inc(Pixels, Int64(Image.Width) * Image.Height * 4);
        if Int64(Image.Width) * Image.Height * 4 > Largest then
          Largest := Int64(Image.Width) * Image.Height * 4;
      end;
    end;
  Result := 'documents ' + IntToStr(Length(AllResources)) + ', nodes ' + IntToStr(Nodes) + ' (' +
    IntToStr(LiveNodeCount) + ' node objects alive), images ' +
    IntToStr(Images) + ' holding ' + IntToStr(Pixels div 1024) + ' kB of pixels (largest ' +
    IntToStr(Largest div 1024) + ' kB), ' + IntToStr(Discarded) + ' dropped, ' + IntToStr(Encoded div 1024) +
    ' kB of files kept to decode again';
end;

function DocumentResourcesOf(Document: TDocument): TDocumentResources;
var
  Index: Integer;
begin
  for Index := 0 to High(AllResources) do
    if AllResources[Index].Document = Document then
      Exit(AllResources[Index]);
  Result := TDocumentResources.Create(Document);
  SetLength(AllResources, Length(AllResources) + 1);
  AllResources[High(AllResources)] := Result;
  if CosmeticSheetProvider <> nil then
    CosmeticSheetProvider.AddSheetsFor(Result, Document.Url);
end;

procedure FreeDocumentResources(Document: TDocument);
var
  Index: Integer;
begin
  for Index := 0 to High(AllResources) do
    if AllResources[Index].Document = Document then
    begin
      AllResources[Index].Free;
      AllResources[Index] := AllResources[High(AllResources)];
      SetLength(AllResources, Length(AllResources) - 1);
      Exit;
    end;
end;

procedure NotifyFontsChanged;
var
  Index: Integer;
begin
  for Index := 0 to High(AllResources) do
    AllResources[Index].FontsChanged;
end;

procedure ForgetElementImageProvider(Provider: TElementImageProvider);
var
  Index, Entry: Integer;
  Resources: TDocumentResources;
begin
  for Index := 0 to High(AllResources) do
  begin
    Resources := AllResources[Index];
    for Entry := High(Resources.FProviders) downto 0 do
      if Resources.FProviders[Entry].Provider = Provider then
        Resources.SetElementImageProvider(Resources.FProviders[Entry].Element, nil);
  end;
end;

constructor TDocumentResources.Create(Document: TDocument);
begin
  inherited Create;
  FDocument := Document;
end;

destructor TDocumentResources.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FElementSheets) do
    if ExistingDocumentSheets(FDocument) <> nil then
      ExistingDocumentSheets(FDocument).SetLinkSheet(FElementSheets[Index].Owner, nil);
  for Index := 0 to High(FElementSheets) do
    FElementSheets[Index].Sheet.Free;
  for Index := 0 to High(FUserSheets) do
    if not FUserSheetShared[Index] then
      FUserSheets[Index].Free;
  for Index := 0 to High(FElementImages) do
    FElementImages[Index].Image.Free;
  for Index := 0 to High(FUrlImages) do
    FUrlImages[Index].Image.Free;
  inherited Destroy;
end;

procedure TDocumentResources.Notify(Change: TResourceChange);
var
  Index: Integer;
begin
  for Index := 0 to High(FListeners) do
    FListeners[Index](Change);
end;

procedure TDocumentResources.SetElementStyleSheet(Owner: TElement; Sheet: TCssStyleSheet);
var
  Index: Integer;
begin
  DocumentSheetsOf(FDocument).SetLinkSheet(Owner, Sheet);
  for Index := 0 to High(FElementSheets) do
    if FElementSheets[Index].Owner = Owner then
    begin
      if FElementSheets[Index].Sheet <> Sheet then
        FElementSheets[Index].Sheet.Free;
      if Sheet = nil then
      begin
        FElementSheets[Index] := FElementSheets[High(FElementSheets)];
        SetLength(FElementSheets, Length(FElementSheets) - 1);
      end
      else
        FElementSheets[Index].Sheet := Sheet;
      Notify(rcStyleSheets);
      Exit;
    end;
  if Sheet = nil then
    Exit;
  SetLength(FElementSheets, Length(FElementSheets) + 1);
  FElementSheets[High(FElementSheets)].Owner := Owner;
  FElementSheets[High(FElementSheets)].Sheet := Sheet;
  Notify(rcStyleSheets);
end;

function TDocumentResources.ElementStyleSheet(Owner: TElement): TCssStyleSheet;
var
  Index: Integer;
begin
  for Index := 0 to High(FElementSheets) do
    if FElementSheets[Index].Owner = Owner then
      Exit(FElementSheets[Index].Sheet);
  Result := nil;
end;

procedure TDocumentResources.AddUserStyleSheet(Sheet: TCssStyleSheet; Shared: Boolean);
begin
  SetLength(FUserSheets, Length(FUserSheets) + 1);
  FUserSheets[High(FUserSheets)] := Sheet;
  SetLength(FUserSheetShared, Length(FUserSheets));
  FUserSheetShared[High(FUserSheetShared)] := Shared;
  Notify(rcStyleSheets);
end;

procedure TDocumentResources.RemoveUserStyleSheet(Sheet: TCssStyleSheet);
var
  Index, Position, Last: Integer;
begin
  for Index := 0 to High(FUserSheets) do
    if FUserSheets[Index] = Sheet then
    begin
      Last := High(FUserSheets);
      Position := Index;
      while Position < Last do
      begin
        FUserSheets[Position] := FUserSheets[Position + 1];
        FUserSheetShared[Position] := FUserSheetShared[Position + 1];
        Inc(Position);
      end;
      SetLength(FUserSheets, Last);
      SetLength(FUserSheetShared, Last);
      Notify(rcStyleSheets);
      Exit;
    end;
end;

function TDocumentResources.UserStyleSheetCount: Integer;
begin
  Result := Length(FUserSheets);
end;

function TDocumentResources.UserStyleSheet(Index: Integer): TCssStyleSheet;
begin
  Result := FUserSheets[Index];
end;

procedure TDocumentResources.StyleSheetsChanged;
begin
  Notify(rcStyleSheets);
end;

function TDocumentResources.FindElementImage(Element: TElement): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FElementImages) do
    if FElementImages[Index].Element = Element then
      Exit(Index);
  Result := -1;
end;

function TDocumentResources.FindUrlImage(const Url, BaseUrl: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FUrlImages) do
    if (FUrlImages[Index].Url = Url) and (FUrlImages[Index].BaseUrl = BaseUrl) then
      Exit(Index);
  Result := -1;
end;

procedure TDocumentResources.SetElementImage(Element: TElement; Image: TImage);
begin
  SetElementImage(Element, Image, 0, 0);
end;

procedure TDocumentResources.SetElementImage(Element: TElement; Image: TImage; NaturalWidth, NaturalHeight: Single);
var
  Index: Integer;
begin
  Index := FindElementImage(Element);
  if Index >= 0 then
  begin
    if FElementImages[Index].Image <> Image then
      FElementImages[Index].Image.Free;
    if Image = nil then
    begin
      FElementImages[Index] := FElementImages[High(FElementImages)];
      SetLength(FElementImages, Length(FElementImages) - 1);
    end
    else
    begin
      FElementImages[Index] := Default(TElementImage);
      FElementImages[Index].Element := Element;
      FElementImages[Index].Image := Image;
      FElementImages[Index].NaturalWidth := NaturalWidth;
      FElementImages[Index].NaturalHeight := NaturalHeight;
    end;
  end
  else if Image <> nil then
  begin
    SetLength(FElementImages, Length(FElementImages) + 1);
    FElementImages[High(FElementImages)] := Default(TElementImage);
    FElementImages[High(FElementImages)].Element := Element;
    FElementImages[High(FElementImages)].Image := Image;
    FElementImages[High(FElementImages)].NaturalWidth := NaturalWidth;
    FElementImages[High(FElementImages)].NaturalHeight := NaturalHeight;
  end;
  NotifyElementImage(Element, False);
end;

procedure TDocumentResources.NotifyElementImage(Element: TElement; PixelsOnly: Boolean);
begin
  FChangedImageElement := Element;
  FChangedImagePixelsOnly := PixelsOnly;
  try
    Notify(rcImages);
  finally
    FChangedImageElement := nil;
    FChangedImagePixelsOnly := False;
  end;
end;

const
  { Pixels worth dropping: 64 kB (128 x 128). }
  SmallestDiscardableBytes = 64 * 1024;

procedure TDocumentResources.KeepElementImageSource(Element: TElement; const Encoded: TBytes; DecodeWidth,
  DecodeHeight: Integer);
var
  Index: Integer;
begin
  Index := FindElementImage(Element);
  if (Index < 0) or (Encoded = nil) or (FElementImages[Index].NaturalWidth <= 0) or
     (FElementImages[Index].NaturalHeight <= 0) then
    Exit;
  with FElementImages[Index] do
    if Int64(Image.Width) * Image.Height * 4 < SmallestDiscardableBytes then
      Exit;
  FElementImages[Index].Encoded := Encoded;
  FElementImages[Index].DecodeWidth := DecodeWidth;
  FElementImages[Index].DecodeHeight := DecodeHeight;
end;

function TDocumentResources.ElementImageCount: Integer;
begin
  Result := Length(FElementImages);
end;

function TDocumentResources.ElementImageAt(Index: Integer): PElementImage;
begin
  Result := @FElementImages[Index];
end;

function TDocumentResources.DiscardElementImageAt(Index: Integer): Boolean;
var
  Entry: PElementImage;
begin
  Entry := @FElementImages[Index];
  Result := (ElementImageDecoder <> nil) and (Entry^.Encoded <> nil) and not Entry^.Discarded;
  if not Result then
    Exit;
  FreeMem(Entry^.Image.ReleasePixels);
  Entry^.Image.PixelsChanged;
  Entry^.Discarded := True;
  NotifyElementImage(Entry^.Element, True);
end;

function TDocumentResources.RestoreElementImageAt(Index: Integer): Boolean;
var
  Entry: PElementImage;
  Decoded: TImage;
  Width, Height: LongInt;
begin
  Entry := @FElementImages[Index];
  if not Entry^.Discarded then
    Exit(True);
  Decoded := nil;
  if ElementImageDecoder <> nil then
    Decoded := ElementImageDecoder(Entry^.Encoded, Entry^.DecodeWidth, Entry^.DecodeHeight);
  Result := Decoded <> nil;
  if not Result then
  begin
    { It cannot come back: it stays empty, and is not tried again. }
    Entry^.Encoded := nil;
    Exit;
  end;
  Width := Decoded.Width;
  Height := Decoded.Height;
  Entry^.Image.AdoptPixels(Decoded.ReleasePixels, Width, Height);
  Decoded.Free;
  Entry^.Image.PixelsChanged;
  Entry^.Discarded := False;
  Entry^.UnwantedSince := 0;
  NotifyElementImage(Entry^.Element, True);
end;

function TDocumentResources.ElementImageWithPixels(Element: TElement): TImage;
var
  Index: Integer;
begin
  Index := FindElementImage(Element);
  if Index < 0 then
    Exit(nil);
  if FElementImages[Index].Discarded then
    RestoreElementImageAt(Index);
  Result := FElementImages[Index].Image;
end;

function TDocumentResources.ElementImageNaturalSize(Element: TElement; out Width, Height: Single): Boolean;
var
  Index: Integer;
begin
  Width := 0;
  Height := 0;
  Index := FindElementImage(Element);
  if Index < 0 then
    Exit(False);
  Width := FElementImages[Index].NaturalWidth;
  Height := FElementImages[Index].NaturalHeight;
  Result := (Width > 0) and (Height > 0);
end;

procedure TDocumentResources.SetElementFrame(Element: TElement; Content: TEmbeddedContent);
var
  Index: Integer;
begin
  for Index := 0 to High(FFrames) do
    if FFrames[Index].Element = Element then
    begin
      if FFrames[Index].Content = Content then
        Exit;
      if Content = nil then
      begin
        FFrames[Index] := FFrames[High(FFrames)];
        SetLength(FFrames, Length(FFrames) - 1);
      end
      else
        FFrames[Index].Content := Content;
      Notify(rcFrames);
      Exit;
    end;
  if Content = nil then
    Exit;
  SetLength(FFrames, Length(FFrames) + 1);
  FFrames[High(FFrames)].Element := Element;
  FFrames[High(FFrames)].Content := Content;
  Notify(rcFrames);
end;

function TDocumentResources.ElementFrame(Element: TElement): TEmbeddedContent;
var
  Index: Integer;
begin
  for Index := 0 to High(FFrames) do
    if FFrames[Index].Element = Element then
      Exit(FFrames[Index].Content);
  Result := nil;
end;

function TDocumentResources.FrameCount: Integer;
begin
  Result := Length(FFrames);
end;

function TDocumentResources.FrameElementAt(Index: Integer): TElement;
begin
  Result := FFrames[Index].Element;
end;

function TDocumentResources.FrameContentAt(Index: Integer): TEmbeddedContent;
begin
  Result := FFrames[Index].Content;
end;

procedure TDocumentResources.FontsChanged;
begin
  Notify(rcFonts);
end;

function TDocumentResources.ElementImage(Element: TElement): TImage;
var
  Index: Integer;
begin
  Index := FindElementImage(Element);
  if Index < 0 then
    Result := nil
  else
    Result := FElementImages[Index].Image;
end;

procedure TDocumentResources.SetUrlImage(const Url, BaseUrl: string; Image: TImage);
var
  Index: Integer;
begin
  Index := FindUrlImage(Url, BaseUrl);
  if Index < 0 then
  begin
    SetLength(FUrlImages, Length(FUrlImages) + 1);
    Index := High(FUrlImages);
    FUrlImages[Index].Url := Url;
    FUrlImages[Index].BaseUrl := BaseUrl;
    FUrlImages[Index].Requested := True;
  end
  else if FUrlImages[Index].Image <> Image then
    FUrlImages[Index].Image.Free;
  FUrlImages[Index].Image := Image;
  Notify(rcImages);
end;

function TDocumentResources.UrlImage(const Url, BaseUrl: string): TImage;
var
  Index: Integer;
begin
  Index := FindUrlImage(Url, BaseUrl);
  if Index >= 0 then
    Exit(FUrlImages[Index].Image);
  Result := nil;
  SetLength(FUrlImages, Length(FUrlImages) + 1);
  Index := High(FUrlImages);
  FUrlImages[Index].Url := Url;
  FUrlImages[Index].BaseUrl := BaseUrl;
  FUrlImages[Index].Requested := True;
  if Assigned(FOnImageNeeded) then
  begin
    FOnImageNeeded(Url, BaseUrl);
    { A loader that has it at hand gives it at once. }
    Index := FindUrlImage(Url, BaseUrl);
    if Index >= 0 then
      Result := FUrlImages[Index].Image;
  end;
end;

procedure TDocumentResources.AddListener(Listener: TResourceListener);
begin
  SetLength(FListeners, Length(FListeners) + 1);
  FListeners[High(FListeners)] := Listener;
end;

procedure TDocumentResources.RemoveListener(Listener: TResourceListener);
var
  Index: Integer;
begin
  for Index := 0 to High(FListeners) do
    if (TMethod(FListeners[Index]).Code = TMethod(Listener).Code) and
       (TMethod(FListeners[Index]).Data = TMethod(Listener).Data) then
    begin
      FListeners[Index] := FListeners[High(FListeners)];
      SetLength(FListeners, Length(FListeners) - 1);
      Exit;
    end;
end;

procedure TDocumentResources.RequestImports(Sheet: TCssStyleSheet; Owner: TElement);
begin
  if Assigned(FOnImportsNeeded) then
    FOnImportsNeeded(Sheet, Owner);
end;

procedure TDocumentResources.SheetObjectRetiring(Item: TObject);
begin
  if Assigned(FOnSheetObjectRetiring) then
    FOnSheetObjectRetiring(Item);
end;

procedure TDocumentResources.SetElementImageProvider(Element: TElement; Provider: TElementImageProvider);
var
  Index: Integer;
begin
  for Index := 0 to High(FProviders) do
    if FProviders[Index].Element = Element then
    begin
      if Provider <> nil then
      begin
        FProviders[Index].Provider := Provider;
        Exit;
      end;
      FProviders[Index] := FProviders[High(FProviders)];
      SetLength(FProviders, Length(FProviders) - 1);
      SetElementImage(Element, nil);
      Exit;
    end;
  if Provider = nil then
    Exit;
  SetLength(FProviders, Length(FProviders) + 1);
  FProviders[High(FProviders)].Element := Element;
  FProviders[High(FProviders)].Provider := Provider;
end;

function TDocumentResources.ImageProvidersPending: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FProviders) do
    if FProviders[Index].Provider.ImageChanged or
       ((FindElementImage(FProviders[Index].Element) < 0) and FProviders[Index].Provider.HasImage) then
      Exit(True);
  Result := False;
end;

procedure TDocumentResources.TakeProvidedImages;
var
  Index: Integer;
  Current, NewImage: TImage;
  PixelsChanged: Boolean;
begin
  PixelsChanged := False;
  for Index := 0 to High(FProviders) do
  begin
    Current := ElementImage(FProviders[Index].Element);
    if not FProviders[Index].Provider.ImageChanged and
       ((Current <> nil) or not FProviders[Index].Provider.HasImage) then
      Continue;
    if FProviders[Index].Provider.ProvideImage(Current, NewImage) then
      SetElementImage(FProviders[Index].Element, NewImage)
    else
    begin
      PixelsChanged := True;
      if Current <> nil then
        Current.PixelsChanged;
    end;
  end;
  if PixelsChanged then
    Notify(rcImagePixels);
end;

procedure TDocumentResources.ElementPaintChanged(Element: TElement);
begin
  NotifyElementImage(Element, True);
end;

procedure TDocumentResources.AdvanceImageAnimations(Now: QWord; ReducedMotion: Boolean; var NextDue: Int64);
var
  Index: Integer;
  Changed: Boolean;
begin
  Changed := False;
  for Index := 0 to High(FElementImages) do
    if AdvanceAnimatedImage(FElementImages[Index].Image, Now, ReducedMotion, NextDue) then
      Changed := True;
  for Index := 0 to High(FUrlImages) do
    if (FUrlImages[Index].Image <> nil) and
      AdvanceAnimatedImage(FUrlImages[Index].Image, Now, ReducedMotion, NextDue) then
      Changed := True;
  if Changed then
    Notify(rcImagePixels);
end;

procedure TDocumentResources.ElementRemoved(Element: TElement);
var
  Index: Integer;
begin
  Index := FindElementImage(Element);
  if Index >= 0 then
  begin
    FElementImages[Index].Image.Free;
    FElementImages[Index] := FElementImages[High(FElementImages)];
    SetLength(FElementImages, Length(FElementImages) - 1);
  end;
  for Index := 0 to High(FElementSheets) do
    if FElementSheets[Index].Owner = Element then
    begin
      DocumentSheetsOf(FDocument).SetLinkSheet(Element, nil);
      FElementSheets[Index].Sheet.Free;
      FElementSheets[Index] := FElementSheets[High(FElementSheets)];
      SetLength(FElementSheets, Length(FElementSheets) - 1);
      Exit;
    end;
end;

end.
