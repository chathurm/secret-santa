create extension if not exists pgcrypto with schema extensions;
create schema if not exists santa;
revoke all on schema santa from public;
create table santa.events(id uuid primary key default gen_random_uuid(), name text not null, budget text not null, status text not null default 'draft' check(status in ('draft','open','closed')));
create table santa.families(id uuid primary key default gen_random_uuid(), event_id uuid not null references santa.events on delete cascade, label text not null, pin_hash text not null, unique(event_id,label));
create table santa.children(id uuid primary key default gen_random_uuid(), family_id uuid not null references santa.families on delete cascade, name text not null, number int, recipient_family uuid references santa.families);
create table santa.admins(id uuid primary key references auth.users);
create table santa.sessions(token uuid primary key default gen_random_uuid(), family_id uuid not null references santa.families on delete cascade, expires timestamptz not null default now()+interval '12 hours');
create table santa.attempts(family_id uuid primary key references santa.families on delete cascade, attempts int not null default 0, window_start timestamptz not null default now());
-- All data stays in a non-exposed schema. Only narrow RPCs are exposed.
create function santa.is_admin() returns boolean language sql stable security definer set search_path='' as $$ select exists(select 1 from santa.admins where id=auth.uid()) $$;
create function santa.family_for(t uuid) returns uuid language sql stable security definer set search_path='' as $$ select family_id from santa.sessions where token=t and expires>now() $$;
-- Complete bipartite graph except same-family edges: Hall's condition reduces to
-- remaining demand[f] + remaining supply[f] <= total remaining for every family.
create function santa.feasible(e uuid, f uuid, nums int[]) returns boolean language sql stable set search_path='' as $$
with counts as (select a.id, count(c.id) filter(where c.recipient_family is null and not coalesce(c.number=any(nums),false)) as supply,
 (select count(*) from santa.children x where x.family_id=a.id)-(select count(*) from santa.children x where x.recipient_family=a.id)-case when a.id=f then cardinality(nums) else 0 end as demand
 from santa.families a left join santa.children c on c.family_id=a.id where a.event_id=e group by a.id), totals as(select sum(supply) s,sum(demand) d from counts)
select coalesce((select s=d and s>=0 and not exists(select 1 from counts where demand<0 or demand+supply>s) from totals),false) $$;
create function public.santa_events() returns jsonb language sql security definer set search_path='' as $$ select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'budget',budget,'status',status)), '[]') from santa.events where status in ('open','closed') $$;
create function public.santa_families(e uuid) returns jsonb language sql security definer set search_path='' as $$ select coalesce(jsonb_agg(jsonb_build_object('id',f.id,'label',f.label) order by f.label),'[]') from santa.families f join santa.events a on a.id=f.event_id where f.event_id=e and a.status in ('open','closed') $$;
create function public.santa_login(f uuid,p text) returns jsonb language plpgsql security definer set search_path='' as $$ declare h text; a santa.attempts%rowtype; t uuid; begin
select a.pin_hash into h from santa.families a join santa.events e on e.id=a.event_id where a.id=f and e.status in ('open','closed'); if h is null then return jsonb_build_object('error','Invalid login'); end if;
insert into santa.attempts(family_id) values(f) on conflict do nothing; select * into a from santa.attempts where family_id=f for update;
if a.window_start<now()-interval '15 minutes' then update santa.attempts set attempts=0,window_start=now() where family_id=f; a.attempts:=0; end if;
if a.attempts>=8 then return jsonb_build_object('error','Too many attempts. Try again in 15 minutes.'); end if;
if p is null or length(p)>64 or extensions.crypt(p,h)<>h then update santa.attempts set attempts=attempts+1 where family_id=f; return jsonb_build_object('error','Invalid PIN'); end if;
update santa.attempts set attempts=0 where family_id=f; delete from santa.sessions where family_id=f and expires<=now(); insert into santa.sessions(family_id) values(f) returning token into t; return jsonb_build_object('token',t); end $$;
create function public.santa_board(t uuid, chosen int[] default '{}') returns jsonb language plpgsql security definer set search_path='' as $$ declare f uuid:=santa.family_for(t); e uuid; q int; r jsonb; begin
if f is null then raise exception 'Session expired'; end if; select event_id into e from santa.families where id=f; select count(*) into q from santa.children where family_id=f;
select coalesce(jsonb_agg(jsonb_build_object('number',c.number,'name',c.name) order by c.number),'[]') into r from santa.children c where c.recipient_family=f;
return jsonb_build_object('quota',q,'results',r,'status',(select status from santa.events where id=e),'numbers',(select coalesce(jsonb_agg(jsonb_build_object('number',c.number,'available',c.recipient_family is null and c.family_id<>f and (c.number=any(chosen) or (cardinality(chosen)<q and santa.feasible(e,f,array_append(chosen,c.number))))) order by c.number),'[]') from santa.children c join santa.families a on a.id=c.family_id where a.event_id=e and c.number is not null)); end $$;
create function public.santa_confirm(t uuid, nums int[]) returns jsonb language plpgsql security definer set search_path='' as $$ declare f uuid:=santa.family_for(t); e uuid; q int; n int; st text; begin
if f is null then raise exception 'Session expired'; end if; select event_id into e from santa.families where id=f; select status into st from santa.events where id=e for update;
if exists(select 1 from santa.children where recipient_family=f) then return public.santa_board(t); end if;
if st<>'open' then raise exception 'Draw is closed'; end if; select count(*) into q from santa.children where family_id=f;
select count(*) into n from santa.children c join santa.families a on a.id=c.family_id where a.event_id=e and c.number=any(nums) and c.family_id<>f and c.recipient_family is null;
if nums is null or cardinality(nums)<>q or n<>q or not santa.feasible(e,f,nums) then raise exception 'Selection no longer available. Refresh and try again.'; end if;
update santa.children c set recipient_family=f from santa.families a where a.id=c.family_id and a.event_id=e and c.number=any(nums); return public.santa_board(t); end $$;
create function public.santa_admin(action text, payload jsonb default '{}') returns jsonb language plpgsql security definer set search_path='' as $$ declare e uuid; f uuid; st text; item jsonb; child jsonb; pin text; outp jsonb; begin
if not santa.is_admin() then raise exception 'Unauthorized'; end if;
if action='list' then return (select coalesce(jsonb_agg(to_jsonb(a) order by name),'[]') from santa.events a); end if;
if action='create' then insert into santa.events(name,budget) values(payload->>'name',payload->>'budget') returning id into e; return jsonb_build_object('id',e); end if;
e:=(payload->>'event')::uuid; select status into st from santa.events where id=e for update; if st is null then raise exception 'Unknown event'; end if;
if action='import' then if st<>'draft' then raise exception 'Only draft events can be edited'; end if; outp:='[]';
for item in select * from jsonb_array_elements(payload->'families') loop
pin:=lpad(((('x'||encode(extensions.gen_random_bytes(4),'hex'))::bit(32)::bigint)%1000000)::text,6,'0');
if length(trim(item->>'label'))=0 or jsonb_array_length(item->'children')=0 then raise exception 'Invalid family'; end if;
insert into santa.families(event_id,label,pin_hash) values(e,trim(item->>'label'),extensions.crypt(pin,extensions.gen_salt('bf',10))) returning id into f;
for child in select * from jsonb_array_elements(item->'children') loop if length(trim(child#>>'{}'))=0 then raise exception 'Empty child name'; end if; insert into santa.children(family_id,name) values(f,trim(child#>>'{}')); end loop;
outp:=outp||jsonb_build_array(jsonb_build_object('family',item->>'label','pin',pin)); end loop; return outp;
elsif action='remove' then if st<>'draft' then raise exception 'Only draft events can be edited'; end if; delete from santa.families where id=(payload->>'family')::uuid and event_id=e;
elsif action='open' then if st<>'draft' then raise exception 'Only draft events can be opened'; end if; if not exists(select 1 from santa.families where event_id=e) or not santa.feasible(e,null,'{}') then raise exception 'Impossible draw: check family sizes'; end if;
with shuffled as(select c.id,row_number() over(order by random()) as n from santa.children c join santa.families a on a.id=c.family_id where a.event_id=e) update santa.children c set number=s.n from shuffled s where c.id=s.id; update santa.events set status='open' where id=e;
elsif action='close' then update santa.events set status='closed' where id=e and status='open';
elsif action='reset' then update santa.children c set number=null,recipient_family=null from santa.families a where a.id=c.family_id and a.event_id=e; delete from santa.sessions where family_id in(select id from santa.families where event_id=e); update santa.events set status='draft' where id=e;
elsif action='delete' then delete from santa.events where id=e;
elsif action='detail' then return jsonb_build_object('families',(select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'label',a.label,'children',(select jsonb_agg(name) from santa.children where family_id=a.id),'assigned',(select count(*) from santa.children where recipient_family=a.id)) order by a.label),'[]') from santa.families a where a.event_id=e),'assignments',(select coalesce(jsonb_agg(jsonb_build_object('number',c.number,'child',c.name,'receiving_family',a.label,'giving_family',g.label) order by c.number),'[]') from santa.children c join santa.families a on a.id=c.family_id left join santa.families g on g.id=c.recipient_family where a.event_id=e));
else raise exception 'Unknown action'; end if; return '{}'::jsonb; end $$;
revoke all on function public.santa_events(),public.santa_families(uuid),public.santa_login(uuid,text),public.santa_board(uuid,int[]),public.santa_confirm(uuid,int[]),public.santa_admin(text,jsonb) from public;
grant execute on function public.santa_events(),public.santa_families(uuid),public.santa_login(uuid,text),public.santa_board(uuid,int[]),public.santa_confirm(uuid,int[]) to anon,authenticated;
grant execute on function public.santa_admin(text,jsonb) to authenticated;
insert into santa.events(name,budget) values('Christmas 2026 – Secret Santa','CAD $20');
