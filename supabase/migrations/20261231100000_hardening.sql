-- Milo Motion community, second file: tighter rules. Paste the whole file into the Supabase SQL editor.
-- Changes no accounts or posts, and is safe to run twice.

begin;

-- 1. Likes and follows were readable by everyone signed in, even about people who had blocked them.
--    Now each person reads only their own rows, and everybody else sees just the totals.

create or replace function private.like_count(p uuid) returns bigint language sql stable security definer set search_path = '' as
$$ select count(*) from public.likes where post = p $$;
create or replace function private.follower_count(p uuid) returns bigint language sql stable security definer set search_path = '' as
$$ select count(*) from public.follows where followee = p $$;
create or replace function private.following_count(p uuid) returns bigint language sql stable security definer set search_path = '' as
$$ select count(*) from public.follows where follower = p $$;

create or replace view public.feed with (security_invoker = true) as
  select p.id, p.author, p.reply_to, p.body, p.media, p.media_type, p.width, p.height, p.created_at,
    extract(epoch from p.created_at)::float8 as at, a.handle, a.name,
    private.like_count(p.id) as likes,
    (select count(*) from public.posts r where r.reply_to = p.id) as replies,
    exists (select 1 from public.likes l where l.post = p.id and l.person = auth.uid()) as liked,
    exists (select 1 from public.follows f where f.follower = auth.uid() and f.followee = p.author) as following
  from public.posts p join public.profiles a on a.id = p.author;

create or replace view public.people with (security_invoker = true) as
  select p.id, p.handle, p.name, p.bio, p.moderator, p.banned,
    private.follower_count(p.id) as followers,
    private.following_count(p.id) as following,
    exists (select 1 from public.follows f where f.follower = auth.uid() and f.followee = p.id) as followed,
    exists (select 1 from public.blocks b where b.blocker = auth.uid() and b.blocked = p.id) as blocked
  from public.profiles p;

drop policy if exists "see likes" on public.likes;
drop policy if exists "see own likes" on public.likes;
create policy "see own likes" on public.likes for select to authenticated using (person = auth.uid());
drop policy if exists "see follows" on public.follows;
drop policy if exists "see own follows" on public.follows;
create policy "see own follows" on public.follows for select to authenticated using (follower = auth.uid());

-- 2. One account could fill the whole storage. Now: 60 files a day and 500 MB in total each, with the names the app uses.

create or replace function private.may_upload(path text) returns boolean language sql stable security definer set search_path = '' as $$
  select private.can_write()
    and path ~ ('^' || auth.uid()::text || '/[0-9a-f-]{36}\.(jpg|mp4|mp4\.jpg)$')
    and (select count(*) filter (where created_at > now() - interval '1 day') < 60
           and coalesce(sum((metadata ->> 'size')::bigint), 0) < 500000000
         from storage.objects where bucket_id = 'media' and starts_with(name, auth.uid()::text || '/'))
$$;
drop policy if exists "add own media" on storage.objects;
create policy "add own media" on storage.objects for insert to authenticated with check (bucket_id = 'media' and private.may_upload(name));

-- 3. A post could name a path such as "me/../someone else". Only the app's own form is accepted now.

alter table public.posts drop constraint if exists media_path;
alter table public.posts add constraint media_path
  check (media ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(jpg|mp4)$' and (media_type = 'video') = (right(media, 4) = '.mp4')) not valid;

-- 4. Reports could be used to bury the moderators.

create or replace function private.slow_reports() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (select count(*) from public.reports where reporter = new.reporter and created_at > now() - interval '1 hour') >= 20 then
    raise exception 'You have sent a lot of reports. Wait an hour and try again.';
  end if;
  return new;
end $$;
drop trigger if exists slow_reports on public.reports;
create trigger slow_reports before insert on public.reports for each row execute function private.slow_reports();

-- 5. Harder to pose as someone else: no official-sounding usernames, no invisible or direction-flipping characters in names.

alter table public.profiles drop constraint if exists handle_reserved;
alter table public.profiles add constraint handle_reserved
  check (handle not in ('official', 'staff', 'team', 'mod', 'mods', 'admins', 'moderators', 'help', 'security', 'system', 'milo_motion', 'milo_support', 'milo_team', 'milo_official')) not valid;
alter table public.profiles drop constraint if exists name_plain;
alter table public.profiles add constraint name_plain
  check (name !~ E'[\u0001-\u001F\u007F-\u009F\u200B\u202A-\u202E\u2066-\u2069\uFEFF]') not valid;

-- New functions are open to everyone unless told otherwise.
revoke all on all functions in schema private from public, anon;
grant execute on all functions in schema private to authenticated;

commit;
