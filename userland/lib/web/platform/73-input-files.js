// A file input's files (HTML Standard 4.10.5.1.18): HTMLInputElement's
// files as a FileList of File objects over the files the user chose (a
// file chooser or a drop, Web.Dom.FormControls). The same FileList is
// returned until the choice changes; null for other input types.
(function (natives, global, internal) {
  "use strict";
  const InputPrototype = global.HTMLInputElement.prototype;
  const typeDescriptor = Object.getOwnPropertyDescriptor(InputPrototype, "type");

  const listItems = new WeakMap();
  class FileList {
    constructor(key, items) {
      if (key !== internal.token) internal.illegal();
      listItems.set(this, items);
      for (let index = 0; index < items.length; index++)
        Object.defineProperty(this, index, { value: items[index], enumerable: true, configurable: true });
    }
    get length() {
      const items = listItems.get(this);
      if (items === undefined) throw new TypeError("Illegal invocation");
      return items.length;
    }
    item(index) {
      const items = listItems.get(this);
      if (items === undefined) throw new TypeError("Illegal invocation");
      const position = Number(index) >>> 0;
      return position < items.length ? items[position] : null;
    }
    *[Symbol.iterator]() {
      const items = listItems.get(this);
      if (items === undefined) throw new TypeError("Illegal invocation");
      for (let index = 0; index < items.length; index++) yield items[index];
    }
  }
  internal.finishInterface(FileList, "FileList");

  // The list made for each input, with the version of the choice it shows.
  const shown = new WeakMap();
  // Lists assigned by script (input.files = dataTransfer.files) stand
  // until the user chooses again.
  function listOf(input) {
    const version = natives.inputFilesVersion(input);
    const cached = shown.get(input);
    if (cached !== undefined && cached.version === version) return cached.list;
    const files = natives.inputFiles(input).map(function (entry) {
      return internal.makeFile(entry[3], entry[1], entry[0], entry[2]);
    });
    const list = new FileList(internal.token, files);
    shown.set(input, { version: version, list: list });
    return list;
  }

  Object.defineProperty(InputPrototype, "files", {
    get: function () {
      if (typeDescriptor.get.call(this) !== "file") return null;
      return listOf(this);
    },
    set: function (value) {
      if (typeDescriptor.get.call(this) !== "file" || value === null || value === undefined) return;
      if (!(value instanceof FileList)) throw new TypeError("Failed to set the 'files' property on " +
        "'HTMLInputElement': The provided value is not of type 'FileList'.");
      const files = Array.from(value);
      natives.setInputFiles(this, files.map(function (file) {
        return [file.name, file.type, file.lastModified, internal.blobBytes(file)];
      }));
      shown.set(this, { version: natives.inputFilesVersion(this), list: value });
    },
    enumerable: true,
    configurable: true
  });

  // A drop's files (DataTransfer.files): the same FileList each time.
  const transferFiles = new WeakMap();
  Object.defineProperty(global.DataTransfer.prototype, "files", {
    get: function () {
      let list = transferFiles.get(this);
      if (list === undefined) {
        list = new FileList(internal.token, natives.dataTransferFiles(this).map(function (entry) {
          return internal.makeFile(entry[3], entry[1], entry[0], entry[2]);
        }));
        transferFiles.set(this, list);
      }
      return list;
    },
    enumerable: true,
    configurable: true
  });

  // For DataTransfer and the like: a FileList over Files.
  internal.makeFileList = function (files) { return new FileList(internal.token, Array.from(files)); };
})
