#!/bin/bash
# Usage: PGHOST=… PGUSER=… PGPASSWORD=… supabase/tests/run.sh   (needs a user that may create databases)
set -e
cd "$(dirname "$0")/.."
export PGDATABASE=drawspace_test

psql -q -d postgres -c "DROP DATABASE IF EXISTS drawspace_test" -c "DROP ROLE IF EXISTS anon, authenticated, service_role" -c "CREATE DATABASE drawspace_test"
for file in tests/supabase_stub.sql ${MIGRATIONS:-migrations/001*.sql migrations/002*.sql migrations/003*.sql migrations/004*.sql migrations/005*.sql}; do
  psql -q -v ON_ERROR_STOP=1 -f "$file" > /dev/null
done
psql -At -F ' ' -f tests/access_rules.sql
