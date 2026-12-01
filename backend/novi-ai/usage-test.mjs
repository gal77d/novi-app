import {readFileSync,writeFileSync,unlinkSync} from 'node:fs';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
const src=readFileSync(new URL('./deploy.mjs',import.meta.url),'utf8').replace("import { DurableObject } from 'cloudflare:workers';",'class DurableObject {constructor(ctx,env){this.ctx=ctx;this.env=env;}}');
const file=new URL('./.usage-test-worker.mjs',import.meta.url);writeFileSync(file,src);
const {default:worker,NoviUsage,usagePeriods}=await import(file.href);
const env={OPENAI_API_KEY:'test-only',SUPABASE_URL:'https://auth.invalid',SUPABASE_PUBLIC_KEY:'test',USER_DAILY_NANO_USD:'500000000',MONTHLY_NANO_USD:'5000000000',SOL_DAILY_NANO_USD:'100000000'};
const dbs=new Map(),objects=new Map();let providerCalls=0,mode='ok';
function get(name){
 if(!dbs.has(name))dbs.set(name,new DatabaseSync(':memory:'));
 if(!objects.has(name)){
  const db=dbs.get(name);
  const sql={exec(q,...a){const st=db.prepare(q);if(q.startsWith('SELECT'))return {toArray:()=>st.all(...a)};st.run(...a);return {toArray:()=>[]};}};
  objects.set(name,new NoviUsage({storage:{sql}},env));
 }
 return objects.get(name);
}
env.USAGE={getByName:get};
const originalFetch=globalThis.fetch,originalNow=Date.now;let clock=Date.UTC(2026,9,31,12);Date.now=()=>clock;
globalThis.fetch=async(url,options)=>{if(url.includes('/auth/'))return Response.json({id:options.headers.Authorization==='Bearer second'?'second':'first',email_confirmed_at:'yes'});providerCalls++;if(mode==='error')return Response.json({error:{}},{status:500});return Response.json({status:'completed',output:[{content:[{type:'output_text',text:'A useful reply.'}]}],...(mode==='unknown'?{}:{usage:{input_tokens:1000,output_tokens:100}})});};
const usage=(token='first')=>worker.fetch(new Request('https://test/v1/usage',{headers:{Authorization:'Bearer '+token}}),env);
const generate=(prompt,token='first')=>worker.fetch(new Request('https://test/v1/generate',{method:'POST',headers:{Authorization:'Bearer '+token},body:JSON.stringify({task:'complex',instructions:'',prompt,schema:'text'})}),env);
let checks=0;const check=(title,fn)=>{fn();checks++;console.log('PASS '+title)};
try {
 let r=await worker.fetch(new Request('https://test/v1/usage'),env);check('usage requires authentication and makes no provider call',()=>{assert.equal(r.status,401);assert.equal(providerCalls,0)});
 let summary=await (await usage()).json();check('new account has three real zero counters and disabled preview limits',()=>{assert.equal(summary.enforced,false);assert.equal(summary.periods.length,3);assert(summary.periods.every(p=>p.calls===0));});
 assert.equal((await generate('first')).status,200);summary=await (await usage()).json();check('successful generation charges measured model cost once per period',()=>{for(const p of summary.periods){assert.equal(p.costNanoUSD,150000);assert.equal(p.calls,1);assert.equal(p.estimatedCalls,0)}});
 await generate('first');const cached=await (await usage()).json();check('cached reply and refreshing usage are free',()=>{assert.equal(providerCalls,1);assert.equal(cached.periods[0].calls,1)});
 const second=await (await usage('second')).json();check('client cannot read another account by query parameter',()=>{assert.equal(second.periods[0].calls,0)});
 let forged=await worker.fetch(new Request('https://test/v1/usage?user=first',{headers:{Authorization:'Bearer second'}}),env);assert.equal((await forged.json()).periods[0].calls,0);
 mode='error';await generate('failed');summary=await (await usage()).json();check('failed output does not consume study allowance',()=>assert.equal(summary.periods[0].calls,1));
 mode='unknown';await generate('no totals');summary=await (await usage()).json();check('missing token totals are transparently marked estimated',()=>assert.equal(summary.periods[0].estimatedCalls,1));
 objects.delete('user:first');summary=await (await usage()).json();check('usage survives object restart and device changes',()=>assert.equal(summary.periods[0].calls,2));
 check('10-hour, Monday week, leap month and year rollovers are exact',()=>{
  for(const now of [Date.UTC(2026,11,31,23,59,59,999),Date.UTC(2028,1,29,23,59),Date.UTC(2026,10,2)]){
   for(const p of usagePeriods(now)){assert(p.starts<=now&&p.ends>now);assert.equal(usagePeriods(p.ends).find(x=>x.kind===p.kind).starts,p.ends);}
  }
  const w=usagePeriods(Date.UTC(2026,10,1)).find(p=>p.kind==='week');assert.equal(new Date(w.starts).getUTCDay(),1);
 });
 clock=Date.UTC(2027,0,1);summary=await (await usage()).json();check('new periods reset counters without deleting other accounts',()=>assert(summary.periods.every(p=>p.calls===0)));
 const obj=get('user:first');obj.recordStudyUsage(60000000,false);summary=await (await usage()).json();check('preview allowance never blocks work even when exceeded',()=>assert(summary.periods[2].costNanoUSD>summary.periods[2].allowanceNanoUSD));
 mode='ok';assert.equal((await generate('above preview')).status,200);
 const record=obj.recordStudyUsage;obj.recordStudyUsage=()=>{throw Error('storage failure')};r=await generate('meter failure');obj.recordStudyUsage=record;check('telemetry storage failure cannot break an AI answer',()=>assert.equal(r.status,200));
 console.log(checks+' usage checks passed; mocked provider/auth and real SQLite, not Cloudflare runtime.');
} finally {globalThis.fetch=originalFetch;Date.now=originalNow;unlinkSync(file);}
