import "./web_export_local_picker.js";
import "./web_export_range_fs.js";

const root = "/webgames";
const saveStorage = "/userfs/aetherkiri";
const saves = saveStorage + "/savedata";
const godotStorage = "/userfs/godot/app_userdata/Aether";
const yurisMigrationMarker = ".aether-yuris-migrated";
const yurisNonSaveFiles = new Set([
  yurisMigrationMarker, ".DS_Store", "Thumbs.db", "desktop.ini", "aetherkiri-engine.log", "krkr.console.log",
]);

export function createRangeLibrary(module, persist, storage, record) {
  globalThis.AetherKiriInstallRangeFS(module);
  const fs = module.FS;
  const mounted = new Map();
  const mounting = new Map();

  function unmount(id) {
    module.aetherKiriUnmountRangeGame(root + "/" + id);
    for (const url of mounted.get(id)?.urls ?? []) URL.revokeObjectURL(url);
    mounted.delete(id);
  }

  function mount(id, files, skipSavedata = false) {
    unmount(id);
    const urls = [];
    try {
      const manifest = files.map(({ path, file }) => {
        const blobUrl = URL.createObjectURL(file);
        urls.push(blobUrl);
        return { path, blobUrl, size: file.size, mtimeMs: file.lastModified };
      });
      module.aetherKiriMountRangeGame(root + "/" + id, { skipSavedata }, { files: manifest });
      mounted.set(id, { urls });
    } catch (error) {
      for (const url of urls) URL.revokeObjectURL(url);
      throw error;
    }
  }

  // Godot Web uses IDBFS mounted at /userfs. Flutter mounts its own bank
  // below /userfs so the two apps never reconcile overlapping file trees.
  function originalSaveEntries(prefix) {
    return new Promise((resolve, reject) => {
      let absent = false;
      const request = indexedDB.open("/userfs");
      request.onupgradeneeded = () => {
        absent = true;
        request.transaction.abort();
      };
      request.onerror = () => absent ? resolve([]) : reject(request.error);
      request.onsuccess = () => {
        const original = request.result;
        if (!original.objectStoreNames.contains("FILE_DATA")) {
          original.close();
          resolve([]);
          return;
        }
        const rows = [];
        const transaction = original.transaction("FILE_DATA", "readonly");
        const cursor = transaction.objectStore("FILE_DATA").openCursor(
          IDBKeyRange.bound(prefix, prefix + "\uffff"),
        );
        cursor.onsuccess = () => {
          const item = cursor.result;
          if (!item) return;
          rows.push([item.key, item.value]);
          item.continue();
        };
        transaction.oncomplete = () => {
          original.close();
          resolve(rows);
        };
        transaction.onabort = () => {
          original.close();
          reject(transaction.error);
        };
      };
    });
  }

  function isSavePath(relative) {
    return relative.split("/").every((part) => part && part !== "." && part !== ".." && !/[\\\0]/.test(part));
  }

  function writeSave(path, data, added) {
    fs.mkdirTree(path.slice(0, path.lastIndexOf("/")));
    added?.push(path);
    fs.writeFile(path, data);
  }

  async function copyGodotSaves(source, target, mark, accept, added) {
    if (fs.analyzePath(mark).exists) return;
    for (const [path, value] of await originalSaveEntries(source)) {
      const relative = path.slice(source.length);
      if (!path.startsWith(source) || !isSavePath(relative) || (accept && !accept(relative))) continue;
      const destination = target + relative;
      if (fs.isDir(value.mode)) fs.mkdirTree(destination);
      else if (fs.isFile(value.mode) && value.contents && !fs.analyzePath(destination).exists) {
        writeSave(destination, value.contents, added);
      }
    }
    writeSave(mark, "", added);
  }

  async function seedGodot(id, runtime) {
    const rangeSaves = saves + "/" + id + "/";
    await copyGodotSaves(rangeSaves, rangeSaves, "/userfs/aetherkiri/imported-godot/" + id);
    if (runtime === "systemc" || runtime === "kaguya") {
      const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(root + "/" + id));
      const hash = Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0"))
        .join("");
      // SystemC uses the first 24 hex digits. KaGuYa uses the full project-path hash.
      const legacy = runtime === "systemc" ? "/systemc_games/" + hash.slice(0, 24) + "/systemc/"
                                           : "/kaguya/" + hash + "/";
      const accept = runtime === "kaguya" ? (path) => path === "profile.json" || path === "Save" ||
        path.startsWith("Save/") || /^slot--?\d+\.json$/.test(path) : undefined;
      await copyGodotSaves(godotStorage + legacy, storage + legacy,
        storage + "/imported-godot-" + runtime + "/" + id, accept);
    }
  }

  function isYurisSave(path) {
    const parts = path.split("/");
    return parts[0] !== "cache" && !yurisNonSaveFiles.has(parts.at(-1));
  }

  function hasYurisSaves(target, parent = "") {
    if (!fs.analyzePath(target + "/" + parent).exists) return false;
    return fs.readdir(target + "/" + parent).some((name) => {
      if (name === "." || name === "..") return false;
      const path = parent + name;
      return isYurisSave(path) && (fs.isDir(fs.stat(target + "/" + path).mode)
        ? hasYurisSaves(target, path + "/") : true);
    });
  }

  function hasYurisBank(target) {
    const marker = target + "/" + yurisMigrationMarker;
    return (fs.analyzePath(marker).exists && fs.isFile(fs.stat(marker).mode)) || hasYurisSaves(target);
  }

  function isYurisLocalEntry(path) {
    return path === yurisMigrationMarker || isYurisSave(path);
  }

  async function copyPortableYurisSaves(target, files, added) {
    // Stage reads before publishing any files. A slot and its sidecar
    // must survive storage errors as a unit.
    const pending = [];
    for (const { path, file } of files) {
      pending.push([target + "/" + path, new Uint8Array(await file.arrayBuffer())]);
    }
    for (const [destination, bytes] of pending) {
      if (fs.analyzePath(destination).exists) throw new Error("The imported YU-RIS saves overlap.");
      writeSave(destination, bytes, added);
    }
  }

  async function mountWithSaves(id, files, runtime) {
    if (runtime !== "yuris") {
      await seedGodot(id, runtime);
      mount(id, files);
      return;
    }
    const target = saves + "/" + id;
    // The marker and its bank must be committed by the same IDBFS transaction.
    const imports = saveStorage + "/imported-godot-yuris/" + id;
    const selection = imports + "/selected";
    const sourceFiles = files.filter(({ path }) => !/^savedata\//i.test(path));
    if (fs.analyzePath(selection).exists) {
      mount(id, sourceFiles);
      return;
    }
    const portable = files.filter(({ path }) => /^savedata\//i.test(path))
      .map(({ path, file }) => ({ path: path.slice("savedata/".length), file }))
      .filter(({ path }) => isSavePath(path) && isYurisLocalEntry(path));
    // Keep each YU-RIS bank together. Mixing a newer .sd with an older
    // .sd.yuris sidecar can make the native slot unreadable.
    const added = [];
    try {
      if (!hasYurisBank(target)) {
        if (portable.length) {
          await copyPortableYurisSaves(target, portable, added);
        } else {
          await copyGodotSaves(target + "/", target + "/", imports + "/portable", isYurisLocalEntry, added);
          if (!hasYurisBank(target)) {
            const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(root + "/" + id));
            const hash = Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0")).join("");
            await copyGodotSaves(godotStorage + "/yuris/" + hash + "/", target + "/", imports + "/legacy", isYurisSave, added);
          }
        }
      }
      mount(id, sourceFiles);
      // An empty, migrated bank is authoritative. Remember the selection
      // after every save is deleted so a later launch never reimports slots.
      writeSave(selection, "", added);
      await persist();
    } catch (error) {
      for (const path of added.reverse()) {
        if (fs.analyzePath(path).exists) fs.unlink(path);
      }
      throw error;
    }
  }

  function serializeMount(id, operation) {
    const pending = Promise.resolve(mounting.get(id)).catch(() => {}).then(operation).finally(() => {
      if (mounting.get(id) === pending) mounting.delete(id);
    });
    mounting.set(id, pending);
    return pending;
  }

  async function restore(id, path, detectRuntime) {
    if (mounting.has(id)) {
      await mounting.get(id);
      return restore(id, path, detectRuntime);
    }
    if (mounted.has(id)) return mounted.get(id).runtime;
    return serializeMount(id, async () => {
      const saved = await record(id);
      // Existing Flutter KiriKiri cards stored the file list directly.
      const files = Array.isArray(saved) ? saved : saved?.files;
      if (!files) throw new Error("Select this game again to renew access to its files.");
      mount(id, files, true);
      try {
        // An older package may have classified this game before its provider was available.
        await mountWithSaves(id, files, detectRuntime(path));
        mounted.get(id).runtime = saved.runtime;
        return saved.runtime;
      } catch (error) {
        unmount(id);
        throw error;
      }
    });
  }

  return {
    async add(name, type, files, detectRuntime) {
      files.sort((a, b) => a.path.localeCompare(b.path));
      const id = globalThis.AetherKiriLocalGameId(name, type,
        files.map(({ path, file }) => ({ path, size: file.size })));
      const path = root + "/" + id + (type === "Archive" ? "/" + files[0].path : "");
      return serializeMount(id, async () => {
        mount(id, files, true);
        let accepted = false;
        try {
          const runtime = detectRuntime(path);
          if (!runtime) return null;
          await mountWithSaves(id, files, runtime);
          mounted.get(id).runtime = runtime;
          await record(id, { files, runtime });
          await persist();
          accepted = true;
          return { path, title: name };
        } finally {
          if (!accepted) unmount(id);
        }
      });
    },
    restore,
  };
}
