# Supabase backend files

This directory contains the deployed Edge Function source and the latest database changes applied to the connected project.

- `functions/submit-exam/index.ts`: deployed `submit-exam` Edge Function (version 2).
- `migrations/`: migrations corresponding to the connected project's versions `20261209110209` onward.
- `schema.sql`: current-state schema snapshot for a **new** Supabase project. It assumes the Supabase Auth schema exists. Do not execute it against the already-configured production project; use migrations there.

## Existing migration history caveat

The connected project already had five migrations before this audit (initial schema, attempt security, profile/attempt linkage, username auth, and trigger-function permissions), but their source SQL files were not present in the GitHub repository. The snapshot is included so the current schema can be reconstructed, while the hosted project's migration history remains authoritative. Keep future changes in versioned migrations and commit them alongside the matching code.

## Security notes

The browser contains only the Supabase publishable key. Never add a service-role key to GitHub Pages. Exam grading runs through the authenticated Edge Function and an atomic database function; the grading RPC is executable only by `service_role`. RLS helper functions are in the non-exposed `private` schema.