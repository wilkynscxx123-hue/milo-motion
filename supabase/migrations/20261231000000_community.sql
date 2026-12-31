-- Milo Motion community. Paste the whole file into the Supabase SQL editor once.
-- The app's key is public, so every rule that matters is enforced here and not in the app.

create schema if not exists private;

create table public.profiles (
  id uuid primary key references auth.users on delete cascade,
  handle text not null unique check (handle ~ '^[a-z0-9_]{3,20}$' and handle not in ('admin', 'moderator', 'support', 'milo', 'milomotion')),
  name text not null check (char_length(btrim(name)) between 1 and 40),
  bio text not null default '' check (char_length(bio) <= 160),
  moderator boolean not null default false,
  banned boolean not null default false,
  created_at timestamptz not null default now()
);

create table public.posts (
  id uuid primary key default gen_random_uuid(),
  author uuid not null default auth.uid() references public.profiles on delete cascade,
  reply_to uuid references public.posts on delete cascade,
  body text not null default '' check (char_length(body) <= 500),
  media text,
  media_type text check (media_type in ('image', 'video')),
  width int check (width between 1 and 10000),
  height int check (height between 1 and 10000),
  created_at timestamptz not null default now(),
  check (btrim(body) <> '' or media is not null),
  check ((media is null) = (media_type is null))
);
create index on public.posts (created_at desc);
create index on public.posts (author, created_at desc);
create index on public.posts (reply_to, created_at);

create table public.likes (
  post uuid references public.posts on delete cascade,
  person uuid default auth.uid() references public.profiles on delete cascade,
  primary key (post, person)
);
create index on public.likes (person);

create table public.follows (
  follower uuid default auth.uid() references public.profiles on delete cascade,
  followee uuid references public.profiles on delete cascade,
  primary key (follower, followee),
  check (follower <> followee)
);
create index on public.follows (followee);

create table public.blocks (
  blocker uuid default auth.uid() references public.profiles on delete cascade,
  blocked uuid references public.profiles on delete cascade,
  primary key (blocker, blocked),
  check (blocker <> blocked)
);
create index on public.blocks (blocked);

create table public.reports (
  id uuid primary key default gen_random_uuid(),
  post uuid not null references public.posts on delete cascade,
  reporter uuid not null default auth.uid() references public.profiles on delete cascade,
  reason text not null check (char_length(reason) between 1 and 200),
  handled boolean not null default false,
  created_at timestamptz not null default now(),
  unique (post, reporter)
);

-- Helpers. They read past row security, so they live outside the public API.

create function private.is_moderator() returns boolean language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.profiles where id = auth.uid() and moderator and not banned) $$;

create function private.can_write() returns boolean language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.profiles where id = auth.uid() and not banned) $$;

create function private.visible(person uuid) returns boolean language sql stable security definer set search_path = '' as
$$ select person = auth.uid() or private.is_moderator() or not (
     exists (select 1 from public.profiles where id = person and banned)
     or exists (select 1 from public.blocks where (blocker = auth.uid() and blocked = person) or (blocker = person and blocked = auth.uid()))) $$;

create function private.can_see(p uuid) returns boolean language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.posts where id = p and private.visible(author)) $$;

create function private.slow_down() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (select count(*) from public.posts where author = new.author and created_at > now() - interval '1 minute') >= 10 then
    raise exception 'You are posting too fast. Wait a minute and try again.';
  end if;
  return new;
end $$;
create trigger slow_down before insert on public.posts for each row execute function private.slow_down();

create function private.unfollow_blocked() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from public.follows where (follower = new.blocker and followee = new.blocked) or (follower = new.blocked and followee = new.blocker);
  return new;
end $$;
create trigger unfollow_blocked after insert on public.blocks for each row execute function private.unfollow_blocked();

-- Who may touch which column. Nothing at all without signing in.

revoke all on public.profiles, public.posts, public.likes, public.follows, public.blocks, public.reports from anon, authenticated;
grant select, insert (id, handle, name, bio), update (handle, name, bio) on public.profiles to authenticated;
grant select, delete, insert (id, reply_to, body, media, media_type, width, height) on public.posts to authenticated;
grant select, delete, insert (post) on public.likes to authenticated;
grant select, delete, insert (followee) on public.follows to authenticated;
grant select, delete, insert (blocked) on public.blocks to authenticated;
grant select, insert (post, reason), update (handled) on public.reports to authenticated;
revoke all on all functions in schema private from public, anon;
grant usage on schema private to authenticated;
grant execute on all functions in schema private to authenticated;

-- Who may touch which row.

alter table public.profiles enable row level security;
alter table public.posts enable row level security;
alter table public.likes enable row level security;
alter table public.follows enable row level security;
alter table public.blocks enable row level security;
alter table public.reports enable row level security;

create policy "see people" on public.profiles for select to authenticated
  using (private.visible(id) or exists (select 1 from public.blocks b where b.blocker = auth.uid() and b.blocked = id));
create policy "make own profile" on public.profiles for insert to authenticated with check (id = auth.uid());
create policy "edit own profile" on public.profiles for update to authenticated using (id = auth.uid() and not banned) with check (id = auth.uid());

create policy "see posts" on public.posts for select to authenticated using (private.visible(author));
create policy "write posts" on public.posts for insert to authenticated with check (
  author = auth.uid() and private.can_write()
  and (reply_to is null or private.can_see(reply_to))
  and (media is null or starts_with(media, auth.uid()::text || '/')));
create policy "delete posts" on public.posts for delete to authenticated using (author = auth.uid() or private.is_moderator());

create policy "see likes" on public.likes for select to authenticated using (true);
create policy "like" on public.likes for insert to authenticated with check (person = auth.uid() and private.can_write() and private.can_see(post));
create policy "unlike" on public.likes for delete to authenticated using (person = auth.uid());

create policy "see follows" on public.follows for select to authenticated using (true);
create policy "follow" on public.follows for insert to authenticated with check (follower = auth.uid() and private.can_write() and private.visible(followee));
create policy "unfollow" on public.follows for delete to authenticated using (follower = auth.uid());

create policy "see own blocks" on public.blocks for select to authenticated using (blocker = auth.uid());
create policy "block" on public.blocks for insert to authenticated with check (blocker = auth.uid());
create policy "unblock" on public.blocks for delete to authenticated using (blocker = auth.uid());

create policy "report" on public.reports for insert to authenticated with check (reporter = auth.uid() and private.can_see(post));
create policy "read reports" on public.reports for select to authenticated using (private.is_moderator());
create policy "close reports" on public.reports for update to authenticated using (private.is_moderator()) with check (private.is_moderator());

-- What the app reads. security_invoker keeps the rules above in force.

create view public.feed with (security_invoker = true) as
  select p.id, p.author, p.reply_to, p.body, p.media, p.media_type, p.width, p.height, p.created_at,
    extract(epoch from p.created_at)::float8 as at, a.handle, a.name,
    (select count(*) from public.likes l where l.post = p.id) as likes,
    (select count(*) from public.posts r where r.reply_to = p.id) as replies,
    exists (select 1 from public.likes l where l.post = p.id and l.person = auth.uid()) as liked,
    exists (select 1 from public.follows f where f.follower = auth.uid() and f.followee = p.author) as following
  from public.posts p join public.profiles a on a.id = p.author;

create view public.people with (security_invoker = true) as
  select p.id, p.handle, p.name, p.bio, p.moderator, p.banned,
    (select count(*) from public.follows f where f.followee = p.id) as followers,
    (select count(*) from public.follows f where f.follower = p.id) as following,
    exists (select 1 from public.follows f where f.follower = auth.uid() and f.followee = p.id) as followed,
    exists (select 1 from public.blocks b where b.blocker = auth.uid() and b.blocked = p.id) as blocked
  from public.profiles p;

revoke all on public.feed, public.people from anon, authenticated;
grant select on public.feed, public.people to authenticated;

create function public.ban(person uuid, banned boolean) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_moderator() then raise exception 'Only moderators can do that.' using errcode = '42501'; end if;
  update public.profiles p set banned = ban.banned where p.id = ban.person and not p.moderator;
end $$;

create function public.delete_account() returns void language sql security definer set search_path = '' as
$$ delete from auth.users where id = auth.uid() $$;

revoke all on function public.ban(uuid, boolean), public.delete_account() from public, anon;
grant execute on function public.ban(uuid, boolean), public.delete_account() to authenticated;

-- Pictures and videos. Links are public but contain a random name; only the owner can add to their folder.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('media', 'media', true, 52428800, array['image/jpeg', 'video/mp4']);
create policy "add own media" on storage.objects for insert to authenticated
  with check (bucket_id = 'media' and (storage.foldername(name))[1] = auth.uid()::text and private.can_write());
create policy "list own media" on storage.objects for select to authenticated
  using (bucket_id = 'media' and ((storage.foldername(name))[1] = auth.uid()::text or private.is_moderator()));
create policy "delete media" on storage.objects for delete to authenticated
  using (bucket_id = 'media' and ((storage.foldername(name))[1] = auth.uid()::text or private.is_moderator()));
