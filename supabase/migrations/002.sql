begin;
alter table santa.events drop constraint events_status_check;
alter table santa.events add constraint events_status_check check(status in ('draft','open','paused','closed'));
alter table santa.children add column age numeric, add column gender text;
alter table santa.children add constraint valid_age check(age between 0 and 120), add constraint valid_gender check(gender in ('Boy','Girl','Male','Female','Other','Not specified'));
alter table santa.children add constraint nonempty_name check(length(trim(name)) between 1 and 120);
alter table santa.families add constraint nonempty_label check(length(trim(label)) between 1 and 120);
create function santa.import_child(f uuid, child jsonb) returns void language plpgsql set search_path='' as $$
declare raw text; parts text[]; begin
if jsonb_typeof(child)='object' then insert into santa.children(family_id,name,age,gender) values(f,trim(child->>'name'),(child->>'age')::numeric,child->>'gender');
else raw:=trim(child#>>'{}'); parts:=regexp_match(raw, '^(.+) \(([0-9]+(?:\.[0-9]+)?) years? - (Boy|Girl|Male|Female|Other|Not specified)\)$');
if parts is null then insert into santa.children(family_id,name) values(f,raw); else insert into santa.children(family_id,name,age,gender) values(f,parts[1],parts[2]::numeric,parts[3]); end if; end if; end $$;
update santa.children set name=(regexp_match(name, '^(.+) \(([0-9]+(?:\.[0-9]+)?) years? - (Boy|Girl|Male|Female|Other|Not specified)\)$'))[1], age=((regexp_match(name, '^(.+) \(([0-9]+(?:\.[0-9]+)?) years? - (Boy|Girl|Male|Female|Other|Not specified)\)$'))[2])::numeric, gender=(regexp_match(name, '^(.+) \(([0-9]+(?:\.[0-9]+)?) years? - (Boy|Girl|Male|Female|Other|Not specified)\)$'))[3] where name ~ '^(.+) \(([0-9]+(?:\.[0-9]+)?) years? - (Boy|Girl|Male|Female|Other|Not specified)\)$';
create or replace function public.santa_events() returns jsonb language sql security definer set search_path='' as $$ select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'budget',budget,'status',status)), '[]') from santa.events where status in ('open','paused','closed') $$;
create or replace function public.santa_families(e uuid) returns jsonb language sql security definer set search_path='' as $$ select coalesce(jsonb_agg(jsonb_build_object('id',f.id,'label',f.label) order by f.label),'[]') from santa.families f join santa.events a on a.id=f.event_id where f.event_id=e and a.status in ('open','paused','closed') $$;
create or replace function public.santa_login(f uuid,p text) returns jsonb language plpgsql security definer set search_path='' as $$ declare h text; a santa.attempts%rowtype; t uuid; begin
select a.pin_hash into h from santa.families a join santa.events e on e.id=a.event_id where a.id=f and e.status in ('open','paused','closed'); if h is null then return jsonb_build_object('error','Invalid login'); end if;
insert into santa.attempts(family_id) values(f) on conflict do nothing; select * into a from santa.attempts where family_id=f for update;
if a.window_start<now()-interval '15 minutes' then update santa.attempts set attempts=0,window_start=now() where family_id=f; a.attempts:=0; end if;
if a.attempts>=8 then return jsonb_build_object('error','Too many attempts. Try again in 15 minutes.'); end if;
if p is null or length(p)>64 or extensions.crypt(p,h)<>h then update santa.attempts set attempts=attempts+1 where family_id=f; return jsonb_build_object('error','Invalid PIN'); end if;
update santa.attempts set attempts=0 where family_id=f; delete from santa.sessions where family_id=f and expires<=now(); insert into santa.sessions(family_id) values(f) returning token into t; return jsonb_build_object('token',t); end $$;
create or replace function public.santa_board(t uuid, chosen int[] default '{}') returns jsonb language plpgsql security definer set search_path='' as $$ declare f uuid:=santa.family_for(t); e uuid; q int; r jsonb; begin
if f is null then raise exception 'Session expired'; end if; select event_id into e from santa.families where id=f; select count(*) into q from santa.children where family_id=f;
select coalesce(jsonb_agg(jsonb_build_object('number',c.number,'name',c.name,'age',c.age,'gender',c.gender) order by c.number),'[]') into r from santa.children c where c.recipient_family=f;
return jsonb_build_object('budget',(select budget from santa.events where id=e),'quota',q,'results',r,'status',(select status from santa.events where id=e),'numbers',(select coalesce(jsonb_agg(jsonb_build_object('number',c.number,'available',c.recipient_family is null and c.family_id<>f and (c.number=any(chosen) or (cardinality(chosen)<q and santa.feasible(e,f,array_append(chosen,c.number))))) order by c.number),'[]') from santa.children c join santa.families a on a.id=c.family_id where a.event_id=e and c.number is not null)); end $$;
create or replace function public.santa_admin(action text, payload jsonb default '{}') returns jsonb language plpgsql security definer set search_path='' as $$ declare e uuid; f uuid; st text; item jsonb; child jsonb; pin text; outp jsonb; cid uuid; begin
if not santa.is_admin() then raise exception 'Unauthorized'; end if;
if action='list' then return (select coalesce(jsonb_agg(to_jsonb(a) order by name),'[]') from santa.events a); end if;
if action='create' then insert into santa.events(name,budget) values(payload->>'name',payload->>'budget') returning id into e; return jsonb_build_object('id',e); end if;
e:=(payload->>'event')::uuid; select status into st from santa.events where id=e for update; if st is null then raise exception 'Unknown event'; end if;
if action='import' then if st<>'draft' then raise exception 'Only draft events can be edited'; end if; outp:='[]';
for item in select * from jsonb_array_elements(payload->'families') loop
pin:=lpad(((('x'||encode(extensions.gen_random_bytes(4),'hex'))::bit(32)::bigint)%1000000)::text,6,'0');
if length(trim(item->>'label'))=0 or jsonb_array_length(item->'children')=0 then raise exception 'Invalid family'; end if;
insert into santa.families(event_id,label,pin_hash) values(e,trim(item->>'label'),extensions.crypt(pin,extensions.gen_salt('bf',10))) returning id into f;
for child in select * from jsonb_array_elements(item->'children') loop if jsonb_typeof(child)='string' and length(trim(child#>>'{}'))=0 then raise exception 'Empty child name'; end if; perform santa.import_child(f,child); end loop;
outp:=outp||jsonb_build_array(jsonb_build_object('family',item->>'label','pin',pin)); end loop; return outp;
elsif action in ('rename_family','add_child','edit_child','remove_child','regenerate_pin') then
select id into f from santa.families where id=(payload->>'family')::uuid and event_id=e;
if f is null then raise exception 'Unknown family'; end if;
if action='rename_family' then update santa.families set label=trim(payload->>'label') where id=f;
elsif action='regenerate_pin' then
pin:=lpad(((('x'||encode(extensions.gen_random_bytes(4),'hex'))::bit(32)::bigint)%1000000)::text,6,'0');
update santa.families set pin_hash=extensions.crypt(pin,extensions.gen_salt('bf',10)) where id=f;
delete from santa.sessions where family_id=f; delete from santa.attempts where family_id=f;
return jsonb_build_array(jsonb_build_object('family',(select label from santa.families where id=f),'pin',pin));
elsif action='add_child' then if st<>'draft' then raise exception 'Only draft events can change participant counts'; end if; perform santa.import_child(f,payload->'child');
else
select id into cid from santa.children where id=(payload->>'child_id')::uuid and family_id=f;
if cid is null then raise exception 'Unknown recipient'; end if;
if action='remove_child' then if st<>'draft' then raise exception 'Only draft events can change participant counts'; end if;
if (select count(*) from santa.children where family_id=f)<=1 then raise exception 'Remove the family instead of its last recipient'; end if;
delete from santa.children where id=cid;
else update santa.children set name=trim(payload->'child'->>'name'),age=(payload->'child'->>'age')::numeric,gender=payload->'child'->>'gender' where id=cid; end if;
end if;
elsif action='pause' then if st<>'open' then raise exception 'Draw is not open'; end if; update santa.events set status='paused' where id=e;
elsif action='resume' then if st<>'paused' then raise exception 'Draw is not paused'; end if; update santa.events set status='open' where id=e;
elsif action='budget' then if st<>'draft' then raise exception 'Budget can only change in draft'; end if; update santa.events set budget=trim(payload->>'budget') where id=e;
elsif action='remove' then if st<>'draft' then raise exception 'Only draft events can be edited'; end if; delete from santa.families where id=(payload->>'family')::uuid and event_id=e;
elsif action='open' then if st<>'draft' then raise exception 'Only draft events can be opened'; end if; if not exists(select 1 from santa.families where event_id=e) or not santa.feasible(e,null,'{}') then raise exception 'Impossible draw: check family sizes'; end if;
with shuffled as(select c.id,row_number() over(order by random()) as n from santa.children c join santa.families a on a.id=c.family_id where a.event_id=e) update santa.children c set number=s.n from shuffled s where c.id=s.id; update santa.events set status='open' where id=e;
elsif action='close' then update santa.events set status='closed' where id=e and status in ('open','paused');
elsif action='reset' then update santa.children c set number=null,recipient_family=null from santa.families a where a.id=c.family_id and a.event_id=e; delete from santa.sessions where family_id in(select id from santa.families where event_id=e); update santa.events set status='draft' where id=e;
elsif action='delete' then update santa.children set recipient_family=null where family_id in(select id from santa.families where event_id=e); delete from santa.events where id=e;
elsif action='detail' then return jsonb_build_object('families',(select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'label',a.label,'children',(select jsonb_agg(jsonb_build_object('id',id,'name',name,'age',age,'gender',gender) order by name) from santa.children where family_id=a.id),'assigned',(select count(*) from santa.children where recipient_family=a.id)) order by a.label),'[]') from santa.families a where a.event_id=e),'assignments',(select coalesce(jsonb_agg(jsonb_build_object('number',c.number,'child',c.name,'age',c.age,'gender',c.gender,'receiving_family',a.label,'giving_family',g.label) order by c.number),'[]') from santa.children c join santa.families a on a.id=c.family_id left join santa.families g on g.id=c.recipient_family where a.event_id=e));
else raise exception 'Unknown action'; end if; return '{}'::jsonb; end $$;

commit;
