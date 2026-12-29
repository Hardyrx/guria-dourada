-- Etapa 10: a profissional pode encaixar cliente em horário ocupado, depois de confirmar o aviso.
-- Pode rodar mais de uma vez. O app antigo continua funcionando (p_encaixe tem padrão false).
begin;

drop function if exists public.agendar_pela_equipe(text, text, text, text, text, text[]);

create or replace function public.agendar_pela_equipe(
  p_cli text, p_nome text, p_tel text, p_data text, p_hora text, p_servs text[], p_encaixe boolean default false) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_prof  text := public.meu_prof();
  v_agora timestamp := now() at time zone 'America/Sao_Paulo';
  v_hoje  text := to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD');
  v_tel   text := regexp_replace(coalesce(p_tel, ''), '\D', '', 'g');
  v_cfg jsonb; v_abre int; v_fecha int; v_ini int; v_dur int; v_min int; n int;
  v_cli text; v_cnome text; v_ctel text; v_id text; v_primeiro text; s record;
begin
  if v_prof is null then raise exception 'Sem permissão.'; end if;
  if coalesce(p_data, '') !~ '^\d{4}-\d{2}-\d{2}$' or coalesce(p_hora, '') !~ '^\d{2}:\d{2}$' then raise exception 'Escolha dia e horário.'; end if;
  if p_data < v_hoje or p_data::date > v_hoje::date + 60 then raise exception 'Data fora do período da agenda.'; end if;
  if coalesce(array_length(p_servs, 1), 0) not between 1 and 6 then raise exception 'Escolha de 1 a 6 serviços.'; end if;

  perform pg_advisory_xact_lock(hashtext('agenda:' || p_data));

  select dados into v_cfg from public.registros where tipo = 'config' limit 1;
  if jsonb_typeof(v_cfg->'fechado') = 'array'
     and (v_cfg->'fechado') @> to_jsonb(extract(dow from p_data::date)::int) then
    raise exception 'O salão não abre neste dia.'; end if;
  v_abre := public.hm_min(v_cfg->>'abre'); v_fecha := public.hm_min(v_cfg->>'fecha'); v_ini := public.hm_min(p_hora);

  select count(*), sum(coalesce(nullif(dados->>'dur', '')::int, 60)) into n, v_dur
  from public.registros where tipo = 'servicos' and id = any (p_servs);
  if n <> array_length(p_servs, 1) then raise exception 'Serviço não encontrado. Atualize a página.'; end if;
  if v_abre is null or v_ini < v_abre or v_ini + v_dur > v_fecha then raise exception 'Horário fora do funcionamento do salão.'; end if;
  if p_data = v_hoje and v_ini <= extract(hour from v_agora) * 60 + extract(minute from v_agora) then raise exception 'Esse horário já passou.'; end if;

  -- bloqueio sempre vale; atendimento marcado só passa quando ela confirmou o encaixe
  if exists (
    select 1 from public.registros b
    where b.tipo = 'ags' and b.dados->>'prof' = v_prof and b.dados->>'data' = p_data
      and b.dados->>'status' = 'bloqueado'
      and v_ini < public.hm_min(b.dados->>'hora') + coalesce(nullif(b.dados->>'dur', '')::int, 60)
      and public.hm_min(b.dados->>'hora') < v_ini + v_dur
  ) then raise exception 'Esse horário está bloqueado. Desbloqueie antes de agendar.'; end if;
  if not coalesce(p_encaixe, false) and exists (
    select 1 from public.registros b
    where b.tipo = 'ags' and b.dados->>'prof' = v_prof and b.dados->>'data' = p_data
      and coalesce(b.dados->>'status', '') not in ('cancelado', 'recusado', 'bloqueado')
      and v_ini < public.hm_min(b.dados->>'hora') + coalesce(nullif(b.dados->>'dur', '')::int, 60)
      and public.hm_min(b.dados->>'hora') < v_ini + v_dur
  ) then raise exception 'Você já tem atendimento nesse horário. Escolha outro ou confirme o encaixe.'; end if;

  -- cliente: a escolhida na busca, ou nova (reaproveita se o telefone já existe)
  if coalesce(p_cli, '') <> '' then
    select id, dados->>'nome', dados->>'tel' into v_cli, v_cnome, v_ctel from public.registros where tipo = 'clientes' and id = p_cli;
    if v_cli is null then raise exception 'Cliente não encontrada. Busque de novo.'; end if;
  else
    if length(trim(coalesce(p_nome, ''))) not between 2 and 80 then raise exception 'Digite o nome da cliente.'; end if;
    if length(v_tel) not between 10 and 13 then raise exception 'Digite um WhatsApp válido para a cliente.'; end if;
    select id, dados->>'nome', dados->>'tel' into v_cli, v_cnome, v_ctel from public.registros
    where tipo = 'clientes' and regexp_replace(coalesce(dados->>'tel', ''), '\D', '', 'g') = v_tel limit 1;
    if v_cli is null then
      v_cli := substr(md5(random()::text || clock_timestamp()::text), 1, 7);
      v_cnome := trim(p_nome); v_ctel := p_tel;
      insert into public.registros (tipo, id, dados) values ('clientes', v_cli,
        jsonb_build_object('id', v_cli, 'nome', v_cnome, 'tel', v_ctel, 'niver', '', 'obs', ''));
    end if;
  end if;

  v_min := v_ini;
  for s in
    select r.id, coalesce(nullif(r.dados->>'dur', '')::int, 60) as dur
    from unnest(p_servs) with ordinality u(sid, ord)
    join public.registros r on r.tipo = 'servicos' and r.id = u.sid
    order by u.ord
  loop
    v_id := substr(md5(random()::text || clock_timestamp()::text), 1, 7);
    v_primeiro := coalesce(v_primeiro, v_id);
    insert into public.registros (tipo, id, dados) values ('ags', v_id, jsonb_build_object(
      'id', v_id, 'data', p_data,
      'hora', lpad((v_min / 60)::text, 2, '0') || ':' || lpad((v_min % 60)::text, 2, '0'),
      'prof', v_prof, 'cli', v_cli, 'serv', s.id, 'dur', s.dur, 'status', 'agendado',
      'obs', 'Agendado pela profissional'));
    v_min := v_min + s.dur;
  end loop;

  return jsonb_build_object('id', v_primeiro, 'cliente', v_cnome, 'tel', v_ctel);
end;
$$;

revoke all on function public.agendar_pela_equipe(text, text, text, text, text, text[], boolean) from public, anon;
grant execute on function public.agendar_pela_equipe(text, text, text, text, text, text[], boolean) to authenticated;

commit;

notify pgrst, 'reload schema';
