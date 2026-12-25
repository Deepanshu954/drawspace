import { NextResponse } from 'next/server';
import { createClient } from '@/lib/supabase/server';

/** Returns the signed-in admin's id, or the response to send back if there is none. */
export async function requireAdmin(): Promise<
  { adminId: string; refusal: null } | { adminId: null; refusal: NextResponse }
> {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return { adminId: null, refusal: NextResponse.json({ error: 'Unauthorized' }, { status: 401 }) };
  }

  const { data: profile } = await supabase
    .from('profiles')
    .select('role, is_active')
    .eq('id', user.id)
    .single();

  // A deactivated admin keeps the role, so the role alone is not enough.
  if (profile?.role !== 'admin' || !profile.is_active) {
    return { adminId: null, refusal: NextResponse.json({ error: 'Forbidden' }, { status: 403 }) };
  }

  return { adminId: user.id, refusal: null };
}
