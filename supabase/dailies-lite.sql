-- 접속 속도 개선: 일일보고 점검 사진(checkPhotos)을 뺀 가벼운 보기.
-- 현황판은 처음에 이 보기만 읽고, 사진은 보고서·수정 화면을 열 때 그 날짜만 dailies 에서 받습니다.
-- security_invoker = true 라서 dailies 의 RLS(본사 전체 / 소장 자기 사업소)가 그대로 적용됩니다.
create or replace view public.dailies_lite with (security_invoker = true) as
  select site_key, date,
    (entry - 'checkPhotos') || case when jsonb_typeof(entry->'checkPhotos') = 'object' and entry->'checkPhotos' <> '{}'::jsonb then '{"_ph":1}'::jsonb else '{}'::jsonb end as entry
  from public.dailies;
revoke all on public.dailies_lite from anon;
grant select on public.dailies_lite to authenticated;
