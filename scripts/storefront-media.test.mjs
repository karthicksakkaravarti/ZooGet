import assert from "node:assert/strict";
import { resolveObjectURL } from "node:buffer";
import test from "node:test";
import { defaultDesign, makeBlock, mediaUrl, isStoreDesign } from "../packages/core/src/store-design.ts";
import { DraftMedia } from "../apps/web/src/components/storefront-media.ts";

// A commit can reuse IDs across tabs and blocks. Ensure a tab image never replaces a banner.
const tab = { group: "tabs", id: "all" };
const banner = { group: "blocks", id: "all" };
const file = new File(["input"], "shop.png", { type: "image/png" });
const image = (design, target) => design[target.group].find(row => row.id === target.id).image;

function setup(t) {
  const media = new DraftMedia();
  const gates = [];
  const original = { Image: globalThis.Image, document: globalThis.document };
  globalThis.Image = class {
    naturalWidth = 3600;
    naturalHeight = 1200;
    decode() {
      const gate = Promise.withResolvers();
      gates.push(gate);
      return gate.promise;
    }
  };
  globalThis.document = {
    createElement(tag) {
      assert.equal(tag, "canvas");
      return {
        getContext() { return { fillRect() {}, drawImage() {} }; },
        toBlob(done, type) {
          assert.equal(type, "image/jpeg");
          assert.deepEqual([this.width, this.height], [1920, 640]);
          done(new Blob(["pixels only"], { type }));
        }
      };
    }
  };
  t.after(() => {
    media.prune([]);
    Object.assign(globalThis, original);
  });
  let draft = defaultDesign();
  draft.blocks.push(makeBlock("banner", "all"));
  const previous = [];
  function apply(next) {
    previous.push(draft);
    draft = next;
    media.prune([draft, ...previous]);
  }
  function choose(target) {
    const done = media.add(file, target, () => draft, apply);
    return { ...gates.at(-1), done };
  }
  return { media, choose, apply, previous, get draft() { return draft; } };
}

test("out-of-order completions attach to stable owners and retain edits after switching panels", async t => {
  const state = setup(t);
  const first = state.choose(tab);
  const second = state.choose(banner);
  assert.ok(state.media.loading(tab) && state.media.loading(banner));
  state.apply({ ...state.draft, tabs: [...state.draft.tabs].reverse(),
    blocks: state.draft.blocks.map(row => row.kind === "banner" ? { ...row, en: "Changed title" } : row).reverse() });
  second.resolve();
  await second.done;
  assert.equal(image(state.draft, tab), "");
  const name = image(state.draft, banner);
  assert.ok(state.media.loading(tab) && !state.media.loading(banner));
  first.resolve();
  await first.done;
  assert.equal(image(state.draft, banner), name);
  assert.notEqual(image(state.draft, tab), name);
  assert.ok(image(state.draft, tab));
  assert.equal(state.draft.blocks[0].en, "Changed title");
  assert.equal(state.draft.tabs.at(-1).id, tab.id);
  assert.ok(isStoreDesign(state.draft));
  assert.equal(state.previous.length, 3);
  assert.equal(image(state.previous.at(-1), tab), "");
  assert.equal(image(state.previous.at(-1), banner), name);
  assert.ok(!state.media.loading(tab));
});

test("removed then restored owners and discarded drafts ignore pending decodes", async t => {
  const state = setup(t);
  const before = state.draft;
  const old = state.choose(banner);
  state.apply({ ...before, blocks: before.blocks.filter(block => block.id !== banner.id) });
  state.apply(before);
  old.resolve();
  await old.done;
  assert.equal(state.draft, before);
  const discarded = state.choose(tab);
  state.media.prune([]);
  discarded.reject(new Error("stale failure"));
  await discarded.done;
  assert.equal(state.draft, before);
  assert.equal(state.previous.length, 2);
});

test("a newer choice wins and prior images survive only while referenced by undo or redo", async t => {
  const state = setup(t);
  const old = state.choose(tab);
  const fresh = state.choose(tab);
  old.resolve();
  await old.done;
  assert.ok(state.media.loading(tab));
  assert.equal(image(state.draft, tab), "");
  fresh.resolve();
  await fresh.done;
  const name = image(state.draft, tab);
  const local = state.media.url(name);
  assert.match(local, /^blob:/);
  assert.equal(await resolveObjectURL(local).text(), "pixels only");
  const pendingReplacement = state.choose(tab);
  const redo = state.draft;
  state.apply(state.previous[0]);
  pendingReplacement.resolve();
  await pendingReplacement.done;
  assert.equal(image(state.draft, tab), "");
  assert.equal(state.media.url(name), local);
  state.media.prune([redo, state.draft]);
  assert.equal(state.media.url(name), local);
  state.media.prune([state.draft]);
  assert.equal(resolveObjectURL(local), undefined);
  assert.equal(state.media.url(name), mediaUrl(name));
});

test("decode failure does not change the draft or prevent retry", async t => {
  const state = setup(t);
  const bad = state.choose(tab);
  bad.reject(new Error("unreadable"));
  await assert.rejects(bad.done, /unreadable/);
  assert.equal(state.previous.length, 0);
  assert.ok(!state.media.loading(tab));
  const retry = state.choose(tab);
  retry.resolve();
  await retry.done;
  assert.ok(image(state.draft, tab));
});

test("publishing retries failed JPEG uploads without re-uploading successes or unused history", async t => {
  const state = setup(t);
  for (const target of [tab, tab, banner]) {
    const pending = state.choose(target);
    pending.resolve();
    await pending.done;
  }
  const names = [image(state.draft, banner), image(state.draft, tab)];
  const uploads = [];
  const client = { storage: { from(bucket) {
    assert.equal(bucket, "storefront-media");
    return { async upload(name, blob, options) {
      uploads.push(name);
      assert.equal(blob.type, "image/jpeg");
      assert.equal(options.upsert, false);
      return uploads.length === 2 ? { error: "offline" } : { data: { path: name } };
    } };
  } } };
  const publish = () => state.media.publish(client, state.draft, new AbortController().signal);
  await assert.rejects(publish(), /upload/);
  assert.deepEqual(uploads, names);
  await publish();
  assert.deepEqual(uploads, [...names, names[1]]);
});
