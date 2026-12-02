// Novi AI (free) - Cloudflare Worker for the Novi iPad app (and web app).
// Uses Cloudflare Workers AI through this Worker's "AI" binding: no API key anywhere.
// Free plan: 10,000 Neurons a day; above that requests fail (no charge) until 00:00 UTC.

const ALLOWED_ORIGINS = ['https://gal77d.github.io'];
const APP_HEADER = 'X-Novi-App';
const MODELS = {
scout: '@cf/meta/llama-4-scout-17b-16e-instruct',
gemma: '@cf/google/gemma-3-12b-it',
mistral: '@cf/mistralai/mistral-small-3.1-24b-instruct'
};
const DEFAULT_MODEL = 'scout';
const MODEL_FALLBACK = '@cf/meta/llama-3.2-11b-vision-instruct';
const MAX_PROMPT = 180000;
const MAX_IMAGE = 1300000;
const WHISPER = '@cf/openai/whisper-large-v3-turbo';
const MAX_AUDIO = 2600000;
const TOKENS = { small: 900, complex: 2000, deep: 4000 };
const SCHEMAS_URL = 'https://raw.githubusercontent.com/gal77d/novi-app/f1de919824832a43267f12e6c90b663cd7532198/backend/novi-ai/schemas.json';
let schemasCache = null;
async function loadSchemas() {
if (!schemasCache) {
const res = await fetch(SCHEMAS_URL, { cf: { cacheTtl: 86400, cacheEverything: true } });
if (!res.ok) throw Object.assign(new Error('Could not load the answer formats. Try again.'), { status: 503 });
schemasCache = await res.json();
}
return schemasCache;
}

function cors(origin) {
return origin ? {
'Access-Control-Allow-Origin': origin,
'Access-Control-Allow-Methods': 'POST, OPTIONS',
'Access-Control-Allow-Headers': 'Content-Type, Authorization, X-Novi-App',
'Access-Control-Max-Age': '86400',
'Vary': 'Origin'
} : {};
}

function reply(origin, status, body) {
return new Response(JSON.stringify(body), {
status,
headers: Object.assign({ 'Content-Type': 'application/json; charset=utf-8' }, cors(origin))
});
}

function textOf(result) {
if (!result) return '';
if (typeof result.response === 'string') return result.response;
if (result.response && typeof result.response === 'object') return JSON.stringify(result.response);
const choice = result.choices && result.choices[0];
if (choice && choice.message && typeof choice.message.content === 'string') return choice.message.content;
return '';
}

// Makes the model's JSON match the schema, so the app can always decode it.
function conform(value, schema) {
if (!schema) return value;
const type = schema.type;
if (Array.isArray(schema.enum) && schema.enum.length) {
return schema.enum.includes(value) ? value : (schema.enum.find(e => String(e).toLowerCase() === String(value).toLowerCase()) || schema.enum[0]);
}
if (type === 'object') {
const src = value && typeof value === 'object' && !Array.isArray(value) ? value : {};
const out = {};
for (const [key, sub] of Object.entries(schema.properties || {})) out[key] = conform(src[key], sub);
return out;
}
if (type === 'array') {
const list = Array.isArray(value) ? value : (value == null || value === '' ? [] : [value]);
return list.map(v => conform(v, schema.items));
}
if (type === 'string') return value == null ? '' : (typeof value === 'string' ? value : (typeof value === 'object' ? JSON.stringify(value) : String(value)));
if (type === 'integer') { const n = Math.round(Number(value)); return Number.isFinite(n) ? n : 0; }
if (type === 'number') { const n = Number(value); return Number.isFinite(n) ? n : 0; }
if (type === 'boolean') return value === true || value === 'true' || value === 1;
return value;
}

function parseJSON(text) {
const cleaned = String(text || '').replace(/^```(?:json)?\s*/i, '').replace(/```\s*$/, '').trim();
try { return JSON.parse(cleaned); } catch (e) {}
const start = cleaned.search(/[\[{]/);
if (start < 0) return null;
const open = cleaned[start], close = open === '{' ? '}' : ']';
const end = cleaned.lastIndexOf(close);
if (end <= start) return null;
try { return JSON.parse(cleaned.slice(start, end + 1)); } catch (e) { return null; }
}

function userMessage(prompt, image) {
return image ? { role: 'user', content: [
{ type: 'text', text: prompt },
{ type: 'image_url', image_url: { url: image } }
] } : { role: 'user', content: prompt };
}

async function runOnce(env, { instructions, prompt, image, maxTokens, schema, model }) {
const MODEL = MODELS[model] || MODELS[DEFAULT_MODEL];
const messages = [{ role: 'system', content: instructions }, userMessage(prompt, image)];
const input = { messages, max_tokens: maxTokens };
if (schema) {
try {
return textOf(await env.AI.run(MODEL, Object.assign({}, input, { response_format: { type: 'json_schema', json_schema: schema } })));
} catch (err) {
if (/neuron|quota|daily|429/i.test(String(err && err.message))) throw err;
}
}
try {
return textOf(await env.AI.run(MODEL, input));
} catch (err) {
if (!image || /neuron|quota|daily|429/i.test(String(err && err.message))) throw err;
// Fallback vision model. It needs Meta's license accepted once per account.
const run = () => env.AI.run(MODEL_FALLBACK, { messages: [messages[0], { role: 'user', content: prompt }], image, max_tokens: maxTokens });
try { return textOf(await run()); }
catch (err2) {
if (!/agree|licen[cs]e/i.test(String(err2 && err2.message))) throw err2;
await env.AI.run(MODEL_FALLBACK, { prompt: 'agree' });
return textOf(await run());
}
}
}

async function generate(env, body) {
const schemaName = typeof body.schema === 'string' && body.schema !== 'text' ? body.schema : '';
const schema = schemaName ? (await loadSchemas())[schemaName] : null;
if (schemaName && !schema) throw Object.assign(new Error('Unknown schema ' + schemaName), { status: 400 });
let instructions = typeof body.instructions === 'string' && body.instructions.trim()
? body.instructions.trim().slice(0, 30000)
: 'You are Novi, a helpful study assistant. Follow the request exactly.';
if (schema) {
instructions += '\n\nReply with ONLY one JSON value that matches this JSON Schema exactly (all properties, same names). ' +
'No Markdown, no code fences, no text before or after the JSON.\nJSON Schema:\n' + JSON.stringify(schema);
}
const prompt = body.prompt.trim();
const image = typeof body.image === 'string' ? body.image : '';
const maxTokens = Math.max(64, Math.min(4000, Number(body.max_tokens) || TOKENS[body.task] || 1500));
const model = typeof body.model === 'string' ? body.model : '';
const text = (await runOnce(env, { instructions, prompt, image, maxTokens, schema, model })).trim();
if (!schema) return text;
let parsed = parseJSON(text);
if (parsed === null) {
const again = await runOnce(env, { instructions, prompt: prompt + '\n\nIMPORTANT: answer with valid JSON only.', image, maxTokens, schema: null, model });
parsed = parseJSON(again);
}
if (parsed === null) throw Object.assign(new Error('The AI answer was not valid JSON. Try again.'), { status: 502 });
return JSON.stringify(conform(parsed, schema));
}

export default {
async fetch(request, env) {
const origin = request.headers.get('Origin') || '';
const fromWeb = ALLOWED_ORIGINS.includes(origin);
const fromApp = !origin && request.headers.get(APP_HEADER) === 'ipad';
const url = new URL(request.url);

if (request.method === 'OPTIONS') {
return fromWeb ? new Response(null, { status: 204, headers: cors(origin) }) : new Response(null, { status: 403 });
}
if (url.pathname === '/' && request.method === 'GET') {
return new Response('Novi AI is running.', { headers: { 'Content-Type': 'text/plain' } });
}
const route = url.pathname;
if ((route !== '/v1/generate' && route !== '/v1/transcribe') || request.method !== 'POST') {
return new Response('Not found', { status: 404 });
}
if (!fromWeb && !fromApp) return new Response(JSON.stringify({ error: 'Not allowed' }), { status: 403 });
const o = fromWeb ? origin : '';
if (!env.AI) return reply(o, 503, { error: 'The AI binding is missing on this Worker.' });

let body;
try { body = await request.json(); } catch (e) { return reply(o, 400, { error: 'Invalid JSON' }); }
if (route === '/v1/transcribe') {
const audio = typeof body.audio === 'string' ? body.audio : '';
const m = /^data:audio\/(wav|x-wav|mpeg|mp4|m4a);base64,([A-Za-z0-9+/=]+)$/.exec(audio);
if (!m || audio.length > MAX_AUDIO) return reply(o, 400, { error: 'The audio part is missing or too large.' });
try {
const lang = typeof body.language === 'string' && /^[a-z]{2}$/.test(body.language) ? body.language : undefined;
const result = await env.AI.run(WHISPER, lang ? { audio: m[2], language: lang } : { audio: m[2] });
const text = String((result && result.text) || '').trim();
return text ? reply(o, 200, { text }) : reply(o, 502, { error: 'No speech was recognized in this part.' });
} catch (err) {
const msg = String(err && err.message || err);
if (/neuron|quota|daily|429/i.test(msg)) return reply(o, 429, { error: 'The free AI allowance for today is used up. It resets at 02:00 Israel time. Your recording is saved.' });
return reply(o, 502, { error: 'Transcription error: ' + msg.slice(0, 300) });
}
}
if (typeof body.prompt !== 'string' || !body.prompt.trim() || body.prompt.length > MAX_PROMPT) {
return reply(o, 400, { error: 'The request is empty or too long.' });
}
if (body.image != null && (typeof body.image !== 'string' || body.image.length > MAX_IMAGE ||
!/^data:image\/(jpeg|png);base64,[A-Za-z0-9+/=]+$/.test(body.image))) {
return reply(o, 400, { error: 'The image is too large or not a JPEG/PNG.' });
}

try {
const text = await generate(env, body);
if (!text) return reply(o, 502, { error: 'The AI returned an empty answer. Try again.' });
return reply(o, 200, { text });
} catch (err) {
const msg = String(err && err.message || err);
if (/neuron|quota|daily|429/i.test(msg)) {
return reply(o, 429, { error: 'The free AI allowance for today is used up. It resets at 02:00 Israel time. Your work is saved.' });
}
return reply(o, err.status || 502, { error: err.status ? msg : 'AI error: ' + msg.slice(0, 300) });
}
}
};
