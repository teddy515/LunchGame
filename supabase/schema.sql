-- Lunch guessing game. Run once in the Supabase SQL Editor, AFTER creating the
-- admin login under Authentication > Users. Safe to run again later.
--
-- The tables are closed to the outside; the page can only call functions.
-- Anyone with the link can call get_today, get_highscore, get_history, search_dishes
-- and save_guess. All the
-- others first check that the caller is the admin.

create table if not exists public.admins (
  user_id uuid primary key references auth.users (id)
);
create table if not exists public.dishes (
  id       bigint generated always as identity primary key,
  name     text not null,
  category text not null check (category in ('Meat', 'Fish', 'Vegetable'))
);
create unique index if not exists dishes_name on public.dishes (lower(name));

create table if not exists public.search_words (
  dish_id bigint not null references public.dishes (id) on delete cascade,
  word    text not null,
  primary key (dish_id, word)
);
create table if not exists public.servings (
  date    date primary key,
  dish_id bigint not null references public.dishes (id)
);
-- The main ingredient, or several with commas between. A guess with one of them is right.
alter table public.servings add column if not exists main text not null default '';
-- A player is simply a name, in any mix of upper and lower case, with one row for
-- each category picked that day: one, two or all three. "device" is a random id
-- kept by the browser, so nobody else can change your guess.
create table if not exists public.guesses (
  date     date not null,
  name_key text not null generated always as (lower(name)) stored,
  name     text not null,
  category text not null check (category in ('Meat', 'Fish', 'Vegetable')),
  device   uuid not null,
  primary key (date, name_key, category)
);
-- The dish the player has in mind.
alter table public.guesses add column if not exists dish text not null default '';
-- Set when the admin has marked the guess right or wrong. Otherwise the main ingredient decides.
alter table public.guesses add column if not exists marked boolean;
-- Earlier versions allowed one category a day.
alter table public.guesses drop constraint if exists guesses_pkey;
alter table public.guesses add primary key (date, name_key, category);

-- Each name keeps its own color, numbered in the order people first guessed.
create table if not exists public.player_colors (
  name_key text primary key,
  color    int not null
);
insert into public.player_colors
select name_key, row_number() over (order by min(date), name_key) from public.guesses
where not exists (select 1 from public.player_colors) group by name_key;

-- Every lunch with its weekday, month and season, worked out from the date.
create or replace view public.lunches with (security_invoker = true) as
select s.date, s.dish_id, d.name as dish, d.category,
  to_char(s.date, 'FMDay') as weekday,
  to_char(s.date, 'FMMonth') as month,
  case when extract(month from s.date) in (12, 1, 2) then 'Winter'
       when extract(month from s.date) in (3, 4, 5) then 'Spring'
       when extract(month from s.date) in (6, 7, 8) then 'Summer'
       else 'Autumn' end as season,
  s.main
from public.servings s join public.dishes d on d.id = s.dish_id;

-- Whether the text contains one of the main ingredients, so "Fried cod" matches "cod".
create or replace function public.has_main(p_dish text, p_main text) returns boolean
language sql immutable set search_path = '' as $$
  select exists (select 1 from unnest(string_to_array(lower(p_main), ',')) w
    where btrim(w) <> '' and strpos(lower(p_dish), btrim(w)) > 0);
$$;

-- One row per player and revealed lunch. Only the pick in the lunch's own category can
-- be right, so a day never gives more than 1 point.
create or replace view public.results with (security_invoker = true) as
select date, name_key, max(name) as name, bool_or(ok) as hit,
  count(*) filter (where ok) as points
from (select g.date, g.name_key, g.name, g.category = l.category
        and coalesce(g.marked, public.has_main(g.dish, l.main)) as ok
      from public.guesses g join public.lunches l on l.date = g.date) t
group by date, name_key;

alter table public.admins enable row level security;
alter table public.dishes enable row level security;
alter table public.search_words enable row level security;
alter table public.servings enable row level security;
alter table public.guesses enable row level security;
alter table public.player_colors enable row level security;
revoke all on public.admins, public.dishes, public.search_words, public.servings,
  public.guesses, public.player_colors, public.lunches, public.results from anon, authenticated;

-- The one login becomes the admin, once. Later sign-ups never do.
do $$
begin
  if not exists (select 1 from public.admins) then
    if (select count(*) from auth.users) <> 1 then
      raise exception 'Create exactly one user, the admin, under Authentication > Users, then run this again.';
    end if;
    insert into public.admins select id from auth.users;
  end if;
end $$;

-- ---------- helpers, not callable from the page ----------

create or replace function public.check_admin() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.admins where user_id = auth.uid()) then
    raise exception 'This login is not the admin.';
  end if;
end $$;

-- The date where you eat, whatever clock the server uses.
create or replace function public.lunch_today() returns date
language sql stable set search_path = '' as $$
  select (now() at time zone 'Europe/Stockholm')::date;
$$;

create or replace function public.clean_text(p_value text, p_what text, p_limit int) returns text
language plpgsql immutable set search_path = '' as $$
declare v text := btrim(regexp_replace(coalesce(p_value, ''), '\s+', ' ', 'g'));
begin
  if v = '' then raise exception 'Enter %.', p_what; end if;
  if length(v) > p_limit then
    raise exception 'Keep % under % characters.', p_what, p_limit;
  end if;
  return v;
end $$;

create or replace function public.check_category(p_category text) returns void
language plpgsql immutable set search_path = '' as $$
begin
  if p_category is null or p_category not in ('Meat', 'Fish', 'Vegetable') then
    raise exception 'Choose meat, fish or vegetable.';
  end if;
end $$;

create or replace function public.check_weekday(p_date date) returns void
language plpgsql immutable set search_path = '' as $$
begin
  if extract(isodow from p_date) > 4 then
    raise exception 'Lunch is only served Monday to Thursday.';
  end if;
end $$;

create or replace function public.add_words(p_dish bigint, p_words text) returns void
language sql set search_path = '' as $$
  insert into public.search_words (dish_id, word)
  select distinct p_dish, left(w, 40)
  from (select lower(btrim(regexp_replace(x, '\s+', ' ', 'g'))) as w
        from unnest(string_to_array(left(coalesce(p_words, ''), 1000), ',')) x) t
  where w <> ''
  on conflict do nothing;
$$;

create or replace function public.words_of(p_dish bigint) returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(word order by word), '[]') from public.search_words
  where dish_id = p_dish;
$$;

-- What one player picked on one day: [{"category": "Fish", "dish": "Salmon"}, ...]
create or replace function public.picks_of(p_date date, p_name_key text) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_agg(jsonb_build_object('category', category, 'dish', dish)
    order by array_position(array['Meat', 'Fish', 'Vegetable'], category))
  from public.guesses where date = p_date and name_key = p_name_key;
$$;

-- Everyone's picks and points for a day. Picks stay hidden (null) until lunch is
-- revealed, also from the admin, who may be playing too.
create or replace function public.guesses_on(p_date date) returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('name', p.name, 'points', r.points,
    'color', (select c.color from public.player_colors c where c.name_key = p.name_key),
    'picks', case when r.date is not null then public.picks_of(p_date, p.name_key) end)
    order by p.name_key), '[]')
  from (select name_key, max(name) as name from public.guesses
        where date = p_date group by name_key) p
  left join public.results r on r.date = p_date and r.name_key = p.name_key;
$$;

-- ---------- open to everyone with the link ----------

-- Today's players and scores. Other people's picks stay hidden (null) until the
-- admin has entered the dish.
create or replace function public.get_today(p_device uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := public.lunch_today();
  v_lunch jsonb;
begin
  select jsonb_build_object('dish', dish, 'category', category, 'main', main)
  into v_lunch from public.lunches where date = v_today;
  return jsonb_build_object('date', v_today, 'lunch', v_lunch, 'players', (
    with numbered as (
      select *, row_number() over (partition by name_key order by date desc) as n
      from public.results
    ), score as (
      select name_key, sum(points) as points, count(*) filter (where hit) as hits,
        count(*) as played,
        coalesce(min(n) filter (where not hit) - 1, count(*)) as streak
      from numbered group by name_key
    ), player as (
      select distinct on (name_key) name_key, name from public.guesses
      order by name_key, date desc
    ), now_playing as (
      select name_key, bool_or(device = p_device) as mine from public.guesses
      where date = v_today group by name_key
    )
    select coalesce(jsonb_agg(jsonb_build_object('name', p.name,
      'color', (select c.color from public.player_colors c where c.name_key = p.name_key),
      'guessed', g.name_key is not null,
      'mine', coalesce(g.mine, false),
      'picks', case when v_lunch is not null or g.mine
        then public.picks_of(v_today, p.name_key) end,
      'today', (select r.points from public.results r
        where r.date = v_today and r.name_key = p.name_key),
      'points', coalesce(s.points, 0), 'hits', coalesce(s.hits, 0),
      'played', coalesce(s.played, 0), 'streak', coalesce(s.streak, 0))
      order by coalesce(s.points, 0) desc, p.name_key), '[]')
    from player p
    left join score s on s.name_key = p.name_key
    left join now_playing g on g.name_key = p.name_key));
end $$;

-- Everyone who has guessed right at least once, best first, with the dates.
create or replace function public.get_highscore() returns jsonb
language sql stable security definer set search_path = '' as $$
  with score as (
    select name_key, (array_agg(name order by date desc))[1] as name,
      sum(points) as points, count(*) as played,
      jsonb_agg(jsonb_build_object('date', date, 'points', points) order by date desc)
        filter (where hit) as days
    from public.results group by name_key
  )
  select coalesce(jsonb_agg(jsonb_build_object('place', place, 'name', name,
    'color', (select c.color from public.player_colors c where c.name_key = t.name_key),
    'points', points, 'played', played, 'days', days) order by place, name_key), '[]')
  from (select *, rank() over (order by points desc) as place
        from score where points > 0) t;
$$;

-- p_guesses holds the picked categories with a dish for each, such as
-- {"Meat": "Meatballs", "Fish": "Cod"}. It replaces what the player picked before.
-- Nobody can guess a dish that is already guessed that day, by anyone, in any category.
-- The name and all dishes are checked together, and every problem is reported at once,
-- one per line. Lines about a dish start with its category.
drop function if exists public.save_guess(text, text, uuid); -- earlier versions
drop function if exists public.save_guess(text, text, text, uuid);
create or replace function public.save_guess(p_name text, p_guesses jsonb, p_device uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_name text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  v_today date := public.lunch_today();
  v_category text;
  v_dish text;
  v_mine text[] := '{}';
  v_problems text[] := '{}';
begin
  perform public.check_weekday(v_today);
  if p_guesses is null or jsonb_typeof(p_guesses) <> 'object' or p_guesses = '{}' then
    raise exception 'Choose meat, fish or vegetable.';
  end if;
  perform public.check_category(k) from jsonb_object_keys(p_guesses) k;
  if p_device is null then raise exception 'Reload the page and try again.'; end if;
  perform pg_advisory_xact_lock(v_today - date '2000-01-01');
  if exists (select 1 from public.servings where date = v_today) then
    raise exception 'Today''s lunch is already revealed, so guesses are locked.';
  end if;
  if exists (select 1 from public.guesses
      where date = v_today and name_key = lower(v_name) and device <> p_device) then
    raise exception '% has already guessed today from another device.', v_name;
  end if;
  -- The page is public, so keep a stranger from filling the database.
  if (select count(distinct name_key) from public.guesses
      where date = v_today and name_key <> lower(v_name)) >= 30 then
    raise exception 'There are already guesses from 30 people today.';
  end if;
  if v_name = '' then v_problems := v_problems || 'Enter your name.'::text;
  elsif length(v_name) > 30 then
    v_problems := v_problems || 'Keep your name under 30 characters.'::text;
  end if;
  for v_category, v_dish in
    select key, btrim(regexp_replace(coalesce(value, ''), '\s+', ' ', 'g'))
    from jsonb_each_text(p_guesses) order by array_position(array['Meat', 'Fish', 'Vegetable'], key)
  loop
    if v_dish = '' then
      v_problems := v_problems || format('%s: enter a dish.', v_category);
    elsif length(v_dish) > 120 then
      v_problems := v_problems || format('%s: keep the dish under 120 characters.', v_category);
    elsif lower(v_dish) = any (v_mine) then
      v_problems := v_problems || format('%s: you have already written %s.', v_category, v_dish);
    elsif exists (select 1 from public.guesses where date = v_today
        and name_key <> lower(v_name) and lower(dish) = lower(v_dish)) then
      v_problems := v_problems || format('%s: %s is already guessed today.', v_category, v_dish);
    end if;
    v_mine := v_mine || lower(v_dish);
  end loop;
  if v_problems <> '{}' then
    raise exception '%', array_to_string(v_problems, E'\n');
  end if;
  delete from public.guesses where date = v_today and name_key = lower(v_name);
  insert into public.player_colors
  select lower(v_name), coalesce(max(color), 0) + 1 from public.player_colors
  on conflict do nothing;
  insert into public.guesses (date, name, category, dish, device)
  select v_today, v_name, key,
    btrim(regexp_replace(value, '\s+', ' ', 'g')), p_device
  from jsonb_each_text(p_guesses);
end $$;

-- Newest first. Days with guesses but no dish yet are included.
create or replace function public.get_history() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('date', d.date, 'dish', l.dish,
      'category', l.category, 'weekday', l.weekday, 'month', l.month, 'season', l.season,
      'guesses', public.guesses_on(d.date)) order by d.date desc), '[]')
    from (select date from public.servings union select date from public.guesses) d
    left join public.lunches l on l.date = d.date);
end $$;

-- Every typed word must be found in the dish name or its search words.
-- With a weekday, month or season chosen, only servings that match are counted.
create or replace function public.search_dishes(p_q text default '', p_category text default '',
  p_weekday text default '', p_month text default '', p_season text default '')
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name,
      'category', d.category, 'words', public.words_of(d.id), 'times', s.times,
      'main', coalesce((select v.main from public.servings v where v.dish_id = d.id
        order by v.date desc limit 1), ''),
      'served', s.served) order by s.times desc, lower(d.name)), '[]')
    from public.dishes d
    cross join lateral (
      select count(*) as times, coalesce(jsonb_agg(jsonb_build_object('date', l.date,
        'weekday', l.weekday, 'month', l.month, 'season', l.season)
        order by l.date desc), '[]') as served
      from public.lunches l
      where l.dish_id = d.id
        and coalesce(p_weekday, '') in ('', l.weekday)
        and coalesce(p_month, '') in ('', l.month)
        and coalesce(p_season, '') in ('', l.season)) s
    where coalesce(p_category, '') in ('', d.category)
      and (s.times > 0 or concat(p_weekday, p_month, p_season) = '')
      and not exists (
        select 1 from unnest(regexp_split_to_array(lower(btrim(coalesce(p_q, ''))), '\s+')) t
        where strpos(lower(d.name) || ' ' || coalesce((select string_agg(w.word, ' ')
          from public.search_words w where w.dish_id = d.id), ''), t) = 0));
end $$;

-- ---------- admin only ----------

create or replace function public.get_day(p_date date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_lunch jsonb;
begin
  perform public.check_admin();
  select to_jsonb(l) || jsonb_build_object('words', public.words_of(l.dish_id), 'times',
    (select count(*) from public.servings s where s.dish_id = l.dish_id))
  into v_lunch from public.lunches l where l.date = p_date;
  return jsonb_build_object('date', p_date, 'lunch', v_lunch,
    'guesses', public.guesses_on(p_date));
end $$;

create or replace function public.remove_guess(p_date date, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.check_admin();
  delete from public.guesses where date = p_date and name_key = lower(p_name);
end $$;

-- The admin's own verdict, for spelling mistakes or when another ingredient counts too.
create or replace function public.mark_guess(p_date date, p_name text, p_right boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.check_admin();
  update public.guesses g set marked = p_right from public.lunches l
  where l.date = p_date and g.date = p_date and g.name_key = lower(p_name)
    and g.category = l.category;
  if not found then raise exception '% has no guess in the right category.', p_name; end if;
end $$;

drop function if exists public.save_lunch(date, text, text, text); -- earlier version
create or replace function public.save_lunch(p_date date, p_name text, p_category text,
  p_main text, p_words text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_name text := public.clean_text(p_name, 'the dish', 120);
  v_main text := public.clean_text(btrim(p_main, ', '), 'the main ingredient', 120);
  v_dish public.dishes;
begin
  perform public.check_admin();
  perform public.check_category(p_category);
  if p_date is null or p_date > public.lunch_today() then
    raise exception 'That day has not happened yet.';
  end if;
  perform public.check_weekday(p_date);
  perform pg_advisory_xact_lock(p_date - date '2000-01-01');
  insert into public.dishes (name, category) values (v_name, p_category)
  on conflict (lower(name)) do nothing;
  select * into v_dish from public.dishes where lower(name) = lower(v_name);
  if v_dish.category <> p_category then
    raise exception '% is already saved as %. Choose that, or change the dish under Dishes.',
      v_dish.name, lower(v_dish.category);
  end if;
  perform public.add_words(v_dish.id, v_main || ',' || coalesce(p_words, ''));
  insert into public.servings (date, dish_id, main) values (p_date, v_dish.id, v_main)
  on conflict (date) do update set dish_id = excluded.dish_id, main = excluded.main;
  update public.guesses set marked = null where date = p_date; -- a new lunch, judged afresh
end $$;

create or replace function public.remove_lunch(p_date date) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.check_admin();
  delete from public.servings where date = p_date;
end $$;

create or replace function public.edit_dish(p_id bigint, p_name text, p_category text, p_words text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_name text := public.clean_text(p_name, 'the dish', 120);
begin
  perform public.check_admin();
  perform public.check_category(p_category);
  update public.dishes set name = v_name, category = p_category where id = p_id;
  if not found then raise exception 'That dish does not exist.'; end if;
  delete from public.search_words where dish_id = p_id;
  perform public.add_words(p_id, p_words);
exception when unique_violation then
  raise exception 'There is already a dish called %.', v_name;
end $$;

create or replace function public.delete_dish(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.check_admin();
  delete from public.dishes where id = p_id;
exception when foreign_key_violation then
  raise exception 'This dish has been served, so it cannot be deleted.';
end $$;

revoke execute on function
  public.check_admin(), public.lunch_today(), public.clean_text(text, text, int),
  public.check_category(text), public.check_weekday(date), public.add_words(bigint, text), public.words_of(bigint),
  public.picks_of(date, text), public.guesses_on(date),
  public.get_today(uuid), public.get_highscore(), public.save_guess(text, jsonb, uuid),
  public.get_history(), public.get_day(date), public.remove_guess(date, text),
  public.has_main(text, text), public.mark_guess(date, text, boolean),
  public.save_lunch(date, text, text, text, text), public.remove_lunch(date),
  public.search_dishes(text, text, text, text, text),
  public.edit_dish(bigint, text, text, text), public.delete_dish(bigint)
from public, anon, authenticated;

grant usage on schema public to anon, authenticated;
grant execute on function
  public.get_today(uuid), public.get_highscore(), public.save_guess(text, jsonb, uuid),
  public.get_history(), public.search_dishes(text, text, text, text, text)
to anon, authenticated;
grant execute on function
  public.get_day(date), public.remove_guess(date, text),
  public.mark_guess(date, text, boolean),
  public.save_lunch(date, text, text, text, text), public.remove_lunch(date),
  public.edit_dish(bigint, text, text, text), public.delete_dish(bigint)
to authenticated;
