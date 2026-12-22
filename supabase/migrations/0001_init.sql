-- with-baseball 초기 스키마
-- Supabase SQL Editor에 통째로 붙여넣어 실행하세요.
--
-- 모든 테이블은 public 이 아니라 with_baseball 스키마에 만든다. 다른 앱(와글)과 같은
-- Supabase 프로젝트를 나눠 써도 테이블 이름(teams 등)이 부딪히지 않게 하기 위해서다.
-- 앱은 src/lib/supabase/server.ts 에서 이 스키마를 지정해 접속한다.
-- ※ Supabase 대시보드 > Project Settings > Data API > Exposed schemas 에
--   with_baseball 을 추가해야 앱이 이 스키마에 접근할 수 있다.

create schema if not exists with_baseball;

-- ---------------------------------------------------------------------------
-- 팀
-- ---------------------------------------------------------------------------
create table if not exists with_baseball.teams (
  id           text primary key,        -- KBO 팀 코드: 'LG','OB','HT','SS','LT','SK','NC','WO','HH','KT'
  league       text not null default 'KBO',
  name         text not null,           -- 'LG 트윈스'
  short_name   text not null,           -- 'LG'
  color        text not null,           -- 필터 칩/뱃지 색
  home_stadium text,
  sort_order   int  not null default 0
);

-- ---------------------------------------------------------------------------
-- 경기
-- ---------------------------------------------------------------------------
create table if not exists with_baseball.games (
  id           uuid primary key default gen_random_uuid(),
  league       text not null default 'KBO',
  season       int  not null,
  game_date    date not null,
  start_time   time,                                  -- 시간 미정이면 null
  home_team_id text not null references with_baseball.teams(id),
  away_team_id text not null references with_baseball.teams(id),
  stadium      text,
  status       text not null default 'scheduled'
               check (status in ('scheduled', 'postponed', 'canceled', 'finished')),
  source       text not null default 'manual'
               check (source in ('manual', 'crawl')),
  -- '{날짜}-{원정}-{홈}-{더블헤더순번}' 예: '2026-04-01-OB-LG-0'
  -- 수기 등록과 크롤러가 같은 규칙을 쓰므로 서로 덮어써도 중복이 생기지 않는다.
  external_key text not null unique,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint games_teams_differ check (home_team_id <> away_team_id)
);

create index if not exists games_game_date_idx on with_baseball.games (game_date);
create index if not exists games_home_team_idx on with_baseball.games (home_team_id);
create index if not exists games_away_team_idx on with_baseball.games (away_team_id);

-- ---------------------------------------------------------------------------
-- 조율 방
-- ※ 나중에 그룹 기능을 붙일 땐 groups 테이블 신설 + rooms.group_id uuid null 추가면 된다.
-- ---------------------------------------------------------------------------
create table if not exists with_baseball.rooms (
  id          uuid primary key default gen_random_uuid(),
  slug        text unique not null,    -- 공유 URL에 쓰이는 짧은 id
  title       text not null,
  owner_token uuid not null default gen_random_uuid(),  -- 방장 브라우저 쿠키에 저장
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null default (now() + interval '90 days')
);

-- 방에 담긴 후보 경기
create table if not exists with_baseball.room_games (
  room_id uuid not null references with_baseball.rooms(id) on delete cascade,
  game_id uuid not null references with_baseball.games(id) on delete cascade,
  primary key (room_id, game_id)
);

-- ---------------------------------------------------------------------------
-- 참가자 (익명 — 로그인 없이 닉네임만)
-- ---------------------------------------------------------------------------
create table if not exists with_baseball.participants (
  id         uuid primary key default gen_random_uuid(),
  room_id    uuid not null references with_baseball.rooms(id) on delete cascade,
  nickname   text not null,
  edit_token uuid not null default gen_random_uuid(),  -- 쿠키에 저장 → 본인 응답 재수정
  user_id    uuid,                    -- ※ 지금은 항상 null. 로그인 붙일 때 익명 참가자 병합용
  created_at timestamptz not null default now(),
  unique (room_id, nickname)
);

create index if not exists participants_room_idx on with_baseball.participants (room_id);

-- ---------------------------------------------------------------------------
-- 투표
-- ---------------------------------------------------------------------------
create table if not exists with_baseball.votes (
  participant_id uuid not null references with_baseball.participants(id) on delete cascade,
  game_id        uuid not null references with_baseball.games(id) on delete cascade,
  value          text not null check (value in ('yes', 'maybe', 'no')),
  updated_at     timestamptz not null default now(),
  primary key (participant_id, game_id)
);

-- ---------------------------------------------------------------------------
-- RLS: 전 테이블 deny-by-default.
-- 브라우저는 Supabase에 직접 접근하지 않는다. 모든 읽기/쓰기는 Next.js 서버에서
-- service-role 키로 수행한다(service-role은 RLS를 우회). 정책을 하나도 만들지
-- 않았으므로 anon 키로는 아무것도 읽거나 쓸 수 없다.
-- 로그인을 도입하는 시점에 여기에 제대로 된 정책을 작성한다.
-- ---------------------------------------------------------------------------
alter table with_baseball.teams        enable row level security;
alter table with_baseball.games        enable row level security;
alter table with_baseball.rooms        enable row level security;
alter table with_baseball.room_games   enable row level security;
alter table with_baseball.participants enable row level security;
alter table with_baseball.votes        enable row level security;

-- ---------------------------------------------------------------------------
-- 권한: 이 스키마는 서버(service_role)만 쓴다.
-- anon / authenticated 에는 스키마 사용 권한조차 주지 않으므로, Data API에 스키마를
-- 노출해도 publishable(anon) 키로는 "permission denied" 가 난다. RLS는 그 뒤의 두 번째 잠금.
-- ---------------------------------------------------------------------------
revoke all on schema with_baseball from public, anon, authenticated;
revoke all on all tables in schema with_baseball from public, anon, authenticated;
grant usage on schema with_baseball to service_role;
grant all on all tables    in schema with_baseball to service_role;
grant all on all sequences in schema with_baseball to service_role;
alter default privileges in schema with_baseball grant all on tables    to service_role;
alter default privileges in schema with_baseball grant all on sequences to service_role;
