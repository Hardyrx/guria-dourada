-- Etapa 11: a busca de clientes do app da equipe não entrega mais o telefone completo.
-- A profissional vê só os 4 últimos números. O número completo aparece só nas clientes da agenda dela.
-- A busca por telefone passa a exigir 8 números ou mais, para não dar para descobrir um número aos poucos.
begin;

create or replace function public.buscar_clientes(p_q text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  de  constant text := 'áàâãäéèêëíìîïóòôõöúùûüçñ';
  pra constant text := 'aaaaaeeeeiiiiooooouuuucn';
  q text := translate(lower(trim(replace(replace(coalesce(p_q, ''), '%', ''), '_', ''))), de, pra);
  d text := regexp_replace(coalesce(p_q, ''), '\D', '', 'g');
  v_admin boolean := coalesce(public.eh_admin(), false);
begin
  if public.meu_prof() is null and not v_admin then raise exception 'Sem permissão.'; end if;
  if length(q) < 2 then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t.id, 'nome', t.nome,
             'tel', case when v_admin then t.tel
                         when length(t.dig) >= 10 then '•••• ' || right(t.dig, 4)
                         else '' end,
             'tem_tel', length(t.dig) >= 10) order by t.nome)
    from (select id, dados->>'nome' as nome, dados->>'tel' as tel,
                 regexp_replace(coalesce(dados->>'tel', ''), '\D', '', 'g') as dig
          from public.registros
          where tipo = 'clientes'
            and (translate(lower(coalesce(dados->>'nome', '')), de, pra) like '%' || q || '%'
                 or (length(d) >= 8 and regexp_replace(coalesce(dados->>'tel', ''), '\D', '', 'g') like '%' || d || '%'))
          order by dados->>'nome'
          limit 8) t), '[]'::jsonb);
end;
$$;

revoke all on function public.buscar_clientes(text) from public, anon;
grant execute on function public.buscar_clientes(text) to authenticated;

commit;

notify pgrst, 'reload schema';
