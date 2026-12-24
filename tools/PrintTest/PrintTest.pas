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
  The print service's protocol units on the host (make print-test):
    - IPP (RFC 8010): a Get-Printer-Attributes request encoded byte for
      byte as RFC 8010's own example of the encoding lays it out
      (attributes-charset, attributes-natural-language, printer-uri,
      requested-attributes with two values), a response with integer,
      enum, boolean, resolution, range, text with language and a
      collection decoded, malformed messages refused;
    - PWG raster (PWG 5102.4) and URF: the line compression on lines
      with runs, literals and repeated lines (bytes as CUPS's
      cups_raster_update/compress writes them), the 1796-byte page
      header's fields at their offsets, a two-page document read back;
      URF's file header and page header;
    - HTTP/1.1 over a byte transport: a request's bytes, responses with
      Content-Length, chunked (with extensions and a trailer), a
      100 Continue first, bytes split at every place, keep-alive (two
      answers in one read), the end of the stream;
    - printer URIs;
    - eSCL: a scanner's capabilities (the virtual printer's, and an
      HP-like one with a feeder and namespaces of its own), the
      settings chosen from them, ScanSettings and its elements, a job's
      Location; JPEG pages made into a PDF (the frame header's size,
      every xref offset at its object).
}
program PrintTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  TestChecks,
  Ipp.Messages,
  Ipp.Http,
  Pwg.Raster,
  Escl.Protocol,
  Scan.Documents,
  Dnssd.Messages;

type
  { Gives the bytes it holds Step at a time. }
  TCannedTransport = class(TByteTransport)
  public
    Incoming: TBytes;
    Written: TBytes;
    Step: LongInt;
    function Write(const Data: TBytes): LongInt; override;
    function Read(Capacity: LongInt; TimeoutMilliseconds: LongInt; out Data: TBytes): LongInt; override;
  end;

function TCannedTransport.Write(const Data: TBytes): LongInt;
begin
  Written := Concat(Written, Data);
  Result := ErrorNone;
end;

function TCannedTransport.Read(Capacity: LongInt; TimeoutMilliseconds: LongInt; out Data: TBytes): LongInt;
var
  Count: LongInt;
begin
  Count := Step;
  if (Count <= 0) or (Count > Capacity) then
    Count := Capacity;
  if Count > Length(Incoming) then
    Count := Length(Incoming);
  Data := Copy(Incoming, 0, Count);
  Delete(Incoming, 0, Count);
  Result := ErrorNone;
end;

function Raw(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Text <> '' then
    Move(Text[1], Result[0], Length(Text));
end;

function Hex(const Bytes: TBytes): string;
begin
  if Length(Bytes) = 0 then
    Exit('');
  Result := BytesToHex(@Bytes[0], Length(Bytes));
end;

procedure TestIppEncoding;
var
  Request: TIppMessage;
  Attribute: TIppAttribute;
  Expected: string;
begin
  Request := TIppMessage.Create(IppGetPrinterAttributes, 1);
  try
    Request.AddRequestHeader('ipp://printer.example.com/ipp/print', '');
    Attribute := Request.AddText(IppTagOperation, 'requested-attributes', IppTagKeyword, 'copies-supported');
    Attribute.Add(IppTagKeyword, IppText('document-format-supported'));
    Expected :=
      '0200' + '000b' + '00000001' + '01' +
      '47' + '0012' + Hex(Raw('attributes-charset')) + '0005' + Hex(Raw('utf-8')) +
      '48' + '001b' + Hex(Raw('attributes-natural-language')) + '0002' + Hex(Raw('en')) +
      '45' + '000b' + Hex(Raw('printer-uri')) + '0023' + Hex(Raw('ipp://printer.example.com/ipp/print')) +
      '44' + '0014' + Hex(Raw('requested-attributes')) + '0010' + Hex(Raw('copies-supported')) +
      '44' + '0000' + '0019' + Hex(Raw('document-format-supported')) +
      '03';
    Check(LowerCase(Hex(Request.Encode)) = LowerCase(Expected), 'ipp: Get-Printer-Attributes encoded as RFC 8010 lays it out');
  finally
    Request.Free;
  end;
end;

procedure TestIppDecoding;
var
  Response, Decoded: TIppMessage;
  Attribute: TIppAttribute;
  Bytes: TBytes;
  Collection: TIppAttribute;
begin
  Response := TIppMessage.Create(IppStatusOk, 7);
  try
    Response.AddText(IppTagOperation, 'attributes-charset', IppTagCharset, 'utf-8');
    Response.AddInteger(IppTagPrinter, 'printer-state', IppTagEnum, IppPrinterIdle);
    Response.AddInteger(IppTagPrinter, 'copies-default', IppTagInteger, 1);
    Response.AddBoolean(IppTagPrinter, 'color-supported', True);
    Attribute := Response.Add(IppTagPrinter, 'pwg-raster-document-resolution-supported', IppTagResolution,
      IppResolution(300, 300, 3));
    Attribute.Add(IppTagResolution, IppResolution(600, 600, 3));
    Response.Add(IppTagPrinter, 'copies-supported', IppTagRange, IppRange(1, 99));
    Response.Add(IppTagPrinter, 'printer-info', IppTagTextWithLanguage,
      Concat([0, 2], IppText('en'), [0, 6], IppText('Office')));
    Collection := Response.Add(IppTagPrinter, 'media-col-default', IppTagBeginCollection, nil);
    Collection.Add(IppTagMemberName, IppText('media-size'));
    Collection.Add(IppTagBeginCollection, nil);
    Collection.Add(IppTagMemberName, IppText('x-dimension'));
    Collection.Add(IppTagInteger, IppInteger(21590));
    Collection.Add(IppTagEndCollection, nil);
    Collection.Add(IppTagEndCollection, nil);
    Attribute := Response.AddText(IppTagPrinter, 'document-format-supported', IppTagMimeType, 'application/pdf');
    Attribute.Add(IppTagMimeType, IppText('image/pwg-raster'));
    Response.Data := Raw('trailing data');
    Bytes := Response.Encode;
  finally
    Response.Free;
  end;
  Decoded := TIppMessage.Decode(Bytes);
  try
    Check((Decoded.Code = IppStatusOk) and (Decoded.RequestId = 7) and (Decoded.VersionMajor = 2),
      'ipp: the response''s status and request id');
    Check(Decoded.Find('printer-state', IppTagPrinter).AsInteger = IppPrinterIdle, 'ipp: an enum');
    Check(Decoded.Find('color-supported').AsBoolean, 'ipp: a boolean');
    Attribute := Decoded.Find('pwg-raster-document-resolution-supported');
    Check((Attribute.Count = 2) and (Attribute.Texts = '300x300dpi,600x600dpi'), 'ipp: resolutions, two values');
    Check(Decoded.Find('copies-supported').AsText = '1-99', 'ipp: a range');
    Check(Decoded.Find('printer-info').AsText = 'Office', 'ipp: text with a language');
    Attribute := Decoded.Find('media-col-default');
    Check((Attribute <> nil) and (Attribute.Count = 7) and (Attribute.Values[4].Tag = IppTagInteger),
      'ipp: a collection kept whole, nested');
    Check(Decoded.Find('document-format-supported').HasText('image/pwg-raster'), 'ipp: the attribute after a collection');
    Check(Decoded.Find('x-dimension') = nil, 'ipp: a collection''s members are no attributes');
    Check(Raw('trailing data')[0] = Decoded.Data[0], 'ipp: the document data after the end tag');
  finally
    Decoded.Free;
  end;
  try
    TIppMessage.Decode(Copy(Bytes, 0, 20)).Free;
    Check(False, 'ipp: a cut message is refused');
  except
    on EIppMessage do
      Check(True, 'ipp: a cut message is refused');
  end;
  try
    TIppMessage.Decode(TBytes.Create(2, 0, 0, 0, 0, 0, 0, 1, $01, $47, 0, 0, 0, $40)).Free;
    Check(False, 'ipp: a value past the message is refused');
  except
    on EIppMessage do
      Check(True, 'ipp: a value past the message is refused');
  end;
end;

function GrayPage(Width, Height: LongInt; const Rows: array of string): TRasterPage;
var
  Y, X: LongInt;
begin
  Result := Default(TRasterPage);
  Result.Width := Width;
  Result.Height := Height;
  Result.Resolution := 300;
  SetLength(Result.Pixels, Width * Height);
  for Y := 0 to Height - 1 do
    for X := 0 to Width - 1 do
      Result.Pixels[Y * Width + X] := StrToInt('$' + Copy(Rows[Y], X * 2 + 1, 2));
end;

function BigEndian(const Bytes: TBytes; Offset: LongInt): LongWord;
begin
  Result := (LongWord(Bytes[Offset]) shl 24) or (LongWord(Bytes[Offset + 1]) shl 16) or
    (LongWord(Bytes[Offset + 2]) shl 8) or Bytes[Offset + 3];
end;

procedure TestRaster;
var
  Page: TRasterPage;
  Pages, Back: TRasterPages;
  Data, Header: TBytes;
  Offset: LongInt;
  Pixels: TBytes;
  Media: TRasterMedia;
begin
  { Line 0: a run of 3, two literals, a run of 3; lines 1 and 2 repeat
    line 0; line 3: all different. }
  Page := GrayPage(8, 4, ['FFFFFF0102000000', 'FFFFFF0102000000', 'FFFFFF0102000000', '0102030405060708']);
  Data := CompressRasterLines(Page);
  Check(LowerCase(Hex(Data)) = '02' + '02ff' + 'ff0102' + '0200' + '00' + 'f9' + '0102030405060708',
    'raster: runs, literals and repeated lines as CUPS compresses them');
  Offset := 0;
  Check(DecompressRasterLines(Data, Offset, 8, 4, 1, Pixels) and (Offset = Length(Data)) and
    CompareMem(@Pixels[0], @Page.Pixels[0], 32), 'raster: the lines read back');
  Page := GrayPage(3, 1, ['0A0A0B']);
  Check(LowerCase(Hex(CompressRasterLines(Page))) = '00' + '010a' + '000b', 'raster: a run then a last single pixel');
  Media := LetterMedia;
  Page := BlankPage(Media, 75, True);
  Page.Pixels[3 * (10 * Page.Width + 10)] := 0;
  Pages := nil;
  Insert(Page, Pages, 0);
  Page := BlankPage(Media, 75, True);
  Insert(Page, Pages, 1);
  Data := EncodePwgRaster(Pages, Media);
  Check(Copy(Data, 0, 4)[0] = Ord('R'), 'raster: the RaS2 sync word');
  Header := Copy(Data, 4, PwgHeaderBytes);
  Check((BigEndian(Header, 276) = 75) and (BigEndian(Header, 280) = 75), 'raster: HWResolution at 276');
  Check((BigEndian(Header, 352) = 612) and (BigEndian(Header, 356) = 792), 'raster: PageSize at 352 (points)');
  Check((BigEndian(Header, 372) = 637) and (BigEndian(Header, 376) = 825), 'raster: Width and Height at 372');
  Check((BigEndian(Header, 384) = 8) and (BigEndian(Header, 388) = 24) and (BigEndian(Header, 392) = 637 * 3),
    'raster: bits per colour, per pixel, bytes per line');
  Check((BigEndian(Header, 400) = PwgColorSpaceRgb) and (BigEndian(Header, 420) = 3), 'raster: sRGB, three colours');
  Check((BigEndian(Header, 452) = 2) and (Header[1732] = Ord('n')), 'raster: TotalPageCount, the media''s PWG name');
  Check(DecodePwgRaster(Data, Back) and (Length(Back) = 2) and (Back[0].Width = 637) and Back[0].IsColor and
    (Back[0].Pixels[3 * (10 * 637 + 10)] = 0) and (Back[0].Pixels[3 * (10 * 637 + 11)] = 255),
    'raster: a two-page document read back');
  Data := EncodeUrf(Pages);
  Check((Copy(Data, 0, 7)[6] = Ord('T')) and (Data[7] = 0) and (BigEndian(Data, 8) = 2), 'urf: UNIRAST and the page count');
  Check((Data[12] = 24) and (Data[13] = 1) and (BigEndian(Data, 12 + 12) = 637) and (BigEndian(Data, 12 + 16) = 825) and
    (BigEndian(Data, 12 + 20) = 75), 'urf: the page header (bits, sRGB, size, resolution)');
end;

procedure TestHttp;
var
  Transport: TCannedTransport;
  Connection: THttpConnection;
  Response: THttpResponse;
  Status, Step: LongInt;
  Wire: string;
  AllSplits: Boolean;
begin
  Check(BytesToHex(@HttpRequestBytes('POST', 'localhost', '/ipp/print', [], 'application/ipp', Raw('ab'))[0], 10) =
    BytesToHex(@Raw('POST /ipp/print HTTP/1.1')[0], 10), 'http: the request line');
  Wire := 'HTTP/1.1 100 Continue'#13#10#13#10 +
    'HTTP/1.1 200 OK'#13#10'Content-Type: application/ipp'#13#10'Transfer-Encoding: chunked'#13#10#13#10 +
    '5;ext=1'#13#10'hello'#13#10'6'#13#10' world'#13#10'0'#13#10'X-Trailer: 1'#13#10#13#10 +
    'HTTP/1.1 201 Created'#13#10'Location: /eSCL/ScanJobs/7'#13#10'Content-Length: 0'#13#10#13#10;
  AllSplits := True;
  for Step := 1 to 9 do
  begin
    Transport := TCannedTransport.Create;
    Connection := THttpConnection.Create(Transport, 'localhost');
    try
      Transport.Incoming := Raw(Wire);
      Transport.Step := Step;
      Status := Connection.Exchange('POST', '/ipp/print', 'application/ipp', Raw('x'), 1000, Response);
      if (Status <> ErrorNone) or (Response.Status <> 200) or (Length(Response.Body) <> 11) or
         (HttpField(Response, 'Content-Type') <> 'application/ipp') then
        AllSplits := False;
      Status := Connection.Exchange('POST', '/eSCL/ScanJobs', 'text/xml', nil, 1000, Response);
      if (Status <> ErrorNone) or (Response.Status <> 201) or (HttpField(Response, 'location') <> '/eSCL/ScanJobs/7') then
        AllSplits := False;
    finally
      Connection.Free;
      Transport.Free;
    end;
  end;
  Check(AllSplits, 'http: 100 Continue, chunked with an extension and a trailer, keep-alive, at every split');
  Transport := TCannedTransport.Create;
  Connection := THttpConnection.Create(Transport, 'printer:631');
  try
    Transport.Incoming := Raw('HTTP/1.0 200 OK'#13#10#13#10'to the end');
    Status := Connection.Exchange('GET', '/', '', nil, 1000, Response);
    Check((Status = ErrorNone) and (Length(Response.Body) = 10), 'http: a body up to the end of the stream');
    Check(Pos('Host: printer:631'#13#10, string(PChar(@Transport.Written[0]))) > 0, 'http: the Host field');
    Transport.Incoming := Raw('HTTP/1.1 200 OK'#13#10'Content-Length: 50'#13#10#13#10'short');
    Status := Connection.Exchange('GET', '/', '', nil, 1000, Response);
    Check(Status = ErrorNotConnected, 'http: a body cut short is an error');
    Transport.Incoming := Raw('garbage'#13#10);
    Check(Connection.Exchange('GET', '/', '', nil, 1000, Response) = ErrorInvalidArgument, 'http: no HTTP answer');
  finally
    Connection.Free;
    Transport.Free;
  end;
end;

procedure TestPrinterUris;
var
  Uri: TPrinterUri;
begin
  Check(ParsePrinterUri('ipp://10.0.2.2:8631/ipp/print', Uri) and (Uri.Host = '10.0.2.2') and (Uri.Port = 8631) and
    (Uri.Path = '/ipp/print'), 'uri: host, port, path');
  Check(ParsePrinterUri('ipp://printer.local', Uri) and (Uri.Port = 631) and (Uri.Path = '/ipp/print'),
    'uri: IPP''s port and path by default');
  Check(ParsePrinterUri('http://[fe80::1]/eSCL', Uri) and (Uri.Host = 'fe80::1') and (Uri.Port = 80), 'uri: IPv6, http');
  Check(not ParsePrinterUri('lpd://printer/queue', Uri), 'uri: other schemes are refused');
  Check(ParsePrinterUri('ipps://printer.local/ipp/print', Uri) and Uri.Secure and (Uri.Port = 631),
    'uri: ipps on 631 over TLS');
  Check(ParsePrinterUri('https://scanner/eSCL', Uri) and Uri.Secure and (Uri.Port = 443), 'uri: https on 443');
  Check(ParsePrinterUri('ipp://printer', Uri) and not Uri.Secure, 'uri: ipp is not TLS');
end;

function HexBytes(const Hex: string): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Hex) div 2);
  for Index := 0 to High(Result) do
    Result[Index] := StrToInt('$' + Copy(Hex, 2 * Index + 1, 2));
end;

procedure TestDnssd;
const
  { A printer's answer as responders give it: the PTR, then SRV, TXT, A
    and AAAA as additional records, names compressed. }
  Answer = '000084000000000100000004045F697070045F746370056C6F63616C00000C00010000007800110E4F6666696365205072' +
    '696E746572C00CC027002180010000007800100000000021B7077072696E746572C016C0270010800100000078002209747874' +
    '766572733D310C72703D6970702F7072696E740A74793D4D6F64656C2058C04A000180010000007800040A000202C04A001C80' +
    '01000000780010FE800000000000000000000000000001';
var
  Query: TBytes;
  Records: TDnssdRecords;
  Services: TDiscoveredServices;
  Lines: TStringArray;
  Truncated: TBytes;
begin
  Query := BuildBrowseQuery($1230, ['_ipp._tcp.local']);
  CheckBytes(@Query[0], Length(Query), '123000000001000000000000045F697070045F746370056C6F63616C00000C8001',
    'dns-sd: a browse query asks PTR with the unicast-response bit');
  Query := BuildBrowseQuery(1, PrinterServiceTypes);
  Check((Length(Query) > 12) and (Query[5] = 2), 'dns-sd: one question for each service type');
  Check(ParseDnssdResponse(HexBytes(Answer), Records) and (Length(Records) = 5), 'dns-sd: the answer''s five records');
  Check((Records[0].RecordType = DnssdTypePtr) and (Records[0].Target = 'Office Printer._ipp._tcp.local'),
    'dns-sd: PTR to the instance');
  Check((Records[1].RecordType = DnssdTypeSrv) and (Records[1].Port = 8631) and (Records[1].Target = 'printer.local'),
    'dns-sd: SRV host and port through compressed names');
  Check((Records[4].RecordType = DnssdTypeAaaa) and (Records[4].Address = 'fe80:0:0:0:0:0:0:1'), 'dns-sd: AAAA');
  Services := nil;
  MergeDnssdRecords(Records, PrinterServiceTypes, Services);
  Check((Length(Services) = 1) and (Services[0].InstanceLabel = 'Office Printer') and Services[0].HasSrv and
    Services[0].HasTxt and (Length(Services[0].Addresses) = 2), 'dns-sd: one printer with all it needs');
  Check(ServiceUri(Services[0]) = 'ipp://10.0.2.2:8631/ipp/print', 'dns-sd: its URI from the A record and rp');
  Lines := DiscoveredLines(Services);
  Check((Length(Lines) = 1) and (Lines[0] = 'Office Printer'#9'ipp://10.0.2.2:8631/ipp/print'#9'Model X'),
    'dns-sd: the listing line');
  Services := nil;
  MergeDnssdRecords(Records, ScannerServiceTypes, Services);
  Check(Length(Services) = 0, 'dns-sd: printers are not scanners');
  Services := nil;
  SetLength(Services, 1);
  Services[0].ServiceType := '_uscans._tcp.local';
  Services[0].Port := 443;
  Services[0].Addresses := ['fe80::2'];
  Services[0].Texts := ['rs=/eSCL'];
  Check(ServiceUri(Services[0]) = 'https://[fe80::2]:443/eSCL', 'dns-sd: an eSCL scanner over TLS, IPv6');
  Truncated := Copy(HexBytes(Answer), 0, 60);
  Check(not ParseDnssdResponse(Truncated, Records), 'dns-sd: a cut answer is refused');
  Check(not ParseDnssdResponse(Query, Records), 'dns-sd: a query is not an answer');
  Check(InstanceLabelOf('Lab\032Printer\.2._ipp._tcp.local') = 'Lab Printer.2', 'dns-sd: escapes undone');
end;

procedure TestEscl;
const
  Virtual = '<?xml version="1.0"?><scan:ScannerCapabilities xmlns:scan="x" xmlns:pwg="y">' +
    '<pwg:MakeAndModel>FreePascalOS Virtual Scanner</pwg:MakeAndModel><scan:Platen><scan:PlatenInputCaps>' +
    '<scan:MaxWidth>2550</scan:MaxWidth><scan:MaxHeight>3508</scan:MaxHeight><scan:SettingProfiles><scan:SettingProfile>' +
    '<scan:ColorModes><scan:ColorMode>RGB24</scan:ColorMode><scan:ColorMode>Grayscale8</scan:ColorMode></scan:ColorModes>' +
    '<scan:DocumentFormats><pwg:DocumentFormat>image/jpeg</pwg:DocumentFormat></scan:DocumentFormats>' +
    '<scan:SupportedResolutions><scan:DiscreteResolutions><scan:DiscreteResolution><scan:XResolution>75</scan:XResolution>' +
    '</scan:DiscreteResolution><scan:DiscreteResolution><scan:XResolution>150</scan:XResolution></scan:DiscreteResolution>' +
    '<scan:DiscreteResolution><scan:XResolution>300</scan:XResolution></scan:DiscreteResolution></scan:DiscreteResolutions>' +
    '</scan:SupportedResolutions></scan:SettingProfile></scan:SettingProfiles></scan:PlatenInputCaps></scan:Platen>' +
    '</scan:ScannerCapabilities>';
  FeederOnly = '<e:ScannerCapabilities xmlns:e="z"><e:Adf><e:AdfSimplexInputCaps><e:MaxWidth>2550</e:MaxWidth>' +
    '<e:MaxHeight>4200</e:MaxHeight><e:SettingProfiles><e:SettingProfile><e:ColorModes><e:ColorMode>Grayscale8</e:ColorMode>' +
    '</e:ColorModes><e:DocumentFormats><p:DocumentFormat>application/pdf</p:DocumentFormat>' +
    '<e:DocumentFormatExt>image/jpeg</e:DocumentFormatExt></e:DocumentFormats></e:SettingProfile></e:SettingProfiles>' +
    '</e:AdfSimplexInputCaps></e:Adf></e:ScannerCapabilities>';
var
  Capabilities: TScanCapabilities;
  Settings: TScanSettings;
  Xml: string;
begin
  Check(ParseScanCapabilities(Virtual, Capabilities) and Capabilities.HasPlaten and not Capabilities.HasFeeder and
    (Capabilities.MaximumWidth = 2550) and (Capabilities.MaximumHeight = 3508) and
    (Capabilities.MakeAndModel = 'FreePascalOS Virtual Scanner'), 'escl: the flatbed''s size, the make and model');
  Check((Length(Capabilities.ColorModes) = 2) and (Length(Capabilities.Resolutions) = 3) and
    (Capabilities.Resolutions[2] = 300) and TextHas(Capabilities.Formats, 'image/jpeg'),
    'escl: colour modes, resolutions, formats');
  Settings := ChooseScanSettings(Capabilities, 200, 'gray', 'application/pdf');
  Check((Settings.Resolution = 150) and (Settings.ColorMode = 'Grayscale8') and (Settings.Format = 'image/jpeg') and
    (Settings.Source = 'Platen') and (Settings.Height = 3508), 'escl: the nearest settings the scanner has');
  Xml := ScanSettingsXml(Settings);
  Check((XmlElement(Xml, 'XResolution') = '150') and (XmlElement(Xml, 'ColorMode') = 'Grayscale8') and
    (XmlElement(Xml, 'InputSource') = 'Platen') and (XmlElement(Xml, 'Width') = '2550') and
    (XmlElement(Xml, 'ContentRegionUnits') = 'escl:ThreeHundredthsOfInches') and (Pos(EsclNamespace, Xml) > 0),
    'escl: ScanSettings');
  Check(ParseScanCapabilities(FeederOnly, Capabilities) and Capabilities.HasFeeder and not Capabilities.HasPlaten and
    (Capabilities.MaximumHeight = 4200) and TextHas(Capabilities.Formats, 'application/pdf'),
    'escl: a feeder-only scanner, other prefixes');
  Settings := ChooseScanSettings(Capabilities, 300, 'color', 'application/pdf');
  Check((Settings.Source = 'Feeder') and (Settings.ColorMode = 'Grayscale8') and (Settings.Format = 'application/pdf'),
    'escl: the feeder, its only colour mode, PDF it offers');
  Check(LocationPath('http://192.168.1.5:80/eSCL/ScanJobs/a1b2/') = '/eSCL/ScanJobs/a1b2', 'escl: an absolute Location');
  Check(LocationPath('/eSCL/ScanJobs/7') = '/eSCL/ScanJobs/7', 'escl: a Location path');
end;

procedure TestScanPdf;
var
  Jpeg, Pdf: TBytes;
  Pages: TScannedPages;
  Width, Height, Components, Index, Offset, Count: LongInt;
  Text, XrefText: string;
  AllAtObjects: Boolean;
begin
  { SOI, an APP0 to skip, SOF0 of 640 x 480, 3 components, EOI. }
  Jpeg := TBytes.Create($FF, $D8, $FF, $E0, 0, 4, 0, 0, $FF, $C0, 0, 17, 8, $01, $E0, $02, $80, 3,
    1, $22, 0, 2, $11, 1, 3, $11, 1, $FF, $D9);
  Check(JpegSize(Jpeg, Width, Height, Components) and (Width = 640) and (Height = 480) and (Components = 3),
    'scan: the JPEG frame header''s size');
  Pages := nil;
  Insert(Jpeg, Pages, 0);
  Insert(Jpeg, Pages, 1);
  Pdf := JpegPagesToPdf(Pages, 150);
  SetLength(Text, Length(Pdf));
  Move(Pdf[0], Text[1], Length(Pdf));
  Check((Copy(Text, 1, 8) = '%PDF-1.4') and (Pos('/Count 2', Text) > 0) and (Pos('/Filter /DCTDecode', Text) > 0) and
    (Pos('/MediaBox [0 0 307.20 230.40]', Text) > 0) and (Copy(Text, Length(Text) - 4, 4) = '%EOF'),
    'scan: a PDF of two JPEG pages at their size');
  XrefText := Copy(Text, Pos('xref'#10, Text) + 5, MaxInt);
  Count := StrToIntDef(Copy(XrefText, 3, Pos(#10, XrefText) - 3), 0);
  AllAtObjects := Count = 9;
  XrefText := Copy(XrefText, Pos(#10, XrefText) + 1 + 20, MaxInt);
  for Index := 1 to Count - 1 do
  begin
    Offset := StrToIntDef(Copy(XrefText, 1, 10), -1);
    if Copy(Text, Offset + 1, Length(IntToStr(Index)) + 6) <> IntToStr(Index) + ' 0 obj' then
      AllAtObjects := False;
    XrefText := Copy(XrefText, 21, MaxInt);
  end;
  Check(AllAtObjects, 'scan: every xref offset is at its object');
end;

begin
  TestEscl;
  TestScanPdf;
  TestIppEncoding;
  TestIppDecoding;
  TestRaster;
  TestHttp;
  TestPrinterUris;
  TestDnssd;
  FinishChecks('Print test');
end.
