-- Welke broodreserveringen uit de webshop zijn opgehaald.
-- Alleen de Edge Function brood-reserveringen (service role) komt erbij: RLS aan, geen policies.
create table if not exists public.brood_afgehaald (
  regel_id bigint primary key,
  ordernummer text not null,
  kassa text not null default '',
  afgehaald_op timestamptz not null default now()
);
alter table public.brood_afgehaald enable row level security;
revoke all on public.brood_afgehaald from anon, authenticated;
