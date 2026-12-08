-- 새 참가 신청 → 이메일 알림 (Resend, pg_net)
-- 받는 주소·API 키는 공개 설정(otr_settings)과 분리된 otr_notify에만 저장. 관리자 비밀번호로만 읽고 씀.
create extension if not exists pg_net with schema extensions;

create table if not exists public.otr_notify (
  id int primary key default 1 check (id = 1),
  emails text[] not null default '{}',
  sender text not null default 'OFF THE RECORD SALON <noreply@off-record.kr>',
  rkey text,
  updated_at timestamptz not null default now()
);
alter table public.otr_notify enable row level security;
revoke all on table public.otr_notify from anon, authenticated;
insert into public.otr_notify(id) values (1) on conflict do nothing;

create or replace function public.otr_h(t text) returns text language sql immutable as $$
  select replace(replace(replace(replace(coalesce(t,''),'&','&amp;'),'<','&lt;'),'>','&gt;'),E'\n','<br>');
$$;

create or replace function public.otr_notify_send(subj text, body text) returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare n otr_notify; rid bigint;
begin
  select * into n from otr_notify where id = 1;
  if coalesce(n.rkey,'') = '' or coalesce(array_length(n.emails,1),0) = 0 then return null; end if;
  select net.http_post(
    url := 'https://api.resend.com/emails',
    body := jsonb_build_object('from', n.sender, 'to', to_jsonb(n.emails), 'subject', subj, 'html', body),
    headers := jsonb_build_object('Authorization', 'Bearer ' || n.rkey, 'Content-Type', 'application/json')
  ) into rid;
  return rid;
end $$;

-- 신청이 들어오면 발송 (관리자 직접 등록은 제외). 발송 실패가 신청 접수를 막지 않음.
create or replace function public.otr_notify_app() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(new.memo,'') = '관리자 직접 등록' then return new; end if;
  begin
    perform otr_notify_send(
      '[ORS] 새 참가 신청 · ' || new.name || ' (' || new.pass || ')',
      '<div style="font-family:sans-serif;font-size:15px;line-height:1.7;color:#222">'
      || '<p style="margin:0 0 12px"><b>새 참가 신청이 들어왔습니다.</b></p>'
      || '<table style="border-collapse:collapse">'
      || '<tr><td style="color:#888;padding:2px 16px 2px 0">이름</td><td>' || otr_h(new.name) || '</td></tr>'
      || '<tr><td style="color:#888;padding:2px 16px 2px 0">연락처</td><td>' || otr_h(new.phone) || '</td></tr>'
      || '<tr><td style="color:#888;padding:2px 16px 2px 0">소속·직함</td><td>' || otr_h(new.role) || '</td></tr>'
      || '<tr><td style="color:#888;padding:2px 16px 2px 0">초대한 분</td><td>' || otr_h(new.inviter) || '</td></tr>'
      || '<tr><td style="color:#888;padding:2px 16px 2px 0">참가권</td><td>' || otr_h(new.pass) || '</td></tr>'
      || coalesce('<tr><td style="color:#888;padding:2px 16px 2px 0">메모</td><td>' || otr_h(new.memo) || '</td></tr>', '')
      || '</table>'
      || '<p style="margin:16px 0 4px;color:#888">질문</p><p style="margin:0">' || otr_h(new.question) || '</p>'
      || '<p style="margin:20px 0 0"><a href="https://off-record.kr/admin.html" style="color:#9a7d3a">관리자 화면에서 확인 →</a></p></div>');
  exception when others then null;
  end;
  return new;
end $$;
drop trigger if exists otr_app_notify on public.otr_applications;
create trigger otr_app_notify after insert on public.otr_applications
  for each row execute function public.otr_notify_app();

-- 관리자: 설정 읽기 (키는 끝 4자리만)
create or replace function public.otr_notify_get(pw text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n otr_notify;
begin
  if not otr_auth(pw) then raise exception 'unauthorized'; end if;
  select * into n from otr_notify where id = 1;
  return jsonb_build_object('emails', to_jsonb(n.emails), 'sender', n.sender,
    'key', case when coalesce(n.rkey,'') = '' then null else right(n.rkey, 4) end);
end $$;

-- 관리자: 저장 (rkey null = 기존 키 유지, '' = 키 삭제)
create or replace function public.otr_notify_set(pw text, emails text[], sender text default null, rkey text default null) returns void
language plpgsql security definer set search_path = public as $$
declare e text;
begin
  if not otr_auth(pw) then raise exception 'unauthorized'; end if;
  emails := coalesce(emails, '{}');
  if coalesce(array_length(emails,1),0) > 10 then raise exception '알림 주소는 10개까지입니다.'; end if;
  foreach e in array emails loop
    if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception '이메일 형식이 아닙니다: %', e; end if;
  end loop;
  update otr_notify set emails = otr_notify_set.emails,
    sender = coalesce(nullif(trim(otr_notify_set.sender),''), otr_notify.sender),
    rkey = case when otr_notify_set.rkey is null then otr_notify.rkey else nullif(trim(otr_notify_set.rkey),'') end,
    updated_at = now()
  where id = 1;
end $$;

-- 관리자: 테스트 메일 → 요청 번호, 결과는 otr_notify_result로 확인
create or replace function public.otr_notify_test(pw text) returns bigint
language plpgsql security definer set search_path = public as $$
declare rid bigint;
begin
  if not otr_auth(pw) then raise exception 'unauthorized'; end if;
  rid := otr_notify_send('[ORS] 알림 테스트',
    '<div style="font-family:sans-serif;font-size:15px;color:#222">신청 알림 메일이 정상적으로 연결되었습니다.</div>');
  if rid is null then raise exception 'API 키와 받는 주소를 먼저 저장하세요.'; end if;
  return rid;
end $$;

create or replace function public.otr_notify_result(pw text, rid bigint) returns jsonb
language plpgsql security definer set search_path = public, net as $$
declare r record;
begin
  if not otr_auth(pw) then raise exception 'unauthorized'; end if;
  select status_code, content, error_msg into r from net._http_response where id = rid;
  if not found then return null; end if;
  return jsonb_build_object('status', r.status_code, 'body', left(coalesce(r.content, r.error_msg, ''), 500));
end $$;

revoke all on function public.otr_notify_send(text,text) from public, anon, authenticated;
revoke all on function public.otr_notify_app() from public, anon, authenticated;
revoke all on function public.otr_notify_get(text) from public;
revoke all on function public.otr_notify_set(text,text[],text,text) from public;
revoke all on function public.otr_notify_test(text) from public;
revoke all on function public.otr_notify_result(text,bigint) from public;
grant execute on function public.otr_notify_get(text) to anon, authenticated;
grant execute on function public.otr_notify_set(text,text[],text,text) to anon, authenticated;
grant execute on function public.otr_notify_test(text) to anon, authenticated;
grant execute on function public.otr_notify_result(text,bigint) to anon, authenticated;

select 'otr_notify 설치 완료' as result;
