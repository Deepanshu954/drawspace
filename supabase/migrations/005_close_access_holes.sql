-- 005_close_access_holes.sql
-- Run this in the Supabase SQL editor. It can be run again without harm.
--
-- Before this migration:
--   * anybody could sign up with "role": "admin" in the user data and become admin,
--   * every user could change the own role and approve the own account,
--   * accounts that wait for approval could already read messages, documents and email addresses,
--   * direct messages and private channels could be read by every user,
--   * an editor could make a shared board the own one.

-- 1. New accounts ---------------------------------------------------------------------------------
-- raw_user_meta_data is written by the person who signs up, so it must never decide about rights.
-- The admin page sets role and approval itself, with the server key.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  is_first BOOLEAN := NOT EXISTS (SELECT 1 FROM public.profiles);
  local_part TEXT := SPLIT_PART(COALESCE(NEW.email, 'user'), '@', 1);
BEGIN
  INSERT INTO public.profiles (id, name, username, email, role, status, is_active)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data->>'name', NEW.raw_user_meta_data->>'username', local_part),
    LOWER(COALESCE(NEW.raw_user_meta_data->>'username', local_part)),
    NEW.email,
    CASE WHEN is_first THEN 'admin' ELSE 'user' END,
    CASE WHEN is_first THEN 'approved' ELSE 'pending' END,
    is_first
  )
  ON CONFLICT (id) DO UPDATE SET email = EXCLUDED.email, updated_at = now();

  IF is_first THEN
    INSERT INTO public.channels (id, name, description, created_by) VALUES
      ('00000000-0000-0000-0000-000000000001', 'general', 'General team discussions and whiteboard ideas', NEW.id),
      ('00000000-0000-0000-0000-000000000002', 'whiteboards', 'Share live canvas links and brainstorm', NEW.id),
      ('00000000-0000-0000-0000-000000000003', 'code-snippets', 'Code snippets, algorithms, and technical specs', NEW.id)
    ON CONFLICT DO NOTHING;
  END IF;

  RETURN NEW;
END $$;

-- 2. Fields that only admins may change -----------------------------------------------------------
-- current_user is "authenticated" for requests from the browser and "service_role" for the server.
CREATE OR REPLACE FUNCTION public.protect_profile_fields()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = public
AS $$
BEGIN
  IF current_user IN ('anon', 'authenticated')
     AND NOT public.is_admin(auth.uid())
     AND (NEW.id, NEW.email, NEW.username, NEW.role, NEW.status, NEW.is_active)
         IS DISTINCT FROM (OLD.id, OLD.email, OLD.username, OLD.role, OLD.status, OLD.is_active) THEN
    RAISE EXCEPTION 'Only an admin can change this' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS protect_profile_fields ON public.profiles;
CREATE TRIGGER protect_profile_fields BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.protect_profile_fields();

CREATE OR REPLACE FUNCTION public.protect_board_owner()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = public
AS $$
BEGIN
  IF current_user IN ('anon', 'authenticated')
     AND NEW.owner_id IS DISTINCT FROM OLD.owner_id
     AND auth.uid() IS DISTINCT FROM OLD.owner_id
     AND NOT public.is_admin(auth.uid()) THEN
    RAISE EXCEPTION 'Only the owner can give a board away' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS protect_board_owner ON public.boards;
CREATE TRIGGER protect_board_owner BEFORE UPDATE ON public.boards
  FOR EACH ROW EXECUTE FUNCTION public.protect_board_owner();

-- 3. Helpers --------------------------------------------------------------------------------------
-- SECURITY DEFINER: a rule on one table must be able to look into another protected table.
CREATE OR REPLACE FUNCTION public.is_approved(person UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM public.profiles WHERE id = person AND is_active AND status = 'approved')
$$;

CREATE OR REPLACE FUNCTION public.can_access_channel(channel UUID, person UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.channels c
    WHERE c.id = channel
      AND (NOT c.is_private OR c.created_by = person OR public.is_admin(person)
           OR EXISTS (SELECT 1 FROM public.channel_members m WHERE m.channel_id = c.id AND m.user_id = person))
  )
$$;

CREATE OR REPLACE FUNCTION public.can_access_dm(conversation UUID, person UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.direct_message_conversations d
    WHERE d.id = conversation AND person IN (d.user1_id, d.user2_id)
  )
$$;

CREATE OR REPLACE FUNCTION public.can_access_message(message UUID, person UUID)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
DECLARE m public.messages;
BEGIN
  SELECT * INTO m FROM public.messages WHERE id = message;
  RETURN CASE
    WHEN m.id IS NULL THEN false
    WHEN m.channel_id IS NOT NULL THEN public.can_access_channel(m.channel_id, person)
    WHEN m.dm_id IS NOT NULL THEN public.can_access_dm(m.dm_id, person)
    WHEN m.parent_id IS NOT NULL THEN public.can_access_message(m.parent_id, person)
    ELSE false
  END;
END $$;

-- Where a message may be written: in a channel, in a direct chat, or as an answer.
CREATE OR REPLACE FUNCTION public.can_write_to(channel UUID, conversation UUID, parent UUID, person UUID)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT COALESCE(channel, conversation, parent) IS NOT NULL
     AND (channel IS NULL OR public.can_access_channel(channel, person))
     AND (conversation IS NULL OR public.can_access_dm(conversation, person))
     AND (parent IS NULL OR public.can_access_message(parent, person))
$$;

-- 4. Rules for chats and documents ----------------------------------------------------------------
-- The old rules have different names in 000 and in 002/003, so remove whatever is there.
DO $$
DECLARE rule RECORD;
BEGIN
  FOR rule IN
    SELECT tablename, policyname FROM pg_policies
    WHERE schemaname = 'public' AND tablename IN (
      'channels', 'channel_members', 'direct_message_conversations',
      'messages', 'message_attachments', 'message_reactions', 'documents')
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', rule.policyname, rule.tablename);
  END LOOP;
END $$;

CREATE POLICY "See own and open channels" ON public.channels FOR SELECT TO authenticated
  USING (NOT is_private OR created_by = auth.uid() OR public.can_access_channel(id, auth.uid()));
CREATE POLICY "Create channels" ON public.channels FOR INSERT TO authenticated
  WITH CHECK (created_by = auth.uid());

CREATE POLICY "See members of own channels" ON public.channel_members FOR SELECT TO authenticated
  USING (public.can_access_channel(channel_id, auth.uid()));
CREATE POLICY "Channel owners add members" ON public.channel_members FOR INSERT TO authenticated
  WITH CHECK (
    public.is_admin(auth.uid())
    OR EXISTS (SELECT 1 FROM public.channels c WHERE c.id = channel_id AND c.created_by = auth.uid())
  );

CREATE POLICY "See own direct chats" ON public.direct_message_conversations FOR SELECT TO authenticated
  USING (auth.uid() IN (user1_id, user2_id));
CREATE POLICY "Start direct chats" ON public.direct_message_conversations FOR INSERT TO authenticated
  WITH CHECK (auth.uid() IN (user1_id, user2_id));

CREATE POLICY "Read messages" ON public.messages FOR SELECT TO authenticated
  USING (sender_id = auth.uid() OR public.can_write_to(channel_id, dm_id, parent_id, auth.uid()));
CREATE POLICY "Write messages" ON public.messages FOR INSERT TO authenticated
  WITH CHECK (sender_id = auth.uid() AND public.can_write_to(channel_id, dm_id, parent_id, auth.uid()));
CREATE POLICY "Edit own messages" ON public.messages FOR UPDATE TO authenticated
  USING (sender_id = auth.uid())
  WITH CHECK (sender_id = auth.uid() AND public.can_write_to(channel_id, dm_id, parent_id, auth.uid()));
CREATE POLICY "Delete own messages" ON public.messages FOR DELETE TO authenticated
  USING (sender_id = auth.uid() OR public.is_admin(auth.uid()));

CREATE POLICY "See attachments" ON public.message_attachments FOR SELECT TO authenticated
  USING (public.can_access_message(message_id, auth.uid()));
CREATE POLICY "Add attachments to own messages" ON public.message_attachments FOR INSERT TO authenticated
  WITH CHECK (EXISTS (SELECT 1 FROM public.messages m WHERE m.id = message_id AND m.sender_id = auth.uid()));

CREATE POLICY "See reactions" ON public.message_reactions FOR SELECT TO authenticated
  USING (public.can_access_message(message_id, auth.uid()));
CREATE POLICY "Add own reactions" ON public.message_reactions FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid() AND public.can_access_message(message_id, auth.uid()));
CREATE POLICY "Remove own reactions" ON public.message_reactions FOR DELETE TO authenticated
  USING (user_id = auth.uid());

CREATE POLICY "Read own and public documents" ON public.documents FOR SELECT TO authenticated
  USING (is_public OR owner_id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY "Create own documents" ON public.documents FOR INSERT TO authenticated
  WITH CHECK (owner_id = auth.uid());
CREATE POLICY "Change own documents" ON public.documents FOR UPDATE TO authenticated
  USING (owner_id = auth.uid() OR public.is_admin(auth.uid()));
CREATE POLICY "Delete own documents" ON public.documents FOR DELETE TO authenticated
  USING (owner_id = auth.uid() OR public.is_admin(auth.uid()));

-- 5. Nothing without approval ---------------------------------------------------------------------
-- RESTRICTIVE rules apply in addition to all others, so a rule that is too open elsewhere does no harm.
DO $$
DECLARE table_name TEXT;
BEGIN
  FOR table_name IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND rowsecurity LOOP
    EXECUTE format('DROP POLICY IF EXISTS "Approved people only" ON public.%I', table_name);
    EXECUTE format(
      'CREATE POLICY "Approved people only" ON public.%I AS RESTRICTIVE FOR ALL TO authenticated USING (%s)',
      table_name,
      CASE WHEN table_name = 'profiles'
        THEN 'id = auth.uid() OR public.is_approved(auth.uid())'  -- the login page reads the own status
        ELSE 'public.is_approved(auth.uid())'
      END);
  END LOOP;
END $$;
