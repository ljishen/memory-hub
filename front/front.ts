/**
 * The parts of cmem.ai that claude-mem's Cloud Sync needs, for one user:
 * - it runs upstream's sync hub (services/sync-api) and answers the two calls the hub makes to
 *   cmem.ai: "is this token valid" and "store this page in the hosted copy" (there is none here);
 * - it stores images, which clients send to cmem.ai and not to the hub (src/services/media/cloud.ts);
 * - it is the only port published: it passes on /v1/sync/* and not the hub's /internal/* routes.
 */
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { existsSync } from 'node:fs';
import { mkdir, open, readFile, rename, rm } from 'node:fs/promises';
import { join } from 'node:path';
import sharp from 'sharp';
import build from './version.json';
import { convertMedia } from './src/services/media/converter';
import { MEDIA_LIMITS, MediaError, validateMediaProvenance } from './src/shared/media-contract';

const env = (name: string): string => {
  const value = process.env[name];
  if (!value) throw new Error(`${name} is not set`);
  return value;
};
const TOKEN = env('MEMORY_HUB_TOKEN');
const USER_ID = env('MEMORY_HUB_USER_ID');
const HUB = 'http://127.0.0.1:8080';
const IMAGES = '/data/images';
const DELETED = '/data/deleted';
const INCOMING = '/data/incoming';

const sha256 = (data: string | Buffer) => createHash('sha256').update(data).digest();
const hasBearer = (request: Request, secret: string) =>
  timingSafeEqual(sha256(request.headers.get('Authorization') ?? ''), sha256(`Bearer ${secret}`));
const fail = (status: number, error: string) => Response.json({ error }, { status });

// ---- the hub, and what it asks of cmem.ai -----------------------------------------------------

// Holding this secret allows wiping the sync log (/internal/v1/sync/reset), so no client's token
// doubles as it. Only this process and the hub need it: a new one at each start is enough.
const projectorSecret = randomBytes(32).toString('hex');

const internal = Bun.serve({
  hostname: '127.0.0.1',
  port: 0,
  routes: {
    '/verify': (request) =>
      hasBearer(request, TOKEN) && request.headers.get('X-User-Id') === USER_ID
        ? Response.json({ userId: USER_ID })
        : fail(401, 'invalid token'),
    '/project': async (request) => {
      if (!hasBearer(request, projectorSecret)) return fail(401, 'invalid credential');
      const { epoch, through_seq } = await request.json() as { epoch: string; through_seq: string };
      return Response.json({ protocol_version: 1, epoch, projected_through_seq: through_seq });
    },
  },
});

const hub = Bun.spawn(['bun', 'run', 'src/index.ts'], {
  cwd: '/hub',
  stdout: 'inherit',
  stderr: 'inherit',
  env: {
    PATH: env('PATH'),
    DATABASE_URL: env('DATABASE_URL'),
    HOST: '127.0.0.1',
    PORT: '8080',
    // Both default to cmem.ai when unset, which would send it this server's token.
    TOKEN_VERIFY_URL: `http://127.0.0.1:${internal.port}/verify`,
    INTERNAL_PROJECTOR_URL: `http://127.0.0.1:${internal.port}/project`,
    CMEM_INTERNAL_PROJECTOR_SECRET: projectorSecret,
  },
});
for (const signal of ['SIGTERM', 'SIGINT'] as const) process.on(signal, () => hub.kill(signal));
void hub.exited.then((code) => process.exit(code));   // the container's restart policy starts both again

async function passToHub(request: Request, url: URL): Promise<Response> {
  const headers = new Headers(request.headers);
  headers.delete('Host');
  try {
    return await fetch(`${HUB}${url.pathname}${url.search}`, {
      method: request.method, headers, body: request.body, signal: request.signal, redirect: 'manual',
    });
  } catch {
    return fail(503, 'sync hub unreachable');
  }
}

// ---- images -----------------------------------------------------------------------------------

const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const ENCODER = /^sharp-[0-9.]+\/vips-[0-9.]+$/;

/** Uploads and deletions of one image run in turn, so a deletion during an upload is not lost. */
const turns = new Map<string, Promise<unknown>>();
function inTurn<T>(id: string, work: () => Promise<T>): Promise<T> {
  const turn = (turns.get(id) ?? Promise.resolve()).then(work, work);
  turns.set(id, turn);
  const done = () => { if (turns.get(id) === turn) turns.delete(id); };
  turn.then(done, done);
  return turn;
}

async function sync(path: string): Promise<void> {
  const handle = await open(path, 'r');
  try { await handle.sync(); } finally { await handle.close(); }
}
/** On disk before the client is told so: it never sends an acknowledged image again. */
async function write(path: string, data: string | Buffer): Promise<void> {
  const handle = await open(path, 'w');
  try { await handle.writeFile(data); await handle.sync(); } finally { await handle.close(); }
}

const describe = (bytes: Buffer, width: number, height: number) =>
  ({ sha256: sha256(bytes).toString('hex'), width, height, byteLength: bytes.length, mimeType: 'image/webp' });

async function parseUpload(request: Request) {
  const body = await request.arrayBuffer();
  if (body.byteLength > MEDIA_LIMITS.maxUploadBodyBytes) throw new MediaError('upload_body_too_large');
  let manifest: any, viewer: Buffer;
  try {
    const form = await new Response(body, { headers: { 'Content-Type': request.headers.get('Content-Type') ?? '' } }).formData();
    manifest = JSON.parse(String(form.get('manifest')));
    viewer = Buffer.from(await (form.get('canonical') as File).arrayBuffer());
  } catch {
    throw new MediaError('invalid_manifest');
  }
  const provenance = validateMediaProvenance(manifest?.provenance);
  if (manifest.version !== 1 || provenance.attachment_id !== manifest.id || !ENCODER.test(manifest.encoder)) {
    throw new MediaError('invalid_manifest');
  }
  if (viewer.length > MEDIA_LIMITS.maxCanonicalBytes) throw new MediaError('canonical_too_large');
  if (sha256(viewer).toString('hex') !== manifest.canonical?.sha256) throw new MediaError('checksum_mismatch');
  // The header only: the size limits hold before anything is decoded.
  const { format, width, height } = await sharp(viewer).metadata().catch(() => { throw new MediaError('invalid_image'); });
  if (format !== 'webp') throw new MediaError('unsupported_format');
  if (width > MEDIA_LIMITS.maxDimension || height > MEDIA_LIMITS.maxDimension) throw new MediaError('dimension_limit');
  if (width * height > MEDIA_LIMITS.maxPixels) throw new MediaError('pixel_limit');
  return { id: provenance.attachment_id, recipe: provenance.recipe, encoder: manifest.encoder as string, viewer, width, height };
}

async function upload(request: Request): Promise<Response> {
  const image = await parseUpload(request);
  return inTurn(image.id, async () => {
    if (existsSync(join(DELETED, image.id))) throw new MediaError('media_not_found');
    const target = join(IMAGES, image.id);
    const viewer = describe(image.viewer, image.width, image.height);
    if (existsSync(target)) {   // sent again because our answer was lost
      const stored = await readFile(join(target, 'descriptor.json'), 'utf8');
      if (JSON.parse(stored).viewer.sha256 !== viewer.sha256) throw new MediaError('checksum_mismatch');
      return new Response(stored, { headers: { 'Content-Type': 'application/json' } });
    }
    // The viewer copy is kept as sent. cmem.ai encodes it a second time, which clients do not need.
    const { llm } = await convertMedia(image.viewer, 'image/webp', image.recipe);
    const descriptor = {
      id: image.id, state: 'ready', recipe: image.recipe, encoder: image.encoder,
      viewer, llm: describe(llm.bytes, llm.width, llm.height),
    };
    const incoming = join(INCOMING, image.id);
    await rm(incoming, { recursive: true, force: true });
    await mkdir(incoming);
    await write(join(incoming, 'viewer.webp'), image.viewer);
    await write(join(incoming, 'llm.webp'), llm.bytes);
    await write(join(incoming, 'descriptor.json'), JSON.stringify(descriptor));
    await sync(incoming);
    await rename(incoming, target);
    await sync(IMAGES);
    return Response.json(descriptor);
  });
}

/** The mark left behind refuses an upload that arrives after the deletion. */
function remove(id: string): Promise<Response> {
  return inTurn(id, async () => {
    await write(join(DELETED, id), '');
    await sync(DELETED);
    await rm(join(IMAGES, id), { recursive: true, force: true });
    return new Response(null, { status: 204 });
  });
}

function read(id: string, file: string, type: string): Response {
  const path = join(IMAGES, id, file);
  return existsSync(path) ? new Response(Bun.file(path), { headers: { 'Content-Type': type } }) : fail(404, 'media_not_found');
}

/** Clients retry a 503 and give up on the image after a 4xx (classifyFailure in cloud.ts). */
const STATUS: Partial<Record<string, number>> = {
  media_not_found: 404, checksum_mismatch: 409, conversion_busy: 503, conversion_timeout: 503, decoder_unavailable: 503,
};

async function images(request: Request, path: string): Promise<Response> {
  if (!hasBearer(request, TOKEN)) return fail(401, 'unauthorized_owner');
  const [id, variant, ...rest] = path.split('/').filter(Boolean);
  try {
    if (id === undefined) return request.method === 'POST' ? await upload(request) : fail(405, 'use POST');
    if (!UUID_V4.test(id) || rest.length > 0) return fail(404, 'media_not_found');
    if (request.method === 'DELETE' && variant === undefined) return await remove(id);
    if (request.method !== 'GET') return fail(405, 'use GET or DELETE');
    if (variant === undefined) return read(id, 'descriptor.json', 'application/json');
    if (variant === 'viewer' || variant === 'llm') return read(id, `${variant}.webp`, 'image/webp');
    return fail(404, 'media_not_found');
  } catch (error) {
    if (error instanceof MediaError) return fail(STATUS[error.code] ?? 422, error.code);
    console.error('image request failed:', error);
    return fail(503, 'storage_unavailable');
  }
}

for (const directory of [IMAGES, DELETED, INCOMING]) await mkdir(directory, { recursive: true });

Bun.serve({
  port: 8787,
  maxRequestBodySize: 9_000_000,   // the hub refuses pushes over 8,000,000 bytes with its own message
  idleTimeout: 255,                // as the hub: a push can wait on its per-user lock
  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname === '/version') return Response.json(build);
    if (url.pathname === '/health') return passToHub(request, url);
    if (url.pathname.startsWith('/v1/sync/')) return passToHub(request, url);
    const media = /^\/api\/observation-media(\/.*)?$/.exec(url.pathname);
    if (media) return images(request, media[1] ?? '');
    return fail(404, 'not found');
  },
});
