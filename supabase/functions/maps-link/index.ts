// maps-link : เปิดลิงก์สั้นของ Google Maps แล้วคืนลิงก์เต็ม (เบราว์เซอร์ทำเองไม่ได้)
// ใช้ได้เฉพาะคนที่มีรหัสทริปและ PIN และตามลิงก์เฉพาะโดเมนของ Google Maps
// Deploy โดยปิด "Verify JWT" (ฟังก์ชันตรวจ PIN เอง)
const CORS = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'content-type, apikey, authorization', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const reply = (body) => new Response(JSON.stringify(body), { headers: { ...CORS, 'Content-Type': 'application/json' } });
const SHORT = /^(maps\.app\.goo\.gl|goo\.gl)$/;
const FULL = /^((www|maps|consent)\.)?google\.(com|co\.th)$/;
const allowed = (u) => u.protocol === 'https:' && !u.port && !u.username && (SHORT.test(u.hostname) || FULL.test(u.hostname));

async function handle(req, env) {
  if (req.method === 'OPTIONS') return new Response(null, { headers: CORS });
  if (req.method !== 'POST') return reply({ ok: false, error: 'invalid' });
  let b; try { b = await req.json(); } catch { return reply({ ok: false, error: 'invalid' }); }
  let u; try { u = new URL(String(b.url).slice(0, 500)); } catch { return reply({ ok: false, error: 'invalid' }); }
  if (!allowed(u) || !SHORT.test(u.hostname)) return reply({ ok: false, error: 'invalid' });
  // ตรวจ PIN ด้วย tt_write แบบไม่มีรายการ (ไม่เขียนข้อมูล)
  const key = req.headers.get('apikey') || '';
  const check = await fetch(env('SUPABASE_URL') + '/rest/v1/rpc/tt_write', { method: 'POST', headers: { 'Content-Type': 'application/json', apikey: key }, body: JSON.stringify({ p_code: String(b.code), p_pin: String(b.pin), p_ops: [] }) });
  if (!check.ok || !(await check.json()).ok) return reply({ ok: false, error: 'denied' });
  try {
    for (let hop = 0; hop < 5; hop++) {
      if (!SHORT.test(u.hostname)) break;
      const r = await fetch(u, { redirect: 'manual', signal: AbortSignal.timeout(8000) });
      await r.body?.cancel();
      const next = r.headers.get('location');
      if (!next) break;
      u = new URL(next, u);
      // หน้าขอความยินยอมของ Google เก็บลิงก์จริงไว้ใน continue
      if (u.hostname.startsWith('consent.') && u.searchParams.get('continue')) u = new URL(u.searchParams.get('continue'));
      if (!allowed(u)) return reply({ ok: false, error: 'unsupported' });
    }
  } catch { return reply({ ok: false, error: 'net' }); }
  return SHORT.test(u.hostname) ? reply({ ok: false, error: 'unresolved' }) : reply({ ok: true, url: u.href });
}

if (typeof Deno !== 'undefined') Deno.serve((req) => handle(req, (k) => Deno.env.get(k)));
else globalThis.mapsLink = handle;
