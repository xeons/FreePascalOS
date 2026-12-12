// The asynchronous Clipboard API: navigator.clipboard over the bed's
// clipboard, gated by user activation.
function activate() {
  userEvent(document.body, new KeyboardEvent("keydown", { key: "a" }));
}
var clipboard = navigator.clipboard;
check("navigator.clipboard is a Clipboard", clipboard instanceof Clipboard && clipboard instanceof EventTarget &&
  navigator.clipboard === clipboard && typeof ClipboardItem === "function");
check("ClipboardItem", (function () {
  var item = new ClipboardItem({ "text/plain": "a", "text/html": "<b>a</b>" });
  return item.types.join() === "text/plain,text/html" && item.presentationStyle === "unspecified" &&
    ClipboardItem.supports("image/png") && !ClipboardItem.supports("text/rtf") && Object.isFrozen(item.types);
})());

var outcomes = {};
function record(name) {
  return [function (value) { outcomes[name] = value === undefined ? "ok" : value; },
    function (error) { outcomes[name] = error.name; }];
}
var r = record("unactivatedWrite");
clipboard.writeText("nope").then(r[0], r[1]);
r = record("unactivatedRead");
clipboard.readText().then(r[0], r[1]);
activate();
r = record("write");
clipboard.writeText("hello").then(r[0], r[1]);
r = record("read");
clipboard.readText().then(r[0], r[1]);
var readItems = null;
clipboard.read().then(function (items) {
  readItems = items;
  return items[0].getType("text/plain");
}).then(function (blob) { return blob.text(); }).then(function (text) { outcomes.itemText = text; });
r = record("writeItem");
clipboard.write([new ClipboardItem({ "text/plain": Promise.resolve("from item") })]).then(r[0], r[1]);
r = record("writeImage");
clipboard.write([new ClipboardItem({ "image/png": new Blob([]) })]).then(r[0], r[1]);
var writeState = null;
navigator.permissions.query({ name: "clipboard-write" }).then(function (status) { writeState = status.state; });

function after() {
  check("without activation the clipboard is refused", outcomes.unactivatedWrite === "NotAllowedError" &&
    outcomes.unactivatedRead === "NotAllowedError");
  check("writeText and readText with activation", outcomes.write === "ok" && outcomes.read === "hello");
  check("read gives a text/plain item", readItems !== null && readItems.length === 1 &&
    readItems[0] instanceof ClipboardItem && outcomes.itemText === "hello");
  check("write takes a text item and refuses others", outcomes.writeItem === "ok" &&
    outcomes.writeImage === "NotAllowedError");
  check("clipboard-write is granted", writeState === "granted");
}
