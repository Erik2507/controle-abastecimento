-- Cadastro direto de empilhadeiras pelos abastecedores.
-- Mantém a gestão (edição/desativação) restrita ao analista.

alter table public.maquinas
  add column if not exists area text;

alter table public.maquinas
  add column if not exists equipamento text not null default 'Empilhadeira';

alter table public.maquinas
  alter column equipamento set default 'Empilhadeira';

-- O abastecedor pode inserir novas máquinas; não recebe permissão para editar ou desativar.
drop policy if exists "abastecedor cadastra empilhadeira" on public.maquinas;
create policy "abastecedor cadastra empilhadeira"
on public.maquinas
for insert
to authenticated
with check (
  public.is_abastecedor()
  and nullif(trim(numero), '') is not null
  and nullif(trim(area), '') is not null
  and equipamento = 'Empilhadeira'
);

grant select, insert on public.maquinas to authenticated;
