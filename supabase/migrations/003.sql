BEGIN;
create or replace function public.santa_login(f uuid,p text) returns jsonb language plpgsql security definer set search_path='' as $$ declare h text; v_attempt santa.attempts%rowtype; t uuid; begin
select a.pin_hash into h from santa.families a join santa.events e on e.id=a.event_id where a.id=f and e.status in ('open','paused','closed'); if h is null then return jsonb_build_object('error','Invalid login'); end if;
insert into santa.attempts(family_id) values(f) on conflict do nothing; select * into v_attempt from santa.attempts where family_id=f for update;
if v_attempt.window_start<now()-interval '15 minutes' then update santa.attempts set attempts=0,window_start=now() where family_id=f; v_attempt.attempts:=0; end if;
if v_attempt.attempts>=8 then return jsonb_build_object('error','Too many attempts. Try again in 15 minutes.'); end if;
if p is null or length(p)>64 or extensions.crypt(p,h)<>h then update santa.attempts set attempts=attempts+1 where family_id=f; return jsonb_build_object('error','Invalid PIN'); end if;
update santa.attempts set attempts=0 where family_id=f; delete from santa.sessions where family_id=f and expires<=now(); insert into santa.sessions(family_id) values(f) returning token into t; return jsonb_build_object('token',t); end $$;
COMMIT;
