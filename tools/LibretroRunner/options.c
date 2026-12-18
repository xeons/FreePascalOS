/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

/*
 * Core options: the core declares them (SET_VARIABLES, SET_CORE_OPTIONS
 * and the _INTL and _V2 forms) with their default values; the command
 * line's -o KEY=VALUE overrides a default, also for options the core
 * declares later. GET_VARIABLE answers with the value.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "runner.h"

#define OPTIONS_MAXIMUM 1024

struct option {
	char *key;
	char *value;
	bool from_command_line;
};

static struct option options[OPTIONS_MAXIMUM];
static unsigned option_count;
static bool changed;

static struct option *option_find(const char *key)
{
	for (unsigned index = 0; index < option_count; index++)
		if (strcmp(options[index].key, key) == 0)
			return &options[index];
	return NULL;
}

/* The core's default: kept unless the command line set the option. */
static void option_declare(const char *key, const char *default_value)
{
	if (!key || !default_value)
		return;
	struct option *option = option_find(key);
	if (option) {
		if (!option->from_command_line) {
			free(option->value);
			option->value = strdup(default_value);
		}
		return;
	}
	if (option_count == OPTIONS_MAXIMUM)
		return;
	options[option_count].key = strdup(key);
	options[option_count].value = strdup(default_value);
	options[option_count].from_command_line = false;
	option_count++;
}

bool option_set_from_argument(const char *key_and_value)
{
	const char *equals = strchr(key_and_value, '=');
	if (!equals || equals == key_and_value || option_count == OPTIONS_MAXIMUM)
		return false;
	char *key = strndup(key_and_value, (size_t)(equals - key_and_value));
	struct option *option = option_find(key);
	if (!option) {
		option = &options[option_count++];
		option->key = key;
	} else {
		free(key);
		free(option->value);
	}
	option->value = strdup(equals + 1);
	option->from_command_line = true;
	changed = true;
	return true;
}

/* "Description; first|second|third": the first value is the default. */
void options_set_variables(const struct retro_variable *variables)
{
	for (; variables && variables->key; variables++) {
		const char *values = variables->value ? strstr(variables->value, "; ") : NULL;
		if (!values)
			continue;
		values += 2;
		const char *bar = strchr(values, '|');
		char *first = bar ? strndup(values, (size_t)(bar - values)) : strdup(values);
		option_declare(variables->key, first);
		free(first);
	}
}

static const char *default_or_first(const char *default_value, const struct retro_core_option_value *values)
{
	if (default_value)
		return default_value;
	return values[0].value;
}

void options_set_definitions(const struct retro_core_option_definition *definitions)
{
	for (; definitions && definitions->key; definitions++)
		option_declare(definitions->key, default_or_first(definitions->default_value, definitions->values));
}

void options_set_v2(const struct retro_core_options_v2 *core_options)
{
	if (!core_options)
		return;
	const struct retro_core_option_v2_definition *definition = core_options->definitions;
	for (; definition && definition->key; definition++)
		option_declare(definition->key, default_or_first(definition->default_value, definition->values));
}

bool option_get(struct retro_variable *variable)
{
	struct option *option = option_find(variable->key);
	if (!option) {
		variable->value = NULL;
		return false;
	}
	variable->value = option->value;
	return true;
}

/* Set by the command line: the core reads them again at its first frame. */
bool options_changed(void)
{
	bool answer = changed;
	changed = false;
	return answer;
}

void options_report(void)
{
	for (unsigned index = 0; index < option_count; index++)
		report("option %s=%s", options[index].key, options[index].value);
}
