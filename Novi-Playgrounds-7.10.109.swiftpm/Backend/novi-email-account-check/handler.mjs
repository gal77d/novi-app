// A pre-login lookup deliberately returns only a boolean, never profile data.
// Privileged database credentials are read from the Edge Function environment.
const recent = new Map();
const json = (body, status = 200) => Response.json(body, {
  status, headers: {'cache-control': 'no-store', 'x-content-type-options': 'nosniff'}
});
function take(key, limit, now) {
  for (const [k,v] of recent) if (v.until <= now) recent.delete(k);
  const entry = recent.get(key) || {count: 0, until: now + 60_000};
  if (entry.count >= limit || recent.size > 2000) return false;
  entry.count++; recent.set(key, entry); return true;
}
export async function handleRequest(req, {env, fetchImpl = fetch, now = Date.now}) {
  if (req.method !== 'POST') return json({error: 'Use POST.'}, 405);
  const key = req.headers.get('apikey');
  if (!key || key.length > 1000) return json({error: 'App key required.'}, 401);
  const declared = Number(req.headers.get('content-length') || 0);
  if (declared > 2048) return json({error: 'Request too large.'}, 413);
  let raw;
  try {
    const reader = req.body?.getReader();
    if (!reader) return json({error: 'Email required.'}, 400);
    let size=0, chunks=[];
    while (true) {
      const {done,value}=await reader.read(); if(done)break;
      size+=value.byteLength;
      if(size>2048){await reader.cancel();return json({error:'Request too large.'},413);}
      chunks.push(value);
    }
    const bytes=new Uint8Array(size);let offset=0;
    for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length;}
    raw=JSON.parse(new TextDecoder().decode(bytes));
  } catch { return json({error:'Invalid request.'},400); }
  const email = typeof raw?.email === 'string' ? raw.email.trim().toLowerCase() : '';
  if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return json({error:'Enter a valid email.'},400);
  const base = env('SUPABASE_URL');
  let secret=env('SUPABASE_SERVICE_ROLE_KEY');
  try { secret=JSON.parse(env('SUPABASE_SECRET_KEYS')||'{}').default||secret; } catch {}
  if(!base||!secret)return json({error:'Account check temporarily unavailable.'},503);
  // Gateway JWT verification cannot validate publishable keys. Explicitly
  // validate the supplied key against this project's Auth service instead.
  try {
    let configuredKeys=[];
    try { configuredKeys=Object.values(JSON.parse(env('SUPABASE_PUBLISHABLE_KEYS')||'{}')); } catch {}
    const legacyAnon=env('SUPABASE_ANON_KEY');
    if(legacyAnon)configuredKeys.push(legacyAnon);
    if(!configuredKeys.includes(key)) {
      const permitted=await fetchImpl(base+'/auth/v1/settings', {
        headers:{apikey:key},signal:AbortSignal.timeout(8000)
      });
      if(!permitted.ok)return json({error:'Invalid app key.'},401);
    }
    const digest = [...new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(email)))].map(b=>b.toString(16).padStart(2,'0')).join('');
    const ip=req.headers.get('cf-connecting-ip')||req.headers.get('x-forwarded-for')?.split(',')[0]?.trim()||'unknown';
    const time=now();
    if(!take('ip:'+ip,30,time)||!take('email:'+digest,6,time))return json({error:'Please wait a minute before checking again.'},429);
    const url=new URL(base+'/rest/v1/novi_profiles');
    url.searchParams.set('select','user_id');
    url.searchParams.set('email','eq.'+email);
    url.searchParams.set('limit','1');
    const headers={apikey:secret};
    if(!secret.startsWith('sb_secret_'))headers.Authorization='Bearer '+secret;
    const response=await fetchImpl(url,{headers,signal:AbortSignal.timeout(8000)});
    if(!response.ok)return json({error:'Account check temporarily unavailable.'},503);
    const rows=await response.json();
    if(!Array.isArray(rows))return json({error:'Account check temporarily unavailable.'},503);
    return json({exists:rows.length>0});
  } catch { return json({error:'Account check temporarily unavailable.'},503); }
}
