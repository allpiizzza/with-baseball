-- with-baseball DB 점검 스크립트
--
-- 0001_init.sql, 0002_fk_indexes.sql, seed/teams.sql 을 적용한 DB에서 실행합니다 (SQL Editor에 통째로 붙여넣고 Run).
-- 전부 한 트랜잭션 안에서 돌고 마지막에 ROLLBACK 하므로 데이터가 남지 않습니다.
-- 실패하면 어떤 항목이 틀렸는지 에러 메시지로 멈추고, 끝까지 가면 'ALL PASSED' 가 찍힙니다.

begin;

-- 테이블은 with_baseball 스키마에 있다. 이 트랜잭션 안에서만 스키마 이름을 생략한다.
set local search_path to with_baseball, public;

create temp table _t (k text primary key, v uuid) on commit drop;
grant all on _t to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 1. 팀 시드
-- ---------------------------------------------------------------------------
do $$ begin
  assert (select count(*) from teams) = 10, 'teams 가 10개가 아님';
  assert (select count(*) from teams where id in ('LG','OB','HT','SS','LT','SK','NC','WO','HH','KT')) = 10, '팀 코드가 다름';
end $$;

-- ---------------------------------------------------------------------------
-- 2. 경기: external_key upsert 는 몇 번을 돌려도 행이 늘지 않고 갱신만 된다
-- ---------------------------------------------------------------------------
insert into games (season, game_date, start_time, home_team_id, away_team_id, stadium, external_key) values
  (2099, '2099-04-01', '18:30', 'LG', 'OB', '잠실', 'TEST-2099-04-01-OB-LG-0'),
  (2099, '2099-04-02', '18:30', 'HT', 'SS', '광주', 'TEST-2099-04-02-SS-HT-0')
on conflict (external_key) do update set start_time = excluded.start_time, updated_at = now();

insert into games (season, game_date, start_time, home_team_id, away_team_id, stadium, external_key) values
  (2099, '2099-04-01', '17:00', 'LG', 'OB', '잠실', 'TEST-2099-04-01-OB-LG-0')
on conflict (external_key) do update set start_time = excluded.start_time, updated_at = now();

do $$ begin
  assert (select count(*) from games where external_key like 'TEST-2099-%') = 2, 'upsert 가 행을 늘림';
  assert (select start_time from games where external_key = 'TEST-2099-04-01-OB-LG-0') = '17:00', 'upsert 가 갱신하지 않음';
  assert (select status from games where external_key = 'TEST-2099-04-01-OB-LG-0') = 'scheduled', 'status 기본값이 scheduled 가 아님';
end $$;

-- 같은 팀끼리 / 없는 팀 / 잘못된 status 는 거부
do $$ begin
  begin
    insert into games (season, game_date, home_team_id, away_team_id, external_key) values (2099, '2099-04-03', 'LG', 'LG', 'TEST-x1');
    raise exception '같은 팀 경기가 들어감';
  exception when check_violation then null; end;
  begin
    insert into games (season, game_date, home_team_id, away_team_id, external_key) values (2099, '2099-04-03', 'LG', 'ZZ', 'TEST-x2');
    raise exception '없는 팀 경기가 들어감';
  exception when foreign_key_violation then null; end;
  begin
    insert into games (season, game_date, home_team_id, away_team_id, status, external_key) values (2099, '2099-04-03', 'LG', 'OB', 'rained', 'TEST-x3');
    raise exception '잘못된 status 가 들어감';
  exception when check_violation then null; end;
end $$;

-- ---------------------------------------------------------------------------
-- 3. 방 만들기 → 후보 경기 담기 (createRoom)
-- ---------------------------------------------------------------------------
with r as (insert into rooms (slug, title) values ('testroom01', '테스트 방') returning id)
insert into _t select 'room', id from r;
insert into room_games (room_id, game_id)
select (select v from _t where k = 'room'), id from games where external_key like 'TEST-2099-%';

do $$ declare r rooms;
begin
  select * into r from rooms where slug = 'testroom01';
  assert r.owner_token is not null, 'owner_token 기본값 없음';
  assert r.expires_at between now() + interval '89 days' and now() + interval '91 days', 'expires_at 이 90일 뒤가 아님';
  assert (select count(*) from room_games where room_id = r.id) = 2, '후보 경기 2개가 아님';
  -- addGamesToRoom 은 upsert(onConflict room_id,game_id) 이므로 다시 담아도 늘지 않아야 함
  insert into room_games (room_id, game_id) select r.id, game_id from room_games where room_id = r.id
  on conflict (room_id, game_id) do nothing;
  assert (select count(*) from room_games where room_id = r.id) = 2, '후보 경기 중복';
  begin
    insert into rooms (slug, title) values ('testroom01', '중복');
    raise exception 'slug 중복이 허용됨';
  exception when unique_violation then null; end;
end $$;

-- ---------------------------------------------------------------------------
-- 4. 참여 (joinRoom): 방 안에서 닉네임은 하나만, 다른 방에선 같은 닉네임 가능
-- ---------------------------------------------------------------------------
with p as (insert into participants (room_id, nickname) select v, '철수' from _t where k = 'room' returning id)
insert into _t select 'p1', id from p;
with p as (insert into participants (room_id, nickname) select v, '영희' from _t where k = 'room' returning id)
insert into _t select 'p2', id from p;

do $$ begin
  assert (select edit_token from participants where id = (select v from _t where k = 'p1')) is not null, 'edit_token 기본값 없음';
  begin
    insert into participants (room_id, nickname) select v, '철수' from _t where k = 'room';
    raise exception '같은 방 닉네임 중복이 허용됨';
  exception when unique_violation then null; end;   -- 앱은 23505 로 안내 문구를 띄움
  insert into rooms (slug, title) values ('testroom02', '다른 방');
  insert into participants (room_id, nickname) select id, '철수' from rooms where slug = 'testroom02';
end $$;

-- ---------------------------------------------------------------------------
-- 5. 투표 (castVote): upsert 로 바꿔 찍기, 이상한 값 거부
-- ---------------------------------------------------------------------------
insert into votes (participant_id, game_id, value)
select (select v from _t where k = 'p1'), id, 'yes' from games where external_key like 'TEST-2099-%';
insert into votes (participant_id, game_id, value)
select (select v from _t where k = 'p2'), id, 'maybe' from games where external_key like 'TEST-2099-%';
insert into votes (participant_id, game_id, value, updated_at)
select (select v from _t where k = 'p2'), id, 'yes', now() from games where external_key = 'TEST-2099-04-01-OB-LG-0'
on conflict (participant_id, game_id) do update set value = excluded.value, updated_at = excluded.updated_at;

do $$ begin
  assert (select count(*) from votes where participant_id = (select v from _t where k = 'p2')) = 2, '투표 upsert 가 행을 늘림';
  -- 두 명 모두 O 인 경기는 04-01 하나
  assert (
    select count(*) from (
      select v.game_id from votes v join participants p on p.id = v.participant_id
      where p.room_id = (select v from _t where k = 'room')
      group by v.game_id having bool_and(v.value = 'yes') and count(*) = 2
    ) s
  ) = 1, '전원 O 집계가 틀림';
  begin
    insert into votes (participant_id, game_id, value)
    select (select v from _t where k = 'p1'), id, 'ok' from games where external_key = 'TEST-2099-04-01-OB-LG-0'
    on conflict (participant_id, game_id) do update set value = excluded.value;
    raise exception '잘못된 투표값이 허용됨';
  exception when check_violation then null; end;
end $$;

-- ---------------------------------------------------------------------------
-- 6. 잠금: anon / authenticated 키로는 스키마에 들어오지도 못하고, RLS 도 전부 켜져 있다
-- ---------------------------------------------------------------------------
do $$ begin
  assert (
    select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'with_baseball' and c.relkind = 'r' and c.relrowsecurity
  ) = 6, 'RLS 가 꺼진 테이블이 있음';
  assert not has_schema_privilege('anon', 'with_baseball', 'USAGE'), 'anon 에 스키마 권한이 있음';
  assert not has_schema_privilege('authenticated', 'with_baseball', 'USAGE'), 'authenticated 에 스키마 권한이 있음';
  assert has_schema_privilege('service_role', 'with_baseball', 'USAGE'), 'service_role 에 스키마 권한이 없음';
end $$;

set local role anon;
do $$ declare t text;
begin
  foreach t in array array['teams','games','rooms','room_games','participants','votes'] loop
    begin
      execute format('select count(*) from with_baseball.%I', t);
      raise exception 'anon 이 % 를 읽음', t;
    exception when insufficient_privilege then null; end;
  end loop;
  begin
    insert into with_baseball.rooms (slug, title) values ('anonroom', 'x');
    raise exception 'anon 이 rooms 에 씀';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

set local role authenticated;
do $$ begin
  begin
    perform count(*) from with_baseball.participants;
    raise exception 'authenticated 가 participants 를 읽음';
  exception when insufficient_privilege then null; end;
  begin
    insert into with_baseball.participants (room_id, nickname) values (gen_random_uuid(), 'x');
    raise exception 'authenticated 가 participants 에 씀';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 앱 서버가 쓰는 service_role 은 RLS 를 우회해 다 보인다
set local role service_role;
do $$ begin
  assert (select count(*) from teams) = 10, 'service_role 이 teams 를 못 읽음';
  assert (select count(*) from rooms where slug = 'testroom01') = 1, 'service_role 이 rooms 를 못 읽음';
end $$;
reset role;

-- ---------------------------------------------------------------------------
-- 7. 지우기: 방을 지우면 후보·참가자·투표가, 경기를 지우면 그 경기 투표·후보가 같이 사라진다
-- ---------------------------------------------------------------------------
delete from games where external_key = 'TEST-2099-04-02-SS-HT-0';
do $$ begin
  assert (select count(*) from votes v join games g on g.id = v.game_id where g.external_key = 'TEST-2099-04-02-SS-HT-0') = 0, '경기 삭제 cascade 안 됨';
  assert (select count(*) from room_games where room_id = (select v from _t where k = 'room')) = 1, '경기 삭제 후 후보가 남음';
end $$;
delete from rooms where slug = 'testroom01';
do $$ begin
  assert (select count(*) from room_games where room_id = (select v from _t where k = 'room')) = 0, '방 삭제 후 후보가 남음';
  assert (select count(*) from participants where room_id = (select v from _t where k = 'room')) = 0, '방 삭제 후 참가자가 남음';
  assert (select count(*) from votes where participant_id in (select v from _t where k in ('p1','p2'))) = 0, '방 삭제 후 투표가 남음';
end $$;

select 'ALL PASSED' as result;

rollback;
