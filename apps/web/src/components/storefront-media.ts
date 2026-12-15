import type { SupabaseClient } from "@supabase/supabase-js";
import { mediaUrl, type StoreDesign } from "@zooget/core/store-design";

type DraftAsset = { file: Blob; url: string; stored: boolean };
export type MediaTarget = { group: "tabs" | "blocks"; id: string };
type Pending = { target: MediaTarget; before: string };
const keyOf = ({ group, id }: MediaTarget) => group + ":" + id;
function imageAt(draft: StoreDesign | undefined, target: MediaTarget) {
  return draft?.[target.group].find(row => row.id === target.id && (!("kind" in row) || row.kind === "banner"))?.image;
}

// Re-encode pixels only. File names, original EXIF (including GPS), scripts and animation are never published.
async function jpeg(file: File): Promise<Blob> {
  if (!["image/png", "image/jpeg", "image/webp"].includes(file.type) || !file.size || file.size > 12 * 1024 * 1024)
    throw new Error("input");
  const picture = new Image();
  const url = URL.createObjectURL(file);
  try {
    picture.src = url;
    await picture.decode();
    const { naturalWidth: w, naturalHeight: h } = picture;
    if (!w || !h || w * h > 40000000) throw new Error("pixels");
    const canvas = document.createElement("canvas");
    const scale = Math.min(1, 1920 / Math.max(w, h));
    canvas.width = Math.max(1, Math.round(w * scale));
    canvas.height = Math.max(1, Math.round(h * scale));
    const ctx = canvas.getContext("2d");
    if (!ctx) throw new Error("canvas");
    ctx.fillStyle = "white";
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.drawImage(picture, 0, 0, canvas.width, canvas.height);
    for (const quality of [0.92, 0.82, 0.7, 0.55]) {
      const result = await new Promise<Blob | null>(done => canvas.toBlob(done, "image/jpeg", quality));
      if (result?.type === "image/jpeg" && result.size > 0 && result.size <= 2097152) return result;
    }
    throw new Error("size");
  } finally {
    URL.revokeObjectURL(url);
  }
}

// The draft and its undo stack can share local object URLs. Upload only images referenced at confirmation.
export class DraftMedia {
  private assets = new Map<string, DraftAsset>();
  private pending = new Map<string, Pending>();
  url = (name: string) => this.assets.get(name)?.url ?? mediaUrl(name);
  loading = (target: MediaTarget) => this.pending.has(keyOf(target));

  // Decoding belongs to the draft, not to the panel that launched the file picker.
  async add(file: File, target: MediaTarget, current: () => StoreDesign | undefined,
    apply: (draft: StoreDesign) => void) {
    const key = keyOf(target);
    const before = imageAt(current(), target);
    if (before === undefined) return;
    const task = { target, before };
    this.pending.set(key, task);
    try {
      const content = await jpeg(file);
      const draft = current();
      if (this.pending.get(key) !== task || !draft || imageAt(draft, target) !== before) return;
      const name = crypto.randomUUID() + ".jpg";
      this.assets.set(name, { file: content, url: URL.createObjectURL(content), stored: false });
      const rows = draft[target.group].map(row => row.id === target.id ? { ...row, image: name } : row);
      apply({ ...draft, [target.group]: rows });
    } catch (error) {
      if (this.pending.get(key) === task) throw error;
    } finally {
      if (this.pending.get(key) === task) this.pending.delete(key);
    }
  }
  prune(designs: StoreDesign[]) {
    // Only the current draft can accept a pending image. History keeps completed images for undo.
    for (const [key, task] of this.pending) {
      if (imageAt(designs[0], task.target) !== task.before) this.pending.delete(key);
    }
    const keep = new Set(designs.flatMap(d => [...d.tabs, ...d.blocks].map(row => row.image)));
    for (const [name, item] of this.assets) {
      if (!keep.has(name)) {
        URL.revokeObjectURL(item.url);
        this.assets.delete(name);
      }
    }
  }
  async publish(client: SupabaseClient, draft: StoreDesign, signal: AbortSignal) {
    for (const name of new Set([...draft.blocks, ...draft.tabs].map(row => row.image))) {
      const item = this.assets.get(name);
      if (!item || item.stored) continue;
      signal.throwIfAborted();
      const result = await client.storage.from("storefront-media").upload(name, item.file,
        { contentType: "image/jpeg", cacheControl: "31536000", upsert: false });
      if (result.error || result.data?.path !== name) throw new Error("upload");
      item.stored = true;
    }
  }
}
