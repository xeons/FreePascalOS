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
  The Media Player's lines on its standard output: what it opened,
  played and was told, one line each (the QEMU test and the screenshot
  plans follow them).
}
unit MediaPlayer.Output;

{$mode objfpc}
{$H+}

interface

procedure Say(const Text: string);

implementation

uses
  Sys.Streams;

procedure Say(const Text: string);
begin
  PrintStringLine('mediaplayer: ' + Text);
  FlushStream(StandardOutput);
end;

end.
