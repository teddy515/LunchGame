// A throwaway Postgres in the browser that stands in for Supabase, so the real
// schema.sql and the real page can be tested without an account.
import { PGlite } from "https://cdn.jsdelivr.net/npm/@electric-sql/pglite@0.2.17/dist/index.js";

export const users = ["admin", "stranger"].map((name, i) => ({
  name, email: `${name}@example.com`, id: `00000000-0000-0000-0000-00000000000${i + 1}` }));

// day is what the database takes for today.
export async function start(day) {
  const pg = new PGlite();
  await pg.exec(`
    create role anon; create role authenticated;
    create schema auth; grant usage on schema auth to authenticated, anon;
    create table auth.users (id uuid primary key, email text, created_at timestamptz default now());
    create function auth.uid() returns uuid language sql stable as
      $$ select nullif(current_setting('test.uid', true), '')::uuid $$;
    alter default privileges in schema public grant all on tables to anon, authenticated;
    alter default privileges in schema public grant execute on functions to anon, authenticated;`);
  const add = (u) => pg.query("insert into auth.users (id, email) values ($1, $2)", [u.id, u.email]);
  const schema = await (await fetch("../supabase/schema.sql", { cache: "no-store" })).text();
  let early = "";
  await pg.exec("begin;" + schema).catch((e) => { early = e.message; });
  await pg.exec("rollback");
  await add(users[0]);
  await pg.exec(schema);
  await add(users[1]);
  await pg.exec(schema); // must be safe to run twice
  const setToday = (d) => pg.exec(`create or replace function public.lunch_today() returns date
    language sql stable set search_path = '' as $$ select date '${d}' $$`);
  await setToday(day);

  const as = (role, uid, sql, params = []) => pg.transaction(async (tx) => {
    await tx.query("select set_config('test.uid', $1, true)", [uid || ""]);
    await tx.exec(`set local role ${role}`);
    return (await tx.query(sql, params)).rows;
  });
  const rpc = async (user, fn, args = {}) => {
    const keys = Object.keys(args);
    const list = keys.map((k, i) => `${k} => $${i + 1}`).join(", ");
    const rows = await as(user ? "authenticated" : "anon", user && user.id,
      `select public.${fn}(${list}) as r`, Object.values(args));
    return rows[0].r;
  };
  return { pg, as, rpc, early, setToday };
}
