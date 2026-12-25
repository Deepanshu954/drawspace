import { NextRequest, NextResponse } from 'next/server';
import { z } from 'zod';
import { createAdminClient } from '@/lib/supabase/admin';
import { createClient } from '@/lib/supabase/server';

const loginSchema = z.object({
  identifier: z.string().trim().min(1).max(200),
  password: z.string().min(1).max(200),
});

const refuse = (error: string, status: number) => NextResponse.json({ error }, { status });

/**
 * Signs in with an email address or a username. The username is looked up here on the server.
 * The browser must not get the email address, because it could then collect addresses by username.
 */
export async function POST(req: NextRequest) {
  const parsed = loginSchema.safeParse(await req.json().catch(() => null));
  if (!parsed.success) {
    return refuse('Please enter your username or email address and your password.', 400);
  }

  const { identifier, password } = parsed.data;
  const email = identifier.includes('@') ? identifier.toLowerCase() : await findEmail(identifier);

  const supabase = await createClient();
  const { data, error } = email
    ? await supabase.auth.signInWithPassword({ email, password })
    : { data: { user: null }, error: true };

  // The same answer in both cases, so nobody can find out which usernames exist.
  if (error || !data.user) {
    return refuse('The username, email address or password is wrong.', 401);
  }

  const { data: profile } = await supabase
    .from('profiles')
    .select('is_active, status')
    .eq('id', data.user.id)
    .single();

  if (!profile?.is_active || profile.status !== 'approved') {
    await supabase.auth.signOut();
    return profile?.status === 'pending'
      ? refuse('An administrator still has to approve your account.', 403)
      : refuse('Your account is deactivated. Please contact an administrator.', 403);
  }

  return NextResponse.json({ success: true });
}

async function findEmail(username: string): Promise<string | null> {
  const { data } = await createAdminClient()
    .from('profiles')
    .select('email')
    .eq('username', username.toLowerCase())
    .maybeSingle();
  return data?.email ?? null;
}
