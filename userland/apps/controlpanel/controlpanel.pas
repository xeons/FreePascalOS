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
  controlpanel - the system's settings, in a window

  controlpanel [PAGE]

  A list of pages on the left and the page chosen on the right, with OK,
  Cancel and Apply:

    display    each display's resolution and scale (kept only when
               "Keep these settings?" is answered in time)
    mouse      the pointer's speed and acceleration, left-handed buttons
    keyboard   the layout, the key repeat's delay and rate
    sound      each output's volume and mute, the default output
    datetime   the time zone, the date and time ("date" works too)
    network    each interface's address (DHCP, static or none), whether
               it is on, the DNS servers and search domain, and how it
               is doing (state, lease, counters), as it changes
    users      adding and removing users, passwords, full names, groups
    lock       locking the screen after a while, and on waking
    appearance the theme and the accent colour
    background what is behind the desktop's icons: the drawn design, a
               picture (fill, fit, stretch, tile, centre), a solid
               colour or a slideshow of a folder's pictures
    power      the power profile, the batteries, how the processors'
               clocks are driven and (an administrator's) their range
    processors the processors' layout (packages, cores, threads, kinds
               of core, caches, memory nodes), taking one offline, the
               scheduling groups, isolated processors and the real-time
               limit of the next boots
    devices    what the Device Manager shows, and buttons that open it
               (by type, the devices without a driver, the resources)
    problems   whether a dialog shows when a program stops working,
               and the problem reports kept in /var/crash

  PAGE opens that page first. The window can be resized and maximized
  (down to the size the pages were made for; a page taller than the
  room scrolls up and down), and opens where it was last, as large,
  maximized if it was (the user's settings, group ControlPanel). The display, mouse and keyboard settings
  go to the display server; the mouse's and keyboard's are kept in the
  user's settings, the display's in the system's. The time zone, the
  clock, the volumes, the network's settings and the accounts are
  changed by the system settings service, which asks for an
  administrator's password where it must (SystemPanels.Administrator).
  Units in userland/apps/controlpanel.

  Prints what happens, a line each:

    page NAME              a page is shown
    place NAME X Y         where a control is on the screen (pixels)
    applied WHAT           a page's changes were made (display, mouse,
                           keyboard, volume, default output, time-zone,
                           clock, network NAME METHOD [ADDRESS [via
                           GATEWAY]] up|down, dns SERVERS|automatic
                           [DOMAIN])
    network-interface NAME METHOD up|down CONDITION [ADDRESS]
                           an interface on the Network page, as loaded
    network-state NAME CONDITION [ADDRESS]
                           ...and its state whenever it changes
                           (CONDITION: connected, connecting, failed,
                           no-link, unconfigured, disabled)
    network-chosen NAME    another interface was chosen in the list
    keep-asked SECONDS     "Keep these settings?" appeared
    keep-countdown N       ...and N seconds are left
    kept / reverted        the display's settings were kept, or went back
    password-asked TITLE   a password is asked for
    dialog TITLE           a user dialog appeared
    user-added NAME, user-removed NAME, password-changed NAME,
    user-changed NAME      an account was changed
    refused CODE ERROR     the system settings service refused a request
    processors N packages P cores C online O isolated I
                           the Processors page read the layout
    group NAME WEIGHT QUOTA MEMBERS
                           a scheduling group, when the groups change
    applied power-profile NAME, applied performance-limits MIN MAX,
    applied processor N online|offline, applied isolcpus LIST,
    applied realtimelimit PERCENT
                           a Power or Processors change was made
    scale P                the window's scale is now P percent
    size W H               the window was resized to W x H (logical
                           units; its places follow)
    maximized / minimized / restored
                           the window's state, as the server says it
    closed / cancelled     the window was closed (OK or its close
                           button), or Cancel was pressed
}
program ControlPanel;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  ControlPanel.Report,
  ControlPanel.MainWindow;

var
  Window: TControlPanelWindow;
begin
  Window := TControlPanelWindow.Create;
  Window.ShowWhereItWas;
  if ParamCount >= 1 then
  begin
    if not Window.ShowPageNamed(LowerCase(ParamStr(1))) then
    begin
      Say('unknown page ' + ParamStr(1));
      Window.ShowPage(0);
    end;
  end
  else
    Window.ShowPage(0);
  RunMessageLoop;
end.
