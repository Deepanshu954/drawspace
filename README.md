# DrawSpace

A private workspace for small teams: shared Excalidraw whiteboards that several people can edit at once, a chat and a library of code snippets. New members can only get in after an admin approves them.

**[Open the site](https://exclidraw-one.vercel.app)** · Next.js 16, TypeScript, Supabase (PostgreSQL, Auth, Realtime)

## What it does

- **Whiteboards** save themselves one second after the last change. You can see who else is on a board and what they draw.
- **Sharing** works with members (view or edit) or with a link. Links can expire or be switched off. The database only stores a hash of each link's token.
- **Chat** has open channels, private channels and direct messages, with answers, reactions and files.
- **Admin pages** approve new members, reset passwords and deactivate accounts.

## Who may see what

The browser talks to the database directly, so the database itself has to protect the data. PostgreSQL's row level security does this:

```mermaid
flowchart LR
    B["Browser"] -->|"user's token"| R{"Row level security"}
    R -->|"approved and allowed"| D[("PostgreSQL")]
    R -->|"everything else"| X["No rows"]
    S["Server routes"] -->|"server key"| D
```

- Accounts that wait for approval see nothing except their own profile.
- Only admins can change a role or approve an account. The sign-up data has no influence on it.
- Direct messages are visible to the two people in the chat, private channels to their members and admins.

The rules are in [`supabase/migrations/005_close_access_holes.sql`](supabase/migrations/005_close_access_holes.sql). [17 tests](supabase/tests/access_rules.sql) try to break them on every pull request.

## Run it

You need Node.js 20 or newer and a free [Supabase](https://supabase.com) project.

1. In the Supabase SQL editor, run the files `001` to `005` from [`supabase/migrations`](supabase/migrations) in this order.
2. Turn off public sign-ups in Supabase under *Authentication*. DrawSpace has its own registration, which works through the server.
3. Start the app:

   ```bash
   git clone https://github.com/Deepanshu954/drawspace.git
   cd drawspace
   npm ci
   cp .env.example .env.local    # enter the address and keys of your project
   npm run dev
   ```

4. Open <http://localhost:3000> and register. **The first account becomes the admin**, so do this before you share the address.

## Tests

```bash
PGHOST=localhost PGUSER=postgres PGPASSWORD=… supabase/tests/run.sh
```

The script creates the database `drawspace_test`, runs all migrations and then tries to read and change other people's data. It needs PostgreSQL 15 or newer, but no Supabase project.

## Limits

- If two people change the same shape at the same moment, the later change wins.
- Live drawing uses open Supabase channels. Somebody with the site's public key and the exact ID of a board could follow what is being drawn.
