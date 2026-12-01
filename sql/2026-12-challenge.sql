-- =====================================================================
-- 클라이짐 회원앱 · 12월 개인운동 챌린지 / 실시간 랭킹
-- Supabase SQL Editor 에서 1회 실행하세요. (프로젝트 klygym-member)
-- 기존 테이블(klygym_members)·RPC(klygym_member_get/save/homework_toggle)는
-- 건드리지 않습니다. 새 테이블 1개 + 새 함수 3개만 추가합니다.
-- 다시 실행해도 안전합니다(create ... if not exists / or replace).
-- =====================================================================

create table if not exists public.klygym_challenge (
  member_code text         not null,          -- 회원 코드 (klygym_members.member_code 와 같은 값)
  member_name text         not null default '',
  cday        date         not null,          -- 인증 날짜 (한국 시간 기준)
  km          numeric(6,2) not null default 0, -- 그날 달린 거리(km). 0 도 인증으로 인정
  memo        text         not null default '',
  photo       text,                           -- 인증 사진 1장 (축소된 data URL)
  updated_at  timestamptz  not null default now(),
  primary key (member_code, cday)             -- 1인 1일 1행
);

comment on table public.klygym_challenge is '클라이짐 개인운동 인증 로그 — 12월 챌린지 스탬프·거리 랭킹';

alter table public.klygym_challenge enable row level security;
-- RLS 정책을 만들지 않습니다 → anon 키로는 테이블 직접 조회/수정 불가.
-- 아래 security definer 함수로만 한 줄씩 쓰고, 집계 결과만 돌려받습니다.

-- ---------------------------------------------------------------------
-- 1) 오늘 인증 저장 (같은 날 다시 하면 덮어쓰기, 사진을 안 보내면 이전 사진 유지)
-- ---------------------------------------------------------------------
create or replace function public.klygym_challenge_checkin(
  p_code  text,
  p_name  text    default '',
  p_km    numeric default 0,
  p_memo  text    default '',
  p_photo text    default null
) returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_day  date := (now() at time zone 'Asia/Seoul')::date;
  v_code text := upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  v_km   numeric;
begin
  if v_code = '' then raise exception 'member code required'; end if;

  insert into public.klygym_challenge as c
         (member_code, member_name, cday, km, memo, photo, updated_at)
  values (v_code,
          coalesce(nullif(trim(coalesce(p_name, '')), ''), '회원'),
          v_day,
          least(greatest(coalesce(p_km, 0), 0), 200),
          left(coalesce(p_memo, ''), 200),
          nullif(coalesce(p_photo, ''), ''),
          now())
  on conflict (member_code, cday) do update
     set member_name = excluded.member_name,
         km          = excluded.km,
         memo        = excluded.memo,
         photo       = coalesce(excluded.photo, c.photo),
         updated_at  = now();

  select km into v_km
    from public.klygym_challenge
   where member_code = v_code and cday = v_day;

  return jsonb_build_object('ok', true, 'day', v_day, 'km', v_km);
end $$;

-- ---------------------------------------------------------------------
-- 2) 랭킹 보드 — 오늘 거리 TOP · 이번 달 출석(스탬프) 랭킹 · 내 기록
--    p_month: 'YYYY-MM' (없으면 이번 달), p_code: 내 회원 코드(선택)
--    사진은 무겁기 때문에 여기서 보내지 않습니다. (3번 함수로 따로)
-- ---------------------------------------------------------------------
create or replace function public.klygym_challenge_board(
  p_month text default null,
  p_code  text default null
) returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_day   date := (now() at time zone 'Asia/Seoul')::date;
  v_month text := coalesce(nullif(trim(coalesce(p_month, '')), ''), to_char(v_day, 'YYYY-MM'));
  v_start date;
  v_end   date;
  v_code  text := upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  v_today  jsonb;
  v_all    jsonb;
  v_stamps jsonb;
  v_mine   jsonb;
begin
  if v_month !~ '^[0-9]{4}-[0-9]{2}$' then
    raise exception 'p_month must be YYYY-MM';
  end if;
  v_start := (v_month || '-01')::date;
  v_end   := v_start + interval '1 month';

  -- 오늘 거리 랭킹 (0km 인증은 거리 순위에서 제외)
  select coalesce(jsonb_agg(jsonb_build_object(
           'code', member_code, 'name', member_name, 'km', km, 'memo', memo,
           'photo', (photo is not null)) order by km desc, updated_at asc), '[]'::jsonb)
    into v_today
    from public.klygym_challenge
   where cday = v_day and km > 0;

  -- 오늘 인증 전체(거리 0 포함 — 트레이너 화면용)
  select coalesce(jsonb_agg(jsonb_build_object(
           'code', member_code, 'name', member_name, 'km', km, 'memo', memo,
           'photo', (photo is not null)) order by updated_at asc), '[]'::jsonb)
    into v_all
    from public.klygym_challenge
   where cday = v_day;

  -- 이번 달 출석(스탬프) 랭킹
  select coalesce(jsonb_agg(jsonb_build_object(
           'code', member_code, 'name', member_name, 'days', n, 'km', km_sum)
           order by n desc, km_sum desc, member_name), '[]'::jsonb)
    into v_stamps
    from (select member_code,
                 max(member_name) as member_name,
                 count(*)         as n,
                 sum(km)          as km_sum
            from public.klygym_challenge
           where cday >= v_start and cday < v_end
           group by member_code) s;

  -- 내 기록 (날짜별 거리)
  if v_code <> '' then
    select coalesce(jsonb_agg(jsonb_build_object('d', cday, 'km', km, 'memo', memo)
                              order by cday desc), '[]'::jsonb)
      into v_mine
      from public.klygym_challenge
     where member_code = v_code and cday >= v_start and cday < v_end;
  else
    v_mine := '[]'::jsonb;
  end if;

  return jsonb_build_object(
    'month',   v_month,
    'day',     v_day,
    'today',   v_today,
    'today_all', v_all,
    'stamps',  v_stamps,
    'mine',    v_mine,
    'members', (select count(distinct member_code) from public.klygym_challenge
                 where cday >= v_start and cday < v_end),
    'checks',  (select count(*) from public.klygym_challenge
                 where cday >= v_start and cday < v_end)
  );
end $$;

-- ---------------------------------------------------------------------
-- 3) 인증 사진 보기 (트레이너가 필요할 때만 호출 — 하루치 최대 24장)
-- ---------------------------------------------------------------------
create or replace function public.klygym_challenge_shots(
  p_day text default null
) returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_day date := coalesce(nullif(trim(coalesce(p_day, '')), '')::date,
                         (now() at time zone 'Asia/Seoul')::date);
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'code', member_code, 'name', member_name, 'km', km,
             'memo', memo, 'photo', photo) order by km desc, updated_at asc)
      from (select * from public.klygym_challenge
             where cday = v_day and photo is not null
             order by updated_at desc limit 24) p), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------
-- 실행 권한: anon(앱) 만, 로그인 사용자도 허용
-- ---------------------------------------------------------------------
revoke all on function public.klygym_challenge_checkin(text, text, numeric, text, text) from public;
revoke all on function public.klygym_challenge_board(text, text) from public;
revoke all on function public.klygym_challenge_shots(text) from public;

grant execute on function public.klygym_challenge_checkin(text, text, numeric, text, text) to anon, authenticated;
grant execute on function public.klygym_challenge_board(text, text) to anon, authenticated;
grant execute on function public.klygym_challenge_shots(text) to anon, authenticated;

-- 확인용 (선택):
-- select public.klygym_challenge_board(null, null);
