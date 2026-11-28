-- Impede que o horímetro de uma mesma máquina diminua ou se repita.
-- Executar no Supabase SQL Editor do projeto de demonstração.

create or replace function public.validar_horimetro_crescente()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  identificacao text;
  tipo_identificacao text;
  maior_horimetro numeric;
begin
  if new.tipo = 'frota' then
    identificacao := nullif(btrim(new.frota), '');
    tipo_identificacao := 'Frota';
  elsif new.tipo = 'outro' then
    identificacao := nullif(btrim(new.equipamento), '');
    tipo_identificacao := 'Máquina';
  else
    raise exception 'Tipo de registro inválido para validação do horímetro.';
  end if;

  if identificacao is null then
    raise exception 'Selecione uma máquina para validar o horímetro.';
  end if;

  if new.horimetro is null or new.horimetro < 0 then
    raise exception 'Informe um horímetro válido.';
  end if;

  -- Serializa lançamentos simultâneos para a mesma identificação.
  perform pg_advisory_xact_lock(
    hashtext('glp-horimetro:' || new.tipo || ':' || identificacao)
  );

  select max(a.horimetro)
    into maior_horimetro
  from public.abastecimentos a
  where a.tipo = new.tipo
    and (
      (new.tipo = 'frota' and a.frota = identificacao)
      or
      (new.tipo = 'outro' and a.equipamento = identificacao)
    )
    and (tg_op = 'INSERT' or a.id <> new.id);

  if maior_horimetro is not null and new.horimetro <= maior_horimetro then
    raise exception
      'Horímetro inválido para % %. A maior leitura já registrada é %. Informe um valor maior.',
      tipo_identificacao, identificacao, maior_horimetro;
  end if;

  return new;
end;
$$;

revoke all on function public.validar_horimetro_crescente() from public;

drop trigger if exists trg_validar_horimetro_crescente
on public.abastecimentos;

create trigger trg_validar_horimetro_crescente
before insert or update of tipo, frota, equipamento, horimetro
on public.abastecimentos
for each row
execute function public.validar_horimetro_crescente();
