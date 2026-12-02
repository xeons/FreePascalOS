# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""C headers generated from FreePascalOS's Pascal declarations (see
scripts/make-c-headers.py):

    pascal_source   the tokenizer: comments, directives, includes
    declarations    the parser: constants, records, types, routines
    expressions     constant expressions: their values and their C form
    names           Pascal names to C names
    translation     the declarations resolved for C: values, names, types
    header_writer   the C header
    layout_test     a C and a Pascal program printing layouts and values
    name_check      the FPOS_/fpos_ names C sources use, all declared
    interfaces      the headers there are, and their C names that differ
                    from the rule
"""


class TranslationError(Exception):
    """A declaration the generator cannot translate to C, with where it is."""

    def __init__(self, location, message):
        super().__init__('%s: %s' % (location, message))
        self.location = location
