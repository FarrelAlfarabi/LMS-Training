#!/usr/bin/env bash
# Loads schema, sample data and fixes into a throwaway local database, then runs the security checks.
# Usage: PGHOST=/tmp/pg PGPORT=5433 PGUSER=postgres bash supabase/tests/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
DB=bigma_lms_check
psql -q -c "drop database if exists $DB" -c "create database $DB"
psql -q -c "do \$\$ begin create role anon nologin; exception when duplicate_object then null; end \$\$" \
        -c "do \$\$ begin create role authenticated nologin; exception when duplicate_object then null; end \$\$" \
        -c "do \$\$ begin create role service_role nologin bypassrls; exception when duplicate_object then null; end \$\$"
psql -q -v ON_ERROR_STOP=1 -d $DB -f supabase/tests/supabase_stub.sql
for f in supabase/migrations/*.sql supabase/seed.sql; do psql -q -v ON_ERROR_STOP=1 -d $DB -f "$f"; done
psql -d $DB -f supabase/tests/security_checks.sql
