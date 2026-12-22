create table shops(
 id uuid primary key default gen_random_uuid(),
 owner uuid not null unique default auth.uid() references auth.users on delete cascade,
 slug text not null unique check (slug ~ '^[a-z0-9-]{3,30}$'),
 name text not null check (length(name) between 2 and 40),
 open boolean not null default true,
 mins int not null default 20 check (mins between 5 and 90),
 tz text not null default 'Africa/Algiers',
 paid_until date not null default current_date + 14);
create table tickets(
 id uuid primary key default gen_random_uuid(),
 shop_id uuid not null references shops on delete cascade,
 name text not null check (length(name) between 1 and 30),
 phone text check (length(phone) <= 20),
 seat int not null check (seat between 0 and 7),
 status text not null default 'waiting' check (status in ('waiting','serving','done','cancelled')),
 day date not null,
 created_at timestamptz not null default now());
create unique index one_seat on tickets(shop_id,day,seat) where status='waiting';
create unique index one_phone on tickets(shop_id,day,phone) where status in ('waiting','serving');

alter table shops enable row level security;
alter table tickets enable row level security;
revoke all on shops, tickets from anon, authenticated;
grant select on shops, tickets to authenticated;
grant insert(slug,name), update(name,open,mins) on shops to authenticated;
grant update(status) on tickets to authenticated;
create policy own_shop on shops for all to authenticated using (owner=auth.uid()) with check (owner=auth.uid());
create policy own_tickets on tickets for all to authenticated
 using (shop_id in (select id from shops where owner=auth.uid()));

create function shop_state(p_slug text, p_ticket uuid default null) returns json
language plpgsql security definer set search_path=public as $$
declare s shops; d date; m tickets;
begin
 select * into s from shops where slug=p_slug; if not found then return null; end if;
 d := (now() at time zone s.tz)::date;
 select * into m from tickets where id=p_ticket and shop_id=s.id and day=d;
 return json_build_object('name',s.name,'open',s.open and s.paid_until>=d,'mins',s.mins,
  'done',(select count(*) from tickets where shop_id=s.id and day=d and status='done'),
  'serving',(select count(*) from tickets where shop_id=s.id and day=d and status='serving'),
  'seats',(select coalesce(json_agg(seat),'[]') from tickets where shop_id=s.id and day=d and status='waiting'),
  'mine',case when m.id is null then null else json_build_object('status',m.status,'seat',m.seat,
   'ahead',(select count(*) from tickets where shop_id=s.id and day=d and (status='serving' or (status='waiting' and created_at<m.created_at)))) end);
end $$;

create function book(p_slug text, p_name text, p_phone text, p_seat int) returns uuid
language plpgsql security definer set search_path=public as $$
declare s shops; d date; t uuid; boss boolean;
begin
 select * into s from shops where slug=p_slug; if not found then raise 'no shop'; end if;
 d := (now() at time zone s.tz)::date; boss := coalesce(s.owner=auth.uid(),false);
 if not s.open or s.paid_until<d then raise 'closed'; end if;
 if not boss and coalesce(p_phone,'') !~ '^\+?[0-9]{9,15}$' then raise 'bad phone'; end if;
 insert into tickets(shop_id,name,phone,seat,day) values(s.id,trim(p_name),nullif(p_phone,''),p_seat,d) returning id into t;
 return t;
end $$;

create function cancel_ticket(p_ticket uuid) returns void
language sql security definer set search_path=public as $$
 update tickets set status='cancelled' where id=p_ticket and status='waiting' $$;

create function call_next() returns void
language plpgsql security definer set search_path=public as $$
declare s shops; d date;
begin
 select * into s from shops where owner=auth.uid() for update; if not found then raise 'no shop'; end if;
 d := (now() at time zone s.tz)::date;
 update tickets set status='done' where shop_id=s.id and day=d and status='serving';
 update tickets set status='serving' where id=(select id from tickets where shop_id=s.id and day=d and status='waiting' order by created_at limit 1);
end $$;
