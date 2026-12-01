// Tiny Redis-over-REST client (Upstash, provisioned through the Vercel Marketplace). No dependencies.
const url = () => process.env.KV_REST_API_URL || process.env.UPSTASH_REDIS_REST_URL;
const token = () => process.env.KV_REST_API_TOKEN || process.env.UPSTASH_REDIS_REST_TOKEN;
export const configured = () => !!(url() && token());

async function cmd(args) {
  const r = await fetch(url(), { method: 'POST', headers: { Authorization: 'Bearer ' + token() }, body: JSON.stringify(args) });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || j.error) throw new Error(j.error || 'store error ' + r.status);
  return j.result;
}
export const hset = (key, field, value) => cmd(['HSET', key, field, value]);
export const hvals = (key) => cmd(['HVALS', key]);
export const expire = (key, sec) => cmd(['EXPIRE', key, String(sec)]);
