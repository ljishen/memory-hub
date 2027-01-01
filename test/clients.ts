/**
 * Devices for test/run.sh: upstream's own client classes against a running hub, no fakes.
 * Each device keeps its database under /state between the stages, as a machine does.
 */
import { createHash, randomUUID } from 'node:crypto';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import sharp from 'sharp';
import { MediaCloudClient, MediaCloudReplicaResolver, MediaCloudSync } from './src/services/media/cloud';
import { MediaStore } from './src/services/media/store';
import { SessionStore } from './src/services/sqlite/SessionStore';
import { CloudSync } from './src/services/sync/CloudSync';
import { SyncApply } from './src/services/sync/SyncApply';
import { SyncClient } from './src/services/sync/SyncClient';

const { MEMORY_HUB_PORT, MEMORY_HUB_TOKEN: TOKEN = '', MEMORY_HUB_USER_ID: USER = '' } = process.env;
const HUB = `http://127.0.0.1:${MEMORY_HUB_PORT}`;
const IMAGES = `${HUB}/api/observation-media`;
const bearer = { Authorization: `Bearer ${TOKEN}` };

function check(ok: unknown, what: string, detail?: unknown): void {
  if (!ok) throw new Error(`FAIL: ${what}${detail === undefined ? '' : `: ${JSON.stringify(detail)}`}`);
  console.log(`PASS: ${what}`);
}

function open(name: string, token = TOKEN) {
  const dir = join('/state', name);
  mkdirSync(dir, { recursive: true });
  const store = new SessionStore(join(dir, 'claude-mem.db'));
  const media = new MediaStore(store.db, dir);
  const cloud = new CloudSync(store.db, {
    CLAUDE_MEM_CLOUD_SYNC_TOKEN: token,
    CLAUDE_MEM_CLOUD_SYNC_USER_ID: USER,
    CLAUDE_MEM_CLOUD_SYNC_HUB_URL: HUB,
    CLAUDE_MEM_CLOUD_SYNC_DEVICE_ID: `device-${name}`,
    CLAUDE_MEM_CLOUD_SYNC_DEVICE_NAME: name,
  }, { settingsPath: join(dir, 'settings.json') });
  const apply = new SyncApply(store.db, { deviceId: `device-${name}` });
  const client = new SyncClient(apply, {
    hubUrl: HUB, token, userId: USER, deviceId: `device-${name}`, deviceName: name, wsEnabled: false, minPullGapMs: 0,
  });
  const mediaClient = new MediaCloudClient({ baseUrl: HUB, token });
  const uploads = new MediaCloudSync(store.db, media, mediaClient, { uploadsEnabled: () => true });
  const resolver = new MediaCloudReplicaResolver(media, mediaClient);
  const rows = (sql: string, ...values: any[]) => store.db.prepare(sql).all(...values) as any[];
  return {
    store, media, cloud, uploads, resolver, mediaClient, rows,
    pull: () => client.pullOnce({ timeoutMs: 20_000, force: true }),
    titles: () => rows('SELECT title FROM observations ORDER BY title').map((row) => row.title as string),
  };
}
type Device = ReturnType<typeof open>;

function checkTask(device: Device): void {
  const todo = device.rows("SELECT fields FROM work_state_entries WHERE list_name = 'todo'");
  check(todo.length === 1 && JSON.parse(todo[0].fields).task === 'ship', 'a to-do item syncs', todo);
}

function session(device: Device, key: string): number {
  const id = device.store.createSDKSession(`content-${key}`, 'project', 'prompt', undefined, 'claude');
  device.store.updateMemorySessionId(id, `memory-${key}`);
  return id;
}
function remember(device: Device, title: string): void {
  session(device, title);
  device.store.storeObservation(`memory-${title}`, 'project', {
    type: 'discovery', title, subtitle: null, facts: [], narrative: title, concepts: [], files_read: [], files_modified: [],
  });
}

const picture = (width: number, height: number) =>
  sharp({ create: { width, height, channels: 3, background: '#a02040', noise: { type: 'gaussian', mean: 128, sigma: 20 } } }).png().toBuffer();

/** An image captured with its memory, as a hook stores them. */
async function capture(device: Device, key: string, bytes: Buffer): Promise<string> {
  const sessionDbId = session(device, key);
  const ref = await device.media.capture({
    sessionDbId, label: 'event1_image1', bytes, mimeType: 'image/png',
    provenance: {
      version: 1, platform: 'claude-code', event_identity: { kind: 'platform_event', id: `event-${key}` },
      source_shape: 'anthropic_base64', source_pointer: '/content/1', source_index: 0,
      source_sha256: createHash('sha256').update(bytes).digest('hex'), recipe: 'screenshot-v1',
    },
  });
  const metadata = { cmem_media_v1: { version: 1, attachments: [{ ...ref, inspection: 'inspected' }] } };
  device.store.db.prepare(`INSERT INTO observations (memory_session_id, project, type, title, narrative, metadata, created_at, created_at_epoch)
    VALUES (?, 'project', 'discovery', ?, 'saw it', ?, ?, ?)`)
    .run(`memory-${key}`, key, JSON.stringify(metadata), new Date().toISOString(), Date.now());
  return ref.id;
}

async function sameImage(from: Device, to: Device, id: string): Promise<boolean> {
  await to.resolver.resolve(id);
  return Buffer.compare(await from.media.readVariant(id, 'viewer'), await to.media.readVariant(id, 'viewer')) === 0;
}

function uploadForm(id: string, viewer: Buffer, sha256 = createHash('sha256').update(viewer).digest('hex')): FormData {
  const form = new FormData();
  form.append('manifest', JSON.stringify({
    version: 1, id, encoder: 'sharp-0.35.5/vips-8.18.0', canonical: { sha256, width: 40, height: 30, byteLength: viewer.length },
    provenance: {
      version: 1, attachment_id: id, platform: 'claude-code', event_identity: { kind: 'platform_event', id: 'event-raw' },
      source_shape: 'anthropic_base64', source_pointer: '/content/1', source_index: 0, source_sha256: sha256, recipe: 'screenshot-v1',
    },
  }));
  form.append('canonical', new Blob([new Uint8Array(viewer)], { type: 'image/webp' }), 'canonical.webp');
  return form;
}
const post = (form: FormData, headers: Record<string, string> = bearer) => fetch(IMAGES, { method: 'POST', headers, body: form });
const status = async (response: Promise<Response>) => (await response).status;

const stages: Record<string, () => Promise<void>> = {
  async sync() {
    const a = open('a'), b = open('b');
    remember(a, 'from-a'); remember(b, 'from-b');
    a.store.appendWorkStateEntry({ project: 'project', listName: 'todo', fields: { task: 'ship', status: 'doing' } });
    await a.cloud.flush(); await b.cloud.flush(); await a.pull(); await b.pull();
    check(a.titles().join() === 'from-a,from-b' && b.titles().join() === 'from-a,from-b', 'memories sync both ways', [a.titles(), b.titles()]);
    checkTask(b);

    const image = await capture(a, 'image', await picture(2400, 1500));
    await a.cloud.flush(); await b.pull();
    check((await a.uploads.drain()).uploaded === 1, 'an image uploads');
    check(await sameImage(a, b, image), 'the image opens on the other machine, byte for byte');
    const llm = await sharp(await b.media.readVariant(image, 'llm')).metadata();
    check(llm.format === 'webp' && Math.max(llm.width, llm.height) === 1536, 'its copy for the model is a WebP of 1536 px at most', llm);

    const intruder = open('intruder', 'wrong-token');
    remember(intruder, 'intruder');
    await intruder.cloud.flush(); await intruder.pull(); await a.pull();
    check(!a.titles().includes('intruder') && intruder.titles().join() === 'intruder', 'a wrong token neither writes nor reads memories');
    const wrong = { Authorization: 'Bearer wrong-token' };
    check(await status(fetch(`${IMAGES}/${image}/viewer`, { headers: wrong })) === 401, 'a wrong token reads no image');
    check(await status(fetch(`${HUB}/internal/v1/sync/reset`, { method: 'POST', headers: bearer, body: JSON.stringify({ user_id: USER }) })) === 404,
      "a client's token cannot wipe the log");

    const viewer = await sharp(await picture(40, 30)).webp().toBuffer();
    const other = await sharp(await picture(40, 30)).webp().toBuffer();
    check(await status(post(uploadForm(randomUUID(), viewer, 'f'.repeat(64)))) === 409, 'a damaged upload is refused');
    check(await status(post(uploadForm(randomUUID(), Buffer.from('not an image')))) === 422, 'an upload that is no image is refused');
    const id = randomUUID();
    const [first, again] = [await (await post(uploadForm(id, viewer))).json(), await (await post(uploadForm(id, viewer))).json()] as any[];
    check(first.id === id && JSON.stringify(first) === JSON.stringify(again), 'an upload sent twice gets the same answer');
    check(await status(post(uploadForm(id, other))) === 409, 'another image under the same id is refused');

    check(await status(fetch(`${IMAGES}/${id}`, { method: 'DELETE', headers: bearer })) === 204
      && await status(fetch(`${IMAGES}/${id}/viewer`, { headers: bearer })) === 404, 'a deleted image is gone');
    check(await status(post(uploadForm(id, viewer))) === 404, 'an upload after the deletion does not bring it back');
    // Images are converted one at a time, so when the first answer comes the others are under way.
    const large = await sharp(await picture(2400, 1500)).webp().toBuffer();
    const racing = Array.from({ length: 4 }, () => randomUUID());
    const uploading = racing.map((one) => status(post(uploadForm(one, large))));
    await Promise.race(uploading);
    await Promise.all(racing.map((one) => fetch(`${IMAGES}/${one}`, { method: 'DELETE', headers: bearer })));
    check((await Promise.all(uploading)).every((one) => one === 200), 'uploads overtaken by a deletion still finish');
    const left = await Promise.all(racing.map((one) => status(fetch(`${IMAGES}/${one}`, { headers: bearer }))));
    check(left.every((one) => one === 404), 'and the deletion wins', left);
  },

  async 'after-backup'() {
    const a = open('a'), b = open('b');
    const reader = open('before-restore');
    await reader.pull();
    check(reader.titles().join() === 'from-a,from-b,image', 'a fresh client reads the original memories before restore');
    checkTask(reader);
    check(await sameImage(a, reader, a.rows('SELECT id FROM media_attachments')[0].id), 'the original image survives byte for byte');
    remember(a, 'after-backup');
    await a.cloud.flush(); await b.pull();
    check(b.titles().includes('after-backup'), 'a memory made after the backup syncs');
  },

  async 'after-restore'() {
    const a = open('a'), b = open('b'), c = open('c');
    await a.pull(); await a.cloud.flush(); await b.pull();
    remember(a, 'after-restore');
    await a.cloud.flush(); await b.pull(); await c.pull();
    const all = 'after-backup,after-restore,from-a,from-b,image';
    check(b.titles().join() === all, 'a machine from before the restore misses nothing', b.titles());
    check(c.titles().join() === all, 'a new machine gets the backup and what came after it', c.titles());
    checkTask(c);
    const image = c.rows('SELECT id FROM media_attachments')[0].id;
    check(await sameImage(a, c, image), 'the image comes back from the backup');
  },

  // What a move from cmem.ai looks like: machines that synced with another hub meet an empty one.
  async 'empty-hub'() {
    const a = open('a'), b = open('b'), d = open('d');
    for (const device of [a, b]) { await device.pull(); await device.cloud.flush(); }
    await d.pull();
    check(d.titles().join() === 'after-backup,after-restore,from-a,from-b,image', 'every machine sends its own memories to an empty hub', d.titles());
    check(d.rows('SELECT 1 FROM work_state_entries').length === 1, 'and its to-do items');
    const image = d.rows('SELECT id FROM media_attachments')[0].id;
    await a.uploads.drain();
    check(await d.resolver.resolve(image).then(() => false, () => true), 'but not images it already uploaded (docs/setup.md, machines that used cmem.ai)');
  },

  async requeued() {
    const a = open('a'), d = open('d');
    check((await a.uploads.drain()).uploaded === 1, 'requeue-images.py makes the machine send its image again');
    check(await sameImage(a, d, d.rows('SELECT id FROM media_attachments')[0].id), 'and the other machine opens it, byte for byte');
  },
};

const stage = stages[process.argv[2]];
if (!stage) throw new Error(`no stage ${process.argv[2]}`);
await stage();
process.exit(0);   // open devices keep timers
