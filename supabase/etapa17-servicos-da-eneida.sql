-- Etapa 17: a Eneida fica no site só com os serviços próprios dela, com contato direto (pedido do dono em 30/12/2026).
-- Head spa, depilação meia perna, drenagem linfática e depilação virilha. Tudo continua editável em Cadastros.
begin;

update public.registros set atualizado = now(), dados = jsonb_set(dados, '{direto}', 'true')
where tipo = 'servicos' and id in ('1g9tor3', '7hpel5h', 'dbgfel4', 'xf058qb');

update public.registros set atualizado = now(), dados = jsonb_set(dados, '{servs}', '["1g9tor3","7hpel5h","dbgfel4","xf058qb"]')
where tipo = 'profs' and id = 'djw5qnc';

-- ninguém mais oferece esses serviços (só mexe em quem já tem lista marcada)
update public.registros set atualizado = now(),
  dados = jsonb_set(dados, '{servs}', (dados->'servs') - '1g9tor3' - '7hpel5h' - 'dbgfel4' - 'xf058qb')
where tipo = 'profs' and id <> 'djw5qnc' and jsonb_typeof(dados->'servs') = 'array'
  and (dados->'servs') ?| array['1g9tor3', '7hpel5h', 'dbgfel4', 'xf058qb']
  and jsonb_array_length((dados->'servs') - '1g9tor3' - '7hpel5h' - 'dbgfel4' - 'xf058qb') > 0;

commit;
