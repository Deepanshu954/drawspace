-- Tries what a dishonest user could try. Every line of the result must say "ok".
\set ON_ERROR_STOP on
\set QUIET on
SET client_min_messages = warning;

CREATE TEMP TABLE result (name TEXT, ok BOOLEAN);
GRANT ALL ON result TO authenticated;

CREATE FUNCTION pg_temp.act_as(person UUID) RETURNS void LANGUAGE sql
  AS $$ SELECT set_config('request.jwt.claim.sub', person::text, false) $$;

-- Runs a statement and returns how many rows it touched. A refusal counts as 0.
CREATE FUNCTION pg_temp.rows_touched(statement TEXT) RETURNS INT LANGUAGE plpgsql AS $$
DECLARE n INT;
BEGIN
  EXECUTE statement;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
EXCEPTION WHEN insufficient_privilege OR check_violation THEN
  RETURN 0;
END $$;

-- 1 is the first user and therefore admin. 2 and 3 get approved. 4 waits for approval. 5 asks to be admin.
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'admin@example.com', '{}'),
  ('00000000-0000-0000-0000-0000000000a2', 'asha@example.com', '{"username": "asha"}'),
  ('00000000-0000-0000-0000-0000000000a3', 'ravi@example.com', '{"username": "ravi"}'),
  ('00000000-0000-0000-0000-0000000000a4', 'waiting@example.com', '{"username": "waiting", "is_self_signup": "true"}'),
  ('00000000-0000-0000-0000-0000000000a5', 'attacker@example.com', '{"username": "attacker", "role": "admin"}');
UPDATE public.profiles SET status = 'approved', is_active = true WHERE email IN ('asha@example.com', 'ravi@example.com');

INSERT INTO result SELECT 'The first user is an approved admin',
  EXISTS (SELECT 1 FROM public.profiles WHERE email = 'admin@example.com' AND role = 'admin' AND is_active);
INSERT INTO result SELECT 'Nobody can sign up as admin',
  EXISTS (SELECT 1 FROM public.profiles WHERE email = 'attacker@example.com' AND role = 'user' AND NOT is_active);

INSERT INTO public.channels (id, name, is_private, created_by) VALUES
  ('00000000-0000-0000-0000-0000000000c1', 'open', false, '00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000c2', 'secret', true, '00000000-0000-0000-0000-0000000000a1');
INSERT INTO public.direct_message_conversations (id, user1_id, user2_id) VALUES
  ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000a3');
INSERT INTO public.messages (channel_id, dm_id, sender_id, content) VALUES
  ('00000000-0000-0000-0000-0000000000c1', NULL, '00000000-0000-0000-0000-0000000000a1', 'for everybody'),
  ('00000000-0000-0000-0000-0000000000c2', NULL, '00000000-0000-0000-0000-0000000000a1', 'for members'),
  (NULL, '00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000a1', 'only for Ravi');
INSERT INTO public.documents (title, owner_id) VALUES ('Private notes', '00000000-0000-0000-0000-0000000000a1');
INSERT INTO public.boards (id, name, owner_id) VALUES
  ('00000000-0000-0000-0000-0000000000b1', 'Plan', '00000000-0000-0000-0000-0000000000a1');
INSERT INTO public.board_members (board_id, user_id, permission) VALUES
  ('00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000000a2', 'editor');

SET ROLE authenticated;

SELECT pg_temp.act_as('00000000-0000-0000-0000-0000000000a4') \g /dev/null
INSERT INTO result SELECT 'Without approval: no messages', NOT EXISTS (SELECT 1 FROM public.messages);
INSERT INTO result SELECT 'Without approval: no other profiles', (SELECT count(*) FROM public.profiles) = 1;
INSERT INTO result SELECT 'Without approval: cannot approve oneself', pg_temp.rows_touched(
  $$UPDATE public.profiles SET status = 'approved', is_active = true WHERE id = auth.uid()$$) = 0;
INSERT INTO result SELECT 'Without approval: cannot create boards', pg_temp.rows_touched(
  $$INSERT INTO public.boards (name, owner_id) VALUES ('x', auth.uid())$$) = 0;

SELECT pg_temp.act_as('00000000-0000-0000-0000-0000000000a2') \g /dev/null
INSERT INTO result SELECT 'A user cannot become admin', pg_temp.rows_touched(
  $$UPDATE public.profiles SET role = 'admin' WHERE id = auth.uid()$$) = 0;
INSERT INTO result SELECT 'A user can change the own name', pg_temp.rows_touched(
  $$UPDATE public.profiles SET name = 'Asha R.' WHERE id = auth.uid()$$) = 1;
INSERT INTO result SELECT 'Private channels and other people''s chats stay hidden',
  (SELECT array_agg(content) FROM public.messages) = ARRAY['for everybody'];
INSERT INTO result SELECT 'Nobody can write into a private channel', pg_temp.rows_touched(
  $$INSERT INTO public.messages (channel_id, sender_id, content) VALUES ('00000000-0000-0000-0000-0000000000c2', auth.uid(), 'x')$$) = 0;
INSERT INTO result SELECT 'Private documents stay hidden', NOT EXISTS (SELECT 1 FROM public.documents);
INSERT INTO result SELECT 'An editor can save a board', pg_temp.rows_touched(
  $$UPDATE public.boards SET name = 'Plan 2' WHERE id = '00000000-0000-0000-0000-0000000000b1'$$) = 1;
INSERT INTO result SELECT 'An editor cannot take over a board', pg_temp.rows_touched(
  $$UPDATE public.boards SET owner_id = auth.uid() WHERE id = '00000000-0000-0000-0000-0000000000b1'$$) = 0;
INSERT INTO result SELECT 'A user can write in an open channel', pg_temp.rows_touched(
  $$INSERT INTO public.messages (channel_id, sender_id, content) VALUES ('00000000-0000-0000-0000-0000000000c1', auth.uid(), 'hello')$$) = 1;
INSERT INTO result SELECT 'A user can start a direct chat', pg_temp.rows_touched(
  $$INSERT INTO public.direct_message_conversations (user1_id, user2_id) VALUES (auth.uid(), '00000000-0000-0000-0000-0000000000a3')$$) = 1;

SELECT pg_temp.act_as('00000000-0000-0000-0000-0000000000a3') \g /dev/null
INSERT INTO result SELECT 'The receiver can read a direct message',
  EXISTS (SELECT 1 FROM public.messages WHERE content = 'only for Ravi');

SELECT pg_temp.act_as('00000000-0000-0000-0000-0000000000a1') \g /dev/null
INSERT INTO result SELECT 'An admin can approve people', pg_temp.rows_touched(
  $$UPDATE public.profiles SET status = 'approved', is_active = true WHERE email = 'waiting@example.com'$$) = 1;

RESET ROLE;
SELECT CASE WHEN ok THEN 'ok    ' ELSE 'FAILED' END AS state, name FROM result;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM result WHERE ok IS NOT TRUE) THEN RAISE EXCEPTION 'Some access rules do not hold'; END IF;
END $$;
