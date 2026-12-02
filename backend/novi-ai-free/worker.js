// Novi AI (free) — Cloudflare Worker that answers the Novi web app using
// Cloudflare Workers AI. No API key anywhere: the AI comes from the "AI"
// binding of this Worker. Free plan: 10,000 Neurons a day; above that
// requests fail (no charge) until the next day (00:00 UTC).

const ALLOWED_ORIGINS = ['https://gal77d.github.io'];
const MODEL_VISION = '@cf/meta/llama-4-scout-17b-16e-instruct';
const MODEL_VISION_FALLBACK = '@cf/meta/llama-3.2-11b-vision-instruct';
const MAX_PROMPT = 20000;
const MAX_IMAGE = 1200000;

function cors(origin) {
  return {
    'Access-Control-Allow-Origin': origin,
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type',
    'Access-Control-Max-Age': '86400',
    'Vary': 'Origin'
  };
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

async function runModel(env, { instructions, prompt, image, maxTokens }) {
  const system = { role: 'system', content: instructions };
  if (!image) {
    return textOf(await env.AI.run(MODEL_VISION, {
      messages: [system, { role: 'user', content: prompt }], max_tokens: maxTokens
    }));
  }
  try {
    return textOf(await env.AI.run(MODEL_VISION, {
      messages: [system, { role: 'user', content: [
        { type: 'text', text: prompt },
        { type: 'image_url', image_url: { url: image } }
      ] }],
      max_tokens: maxTokens
    }));
  } catch (err) {
    if (/neuron|quota|limit|429|capacity/i.test(String(err && err.message))) throw err;
    // Fallback vision model. It needs Meta's license accepted once per account.
    const run = () => env.AI.run(MODEL_VISION_FALLBACK, {
      messages: [system, { role: 'user', content: prompt }], image, max_tokens: maxTokens
    });
    try { return textOf(await run()); }
    catch (err2) {
      if (!/agree|licen[cs]e/i.test(String(err2 && err2.message))) throw err2;
      await env.AI.run(MODEL_VISION_FALLBACK, { prompt: 'agree' });
      return textOf(await run());
    }
  }
}

export default {
  async fetch(request, env) {
    const origin = request.headers.get('Origin') || '';
    const allowed = ALLOWED_ORIGINS.includes(origin);
    const url = new URL(request.url);

    if (request.method === 'OPTIONS') {
      return allowed ? new Response(null, { status: 204, headers: cors(origin) }) : new Response(null, { status: 403 });
    }
    if (url.pathname === '/' && request.method === 'GET') {
      return new Response('Novi AI is running.', { headers: { 'Content-Type': 'text/plain' } });
    }
    if (url.pathname !== '/v1/generate' || request.method !== 'POST') {
      return new Response('Not found', { status: 404 });
    }
    if (!allowed) return new Response(JSON.stringify({ error: 'Origin not allowed' }), { status: 403 });
    if (!env.AI) return reply(origin, 503, { error: 'The AI binding is missing on this Worker.' });

    let body;
    try { body = await request.json(); } catch (e) { return reply(origin, 400, { error: 'Invalid JSON' }); }
    const prompt = typeof body.prompt === 'string' ? body.prompt.trim() : '';
    const instructions = typeof body.instructions === 'string' && body.instructions.trim()
      ? body.instructions.trim().slice(0, 4000)
      : 'You are Novi, a helpful study assistant. Follow the request exactly.';
    const image = typeof body.image === 'string' ? body.image : '';
    const maxTokens = Math.max(64, Math.min(4000, Number(body.max_tokens) || 1200));
    if (!prompt || prompt.length > MAX_PROMPT) return reply(origin, 400, { error: 'The request is empty or too long.' });
    if (image && (image.length > MAX_IMAGE || !/^data:image\/(jpeg|png);base64,[A-Za-z0-9+/=]+$/.test(image))) {
      return reply(origin, 400, { error: 'The image is too large or not a JPEG/PNG.' });
    }

    try {
      const text = (await runModel(env, { instructions, prompt, image, maxTokens })).trim();
      if (!text) return reply(origin, 502, { error: 'The AI returned an empty answer. Try again.' });
      return reply(origin, 200, { text });
    } catch (err) {
      const msg = String(err && err.message || err);
      if (/neuron|quota|daily|limit|429/i.test(msg)) {
        return reply(origin, 429, { error: 'The free AI allowance for today is used up. It resets at 02:00 Israel time.' });
      }
      return reply(origin, 502, { error: 'AI error: ' + msg.slice(0, 300) });
    }
  }
};
