# Lunch guess

Guess whether today's lunch is meat, fish or vegetable. Players only type a name and pick
one, two or all three, and write a dish for each. There is nothing to sign up for.
Everyone can browse the history, and all saved dishes by search word, category, weekday,
month and season. One admin logs in to enter the actual dish and to correct things.

The page is hosted by GitHub Pages. The data lives in a Supabase (Postgres) database.

## Set up the database

1. Create a free project at [supabase.com](https://supabase.com).
2. Under **Authentication > Users**, choose **Add user > Create new user** and create one
   user with the email `admin@lunch.local` and the admin password you want. Tick **Auto
   Confirm User**. The page only asks for the password. Choose a long one, since the page
   is public, and never put it in this repository.
3. Under **Authentication > Sign In / Providers**, turn off **Allow new users to sign up**.
4. Open **SQL Editor**, paste all of [`supabase/schema.sql`](supabase/schema.sql) and run it.
5. Copy the project URL and the **publishable** key into [`config.js`](config.js). Never use
   the secret key there.

## Put it online

In the GitHub repository, go to **Settings > Pages**, choose **Deploy from a branch**, then
`main` and `/ (root)`. Every push updates the page.

## Good to know

- Anyone with the link can guess and can see the highscore, all dishes and the history, with
  names and what each person guessed. Guesses stay hidden until lunch is revealed. The admin can remove a guess that does not belong.
- Lunch is Monday to Thursday. On other days nobody can guess and no lunch can be entered.
- A dish can only be guessed once a day, whoever writes it first. Only the exact same text
  counts as the same dish, ignoring capitals and extra spaces.
- Each person keeps their own color. With more than eight people the colors start over.
- A guess can be changed until lunch is revealed, but only in the browser it was made in.
- A day gives 1 point if a guess in the right category contains the main ingredient the admin
  entered, so "Fried cod" is right when it was "cod". It never gives more than 1.
- The admin can enter several ingredients with commas between, and can mark each guess right
  or wrong after the reveal, for example for a spelling mistake.
- "Today" follows Swedish time. Change `lunch_today` in the schema if you eat elsewhere.
- Free Supabase projects are paused after about a week without use, for example over a
  holiday. Nothing is lost: open the Supabase dashboard and restore the project.
- Winter is December to February, spring March to May, summer June to August, and autumn
  September to November.

## Test

Run `python -m http.server 8124` in this folder and open <http://localhost:8124/test/>.
It runs the real schema in a throwaway database inside the browser.
