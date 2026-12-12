// The Cookie Store API: window.cookieStore (CookieStore: get, getAll,
// set, delete, onchange) and CookieChangeEvent, in secure contexts,
// over the document's cookies as document.cookie reads and writes them
// (so HttpOnly cookies stay hidden, and what it sets is what
// document.cookie would set: always Secure, SameSite=Strict unless
// told otherwise). Each method answers in a promise; a change made
// through the store, or found when the store is next used, fires a
// change event with the cookies changed and deleted.
(function (natives, global, internal) {
  "use strict";
  if (!global.isSecureContext || global.document === undefined) return;
  const token = internal.token;
  const cookieDescriptor = Object.getOwnPropertyDescriptor(global.Document.prototype, "cookie");
  if (cookieDescriptor === undefined) return;
  const readCookies = cookieDescriptor.get;
  const writeCookie = cookieDescriptor.set;
  const maxCookieSize = 4096;

  // The document's cookies as name/value items, in document.cookie's
  // order.
  function cookieList() {
    const text = readCookies.call(global.document);
    const list = [];
    if (text === "") return list;
    for (const pair of text.split("; ")) {
      const equals = pair.indexOf("=");
      if (equals < 0) list.push({ name: "", value: pair });
      else list.push({ name: pair.slice(0, equals), value: pair.slice(equals + 1) });
    }
    return list;
  }

  // ---- CookieChangeEvent ----

  const changeData = new WeakMap();
  class CookieChangeEvent extends Event {
    constructor(type, eventInitDict) {
      if (arguments.length < 1) throw new TypeError("Failed to construct 'CookieChangeEvent': 1 argument required.");
      super(type, eventInitDict);
      const init = eventInitDict == null ? {} : eventInitDict;
      changeData.set(this, {
        changed: Object.freeze(init.changed === undefined ? [] : Array.from(init.changed)),
        deleted: Object.freeze(init.deleted === undefined ? [] : Array.from(init.deleted))
      });
    }
    get changed() {
      const data = changeData.get(this);
      if (data === undefined) throw new TypeError("Illegal invocation");
      return data.changed;
    }
    get deleted() {
      const data = changeData.get(this);
      if (data === undefined) throw new TypeError("Illegal invocation");
      return data.deleted;
    }
  }
  internal.finishInterface(CookieChangeEvent, "CookieChangeEvent");

  // ---- CookieStore ----

  let lastSeen = null;
  let store = null;

  // Compares the cookies with what the store saw last and fires a change
  // event (in a task) for what differs.
  function noticeChanges() {
    const now = cookieList();
    if (lastSeen === null) {
      lastSeen = now;
      return;
    }
    const before = new Map(lastSeen.map(function (item) { return [item.name, item.value]; }));
    const after = new Map(now.map(function (item) { return [item.name, item.value]; }));
    const changed = [];
    const deleted = [];
    for (const [name, value] of after)
      if (before.get(name) !== value) changed.push({ name: name, value: value });
    for (const [name, value] of before)
      if (!after.has(name)) deleted.push({ name: name, value: value });
    lastSeen = now;
    if (changed.length === 0 && deleted.length === 0) return;
    internal.queueEnvironmentTask(function () {
      internal.fire(store, new CookieChangeEvent("change", { changed: changed, deleted: deleted }));
    });
  }

  function hasForbiddenCharacter(text) {
    for (let index = 0; index < text.length; index++) {
      const code = text.charCodeAt(index);
      if (code === 0x3b || code === 0x7f || (code <= 0x1f && code !== 0x09)) return true;
    }
    return false;
  }

  // The name and url of get and getAll's argument; a url must be the
  // document's own.
  function queryOf(what, argument) {
    if (argument === undefined) return { name: undefined };
    if (argument === null || typeof argument !== "object") return { name: String(argument) };
    const query = { name: argument.name === undefined ? undefined : String(argument.name) };
    if (argument.url !== undefined) {
      const url = new URL(String(argument.url), global.document.baseURI);
      if (url.href.split("#")[0] !== global.document.URL.split("#")[0])
        throw new TypeError("Failed to execute '" + what + "' on 'CookieStore': URL must match the document URL.");
    }
    return query;
  }

  function reject(error) { return Promise.reject(error); }

  // The Set-Cookie string for set (Cookie Store "set a cookie").
  function cookieString(init) {
    const name = String(init.name);
    const value = String(init.value);
    if (hasForbiddenCharacter(name) || hasForbiddenCharacter(value))
      throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie name or value contains an invalid " +
        "character.");
    if (name === "" && value.indexOf("=") >= 0)
      throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie value cannot contain '=' if the " +
        "name is empty.");
    if (name === "" && value === "")
      throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie name and value both cannot be empty.");
    if (name.length + value.length > maxCookieSize)
      throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie name and value are too long.");
    const lowerName = name.toLowerCase();
    let text = (name === "" ? value : name + "=" + value);
    const domain = init.domain === undefined || init.domain === null ? null : String(init.domain);
    if (domain !== null) {
      if (domain.charAt(0) === ".")
        throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie domain cannot start with '.'.");
      const host = global.location.hostname;
      if (host !== domain && !host.endsWith("." + domain))
        throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie domain must domain-match the " +
          "current host.");
      if (domain.length > 1024)
        throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie domain is too long.");
      text += "; Domain=" + domain;
    }
    let path = init.path === undefined ? "/" : String(init.path);
    if (path.charAt(0) !== "/")
      throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie path must start with '/'.");
    if (path.charAt(path.length - 1) !== "/") path += "/";
    if (path.length > 1024)
      throw new TypeError("Failed to execute 'set' on 'CookieStore': Cookie path is too long.");
    if (lowerName.startsWith("__host-") && (domain !== null || path !== "/"))
      throw new TypeError("Failed to execute 'set' on 'CookieStore': __Host- cookies need no domain and the " +
        "path '/'.");
    text += "; Path=" + path;
    if (init.expires !== undefined && init.expires !== null)
      text += "; Expires=" + new Date(Number(init.expires)).toUTCString();
    const sameSite = init.sameSite === undefined ? "strict" : String(init.sameSite);
    if (["strict", "lax", "none"].indexOf(sameSite) < 0)
      throw new TypeError("Failed to execute 'set' on 'CookieStore': The provided value '" + sameSite +
        "' is not a valid enum value of type CookieSameSite.");
    text += "; SameSite=" + sameSite.charAt(0).toUpperCase() + sameSite.slice(1) + "; Secure";
    if (init.partitioned === true) text += "; Partitioned";
    return text;
  }

  class CookieStore extends EventTarget {
    constructor(key) {
      if (key !== token) internal.illegal();
      super();
    }
    get(nameOrOptions) {
      if (arguments.length === 0 || (nameOrOptions !== null && typeof nameOrOptions === "object" &&
        nameOrOptions.name === undefined && nameOrOptions.url === undefined))
        return reject(new TypeError("Failed to execute 'get' on 'CookieStore': Options must not be empty."));
      let query;
      try {
        query = queryOf("get", nameOrOptions);
      } catch (error) {
        return reject(error);
      }
      noticeChanges();
      const list = cookieList().filter(function (item) { return query.name === undefined || item.name === query.name; });
      return Promise.resolve(list.length === 0 ? null : list[0]);
    }
    getAll(nameOrOptions) {
      let query;
      try {
        query = queryOf("getAll", nameOrOptions);
      } catch (error) {
        return reject(error);
      }
      noticeChanges();
      return Promise.resolve(cookieList().filter(function (item) {
        return query.name === undefined || item.name === query.name;
      }));
    }
    set(nameOrOptions, value) {
      let init;
      if (nameOrOptions !== null && typeof nameOrOptions === "object") {
        init = nameOrOptions;
        if (init.name === undefined || init.value === undefined)
          return reject(new TypeError("Failed to execute 'set' on 'CookieStore': name and value are required."));
      } else {
        if (arguments.length < 2)
          return reject(new TypeError("Failed to execute 'set' on 'CookieStore': 2 arguments required."));
        init = { name: nameOrOptions, value: value };
      }
      let text;
      try {
        text = cookieString(init);
      } catch (error) {
        return reject(error);
      }
      noticeChanges();
      writeCookie.call(global.document, text);
      noticeChanges();
      return Promise.resolve(undefined);
    }
    delete(nameOrOptions) {
      if (arguments.length === 0)
        return reject(new TypeError("Failed to execute 'delete' on 'CookieStore': 1 argument required."));
      const options = nameOrOptions !== null && typeof nameOrOptions === "object" ? nameOrOptions :
        { name: nameOrOptions };
      let text;
      try {
        text = cookieString({ name: options.name === undefined ? "" : options.name, value: "",
          domain: options.domain, path: options.path, partitioned: options.partitioned, expires: 0 });
      } catch (error) {
        if (String(options.name) === "") return Promise.resolve(undefined);
        return reject(error);
      }
      noticeChanges();
      writeCookie.call(global.document, text);
      noticeChanges();
      return Promise.resolve(undefined);
    }
  }
  internal.defineHandler(CookieStore.prototype, "change");
  internal.finishInterface(CookieStore, "CookieStore");

  store = new CookieStore(token);
  Object.defineProperty(global, "cookieStore", {
    get: { cookieStore() { return store; } }.cookieStore, configurable: true, enumerable: true });
})
