-- 소장 화면에서 건축물대장 업로드 허용 (자기 사업소만)
-- Supabase 대시보드 → SQL Editor 에 붙여 넣고 한 번 실행합니다. 여러 번 실행해도 안전합니다.
--
-- 근거: 개인정보의 안전성 확보조치 기준(개인정보보호위원회 고시) 제5조(접근 권한의 관리)
--       → 권한은 업무에 필요한 최소 범위로: 소장은 자기 사업소(profiles.site_key) 행·폴더만 쓸 수 있습니다.
-- 월간업무보고(reports)는 schema.sql 의 reports_rw 정책으로 이미 소장이 자기 사업소만 올릴 수 있습니다.

-- 1) 사업소 건축물대장(sites.building) 저장: 본사 또는 자기 사업소 소장만
--    sites 테이블 전체 쓰기 권한을 주지 않고, building 열만 바꾸는 함수로 제한합니다.
create or replace function public.set_site_building(p_key text, p_building jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception '로그인이 필요합니다'; end if;
  if not (public.is_hq() or p_key = public.auth_site()) then
    raise exception '내 사업소의 건축물대장만 저장할 수 있습니다';
  end if;
  update public.sites set building = p_building where key = p_key;
  if not found then raise exception '사업소(%)를 찾을 수 없습니다', p_key; end if;
end $$;
revoke all on function public.set_site_building(text, jsonb) from public, anon;
grant execute on function public.set_site_building(text, jsonb) to authenticated;

-- 2) 원본 PDF(buildings/<site_key>/register.pdf): 본사 전체, 소장은 자기 사업소 폴더만 올리기·바꾸기
drop policy if exists "buildings hq write"  on storage.objects;
drop policy if exists "buildings hq update" on storage.objects;
drop policy if exists "buildings write"     on storage.objects;
drop policy if exists "buildings update"    on storage.objects;

create policy "buildings write" on storage.objects for insert to authenticated
  with check (bucket_id = 'buildings' and (public.is_hq() or (storage.foldername(name))[1] = public.auth_site()));
create policy "buildings update" on storage.objects for update to authenticated
  using      (bucket_id = 'buildings' and (public.is_hq() or (storage.foldername(name))[1] = public.auth_site()))
  with check (bucket_id = 'buildings' and (public.is_hq() or (storage.foldername(name))[1] = public.auth_site()));
-- 지우기는 계속 본사만 ("buildings hq delete" 정책 유지)
