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

  Parts are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{ Everything in libcontentblocking.so (the build compiles this unit). }
unit ContentBlocking.Contents;

{$mode objfpc}
{$H+}

interface

uses
  ContentBlocking.RequestTypes,
  ContentBlocking.Hashing,
  ContentBlocking.Hostnames,
  ContentBlocking.StringSets,
  ContentBlocking.Preprocessor,
  ContentBlocking.LineKinds,
  ContentBlocking.NetworkFilters,
  ContentBlocking.FilterOptions,
  ContentBlocking.TokenChoice,
  ContentBlocking.RegexFilters,
  ContentBlocking.NetworkParser,
  ContentBlocking.ImageFormat,
  ContentBlocking.ByteBuffers,
  ContentBlocking.ImageBuilder,
  ContentBlocking.Images,
  ContentBlocking.RequestDetails,
  ContentBlocking.PatternMatching,
  ContentBlocking.NetworkMatcher,
  ContentBlocking.NetworkCompiler,
  ContentBlocking.CosmeticCompiler,
  ContentBlocking.CosmeticMatcher,
  ContentBlocking.ListCompiler,
  ContentBlocking.HostnameParts,
  ContentBlocking.DynamicRules,
  ContentBlocking.SiteSwitches,
  ContentBlocking.TrustedSites,
  ContentBlocking.Firewall,
  ContentBlocking.ListCatalogue,
  ContentBlocking.ListSchedule,
  ContentBlocking.UserImages,
  ContentBlocking.FilterOrigins,
  ContentBlocking.Backups,
  ContentBlocking.PickerFilters,
  ContentBlocking.Events,
  ContentBlocking.Resources,
  ContentBlocking.Modifiers,
  ContentBlocking.Scriptlets,
  ContentBlocking.ListIncludes;

implementation

end.
