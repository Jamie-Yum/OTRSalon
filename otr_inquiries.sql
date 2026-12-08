-- 홈페이지 문의하기 + 알림 메일 (otr_notify.sql 다음에 실행)
create table if not exists public.otr_inquiries (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  contact text not null,
  message text not null,
  status text not null default '새 문의',
  memo text,
  created_at timestamptz not null default now()
);
alter table public.otr_inquiries enable row level security;
revoke all on table public.otr_inquiries from anon, authenticated;

-- 발송 함수에 답장 주소(reply_to) 추가
drop function if exists public.otr_notify_send(text,text);
create or replace function public.otr_notify_send(subj text, body text, reply text default null) returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare n otr_notify; rid bigint; b jsonb;
begin
  select * into n from otr_notify where id = 1;
  if coalesce(n.rkey,'') = '' or coalesce(array_length(n.emails,1),0) = 0 then return null; end if;
  b := jsonb_build_object('from', n.sender, 'to', to_jsonb(n.emails), 'subject', subj, 'html', body);
  if reply ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then b := b || jsonb_build_object('reply_to', reply); end if;
  select net.http_post(url := 'https://api.resend.com/emails', body := b,
    headers := jsonb_build_object('Authorization', 'Bearer ' || n.rkey, 'Content-Type', 'application/json')) into rid;
  return rid;
end $$;
revoke all on function public.otr_notify_send(text,text,text) from public, anon, authenticated;

-- 홈페이지: 문의 접수 (hp = 봇 차단용 숨김 칸, 값이 있으면 조용히 무시)
create or replace function public.otr_inquire(name text, contact text, message text, hp text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  if coalesce(hp,'') <> '' then return null; end if;
  if coalesce(trim(name),'') = '' or coalesce(trim(contact),'') = '' or length(trim(coalesce(message,''))) < 5 then
    raise exception '이름, 연락처, 문의 내용을 모두 입력해 주세요.';
  end if;
  if length(name) > 100 or length(contact) > 120 or length(message) > 3000 then
    raise exception '입력 길이를 초과했습니다.';
  end if;
  if exists (select 1 from otr_inquiries q where q.contact = trim(otr_inquire.contact) and q.created_at > now() - interval '10 minutes') then
    raise exception '이미 접수된 문의입니다. 잠시 후 다시 시도해 주세요.';
  end if;
  if (select count(*) from otr_inquiries where created_at > now() - interval '1 day') >= 50 then
    raise exception '오늘 문의가 많아 잠시 접수가 어렵습니다. 내일 다시 시도해 주세요.';
  end if;
  insert into otr_inquiries(name, contact, message) values (trim(name), trim(contact), trim(message)) returning id into rid;
  return rid;
end $$;
revoke all on function public.otr_inquire(text,text,text,text) from public;
grant execute on function public.otr_inquire(text,text,text,text) to anon, authenticated;

-- 새 문의 → 알림 메일 (연락처가 이메일이면 답장 시 문의자에게 감)
create or replace function public.otr_notify_inq() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  begin
    perform otr_notify_send(
      '[ORS] 새 문의 · ' || new.name,
      '<div style="font-family:sans-serif;font-size:15px;line-height:1.7;color:#222">'
      || '<p style="margin:0 0 12px"><b>홈페이지로 새 문의가 들어왔습니다.</b></p>'
      || '<table style="border-collapse:collapse">'
      || '<tr><td style="color:#888;padding:2px 16px 2px 0">이름</td><td>' || otr_h(new.name) || '</td></tr>'
      || '<tr><td style="color:#888;padding:2px 16px 2px 0">연락처</td><td>' || otr_h(new.contact) || '</td></tr>'
      || '</table>'
      || '<p style="margin:16px 0 4px;color:#888">문의 내용</p><p style="margin:0">' || otr_h(new.message) || '</p>'
      || case when new.contact ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
           then '<p style="margin:16px 0 0;color:#888;font-size:13px">이 메일에 답장하면 문의하신 분에게 바로 전달됩니다.</p>' else '' end
      || '<p style="margin:20px 0 0"><a href="https://off-record.kr/admin.html" style="color:#9a7d3a">관리자 화면에서 확인 →</a></p></div>',
      new.contact);
  exception when others then null;
  end;
  return new;
end $$;
revoke all on function public.otr_notify_inq() from public, anon, authenticated;
drop trigger if exists otr_inq_notify on public.otr_inquiries;
create trigger otr_inq_notify after insert on public.otr_inquiries
  for each row execute function public.otr_notify_inq();

-- 관리자: 목록·상태 변경·삭제
create or replace function public.otr_inq_list(pw text) returns setof otr_inquiries
language plpgsql security definer set search_path = public as $$
begin
  if not otr_auth(pw) then raise exception 'unauthorized'; end if;
  return query select * from otr_inquiries order by created_at desc;
end $$;

create or replace function public.otr_inq_update(pw text, rid uuid, new_status text default null, new_memo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not otr_auth(pw) then raise exception 'unauthorized'; end if;
  update otr_inquiries set status = coalesce(new_status, status), memo = coalesce(new_memo, memo) where id = rid;
end $$;

create or replace function public.otr_inq_delete(pw text, rid uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not otr_auth(pw) then raise exception 'unauthorized'; end if;
  delete from otr_inquiries where id = rid;
end $$;

revoke all on function public.otr_inq_list(text) from public;
revoke all on function public.otr_inq_update(text,uuid,text,text) from public;
revoke all on function public.otr_inq_delete(text,uuid) from public;
grant execute on function public.otr_inq_list(text) to anon, authenticated;
grant execute on function public.otr_inq_update(text,uuid,text,text) to anon, authenticated;
grant execute on function public.otr_inq_delete(text,uuid) to anon, authenticated;

select 'otr_inquiries 설치 완료' as result;
