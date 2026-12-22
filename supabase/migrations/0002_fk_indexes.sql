-- 외래 키 인덱스
--
-- 경기를 지우거나(on delete cascade) 경기 기준으로 투표·후보를 찾을 때
-- votes / room_games 를 game_id 로 훑게 되는데, 두 테이블의 기본키는
-- (participant_id, game_id) / (room_id, game_id) 라 game_id 단독 조회에는 못 쓴다.
-- 몇 번을 다시 실행해도 안전합니다.

create index if not exists room_games_game_idx on with_baseball.room_games (game_id);
create index if not exists votes_game_idx      on with_baseball.votes (game_id);
