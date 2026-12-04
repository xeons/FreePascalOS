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
  The session manager's events in the Security channel of the system's
  log (source "session", Sys.Logging), besides the lines of its own log
  (Session.Report), which reach the System channel through the service
  manager.
}
unit Session.Events;

{$mode objfpc}
{$H+}

interface

const
  SessionEventLoggedOn = 1;
  SessionEventLogOnRefused = 2;
  SessionEventUnlocked = 3;
  SessionEventUnlockRefused = 4;

implementation

end.
