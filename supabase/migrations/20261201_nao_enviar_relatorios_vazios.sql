-- Não enviar relatórios diários sem abastecimentos.
-- Relatórios antigos sem movimentação são removidos do painel do analista.
-- Relatórios com ao menos um abastecimento continuam sendo enviados normalmente.

CREATE OR REPLACE FUNCTION public.fechar_relatorios_glp()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public, pg_temp
AS $$
DECLARE
  v_data_hoje date;
  v_enviados integer := 0;
  v_removidos integer := 0;
BEGIN
  v_data_hoje := (now() AT TIME ZONE 'America/Sao_Paulo')::date;

  -- Remove relatórios de dias anteriores que não possuem nenhum abastecimento.
  -- Isso também limpa relatórios vazios que já tenham sido marcados como enviados.
  DELETE FROM public.reports r
  WHERE r.data_turno < v_data_hoje
    AND NOT EXISTS (
      SELECT 1
      FROM public.abastecimentos a
      WHERE a.report_id = r.id
    );

  GET DIAGNOSTICS v_removidos = ROW_COUNT;

  -- Só envia para o analista relatórios que realmente possuem movimentação.
  UPDATE public.reports r
  SET
    status = 'enviado',
    sent_at = COALESCE(r.sent_at, now())
  WHERE r.status = 'aberta'
    AND r.data_turno < v_data_hoje
    AND EXISTS (
      SELECT 1
      FROM public.abastecimentos a
      WHERE a.report_id = r.id
    );

  GET DIAGNOSTICS v_enviados = ROW_COUNT;

  RETURN v_enviados + v_removidos;
END;
$$;

REVOKE ALL ON FUNCTION public.fechar_relatorios_glp() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fechar_relatorios_glp() TO postgres, service_role;
