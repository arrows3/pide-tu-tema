create table public.pedidos_config(id int primary key check(id=1), dj_hash text not null);
create table public.pedidos_sesion(
  id bigint generated always as identity primary key, abierta boolean not null default true,
  ahora jsonb not null default '{"t":"","a":"","g":-1}', antes jsonb, ronda int not null default 1,
  rev bigint not null default 1, creada timestamptz not null default now());
create table public.pedidos_cancion(
  id bigint generated always as identity primary key, sesion bigint not null references public.pedidos_sesion on delete cascade,
  t text not null check(char_length(t) between 1 and 80), a text not null default '' check(char_length(a)<=80),
  g smallint not null default -1, persona uuid not null, st text not null default 'on' check(st in('on','next','off')),
  creada timestamptz not null default now());
create index on public.pedidos_cancion(sesion);
create table public.pedidos_voto(cancion bigint references public.pedidos_cancion on delete cascade, persona uuid, v smallint not null check(v in(-1,1)), primary key(cancion,persona));
create table public.pedidos_voto_genero(sesion bigint references public.pedidos_sesion on delete cascade, ronda int, persona uuid, g smallint not null check(g between 0 and 9), primary key(sesion,ronda,persona));
alter table public.pedidos_config enable row level security;
alter table public.pedidos_sesion enable row level security;
alter table public.pedidos_cancion enable row level security;
alter table public.pedidos_voto enable row level security;
alter table public.pedidos_voto_genero enable row level security;
revoke all on public.pedidos_config,public.pedidos_sesion,public.pedidos_cancion,public.pedidos_voto,public.pedidos_voto_genero from anon,authenticated;
insert into public.pedidos_config values(1,'HASH_SHA256_DE_LA_CLAVE');
insert into public.pedidos_sesion default values;

create function public.pedidos_estado(p_persona uuid,p_rev bigint default 0,p_sesion bigint default 0) returns jsonb language plpgsql security definer set search_path='' as $$
declare s public.pedidos_sesion;
begin
  select * into s from public.pedidos_sesion order by id desc limit 1;
  if s.rev=p_rev and s.id=p_sesion then return jsonb_build_object('igual',true); end if;
  return jsonb_build_object('id',s.id,'rev',s.rev,'open',s.abierta,'now',s.ahora,'ronda',s.ronda,
    'songs',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'t',c.t,'a',c.a,'g',c.g,'st',c.st,
      'up',coalesce(v.up,0),'down',coalesce(v.dn,0),'my',coalesce(v.my,0)) order by c.id)
      from public.pedidos_cancion c left join lateral(select count(*) filter(where x.v=1) up,count(*) filter(where x.v=-1) dn,
        max(x.v) filter(where x.persona=p_persona) my from public.pedidos_voto x where x.cancion=c.id) v on true
      where c.sesion=s.id and c.st<>'off'),'[]'),
    'gv',(select jsonb_agg(coalesce(n.n,0) order by i) from generate_series(0,9) i left join
      (select g,count(*) n from public.pedidos_voto_genero where sesion=s.id and ronda=s.ronda group by g) n on n.g=i),
    'myg',coalesce((select g from public.pedidos_voto_genero where sesion=s.id and ronda=s.ronda and persona=p_persona),-1));
end $$;

create function public.pedidos_pedir(p_persona uuid,p_t text,p_a text,p_g int) returns jsonb language plpgsql security definer set search_path='' as $$
declare s public.pedidos_sesion; tt text:=left(btrim(regexp_replace(p_t,'\s+',' ','g')),80); aa text:=left(btrim(coalesce(p_a,'')),80); c bigint; r text:='nuevo';
begin
  if p_persona is null or char_length(coalesce(tt,''))<2 then raise exception 'invalido'; end if;
  select * into s from public.pedidos_sesion order by id desc limit 1 for update;
  if not s.abierta then return public.pedidos_estado(p_persona)||'{"res":"pausa"}'; end if;
  select id into c from public.pedidos_cancion where sesion=s.id and st<>'off' and lower(t)=lower(tt) and (aa='' or a='' or lower(a)=lower(aa)) limit 1;
  if c is not null then r:='repetido';
  else
    if (select count(*) from public.pedidos_cancion where sesion=s.id and persona=p_persona and creada>now()-interval '45 minutes')>=3 then return public.pedidos_estado(p_persona)||'{"res":"limite"}'; end if;
    if (select count(*) from public.pedidos_cancion where sesion=s.id and st<>'off')>=120 then return public.pedidos_estado(p_persona)||'{"res":"lleno"}'; end if;
    insert into public.pedidos_cancion(sesion,t,a,g,persona) values(s.id,tt,aa,case when p_g between 0 and 11 then p_g else -1 end,p_persona) returning id into c;
  end if;
  insert into public.pedidos_voto values(c,p_persona,1) on conflict(cancion,persona) do update set v=1;
  update public.pedidos_sesion set rev=rev+1 where id=s.id;
  return public.pedidos_estado(p_persona)||jsonb_build_object('res',r,'cancion',c);
end $$;

create function public.pedidos_votar(p_persona uuid,p_id bigint,p_v int) returns jsonb language plpgsql security definer set search_path='' as $$
declare k bigint;
begin
  if p_persona is null or p_v not in(-1,0,1) then raise exception 'invalido'; end if;
  select max(id) into k from public.pedidos_sesion;
  if exists(select 1 from public.pedidos_cancion where id=p_id and sesion=k and st<>'off') then
    if p_v=0 then delete from public.pedidos_voto where cancion=p_id and persona=p_persona;
    else insert into public.pedidos_voto values(p_id,p_persona,p_v) on conflict(cancion,persona) do update set v=excluded.v; end if;
    update public.pedidos_sesion set rev=rev+1 where id=k;
  end if;
  return public.pedidos_estado(p_persona);
end $$;

create function public.pedidos_genero(p_persona uuid,p_g int) returns jsonb language plpgsql security definer set search_path='' as $$
declare s public.pedidos_sesion;
begin
  if p_persona is null or p_g not between -1 and 9 then raise exception 'invalido'; end if;
  select * into s from public.pedidos_sesion order by id desc limit 1 for update;
  if p_g=-1 then delete from public.pedidos_voto_genero where sesion=s.id and ronda=s.ronda and persona=p_persona;
  else insert into public.pedidos_voto_genero values(s.id,s.ronda,p_persona,p_g) on conflict(sesion,ronda,persona) do update set g=excluded.g; end if;
  update public.pedidos_sesion set rev=rev+1 where id=s.id;
  return public.pedidos_estado(p_persona);
end $$;

create function public.pedidos_dj(p_persona uuid,p_clave text,p_accion text,p_id bigint default null,p_g int default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare s public.pedidos_sesion;
begin
  if not exists(select 1 from public.pedidos_config where dj_hash=encode(sha256(convert_to(coalesce(p_clave,''),'UTF8')),'hex')) then
    return '{"res":"clave"}'; end if;
  select * into s from public.pedidos_sesion order by id desc limit 1 for update;
  if p_accion in('next','on','off') then update public.pedidos_cancion set st=p_accion where id=p_id and sesion=s.id;
  elsif p_accion='play' then
    update public.pedidos_sesion set antes=s.ahora,ahora=(select jsonb_build_object('t',t,'a',a,'g',case when g between 0 and 9 then g else (s.ahora->>'g')::int end) from public.pedidos_cancion where id=p_id and sesion=s.id)
      where id=s.id and exists(select 1 from public.pedidos_cancion where id=p_id and sesion=s.id);
    update public.pedidos_cancion set st='off' where id=p_id and sesion=s.id;
  elsif p_accion='genero' and p_g between 0 and 9 then
    update public.pedidos_sesion set antes=s.ahora,ahora=jsonb_build_object('t','','a','','g',p_g),ronda=ronda+1 where id=s.id;
  elsif p_accion='volver' then
    if p_id is not null then update public.pedidos_cancion set st='on' where id=p_id and sesion=s.id;
    else update public.pedidos_sesion set ronda=greatest(1,ronda-1) where id=s.id; end if;
    update public.pedidos_sesion set ahora=coalesce(antes,ahora),antes=null where id=s.id;
  elsif p_accion='pausa' then update public.pedidos_sesion set abierta=false where id=s.id;
  elsif p_accion='abre' then update public.pedidos_sesion set abierta=true where id=s.id;
  elsif p_accion='nueva' then insert into public.pedidos_sesion default values;
  elsif p_accion<>'entrar' then raise exception 'accion'; end if;
  update public.pedidos_sesion set rev=rev+1 where id=(select max(id) from public.pedidos_sesion);
  return public.pedidos_estado(p_persona);
end $$;
revoke all on function public.pedidos_estado(uuid,bigint,bigint),public.pedidos_pedir(uuid,text,text,int),public.pedidos_votar(uuid,bigint,int),public.pedidos_genero(uuid,int),public.pedidos_dj(uuid,text,text,bigint,int) from public;
grant execute on function public.pedidos_estado(uuid,bigint,bigint),public.pedidos_pedir(uuid,text,text,int),public.pedidos_votar(uuid,bigint,int),public.pedidos_genero(uuid,int),public.pedidos_dj(uuid,text,text,bigint,int) to anon,authenticated;

-- Lo que Juanes ya tocó en la noche actual. Solo se lee y se cambia con la clave de cabina.
create table public.pedidos_tocada(
  id bigint generated always as identity primary key, sesion bigint not null references public.pedidos_sesion on delete cascade,
  t text not null check(char_length(t) between 1 and 200), a text not null default '' check(char_length(a)<=200), creada timestamptz not null default now());
create index on public.pedidos_tocada(sesion);
alter table public.pedidos_tocada enable row level security;
revoke all on public.pedidos_tocada from anon,authenticated;
create function public.pedidos_tocadas(p_persona uuid,p_clave text,p_accion text default 'ver',p_t text default '',p_a text default '',p_id bigint default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare k bigint; n bigint;
begin
  if not exists(select 1 from public.pedidos_config where dj_hash=encode(sha256(convert_to(coalesce(p_clave,''),'UTF8')),'hex')) then
    return '{"res":"clave"}'; end if;
  select max(id) into k from public.pedidos_sesion;
  if p_accion='si' and char_length(btrim(coalesce(p_t,'')))>0 then
    insert into public.pedidos_tocada(sesion,t,a) values(k,left(btrim(p_t),200),left(btrim(coalesce(p_a,'')),200)) returning id into n;
  elsif p_accion='no' then delete from public.pedidos_tocada where id=p_id and sesion=k;
  elsif p_accion<>'ver' then raise exception 'accion'; end if;
  return jsonb_build_object('id',n,'l',coalesce((select jsonb_agg(jsonb_build_object('id',id,'t',t,'a',a) order by id) from public.pedidos_tocada where sesion=k),'[]'));
end $$;
revoke all on function public.pedidos_tocadas(uuid,text,text,text,text,bigint) from public;
grant execute on function public.pedidos_tocadas(uuid,text,text,text,text,bigint) to anon,authenticated;
