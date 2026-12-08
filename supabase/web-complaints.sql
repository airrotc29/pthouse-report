-- 인터넷 민원 (월간홍보 QR → 입주자 민원 접수 → 소장 답변)
-- 입주자(로그인 없음)는 아래 함수(wc_*)로만 접수·조회합니다. 표(web_complaints)는 직접 읽거나 쓸 수 없습니다.
-- 소장은 자기 사업소 민원만, 본사는 전체를 봅니다.
-- 개인정보: 이름·연락처는 선택 항목이며 동의(개인정보 보호법 제15조 제1항 제1호·제2항)를 받은 경우에만 저장.
--          처리 완료 1년 지나면 접수 때 자동 파기(같은 법 제21조 제1항).

create table if not exists public.web_complaints (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  site_key text not null references public.sites(key),
  category text not null default '기타',
  title text not null,
  body text not null,
  unit text,
  name text,
  contact text,
  pw_hash text not null,
  status text not null default 'open' check (status in ('open', 'doing', 'done')),
  answer text,
  answered_by text,
  answered_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists web_complaints_site_idx on public.web_complaints (site_key, created_at desc);

alter table public.web_complaints enable row level security;
revoke all on public.web_complaints from anon, authenticated;
-- 비밀번호 해시(pw_hash)는 소장·본사도 볼 수 없게 열 단위로 허용
grant select (id, code, site_key, category, title, body, unit, name, contact, status, answer, answered_by, answered_at, created_at) on public.web_complaints to authenticated;
drop policy if exists "wc read" on public.web_complaints;
create policy "wc read" on public.web_complaints for select to authenticated
  using (public.is_hq() or site_key = public.auth_site());

-- 사업소 이름 (QR 첫 화면 제목용)
create or replace function public.wc_site(p_key text) returns text
language sql stable security definer set search_path = public as $$
  select name from public.sites where key = p_key and active
$$;

-- 민원 접수 → 접수번호 반환
create or replace function public.wc_submit(p_key text, p_category text, p_title text, p_body text,
  p_unit text, p_name text, p_contact text, p_pw text, p_agree boolean) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare v_code text; v_chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; i int;
begin
  if not exists (select 1 from public.sites where key = p_key and active) then raise exception '사업소를 찾을 수 없습니다'; end if;
  p_title := btrim(coalesce(p_title, '')); p_body := btrim(coalesce(p_body, ''));
  if length(p_title) < 2 or length(p_title) > 80 then raise exception '제목은 2~80자로 적어 주세요'; end if;
  if length(p_body) < 5 or length(p_body) > 2000 then raise exception '내용은 5~2000자로 적어 주세요'; end if;
  if length(coalesce(p_pw, '')) < 4 or length(p_pw) > 30 then raise exception '비밀번호는 4~30자로 정해 주세요'; end if;
  if (nullif(btrim(coalesce(p_name, '')), '') is not null or nullif(btrim(coalesce(p_contact, '')), '') is not null) and not coalesce(p_agree, false) then
    raise exception '이름·연락처를 남기려면 개인정보 수집·이용에 동의해 주세요';
  end if;
  if (select count(*) from public.web_complaints where site_key = p_key and created_at > now() - interval '1 minute') >= 5
     or (select count(*) from public.web_complaints where created_at > now() - interval '1 hour') >= 300 then
    raise exception '접수가 많습니다. 잠시 뒤 다시 시도해 주세요';
  end if;
  delete from public.web_complaints where status = 'done' and answered_at < now() - interval '1 year';
  loop
    v_code := '';
    for i in 1..8 loop v_code := v_code || substr(v_chars, 1 + floor(random() * length(v_chars))::int, 1); end loop;
    exit when not exists (select 1 from public.web_complaints where code = v_code);
  end loop;
  insert into public.web_complaints (code, site_key, category, title, body, unit, name, contact, pw_hash)
  values (v_code, p_key, left(coalesce(nullif(btrim(p_category), ''), '기타'), 20), p_title, p_body,
          left(nullif(btrim(coalesce(p_unit, '')), ''), 30), left(nullif(btrim(coalesce(p_name, '')), ''), 30),
          left(nullif(btrim(coalesce(p_contact, '')), ''), 40), crypt(p_pw, gen_salt('bf')));
  return v_code;
end $$;

-- 내 민원 확인 (접수번호 + 비밀번호)
create or replace function public.wc_lookup(p_code text, p_pw text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare r public.web_complaints;
begin
  select * into r from public.web_complaints where code = upper(btrim(coalesce(p_code, '')));
  if not found or r.pw_hash <> crypt(coalesce(p_pw, ''), r.pw_hash) then return null; end if;
  return json_build_object('code', r.code, 'site', (select name from public.sites where key = r.site_key), 'category', r.category,
    'title', r.title, 'body', r.body, 'status', r.status, 'answer', r.answer, 'answered_at', r.answered_at, 'created_at', r.created_at);
end $$;

-- 소장(자기 사업소)·본사: 상태 변경·답변
create or replace function public.wc_answer(p_id uuid, p_status text, p_answer text) returns void
language plpgsql security definer set search_path = public as $$
declare v_site text; v_name text;
begin
  if auth.uid() is null then raise exception '로그인이 필요합니다'; end if;
  select site_key into v_site from public.web_complaints where id = p_id;
  if not found then raise exception '민원을 찾을 수 없습니다'; end if;
  if not (public.is_hq() or v_site = public.auth_site()) then raise exception '내 사업소 민원만 답변할 수 있습니다'; end if;
  if p_status not in ('open', 'doing', 'done') then raise exception '상태 값이 올바르지 않습니다'; end if;
  if p_status = 'done' and length(btrim(coalesce(p_answer, ''))) < 2 then raise exception '답변 내용을 적어 주세요'; end if;
  select coalesce(name, '관리사무소') into v_name from public.profiles where id = auth.uid();
  update public.web_complaints set status = p_status,
    answer = nullif(btrim(coalesce(p_answer, '')), ''),
    answered_by = case when nullif(btrim(coalesce(p_answer, '')), '') is null then answered_by else v_name end,
    answered_at = case when nullif(btrim(coalesce(p_answer, '')), '') is null then answered_at else now() end
  where id = p_id;
end $$;

-- 본사만 삭제 (장난·중복 접수 정리)
create or replace function public.wc_delete(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_hq() then raise exception '본사만 삭제할 수 있습니다'; end if;
  delete from public.web_complaints where id = p_id;
end $$;

revoke all on function public.wc_site(text), public.wc_submit(text, text, text, text, text, text, text, text, boolean),
  public.wc_lookup(text, text), public.wc_answer(uuid, text, text), public.wc_delete(uuid) from public;
grant execute on function public.wc_site(text), public.wc_submit(text, text, text, text, text, text, text, text, boolean),
  public.wc_lookup(text, text) to anon, authenticated;
grant execute on function public.wc_answer(uuid, text, text), public.wc_delete(uuid) to authenticated;

do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'web_complaints') then
    alter publication supabase_realtime add table public.web_complaints;
  end if;
end $$;
