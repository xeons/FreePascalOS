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
  Shardfield: a space shooter among drifting rocks.

    shardfield

  A dart of a ship turns, thrusts and drifts on a field that wraps round
  at its edges, shooting rocks that break into smaller ones: stone,
  crystal that shatters in three and may leave a pickup, and iron that
  takes several hits. Hunter drones come after the ship in later waves.
  The shield turns blows aside while its energy lasts; pickups give a
  spread of shots, rapid fire, energy or a spare ship. Waves come one
  after another, faster each time, with a storm every fifth. The best
  ten scores are kept in the user's settings.

  The units are in userland/apps/shardfield: Shardfield.Vectors (the
  wrapping field, random numbers), Shardfield.Entities, Shardfield.Shapes,
  Shardfield.Waves, Shardfield.Particles, Shardfield.World (a game, step
  by step, with Shardfield.World.Collisions.inc), Shardfield.Scene and
  Shardfield.Overlay (the look), Shardfield.Sounds, Shardfield.Field (the
  control played on), Shardfield.Settings and Shardfield.MainWindow; the
  score dialogs are shared with Stackwell (userland/apps/arcadekit).
}
program Shardfield;

{$mode objfpc}
{$H+}

uses
  Windowing.Windows,
  Shardfield.MainWindow;

var
  Window: TShardfieldWindow;
begin
  Window := TShardfieldWindow.Create;
  Window.Show;
  RunMessageLoop;
end.
