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
  Signing in, over the network (the requests and answers are
  McLauncher.Accounts'): the Microsoft account by a code entered in a
  browser, or again with the refresh token kept from last time; then
  Xbox Live, XSTS and Minecraft's services, the game's ownership and the
  player's profile.
}
unit McLauncher.SignIn;

{$mode objfpc}
{$H+}

interface

uses
  McLauncher.Accounts,
  McLauncher.Web;

type
  { Whether to stop waiting (the player cancelled). }
  TStopCheck = function: Boolean of object;

function RequestDeviceCode(Web: TWebClient; const ClientId: string; out Code: TDeviceCode;
  out Problem: string): Boolean;
{ Asks for the tokens until the player has entered the code and signed
  in, declined, the code expired or Stopped says so. }
function WaitForSignIn(Web: TWebClient; const ClientId: string; constref Code: TDeviceCode; Stopped: TStopCheck;
  out Tokens: TMicrosoftTokens; out Problem: string): Boolean;
{ New tokens (and a new refresh token) for RefreshToken. }
function RefreshSignIn(Web: TWebClient; const ClientId, RefreshToken: string; out Tokens: TMicrosoftTokens;
  out Problem: string): Boolean;
{ From the Microsoft access token to Minecraft's: the player's account,
  if it owns the game and has a profile. }
function SignInToMinecraft(Web: TWebClient; const MicrosoftAccessToken: string; out Account: TMinecraftAccount;
  out Problem: string): Boolean;

implementation

uses
  SysUtils;

function AnswerProblem(const What: string; constref Answer: TWebAnswer): string;
begin
  if Answer.Status = 0 then
    Result := What + ': ' + Answer.Problem
  else
    Result := Format('%s: the server answered %d', [What, Answer.Status]);
end;

function RequestDeviceCode(Web: TWebClient; const ClientId: string; out Code: TDeviceCode;
  out Problem: string): Boolean;
var
  Answer: TWebAnswer;
begin
  Code := Default(TDeviceCode);
  Answer := Web.PostForm(DeviceCodeUrl, DeviceCodeRequest(ClientId));
  if Answer.Status = 0 then
  begin
    Problem := AnswerProblem('Microsoft sign-in', Answer);
    Exit(False);
  end;
  Result := ParseDeviceCode(Answer.Text, Code, Problem);
end;

function WaitForSignIn(Web: TWebClient; const ClientId: string; constref Code: TDeviceCode; Stopped: TStopCheck;
  out Tokens: TMicrosoftTokens; out Problem: string): Boolean;
var
  Answer: TWebAnswer;
  Interval: Integer;
  Deadline: QWord;
  Waited: Integer;
begin
  Result := False;
  Tokens := Default(TMicrosoftTokens);
  Interval := Code.Interval;
  Deadline := GetTickCount64 + QWord(Code.ExpiresIn) * 1000;
  while GetTickCount64 < Deadline do
  begin
    { Wait the interval a tenth of a second at a time, to stop at once. }
    for Waited := 1 to Interval * 10 do
    begin
      if Stopped() then
      begin
        Problem := 'signing in was cancelled';
        Exit;
      end;
      Sleep(100);
    end;
    Answer := Web.PostForm(TokenUrl, DeviceTokenRequest(ClientId, Code.DeviceCode));
    if Answer.Status = 0 then
    begin
      Problem := AnswerProblem('Microsoft sign-in', Answer);
      Exit;
    end;
    case ParseTokenAnswer(Answer.Text, Tokens, Problem) of
      TokenGranted:
        Exit(True);
      TokenPending:
        ;
      TokenSlowDown:
        Inc(Interval, 5);
      TokenDeclined:
        begin
          Problem := 'the sign-in was declined';
          Exit;
        end;
      TokenExpired:
        begin
          Problem := 'the code expired: sign in again';
          Exit;
        end;
    else
      Exit;
    end;
  end;
  Problem := 'the code expired: sign in again';
end;

function RefreshSignIn(Web: TWebClient; const ClientId, RefreshToken: string; out Tokens: TMicrosoftTokens;
  out Problem: string): Boolean;
var
  Answer: TWebAnswer;
begin
  Tokens := Default(TMicrosoftTokens);
  Answer := Web.PostForm(TokenUrl, RefreshTokenRequest(ClientId, RefreshToken));
  if Answer.Status = 0 then
  begin
    Problem := AnswerProblem('Microsoft sign-in', Answer);
    Exit(False);
  end;
  Result := ParseTokenAnswer(Answer.Text, Tokens, Problem) = TokenGranted;
  if not Result then
    Problem := 'the Microsoft account must be signed in again (' + Problem + ')';
end;

function XboxStep(Web: TWebClient; const Url, Body, What: string; out Token: TXboxToken;
  out Problem: string): Boolean;
var
  Answer: TWebAnswer;
begin
  Token := Default(TXboxToken);
  Answer := Web.PostJson(Url, Body);
  if Answer.Status = 401 then
  begin
    Problem := XboxRefusal(Answer.Text);
    Exit(False);
  end;
  if Answer.Status <> 200 then
  begin
    Problem := AnswerProblem(What, Answer);
    Exit(False);
  end;
  Result := ParseXboxToken(Answer.Text, Token, Problem);
end;

function SignInToMinecraft(Web: TWebClient; const MicrosoftAccessToken: string; out Account: TMinecraftAccount;
  out Problem: string): Boolean;
var
  UserToken: TXboxToken;
  SecurityToken: TXboxToken;
  Answer: TWebAnswer;
begin
  Result := False;
  Account := Default(TMinecraftAccount);
  if not XboxStep(Web, XboxUserUrl, XboxUserRequest(MicrosoftAccessToken), 'Xbox Live', UserToken, Problem) then
    Exit;
  if not XboxStep(Web, XboxSecurityTokenUrl, XboxSecurityTokenRequest(UserToken.Token), 'Xbox Live (XSTS)',
     SecurityToken, Problem) then
    Exit;
  Account.Xuid := SecurityToken.Xuid;
  Answer := Web.PostJson(MinecraftLoginUrl, MinecraftLoginRequest(SecurityToken));
  if (Answer.Status = 0) or ((Answer.Status <> 200) and (Answer.Text = '')) then
  begin
    Problem := AnswerProblem('Minecraft''s services', Answer);
    Exit;
  end;
  if not ParseMinecraftLogin(Answer.Text, Account.AccessToken, Problem) then
    Exit;
  Answer := Web.Get(MinecraftEntitlementsUrl, Account.AccessToken);
  if Answer.Status <> 200 then
  begin
    Problem := AnswerProblem('Minecraft''s entitlements', Answer);
    Exit;
  end;
  if not OwnsMinecraft(Answer.Text) then
  begin
    Problem := 'this account does not own Minecraft: Java Edition';
    Exit;
  end;
  Answer := Web.Get(MinecraftProfileUrl, Account.AccessToken);
  if Answer.Status = 0 then
  begin
    Problem := AnswerProblem('Minecraft profile', Answer);
    Exit;
  end;
  Result := ParseProfile(Answer.Text, Account.PlayerName, Account.PlayerId, Problem);
end;

end.
