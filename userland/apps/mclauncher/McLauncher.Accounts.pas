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
  Signing in to play: what is sent to Microsoft's, Xbox Live's and
  Minecraft's services, and what their answers mean.

  1. Microsoft account (OAuth 2.0 device authorization grant, RFC 8628):
     the launcher asks for a code (devicecode), the player enters it at
     microsoft.com/link in any browser and signs in there; the launcher
     asks for the tokens (token) every few seconds until they come.
     Later it trades the refresh token for new tokens (and a new refresh
     token) without the player. The scope is XboxLive.signin and
     offline_access; the client id is an Azure application allowed to
     use Minecraft's services.
  2. Xbox Live: the Microsoft access token for a user token and user
     hash (user.auth.xboxlive.com), that for an XSTS token for Minecraft's
     services (xsts.auth.xboxlive.com, relying party
     rp://api.minecraftservices.com/).
  3. Minecraft: "XBL3.0 x=HASH;XSTS" for a Minecraft access token
     (login_with_xbox), the entitlements (does the account own the
     game?) and the profile (the player's name and id).

  Only the refresh token is kept (McLauncher.Settings); the others last
  a day at most and are made again for every game. Builds on the host
  too (tools/McLauncherTest).
}
unit McLauncher.Accounts;

{$mode objfpc}
{$H+}

interface

const
  DeviceCodeUrl = 'https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode';
  TokenUrl = 'https://login.microsoftonline.com/consumers/oauth2/v2.0/token';
  XboxUserUrl = 'https://user.auth.xboxlive.com/user/authenticate';
  XboxSecurityTokenUrl = 'https://xsts.auth.xboxlive.com/xsts/authorize';
  MinecraftLoginUrl = 'https://api.minecraftservices.com/authentication/login_with_xbox';
  MinecraftEntitlementsUrl = 'https://api.minecraftservices.com/entitlements/mcstore';
  MinecraftProfileUrl = 'https://api.minecraftservices.com/minecraft/profile';
  SignInScope = 'XboxLive.signin offline_access';
  DeviceCodeGrant = 'urn:ietf:params:oauth:grant-type:device_code';

type
  TDeviceCode = record
    DeviceCode: string;
    UserCode: string;
    VerificationUri: string;
    { Seconds: how long the code lasts, how long to wait between asks. }
    ExpiresIn: Integer;
    Interval: Integer;
  end;

  TTokenAnswer = (TokenGranted, TokenPending, TokenSlowDown, TokenDeclined, TokenExpired, TokenRefused);

  TMicrosoftTokens = record
    AccessToken: string;
    RefreshToken: string;
  end;

  TXboxToken = record
    Token: string;
    UserHash: string;
    Xuid: string;
  end;

  TMinecraftAccount = record
    PlayerName: string;
    PlayerId: string;
    AccessToken: string;
    Xuid: string;
  end;

{ Form bodies for DeviceCodeUrl and TokenUrl. }
function DeviceCodeRequest(const ClientId: string): string;
function DeviceTokenRequest(const ClientId, DeviceCode: string): string;
function RefreshTokenRequest(const ClientId, RefreshToken: string): string;

function ParseDeviceCode(const Text: string; out Code: TDeviceCode; out Problem: string): Boolean;
{ A token endpoint's answer (successful or an OAuth error). }
function ParseTokenAnswer(const Text: string; out Tokens: TMicrosoftTokens; out Problem: string): TTokenAnswer;

{ JSON bodies for XboxUserUrl and XboxSecurityTokenUrl. }
function XboxUserRequest(const MicrosoftAccessToken: string): string;
function XboxSecurityTokenRequest(const UserToken: string): string;
function ParseXboxToken(const Text: string; out Token: TXboxToken; out Problem: string): Boolean;
{ Why Xbox Live refused (its XErr code, in words). }
function XboxRefusal(const Text: string): string;

function MinecraftLoginRequest(constref SecurityToken: TXboxToken): string;
function ParseMinecraftLogin(const Text: string; out AccessToken: string; out Problem: string): Boolean;
{ Whether the entitlements list the game. }
function OwnsMinecraft(const Text: string): Boolean;
function ParseProfile(const Text: string; out PlayerName, PlayerId: string; out Problem: string): Boolean;

implementation

uses
  SysUtils,
  Json.Values,
  Json.Parsing,
  Url.FormEncoding;

function FormOf(const Names, Values: array of string): string;
var
  List: TNameValueList;
  Index: Integer;
begin
  List := nil;
  SetLength(List, Length(Names));
  for Index := 0 to High(Names) do
  begin
    List[Index].Name := Names[Index];
    List[Index].Value := Values[Index];
  end;
  Result := SerializeFormEncoded(List);
end;

function DeviceCodeRequest(const ClientId: string): string;
begin
  Result := FormOf(['client_id', 'scope'], [ClientId, SignInScope]);
end;

function DeviceTokenRequest(const ClientId, DeviceCode: string): string;
begin
  Result := FormOf(['grant_type', 'client_id', 'device_code'], [DeviceCodeGrant, ClientId, DeviceCode]);
end;

function RefreshTokenRequest(const ClientId, RefreshToken: string): string;
begin
  Result := FormOf(['grant_type', 'client_id', 'refresh_token', 'scope'],
    ['refresh_token', ClientId, RefreshToken, SignInScope]);
end;

{ Text as a JSON object (nil and Problem when it is not). }
function ParseObject(const Text, What: string; out Problem: string): TJsonValue;
begin
  Problem := '';
  if not TryParseJson(Text, Result) then
    Result := nil
  else if not Result.IsObject then
    FreeAndNil(Result);
  if Result = nil then
    Problem := What + ': the answer is not a JSON object';
end;

function ParseDeviceCode(const Text: string; out Code: TDeviceCode; out Problem: string): Boolean;
var
  Document: TJsonValue;
begin
  Code := Default(TDeviceCode);
  Document := ParseObject(Text, 'device code', Problem);
  if Document = nil then
    Exit(False);
  try
    Code.DeviceCode := Document.GetString('device_code', '');
    Code.UserCode := Document.GetString('user_code', '');
    Code.VerificationUri := Document.GetString('verification_uri', '');
    Code.ExpiresIn := Document.GetInteger('expires_in', 900);
    Code.Interval := Document.GetInteger('interval', 5);
    if Code.Interval < 1 then
      Code.Interval := 5;
    Result := (Code.DeviceCode <> '') and (Code.UserCode <> '') and (Code.VerificationUri <> '');
    if not Result then
      Problem := 'Microsoft gave no code: ' + Document.GetString('error_description',
        Document.GetString('error', 'no reason given'));
  finally
    Document.Free;
  end;
end;

function ParseTokenAnswer(const Text: string; out Tokens: TMicrosoftTokens; out Problem: string): TTokenAnswer;
var
  Document: TJsonValue;
  Error: string;
begin
  Tokens := Default(TMicrosoftTokens);
  Document := ParseObject(Text, 'Microsoft sign-in', Problem);
  if Document = nil then
    Exit(TokenRefused);
  try
    Tokens.AccessToken := Document.GetString('access_token', '');
    Tokens.RefreshToken := Document.GetString('refresh_token', '');
    if Tokens.AccessToken <> '' then
      Exit(TokenGranted);
    Error := Document.GetString('error', '');
    Problem := Document.GetString('error_description', Error);
    if Error = 'authorization_pending' then
      Result := TokenPending
    else if Error = 'slow_down' then
      Result := TokenSlowDown
    else if (Error = 'authorization_declined') or (Error = 'access_denied') then
      Result := TokenDeclined
    else if (Error = 'expired_token') or (Error = 'bad_verification_code') then
      Result := TokenExpired
    else
      Result := TokenRefused;
    if Problem = '' then
      Problem := 'Microsoft gave no token';
  finally
    Document.Free;
  end;
end;

function XboxUserRequest(const MicrosoftAccessToken: string): string;
var
  Request: TJsonObject;
  Properties: TJsonObject;
begin
  Request := TJsonObject.Create;
  try
    Properties := Request.PutObject('Properties');
    Properties.PutString('AuthMethod', 'RPS');
    Properties.PutString('SiteName', 'user.auth.xboxlive.com');
    Properties.PutString('RpsTicket', 'd=' + MicrosoftAccessToken);
    Request.PutString('RelyingParty', 'http://auth.xboxlive.com');
    Request.PutString('TokenType', 'JWT');
    Result := Request.ToJson;
  finally
    Request.Free;
  end;
end;

function XboxSecurityTokenRequest(const UserToken: string): string;
var
  Request: TJsonObject;
  Properties: TJsonObject;
begin
  Request := TJsonObject.Create;
  try
    Properties := Request.PutObject('Properties');
    Properties.PutString('SandboxId', 'RETAIL');
    Properties.PutArray('UserTokens').AddString(UserToken);
    Request.PutString('RelyingParty', 'rp://api.minecraftservices.com/');
    Request.PutString('TokenType', 'JWT');
    Result := Request.ToJson;
  finally
    Request.Free;
  end;
end;

function ParseXboxToken(const Text: string; out Token: TXboxToken; out Problem: string): Boolean;
var
  Document: TJsonValue;
begin
  Token := Default(TXboxToken);
  Document := ParseObject(Text, 'Xbox Live', Problem);
  if Document = nil then
    Exit(False);
  try
    Token.Token := Document.GetString('Token', '');
    Token.UserHash := Document.GetString('DisplayClaims.xui[0].uhs', '');
    Token.Xuid := Document.GetString('DisplayClaims.xui[0].xid', '');
    Result := (Token.Token <> '') and (Token.UserHash <> '');
    if not Result then
      Problem := 'Xbox Live gave no token';
  finally
    Document.Free;
  end;
end;

function XboxRefusal(const Text: string): string;
var
  Document: TJsonValue;
  Code: Int64;
begin
  Result := 'Xbox Live refused the account';
  if not TryParseJson(Text, Document) then
    Exit;
  try
    Code := Document.GetInteger('XErr', 0);
  finally
    Document.Free;
  end;
  case Code of
    2148916227:
      Result := 'the account is banned from Xbox Live';
    2148916233:
      Result := 'the account has no Xbox profile yet: sign in once at xbox.com to make one';
    2148916235:
      Result := 'Xbox Live is not available in the account''s country';
    2148916236, 2148916237:
      Result := 'the account needs adult verification (South Korea) at xbox.com';
    2148916238:
      Result := 'the account belongs to a child: an adult must add it to a Microsoft family';
  end;
end;

function MinecraftLoginRequest(constref SecurityToken: TXboxToken): string;
var
  Request: TJsonObject;
begin
  Request := TJsonObject.Create;
  try
    Request.PutString('identityToken', 'XBL3.0 x=' + SecurityToken.UserHash + ';' + SecurityToken.Token);
    Result := Request.ToJson;
  finally
    Request.Free;
  end;
end;

function ParseMinecraftLogin(const Text: string; out AccessToken: string; out Problem: string): Boolean;
var
  Document: TJsonValue;
begin
  AccessToken := '';
  Document := ParseObject(Text, 'Minecraft sign-in', Problem);
  if Document = nil then
    Exit(False);
  try
    AccessToken := Document.GetString('access_token', '');
    Result := AccessToken <> '';
    if not Result then
      Problem := 'Minecraft''s services gave no token: ' + Document.GetString('errorMessage',
        Document.GetString('error', 'no reason given'));
  finally
    Document.Free;
  end;
end;

function OwnsMinecraft(const Text: string): Boolean;
var
  Document: TJsonValue;
  Items: TJsonArray;
  Index: Integer;
  Name: string;
begin
  Result := False;
  if not TryParseJson(Text, Document) then
    Exit;
  try
    Items := Document.GetArray('items');
    if Items = nil then
      Exit;
    for Index := 0 to Items.Count - 1 do
    begin
      Name := Items[Index].GetString('name', '');
      if (Name = 'game_minecraft') or (Name = 'product_minecraft') then
        Exit(True);
    end;
  finally
    Document.Free;
  end;
end;

function ParseProfile(const Text: string; out PlayerName, PlayerId: string; out Problem: string): Boolean;
var
  Document: TJsonValue;
begin
  PlayerName := '';
  PlayerId := '';
  Document := ParseObject(Text, 'Minecraft profile', Problem);
  if Document = nil then
    Exit(False);
  try
    PlayerName := Document.GetString('name', '');
    PlayerId := Document.GetString('id', '');
    Result := (PlayerName <> '') and (PlayerId <> '');
    if not Result then
      Problem := 'the account has no Minecraft profile yet: choose a player name at minecraft.net';
  finally
    Document.Free;
  end;
end;

end.
