-- QA 1/4: schema das Fases 3 a 9 (concatenado de supabase/migrations). Projeto de QA VAZIO e isolado.

-- ===== 20260810190000_phase_3_onboarding.sql =====
create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  display_name text not null check (char_length(display_name) between 2 and 80),
  professional_moment text not null check (
    professional_moment in (
      'estudando',
      'inicio-carreira',
      'transicao',
      'consolidacao',
      'lideranca'
    )
  ),
  main_objective text not null check (char_length(main_objective) between 8 and 180),
  product_consent boolean not null default false check (product_consent),
  product_consent_at timestamptz not null,
  consent_version text not null,
  communications_consent boolean not null default false,
  daily_log_reminder_enabled boolean not null default false,
  daily_log_reminder_time time,
  onboarding_completed_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (daily_log_reminder_enabled or daily_log_reminder_time is null)
);

create table if not exists public.daily_logs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  entry_key text not null,
  content text not null check (char_length(content) between 40 and 2000),
  source text not null default 'text' check (source in ('text', 'voice')),
  status text not null default 'raw' check (status in ('raw', 'structured', 'archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, entry_key)
);

alter table public.profiles enable row level security;
alter table public.daily_logs enable row level security;

create policy "profiles_select_own"
on public.profiles for select
to authenticated
using ((select auth.uid()) = id);

create policy "profiles_insert_own"
on public.profiles for insert
to authenticated
with check ((select auth.uid()) = id);

create policy "profiles_update_own"
on public.profiles for update
to authenticated
using ((select auth.uid()) = id)
with check ((select auth.uid()) = id);

create policy "daily_logs_select_own"
on public.daily_logs for select
to authenticated
using ((select auth.uid()) = user_id);

create policy "daily_logs_insert_own"
on public.daily_logs for insert
to authenticated
with check ((select auth.uid()) = user_id);

create policy "daily_logs_update_own"
on public.daily_logs for update
to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);

create policy "daily_logs_delete_own"
on public.daily_logs for delete
to authenticated
using ((select auth.uid()) = user_id);

grant select, insert, update on public.profiles to authenticated;
grant select, insert, update, delete on public.daily_logs to authenticated;

create or replace function public.complete_onboarding(
  p_display_name text,
  p_professional_moment text,
  p_main_objective text,
  p_product_consent boolean,
  p_communications_consent boolean,
  p_reminder_enabled boolean,
  p_reminder_time time,
  p_daily_log_content text
)
returns uuid
language plpgsql
security invoker
set search_path = public
as $$
declare
  current_user_id uuid := auth.uid();
  first_log_id uuid;
begin
  if current_user_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  if not p_product_consent then
    raise exception 'product consent required' using errcode = '22023';
  end if;

  if char_length(trim(p_display_name)) not between 2 and 80
    or p_professional_moment not in ('estudando', 'inicio-carreira', 'transicao', 'consolidacao', 'lideranca')
    or char_length(trim(p_main_objective)) not between 8 and 180
    or char_length(trim(p_daily_log_content)) not between 40 and 2000 then
    raise exception 'invalid onboarding data' using errcode = '22023';
  end if;

  insert into public.profiles (
    id,
    display_name,
    professional_moment,
    main_objective,
    product_consent,
    product_consent_at,
    consent_version,
    communications_consent,
    daily_log_reminder_enabled,
    daily_log_reminder_time,
    onboarding_completed_at,
    updated_at
  )
  values (
    current_user_id,
    trim(p_display_name),
    p_professional_moment,
    trim(p_main_objective),
    true,
    now(),
    '2026-08-10',
    p_communications_consent,
    p_reminder_enabled,
    case when p_reminder_enabled then p_reminder_time else null end,
    now(),
    now()
  )
  on conflict (id) do update set
    display_name = excluded.display_name,
    professional_moment = excluded.professional_moment,
    main_objective = excluded.main_objective,
    product_consent = excluded.product_consent,
    product_consent_at = excluded.product_consent_at,
    consent_version = excluded.consent_version,
    communications_consent = excluded.communications_consent,
    daily_log_reminder_enabled = excluded.daily_log_reminder_enabled,
    daily_log_reminder_time = excluded.daily_log_reminder_time,
    onboarding_completed_at = excluded.onboarding_completed_at,
    updated_at = excluded.updated_at;

  insert into public.daily_logs (user_id, entry_key, content)
  values (current_user_id, 'onboarding-first', trim(p_daily_log_content))
  on conflict (user_id, entry_key) do update set
    content = excluded.content,
    updated_at = now()
  returning id into first_log_id;

  return first_log_id;
end;
$$;

revoke all on function public.complete_onboarding(text, text, text, boolean, boolean, boolean, time, text) from public;
grant execute on function public.complete_onboarding(text, text, text, boolean, boolean, boolean, time, text) to authenticated;

-- ===== 20260810230000_phase_4_diary_evidences.sql =====
alter table public.daily_logs
  add column occurred_on date,
  add column context text check (context is null or char_length(context) between 2 and 160);

update public.daily_logs
set occurred_on = (created_at at time zone 'America/Sao_Paulo')::date
where occurred_on is null;

alter table public.daily_logs
  alter column occurred_on set default current_date,
  alter column occurred_on set not null;

create index daily_logs_user_occurred_on_idx
on public.daily_logs (user_id, occurred_on desc, created_at desc);

create table public.evidence_suggestions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  daily_log_id uuid not null references public.daily_logs (id) on delete cascade,
  origin text not null check (origin in ('ai', 'manual')),
  status text not null check (
    status in ('generating', 'for_review', 'confirmed', 'rejected', 'failed', 'no_suggestion')
  ),
  title text check (title is null or char_length(title) between 4 and 100),
  context text check (context is null or char_length(context) <= 600),
  challenge text check (challenge is null or char_length(challenge) <= 600),
  action text check (action is null or char_length(action) <= 800),
  result text check (result is null or char_length(result) <= 600),
  competencies text[] not null default '{}',
  learning text check (learning is null or char_length(learning) <= 600),
  unsupported_fields text[] not null default '{}',
  error_code text,
  generated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (cardinality(competencies) <= 8),
  check (
    unsupported_fields <@ array['context', 'challenge', 'action', 'result', 'competencies', 'learning']::text[]
  )
);

create unique index evidence_suggestions_one_generating_idx
on public.evidence_suggestions (daily_log_id)
where status = 'generating';

create index evidence_suggestions_user_log_idx
on public.evidence_suggestions (user_id, daily_log_id, created_at desc);

create table public.evidences (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  source_log_id uuid not null references public.daily_logs (id) on delete restrict,
  suggestion_id uuid unique references public.evidence_suggestions (id) on delete set null,
  title text not null check (char_length(title) between 4 and 100),
  context text not null check (char_length(context) between 4 and 600),
  challenge text check (challenge is null or char_length(challenge) <= 600),
  action text not null check (char_length(action) between 4 and 800),
  result text check (result is null or char_length(result) <= 600),
  competencies text[] not null default '{}',
  learning text check (learning is null or char_length(learning) <= 600),
  status text not null default 'confirmed' check (status in ('confirmed', 'archived')),
  confirmed_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (cardinality(competencies) between 1 and 8)
);

create index evidences_user_created_at_idx
on public.evidences (user_id, created_at desc);

alter table public.evidence_suggestions enable row level security;
alter table public.evidences enable row level security;

create policy "evidence_suggestions_select_own"
on public.evidence_suggestions for select
to authenticated
using ((select auth.uid()) = user_id);

create policy "evidence_suggestions_insert_own"
on public.evidence_suggestions for insert
to authenticated
with check (
  (select auth.uid()) = user_id
  and status in ('generating', 'for_review', 'failed', 'no_suggestion')
);

create policy "evidence_suggestions_update_own_unconfirmed"
on public.evidence_suggestions for update
to authenticated
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id and status <> 'confirmed');

create policy "evidences_select_own"
on public.evidences for select
to authenticated
using ((select auth.uid()) = user_id);

grant select, insert, update on public.evidence_suggestions to authenticated;
grant select on public.evidences to authenticated;

create or replace function public.confirm_evidence_suggestion(p_suggestion_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  suggestion public.evidence_suggestions%rowtype;
  evidence_id uuid;
begin
  if current_user_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  select * into suggestion
  from public.evidence_suggestions
  where id = p_suggestion_id
    and user_id = current_user_id
    and status = 'for_review'
  for update;

  if not found then
    raise exception 'suggestion unavailable' using errcode = 'P0002';
  end if;

  if char_length(coalesce(trim(suggestion.title), '')) not between 4 and 100
    or char_length(coalesce(trim(suggestion.context), '')) not between 4 and 600
    or char_length(coalesce(trim(suggestion.action), '')) not between 4 and 800
    or cardinality(suggestion.competencies) not between 1 and 8 then
    raise exception 'suggestion requires review' using errcode = '22023';
  end if;

  insert into public.evidences (
    user_id,
    source_log_id,
    suggestion_id,
    title,
    context,
    challenge,
    action,
    result,
    competencies,
    learning
  )
  values (
    current_user_id,
    suggestion.daily_log_id,
    suggestion.id,
    trim(suggestion.title),
    trim(suggestion.context),
    nullif(trim(suggestion.challenge), ''),
    trim(suggestion.action),
    nullif(trim(suggestion.result), ''),
    suggestion.competencies,
    nullif(trim(suggestion.learning), '')
  )
  returning id into evidence_id;

  update public.evidence_suggestions
  set status = 'confirmed', updated_at = now()
  where id = suggestion.id;

  update public.daily_logs
  set status = 'structured', updated_at = now()
  where id = suggestion.daily_log_id and user_id = current_user_id;

  return evidence_id;
end;
$$;

revoke all on function public.confirm_evidence_suggestion(uuid) from public;
grant execute on function public.confirm_evidence_suggestion(uuid) to authenticated;

-- ===== 20260811120000_phase_5_evidence_library.sql =====
alter table public.evidences
  alter column source_log_id drop not null;

create policy "evidences_insert_own"
on public.evidences for insert
to authenticated
with check (
  (select auth.uid()) = user_id
  and status = 'confirmed'
  and source_log_id is null
  and suggestion_id is null
);

create policy "evidences_update_own"
on public.evidences for update
to authenticated
using ((select auth.uid()) = user_id)
with check (
  (select auth.uid()) = user_id
  and (
    source_log_id is null
    or exists (
      select 1
      from public.daily_logs
      where daily_logs.id = evidences.source_log_id
        and daily_logs.user_id = (select auth.uid())
    )
  )
  and (
    suggestion_id is null
    or exists (
      select 1
      from public.evidence_suggestions
      where evidence_suggestions.id = evidences.suggestion_id
        and evidence_suggestions.user_id = (select auth.uid())
    )
  )
);

grant insert, update on public.evidences to authenticated;

create table public.evidence_sources (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  evidence_id uuid not null references public.evidences (id) on delete cascade,
  source_type text not null default 'link' check (source_type = 'link'),
  title text check (title is null or char_length(title) between 2 and 100),
  url text not null check (
    char_length(url) between 8 and 2048
    and url ~* '^https?://'
  ),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (evidence_id, url)
);

create index evidence_sources_user_evidence_idx
on public.evidence_sources (user_id, evidence_id, created_at desc);

alter table public.evidence_sources enable row level security;

create policy "evidence_sources_select_own"
on public.evidence_sources for select
to authenticated
using ((select auth.uid()) = user_id);

create policy "evidence_sources_insert_own"
on public.evidence_sources for insert
to authenticated
with check (
  (select auth.uid()) = user_id
  and exists (
    select 1
    from public.evidences
    where evidences.id = evidence_sources.evidence_id
      and evidences.user_id = (select auth.uid())
      and evidences.status = 'confirmed'
  )
);

create policy "evidence_sources_update_own"
on public.evidence_sources for update
to authenticated
using ((select auth.uid()) = user_id)
with check (
  (select auth.uid()) = user_id
  and exists (
    select 1
    from public.evidences
    where evidences.id = evidence_sources.evidence_id
      and evidences.user_id = (select auth.uid())
      and evidences.status = 'confirmed'
  )
);

create policy "evidence_sources_delete_own"
on public.evidence_sources for delete
to authenticated
using ((select auth.uid()) = user_id);

grant select, insert, update, delete on public.evidence_sources to authenticated;

-- ===== 20260811180000_phase_6_narrative_score.sql =====
alter table public.profiles
  drop constraint if exists profiles_main_objective_check;

alter table public.profiles
  add constraint profiles_main_objective_check
  check (char_length(main_objective) between 8 and 240);

create table public.narrative_diagnostics (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  version integer not null check (version > 0),
  status text not null default 'draft' check (status in ('draft', 'completed')),
  current_step smallint not null default 1 check (current_step between 1 and 3),
  professional_objective text check (
    professional_objective is null or char_length(professional_objective) between 8 and 240
  ),
  answers jsonb not null default '{}'::jsonb check (jsonb_typeof(answers) = 'object'),
  declared_consistency numeric(5,2) check (declared_consistency between 0 and 100),
  declared_coherence numeric(5,2) check (declared_coherence between 0 and 100),
  initial_score numeric(5,2) check (initial_score between 0 and 100),
  started_at timestamptz not null default now(),
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, version),
  check (
    status = 'draft'
    or (
      professional_objective is not null
      and declared_consistency is not null
      and declared_coherence is not null
      and initial_score is not null
      and completed_at is not null
    )
  )
);

create unique index narrative_diagnostics_one_draft_idx
on public.narrative_diagnostics (user_id)
where status = 'draft';

create index narrative_diagnostics_user_completed_idx
on public.narrative_diagnostics (user_id, completed_at desc);

create table public.narrative_score_snapshots (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  diagnostic_id uuid not null references public.narrative_diagnostics (id) on delete restrict,
  consistency_score numeric(5,2) not null check (consistency_score between 0 and 100),
  consistency_origin text not null check (consistency_origin in ('declared', 'observed')),
  coherence_score numeric(5,2) not null check (coherence_score between 0 and 100),
  coherence_origin text not null check (coherence_origin in ('declared', 'ai_assisted')),
  total_score numeric(5,2) not null check (total_score between 0 and 100),
  total_state text not null check (total_state in ('declared', 'partially_observed', 'observed')),
  period_start date,
  period_end date,
  method_version text not null,
  rubric_version text,
  explanation jsonb not null default '{}'::jsonb check (jsonb_typeof(explanation) = 'object'),
  evidence_ids uuid[] not null default '{}',
  reason text not null check (reason in ('diagnostic_completed', 'consistency_observed', 'coherence_updated', 'method_changed')),
  created_at timestamptz not null default now(),
  check (period_start is null or period_end is null or period_start <= period_end)
);

create index narrative_score_snapshots_user_created_idx
on public.narrative_score_snapshots (user_id, created_at desc);

alter table public.narrative_diagnostics enable row level security;
alter table public.narrative_score_snapshots enable row level security;

create policy "narrative_diagnostics_select_own"
on public.narrative_diagnostics for select
to authenticated
using ((select auth.uid()) = user_id);

create policy "narrative_diagnostics_insert_own_draft"
on public.narrative_diagnostics for insert
to authenticated
with check ((select auth.uid()) = user_id and status = 'draft');

create policy "narrative_diagnostics_update_own_draft"
on public.narrative_diagnostics for update
to authenticated
using ((select auth.uid()) = user_id and status = 'draft')
with check ((select auth.uid()) = user_id and status = 'draft');

create policy "narrative_score_snapshots_select_own"
on public.narrative_score_snapshots for select
to authenticated
using ((select auth.uid()) = user_id);

grant select, insert, update on public.narrative_diagnostics to authenticated;
grant select on public.narrative_score_snapshots to authenticated;

create or replace function public.complete_narrative_diagnostic(
  p_diagnostic_id uuid,
  p_professional_objective text,
  p_answers jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  answer_value integer;
  coherence_total integer := 0;
  consistency_total integer := 0;
  coherence_score numeric(5,2);
  consistency_score numeric(5,2);
  total_score numeric(5,2);
  answer_count integer;
  i integer;
begin
  if current_user_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  if char_length(trim(p_professional_objective)) not between 8 and 240
    or jsonb_typeof(p_answers) <> 'object' then
    raise exception 'invalid diagnostic data' using errcode = '22023';
  end if;

  select count(*) into answer_count from jsonb_object_keys(p_answers);
  if answer_count <> 10 then
    raise exception 'ten answers required' using errcode = '22023';
  end if;

  for i in 1..10 loop
    if not (p_answers ? ('q' || i)) or (p_answers ->> ('q' || i)) !~ '^(0|25|50|75|100)$' then
      raise exception 'invalid diagnostic answer' using errcode = '22023';
    end if;
    answer_value := (p_answers ->> ('q' || i))::integer;
    if i <= 6 then coherence_total := coherence_total + answer_value;
    elsif i <= 8 then consistency_total := consistency_total + answer_value;
    end if;
  end loop;

  perform 1 from public.narrative_diagnostics
  where id = p_diagnostic_id and user_id = current_user_id and status = 'draft'
  for update;
  if not found then
    raise exception 'diagnostic unavailable' using errcode = 'P0002';
  end if;

  coherence_score := round(coherence_total::numeric / 6);
  consistency_score := round(consistency_total::numeric / 2);
  total_score := round(coherence_score * 0.60 + consistency_score * 0.40);

  update public.narrative_diagnostics set
    status = 'completed',
    current_step = 3,
    professional_objective = trim(p_professional_objective),
    answers = p_answers,
    declared_consistency = consistency_score,
    declared_coherence = coherence_score,
    initial_score = total_score,
    completed_at = now(),
    updated_at = now()
  where id = p_diagnostic_id;

  update public.profiles set
    main_objective = trim(p_professional_objective),
    updated_at = now()
  where id = current_user_id;

  insert into public.narrative_score_snapshots (
    user_id, diagnostic_id, consistency_score, consistency_origin,
    coherence_score, coherence_origin, total_score, total_state,
    method_version, reason
  ) values (
    current_user_id, p_diagnostic_id, consistency_score, 'declared',
    coherence_score, 'declared', total_score, 'declared',
    'narrative-score-v1', 'diagnostic_completed'
  );

  return p_diagnostic_id;
end;
$$;

revoke all on function public.complete_narrative_diagnostic(uuid, text, jsonb) from public;
grant execute on function public.complete_narrative_diagnostic(uuid, text, jsonb) to authenticated;

create or replace function public.record_narrative_score_snapshot(
  p_diagnostic_id uuid,
  p_consistency_score numeric,
  p_consistency_origin text,
  p_coherence_score numeric,
  p_coherence_origin text,
  p_period_start date,
  p_period_end date,
  p_rubric_version text,
  p_explanation jsonb,
  p_evidence_ids uuid[],
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  new_snapshot_id uuid;
  computed_total numeric(5,2);
  computed_state text;
  invalid_evidence_count integer;
begin
  if current_user_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.narrative_diagnostics
    where id = p_diagnostic_id and user_id = current_user_id and status = 'completed'
  ) then
    raise exception 'diagnostic unavailable' using errcode = 'P0002';
  end if;
  if p_consistency_score not between 0 and 100
    or p_coherence_score not between 0 and 100
    or p_consistency_origin not in ('declared', 'observed')
    or p_coherence_origin not in ('declared', 'ai_assisted')
    or p_reason not in ('consistency_observed', 'coherence_updated', 'method_changed')
    or jsonb_typeof(coalesce(p_explanation, '{}'::jsonb)) <> 'object' then
    raise exception 'invalid score snapshot' using errcode = '22023';
  end if;

  select count(*) into invalid_evidence_count
  from unnest(coalesce(p_evidence_ids, '{}'::uuid[])) evidence_id
  where not exists (
    select 1 from public.evidences
    where id = evidence_id and user_id = current_user_id and status = 'confirmed'
  );
  if invalid_evidence_count > 0 then
    raise exception 'invalid evidence set' using errcode = '22023';
  end if;

  computed_total := round(p_coherence_score * 0.60 + p_consistency_score * 0.40);
  computed_state := case
    when p_consistency_origin = 'observed' and p_coherence_origin = 'ai_assisted' then 'observed'
    when p_consistency_origin = 'observed' or p_coherence_origin = 'ai_assisted' then 'partially_observed'
    else 'declared'
  end;

  insert into public.narrative_score_snapshots (
    user_id, diagnostic_id, consistency_score, consistency_origin,
    coherence_score, coherence_origin, total_score, total_state,
    period_start, period_end, method_version, rubric_version,
    explanation, evidence_ids, reason
  ) values (
    current_user_id, p_diagnostic_id, round(p_consistency_score), p_consistency_origin,
    round(p_coherence_score), p_coherence_origin, computed_total, computed_state,
    p_period_start, p_period_end, 'narrative-score-v1', p_rubric_version,
    coalesce(p_explanation, '{}'::jsonb), coalesce(p_evidence_ids, '{}'::uuid[]), p_reason
  ) returning id into new_snapshot_id;

  return new_snapshot_id;
end;
$$;

revoke all on function public.record_narrative_score_snapshot(uuid, numeric, text, numeric, text, date, date, text, jsonb, uuid[], text) from public;
grant execute on function public.record_narrative_score_snapshot(uuid, numeric, text, numeric, text, date, date, text, jsonb, uuid[], text) to authenticated;

-- ===== 20260812150000_phase_7_persona_live.sql =====
create table public.live_sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  target_role text not null check (char_length(target_role) between 4 and 120),
  company text not null check (char_length(company) between 2 and 120),
  opportunity_description text check (opportunity_description is null or char_length(opportunity_description) <= 2000),
  status text not null default 'preparing' check (status in ('preparing', 'active', 'paused', 'closed')),
  started_at timestamptz,
  paused_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index live_sessions_user_updated_idx on public.live_sessions (user_id, updated_at desc);

create table public.live_session_evidences (
  session_id uuid not null references public.live_sessions (id) on delete cascade,
  evidence_id uuid not null references public.evidences (id) on delete restrict,
  user_id uuid not null references auth.users (id) on delete cascade,
  recommendation_score integer not null default 0 check (recommendation_score >= 0),
  recommendation_reasons text[] not null default '{}',
  authorized_at timestamptz not null default now(),
  removed_at timestamptz,
  primary key (session_id, evidence_id)
);

create index live_session_evidences_user_idx on public.live_session_evidences (user_id, session_id);

create table public.live_questions (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.live_sessions (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  question_text text not null check (char_length(question_text) between 8 and 500),
  intent text check (intent is null or intent in ('objective', 'behavioral', 'complex')),
  status text not null default 'processing' check (status in ('processing', 'answered', 'gap', 'failed')),
  primary_evidence_id uuid references public.evidences (id) on delete restrict,
  error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index live_questions_session_created_idx on public.live_questions (session_id, created_at);

create table public.live_draft_versions (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.live_questions (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  version integer not null check (version > 0),
  mode text not null check (mode in ('initial', 'shorter', 'deeper', 'alternative')),
  target_duration_seconds integer not null check (target_duration_seconds between 10 and 60),
  draft_text text,
  arguments jsonb not null default '[]'::jsonb check (jsonb_typeof(arguments) = 'array'),
  evidence_ids uuid[] not null default '{}',
  gap jsonb check (gap is null or jsonb_typeof(gap) = 'object'),
  model text not null,
  prompt_version text not null,
  created_at timestamptz not null default now(),
  unique (question_id, version),
  check ((draft_text is not null and gap is null) or (draft_text is null and gap is not null))
);

create index live_draft_versions_question_idx on public.live_draft_versions (question_id, version);

alter table public.live_sessions enable row level security;
alter table public.live_session_evidences enable row level security;
alter table public.live_questions enable row level security;
alter table public.live_draft_versions enable row level security;

create policy "live_sessions_select_own" on public.live_sessions for select to authenticated
using ((select auth.uid()) = user_id);
create policy "live_sessions_insert_own" on public.live_sessions for insert to authenticated
with check ((select auth.uid()) = user_id and status = 'preparing');

create policy "live_session_evidences_select_own" on public.live_session_evidences for select to authenticated
using ((select auth.uid()) = user_id);
create policy "live_questions_select_own" on public.live_questions for select to authenticated
using ((select auth.uid()) = user_id);
create policy "live_draft_versions_select_own" on public.live_draft_versions for select to authenticated
using ((select auth.uid()) = user_id);

grant select, insert on public.live_sessions to authenticated;
grant select on public.live_session_evidences, public.live_questions, public.live_draft_versions to authenticated;

create or replace function public.set_live_evidences(
  p_session_id uuid,
  p_evidences jsonb
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  session_status text;
  evidence_count integer;
  invalid_count integer;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  if jsonb_typeof(p_evidences) <> 'array' then raise exception 'invalid evidence set' using errcode = '22023'; end if;

  select status into session_status from public.live_sessions
  where id = p_session_id and user_id = current_user_id for update;
  if session_status is null then raise exception 'session unavailable' using errcode = 'P0002'; end if;
  if session_status not in ('preparing', 'paused') then raise exception 'session not editable' using errcode = '55000'; end if;

  select count(*), count(*) filter (where e.id is null)
  into evidence_count, invalid_count
  from jsonb_to_recordset(p_evidences) as item(id uuid, score integer, reasons text[])
  left join public.evidences e on e.id = item.id and e.user_id = current_user_id and e.status = 'confirmed';
  if evidence_count not between 1 and 8 or invalid_count > 0 then
    raise exception 'invalid evidence set' using errcode = '22023';
  end if;

  update public.live_session_evidences set removed_at = now()
  where session_id = p_session_id and user_id = current_user_id and removed_at is null;

  insert into public.live_session_evidences (
    session_id, evidence_id, user_id, recommendation_score, recommendation_reasons, authorized_at, removed_at
  )
  select p_session_id, item.id, current_user_id, greatest(coalesce(item.score, 0), 0), coalesce(item.reasons, '{}'), now(), null
  from jsonb_to_recordset(p_evidences) as item(id uuid, score integer, reasons text[])
  on conflict (session_id, evidence_id) do update set
    recommendation_score = excluded.recommendation_score,
    recommendation_reasons = excluded.recommendation_reasons,
    authorized_at = now(),
    removed_at = null;

  update public.live_sessions set updated_at = now() where id = p_session_id;
end;
$$;

create or replace function public.change_live_session_status(p_session_id uuid, p_next_status text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  current_status text;
  evidence_count integer;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  select status into current_status from public.live_sessions
  where id = p_session_id and user_id = current_user_id for update;
  if current_status is null then raise exception 'session unavailable' using errcode = 'P0002'; end if;
  if p_next_status = 'active' then
    if current_status not in ('preparing', 'paused') then raise exception 'invalid transition' using errcode = '55000'; end if;
    select count(*) into evidence_count from public.live_session_evidences
    where session_id = p_session_id and user_id = current_user_id and removed_at is null;
    if evidence_count not between 1 and 8 then raise exception 'one to eight evidences required' using errcode = '22023'; end if;
  elsif p_next_status = 'paused' then
    if current_status <> 'active' then raise exception 'invalid transition' using errcode = '55000'; end if;
  elsif p_next_status = 'closed' then
    if current_status not in ('active', 'paused') then raise exception 'invalid transition' using errcode = '55000'; end if;
  elsif p_next_status not in ('active', 'paused', 'closed') then
    raise exception 'invalid transition' using errcode = '22023';
  end if;

  update public.live_sessions set
    status = p_next_status,
    started_at = case when p_next_status = 'active' then coalesce(started_at, now()) else started_at end,
    paused_at = case when p_next_status = 'paused' then now() when p_next_status = 'active' then null else paused_at end,
    closed_at = case when p_next_status = 'closed' then now() else closed_at end,
    updated_at = now()
  where id = p_session_id;
end;
$$;

create or replace function public.create_live_question(p_session_id uuid, p_question_text text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare current_user_id uuid := auth.uid(); new_id uuid;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  if char_length(trim(p_question_text)) not between 8 and 500 then raise exception 'invalid question' using errcode = '22023'; end if;
  if not exists (select 1 from public.live_sessions where id = p_session_id and user_id = current_user_id and status = 'active') then
    raise exception 'session not active' using errcode = '55000';
  end if;
  insert into public.live_questions (session_id, user_id, question_text)
  values (p_session_id, current_user_id, trim(p_question_text)) returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.finish_live_question(
  p_question_id uuid,
  p_intent text,
  p_status text,
  p_primary_evidence_id uuid,
  p_mode text,
  p_target_duration_seconds integer,
  p_draft_text text,
  p_arguments jsonb,
  p_evidence_ids uuid[],
  p_gap jsonb,
  p_model text,
  p_prompt_version text
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare current_user_id uuid := auth.uid(); new_id uuid; next_version integer; session_id_value uuid; invalid_count integer;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  select session_id into session_id_value from public.live_questions
  where id = p_question_id and user_id = current_user_id and status in ('processing', 'answered', 'gap', 'failed') for update;
  if session_id_value is null then raise exception 'question unavailable' using errcode = 'P0002'; end if;
  if not exists (select 1 from public.live_sessions where id = session_id_value and user_id = current_user_id and status = 'active') then
    raise exception 'session not active' using errcode = '55000';
  end if;
  if p_intent not in ('objective', 'behavioral', 'complex') or p_status not in ('answered', 'gap')
    or p_mode not in ('initial', 'shorter', 'deeper', 'alternative')
    or p_target_duration_seconds not between 10 and 60 or jsonb_typeof(p_arguments) <> 'array'
    or ((p_draft_text is null) = (p_gap is null)) then raise exception 'invalid response' using errcode = '22023'; end if;
  select count(*) into invalid_count from unnest(coalesce(p_evidence_ids, '{}')) evidence_id
  where not exists (select 1 from public.live_session_evidences where session_id = session_id_value and user_id = current_user_id and live_session_evidences.evidence_id = evidence_id and removed_at is null);
  if invalid_count > 0 or (p_primary_evidence_id is not null and not (p_primary_evidence_id = any(coalesce(p_evidence_ids, '{}')))) then
    raise exception 'unauthorized evidence' using errcode = '22023';
  end if;
  select coalesce(max(version), 0) + 1 into next_version from public.live_draft_versions where question_id = p_question_id;
  insert into public.live_draft_versions (question_id, user_id, version, mode, target_duration_seconds, draft_text, arguments, evidence_ids, gap, model, prompt_version)
  values (p_question_id, current_user_id, next_version, p_mode, p_target_duration_seconds, p_draft_text, p_arguments, coalesce(p_evidence_ids, '{}'), p_gap, p_model, p_prompt_version)
  returning id into new_id;
  update public.live_questions set intent = p_intent, status = p_status, primary_evidence_id = p_primary_evidence_id, error_code = null, updated_at = now() where id = p_question_id;
  update public.live_sessions set updated_at = now() where id = session_id_value;
  return new_id;
end;
$$;

create or replace function public.fail_live_question(p_question_id uuid, p_error_code text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  update public.live_questions set status = 'failed', error_code = left(p_error_code, 80), updated_at = now()
  where id = p_question_id and user_id = auth.uid() and status = 'processing';
  if not found then raise exception 'question unavailable' using errcode = 'P0002'; end if;
end;
$$;

create or replace function public.duplicate_live_session(p_session_id uuid)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare current_user_id uuid := auth.uid(); new_id uuid;
begin
  insert into public.live_sessions (user_id, target_role, company, opportunity_description)
  select current_user_id, target_role, company, opportunity_description from public.live_sessions
  where id = p_session_id and user_id = current_user_id and status = 'closed'
  returning id into new_id;
  if new_id is null then raise exception 'closed session unavailable' using errcode = 'P0002'; end if;
  insert into public.live_session_evidences (session_id, evidence_id, user_id, recommendation_score, recommendation_reasons)
  select new_id, lse.evidence_id, current_user_id, lse.recommendation_score, lse.recommendation_reasons
  from public.live_session_evidences lse join public.evidences e on e.id = lse.evidence_id
  where lse.session_id = p_session_id and lse.user_id = current_user_id and lse.removed_at is null and e.status = 'confirmed';
  return new_id;
end;
$$;

revoke all on function public.set_live_evidences(uuid, jsonb) from public;
revoke all on function public.change_live_session_status(uuid, text) from public;
revoke all on function public.create_live_question(uuid, text) from public;
revoke all on function public.finish_live_question(uuid, text, text, uuid, text, integer, text, jsonb, uuid[], jsonb, text, text) from public;
revoke all on function public.fail_live_question(uuid, text) from public;
revoke all on function public.duplicate_live_session(uuid) from public;
grant execute on function public.set_live_evidences(uuid, jsonb) to authenticated;
grant execute on function public.change_live_session_status(uuid, text) to authenticated;
grant execute on function public.create_live_question(uuid, text) to authenticated;
grant execute on function public.finish_live_question(uuid, text, text, uuid, text, integer, text, jsonb, uuid[], jsonb, text, text) to authenticated;
grant execute on function public.fail_live_question(uuid, text) to authenticated;
grant execute on function public.duplicate_live_session(uuid) to authenticated;

-- ===== 20260817120000_phase_8_artifacts.sql =====
create table public.artifacts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  type text not null check (type in ('star', 'pitch', 'resume', 'portfolio')),
  title text not null check (char_length(title) between 2 and 120),
  objective text not null check (char_length(objective) between 2 and 240),
  opportunity_context text check (opportunity_context is null or char_length(opportunity_context) <= 2000),
  status text not null default 'draft' check (status in ('draft', 'reviewed')),
  revision integer not null default 1 check (revision > 0),
  working_content jsonb not null default '{"blocks":[]}'::jsonb
    check (jsonb_typeof(working_content) = 'object' and jsonb_typeof(working_content -> 'blocks') = 'array'),
  supplementary_data jsonb not null default '{}'::jsonb check (jsonb_typeof(supplementary_data) = 'object'),
  origin_type text check (origin_type is null or origin_type = 'live_question'),
  origin_id uuid,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index artifacts_user_updated_idx on public.artifacts (user_id, updated_at desc);
create index artifacts_user_type_status_idx on public.artifacts (user_id, type, status);
create unique index artifacts_live_origin_idx on public.artifacts (user_id, origin_type, origin_id)
where origin_type = 'live_question' and origin_id is not null;

create table public.artifact_sources (
  artifact_id uuid not null references public.artifacts (id) on delete cascade,
  evidence_id uuid not null references public.evidences (id) on delete restrict,
  user_id uuid not null references auth.users (id) on delete cascade,
  authorized_at timestamptz not null default now(),
  removed_at timestamptz,
  primary key (artifact_id, evidence_id)
);

create index artifact_sources_user_idx on public.artifact_sources (user_id, artifact_id);

create table public.artifact_versions (
  id uuid primary key default gen_random_uuid(),
  artifact_id uuid not null references public.artifacts (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  version integer not null check (version > 0),
  trigger text not null check (trigger in ('initial', 'shorter', 'deeper', 'adapted', 'alternative', 'reviewed', 'restored')),
  section_key text check (section_key is null or char_length(section_key) between 1 and 60),
  content jsonb not null check (jsonb_typeof(content) = 'object' and jsonb_typeof(content -> 'blocks') = 'array'),
  source_map jsonb not null default '{}'::jsonb check (jsonb_typeof(source_map) = 'object'),
  model text,
  prompt_version text,
  created_at timestamptz not null default now(),
  unique (artifact_id, version)
);

create index artifact_versions_artifact_idx on public.artifact_versions (artifact_id, version desc);

alter table public.artifacts enable row level security;
alter table public.artifact_sources enable row level security;
alter table public.artifact_versions enable row level security;

create policy "artifacts_select_own" on public.artifacts for select to authenticated
using ((select auth.uid()) = user_id);
create policy "artifact_sources_select_own" on public.artifact_sources for select to authenticated
using ((select auth.uid()) = user_id);
create policy "artifact_versions_select_own" on public.artifact_versions for select to authenticated
using ((select auth.uid()) = user_id);

grant select on public.artifacts, public.artifact_sources, public.artifact_versions to authenticated;

create or replace function public.create_artifact(
  p_type text,
  p_title text,
  p_objective text,
  p_opportunity_context text,
  p_supplementary_data jsonb,
  p_evidence_ids uuid[]
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  new_id uuid;
  invalid_count integer;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  if p_type not in ('star', 'pitch', 'resume', 'portfolio')
    or char_length(trim(p_title)) not between 2 and 120
    or char_length(trim(p_objective)) not between 2 and 240
    or char_length(coalesce(p_opportunity_context, '')) > 2000
    or jsonb_typeof(p_supplementary_data) <> 'object'
    or p_evidence_ids is null or cardinality(p_evidence_ids) not between 1 and 12
  then raise exception 'invalid artifact input' using errcode = '22023'; end if;

  if cardinality(p_evidence_ids) <> cardinality(array(select distinct unnest(p_evidence_ids))) then
    raise exception 'duplicate evidence' using errcode = '22023';
  end if;

  select count(*) into invalid_count from unnest(p_evidence_ids) evidence_id
  where not exists (
    select 1 from public.evidences
    where id = evidence_id and user_id = current_user_id and status = 'confirmed'
  );
  if invalid_count > 0 then raise exception 'unauthorized evidence' using errcode = '22023'; end if;

  insert into public.artifacts (user_id, type, title, objective, opportunity_context, supplementary_data)
  values (current_user_id, p_type, trim(p_title), trim(p_objective), nullif(trim(p_opportunity_context), ''), p_supplementary_data)
  returning id into new_id;

  insert into public.artifact_sources (artifact_id, evidence_id, user_id)
  select new_id, evidence_id, current_user_id from unnest(p_evidence_ids) evidence_id;

  return new_id;
end;
$$;

create or replace function public.apply_artifact_version(
  p_artifact_id uuid,
  p_expected_revision integer,
  p_content jsonb,
  p_source_map jsonb,
  p_trigger text,
  p_section_key text,
  p_model text,
  p_prompt_version text
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  current_revision integer;
  next_version integer;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  if p_trigger not in ('initial', 'shorter', 'deeper', 'adapted', 'alternative')
    or jsonb_typeof(p_content) <> 'object' or jsonb_typeof(p_content -> 'blocks') <> 'array'
    or jsonb_typeof(p_source_map) <> 'object'
  then raise exception 'invalid artifact version' using errcode = '22023'; end if;

  select revision into current_revision from public.artifacts
  where id = p_artifact_id and user_id = current_user_id for update;
  if current_revision is null then raise exception 'artifact unavailable' using errcode = 'P0002'; end if;
  if current_revision <> p_expected_revision then raise exception 'artifact conflict' using errcode = '40001'; end if;

  select coalesce(max(version), 0) + 1 into next_version
  from public.artifact_versions where artifact_id = p_artifact_id;

  update public.artifacts set
    working_content = p_content,
    status = 'draft',
    reviewed_at = null,
    revision = revision + 1,
    updated_at = now()
  where id = p_artifact_id;

  insert into public.artifact_versions (
    artifact_id, user_id, version, trigger, section_key, content, source_map, model, prompt_version
  ) values (
    p_artifact_id, current_user_id, next_version, p_trigger, nullif(trim(p_section_key), ''),
    p_content, p_source_map, nullif(p_model, ''), nullif(p_prompt_version, '')
  );

  return current_revision + 1;
end;
$$;

create or replace function public.autosave_artifact(
  p_artifact_id uuid,
  p_expected_revision integer,
  p_content jsonb,
  p_supplementary_data jsonb
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare current_user_id uuid := auth.uid(); next_revision integer;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  if jsonb_typeof(p_content) <> 'object' or jsonb_typeof(p_content -> 'blocks') <> 'array'
    or jsonb_typeof(p_supplementary_data) <> 'object'
  then raise exception 'invalid artifact content' using errcode = '22023'; end if;

  update public.artifacts set
    working_content = p_content,
    supplementary_data = p_supplementary_data,
    status = 'draft',
    reviewed_at = null,
    revision = revision + 1,
    updated_at = now()
  where id = p_artifact_id and user_id = current_user_id and revision = p_expected_revision
  returning revision into next_revision;

  if next_revision is null then raise exception 'artifact conflict' using errcode = '40001'; end if;
  return next_revision;
end;
$$;

create or replace function public.mark_artifact_reviewed(p_artifact_id uuid, p_expected_revision integer)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  current_content jsonb;
  current_source_map jsonb;
  next_version integer;
  next_revision integer;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  select working_content into current_content from public.artifacts
  where id = p_artifact_id and user_id = current_user_id and revision = p_expected_revision for update;
  if current_content is null then raise exception 'artifact conflict' using errcode = '40001'; end if;
  if jsonb_array_length(current_content -> 'blocks') = 0 then raise exception 'empty artifact' using errcode = '22023'; end if;

  select coalesce(max(version), 0) + 1 into next_version from public.artifact_versions where artifact_id = p_artifact_id;
  select coalesce(source_map, '{}'::jsonb) into current_source_map from public.artifact_versions
  where artifact_id = p_artifact_id order by version desc limit 1;

  update public.artifacts set status = 'reviewed', reviewed_at = now(), revision = revision + 1, updated_at = now()
  where id = p_artifact_id returning revision into next_revision;

  insert into public.artifact_versions (artifact_id, user_id, version, trigger, content, source_map)
  values (p_artifact_id, current_user_id, next_version, 'reviewed', current_content, coalesce(current_source_map, '{}'::jsonb));
  return next_revision;
end;
$$;

create or replace function public.restore_artifact_version(
  p_artifact_id uuid,
  p_version_id uuid,
  p_expected_revision integer
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  restored_content jsonb;
  restored_source_map jsonb;
  next_version integer;
  next_revision integer;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  perform 1 from public.artifacts where id = p_artifact_id and user_id = current_user_id and revision = p_expected_revision for update;
  if not found then raise exception 'artifact conflict' using errcode = '40001'; end if;

  select content, source_map into restored_content, restored_source_map from public.artifact_versions
  where id = p_version_id and artifact_id = p_artifact_id and user_id = current_user_id;
  if restored_content is null then raise exception 'version unavailable' using errcode = 'P0002'; end if;

  select coalesce(max(version), 0) + 1 into next_version from public.artifact_versions where artifact_id = p_artifact_id;
  update public.artifacts set working_content = restored_content, status = 'draft', reviewed_at = null,
    revision = revision + 1, updated_at = now() where id = p_artifact_id returning revision into next_revision;
  insert into public.artifact_versions (artifact_id, user_id, version, trigger, content, source_map)
  values (p_artifact_id, current_user_id, next_version, 'restored', restored_content, restored_source_map);
  return next_revision;
end;
$$;

create or replace function public.create_artifact_from_live(p_question_id uuid, p_version_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  question_value text;
  draft_value text;
  arguments_value jsonb;
  evidence_ids_value uuid[];
  session_context text;
  new_id uuid;
begin
  if current_user_id is null then raise exception 'authentication required' using errcode = '42501'; end if;
  select id into new_id from public.artifacts
  where user_id = current_user_id and origin_type = 'live_question' and origin_id = p_question_id;
  if new_id is not null then return new_id; end if;

  select q.question_text, v.draft_text, v.arguments, v.evidence_ids,
    concat_ws(' · ', s.target_role, s.company)
  into question_value, draft_value, arguments_value, evidence_ids_value, session_context
  from public.live_questions q
  join public.live_sessions s on s.id = q.session_id and s.user_id = current_user_id
  join public.live_draft_versions v on v.question_id = q.id and v.user_id = current_user_id
  where q.id = p_question_id and q.user_id = current_user_id and v.id = p_version_id and v.draft_text is not null;

  if draft_value is null then raise exception 'live response unavailable' using errcode = 'P0002'; end if;

  insert into public.artifacts (
    user_id, type, title, objective, opportunity_context, working_content, origin_type, origin_id
  ) values (
    current_user_id, 'star', left('Resposta STAR — ' || question_value, 120), question_value, session_context,
    jsonb_build_object('blocks', jsonb_build_array(jsonb_build_object('key', 'star', 'label', 'Resposta STAR', 'body', draft_value))),
    'live_question', p_question_id
  ) returning id into new_id;

  insert into public.artifact_sources (artifact_id, evidence_id, user_id)
  select new_id, evidence_id, current_user_id from unnest(evidence_ids_value) evidence_id;

  insert into public.artifact_versions (artifact_id, user_id, version, trigger, content, source_map, model, prompt_version)
  select new_id, current_user_id, 1, 'initial',
    jsonb_build_object('blocks', jsonb_build_array(jsonb_build_object('key', 'star', 'label', 'Resposta STAR', 'body', draft_value))),
    jsonb_build_object('star', arguments_value), model, prompt_version
  from public.live_draft_versions where id = p_version_id;

  return new_id;
end;
$$;

revoke all on function public.create_artifact(text, text, text, text, jsonb, uuid[]) from public;
revoke all on function public.apply_artifact_version(uuid, integer, jsonb, jsonb, text, text, text, text) from public;
revoke all on function public.autosave_artifact(uuid, integer, jsonb, jsonb) from public;
revoke all on function public.mark_artifact_reviewed(uuid, integer) from public;
revoke all on function public.restore_artifact_version(uuid, uuid, integer) from public;
revoke all on function public.create_artifact_from_live(uuid, uuid) from public;
grant execute on function public.create_artifact(text, text, text, text, jsonb, uuid[]) to authenticated;
grant execute on function public.apply_artifact_version(uuid, integer, jsonb, jsonb, text, text, text, text) to authenticated;
grant execute on function public.autosave_artifact(uuid, integer, jsonb, jsonb) to authenticated;
grant execute on function public.mark_artifact_reviewed(uuid, integer) to authenticated;
grant execute on function public.restore_artifact_version(uuid, uuid, integer) to authenticated;
grant execute on function public.create_artifact_from_live(uuid, uuid) to authenticated;

-- ===== 20260818200000_phase_9_settings.sql =====
create table if not exists public.sensitive_action_authorizations (
  user_id uuid not null references auth.users (id) on delete cascade,
  purpose text not null check (purpose in ('delete_account')),
  expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  primary key (user_id, purpose)
);

alter table public.sensitive_action_authorizations enable row level security;

revoke all on table public.sensitive_action_authorizations from public, anon, authenticated;

create or replace function public.authorize_sensitive_action(p_purpose text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  current_user_id uuid;
begin
  current_user_id := auth.uid();

  if current_user_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  if p_purpose <> 'delete_account' then
    raise exception 'invalid sensitive action' using errcode = '22023';
  end if;

  insert into public.sensitive_action_authorizations (
    user_id,
    purpose,
    expires_at
  ) values (
    current_user_id,
    p_purpose,
    now() + interval '5 minutes'
  )
  on conflict (user_id, purpose) do update
  set expires_at = excluded.expires_at,
      created_at = now();
end;
$$;

drop function if exists public.delete_own_account();

create function public.delete_own_account(p_confirmation text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare
  current_user_id uuid;
  authorized_user_id uuid;
begin
  current_user_id := auth.uid();

  if current_user_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  if p_confirmation <> 'EXCLUIR' then
    raise exception 'invalid confirmation' using errcode = '22023';
  end if;

  delete from public.sensitive_action_authorizations
  where user_id = current_user_id
    and purpose = 'delete_account'
    and expires_at > now()
  returning user_id into authorized_user_id;

  if authorized_user_id is null then
    raise exception 'recent reauthentication required' using errcode = '42501';
  end if;

  delete from auth.users where id = current_user_id;

  if not found then
    raise exception 'account not found' using errcode = 'P0002';
  end if;
end;
$$;

revoke all on function public.authorize_sensitive_action(text) from public;
revoke all on function public.delete_own_account(text) from public;
grant execute on function public.authorize_sensitive_action(text) to authenticated;
grant execute on function public.delete_own_account(text) to authenticated;
