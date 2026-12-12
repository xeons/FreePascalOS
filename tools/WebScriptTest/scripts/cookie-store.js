// The Cookie Store API over the document's cookies.
check("cookieStore is a CookieStore", cookieStore instanceof CookieStore && cookieStore instanceof EventTarget &&
  typeof CookieChangeEvent === "function");
var results = {};
var events = [];
cookieStore.onchange = function (event) {
  events.push(event.changed.map(function (c) { return c.name + "=" + c.value; }).join() + "/" +
    event.deleted.map(function (c) { return c.name; }).join());
};
cookieStore.set("flavor", "oatmeal").then(function () {
  results.cookie = document.cookie;
  return cookieStore.get("flavor");
}).then(function (item) {
  results.got = item;
  return cookieStore.set({ name: "second", value: "2", path: "/dir" });
}).then(function () {
  return cookieStore.getAll();
}).then(function (list) {
  results.all = list.map(function (c) { return c.name; }).join();
  return cookieStore.delete("flavor");
}).then(function () {
  return cookieStore.get("flavor");
}).then(function (item) { results.afterDelete = item; });
cookieStore.set("bad;name", "x").catch(function (e) { results.badName = e.name; });
cookieStore.set({ name: "x", value: "y", domain: ".example.test" }).catch(function (e) { results.badDomain = e.name; });
cookieStore.get().catch(function (e) { results.noName = e.name; });

function after() {
  check("set writes a cookie document.cookie sees", (results.cookie || "").indexOf("flavor=oatmeal") >= 0);
  check("get finds it", results.got !== null && results.got !== undefined && results.got.name === "flavor" &&
    results.got.value === "oatmeal");
  check("getAll lists them", results.all !== undefined && results.all.indexOf("flavor") >= 0 &&
    results.all.indexOf("second") >= 0);
  check("delete removes it", results.afterDelete === null);
  check("invalid names, domains and empty queries are refused", results.badName === "TypeError" &&
    results.badDomain === "TypeError" && results.noName === "TypeError");
  check("change events tell what changed", events[0] === "flavor=oatmeal/" && events.indexOf("/flavor") > 0);
}
