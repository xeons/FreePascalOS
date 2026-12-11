// WebSocketStream (WHATWG WebSockets, the stream API): a connection whose
// messages come as a ReadableStream (strings and Uint8Arrays) and go
// through a WritableStream (strings and buffer sources), over the
// platform's WebSocket (63-websocket.js), so its checks, mixed content
// and connect-src are the same. opened resolves to { readable, writable,
// protocol, extensions }; closed to { closeCode, reason } after a clean
// close, else it rejects with a WebSocketError, as opened does when the
// connection never opened. close({ closeCode, reason }), closing the
// writable and an aborted signal close the connection. Received messages
// are queued without limit (no backpressure on the network).
(function (natives, global, internal) {
  "use strict";
  const WebSocketClass = global.WebSocket;
  if (typeof WebSocketClass !== "function") return;
  const streamData = new WeakMap();

  class WebSocketError extends DOMException {
    constructor(message, init) {
      super(message === undefined ? "" : String(message), "WebSocketError");
      let closeCode = null;
      let reason = "";
      if (init !== undefined && init !== null) {
        if (init.closeCode !== undefined) closeCode = closeCodeOf(init.closeCode, "WebSocketError");
        if (init.reason !== undefined) reason = reasonOf(init.reason, "WebSocketError");
      }
      if (reason !== "" && closeCode === null) closeCode = 1000;
      Object.defineProperty(this, "closeCode", { value: closeCode, enumerable: true });
      Object.defineProperty(this, "reason", { value: reason, enumerable: true });
    }
  }
  internal.finishInterface(WebSocketError, "WebSocketError");

  function closeCodeOf(value, where) {
    const number = Number(value);
    if (!Number.isFinite(number) || number < 0 || number > 65535)
      throw new TypeError("Failed to construct '" + where + "': Value is outside the 'unsigned short' value range.");
    const code = Math.trunc(number);
    if (code !== 1000 && (code < 3000 || code > 4999))
      throw internal.domException("Failed to execute 'close' on '" + where + "': The close code must be either 1000, " +
        "or between 3000 and 4999. " + code + " is neither.", "InvalidAccessError");
    return code;
  }

  function reasonOf(value, where) {
    const text = String(value);
    if (internal.encodeText(text).length > 123)
      throw internal.domException("Failed to execute 'close' on '" + where + "': The close reason must not be " +
        "greater than 123 UTF-8 bytes.", "SyntaxError");
    return text;
  }

  function streamState(object) {
    const state = streamData.get(object);
    if (state === undefined) throw new TypeError("Illegal invocation");
    return state;
  }

  // Closes the socket with the code and reason (or none) once.
  function closeSocket(state, closeCode, reason) {
    if (state.closing) return;
    state.closing = true;
    if (closeCode === null && reason === "") state.socket.close();
    else state.socket.close(closeCode === null ? 1000 : closeCode, reason);
  }

  class WebSocketStream {
    constructor(url, options) {
      if (arguments.length < 1)
        throw new TypeError("Failed to construct 'WebSocketStream': 1 argument required, but only 0 present.");
      let protocols = [];
      let signal = null;
      if (options !== undefined && options !== null) {
        if (options.protocols !== undefined) protocols = Array.from(options.protocols, String);
        if (options.signal !== undefined) signal = options.signal;
      }
      if (signal !== null && signal.aborted) throw signal.reason;
      const socket = new WebSocketClass(String(url), protocols);
      socket.binaryType = "arraybuffer";
      const state = { url: socket.url, socket: socket, closing: false, opened: false, readableController: null };
      streamData.set(this, state);
      let resolveOpened, rejectOpened, resolveClosed, rejectClosed;
      state.openedPromise = new Promise(function (resolve, reject) { resolveOpened = resolve; rejectOpened = reject; });
      state.closedPromise = new Promise(function (resolve, reject) { resolveClosed = resolve; rejectClosed = reject; });
      // Neither rejection is unhandled when nobody waits on it.
      state.openedPromise.catch(function () {});
      state.closedPromise.catch(function () {});
      if (signal !== null) {
        signal.addEventListener("abort", function () {
          if (!state.opened) closeSocket(state, null, "");
        }, { once: true });
      }
      const readable = new ReadableStream({
        start: function (controller) { state.readableController = controller; },
        cancel: function (reason) {
          const error = reason instanceof WebSocketError ? reason : null;
          closeSocket(state, error !== null ? error.closeCode : null, error !== null ? error.reason : "");
        }
      });
      const writable = new WritableStream({
        write: function (chunk) {
          if (typeof chunk !== "string" && !internal.isBufferSource(chunk))
            throw new TypeError("WebSocketStream: a chunk must be a string or a BufferSource.");
          socket.send(chunk);
        },
        close: function () { closeSocket(state, null, ""); },
        abort: function (reason) {
          const error = reason instanceof WebSocketError ? reason : null;
          closeSocket(state, error !== null ? error.closeCode : null, error !== null ? error.reason : "");
        }
      });
      socket.onopen = function () {
        state.opened = true;
        resolveOpened({ readable: readable, writable: writable, protocol: socket.protocol,
          extensions: socket.extensions });
      };
      socket.onmessage = function (event) {
        const data = typeof event.data === "string" ? event.data : new Uint8Array(event.data);
        try { state.readableController.enqueue(data); } catch (error) { /* the readable was cancelled */ }
      };
      socket.onclose = function (event) {
        if (event.wasClean) {
          try { state.readableController.close(); } catch (error) { /* already closed */ }
          resolveClosed({ closeCode: event.code, reason: event.reason });
        } else {
          const error = new WebSocketError("The connection closed abnormally.");
          try { state.readableController.error(error); } catch (ignored) { /* already closed */ }
          if (!state.opened) rejectOpened(error);
          rejectClosed(error);
        }
        if (!state.opened && event.wasClean) rejectOpened(new WebSocketError("The connection closed before it opened."));
      };
    }
    get url() { return streamState(this).url; }
    get opened() { return streamState(this).openedPromise; }
    get closed() { return streamState(this).closedPromise; }
    close(closeInfo) {
      const state = streamState(this);
      let closeCode = null;
      let reason = "";
      if (closeInfo !== undefined && closeInfo !== null) {
        if (closeInfo.closeCode !== undefined) closeCode = closeCodeOf(closeInfo.closeCode, "WebSocketStream");
        if (closeInfo.reason !== undefined) reason = reasonOf(closeInfo.reason, "WebSocketStream");
      }
      closeSocket(state, closeCode, reason);
    }
  }
  internal.finishInterface(WebSocketStream, "WebSocketStream");
})
