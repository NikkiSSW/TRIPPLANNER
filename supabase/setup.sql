-- Trip Together : ฐานข้อมูล (รันทั้งไฟล์ใน Supabase > SQL Editor)
-- รันซ้ำได้ ข้อมูลเดิมไม่หาย
-- ความปลอดภัย: ตารางปิดทั้งหมด เข้าถึงได้ผ่านฟังก์ชันที่ต้องใช้รหัสทริป + PIN เท่านั้น

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.tt_trips (
  code text primary key,
  pin_hash text not null,
  info jsonb not null,
  rev bigint not null default 1
);
create table if not exists public.tt_rows (
  trip text not null references public.tt_trips(code) on delete cascade,
  kind text not null,
  id text not null,
  data jsonb not null,
  seq bigserial,
  primary key (trip, kind, id)
);
create table if not exists public.tt_images (
  trip text not null references public.tt_trips(code) on delete cascade,
  id text not null,
  image text not null,
  primary key (trip, id)
);
create table if not exists public.tt_fails (
  trip text not null,
  at timestamptz not null default now()
);

alter table public.tt_trips  enable row level security;
alter table public.tt_rows   enable row level security;
alter table public.tt_images enable row level security;
alter table public.tt_fails  enable row level security;
revoke all on public.tt_trips, public.tt_rows, public.tt_images, public.tt_fails from anon, authenticated;

-- ตรวจ PIN : คืน null เมื่อผ่าน, หรือรหัสข้อผิดพลาด (ผิดเกิน 20 ครั้งใน 15 นาที = ล็อกชั่วคราว)
create or replace function public.tt_check(p_code text, p_pin text)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare h text;
begin
  perform pg_advisory_xact_lock(hashtext('tt:' || coalesce(p_code,'')));
  select pin_hash into h from tt_trips where code = p_code;
  if h is null then return 'bad_pin'; end if;
  if (select count(*) from tt_fails where trip = p_code and at > now() - interval '15 minutes') >= 20 then
    return 'locked';
  end if;
  if crypt(coalesce(p_pin,''), h) <> h then
    insert into tt_fails(trip) values (p_code);
    return 'bad_pin';
  end if;
  return null;
end $$;

create or replace function public.tt_snapshot(p_code text)
returns jsonb language sql security definer set search_path = public as $$
  select jsonb_build_object('ok', true, 'rev', t.rev, 'info', t.info,
    'rows', coalesce((select jsonb_agg(jsonb_build_object('kind', r.kind, 'id', r.id, 'data', r.data) order by r.seq)
                      from tt_rows r where r.trip = t.code), '[]'::jsonb))
  from tt_trips t where t.code = p_code
$$;

create or replace function public.tt_sync(p_code text, p_pin text, p_rev bigint default 0)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text; v bigint;
begin
  e := tt_check(p_code, p_pin);
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  select rev into v from tt_trips where code = p_code;
  if v = p_rev then return jsonb_build_object('ok', true, 'rev', v, 'unchanged', true); end if;
  return tt_snapshot(p_code);
end $$;

-- ops: [{"op":"put|patch|del","kind":"...","id":"...","data":{...}}]  ทำสำเร็จทั้งชุดหรือไม่ทำเลย
create or replace function public.tt_write(p_code text, p_pin text, p_ops jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text; o jsonb; k text; i text; v text; d jsonb; cap int;
begin
  e := tt_check(p_code, p_pin);
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  if jsonb_typeof(p_ops) <> 'array' or jsonb_array_length(p_ops) > 200 then
    return jsonb_build_object('ok', false, 'error', 'invalid');
  end if;
  begin
    for o in select * from jsonb_array_elements(p_ops) loop
      v := o->>'op'; k := o->>'kind'; i := o->>'id'; d := o->'data';
      if k is null or i is null or length(i) > 120
         or k not in ('member','act','wish','item','exp','pay','vote','rsvp','room','ci','visited','image',
                       'photo','arrive','loc','type')
         or v is null or v not in ('put','patch','del') then
        raise exception 'invalid';
      end if;
      if v <> 'del' and (d is null or jsonb_typeof(d) <> 'object') then raise exception 'invalid'; end if;

      if k = 'image' then
        if v = 'del' then
          delete from tt_images where trip = p_code and id = i;
        else
          if coalesce(d->>'image','') !~ '^data:(image/(jpeg|png)|application/pdf);base64,'
             or length(d->>'image') > 900000 + 500000 * (d->>'image' like 'data:application/pdf%')::int then
            raise exception 'image';
          end if;
          if (select count(*) from tt_images where trip = p_code) >= 400 then raise exception 'limit'; end if;
          insert into tt_images values (p_code, i, d->>'image')
          on conflict (trip, id) do update set image = excluded.image;
        end if;
        continue;
      end if;

      if v = 'del' then
        delete from tt_rows where trip = p_code and kind = k and id = i;
        continue;
      end if;
      if length(d::text) > 8000 then raise exception 'invalid'; end if;
      -- กันจองเตียงเกินจำนวน
      if k = 'room' then
        select (r->>'cap')::int into cap
          from tt_rows a, jsonb_array_elements(a.data->'rooms') r
          where a.trip = p_code and a.kind = 'act' and a.id = split_part(i, ':', 1) and r->>'no' = d->>'room';
        if cap is null then raise exception 'invalid'; end if;
        if (select count(*) from tt_rows where trip = p_code and kind = 'room' and id <> i
              and split_part(id, ':', 1) = split_part(i, ':', 1) and data->>'room' = d->>'room') >= cap then
          raise exception 'full';
        end if;
      end if;
      if v = 'patch' then
        -- patch ไม่สร้างรายการที่ถูกลบไปแล้วขึ้นมาใหม่
        update tt_rows set data = data || d where trip = p_code and kind = k and id = i;
      else
        insert into tt_rows(trip, kind, id, data) values (p_code, k, i, d)
        on conflict (trip, kind, id) do update set data = excluded.data;
      end if;
    end loop;
    if (select count(*) from tt_rows where trip = p_code) > 3000 then raise exception 'limit'; end if;
    update tt_trips set rev = rev + 1 where code = p_code;
  exception when others then
    return jsonb_build_object('ok', false, 'error',
      case when sqlerrm in ('invalid','image','limit','full') then sqlerrm else 'invalid' end);
  end;
  return tt_snapshot(p_code);
end $$;

create or replace function public.tt_image(p_code text, p_pin text, p_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e text;
begin
  e := tt_check(p_code, p_pin);
  if e is not null then return jsonb_build_object('ok', false, 'error', e); end if;
  return jsonb_build_object('ok', true, 'image', (select image from tt_images where trip = p_code and id = p_id));
end $$;

revoke execute on function public.tt_check(text,text), public.tt_snapshot(text),
  public.tt_sync(text,text,bigint), public.tt_write(text,text,jsonb), public.tt_image(text,text,text)
  from public, anon, authenticated;
grant execute on function public.tt_sync(text,text,bigint), public.tt_write(text,text,jsonb),
  public.tt_image(text,text,text) to anon;
