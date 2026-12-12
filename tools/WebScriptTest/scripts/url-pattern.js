// URLPattern: constructor strings and dictionaries, groups, wildcards,
// regular expressions, base URLs, canonical pattern strings.
var pattern = new URLPattern({ pathname: "/books/:id" });
check("a named group matches a segment", pattern.test("https://example.com/books/123") &&
  !pattern.test("https://example.com/books/1/2"));
var result = pattern.exec("https://example.com/books/123");
check("exec gives the groups", result.pathname.groups.id === "123" && result.pathname.input === "/books/123" &&
  result.inputs[0] === "https://example.com/books/123");

var full = new URLPattern("https://*.example.com/:section/*/end?q=:query#top");
check("constructor string components", full.protocol === "https" && full.hostname === "*.example.com" &&
  full.pathname === "/:section/*/end" && full.search === "q=:query" && full.hash === "top" && full.port === "");
var matched = full.exec("https://www.example.com/news/a/b/end?q=cats#top");
check("wildcards and groups across components", matched !== null && matched.hostname.groups["0"] === "www" &&
  matched.pathname.groups.section === "news" && matched.pathname.groups["0"] === "a/b" &&
  matched.search.groups.query === "cats");

var relative = new URLPattern("/api/:version(v\\d+)/*", "https://example.com");
check("a relative string with a base URL", relative.protocol === "https" && relative.hostname === "example.com" &&
  relative.test("https://example.com/api/v2/users") && !relative.test("https://example.com/api/latest/users"));
check("hasRegExpGroups", relative.hasRegExpGroups === true && pattern.hasRegExpGroups === false);

var optional = new URLPattern({ pathname: "/files{/:name}?" });
check("optional groups", optional.test({ pathname: "/files" }) && optional.test({ pathname: "/files/a" }));
var repeated = new URLPattern({ pathname: "/:path+" });
check("one or more", repeated.exec({ pathname: "/a/b/c" }).pathname.groups.path === "a/b/c");
var caseless = new URLPattern({ pathname: "/Foo" }, { ignoreCase: true });
check("ignoreCase", caseless.test({ pathname: "/foo" }));
check("default ports are dropped", new URLPattern({ protocol: "https", port: "443" }).port === "");

var errors = 0;
try { new URLPattern("/no-base"); } catch (error) { if (error instanceof TypeError) errors++; }
try { new URLPattern({ pathname: "/:a/:a" }); } catch (error) { if (error instanceof TypeError) errors++; }
try { new URLPattern({ pathname: "/(" }); } catch (error) { if (error instanceof TypeError) errors++; }
check("bad patterns throw TypeError", errors === 3);
