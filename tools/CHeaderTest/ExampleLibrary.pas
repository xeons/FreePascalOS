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
  ExampleInterface's routines exported under the names example.h gives
  them (make c-header-example-test).
}
library ExampleLibrary;

{$mode objfpc}

uses
  ExampleInterface;

exports
  ExampleCreateCounter name 'example_create_counter',
  ExampleDestroyCounter name 'example_destroy_counter',
  ExampleStep name 'example_step',
  ExampleAddPoints name 'example_add_points',
  ExampleVisitValues name 'example_visit_values',
  ExampleGreet name 'example_greet';

end.
