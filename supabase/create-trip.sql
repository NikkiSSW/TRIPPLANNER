-- รันหลัง setup.sql  >>> เปลี่ยน PIN ด้านล่างเป็นเลข 6 หลักของคุณเองก่อนรัน <<<
-- ห้ามบันทึก PIN จริงลง GitHub
do $$
declare pin text := 'CHANGE-ME';
begin
  if pin !~ '^[0-9]{6,12}$' then
    raise exception 'กรุณาเปลี่ยน PIN เป็นตัวเลขอย่างน้อย 6 หลัก';
  end if;
  insert into public.tt_trips(code, pin_hash, info)
  values ('chiangmai',
          extensions.crypt(pin, extensions.gen_salt('bf', 8)),
          '{"name":"CNX 2026","start":"2026-12-08","end":"2026-12-14","city":"Chiang Mai","country":"764"}')
  on conflict (code) do update set pin_hash = excluded.pin_hash, info = excluded.info;
  delete from public.tt_fails where trip = 'chiangmai';
end $$;
