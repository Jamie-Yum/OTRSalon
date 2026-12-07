-- 히어로 배경 사진 직접 올리기: otr_files(season 0, salon 0, kind 'hero')에 저장, 홈페이지는 공개 함수로 읽음
create or replace function otr_public_hero() returns text
language sql security definer set search_path = public stable as $$
  select b64 from otr_files where season_no=0 and salon_no=0 and kind='hero';
$$;
revoke all on function otr_public_hero() from public;
grant execute on function otr_public_hero() to anon, authenticated;
select 'done' as r;
