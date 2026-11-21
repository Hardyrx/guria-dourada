-- Guria Dourada · Etapa 9: sinal por Pix na reserva e lembrete de confirmação no dia
-- Rode no SQL Editor do Supabase. Pode rodar mais de uma vez.
-- O sinal só aparece quando o dono liga em Cadastros > Salão (com a chave Pix) e marca os serviços que exigem sinal.

begin;

-- 1) Site: passa a saber quais serviços pedem sinal e a porcentagem
create or replace function public.agenda_publica() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'config', (select jsonb_build_object('nome', dados->'nome', 'slogan', dados->'slogan',
                 'abre', dados->'abre', 'fecha', dados->'fecha', 'intervalo', dados->'intervalo',
                 'fechado', coalesce(dados->'fechado', '[]'::jsonb),
                 'sinal', case when coalesce((dados->'sinal'->>'ativo')::boolean, false) and coalesce(dados->'sinal'->>'pix', '') <> ''
                          then jsonb_build_object('pct', dados->'sinal'->'pct') end)
               from public.registros where tipo = 'config' limit 1),
    'profs', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', dados->'nome',
                 'cor', dados->'cor', 'cadeira', dados->'cadeira', 'foto', dados->'foto'))
               from public.registros where tipo = 'profs' and dados->'ativo' = 'true'::jsonb), '[]'),
    'servicos', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', dados->'nome',
                 'preco', dados->'preco', 'dur', dados->'dur', 'sinal', coalesce(dados->'sinal', 'false'::jsonb)))
               from public.registros where tipo = 'servicos'), '[]'),
    'ocupados', coalesce((select jsonb_agg(jsonb_build_object('data', dados->'data',
                 'hora', dados->'hora', 'dur', dados->'dur', 'prof', dados->'prof'))
               from public.registros
               where tipo = 'ags'
                 and dados->>'data' >= to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD')
                 and coalesce(dados->>'status', '') not in ('cancelado', 'recusado')), '[]')
  )
$$;

-- 2) Pedido do site: guarda o valor do sinal em cada serviço que exige e devolve o total e a chave Pix
create or replace function public.solicitar_agendamento(
  p_nome text, p_tel text, p_niver text, p_data text, p_hora text, p_prof text, p_servs text[])
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_agora timestamp := now() at time zone 'America/Sao_Paulo';
  v_hoje  text := to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD');
  v_tel   text := regexp_replace(coalesce(p_tel, ''), '\D', '', 'g');
  v_cfg jsonb; v_abre int; v_fecha int; v_ini int; v_dur int; v_min int; n int;
  v_prof text; v_cli text; v_id text; v_primeiro text; s record;
  v_pct numeric; v_sinal_tot numeric := 0;
begin
  if length(trim(coalesce(p_nome, ''))) not between 2 and 80 then raise exception 'Digite seu nome.'; end if;
  if length(v_tel) not between 10 and 13 then raise exception 'Digite um WhatsApp válido.'; end if;
  if coalesce(p_data, '') !~ '^\d{4}-\d{2}-\d{2}$' or coalesce(p_hora, '') !~ '^\d{2}:\d{2}$' then
    raise exception 'Escolha dia e horário.'; end if;
  if p_data < v_hoje or p_data::date > v_hoje::date + 60 then raise exception 'Data fora do período de agendamento.'; end if;
  if coalesce(array_length(p_servs, 1), 0) not between 1 and 6 then raise exception 'Escolha de 1 a 6 serviços.'; end if;
  if coalesce(p_niver, '') !~ '^\d{4}-\d{2}-\d{2}$' then p_niver := ''; end if;

  perform pg_advisory_xact_lock(hashtext('agenda:' || p_data));

  select dados into v_cfg from public.registros where tipo = 'config' limit 1;
  if jsonb_typeof(v_cfg->'fechado') = 'array'
     and (v_cfg->'fechado') @> to_jsonb(extract(dow from p_data::date)::int) then
    raise exception 'O salão não abre neste dia. Escolha outra data.'; end if;
  v_abre := public.hm_min(v_cfg->>'abre');
  v_fecha := public.hm_min(v_cfg->>'fecha');
  -- sinal: só vale se o dono ligou e cadastrou a chave Pix
  v_pct := case when coalesce((v_cfg->'sinal'->>'ativo')::boolean, false) and coalesce(v_cfg->'sinal'->>'pix', '') <> ''
                then least(greatest(coalesce(nullif(v_cfg->'sinal'->>'pct', '')::numeric, 0), 0), 100) else 0 end;
  v_ini := public.hm_min(p_hora);

  select count(*), sum(coalesce(nullif(dados->>'dur', '')::int, 60)) into n, v_dur
  from public.registros where tipo = 'servicos' and id = any (p_servs);
  if n <> array_length(p_servs, 1) then raise exception 'Serviço não encontrado. Recarregue a página.'; end if;

  if v_abre is null or v_ini < v_abre or v_ini + v_dur > v_fecha then
    raise exception 'Horário fora do funcionamento do salão.'; end if;
  if p_data = v_hoje and v_ini <= extract(hour from v_agora) * 60 + extract(minute from v_agora) then
    raise exception 'Esse horário já passou.'; end if;

  v_prof := null;
  for v_id in
    select id from public.registros
    where tipo = 'profs' and dados->'ativo' = 'true'::jsonb
      and (coalesce(p_prof, '') = '' or id = p_prof)
    order by random()
  loop
    if not exists (
      select 1 from public.registros a
      where a.tipo = 'ags' and a.dados->>'prof' = v_id and a.dados->>'data' = p_data
        and coalesce(a.dados->>'status', '') not in ('cancelado', 'recusado')
        and v_ini < public.hm_min(a.dados->>'hora') + coalesce(nullif(a.dados->>'dur', '')::int, 60)
        and public.hm_min(a.dados->>'hora') < v_ini + v_dur
    ) then v_prof := v_id; exit; end if;
  end loop;
  if v_prof is null then raise exception 'Esse horário acabou de ser preenchido. Escolha outro.'; end if;

  select id into v_cli from public.registros
  where tipo = 'clientes' and regexp_replace(coalesce(dados->>'tel', ''), '\D', '', 'g') = v_tel
  limit 1;
  if v_cli is null then
    v_cli := substr(md5(random()::text || clock_timestamp()::text), 1, 7);
    insert into public.registros (tipo, id, dados) values ('clientes', v_cli,
      jsonb_build_object('id', v_cli, 'nome', trim(p_nome), 'tel', p_tel, 'niver', p_niver, 'obs', ''));
  end if;

  select count(*) into n from public.registros
  where tipo = 'ags' and dados->>'cli' = v_cli and dados->>'status' = 'pendente';
  if n >= 6 then raise exception 'Você já tem pedidos aguardando confirmação. Fale com o salão no WhatsApp.'; end if;

  v_min := v_ini;
  for s in
    select r.id, coalesce(nullif(r.dados->>'dur', '')::int, 60) as dur,
           case when r.dados->'sinal' = 'true'::jsonb then round(coalesce(nullif(r.dados->>'preco', '')::numeric, 0) * v_pct / 100, 2) else 0 end as sinal
    from unnest(p_servs) with ordinality u(sid, ord)
    join public.registros r on r.tipo = 'servicos' and r.id = u.sid
    order by u.ord
  loop
    v_id := substr(md5(random()::text || clock_timestamp()::text), 1, 7);
    v_primeiro := coalesce(v_primeiro, v_id);
    insert into public.registros (tipo, id, dados) values ('ags', v_id, jsonb_build_object(
      'id', v_id, 'data', p_data,
      'hora', lpad((v_min / 60)::text, 2, '0') || ':' || lpad((v_min % 60)::text, 2, '0'),
      'prof', v_prof, 'cli', v_cli, 'serv', s.id, 'dur', s.dur, 'status', 'pendente',
      'obs', 'Solicitado pelo site por ' || trim(p_nome) || ' (' || p_tel || ')')
      || case when s.sinal > 0 then jsonb_build_object('sinal', s.sinal, 'sinal_pago', false) else '{}'::jsonb end);
    v_sinal_tot := v_sinal_tot + s.sinal;
    v_min := v_min + s.dur;
  end loop;

  -- devolve também quem vai atender, para a cliente poder avisar a profissional no WhatsApp
  return jsonb_build_object(
    'id', v_primeiro, 'prof', v_prof,
    'sinal', v_sinal_tot,
    'pix', case when v_sinal_tot > 0 then v_cfg->'sinal'->>'pix' end,
    'pix_titular', case when v_sinal_tot > 0 then v_cfg->'sinal'->>'titular' end,
    'prof_nome', (select dados->>'nome' from public.registros where tipo = 'profs' and id = v_prof),
    'prof_tel', (select nullif(regexp_replace(coalesce(dados->>'tel', ''), '\D', '', 'g'), '')
                 from public.registros where tipo = 'profs' and id = v_prof));
end;
$$;
revoke all on function public.solicitar_agendamento(text, text, text, text, text, text, text[]) from public;
grant execute on function public.solicitar_agendamento(text, text, text, text, text, text, text[]) to anon, authenticated;

-- 3) Painel da colaboradora: mostra o sinal e se o lembrete do dia já foi mandado
create or replace function public.meu_painel() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_prof text := public.meu_prof();
  v_ver  boolean;
  v_email text;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if v_prof is null then return null; end if;
  select ver_comissao, email into v_ver, v_email from public.equipe where user_id = auth.uid();
  return jsonb_build_object(
    'perfil', (select jsonb_build_object('id', id, 'nome', dados->'nome', 'cor', dados->'cor',
                 'foto', dados->'foto', 'tel', dados->'tel', 'comServ', case when coalesce(v_ver, false) then dados->'comServ' end, 'comProd', case when coalesce(v_ver, false) then dados->'comProd' end)
               from public.registros where tipo = 'profs' and id = v_prof),
    'email', v_email,
    'ver_comissao', coalesce(v_ver, false),
    'salao', (select jsonb_build_object('nome', dados->'nome', 'abre', dados->'abre', 'fecha', dados->'fecha',
                 'intervalo', dados->'intervalo', 'fechado', coalesce(dados->'fechado', '[]'::jsonb))
              from public.registros where tipo = 'config' limit 1),
    'servicos', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', dados->'nome',
                 'preco', dados->'preco', 'dur', dados->'dur', 'com', case when coalesce(v_ver, false) then dados->'com' end) order by dados->>'nome')
               from public.registros where tipo = 'servicos'), '[]'),
    'agenda', coalesce((select jsonb_agg(jsonb_build_object(
                 'id', a.id, 'data', a.dados->'data', 'hora', a.dados->'hora', 'dur', a.dados->'dur',
                 'status', a.dados->'status', 'servico', s.dados->'nome', 'preco', s.dados->'preco',
                 'cliente', c.dados->'nome', 'tel', c.dados->'tel',
                 'pag', v.dados->'pag', 'total', v.dados->'total',
                 'serv', a.dados->'serv', 'obs', a.dados->'obs',
                 'sinal', a.dados->'sinal', 'sinal_pago', a.dados->'sinal_pago', 'lembrete', a.dados->'lembrete',
                 'minha_com', case when coalesce(v_ver, false) and v.dados is not null then
                   (select sum((cm->>'valor')::numeric) from jsonb_array_elements(coalesce(v.dados->'coms', '[]'::jsonb)) cm where cm->>'prof' = v_prof) end)
                 order by a.dados->>'data', a.dados->>'hora')
               from public.registros a
               left join public.registros s on s.tipo = 'servicos' and s.id = a.dados->>'serv'
               left join public.registros c on c.tipo = 'clientes' and c.id = a.dados->>'cli'
               left join lateral (select x.dados from public.registros x
                                  where x.tipo = 'vendas' and x.dados->>'agId' = a.id limit 1) v on true
               where a.tipo = 'ags' and a.dados->>'prof' = v_prof
                 and a.dados->>'data' between to_char(v_hoje - 62, 'YYYY-MM-DD') and to_char(v_hoje + 60, 'YYYY-MM-DD')
                 and coalesce(a.dados->>'status', '') not in ('cancelado', 'recusado')), '[]'),
    'comissoes', case when coalesce(v_ver, false) then coalesce((select jsonb_agg(jsonb_build_object(
                 'data', v.dados->'data', 'item', c->'item', 'base', c->'base', 'pct', c->'pct', 'valor', c->'valor')
                 order by v.dados->>'data' desc)
               from public.registros v, jsonb_array_elements(coalesce(v.dados->'coms', '[]'::jsonb)) c
               where v.tipo = 'vendas' and c->>'prof' = v_prof
                 and v.dados->>'data' >= to_char(v_hoje - 70, 'YYYY-MM-DD')), '[]') end
  );
end;
$$;

-- 4) Marcar o sinal como recebido (vale para todos os serviços da mesma cliente no mesmo dia)
create or replace function public.marcar_sinal(p_id text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_prof text := public.meu_prof(); a jsonb;
begin
  if v_prof is null and not public.eh_admin() then raise exception 'Sem permissão.'; end if;
  select dados into a from public.registros where tipo = 'ags' and id = p_id;
  if a is null or (not public.eh_admin() and a->>'prof' is distinct from v_prof) then raise exception 'Agendamento não encontrado.'; end if;
  update public.registros set dados = jsonb_set(dados, '{sinal_pago}', 'true'), atualizado = now()
  where tipo = 'ags' and dados->>'cli' = a->>'cli' and dados->>'data' = a->>'data'
    and coalesce(nullif(dados->>'sinal', '')::numeric, 0) > 0;
  return 'pago';
end;
$$;

-- 5) Registrar que o lembrete de confirmação foi mandado
create or replace function public.marcar_lembrete(p_id text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_prof text := public.meu_prof(); a jsonb;
  v_quando text := to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD HH24:MI');
begin
  if v_prof is null and not public.eh_admin() then raise exception 'Sem permissão.'; end if;
  select dados into a from public.registros where tipo = 'ags' and id = p_id;
  if a is null or (not public.eh_admin() and a->>'prof' is distinct from v_prof) then raise exception 'Agendamento não encontrado.'; end if;
  update public.registros set dados = jsonb_set(dados, '{lembrete}', to_jsonb(v_quando)), atualizado = now()
  where tipo = 'ags' and dados->>'cli' = a->>'cli' and dados->>'data' = a->>'data'
    and coalesce(dados->>'status', '') not in ('cancelado', 'recusado', 'bloqueado');
  return v_quando;
end;
$$;

revoke all on function public.marcar_sinal(text) from public, anon;
revoke all on function public.marcar_lembrete(text) from public, anon;
grant execute on function public.marcar_sinal(text) to authenticated;
grant execute on function public.marcar_lembrete(text) to authenticated;

commit;
